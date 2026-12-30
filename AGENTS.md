# Agent instructions

These instructions apply to the entire repository.

## Start here

Before changing code:

1. Check `git status` and preserve unrelated user changes.
2. Read this file, then the sections below for every area the change touches.
   A change to what mpv receives, when it starts, or what history stores usually
   matches more than one row.
3. Read the complete source file(s) involved; documentation is context, while
   the implementation is the final authority.

If no row fits or the effect is unclear, start with the
[core contract](docs/PRODUCT_BEHAVIOR.md#core-contract),
[component map](docs/ARCHITECTURE.md#component-map), and
[end-to-end flow](docs/ARCHITECTURE.md#end-to-end-flow), then read further.

| Change area | Product behavior | Architecture | Development |
| --- | --- | --- | --- |
| UI, copy, or keyboard | [UI copy](docs/PRODUCT_BEHAVIOR.md#ui-copy-conventions), [visual conventions](docs/PRODUCT_BEHAVIOR.md#visual-conventions) | [UI ownership](docs/ARCHITECTURE.md#app-and-ui-ownership), [view-model state](docs/ARCHITECTURE.md#view-model-state-and-input-coordination) | [Adding a UI control](docs/DEVELOPMENT.md#adding-a-ui-control) |
| Input, validation, or `.webloc` | [Entry points](docs/PRODUCT_BEHAVIOR.md#entry-points), [validation](docs/PRODUCT_BEHAVIOR.md#target-normalization-and-validation), [batches](docs/PRODUCT_BEHAVIOR.md#batch-behavior) | [View-model state](docs/ARCHITECTURE.md#view-model-state-and-input-coordination), [target pipeline](docs/ARCHITECTURE.md#target-pipeline) | [Changing input or validation](docs/DEVELOPMENT.md#changing-input-or-validation) |
| Launch, handoff, cancellation, or IPC | [Launch lifecycle](docs/PRODUCT_BEHAVIOR.md#launch-lifecycle), [batches](docs/PRODUCT_BEHAVIOR.md#batch-behavior) | [Process launch](docs/ARCHITECTURE.md#process-launch), [session state machine](docs/ARCHITECTURE.md#launch-session-state-machine), [concurrency](docs/ARCHITECTURE.md#concurrency-model) | [Changing launch or IPC](docs/DEVELOPMENT.md#changing-launch-or-ipc-behavior), [real mpv tests](docs/DEVELOPMENT.md#optional-real-mpv-smoke-tests), [lifecycle regressions](docs/DEVELOPMENT.md#lifecycle-regressions) |
| Managed player bundles | [Failure](docs/PRODUCT_BEHAVIOR.md#failure) | [Process launch](docs/ARCHITECTURE.md#process-launch) | [Automated tests](docs/DEVELOPMENT.md#automated-tests) |
| **Recently Opened**, titles, or Dock recents | [Recent launches and privacy](docs/PRODUCT_BEHAVIOR.md#recent-launches-and-privacy) | [Persistence](docs/ARCHITECTURE.md#persistence) | [Regression matrix](docs/DEVELOPMENT.md#targeted-regression-matrix) |
| Finder, Dock, URL schemes, or `Info.plist` | [Entry points](docs/PRODUCT_BEHAVIOR.md#entry-points), [bundle integration](docs/PRODUCT_BEHAVIOR.md#bundle-integration) | [UI ownership](docs/ARCHITECTURE.md#app-and-ui-ownership), [`mpv://` URLs](docs/ARCHITECTURE.md#custom-mpv-urls) | [Changing bundle integration](docs/DEVELOPMENT.md#changing-bundle-integration) |
| Build, packaging, or CI | None | None | [Build](docs/DEVELOPMENT.md#build), [source lists](docs/DEVELOPMENT.md#adding-or-removing-source-files), [packaging](docs/DEVELOPMENT.md#release-packaging-and-checks), [GitHub checks](docs/DEVELOPMENT.md#github-checks) |
| Tests only | The behavior under test | [Testing boundaries](docs/ARCHITECTURE.md#testing-boundaries) | [Automated tests](docs/DEVELOPMENT.md#automated-tests), [regression checks](docs/DEVELOPMENT.md#targeted-regression-checks) |

## Project facts

- Native macOS app written in Swift 6 with SwiftUI and AppKit.
- Minimum runtime is macOS 14.
- `build.sh` produces an optimized Apple Silicon `.app` with only the linker's
  ad hoc signature, not a Developer ID signature or notarization.
- There are no third-party source dependencies and no Xcode project.
- `Package.swift` exists for package compilation and Swift Testing.
- mpv is a separate child process; this app is a launcher, not a player.
- UI/process/session mutation is main-actor isolated. Blocking connection waits
  and filesystem checks run on their own dispatch queues through
  `performBlocking`, never on the main actor or Swift's cooperative pool, which
  has about one thread per CPU core.

Do not claim that a command passed unless it was run successfully in the
current environment. Distinguish project failures from environment/toolchain
failures.

## Behavior invariants

Preserve these unless the requested change explicitly replaces them:

1. One submitted batch launches at most one mpv process, with at most 4,094
   targets. Foundation aborts above its process argument limit, so a larger
   batch must fail before process creation.
2. Validate the whole batch before process creation; mixed batches require a
   user decision before invalid items are skipped.
3. Launch the already validated/resolved values. Do not re-resolve `.webloc`
   files between validation and launch.
4. Add `https://` only at explicit URL entry points. General input may be a file
   path and must not be rewritten as web input.
5. Preserve input order.
6. Start mpv with `posix_spawn` and an argument vector, never through a shell.
   Pass only descriptors 0 to 3, reset signals, and keep `MPVChildProcess`
   reaping the child on the main actor.
7. Keep every user-controlled target after the mpv `--` argument separator.
8. Do not treat successful process creation as successful handoff. At least one
   target must be observed as loaded, through a `file-loaded` event or a selected
   audio or video track. `file-format` alone is not evidence because it can
   succeed for a file that never loads.
9. Allow mpv to advance past a failed playlist entry; fail the launch only when
   no target loads or another terminal startup condition occurs.
10. Keep the no-window fallback for audio and `force-window=no`.
11. A successful handoff terminates the launcher but leaves mpv running.
12. Canceling a pending launch terminates that child and stops observing it.
13. Store **Recently Opened** only after observed acceptance. Store the complete
    resolved submitted batch, and keep it user-clearable. Stored batch size is
    deliberately unlimited.
14. Watch mpv only over the private socket pair it inherits as descriptor 3, and
    never pass `--input-ipc-server`. mpv quits when that connection closes, so
    keep a copy of the launcher's end on mpv's standard input and never shut the
    socket down. After handoff, keep reading until mpv confirms the detach
    requests, and never wait for that synchronously. Preserve the 1 MiB message
    bounds. An oversized message after a load ends observation and must not stop
    mpv.
15. Preserve the 1 MiB `.webloc` bound, the changed-during-read check, and the
    `.webloc` URL scheme list. The launcher's own Dock link files are exempt from
    that list.
16. Recover only through verified managed bundles, never raw mpv fallback.
    Leave occupied slots untouched, publish exclusively, and retain old bundles
    for running or pinned players.
17. Accept local input only as an absolute path, a `~/` path, or a local file
    URL. Never resolve a relative path, because apps opened from Finder or the
    Dock start in `/`.
18. Keep an absolute path unchanged when that exact directory entry exists. Trim
    surrounding whitespace only when it does not.
19. When the launcher's working directory is `/`, start mpv in a usable home
    folder and keep `PWD` matching. Do not add mpv options that override the
    user's configuration to work around this.
20. Keep at most one active launch session per view model.

The bundle registers `mpv://`, and the launcher deliberately passes wrapped
URLs through unchanged. mpv 0.40 and newer own the safe-network unwrapping.
Preserve that delegation unless the product contract explicitly changes, and
do not claim custom-scheme support for older mpv versions.

The bundle also claims the `http` and `https` URL schemes so the Dock accepts
a browser link dragged onto its icon; AppKit delivers such drops through
`application(_:open:)` as ordinary validated targets. Keep both registrations
unless the product contract explicitly changes.

Startup command-line arguments are deliberately not a media-target entry point.
Do not reintroduce argument parsing unless the user explicitly requests that
product behavior.

## Where changes belong

- `MPVLauncherApp.swift`: app entry only.
- `AppDelegate.swift`: macOS lifecycle, window ownership, Finder/open-URL
  delivery.
- `ContentView.swift`: root view and the launcher, loading, failure, and URL
  pages.
- `LauncherViewModel.swift`: view-model state, input collection, batch prompts,
  config-folder interaction.
- `RecentLaunchViews.swift`: **Recently Opened** list, rows, selection, and key
  handling.
- `MPVProcessManager.swift`: normalization, `.webloc`, validation, mpv discovery,
  and launch setup.
- `MPVLaunchSession.swift`: child process, IPC read loop, launch outcome,
  timeouts, cancellation, and cleanup.
- `MPVControlChannel.swift`: control connection descriptors, wake pipe, and
  socket reads and writes. Never shut the socket down.
- `MPVChildIdentity.swift`: identity-safe child signaling from process birth
  time and audit token.
- `BlockingWork.swift`: running blocking calls on dispatch queues, outside
  Swift's cooperative pool.
- `MPVIPCMessages.swift`: mpv IPC requests, event parsing, detach confirmation,
  and the message size bound.
- `MPVLaunchPersistence.swift`: **Recently Opened** storage.
- `MPVChildProcess.swift`: `posix_spawn` start, inherited descriptors, exit
  watching, and reaping.
- `MPVPlayerBundle.swift`: executable validation and private, persistent player
  identity bundles. Keep the executable symlink unresolved at process launch.
- `MPVRecentDocuments.swift`: Dock recent documents and private URL link files.
  Keep link folders `0700`, files `0600`, cleanup limited to recognized links,
  and rebuilds out of the post-handoff path.
- `MPVRecentPresentation.swift`: pure **Recently Opened** labels and target
  actions.
- `MPVRecentTitle.swift`: bounded title evidence and local movie and episode
  labels. Keep matching safe against crafted titles.
- `MPVReleaseName.swift`: release-filename grammar, ported from the TitleOracle
  mpv script. A grammar fix goes into both projects, with its case in both test
  tables.
- `MPVStartupOutputCapture.swift`: bounded in-memory stdout/stderr capture and
  descriptor ownership; writes must remain nonblocking and SIGPIPE-safe after
  the launcher exits.
- `Tests/`: deterministic behavior tests using Swift Testing. Inject only
  temporary player storage roots, including failure cases.

Keep UI details out of the process layer and process and connection mechanics
out of views.

If a production Swift file is added, removed, or renamed, update both:

- the target source list in `Package.swift`; and
- the `swiftc` source list in `build.sh`.

## Change workflow

1. Trace every entry point into the behavior being changed.
2. State the current invariant and the intended new behavior before making a
   broad lifecycle or validation edit.
3. Prefer a small pure function for new parsing/validation rules so it can be
   tested without launching the UI or mpv.
4. Add or update tests in the same change.
5. Run the narrowest relevant tests, then the full validation set below.
6. Perform the relevant manual smoke checks from `docs/DEVELOPMENT.md`.
7. Update documentation in the same change. Do not leave aspirational claims.

## Commit messages

- Use a concise imperative subject describing the concrete change, short enough
  to fit one line in `git log --oneline`. Follow the repository's existing
  plain-language style.
- Add a body for nontrivial behavior changes, lifecycle races, persistence
  changes, performance work, or changes spanning several concerns. Explain the
  problem, resulting behavior, and important rationale or constraints.
- A subject alone is sufficient when it fully explains a simple change. Scale
  detail to the reasoning required, not the number of files.
- Summarize meaningful secondary changes without listing every file or
  restating the diff. Use short paragraphs or bullets as appropriate.
- Explicitly call out changes to launch handoff or cancellation, validation and
  `.webloc` resolution, **Recently Opened** persistence, IPC safety, managed
  player bundles, or macOS integration and packaging.

## Validation

Run from the repository root:

```sh
scripts/check.sh
./build.sh
git status --short
```

`scripts/check.sh` runs the tests and the metadata, source-list, and packaging
checks. It does not update `mpv Launcher.app`, so `./build.sh` is still needed
for manual checks.

`swift test` requires a current full Xcode toolchain that includes the Swift
Testing module. If the environment lacks it, report that exact limitation; do
not convert tests or modify the package merely to hide an environment issue.

FakeMPV cannot prove mpv's event order. After changing launch timing or handoff,
also run the
[real mpv smoke tests](docs/DEVELOPMENT.md#optional-real-mpv-smoke-tests).

At minimum, manually exercise one successful video launch, one failure, cancel
during loading, and **Recently Opened**. Use disposable media, a private
`MPV_HOME`, and a scratch copy of the app with its own bundle identifier, so
these checks never touch the user's launch history or mpv configuration. The
[capture notes](docs/images/CAPTURE.md#app) show how to set one up. Use the
targeted matrix in `docs/DEVELOPMENT.md` for the area changed.

## Documentation contract

Follow the [UI copy conventions](docs/PRODUCT_BEHAVIOR.md#ui-copy-conventions)
when writing user-facing text. Keep "mpv Launcher" for the app and "mpv" for
the player. Preserve user-supplied title and diagnostic capitalization.

- Human setup and usage: `README.md`
- Observable contract and known limitations: `docs/PRODUCT_BEHAVIOR.md`
- Implementation model: `docs/ARCHITECTURE.md`
- Commands and verification: `docs/DEVELOPMENT.md`
- User-visible changes per release: `CHANGELOG.md`. For a user-visible change, add
  one line under `## Unreleased` in the same commit.
- README images and how to recapture them: `docs/images/CAPTURE.md`. If a change
  alters anything shown in a README image, recapture it in the same change or say
  in the handoff which image is now stale.
- Behavior invariants and durable instructions for future agents: this file

One-off audit and cross-agent review reports are local handoff artifacts. They
are git-ignored and must never be committed or added to the documentation
index. Lasting rules belong in this guide, the architecture docs, and tests.

When code and documentation disagree, inspect and test the code, correct the
documentation, and mention the discrepancy in the handoff. Never use old prose
as the sole evidence for behavior.

Keep documentation useful:

- link to one authoritative explanation instead of copying it everywhere;
- use exact commands and paths;
- separate current behavior from future work;
- explain why non-obvious security/lifecycle constraints exist; and
- remove stale examples rather than surrounding them with contradictory notes.
