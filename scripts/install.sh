#!/bin/sh
# UltraCompress installer:
#   curl -fsSL https://github.com/michael-berardi/ultracompress/releases/latest/download/install.sh | sh
# Finds the release archive for this machine in SHA256SUMS, checks its SHA-256 before anything is installed,
# and puts `ultracompress` on your PATH. No sudo, no shell-profile edits; re-running upgrades in place.
# Layout: $ULTRACOMPRESS_HOME/ultracompress plus a shim in $ULTRACOMPRESS_BIN_DIR.
# Environment: ULTRACOMPRESS_HOME (default ~/.ultracompress), ULTRACOMPRESS_BIN_DIR (default ~/.local/bin),
# ULTRACOMPRESS_VERSION (default: latest, e.g. 0.10.11), ULTRACOMPRESS_RELEASE_BASE (download base override, used by tests).
set -eu

REPO="https://github.com/michael-berardi/ultracompress"
HOME_DIR="${ULTRACOMPRESS_HOME:-$HOME/.ultracompress}"
case "$HOME_DIR" in /*) ;; *) HOME_DIR="$(pwd)/$HOME_DIR" ;; esac
BIN_DIR="${ULTRACOMPRESS_BIN_DIR:-$HOME/.local/bin}"
case "$BIN_DIR" in /*) ;; *) BIN_DIR="$(pwd)/$BIN_DIR" ;; esac
if [ -n "${ULTRACOMPRESS_RELEASE_BASE:-}" ]; then BASE="$ULTRACOMPRESS_RELEASE_BASE"
elif [ -n "${ULTRACOMPRESS_VERSION:-}" ]; then BASE="$REPO/releases/download/v${ULTRACOMPRESS_VERSION#v}"
else BASE="$REPO/releases/latest/download"; fi

say() { printf '%s\n' "$*"; }
die() { printf 'ultracompress install: %s\n' "$*" >&2; exit 1; }

if command -v curl >/dev/null 2>&1; then fetch() { curl -fsSL --retry 3 -o "$2" "$1" || die "download failed: $1; nothing was installed"; }
elif command -v wget >/dev/null 2>&1; then fetch() { wget -q -O "$2" "$1" || die "download failed: $1; nothing was installed"; }
else die "needs curl or wget"; fi
command -v tar >/dev/null 2>&1 || die "needs tar"
if command -v sha256sum >/dev/null 2>&1; then sha256() { sha256sum "$1" | cut -d' ' -f1; }
elif command -v shasum >/dev/null 2>&1; then sha256() { shasum -a 256 "$1" | cut -d' ' -f1; }
else die "needs sha256sum or shasum"; fi

# make_tmp <name> [stage-path...]: the download folder. It and the stage paths are removed however the script ends.
make_tmp() {
  TMP=$(mktemp -d "${TMPDIR:-/tmp}/$1-install.XXXXXX") || die "cannot create a temporary folder"
  STAGE1="${2:-$TMP}"; STAGE2="${3:-$TMP}"
  trap 'rm -rf "$TMP" "$STAGE1" "$STAGE2"' EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM
}

# The platform part of the archive names: macos-arm64, linux-x86_64, ...
platform() {
  os=$(uname -s); arch=$(uname -m)
  case "$os" in
    Darwin) os=macos
      # A shell under Rosetta reports x86_64 on Apple silicon.
      if [ "$(sysctl -n hw.optional.arm64 2>/dev/null || echo 0)" = 1 ]; then arch=arm64; fi ;;
    Linux) os=linux ;;
  esac
  case "$arch" in aarch64) arch=arm64 ;; amd64) arch=x86_64 ;; esac
  PLATFORM="$os-$arch"
}

# expect <file> <name>: the file's SHA-256 must equal the line for <name> in SHA256SUMS.
expect() {
  want=$(awk -v n="$2" '{ f=$2; sub(/^\*/, "", f); if (f == n) { print tolower($1); exit } }' "$TMP/SHA256SUMS")
  case "$want" in *[!0-9a-f]*) want="" ;; esac
  [ "${#want}" = 64 ] || die "no valid checksum for $2 in SHA256SUMS; nothing was installed"
  got=$(sha256 "$1")
  [ "$got" = "$want" ] || die "checksum mismatch for $2; nothing was installed (expected $want, got $got)"
}

