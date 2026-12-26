# UltraCompress

Compact 330,000-token coding-agent sessions in 96 milliseconds — for $0, with every dropped detail still searchable.

**703× faster than Claude Code's built-in compaction** (96 ms vs. 67.5 seconds). **98.6% context reduction** with zero LLM calls. **100% hit@5 recall** on held-out sessions.

[Website](https://paretocybernetics.com/projects/ultracompress/) · [Claude Code Benchmark](docs/BENCHMARKS-CLAUDE.md) · [Offline Benchmarks](docs/BENCHMARKS.md) · [Guide](docs/guide.md) · [Releases](https://github.com/michael-berardi/ultracompress/releases) · [Changelog](CHANGELOG.md)

Claude Code took 67.5 seconds to compact a 330,000-token session. UltraCompress took 96 milliseconds and kept the entire transcript searchable. It runs locally with deterministic extraction — producing a tight brief of goals, touched files, decisions, errors, and recent turns while indexing the original transcript for instant recall.

Works with **Claude Code**, **Pi**, and **Hermes Agent**, and ships built into **[Gauss](https://github.com/michael-berardi/gauss)** and **[Steak Pi](https://github.com/michael-berardi/steak-pi)**.

## Benchmarks

### 1. Real 329,802-token Claude Code session (December 21, 2026, Apple silicon)

Identical uncompacted session copied to fresh session IDs, measured stock via Claude Code's own `compactMetadata`:

| Method | Context before → after | Compaction time | Model calls |
|---|---:|---:|---:|
| **UltraCompress 0.10.6** | **329,802 → 4,553 tokens** (98.6% cut) | **96 ms** | **0 ($0)** |
| Claude Code 2.1.354 built-in | 329,802 → 12,344 tokens | 67.5 s (**703× slower**) | 1 |

Direct CLI compaction on the same transcript took a median of **60.7 ms** across 5 runs. [Full Claude A/B method and limits](docs/BENCHMARKS-CLAUDE.md)

### 2. Local speed, memory, and recall accuracy

- **90.3% hit@1 / 97.9% hit@5** on 24 real sessions (1.5–40 MB) and **89.6% hit@1 / 100.0% hit@5** on 18 held-out sessions when retrieving compacted-away tool outputs.
- **20–30 ms and 15–37 MB peak RSS** to compact or search 20–58 MB transcripts — including sessions carrying 56 MB of base64 screenshots. [Full benchmark suite](docs/BENCHMARKS.md)

## Why UltraCompress

- **Zero wait, zero token burn:** Deterministic local compaction finishes in tens of milliseconds without touching an API.
- **Nothing is permanently lost:** Your agent can query the full original transcript on demand to recover exact logs, diffs, or decisions removed from the active window.
- **Automatic topic-switch folding:** Detects when you move to a new task and folds away unrelated history before context bloats.
- **Accurate image-aware token sizing:** Accounts for embedded screenshots so sessions do not hit surprise context overflows.
- **Safe fallback:** In Pi, if UltraCompress is absent or errors, Pi automatically falls back to its built-in compaction.

## Install

Requires macOS 14+ (Apple silicon) or Linux (x86-64 / ARM).

```sh
curl -fsSL https://github.com/michael-berardi/ultracompress/releases/latest/download/install.sh | sh
```

Re-run the same command to update. Connect your agent:

- **Claude Code:** [Plugin setup](claude-code/README.md)
- **Pi:** Run `pi install ./extension` from a clone of this repository
- **Hermes Agent:** [Engine setup](hermes/README.md)
- **[Gauss](https://github.com/michael-berardi/gauss) and [Steak Pi](https://github.com/michael-berardi/steak-pi):** Built in — no extra setup needed

## Try it on a session

```sh
ultracompress stats --session session.jsonl
ultracompress compact --session session.jsonl
ultracompress recall --session session.jsonl --query "build failure"
```

Replace `session.jsonl` with a saved transcript (`stats` and `compact` read Pi sessions; `recall` reads both Pi and Claude Code transcripts).

## Compatibility and limitations

- Windows binaries were retired after 0.9.0; current releases target macOS Apple silicon and Linux.
- The Claude Code A/B test measured one real 330K-token session on a single busy Apple silicon Mac; post-compaction task accuracy was not benchmarked in that run. Very short sessions have nothing to compact.

## Privacy

- Zero telemetry. All compaction, indexing, and recall run locally on your machine.
- The `ultracompress` CLI makes zero network requests.
- Stores only local settings, recent session snapshots, and Hermes archives, with automatic rotation to bound disk use.
- Every local file and cleanup path is listed in [PRIVACY.md](PRIVACY.md).

## License

[MIT](LICENSE). See [Contributing](CONTRIBUTING.md) and [Security](SECURITY.md). Built at [Pareto Cybernetics](https://paretocybernetics.com/projects/ultracompress/).
