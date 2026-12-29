"""Privacy regression guards: no telemetry, no network requests, private bounded storage."""
import json
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent

RUNTIME_FILES = (
    sorted((ROOT / "src").glob("*.cl"))
    + sorted((ROOT / "extension" / "src").glob("*.ts"))
    + sorted((ROOT / "hermes" / "ultracompress").glob("*.py"))
    + [ROOT / "extension" / "index.ts", ROOT / "claude-code" / "hooks" / "ultracompress.mjs"]
)

BANNED_PACKAGES = re.compile(
    r"(?i)(reqwest|ureq|sentry|bugsnag|posthog|@segment/|segmentio|mixpanel|amplitude|"
    r"datadog|opentelemetry|google-analytics|\bgtag\.js\b|googletagmanager|"
    r"firebase|plausible|heap\.io)"
)

TELEMETRY_ENDPOINTS = re.compile(
    r"(?i)(sentry\.io|api\.segment\.io|api\.mixpanel\.com|app\.posthog\.com|"
    r"api\.amplitude\.com|api\.datadoghq\.com|google-analytics\.com|"
    r"stats\.g\.doubleclick\.net|analytics\.google\.com|api\.heap\.io)"
)

URL = re.compile(r"https?://[^\s\"')]+")


def _text(path: Path) -> str:
    return path.read_text(encoding="utf-8")


def _section(text: str, heading: str) -> str:
    return text.split(heading, 1)[1].split("\n## ", 1)[0]


