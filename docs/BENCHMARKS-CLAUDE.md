# UltraCompress vs Claude Code's built-in compaction

**Bottom line:** on a real 330,000-token Claude Code session, UltraCompress made
room in 96 ms. Claude Code's own compaction took 67.5 seconds and a model call.

## Result

Measured 2026-12-21 on an Apple silicon Mac with UltraCompress 0.10.6 (Claude
Code plugin 0.6.2, as shipped in that release), Claude Code 2.1.354 and Claude
Sonnet 5.5. Tokens and times are Claude Code's own `compactMetadata` for each
compaction.

| Arm | Context before → after | Compaction time | Model calls to compact |
| --- | --- | --- | --- |
| Claude built-in | 329,802 → 12,344 | 67.5 s | 1 |
| UltraCompress | 329,802 → 4,553 | 96 ms | 0 |

Running `ultracompress compact` directly on a copy of the transcript took a
median of 60.7 ms over five runs (38.2 to 115.3).

## Method

1. Pick a real Claude Code session that has never been compacted. Copy it under
   a new session id for each arm, so both start from the same history.
2. Resume the copy in a detached terminal with `claude --resume <id> --model
   claude-sonnet-5-5 --no-chrome --permission-mode manual --setting-sources
   project,local`, in a folder Claude Code already trusts, and run `/compact`.
   `--setting-sources` leaves out the user's own settings and plugins.
3. The built-in arm adds `--settings '{"disableAllHooks":true}'`. The
   UltraCompress arm adds `--plugin-dir` with the plugin from tag v0.10.6, and
   sets `CLAUDE_CODE_ENABLE_FUNCTION_HOOKS=1`, which the plugin needs.
4. Read `preTokens`, `postTokens` and `durationMs` from Claude Code's
   `compact_boundary` record, and check the debug log to confirm which arm
   compacted.

`scripts/claude-ab/` holds the harness.

## Limits

- One session, one run for each arm, one machine. Treat the ratio as indicative.
- A second session was run and left out: the user's settings and another plugin
  were loaded in its UltraCompress arm, so it was not a stock comparison.
- The session was recorded with Claude Opus 5.5 and compacted with Sonnet 5.5.
- The machine was busy (load average about 36 to 43 on 18 cores), which can slow
  local timings. Built-in time also varies with network and service load.
- What each arm remembers afterwards was not measured in this run. The recall
  figures from September belong to UltraCompress 0.3.0 and have been removed.
