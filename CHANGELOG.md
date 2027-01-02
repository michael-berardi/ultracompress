# Changelog

## 0.10.17 - 2027-01-02

- Rebuilt and verified on Clack 0.11.0. The commands work as before.

## 0.10.16 - 2027-01-01

- Rebuilt and verified on Clack 0.10.13 (fixing borrowed-view use-after-free in `splitn`/`rsplitn` and view-returning calls). The commands work as before.

## 0.10.15 - 2026-12-29

- Rebuilt and verified on Clack 0.10.12. The commands work as before.

## 0.10.14 - 2026-12-29

- Rebuilt and verified on Clack 0.10.11. The commands work as before.

## 0.10.13 - 2026-12-28

- Rebuilt and verified on Clack 0.10.10. The commands work as before.

## 0.10.12 - 2026-12-25

- Rebuilt on Clack 0.10.0. The commands work as before.

## 0.10.11 - 2026-12-25

- Rebuilt on Clack 0.9.0. The commands work as before.

## 0.10.10 - 2026-12-23

- Rebuilt on Clack 0.6.2. Decimal numbers are rounded after each step again, as before Clack 0.6. The commands are the same.

## 0.10.9 - 2026-12-23

- Rebuilt on Clack 0.6.1. The commands and their output are the same.

## 0.10.8 - 2026-12-22

- Rebuilt on Clack 0.5.3. Nothing else changed.

## 0.10.7 - 2026-12-22

- Rebuilt on Clack 0.5.2. The program no longer contains the folder of the
  machine it was built on.

## 0.9.0 - 2026-12-13

- **Automatic topic-shift compression (`ultracompress auto-compress`, `ultracompress topic-shift`, `crates/ultracompress-core/src/topic_shift.rs`).** Adds deterministic two-sided topic-shift detection that folds stale prior context (`keep:0`) into a compact VCC brief with lossless recall whenever a new prompt starts an unrelated task and saves at least 25% tokens. Tuned across 500 adversarial cases to 0.00% false-positive rate (290/290 TN) and 98.1% recall (206/210 TP).
- **Pi extension 0.8.0 (`extension/src/auto-compress.ts`, `extension/index.ts`).** Automatically compresses unrelated prior context on `before_agent_start` (with native `ctx.compact` plus virtual compaction fallback below Pi's `keepRecentTokens` floor) and emits `ultracompress:auto_compact`.
- **Hermes adapter 0.7.0 (`hermes/ultracompress/__init__.py`).** Adds `auto_compress` settings and `auto_compress_turns()` using `ultracompress auto-compress` with automatic archive retention for recall.

## 0.8.3 (2026-11-27) — Privacy documentation split and local-data retention

CLI and core 0.8.3; Pi adapter 0.7.1, Claude Code plugin 0.6.2 and Hermes
engine 0.6.2. This is the first version above the published v0.8.1; the
never-tagged intermediate 0.8.2 work is folded into this entry.

- A successful self-update now writes `<binary>.previous.json` beside the
  rollback copy, recording the installed version and one Unix second. The
  replacement binary's first successful command removes the copy and sidecar;
  otherwise the copy expires seven days after the swap. A copy found without a
  sidecar gets a new clock when first observed, never from the old binary's
  mtime; `update --rollback` drops the sidecar and `update --clean` removes both.
- The same successful-command path sweeps interrupted swap (`.next`,
  `.rollback`) and state `.tmp` files after an hour. The update check
  itself is unchanged: one anonymous HTTPS GET at most daily, with clear
  opt-outs; no telemetry and no changes to its gates, cache format or notices.
- [PRIVACY.md](PRIVACY.md) is the single detailed privacy statement, with a
  table of every local write, its contents, permissions, lifetime and deletion
  command. The README keeps a short summary and the Claude Code and Hermes
  READMEs link the detail. The text matches the merged code's `curl` check,
  `update-check.json`, and Pi's configurable snapshot limits (10 files, 14 days
  and 64 MiB by default).
