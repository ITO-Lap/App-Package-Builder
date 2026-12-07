#!/bin/zsh
# Downloads the pinned runtime the app bundles: portable PowerShell (arm64 + x64)
# and the WinTuner module. Output: .runtime-cache/{pwsh-osx-arm64,pwsh-osx-x64,Modules/WinTuner}
# Every download is SHA-256 verified against the official release hashes.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
CACHE="$ROOT_DIR/.runtime-cache"
PWSH_VERSION="${PWSH_VERSION:-7.6.6}"
WINTUNER_VERSION="${WINTUNER_VERSION:-1.4.1}"
BASE="https://github.com/PowerShell/PowerShell/releases/download/v$PWSH_VERSION"
mkdir -p "$CACHE"

# The published file is UTF-16; normalize to UTF-8 (no-op if already UTF-8).
HASHES="$(curl -fsSL --retry 5 --retry-all-errors --retry-delay 2 --speed-time 30 --speed-limit 20000 --http1.1 "$BASE/hashes.sha256" | iconv -f UTF-16 -t UTF-8 2>/dev/null || curl -fsSL --retry 5 --retry-all-errors --retry-delay 2 --speed-time 30 --speed-limit 20000 --http1.1 "$BASE/hashes.sha256")"
HASHES="${HASHES//$'\r'/}"

for arch in arm64 x64; do
    dest="$CACHE/pwsh-osx-$arch"
    if [[ -x "$dest/pwsh" ]]; then print "pwsh $arch: cached"; continue; fi
    file="powershell-$PWSH_VERSION-osx-$arch.tar.gz"
    expected="$(print -r -- "$HASHES" | awk -v f="$file" '$2==f || $2=="*"f {print tolower($1)}')"
    [[ -n "$expected" ]] || { print -u2 "No published hash for $file"; exit 1; }
    tmp="$(mktemp -d)"
    curl -fsSL --retry 5 --retry-all-errors --retry-delay 2 --speed-time 30 --speed-limit 20000 --http1.1 "$BASE/$file" -o "$tmp/$file"
    actual="$(shasum -a 256 "$tmp/$file" | awk '{print $1}')"
    [[ "$actual" == "$expected" ]] || { print -u2 "SHA-256 mismatch for $file"; rm -rf "$tmp"; exit 1; }
    mkdir -p "$dest" && tar -xzf "$tmp/$file" -C "$dest"
    chmod +x "$dest/pwsh"
    rm -rf "$tmp"
    print "pwsh $arch: $PWSH_VERSION downloaded and verified"
done

if [[ ! -d "$CACHE/Modules/WinTuner" ]]; then
    HOST_ARCH="$(uname -m | sed 's/x86_64/x64/')"
    mkdir -p "$CACHE/Modules"
    "$CACHE/pwsh-osx-$HOST_ARCH/pwsh" -NoLogo -NoProfile -NonInteractive -Command \
        "Save-Module -Name WinTuner -RequiredVersion $WINTUNER_VERSION -Path '$CACHE/Modules' -Repository PSGallery -AcceptLicense -ErrorAction Stop"
    # Save-Module nests a version folder; keep that layout (PSModulePath-compatible).
    print "WinTuner $WINTUNER_VERSION saved"
else
    print "WinTuner: cached"
fi
