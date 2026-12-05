#!/bin/sh
# Higgsfield CLI installer.
#
# Installs `higgsfield` (primary) + `higgs` symlink (always).
# Tries to install `hf` shortcut unless taken (e.g. by huggingface CLI).
#
# Usage:
#   curl -fsSL https://raw.githubusercontent.com/higgsfield-ai/cli/main/install.sh | sh
#   curl -fsSL ... | sh -s -- --prefix=$HOME/.local
#   curl -fsSL ... | sh -s -- --tag v0.1.1
#   curl -fsSL ... | sh -s -- --no-hf            # skip hf shortcut
#   curl -fsSL ... | sh -s -- --hf               # force hf shortcut

set -e

REPO="higgsfield-ai/cli"

# Public half of the release signing key. checksums.txt.sig on each release is
# an ECDSA P-256 / SHA-256 signature over checksums.txt made with the private
# half, which is held only in the release pipeline's secret store.
CHECKSUMS_PUBKEY='-----BEGIN PUBLIC KEY-----
REPLACE_WITH_RELEASE_SIGNING_PUBLIC_KEY
-----END PUBLIC KEY-----'

PREFIX="/usr/local"
TAG=""
INSTALL_HF=auto

while [ "$#" -gt 0 ]; do
  case "$1" in
    --prefix=*) PREFIX="${1#*=}"; shift ;;
    --prefix)   PREFIX="$2"; shift 2 ;;
    --tag=*)    TAG="${1#*=}"; shift ;;
    --tag)      TAG="$2"; shift 2 ;;
    --no-hf)    INSTALL_HF=no; shift ;;
    --hf)       INSTALL_HF=yes; shift ;;
    *) echo "Unknown arg: $1" >&2; exit 1 ;;
  esac
done

OS="$(uname -s | tr '[:upper:]' '[:lower:]')"
ARCH="$(uname -m)"
case "$ARCH" in
  x86_64|amd64)  ARCH="amd64" ;;
  arm64|aarch64) ARCH="arm64" ;;
  *) echo "Unsupported arch: $ARCH" >&2; exit 1 ;;
esac
case "$OS" in
  darwin|linux) ;;
  *) echo "Unsupported OS: $OS" >&2; exit 1 ;;
esac

TMPDIR="$(mktemp -d)"
trap 'rm -rf "$TMPDIR"' EXIT

if [ -z "$TAG" ]; then
  TAG="$(curl -fsSL "https://api.github.com/repos/$REPO/releases/latest" | sed -n 's/.*"tag_name": *"\([^"]*\)".*/\1/p' | head -n 1)"
  if [ -z "$TAG" ]; then
    echo "Failed to determine latest release." >&2
    exit 1
  fi
fi
case "$TAG" in
  v[0-9]*) ;;
  *) echo "Invalid release tag: $TAG" >&2; exit 1 ;;
esac
case "$TAG" in
  *[!A-Za-z0-9._-]*) echo "Invalid release tag: $TAG" >&2; exit 1 ;;
esac
VER_NO_V="${TAG#v}"
TARBALL="hf_${VER_NO_V}_${OS}_${ARCH}.tar.gz"
URL="https://github.com/$REPO/releases/download/$TAG/$TARBALL"
echo "Downloading $URL"
ARCHIVE="$TMPDIR/$TARBALL"
curl -fsSL -o "$ARCHIVE" "$URL"

if ! command -v openssl >/dev/null 2>&1; then
  echo "openssl is required to verify the release signature." >&2
  exit 1
fi
CHECKSUMS_URL="https://github.com/$REPO/releases/download/$TAG/checksums.txt"
curl -fsSL -o "$TMPDIR/checksums.txt" "$CHECKSUMS_URL"
if ! curl -fsSL -o "$TMPDIR/checksums.txt.sig" "$CHECKSUMS_URL.sig"; then
  echo "No signature for checksums.txt on release $TAG; refusing to install." >&2
  exit 1
