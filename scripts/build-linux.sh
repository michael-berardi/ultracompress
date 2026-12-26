#!/bin/sh
# Builds the Linux programs of a release into <out>/arm64 and <out>/x86_64. They are static, so one file runs on any
# distribution. One container builds both with Zig's C compiler, without emulation: a compiler that runs under QEMU
# fails now and then. The tests run on the container's own CPU, and the finished program starts on both.
# The Clack compiler is built there from the tag that matches the local one. Usage: scripts/build-linux.sh <out>
# Runs in Linack on a Mac when installed, else in a running Docker. Environment: CLACK_BIN, CLACK_REPO,
# LINUX_RUNNER (linack or docker).
set -eu
cd "$(dirname "$0")/.."
NAME=ultracompress
PACKAGE=.
IMAGE=alpine:3.20
die() { printf 'build-linux: %s\n' "$*" >&2; exit 1; }

[ $# = 1 ] || die "usage: scripts/build-linux.sh <out>"
# Linack on a Mac when it is installed, else Docker. LINUX_RUNNER=docker or linack chooses.
RUNNER="${LINUX_RUNNER:-}"
if [ -z "$RUNNER" ]; then
  RUNNER=docker
  if [ "$(uname -s)" = Darwin ] && command -v linack >/dev/null 2>&1; then RUNNER=linack; fi
fi
case "$RUNNER" in
  linack) command -v linack >/dev/null 2>&1 || die "LINUX_RUNNER=linack, but linack is not installed" ;;
  docker) docker info >/dev/null 2>&1 || die "Docker is not running (start it, or on a Mac install Linack)" ;;
  *) die "LINUX_RUNNER must be linack or docker, not $RUNNER" ;;
esac
CLACK="${CLACK_BIN:-$(command -v clack)}" || die "needs clack (or set CLACK_BIN)"
TAG="v$("$CLACK" --version | sed -n 's/^clack \([0-9.]*\)$/\1/p')"
[ "$TAG" != v ] || die "cannot read the version of $CLACK"
mkdir -p "$1"; OUT=$(cd "$1" && pwd -P)

# A Docker on a Mac may share the home folder only, not the temporary one.
WORK=$(mktemp -d "$PWD/.linux-build.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
mkdir "$WORK/src" "$WORK/out"
git archive HEAD | tar -x -C "$WORK/src"
git clone -q --depth 1 --branch "$TAG" "${CLACK_REPO:-https://github.com/michael-berardi/clack}" "$WORK/clack" 2>/dev/null ||
  die "cannot fetch Clack $TAG"

cat > "$WORK/cc" <<'CC'
#!/bin/sh
# Clack names the target its way and Zig has names of its own: drop Clack's and use Zig's.
n=$#
while [ "$n" -gt 0 ]; do
  a=$1; shift; n=$((n - 1))
  case "$a" in
    -target|--target) shift; n=$((n - 1)) ;;
    --target=*) ;;
    *) set -- "$@" "$a" ;;
  esac
done
exec zig cc -target "$ZIG_CPU-linux-musl" -fno-sanitize=all "$@"
CC
cat > "$WORK/build" <<'BUILD'
set -eu
own=$(uname -m)
case "$own" in x86_64) other=aarch64 ;; *) other=x86_64 ;; esac
# Under Linack the other CPU's program starts afterwards, so no emulator is needed here.
qemu=; [ "$RUNNER" = linack ] || qemu="qemu-$other"
apk add -q --no-cache gcc make musl-dev linux-headers bash zig $qemu
cp -r /work/clack /work/src /root/
make -s -C /root/clack install PREFIX=/usr/local >/tmp/clack.log 2>&1 || { tail -20 /tmp/clack.log; exit 1; }
mkdir /opt/zig-cc; install -m 755 /work/cc /opt/zig-cc/cc
export PATH="/opt/zig-cc:$PATH" CC=/opt/zig-cc/cc
cd /root/src
ZIG_CPU=$own clack test "$PACKAGE"
for cpu in aarch64 x86_64; do
  ZIG_CPU=$cpu clack build --release --strip --target "$cpu-unknown-linux-gnu" -o "/out/$cpu" "$PACKAGE"
  if [ "$cpu" = "$own" ]; then "/out/$cpu" --version; elif [ "$RUNNER" = docker ]; then "qemu-$cpu" "/out/$cpu" --version; fi
done
BUILD
set --
if [ "$RUNNER" = linack ]; then set -- --memory 6g; fi
"$RUNNER" run --rm "$@" -v "$WORK:/work:ro" -v "$WORK/out:/out" -e PACKAGE="$PACKAGE" -e RUNNER="$RUNNER" "$IMAGE" sh /work/build
# Linack's microVM is arm64: Rosetta starts the x86_64 program in an amd64 container of its own.
if [ "$RUNNER" = linack ]; then
  linack run --rm --platform linux/amd64 -v "$WORK/out:/out:ro" alpine:3.20 /out/x86_64 --version
fi
for pair in arm64:aarch64 x86_64:x86_64; do
  arch=${pair%%:*}; built="$WORK/out/${pair##*:}"
  file -b "$built" | grep -q 'statically linked' || die "the $arch program is not static"
  mkdir -p "$OUT/$arch"; mv -f "$built" "$OUT/$arch/$NAME"; chmod 755 "$OUT/$arch/$NAME"
done