- Regression tests cover the sidecar, observed copies, the debris sweep and the
  documentation split; the three adapters carry their own one-patch bumps for
  the changed README and retention constants.

## 0.8.1 (2026-11-26) — Commit subjects, named exceptions, sharper recall excerpts

CLI and core 0.8.1; the adapters are unchanged.

- **Commits.** A commit made with `-am`, `--message`, a heredoc message or a
  multi-line message was listed as the raw command line (or cut mid-word). The
  brief now lists the subject line for each of those forms.
- **Key Facts** keep a line that names an exception (`TypeError: ...`,
  `ValueError: ...`); it needed a numeric error code before.
- **Recall excerpts** are placed on the rarest matched term. In a long log the
  excerpt used to start at the first common word, so the line with the id you
  searched for was often outside it. Ranking is unchanged (same hit rates).

## 0.8.0 (2026-11-26) — Update notice, verified self-update, private local storage

CLI and core 0.8.0, Pi adapter 0.7.0, Hermes engine 0.6.1. The Claude Code
plugin (0.6.1) is unchanged apart from a privacy note in its README.

Updates

- After an interactive command, the CLI says when a newer stable release
  exists, at most once a day per version, in two lines on stderr. The check is
  one anonymous GET to the public GitHub release record, at most once every 24
  hours, in a background process. Hooks, pipes, JSON output, `CI`, Claude Code
  and `ULTRACOMPRESS_NO_UPDATE_CHECK=1` never see a notice or start a check.
- `ultracompress update` installs the new release after checking its SHA-256
  against the release's `SHA256SUMS` and running the new binary once. The old
  binary is kept as `<binary>.previous` for `update --rollback` and removed
  after the new version has run once (7 days at most); downloads are deleted on
  success and on failure.
- `update --check` (exit 0, 10 or 1 with the cause), `update --skip`,
  `update --auto on|off|status` (automatic installs, off by default) and
  `update --clean` (removes the update files when uninstalling). Homebrew and
  `cargo install` copies are upgraded with their own command.
- Pi adapter 0.7.0: a footer line in interactive sessions and
  `/ultracompress-update` (`check`, `skip`, `auto on|off|status`);
  `checkForUpdates: false` hides the line.
- New [docs/updates.md](docs/updates.md).

Privacy

- New [PRIVACY.md](PRIVACY.md): the update check, installers, what your model
  provider receives, and every local file with its location, limit and how to
  delete it. The README keeps a short summary; the Claude Code and Hermes
  READMEs gained a privacy note.
- Pi snapshots and settings use `0700` directories and `0600` files, and a
  loose pre-existing snapshot directory is tightened. Snapshot retention also
  keeps the total within 64 MiB, dropping the oldest first (the newest is kept
  even if it alone is larger), on top of `maxCount` and `maxAgeDays`.
- Pi's optional debug dump moved from a shared temp-folder file to one
  overwritten `0600` file in the private state directory
  (`~/.local/state/ultracompress`, or `$XDG_STATE_HOME`).
- Hermes 0.6.1: the raw recall archive uses a `0700` directory and a `0600`
  file and keeps the newest whole entries within `archive_max_bytes` (64 MiB by
  default). Entries are split on newlines only, so text holding U+2028 is never
  cut, and the newest entry is always kept.
- Regression tests reject telemetry packages and endpoints, allow exactly one
  network endpoint (the update check), and check checksum-verified installers,
  private storage and bounded retention.

## 0.7.1 (2026-11-26) — The summary budget keeps the newest lines

- `compact` takes a size budget for the brief (`--summary-max-bytes`, or
  `summaryMaxBytes` on stdin) and fits it by dropping the oldest transcript
  lines. Before, a brief over the host's limit was cut at the end, which
  removed the newest transcript lines: the ones the next turn needs. On a
  recorded 20 MB session the brief was 17,536 bytes against a 16,384 limit;
  it is now 16,160 with every section and the last line intact.