fi
printf '%s\n' "$CHECKSUMS_PUBKEY" > "$TMPDIR/checksums.pub"
if ! openssl base64 -d -A -in "$TMPDIR/checksums.txt.sig" -out "$TMPDIR/checksums.txt.sig.der" 2>/dev/null \
  || ! openssl dgst -sha256 -verify "$TMPDIR/checksums.pub" \
       -signature "$TMPDIR/checksums.txt.sig.der" "$TMPDIR/checksums.txt" >/dev/null 2>&1; then
  echo "Signature verification failed for $CHECKSUMS_URL; refusing to install." >&2
  exit 1
fi
echo "Signature verified."
EXPECTED="$(awk -v f="$TARBALL" '$2 == f || $2 == "*" f { print $1; exit }' "$TMPDIR/checksums.txt")"
if [ -z "$EXPECTED" ]; then
  echo "No checksum for $TARBALL in $CHECKSUMS_URL" >&2
  exit 1
fi
if command -v sha256sum >/dev/null 2>&1; then
  ACTUAL="$(sha256sum "$ARCHIVE" | awk '{print $1}')"
elif command -v shasum >/dev/null 2>&1; then
  ACTUAL="$(shasum -a 256 "$ARCHIVE" | awk '{print $1}')"
else
  echo "sha256sum or shasum is required to verify the download." >&2
  exit 1
fi
if [ "$ACTUAL" != "$EXPECTED" ]; then
  echo "Checksum mismatch for $TARBALL: expected $EXPECTED, got $ACTUAL" >&2
  exit 1
fi
echo "Checksum verified."

mkdir "$TMPDIR/extract"
tar -xzf "$ARCHIVE" -C "$TMPDIR/extract" hf
BIN_SRC="$TMPDIR/extract/hf"
if [ -h "$BIN_SRC" ] || [ ! -f "$BIN_SRC" ]; then
  echo "Archive $TARBALL does not contain a regular 'hf' file." >&2
  exit 1
fi

BIN_DIR="$PREFIX/bin"
if [ ! -d "$BIN_DIR" ]; then
  mkdir -p "$BIN_DIR" 2>/dev/null || sudo mkdir -p "$BIN_DIR"
fi

run() {
  if [ -w "$BIN_DIR" ]; then "$@"; else sudo "$@"; fi
}

# Primary binary: higgsfield
run install -m 0755 "$BIN_SRC" "$BIN_DIR/higgsfield"
[ "$OS" = "darwin" ] && run xattr -d com.apple.quarantine "$BIN_DIR/higgsfield" 2>/dev/null || true
cat > "$TMPDIR/higgsfield.install.json" <<EOF
{
  "install_method": "curl",
  "prefix": "$PREFIX",
  "bin": "$BIN_DIR/higgsfield",
  "version": "$VER_NO_V"
}
EOF
run install -m 0644 "$TMPDIR/higgsfield.install.json" "$BIN_DIR/higgsfield.install.json"

# higgs symlink (always)
run ln -sf "$BIN_DIR/higgsfield" "$BIN_DIR/higgs"

# hf shortcut (optional)
HF_INSTALLED=no
if [ "$INSTALL_HF" = "no" ]; then
  echo "Skipping 'hf' shortcut (--no-hf)."
elif [ "$INSTALL_HF" = "yes" ]; then
  run ln -sf "$BIN_DIR/higgsfield" "$BIN_DIR/hf"
  HF_INSTALLED=yes
else
  if command -v hf >/dev/null 2>&1; then
    EXISTING="$(command -v hf)"
    if [ "$EXISTING" = "$BIN_DIR/hf" ]; then
      run ln -sf "$BIN_DIR/higgsfield" "$BIN_DIR/hf"
      HF_INSTALLED=yes
    else
      echo "Skipping 'hf' shortcut: $EXISTING already in PATH (huggingface or other tool)."
      echo "Force with --hf if you want to override."
    fi
  else
    run ln -sf "$BIN_DIR/higgsfield" "$BIN_DIR/hf"
    HF_INSTALLED=yes
  fi
fi

echo "Installed: $($BIN_DIR/higgsfield version)"
if [ "$HF_INSTALLED" = "yes" ]; then
  echo "Bins: higgsfield, higgs, hf"
else
  echo "Bins: higgsfield, higgs"
fi
