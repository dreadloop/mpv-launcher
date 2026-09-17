# Audit verification — 2026-09-16

The external audit was checked against the current implementation, baseline
tests, new regressions, and native application behavior. Changes are uncommitted.

## Findings and decisions

| Audit finding | Verification | Result |
| --- | --- | --- |
| SIGTERM-only shutdown | Reproduced against the original session using permanently uncooperative children: cancellation leaves the child alive; terminal failure never completes. | Send SIGTERM followed by identity-checked SIGKILL after one second. App shutdown forces pending children immediately, including earlier canceled sessions. |
| Main-actor filesystem validation | Confirmed by the synchronous call path. Delayed-result tests cover cancellation and replacement. | Run validation off the main actor; retain whole-batch ordering and reject stale results. Cancellation cannot interrupt a filesystem syscall already executing. |
| Shortcut inspection/open race | Separate pathname inspection and blocking open confirmed. A FIFO fixture now returns without a writer; regular-file symlinks still resolve. The exact concurrent replacement race was not reproduced. | Nonblocking open, descriptor inspection, bounded read, and size/mtime/ctime checks on that descriptor. |
| Process termination overtakes IPC | Code permits the race. Immediate-load/diagnostic-and-exit tests passed against both original and fixed implementations in this run; occurrence was not reproduced. | Drain the existing reader before deciding termination, with a 250 ms bound for inherited descriptors. |
| Unbounded IPC recovery | Reproduced against the original session with a disconnected, still-running child. | Five-second recovery deadline before acceptance. Transient reconnection, post-load disconnect, and slow connected loading remain successful. |
| Hidden Recently Opened navigation | Confirmed in control flow and covered by view-model/native checks. | Disable history navigation during validation/process loading; navigate immediately from failure. Drop collection remains abandonable. |
| Stale test helper selection | Fixed-path lookup confirmed. This toolchain runs tests through an external SwiftPM helper, requiring the loaded test bundle as the lookup anchor. | Resolve FakeMPV from the active test product; validate all monitoring requests before scripted events; use unconditional identity-based child cleanup. |
| Relative-path history drift | Confirmed: accepted relative inputs were persisted unchanged. | Prefix accepted relative paths with the working directory, preserving the original input and symlink/path spelling. |
| Corrupt record hides history | Confirmed and covered with malformed required fields between valid playlists. | Decode batches independently; discard a malformed batch whole rather than narrowing its playlist. |

Additional fixes:

- Reject null-bearing targets before filesystem/process use, including decoded
  file-URL nulls and shortcut URL values.
- Ignore modal picker results superseded by newer submitted input.
- Clear stale alert requests when submitting new input or opening URL entry.
  Simultaneous AppKit modal presentation was not independently reproduced;
  this is limited state cleanup, not a claim of comprehensive modal testing.
- Bound and clip the failure scroll area so long messages cannot obscure Back
  and Retry. Verified with long validation details and a long real mpv failure.
- Expose recent-row selection to accessibility; the native tree reports the
  selected row. A complete VoiceOver navigation audit remains unperformed.
- Correct the two stale references to stderr-only startup capture.

Loading text still displays resolved URLs. The audit correctly identified this
as a possible privacy enhancement, not a violation of the documented
history-label policy. No broader redaction policy was introduced. Build signing,
architecture support, and mpv-owned custom-scheme handling remain intentional.

## Initial remediation validation

- Baseline: 130 tests passed.
- Updated suite: 140 tests passed across 17 suites.
- Original-session comparison: the new integration suite failed as expected for
  permanent SIGTERM refusal and disconnected monitoring; ordinary success,
  failure, immediate exit, reconnection, and slow-load controls completed.
  This used an isolated temporary package with the original session algorithm
  and only identity-lookup/test-interface scaffolding added for safe cleanup.
- `./build.sh`, `plutil -lint Info.plist`, and `git diff --check` passed.
- Native checks: generated local video opened in real mpv, launcher exited and
  mpv remained alive; Recently Opened showed the accepted test entry and selected
  accessibility state; that test entry was removed afterwards. Real unplayable
  local input produced diagnostics. A loopback server held a real launch pending
  while history navigation stayed disabled and Cancel returned to the prior page.
  Long-error screenshots confirmed visible Back/Retry controls after correction.
- Initial sandboxed SwiftPM and bundle compilation attempts failed because the
  sandbox blocked manifest/macro execution. The successful checks ran with the
  required execution access; no source workaround was made for those failures.

## Limits

