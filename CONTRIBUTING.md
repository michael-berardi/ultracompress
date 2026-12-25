# Contributing

Issues and focused pull requests are welcome.

## Development

Requirements: [Clack](https://github.com/michael-berardi/clack) (the version in the [guide](docs/guide.md#build-from-source)),
Python 3.11+, and Node.js 22.19+ with Pi 0.85.x or 1.0.4+ for extension smoke tests.

```bash
clack test --release .
python3 -m unittest discover -s tests
ULTRACOMPRESS_REFERENCE=/path/to/last/ultracompress tests/clack_parity.sh

cd extension
npm ci
npm audit
npm test
npm run typecheck
```

`ULTRACOMPRESS_REFERENCE` is the program of the last release: unpack the archive for your
computer from the [releases](https://github.com/michael-berardi/ultracompress/releases) page.

Keep behavior deterministic, preserve raw-history recall, and ensure every
transform is measured before it replaces text. New compaction behavior needs
tests and benchmark evidence. Never commit real session logs or credentials.

## Releasing

Adapters carry their own version and change version only when the adapter changes.

On a Mac with Apple silicon and a Developer ID Application identity in the keychain, from a clean checkout:

```bash
scripts/build-release.sh
gh release create v<version> dist/release/*
```

The script builds and signs the archive, adds `install.sh` and `SHA256SUMS`, and
installs from the result as a test. Always upload the whole folder: the README's
install command downloads `install.sh` from the latest release. Do not put credentials in the repository.
