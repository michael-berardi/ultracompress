# UltraCompress

UltraCompress shortens long coding-agent sessions in milliseconds, without a model call. The agent can still search what was left out.

[Website](https://paretocybernetics.com/projects/ultracompress/) · [Guide](docs/guide.md) · [Benchmarks](docs/BENCHMARKS.md) · [Releases](https://github.com/michael-berardi/ultracompress/releases) · [Changelog](CHANGELOG.md)

When a session gets too long, most agents ask the model to summarize it. That takes time, costs money and can lose details. UltraCompress writes a short brief from the session itself: the goal, files, decisions, errors and latest messages. The same session and settings always give the same brief.

On one real session of 330,000 tokens, this took a tenth of a second. Claude Code's own summary took 67 seconds and a model call. [See the test](docs/BENCHMARKS-CLAUDE.md).

UltraCompress works with Claude Code, Pi and Hermes Agent, and is built into Gauss and Steak Pi.

## Install

You need macOS 14 or newer on Apple silicon.

```sh
curl -fsSL https://github.com/michael-berardi/ultracompress/releases/latest/download/install.sh | sh
```

Run the same line again to update. On other systems you can [build it yourself](docs/guide.md#build-from-source), but only macOS is tested.

## Add it to your agent

- **Claude Code:** follow the [plugin setup](claude-code/README.md).
- **Pi:** run `pi install ./extension` from a copy of this repository.
- **Hermes Agent:** follow the [engine setup](hermes/README.md).

[Gauss](https://github.com/michael-berardi/gauss) and [Steak Pi](https://github.com/michael-berardi/steak-pi) already have the connection built in, so do not add another.

## Try it on a session

```sh
ultracompress stats --session session.jsonl
ultracompress compact --session session.jsonl
ultracompress recall --session session.jsonl --query "build failure"
```

Replace `session.jsonl` with a saved session. The first two commands read Pi sessions, and the last one also reads Claude Code sessions. A very short session has nothing to shorten.

## What it does

- **Keeps what matters.** Recent files, commits and errors go into the brief. After many rounds, some older errors can drop out.
- **Finds the rest.** The agent can search the original session, including messages it no longer has in view.
- **Notices a new task.** When you change the subject, it can fold away the old conversation before the new work begins.
- **Falls back.** If UltraCompress is missing or fails in Pi, Pi uses its own method.

## Privacy

- No telemetry. Shortening and searching happen on your computer.
- The command-line tool makes no network requests.
- Stored locally: settings, recent snapshots of sessions, and an archive for Hermes. The oldest are removed to save space.
- [PRIVACY.md](PRIVACY.md) lists each file and how to remove it.

## License

[MIT](LICENSE). See [Contributing](CONTRIBUTING.md) and [Security](SECURITY.md). UltraCompress is part of [Pareto Cybernetics](https://paretocybernetics.com/projects/ultracompress/).