class PrivacyTest(unittest.TestCase):
    def test_no_telemetry_dependencies_in_manifests(self):
        self.assertNotIn("dependencies", _text(ROOT / "clack.toml"))
        package = json.loads(_text(ROOT / "extension" / "package.json"))
        declared = set(package.get("dependencies", {})) | set(package.get("devDependencies", {}))
        lock = json.loads(_text(ROOT / "extension" / "package-lock.json"))
        installed = {name for name in lock.get("packages", {}) if name.startswith("node_modules/")}
        for name in declared | installed:
            with self.subTest(package=name):
                self.assertIsNone(BANNED_PACKAGES.search(name))

    def test_runtime_has_no_http_clients_or_telemetry_endpoints(self):
        for path in RUNTIME_FILES:
            with self.subTest(path=str(path.relative_to(ROOT))):
                text = _text(path)
                self.assertIsNone(BANNED_PACKAGES.search(text))
                self.assertIsNone(TELEMETRY_ENDPOINTS.search(text))
                self.assertNotRegex(text, r"\b(std::net|TcpStream|urllib\.request|XMLHttpRequest|WebSocket)\b")
                self.assertNotRegex(text, r"\bfetch\(")
                self.assertEqual(set(URL.findall(text)), set())

    def test_the_program_cannot_reach_the_network(self):
        # Clack starts other programs with Command and opens connections with http or net; the program uses none.
        sources = sorted((ROOT / "src").glob("*.cl"))
        self.assertTrue(sources)
        for path in sources:
            self.assertNotRegex(_text(path), r"\b(Command::|std::(net|http)|http::|tcp|curl|wget)")

    def test_installers_verify_checksums_before_installing(self):
        sh = _text(ROOT / "scripts" / "install.sh")
        self.assertIn("SHA256SUMS", sh)
        self.assertIn("checksum mismatch", sh)
        self.assertRegex(sh, r"sha256sum|shasum")

    def test_readme_privacy_is_short_and_links_the_details(self):
        readme = _text(ROOT / "README.md")
        self.assertEqual(readme.count("\n## Privacy\n"), 1)
        privacy = _section(readme, "\n## Privacy\n")
        lines = [line for line in privacy.splitlines() if line.strip()]
        self.assertLessEqual(len(lines), 6, privacy)
        for phrase in ("Zero telemetry", "zero network requests", "local settings", "(PRIVACY.md)"):
            self.assertIn(phrase, privacy)

    def test_privacy_md_states_the_details(self):
        privacy = _text(ROOT / "PRIVACY.md")
        for phrase in ("no telemetry", "api.github.com", "at most once every 24 hours",
                       "ULTRACOMPRESS_NO_UPDATE_CHECK=1", "`CI`", "SHA256SUMS", "SHA-256", "model provider",
                       "~/.pi/agent/ultracompress.json", ".steak-pi/snaps", "~/.local/state/ultracompress",
                       "$HERMES_HOME/ultracompress", "archive_max_bytes", "0700", "0600", "64 MiB", "rm -rf",
                       "update --clean"):
            self.assertIn(phrase, privacy)

    def test_privacy_md_is_the_full_split_and_inventory(self):
        privacy = _text(ROOT / "PRIVACY.md")
        # Every local write the merged code makes has a lifetime and a deletion path.
        for phrase in ("makes no automatic network traffic", "Lifetime", "next snapshot write",
                       "7 days", "14 days", "<install dir>", "update-check.json",
                       "ultracompress.previous.json", "ultracompress.previous", "config.json",
                       "debug.json", "<session>.jsonl", "release archive",
                       "%LOCALAPPDATA%\\UltraCompress", "Remove-Item", "rm -rf"):
            with self.subTest(phrase=phrase):
                self.assertIn(phrase, privacy)
        # The README keeps the short form and both adapter READMEs point at the detail.
        readme = _text(ROOT / "README.md")
        self.assertIn("[PRIVACY.md](PRIVACY.md)", readme)
        for adapter in (ROOT / "hermes" / "README.md", ROOT / "claude-code" / "README.md"):
            with self.subTest(adapter=adapter.name):
                self.assertIn("PRIVACY.md", _text(adapter))

    def test_no_doc_denies_the_update_check(self):
        docs = [ROOT / "README.md", ROOT / "PRIVACY.md", ROOT / "SECURITY.md", ROOT / "claude-code" / "README.md",
                ROOT / "hermes" / "README.md", ROOT / "docs" / "updates.md"]
        for path in docs:
            with self.subTest(path=str(path.relative_to(ROOT))):
                text = _text(path).lower()
                for wrong in ("no update check", "makes no update check", "sends nothing over the network",
                              "never checks for updates"):
                    self.assertNotIn(wrong, text)

    def test_private_storage_and_retention_guards_present(self):
        snapshot = _text(ROOT / "extension" / "src" / "snapshot.ts")
        settings = _text(ROOT / "extension" / "src" / "settings.ts")
        debug = _text(ROOT / "extension" / "src" / "debug.ts")
        hermes = _text(ROOT / "hermes" / "ultracompress" / "convert.py")
        for text in (snapshot, settings, debug):
            self.assertIn("0o700", text)
            self.assertIn("0o600", text)
        self.assertIn("pruneSnaps", snapshot)
        self.assertIn("MAX_SNAPS_BYTES", snapshot)
        self.assertNotIn("ultracompress-debug.json", debug + _text(ROOT / "extension" / "index.ts"))
        self.assertIn("trim_jsonl_archive", hermes)
        self.assertIn("archive_max_bytes", _text(ROOT / "hermes" / "ultracompress" / "__init__.py"))
        snapshot = _text(ROOT / "extension" / "src" / "snapshot.ts")
        self.assertIn("MAX_SNAP_AGE_MS", snapshot)

    def test_adapters_report_their_own_versions(self):
        index = _text(ROOT / "extension" / "index.ts")
        self.assertIn("ultracompress ${packageVersion()}", index)  # read from package.json, never hard-coded
        plugin_yaml = _text(ROOT / "hermes" / "ultracompress" / "plugin.yaml")
        init = _text(ROOT / "hermes" / "ultracompress" / "__init__.py")
        yaml_version = re.search(r"^version:\s*(\S+)", plugin_yaml, re.M).group(1)
        self.assertIn(f'__version__ = "{yaml_version}"', init)


if __name__ == "__main__":
    unittest.main()
