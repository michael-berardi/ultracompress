# Contributing

Issues and focused pull requests are welcome.

## Development

Requirements: Rust 1.85+, Node.js 22.19+, and Pi 0.85.x or 1.0.4+ for extension smoke tests.

```bash
cargo fmt --all -- --check
cargo test --all-targets -j4
cargo clippy --all-targets -j4 -- -D warnings
cargo build --release -j4

cd extension
npm ci
npm audit
npm test
npm run typecheck
```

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