- Pi adapter 0.6.1 and Claude Code plugin 0.6.1 pass their budget to the CLI
  for automatic compaction (the old end cut stays as a fallback for an older
  binary). Explicit compaction is still never capped.

## 0.7.0 (2026-11-26) — Audit: image-aware cuts, better recall ranking, adapter fixes

Measured on the same inputs before and after (0.6.5 against 0.7.0); method and
numbers are in [docs/BENCHMARKS.md](docs/BENCHMARKS.md).

Core

- **Images count.** A screenshot a tool returned has no characters, so the size
  estimate treated it as free and the kept tail could hold far more than its
  budget. Images are now estimated from their pixel size (header only; the
  payload is never decoded or copied). On a recorded 337-message session with
  133 screenshots the estimate went from 74,840 to 196,773 tokens against
  187,250 measured by the provider, and the kept tail from 179 messages to 57.
- **Recall ranking.** Keyword recall uses BM25 with a term-coverage weight.
  First-result accuracy on recorded sessions rose from 74.3% to 90.3% (288
  samples) and from 77.2% to 89.6% on a held-out set (193 samples); top-5 from
  96.2% to 97.9% and 99.0% to 100%.
- **Less memory.** Session files are read line by line and image payloads are
  cut to their header as they arrive. Peak memory on a 58 MB session: compact
  129 MB to 37 MB, recall 73 MB to 17 MB, stats 129 MB to 44 MB. Speed is
  unchanged or better (compact 40 ms to 20 ms).
- **The brief keeps the newest work.** File lists kept the alphabetically first
  24 entries and failures the first 8 seen; both now keep the newest. Screenshot
  reads are not listed as files, and a file that was edited is listed once.
- **Tool names from every harness.** `Edit`, `Write`, `Read`, `Bash`, `patch`,
  `write_file`, `terminal` and similar are recognised, so the files and commits
  sections are no longer empty outside Pi.
- **Fewer false failures and facts.** "Outstanding Context" required only the
  substring `error`, so search results and source listings were reported as
  failures; it now needs a line shaped like a diagnostic. Key Facts no longer
  accept dates, CSS classes or checklist prose as error codes.
- **Bounded over repeated compactions.** Sticky sections are capped after each
  merge, and a later window no longer adds a second "goal".
- `transform` lists every block it examined and left as text in `no_gain`.
- Snap frame headers use ASCII; the box-drawing characters had no glyph and
  rendered as `??`.
- Crate metadata points at the real repository.

Pi adapter 0.6.0

- **Snap frames were sent without image data.** The adapter read `pngBase64`
  while the CLI writes `png_base64`, so the archived text was replaced by an
  empty image. Fixed, with an end-to-end test against the real binary; a block
  is now left untouched whenever its frames cannot be delivered.
- A block the CLI left as text is remembered, and the CLI is not started at all
  for a text-only model or the `vcc` policy. Before, every such block was
  re-sent on every model request.
- A locally successful compaction is always applied; the "no estimated gain"
  cancel could leave a full context uncompacted.
- Snapshot retention (`snapshot.maxCount`, `snapshot.maxAgeDays`), a summary cap
  for automatic compaction (`summaryMaxBytes`), calibration reset per session,
  working debug output, the real version in `/ultracompress-stats`.

Claude Code plugin 0.6.0

- A second compaction passes the earlier brief back as the previous summary, so
  its files, commits and facts merge instead of being summarized again.
- One 30-second budget for the whole compaction instead of 30 seconds per
  attempt; compact-all no longer runs the binary twice.
- Recall honours `maxOutputBytes` up to 32000 (it always failed above 12000),
  and an explicit `sessionFile` must be an existing `.jsonl` file.

Hermes engine 0.6.0

