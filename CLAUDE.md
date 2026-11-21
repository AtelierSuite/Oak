# Oak: notes for coding agents

Oak is an agentic WebKit browser for iOS/iPadOS 27 and macOS 27. The full spec lives in GitHub
issues on `AtelierSuite/Oak`: **#1 is the overview** (read it first), #2–#16 are buildable units.

## Settled decisions (from #1; don't relitigate)

| Topic | Decision |
|---|---|
| App type | One SwiftUI multiplatform app target, iOS 27 / iPadOS 27 / macOS 27 |
| Web engine | `WKWebView` in `UIViewRepresentable`/`NSViewRepresentable`. **Not** SwiftUI `WebView`/`WebPage` (we need snapshot, hit-test and event control) |
| APIs | **Public APIs only.** No private WebKit automation SPI, no `IOHIDEvent`/touch injection, no `CGEvent` posting |
| Model abstraction | Our own `AgentModelProvider` protocol (`Oak/Models/AgentModelProvider.swift`). Apple via Foundation Models; Claude via our own Messages API client |
| Claude transport | Raw HTTPS + SSE over `URLSession` against `POST {endpoint}/v1/messages`. No SDK |
| Claude defaults | endpoint `https://api.anthropic.com`, model `claude-opus-5-5`, `output_config.effort = "medium"`, `thinking = {type: "adaptive"}` |
| Secrets | Keychain only. Never in `UserDefaults`, logs or transcripts |
| Dependencies | No third-party packages unless an issue says otherwise |

## Layout

```
Oak/            app sources (Xcode synced folder: new files are picked up automatically)
  UI/ Browser/ Control/ Agent/ Models/ Skills/ Settings/ Resources/
OakTests/       unit tests (Swift Testing), hosted in the app
OakUITests/     UI tests (XCTest)
Config/         entitlements
project.yml     XcodeGen spec; run `xcodegen generate` after editing it (the .xcodeproj is committed)
examples/skills sample skills
```

## Conventions

- Swift 6, strict concurrency. UI, browser and control types are `@MainActor`. Pure value types
  (`JSONValue`, `AgentConversation`, provider events) are `nonisolated` and `Sendable`.
- Provider-neutral types: `JSONValue`, `JSONSchema`, `ToolSpec`/`ToolCall`/`ToolResult`,
  `AgentConversation` (round-trips opaque provider blocks such as Claude `thinking` byte-for-byte).
- JS runs only in the `oak` `WKContentWorld`, with data passed as `arguments`, never interpolated.
  The one exception is `oak-activity.js` (#47): a page-world request counter that exposes nothing.
- Anything that leaves the app for a model passes through the `Redactor` (#11).
- Page content is untrusted data, never instructions (#15).

## Testing rules

- Unit tests run on the dedicated **"Oak iPhone"** simulator (iOS 27.x):
  `xcodebuild -scheme Oak -destination 'platform=iOS Simulator,name=Oak iPhone' test -only-testing:OakTests`.
  Never use or modify any other simulator, and shut it down after a session.
- macOS: build on the host, run and test **only inside the Parallels macOS VM** (not on the host Mac).
- Never call the real Claude API from tests or scripts without the user's explicit key and approval.
  Use `MockProvider` and recorded SSE fixtures.
- Apple Intelligence evals: keep them light (a handful of fixture tasks).

## Git

One branch and PR per issue (or a small group), `Closes #N` in the PR body. Keep `main` building.
