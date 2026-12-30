# Contributing

Bug reports with the exact words you typed are the most useful help. For a larger change, open an issue first.

## Build and test

```bash
./install.sh                 # build, install in /Applications, open
(cd harness && cargo test)     # the harness
(cd app && swift test)       # the app; run install.sh once before
```

You need an Apple silicon Mac, [Rust](https://rustup.rs) and Apple's Command Line Tools (`xcode-select --install`). Xcode is not needed.

Before a pull request, also run `cargo fmt` and `cargo clippy --all-targets -- -D warnings` in `harness`. No test calls a model or moves the mouse, so try your change on a few real tasks too, and say in the pull request which ones.

## Where things are

| | |
|---|---|
| `app/` | The Mac app (Swift): the bar, the settings, reading the app in front, doing the steps |
| `app/Sources/Hansom/Worker.swift` | One task from start to end, pausing, asking you |
| `app/Sources/Hansom/Agents.swift` | Tasks from other agents, over MCP |
| `harness/` | A small Rust program the app starts: asks the model, checks each step, puts them in order |
| `harness/src/harness.rs` | The loop |
| `harness/src/gate.rs` | Which steps ask you first |
| `harness/src/prompt.txt` | What the model is told |

The two talk over a pipe, one JSON message per line.

## Rules

- **No recorded clicks and no notes about single sites.** Hansom works each task out from the screen.
- **Ask only before harm**: deleting, sending, paying, signing in. A question about an ordinary step is a bug, and so is a missing question about a harmful one.
- **Nothing new leaves the Mac.** No telemetry, no other servers.
- **Small.** A change that removes code is as welcome as one that adds a feature.