- The brief records which files were written or edited and which commits were
  made; those tool calls were dropped before reaching the CLI.
- The window is archived before the CLI runs, so a failure never loses history.
- Hermes' own `compression.threshold` is honoured when the plugin setting is
  unset; an empty window stays local instead of calling the model; recall can
  page and reports total hits.

## 0.6.5 (2026-11-15) — CLI option validation

- Reject invalid `--vision` values with exit status 2 instead of silently choosing
  automatic image eligibility. Valid modes remain case-insensitive; compaction
  output for valid options is unchanged.
- Align the Hermes manifest with its runtime version (0.5.0) and correct adapter repository links.
- Shorten setup instructions, separate CLI installation from adapter installation,
  and correct release-signing requirements.


## 0.6.4 (2026-11-12) — Windows Path fix

- The Windows installer read the user Path with its `%VAR%` entries already expanded and wrote it back as a plain string,
  so a stock entry such as `%USERPROFILE%\AppData\Local\Microsoft\WindowsApps` was permanently hard-coded and the value
  lost its expandable type. It now edits the registry value without expanding it, keeps its existing type, and treats the
  bin folder as present when an entry matches it literally or after expansion. This is fixed.
- The Windows installer was tested under PowerShell 7 on Linux, not yet on a Windows machine.
## 0.6.3 (2026-11-12) — README links

- README: real owner in install, badge and clone links; neutrality test allows the repo's own URL.

## 0.6.2 (2026-11-11) — Installer fixes

- The Windows installer wrote its `.cmd` shim with an absolute path in ASCII. With `ULTRACOMPRESS_BIN_DIR` outside the
  install folder the shim pointed at nothing and the installer failed after installing the program; a non-ASCII profile
  name turned into `?`. The shim now uses a relative path when it sits in the install folder and otherwise the absolute
  path in the console code page, and the installer refuses a path that code page cannot hold instead of writing `?`.
- Both installers now write a marker line in the shim and never overwrite an `ultracompress` they did not write; they say
  so in one line and leave it alone. A shim from 0.6.1 still counts as theirs.
- `install.ps1` runs inside a function and leaves no preferences or variables in your session, hides the slow download
  progress bar, resolves relative and `/`-style folder overrides, and runs native commands so that a stderr line cannot
  abort the install on Windows PowerShell 5.1.
- `scripts/build-release-cross.sh` reads `ssh://git@github.com/...` remotes and requires a plain `owner/repo` name.
- The Windows installer was tested under PowerShell 7 on Linux, not yet on a Windows machine.

## 0.6.1 (2026-11-11) — Installers that run

- The `install.sh` and `install.ps1` attached to 0.6.0 refused to run with "this is a source template". The release
  build writes the repository address into the installers, and it also rewrote the check that detects an unstamped
  copy, so the check always fired. The check now looks for the shape of the unreplaced placeholder, the build fails
  if stamping touches it, and the installer test runs a release copy without an address override.

## 0.6.0 (2026-11-11) — One-line installers, Linux and Windows binaries

- One-line installers for macOS, Linux and Windows: `scripts/install.sh` and `scripts/install.ps1`,
  attached to each release. They verify the download's SHA-256 before installing, put `ultracompress`
  on your PATH without sudo or profile edits, and re-running upgrades in place.
- Linux (x86_64 and arm64, statically linked musl) and Windows (x86_64) binaries are now published as
  release downloads, built by `scripts/build-release-cross.sh` in a native arm64 Rust container
  (cross-compilation, no emulation). The signed macOS flow in `scripts/release.sh` is unchanged.
- `scripts/test-install.sh` exercises the installers against a local release base on macOS, in an
  Ubuntu container and under PowerShell 7 on Linux, including upgrade and corrupted-archive refusal.

## 0.5.1 (2026-11-10) — Universal macOS download

CLI/core 0.5.1. Pi adapter 0.5.0, Claude Code plugin 0.5.0 and Hermes adapter 0.1.0 are unchanged.

