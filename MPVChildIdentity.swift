import Foundation
import Darwin

// A process birth time survives exec, whereas an audit token identifies one
// executable image. Obtain the image token BEFORE rechecking the birth time;
// the kernel then atomically rejects exit/reuse or another intervening exec.
struct MPVChildIdentity: Sendable {
    enum SignalResult: Equatable {
        case sent
        case exitedOrReplaced
        case unavailable
        case failed(Int32)
    }

    let pid: pid_t
    let birthTime: UInt64

    static func capture(pid: pid_t) -> Self? {
        guard pid > 0, case .success(let birthTime) = processBirthTime(pid) else { return nil }
        return Self(pid: pid, birthTime: birthTime)
    }

    static func auditToken(for pid: pid_t) -> audit_token_t? {
        var port: mach_port_name_t = 0
        guard task_name_for_pid(mach_task_self_, pid, &port) == KERN_SUCCESS else { return nil }
        defer { mach_port_deallocate(mach_task_self_, port) }
        var token = audit_token_t()
        var count = mach_msg_type_number_t(MemoryLayout<audit_token_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &token) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(port, task_flavor_t(TASK_AUDIT_TOKEN), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? token : nil
    }

    private typealias SignalFunction = @convention(c) (
        UnsafeMutablePointer<audit_token_t>?, Int32
    ) -> Int32

    // The SDK declaration has no availability annotation, but macOS 14.0's
    // libproc does not export this symbol. Do not create a hard dyld dependency.
    private static let signalFunction: SignalFunction? = {
        guard let symbol = dlsym(
            UnsafeMutableRawPointer(bitPattern: -2), // RTLD_DEFAULT
            "proc_signal_with_audittoken"
        ) else { return nil }
        return unsafeBitCast(symbol, to: SignalFunction.self)
    }()

    func send(_ signal: Int32) -> SignalResult {
        guard let function = Self.signalFunction else { return .unavailable }
        for _ in 0..<3 {
            guard var token = Self.auditToken(for: pid) else {
                return verifiedLifetimeFailure() ?? .failed(EACCES)
            }
            if let failure = verifiedLifetimeFailure() { return failure }
            let error = function(&token, signal)
            if error == 0 { return .sent }
            // exec may race token acquisition. Retry with a new image token,
            // always checking the original process birth identity again.
            if error != ESRCH { return .failed(error) }
        }
        return .failed(ESRCH)
    }

    private func verifiedLifetimeFailure() -> SignalResult? {
        switch Self.processBirthTime(pid) {
        case .success(let current):
            return current == birthTime ? nil : .exitedOrReplaced
        case .failure(let error):
            return error.code == .ESRCH ? .exitedOrReplaced : .failed(error.code.rawValue)
        }
    }

    private static func processBirthTime(_ pid: pid_t) -> Result<UInt64, POSIXError> {
        var usage = rusage_info_v0()
        let result = withUnsafeMutablePointer(to: &usage) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V0, $0)
            }
        }
        guard result == 0 else {
            return .failure(POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO))
        }
        guard usage.ri_proc_start_abstime != 0 else { return .failure(POSIXError(.EIO)) }
        return .success(usage.ri_proc_start_abstime)
    }
}
