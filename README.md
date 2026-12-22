# UltraCompress

[![Latest release](https://img.shields.io/github/v/release/michael-berardi/ultracompress?style=flat-square&label=release)](https://github.com/michael-berardi/ultracompress/releases/latest)
[![License: MIT](https://img.shields.io/badge/license-MIT-green?style=flat-square)](LICENSE)
[![Built with Clack](https://img.shields.io/badge/built%20with-Clack%200.5.2-111111?style=flat-square)](https://github.com/michael-berardi/clack)
[![Claude Code plugin](https://img.shields.io/badge/Claude_Code-plugin-D97757?style=flat-square)](#agent-adapters)

**Deterministic local session compaction in milliseconds — zero LLM calls, nothing lost.**

[Install](#install) · [First use](#first-use) · [Agent adapters](#agent-adapters) · [Representations and savings](#representations-and-savings) · [Privacy](#privacy) · [Benchmarks](docs/BENCHMARKS.md)

UltraCompress compacts coding-agent conversations into deterministic briefs
without a model call. A small native CLI builds the brief; adapters connect it to Pi,
Claude Code and Hermes Agent. Recall searches the original session on disk,
including messages no longer in the model's context.

## Install

macOS 14+ on Apple silicon:

```sh
curl -fsSL https://github.com/michael-berardi/ultracompress/releases/latest/download/install.sh | sh
```

The installer checks the archive's SHA-256, puts the binary in
`~/.ultracompress` and the command in `~/.local/bin`, without sudo. Run it again
to update; to remove, delete those two.

By hand: download `ultracompress-<version>-macos-arm64.tar.gz` and `SHA256SUMS`
from the [latest release](https://github.com/michael-berardi/ultracompress/releases/latest),
then run this in the download folder:

```sh
shasum -a 256 --ignore-missing -c SHA256SUMS
tar -xzf ultracompress-*-macos-arm64.tar.gz
mkdir -p ~/.local/bin && mv ultracompress ~/.local/bin/
ultracompress --version
```

The archive holds one binary and nothing else. It is Developer ID signed (not
notarized) and needs no Node.js, runtime or agent installation. Put
`~/.local/bin` on your `PATH`.

No other prebuilt binaries are published. Elsewhere, build from source; only
macOS on Apple silicon is tested.

### Build from source

Needs [Clack 0.5.2](https://github.com/michael-berardi/clack) and a C compiler
(the Xcode Command Line Tools on macOS). From a checkout:

```sh
clack test .
clack build --release
cp .clack-out/ultracompress ~/.local/bin/
```

The whole CLI is `src/main.cl`. The build writes one file,
`.clack-out/ultracompress`.

## Privacy

No telemetry, and the CLI makes no network request of any kind: compaction,
recall and snap frames all run on your machine. Stored locally, owner-only and
bounded: adapter settings, Pi snapshots and the Hermes recall archive. What is
stored and how to remove it: [PRIVACY.md](PRIVACY.md).

## First use

Inspect a Pi session, then compact it without image frames:

```sh
ultracompress stats --session session.jsonl
ultracompress compact --session session.jsonl --policy vcc --vision off
ultracompress recall --session session.jsonl --query "build failure"
```

Commands write JSON to stdout and errors to stderr. Compaction requires a safe
cut before a user turn; it can reject a session that has too little history.
`compact` and `stats` read Pi sessions. `recall` also reads Claude Code
transcripts. Adapters provide JSON input for other conversation formats.

## Auto-compress on unrelated task shift

`ultracompress auto-compress` (and dry-run `ultracompress topic-shift`) detects
deterministically — with zero LLM calls — when a new user prompt starts an
unrelated task where carrying the prior conversation verbatim wastes tokens.
When prior context exceeds the minimum token budget (default `1500` tokens) and
the new prompt has no continuation/anaphoric cues, shared file/symbol/repo
anchors, or active domain continuity, UltraCompress folds all prior turns
(`keep:0`) into a compact VCC brief before the new task runs while keeping the
full raw session searchable via `recall`.

```sh
ultracompress topic-shift --session session.jsonl --prompt "Write a Python CSV script"
ultracompress auto-compress --session session.jsonl --prompt "Write a Python CSV script"
```

Disable in adapters with `autoCompress.enabled: false` or
`ULTRACOMPRESS_AUTO_COMPRESS=0`.

## Agent adapters

- **Pi:** with Node.js 22.19+ and Pi 0.85.x or 1.0.4+, run `pi install ./extension`
  from a checkout. A missing or failing binary falls back to Pi compaction.
- **Claude Code:** see [plugin setup](claude-code/README.md). Function hooks
  require `CLAUDE_CODE_ENABLE_FUNCTION_HOOKS=1`; load the folder with
  `claude --plugin-dir ./claude-code`.
- **Hermes Agent:** see [engine setup and settings](hermes/README.md).

Do not load a standalone adapter if your host already bundles it.

## Representations and savings

| Representation | Purpose |
| --- | --- |
| VCC brief | Deterministic goal, file, decision, diagnostic, and transcript sections |
| Snap frames | Rasterized tool text for supported vision-capable provider paths |

The brief keeps the newest entries of every list (files, commits, failures)
and stays bounded over repeated compactions. Tool names are matched across
harnesses (`edit`, `Edit`, `patch`, `write_file`, `Bash`, `terminal`).
Attached images (screenshots a tool returned) are counted toward the size of
the kept tail from their pixel dimensions, so a screenshot-heavy session is
cut to the same budget as a text-heavy one.

Snap frames replace tool text only when line-aware economics clear the savings
margin; otherwise the original text stays in context. Fresh tool results remain
readable for the first model request that consumes them. Subsequent requests
may receive snap frames on supported vision providers; successful no-gain
decisions are memoized per session. Model switches re-evaluate vision eligibility.
Raw session history remains searchable with `ultracompress_recall`.

Older sessions can contain `uc:<hash>` original-output markers. They name
session-local cached text, not a codec; this release does not emit new markers.
Use raw-history recall to find the original after the old cache expires.

Local compaction makes no LLM call; that stage has no model API charge. Model
requests before and after compaction, image inputs, and retrieval still have
their normal provider costs.

If UltraCompress kept a long session moving without paying for summary calls, starring the repo helps others with the same problem find it. Rough edges → [open an issue](https://github.com/michael-berardi/ultracompress/issues).

## History and evidence

UltraCompress's recall command searches **one explicitly selected session
JSONL**, including records omitted from the active context. The Pi adapter
passes the current session file and actual branch tip, so tree navigation and
resume do not accidentally select the last-written sibling branch. No session
archive scan or automatic widening occurs. Claude Code transcripts are read
the same way: one file, whole.

- Default `scope:lineage` (Pi): the current path, including pre-compaction history.
- `scope:all`: all branches of that same session, **not all sessions**. The
  Claude Code plugin defaults to `all`, because lineage alone stops at the
  newest compaction boundary in a real transcript.
- `sessionFile`: explicitly select another session JSONL. For another file,
  lineage starts at its last recorded entry; the current session's tip is not
  reused. Missing files, broken lineage, and invalid selectors return errors.
- `role`, `toolName`, `afterEntry`, `beforeEntry`: narrow before ranking. Entry
  ranges are exclusive and refer to the selected scope's entry order.
- `perPage` (default 5, maximum 20), `snippetBytes` (default 1000; the host
  bridges pass 4000), and `maxOutputBytes` (default 12000) bound output. These
  are UTF-8 **byte** budgets, not token
  guarantees. The output budget covers complete result JSON, excluding the
  host's tool-transport wrapper. Excerpts may shrink to fit; metadata that
  cannot fit returns an error rather than silently dropping page members.
  Pages beyond the available results return an error, not repeated final-page hits.

Keyword results are ranked with BM25 (repeats saturate, long messages are
normalized) and weighted by how many of the query's terms a message matches.
Results include session identity, effective scope/tip, search count and entry
IDs. Prefer a narrow query and small page before explicitly widening.

```text
/ultracompress-recall collision contract role:toolResult toolName:bash perPage:3
/ultracompress-recall {"query":"release decision","sessionFile":"/path/other session.jsonl","scope":"all"}
```

The CLI requires `--session FILE` (Pi session or Claude Code transcript;
`--format auto|pi|claude`, default auto), with `--leaf ID` for an explicit tip,
`--scope lineage|all`, `--role`, `--tool-name`, `--after-entry`,
`--before-entry`, `--per-page`, `--snippet-bytes`, and `--max-output-bytes`.
Regex is explicit via `--regex` / tool `regex:true`; the command also accepts
`/pattern/`.

## Commands (Pi adapter)

| Command | Purpose |
| --- | --- |
| `/ultracompress` | Compact now; accepts `keep:N` and `policy:auto\|vcc\|snap` |
| `/ultracompress-recall <query>` | Current lineage only; `scope:all` adds branches in the same session; JSON options support an explicit other session |
| `/ultracompress-stats` | Show settings, policy, snapshots, and bridge status |
| `/snaps` | Inspect pre-compaction snapshots |

Agent tool: `ultracompress_recall` searches raw history, including turns
omitted from the active context. The Claude Code plugin registers the same
recall tool as `mcp__ultracompress__ultracompress_recall`.

## Configuration

The adapter creates `~/.pi/agent/ultracompress.json` with safe defaults:

```json
{
  "policy": "auto",
  "overrideDefaultCompaction": true,
  "smartKeepTail": true,
  "keepUserTurns": null,
  "ultracompressBin": "",
  "snap": {
    "enabled": true,
    "minChars": 6000,
    "placement": "nextUser",
    "providers": ["anthropic", "google"]
  },
  "snapshot": { "enabled": true, "maxCount": 10, "maxAgeDays": 14 },
  "summaryMaxBytes": 16384,
  "checkForUpdates": true,
  "debug": false
}
```

Pre-compaction snapshots are pruned to the newest `maxCount`, to `maxAgeDays` and to
64 MiB in total; they are owner-only and can contain session text (see [PRIVACY.md](PRIVACY.md)).
`summaryMaxBytes` is the size budget for the brief of an automatic compaction
(1024 to 65536). The CLI fits it by dropping the oldest transcript lines, so
the sections and the newest lines stay (`--summary-max-bytes` on the command
line). An explicit `/ultracompress` is never capped. The brief is deterministic, so
free-text compaction instructions are not used; the adapter says so once.

Set `overrideDefaultCompaction` to `false` to retain Pi's core compaction.
The UltraCompress binary can be configured explicitly. Provider image payloads
are not rewritten.

Existing `rapid-compact.json` settings and the legacy `rc` binary name remain
migration fallbacks. New installations use the UltraCompress names.

## Development

```sh
clack test .
clack verify .
clack build --release
cd extension
npm ci
npm run typecheck
npm test
```

Claude Code plugin checks (function hooks are early access, hence the switch):

```sh
CLAUDE_CODE_ENABLE_FUNCTION_HOOKS=1 claude plugin validate claude-code
CLAUDE_CODE_ENABLE_FUNCTION_HOOKS=1 claude plugin test claude-code
```

Hermes adapter checks (the second needs a Hermes Agent checkout and its interpreter):

```sh
python3 -m unittest discover -s hermes/tests -v
HERMES_AGENT_DIR=~/.hermes/hermes-agent <hermes python> -m unittest discover -s hermes/tests -v
```

The CLI is independent of Pi. Its JSON-in/JSON-out contract is usable by
other harnesses. Offline benchmark scripts are under `scripts/`; live benchmark
scripts make provider calls and are not required for ordinary unit testing.

## Why Clack

The CLI is written in [Clack](https://github.com/michael-berardi/clack), a small
systems language that compiles straight to a native binary. It replaced an
earlier Rust workspace; the commands and their JSON output are unchanged. What
that gives this project, measured with Clack 0.5.2 on an Apple silicon Mac
that was also doing other work (medians of 5, so expect less on an idle one):

- **One small binary.** The release build is 265 KiB and has no runtime to
  install, which is what a compaction hook that runs on every turn needs.
- **Fast builds.** A clean release build takes about 3.8 s with the cache off
  (`clack build --release --no-cache`), and a rebuild after an edit about 2.5 s.
- **No build tree.** The only output in the checkout is
  `.clack-out/ultracompress`. There is no `target/` directory to grow or clean.
- **Contracts beside the code.** Limits are written on the function they
  protect. For example, the token estimate declares
  `requires { ratio >= 2.0 && ratio <= 8.0 }` and `ensures { result <= chars }`.
  `clack verify .` reports `32 proved, 307 runtime checked, 7 unproved`:
  what the compiler cannot prove keeps its runtime check.

## Measurements and security

[Benchmark methods and historical results](docs/BENCHMARKS.md) and the
[compaction comparison](docs/BENCHMARKS-CLAUDE.md) describe their fixtures and
limitations. Private-session measurements are not reproducible from this
checkout alone and are not product-wide performance guarantees.

See [CONTRIBUTING.md](CONTRIBUTING.md), [SECURITY.md](SECURITY.md), and the
[MIT License](LICENSE). Keep raw sessions and credentials out of public issues.

---

**Works well with** [Gauss](https://github.com/michael-berardi/gauss) (minimal agent harness) · [Steak Pi](https://github.com/michael-berardi/steak-pi) (Pi subagents & compaction) · [Carl](https://github.com/michael-berardi/carl) (bot gateway) · [All projects →](https://github.com/michael-berardi)

Part of [Pareto Cybernetics](https://paretocybernetics.com/projects/ultracompress/): free, private, open-source tools for working with AI agents.
