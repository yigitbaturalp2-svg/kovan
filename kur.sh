#!/bin/sh
# Kovan'ı kurar: bin/kovan
#   1) Zig 0.16 varsa kaynaktan derler (zig build).
#   2) Yoksa GitHub sürüm sayfasından bu platformun hazır ikilisini indirir
#      ve SHA-256 özetini doğrular.
set -eu
cd "$(dirname "$0")"
mkdir -p bin

if command -v zig >/dev/null 2>&1 && zig version 2>/dev/null | grep -q '^0\.16\.'; then
  echo "kovan: zig $(zig version) ile derleniyor"
  zig build -Doptimize=ReleaseFast
  cp zig-out/bin/kovan bin/kovan
  exit 0
fi

REPO="yigitbaturalp2-svg/kovan"
VERSION="$(sed -n 's/^version = "\(.*\)"/\1/p' herdr-plugin.toml)"
case "$(uname -s)" in
  Darwin) os=macos ;;
  Linux) os=linux ;;
  *) echo "kovan: desteklenmeyen işletim sistemi: $(uname -s)" >&2; exit 1 ;;
esac
case "$(uname -m)" in
  arm64|aarch64) arch=aarch64 ;;
  x86_64|amd64) arch=x86_64 ;;
  *) echo "kovan: desteklenmeyen işlemci: $(uname -m)" >&2; exit 1 ;;
esac
name="kovan-$arch-$os"
base="https://github.com/$REPO/releases/download/v$VERSION"
echo "kovan: $name indiriliyor (v$VERSION)"
curl -fsSL "$base/$name" -o bin/kovan.tmp
curl -fsSL "$base/SHA256SUMS" -o bin/SHA256SUMS
want="$(grep " $name\$" bin/SHA256SUMS | cut -d' ' -f1)"
if command -v sha256sum >/dev/null 2>&1; then got="$(sha256sum bin/kovan.tmp | cut -d' ' -f1)"; else got="$(shasum -a 256 bin/kovan.tmp | cut -d' ' -f1)"; fi
if [ -z "$want" ] || [ "$want" != "$got" ]; then
  echo "kovan: SHA-256 uyuşmadı, kurulum durduruldu" >&2
  rm -f bin/kovan.tmp
  exit 1
fi
chmod +x bin/kovan.tmp
mv bin/kovan.tmp bin/kovan
rm -f bin/SHA256SUMS
echo "kovan: kuruldu"
