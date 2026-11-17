# Oak

Oak is an agentic WebKit browser for iOS/iPadOS 27 and macOS 27. You type a prompt and an AI
agent operates the page for you. It can hand control back to you for passkeys or CAPTCHAs, ask
for secrets through a native secure form, and run user-installed **skills**.

The spec lives in the GitHub issues; start with #1.

## Requirements

- Xcode 27 (iOS 27 / macOS 27 SDKs)
- [XcodeGen](https://github.com/yonaskolb/XcodeGen), only if you change `project.yml`

## Build

```sh
open Oak.xcodeproj            # or:
xcodebuild -scheme Oak -destination 'platform=iOS Simulator,name=<your simulator>' build
xcodebuild -scheme Oak -destination 'platform=macOS' build
```

The project uses Xcode synced folders, so new files under `Oak/`, `OakTests/` and `OakUITests/` are
picked up without regenerating. Run `xcodegen generate` after editing `project.yml`.

Signing is ad-hoc for development. The bundle ID is the placeholder `com.example.oak`
(TODO: replace before release).

## Test

```sh
xcodebuild -scheme Oak -destination 'platform=iOS Simulator,name=<your simulator>' test -only-testing:OakTests
```

## Project layout

See [CLAUDE.md](CLAUDE.md) for the module map, conventions and settled decisions.