macOS can deny task-identity lookup or signaling, and early macOS 14 versions lack
the audit-token signaling symbol. The function is resolved dynamically; unavailable
or denied signaling falls back to Foundation's immediate termination request,
never a delayed raw-PID escalation. A terminal failure reports an uncooperative
child rather than waiting indefinitely. Cancellation cannot guarantee force-stop
under those conditions. See the follow-up verification below.

Network-volume stalls, adversarial concurrent shortcut replacement, picker
supersession through actual nested AppKit events, complete VoiceOver behavior,
and macOS 14 runtime execution were not exercised. Their relevant code paths
were reviewed; automated tests and the current native runtime do not substitute
for those specific environments.

## Follow-up verification

Both actionable claims were reproduced before changing production code:

- A gated wrapper reached a second executable under the same PID. Cached-token
  cancellation failed both after exec and when exec occurred during the grace
  period. The fixture ignores SIGTERM and has independent timeout cleanup.
- Completing delayed validation dismissed a URL sheet opened in the meantime.

The fixes retain an exec-stable process birth identity, acquire and verify fresh
audit tokens for each signal, check signaling errors, and defer validation
results while a newer draft is open. New tests include shutdown, terminal
failure, mismatched identity, denied/unavailable signaling, all three validation
outcomes, and replacement of deferred results.

Apple's [initial Sonoma libproc source](https://github.com/apple-oss-distributions/xnu/blob/xnu-10002.1.13/libsyscall/wrappers/libproc/libproc.c)
does not define `proc_signal_with_audittoken`; a
[later Sonoma revision](https://github.com/apple-oss-distributions/xnu/blob/xnu-10063.101.15/libsyscall/wrappers/libproc/libproc.c)
does. This is evidence for avoiding a hard symbol dependency, not a macOS 14.0
runtime test. Process birth time comes from
[the kernel's process-start statistics](https://github.com/apple-oss-distributions/xnu/blob/xnu-10002.1.13/bsd/kern/kern_resource.c).

### Follow-up validation results

- Independently reran the updated suite: **146 tests passed across 17 suites**.
- `./build.sh`, `plutil -lint Info.plist`, and `git diff --check` passed.
- Inspected the optimized executable's undefined symbols: it imports `dlsym`
  and has no hard dependency on `proc_signal_with_audittoken`.
- Native smoke checks with real mpv confirmed successful video handoff with
  the launcher exiting, failure diagnostics for an unplayable file, and
  cancellation during a loopback-server load returning to the prior page.
  An isolated bundle/preferences domain recorded the accepted video in history;
  the regular app's existing Recently Opened page was also inspected read-only.
- Wrapper-exec cancellation and deferred URL-sheet outcomes were exercised by
  the regression tests described above. macOS 14.0 itself was not available for
  runtime testing; dynamic lookup and injected unavailable/denied signaling tests
  verify the fallback paths on the current host, not that older operating system.

## Second follow-up verification

Both newly reported gaps were confirmed with failing regression tests before
changing their behavior:

- Injected initial identity-capture failure skipped the shutdown deadline. A
  stubborn child left the terminal failure without a callback. The stop path
  now always schedules the one-second deadline, including when identity capture
  failed. It uses Foundation's immediate stop request and reports an unstopped
  child after that deadline; it neither adopts a later identity nor issues a
  delayed raw-PID signal. Graceful exit and silent cancellation remain covered.
- A session failure delivered during picker selection changed the session ID
  and discarded the selected files. Picker selection now has a separate input
  ID, invalidated by newer input, cancellation, another input surface, or
  shutdown, while existing-session failure leaves the choice valid. Tests also
  cover canceling the picker and superseding its selection.

Current verification:

- Focused suites: **55 tests passed**. Full suite: **149 tests passed across
  17 suites**, using the full Xcode toolchain.
- `./build.sh`, `plutil -lint Info.plist`, `bash -n build.sh`, and
  `git diff --check` passed.
- Native picker check: a controlled loopback launch failed and its mpv process
  exited while the picker remained open. Selecting the generated video then
  launched real mpv; the launcher exited and the video process stayed alive.
  Its accepted batch was verified in an isolated preferences domain.
- Native unplayable-file diagnostics, cancellation during a pending loopback
  load, and read-only Recently Opened navigation also passed. Normal history
  and mpv configuration were preserved; the test video process and local server
  were stopped afterwards.
- Identity failure is fault-injected in tests, not induced through changes to
  host permissions. macOS 14.0 runtime execution remains unverified.