- The macOS CLI is one universal (arm64 + x86_64) binary in `UltraCompress-macos-universal.zip`,
  Developer ID-signed and notarized. It replaces the arm64-only zip.
- The `.pkg` installer is no longer published. It carried the same CLI and only copied it to
  `/usr/local/bin`; copy the binary from the zip into your `PATH` instead.
- `scripts/release.sh` builds both architectures from the same locked source and no longer needs
  the installer signing identity or package identifier.
- The README has a Download section at the top with the direct macOS link.

## 0.5.0 (2026-11-01) — Provider-neutral shipped files

CLI/core 0.5.0, Pi adapter 0.5.0, Claude Code plugin 0.5.0, Hermes adapter 0.5.0.

UltraCompress ships no built-in model, provider preference, fallback chain, paid-route
grant or personal name. Every shipped file now carries neutral placeholders or requires
the operator to name the model:

- Documentation and install commands use `your-github-username` instead of the
  maintainer's GitHub handle; the plugin author is the neutral `Alex`.
- Benchmark scripts no longer default to a built-in model: `AB_MODEL` and `BENCH_MODEL`
  must be set, and the scripts fail with a message naming the variable when they are
  not. Benchmark documentation and report text use neutral wording.
- `tests/test_neutrality.py` scans shipped source and documentation for model ids,
  provider preferences and personal names. It fails on 0.4.2's tree and passes now.
- No product behaviour changed: compaction, snap frames, recall, settings and the
  Claude Code hook are unchanged.

## 0.4.2 (2026-10-13) — Development dependency security updates

CLI/core 0.4.2, Pi adapter 0.4.0, unchanged Claude Code plugin 0.4.0 and
Hermes adapter 0.1.0.

- Updated the Pi adapter development host to Pi 1.0.4, which includes patched
  `undici` 8.10.2 and `brace-expansion` 5.0.12; also updated `source-map-js`
  to 1.2.2. The adapter now declares tested Pi 1.0.4+ support while retaining
  its existing Pi 0.85.x compatibility range.
- Diagnostic retention, snap frames, recall and adapter behavior are unchanged
  from 0.4.1. The adapter's root development install passes `npm audit` with
  zero reported vulnerabilities; this does not update an independently
  installed Pi host.

## 0.4.1 (2026-10-13) — Bounded diagnostic retention

CLI/core 0.4.1, unchanged Claude Code plugin 0.4.0 and Pi adapter 0.3.0,
Hermes adapter 0.1.0.

- Diagnostic extraction no longer skips every tool output over 20,000 bytes.
  A bounded head/tail scan retains literal error codes from long logs, including
  TypeScript and npm diagnostics. Recent long-log diagnostics take priority;
  code-prefixed and timestamped log reads remain recognized. Fact counts and
  line lengths remain capped; omitted detail remains searchable through
  raw-history recall.
- Added matched baseline/candidate diagnostic fixtures and a hash-verified,
  frozen-input corpus comparison. Benchmarks bound individual subprocesses
  and report excluded oversized inputs and failed operations.
- Inspired by context-mode's explicit diagnostic events. No new dependencies,
  database, proxy, or inference that an earlier error was resolved.

