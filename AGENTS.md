# Omp Desktop

- macOS only. SwiftUI/AppKit shell; one CEF page for the transcript and HTML forms. No Electron, Node service, embedded Omp SDK, or bundled Omp binary. Use the pinned CefSwift embedded runtime, keep its sandbox, and ship its matching helper processes.
- Run the user's installed `omp --mode rpc-ui`. Use public commands and events. Never import, fork, or duplicate the agent loop, model routing, tool execution, compaction, or extension loading.
- Omp owns credentials, configuration, profiles, and session writes. Desktop preferences contain presentation and launch settings only. Session discovery may read bounded JSONL metadata; all restoration and mutation goes through Omp. Respect ownership leases; refuse an occupied/unknown session.
- A missing protocol feature is a documented compatibility gap, not permission to rebuild the feature in the client. Do not silently auto-approve, disable extensions, change model defaults, or override core settings to approximate the TUI.
- Keep the native interface restrained, inspired by DeepSeek Harness: quiet sidebar, generous transcript, bottom composer, folded reasoning and tools. Support system appearance and reduced motion.
- Vendor only necessary renderer assets with licenses, keep rendering offline, sanitize generated HTML, and never expose a general native execution bridge to web content.
- The user has chosen CEF; do not run WebKit/CEF selection benchmarks. Complete build and functional checks: `swift build --product OmpCheck` and running that check executable, release bundling, and the opt-in `--smoke-test` RPC check. Smoke tests must never submit prompts to a paid model or write to the user's sessions. Use isolated fixtures for lifecycle tests.

- After fixing a bug, build and validate the application, then automatically open `dist/Omp.app` and confirm the main window is visible. If an older instance is running, use its graceful quit/save flow before launching the rebuilt app; never force-kill a live Omp session merely to replace the UI.
