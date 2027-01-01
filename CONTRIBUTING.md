# Contributing

You can contribute by [trying one workflow](workflows/README.md). A pass, a failure, or a manual step all help. If you know a shortcut or a way to check the result, include it in your report. Two kinds of tips fit a workflow report. An **app tip** names a control or shortcut the app actually exposes. A **workflow tip** says how to reach or check a result, including any handoff between apps. One or two sentences is enough. If you tried the job with and without your tip, tell us whether it saved a step or corrected an error.

To contribute a guide, add one short UTF-8 `SKILL.md` to `skills/apps/<name>/` or `skills/workflows/<name>/` (up to 8 KiB). The folder name is what people search for in Settings. Include the app version, a sample task and how you checked it in the pull request. The Mac app bundles these files at build time. To try a guide before contributing, import it with **+** in **Settings → Experimental**, then choose it from the book in the task bar.

For a larger code change, open an issue first.

When updating the table, link the report, record the tested versions and say how the result was checked. Label an individual user report as such. If results differ across versions or setups, keep both. A test against a simulated app belongs in the test notes rather than a row claiming the real app works.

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