- New Hermes Agent context engine under `hermes/` (adapter 0.1.0, tested with
  Hermes Agent 0.21.5). It subclasses Hermes' `ContextCompressor` and replaces
  only the summary step with `ultracompress compact`: a deterministic brief of
  the conversation, verbatim excerpts of the agent's replies and Hermes' own
  deterministic sections, carried forward across compactions. Compaction fires
  at the configured threshold (30% by default) instead of Hermes' 75% floor for
  windows under 512k. Condensed turns go to a private Pi-format archive per
  session, searched by the `ultracompress_recall` tool. A missing or failing
  binary falls back to Hermes' built-in summary with one log line; `mode:
  builtin` restores stock behaviour. On one real 190k-token session: 0.05 s
  instead of 46.8 s, 4 of 5 facts from the summary versus 3.5, 5 of 5 with
  recall.

## 0.4.0 (2026-09-27) — UltraCompact removed

CLI/core 0.4.0, Claude Code plugin 0.4.0, Pi adapter 0.3.0.

- Removed the optional UltraCompact integration.

- Claude Code plugin: compaction no longer drops messages when the kept tail
  has to move forward to a clean user message. Previously everything between
  the binary's cut and that message, typically a tool result plus a
  requirement the user typed with it, appeared in neither the summary nor the
  kept tail. The hook now summarizes exactly the messages it does not keep.
- `ultracompress stats` lists roles in a fixed order; the per-role breakdown
  previously varied between identical runs.

## 0.3.0 (2026-09-23) — Claude Code plugin and transcript recall

Includes **CLI/core 0.3.0**, the **Claude Code plugin 0.3.0** and the unchanged
**Pi adapter 0.2.2**. Measured against Claude Code's built-in compaction on two
real sessions: 65 ms instead of 23–52 s, no summary model call, and 12 of 12
edited files recovered with recall ([docs/BENCHMARKS-CLAUDE.md](docs/BENCHMARKS-CLAUDE.md)).

- New standalone Claude Code plugin under `claude-code/`: a drop-in function
  hooks plugin (`session.compact` + recall tool `mcp__ultracompress__ultracompress_recall`)
  that replaces Claude Code's compaction summarizer with the local binary — no
  model call for the summary — and falls back to stock compaction with one log
  line whenever the binary is missing, fails, times out (30 s), or yields no
  clean cut. Binary lookup: `$ULTRACOMPRESS_BIN`, `~/.local/bin/ultracompress`,
  `~/.ultraterm/bin/ultracompress`, `/opt/homebrew/bin/ultracompress`,
  `/usr/local/bin/ultracompress` (first regular file wins). Tested with
  `claude plugin validate` / `claude plugin test`; install and uninstall are
  documented in `claude-code/README.md`. UltraTerm users already have this
  plugin built in and should not load both copies.

- `ultracompress recall` reads Claude Code transcripts (`~/.claude/projects/**/*.jsonl`)
  natively — no converters. Records are keyed by `uuid` and parented by
  `parentUuid`; `tool_use` blocks map to tool calls and `tool_result` blocks
  to tool results with the tool name resolved from the originating call;
  sidechain records are skipped and meta records stay as unsearchable chain
  nodes. Records written before compactions remain searchable; lineage
  follows the parent chain from the newest non-sidechain leaf and crosses
  compact boundaries through `logicalParentUuid` (a boundary re-anchor that
  points back into the preserved post-boundary chain is cut, not failed).
- New `--format auto|pi|claude` flag, default `auto`: detection keys on the
  Pi `type:"session"` header vs Claude record shapes. Explicit `pi` keeps the
  previous parser and its strict errors byte for byte; `--leaf` accepts a
  Claude uuid.
- Claude parsing streams line by line and is fault-tolerant: malformed lines
  are skipped and reported as a counted warning (result `warnings` field plus
  a stderr note) instead of aborting; duplicate uuids keep the first record.
- ISO 8601 record timestamps map to epoch seconds on hits. No new
  dependencies, wire-format breaks, or behavior changes for Pi sessions.
## Extension 0.2.2 / CLI 0.2.1 — avoid repeated work and immediate retrieval

- All fresh tool results, not only reads, remain readable until their first
  consuming model request. Historical results remain eligible for transforms.
- Deduplicate identical candidates within a request. Memoize the CLI's explicit
  successful no-gain decisions in a bounded session cache; transient failures
  and legacy responses without this metadata remain retryable.
- Codec-j ties skip the redundant source-token counting subprocess. Failed
  encodes are no longer memoized as successful no-gain decisions.
- Re-evaluate vision eligibility when models change, preventing stale cached
  image transforms from being sent to text-only models.
- Honor adapter JSON settings at the CLI boundary (codec binary/opt-out,
  thresholds, keep-tail policy, model vision and previous summary). Previously
  most were silently ignored. Explicit CLI options retain precedence; regression
  tests exercise the real process boundary and summary carry-forward.
- Include the previous summary in pre-compaction token estimates. Cancel
  non-beneficial compaction in the Pi adapter without invoking a paid core
  fallback. Estimates remain estimates, not provider-billed savings.
- No new dependencies, model calls, persistent payload stores, or wire-format
  changes. The optional transform response field `no_gain` is backward compatible.

## Extension 0.2.1 — streaming snapshots and stdin on oversized sessions

- Pre-compaction snapshots are written by streaming JSON to disk entry by
  entry (`writeSnapEntries`). Serializing the whole session with one
  `JSON.stringify` threw `RangeError: Invalid string length` once the
  payload crossed V8's ~512 MiB max string length, silently disabling the
  safety net on very large sessions. A single entry beyond the limit is
  replaced by a placeholder so the snap file stays valid JSON; partial
  files are removed on failure.
- Compaction stdin is streamed to the UltraCompress process leaf by leaf
  (`streamJsonTo`) with the same root cause fixed; a failing serialization
  still fails with the `stdin write failed:` prefix instead of crashing,
  and an early child exit can no longer surface EPIPE as an unhandled
  stdin error. Child stdout/stderr accumulation is capped so parse-side
  string limits cannot be hit either.
- The streamed stdin writer follows the JSON.stringify serialization
  algorithm: toJSON invoked exactly once with the property key, property
  values read lazily so hooks can mutate the parent, callable objects
  honor their toJSON before omission rules, boxed Number/String/Boolean
  (and subclasses) unbox via the prototype chain, Symbol.toStringTag
  cannot spoof wrapper detection, bigints throw TypeError like native.
- Regression coverage: payloads and snapshots beyond V8's max string
  length round-trip byte-identically to `JSON.stringify` output, plus a
  seeded differential fuzz against native JSON.stringify and adversarial
  toJSON/mutation/wrapper/Symbol.toPrimitive cases.

## 0.2.0 — explicit session scope and bounded recall

- Recall uses the actual current branch tip; all-branch search stays inside one
  selected session, and another session requires an explicit file path.
- Role/tool and exclusive entry-range filters narrow search before ranking.
- Bounded pages, UTF-8 excerpts and complete result JSON budgets; invalid
  selectors fail closed instead of implicitly widening.
- Fresh explicit reads are not archived before the model can first consume
  them, avoiding an immediate archive/retrieve round trip. Older reads remain
  eligible. No universal whole-session token saving is claimed.
- CLI/tool/command propagation and synthetic branch, isolation, Unicode,
  pagination and budget regression coverage.

## 0.1.0 — initial release

- VCC engine: deterministic section briefs (goal, files & changes, commits,
  key facts, outstanding context, preferences) + rolling transcript, bounded
  sticky merge across successive compactions
- Snap engine: content-adaptive PNG frames (p90 line-length shapes), line-aware
  worthwhileness economics (≥25% block savings required), deterministic bytes
- Policy engine: vision provider gating, smart keep-tail, split-turn budget cuts,
  oversized-tail rescue
- Lossless recall: ranked OR/regex search over raw session JSONL (~10 ms)
- Pi extension: compaction hook, live context transforms, `/ultracompress` ·
  `/ultracompress-recall` · `/ultracompress-stats` · `/snaps` commands,
  `ultracompress_recall` tool, pre-compaction
  snapshots, z.ai payload adapter, fallback-first failure posture
- Benchmarks: offline (9 real sessions), recall quality (72 facts), live
  three-stack comparison vs stock Pi and OMP snapcompact
