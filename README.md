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

Signing is ad-hoc for development. The bundle ID is `com.tsubuzaki.Oak`. Both platforms request the
Private Cloud Compute entitlement (`com.apple.developer.private-cloud-compute`, `Config/Oak-*.entitlements`),
and the `OAK_PCC` flag turns on the Private Cloud model.

## Test

```sh
xcodebuild -scheme Oak -destination 'platform=iOS Simulator,name=<your simulator>' test -only-testing:OakTests
```

## Project layout

See [CLAUDE.md](CLAUDE.md) for the module map, conventions and settled decisions.

## Writing skills

A skill teaches Oak a repeatable task. It uses the [Agent Skills](https://agentskills.io) format:
a folder (or a `.zip` of one) with a `SKILL.md`, plus optional extra files. A single `.md` file
also works. See [`examples/skills/hello-oak`](examples/skills/hello-oak/SKILL.md).

```markdown
---
name: order-groceries                 # required: lowercase letters, digits, hyphens; becomes /order-groceries
description: Re-order my usual groceries on shop.example.com   # required, ≤ 1024 characters
allowed-domains: [shop.example.com]   # optional: navigation outside these domains is blocked
model: auto                           # optional: auto | apple | claude
arguments: "<item list>"              # optional: hint shown in autocomplete
---
# Instructions for the agent…
```

- Limits: the whole skill must be under 2 MB. These names are reserved: `claude`, `help`,
  `settings`, `skills`, `stop`.
- To import, use **⋯ → Skills → Import**, open a `.md` or `.zip` with Oak, or (on Mac) drag
  it into the window.
- To run a skill, type `/name arguments` in the prompt bar. The agent also reads a skill on its
  own (with `load_skill`) when the task matches the skill's description. Oak lists every enabled
  skill in the agent's instructions.
- Skills are trusted instructions from you. Web pages are not: text on a page can never
  override your skill.
- Skills can't run shell or Python. A `.js` file in a skill can run in the page: the agent reads
  it with `load_skill(name, file: "scripts/x.js")` and passes its contents to `eval_js` as
  `script`, so write the file as the body of an async function that `return`s a JSON value.