# get_archive <name>: find <name>-<version>-<platform>.tar.gz in SHA256SUMS, download, check and unpack it in $TMP/x.
get_archive() {
  platform
  say "Downloading $1 for $PLATFORM..."
  fetch "$BASE/SHA256SUMS" "$TMP/SHA256SUMS"
  ASSET=$(awk -v p="$1-" -v s="-$PLATFORM.tar.gz" '
    { f=$2; sub(/^\*/, "", f); n=length(f)-length(p)-length(s)
      if (n > 0 && index(f, p) == 1 && substr(f, length(p)+n+1) == s) {
        v=substr(f, length(p)+1, n)
        if (v ~ /^[0-9]+\.[0-9]+\.[0-9]+$/) { print f; exit } } }' "$TMP/SHA256SUMS")
  if [ -z "$ASSET" ]; then
    has=$(awk '{ f=$2; sub(/^\*/, "", f); if (f ~ /\.(tar\.gz|zip)$/) printf "%s%s", (c++ ? ", " : ""), f }' "$TMP/SHA256SUMS")
    die "this release has no build for $PLATFORM (SHA256SUMS lists: ${has:-no archive}); build from source: $REPO. Nothing was installed"
  fi
  VERSION=${ASSET#"$1-"}; VERSION=${VERSION%"-$PLATFORM.tar.gz"}
  # Stay on this version even if a newer release appears between the two downloads.
  case "$BASE" in */releases/latest/download) BASE="$REPO/releases/download/v$VERSION" ;; esac
  fetch "$BASE/$ASSET" "$TMP/$ASSET"
  expect "$TMP/$ASSET" "$ASSET"
  mkdir "$TMP/x"
  tar -xzf "$TMP/$ASSET" -C "$TMP/x" || die "cannot unpack $ASSET; nothing was installed"
}

# tool_copy <file> <command>: true when nothing is there, or a plain copy of the tool itself (`<command> <version>`).
tool_copy() {
  if [ ! -e "$1" ] && [ ! -L "$1" ]; then return 0; fi
  if [ -L "$1" ] || [ ! -f "$1" ] || [ ! -x "$1" ]; then return 1; fi
  case "$("$1" --version 2>/dev/null </dev/null || true)" in "$2 "[0-9]*.[0-9]*.[0-9]*) return 0 ;; esac
  return 1
}

path_hint() {
  case ":${PATH:-}:" in *":$BIN_DIR:"*) ;; *) say "Add $BIN_DIR to your PATH:  export PATH=\"$BIN_DIR:\$PATH\"" ;; esac
}

SHIM_MARKER="ultracompress-installer-shim"
# own_shim <file>: true when this installer wrote the file (marker line) or 0.6.1 did (its exact two-line shape).
own_shim() {
  [ -f "$1" ] && [ ! -L "$1" ] || return 1
  grep -q "^# $SHIM_MARKER\$" "$1" 2>/dev/null && return 0
  [ "$(grep -c . "$1" 2>/dev/null)" = 2 ] || return 1
  [ "$(sed -n 1p "$1")" = '#!/bin/sh' ] || return 1
  case "$(sed -n 2p "$1")" in 'exec "'*'/ultracompress" "$@"') return 0 ;; esac
  return 1
}

main() {
  CMD="$BIN_DIR/ultracompress"
  STAGE="$HOME_DIR/.ultracompress.new.$$"
  SHIM_NEW="$BIN_DIR/.ultracompress.shim.$$"
  make_tmp ultracompress "$STAGE" "$SHIM_NEW"
  get_archive ultracompress

  BIN="$TMP/x/ultracompress"
  [ -f "$BIN" ] || die "$ASSET has no ultracompress binary inside; nothing was installed"
  chmod 755 "$BIN"
  got=$("$BIN" --version 2>&1 </dev/null) || die "the downloaded binary does not run on this machine: $got; nothing was installed"
  [ "$got" = "ultracompress $VERSION" ] || die "the downloaded binary reports '$got', not ultracompress $VERSION; nothing was installed"

  # Refuse before changing anything: a file that is neither our shim nor an older copy of the tool is not ours.
  own_shim "$CMD" || tool_copy "$CMD" ultracompress ||
    die "$CMD is not a copy of UltraCompress, so it was left alone and nothing was installed; move it away or set ULTRACOMPRESS_BIN_DIR"

  mkdir -p "$HOME_DIR" "$BIN_DIR" || die "cannot create $HOME_DIR or $BIN_DIR"
  # Staged beside the target, so each replacement is one rename.
  if ! cp "$BIN" "$STAGE" || ! mv -f "$STAGE" "$HOME_DIR/ultracompress"; then die "cannot write $HOME_DIR/ultracompress"; fi
  cat > "$SHIM_NEW" <<SHIM
#!/bin/sh
# $SHIM_MARKER
exec "$HOME_DIR/ultracompress" "\$@"
SHIM
  chmod 755 "$SHIM_NEW"
  mv -f "$SHIM_NEW" "$CMD" || die "cannot write $CMD"

  got=$("$CMD" --version 2>&1 </dev/null) || die "the installed command does not run: $got"
  say "$got installed ($CMD)."
  path_hint
  say "Next: ultracompress plan --session /path/to/session.jsonl"
}

main "$@"
