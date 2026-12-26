#!/bin/bash
# Prepares a Mac for the Apple live test (docs/apple-runtime.md): installs the
# signed guest bundle under /opt/sendbox and the reviewed Apple container release,
# replacing any other version in /usr/local.
# Run as an administrator without sudo; it asks for the password when needed.
#   --check   download and verify only, change nothing
set -euo pipefail

# For a new SendBox release, update the version and the checksum of its guest archive.
VERSION=0.2.9
GUEST_SHA=d9fcab9cad394ae6ecfd004b1c29cfe629ff505fc808404059de9f9ce374ba64
CONTAINER_VERSION=1.7.1
PKG_SHA=b6739caf3d47ca53a78f1a7edf32521420a75c7941838c3cefa75f30b80f5a97
GUEST_ROOT=/opt/sendbox/$VERSION
GUEST_DIR=$GUEST_ROOT/guest/aarch64

die() { echo "ERROR: $*" >&2; exit 1; }
installed() { grep -qF "version $CONTAINER_VERSION " <<<"$("/usr/local/bin/$1" --version 2>/dev/null)"; }
sha_ok() { [ "$(shasum -a 256 "$1" | cut -d' ' -f1)" = "$2" ]; }

[ "$(id -u)" -ne 0 ] || die "run this without sudo"
[ "$(uname -s)-$(uname -m)" = Darwin-arm64 ] || die "this needs an Apple Silicon Mac"
command -v gh >/dev/null || die "gh is missing"
case "${1:-}" in ''|--check) ;; *) die "unknown option: $1" ;; esac
if grep -qE 'com\.apple\.container[^a-zA-Z]' <<<"$(launchctl list)"; then
  die "the container service is running in this account; stop it first: container system stop"
fi

TMP=$(mktemp -d)
trap 'rm -rf "${TMP:?}"' EXIT

echo "==> Downloading and verifying"
guest=sendbox-guest-$VERSION-linux-aarch64
gh release download "v$VERSION" -R sendbox-dev/sendbox -p "$guest.tar.gz" -D "$TMP"
sha_ok "$TMP/$guest.tar.gz" "$GUEST_SHA" || die "guest bundle checksum mismatch"
gh attestation verify "$TMP/$guest.tar.gz" -R sendbox-dev/sendbox \
  --signer-workflow sendbox-dev/sendbox/.github/workflows/release.yaml \
  --source-ref "refs/tags/v$VERSION" >/dev/null || die "guest bundle provenance check failed"
tar -xzf "$TMP/$guest.tar.gz" -C "$TMP"
gh release download "$CONTAINER_VERSION" -R apple/container -p "container-$CONTAINER_VERSION-installer-signed.pkg" -D "$TMP"
sha_ok "$TMP/container-$CONTAINER_VERSION-installer-signed.pkg" "$PKG_SHA" || die "container package checksum mismatch"
grep -q 'UPBK2H6LZM' <<<"$(pkgutil --check-signature "$TMP/container-$CONTAINER_VERSION-installer-signed.pkg")" ||
  die "container package is not signed by Apple"
echo "    all verified"
[ "${1:-}" != --check ] || { echo "Check only: nothing was changed."; exit 0; }

echo "==> Installing the SendBox guest bundle in $GUEST_DIR"
if [ -e "$GUEST_ROOT" ]; then
  if ! diff -r "$TMP/$guest/bundle" "$GUEST_DIR/bundle" >/dev/null ||
    ! cmp -s "$TMP/$guest/release-public.key" "$GUEST_DIR/release-public.key"; then
    die "$GUEST_ROOT exists with other content; inspect it first"
  fi
  echo "    already installed"
else
  [ ! -L /opt ] && [ ! -L /opt/sendbox ] || die "/opt or /opt/sendbox is a symlink"
  sudo install -d -o 0 -g 0 -m 0755 /opt/sendbox "$GUEST_ROOT" "$GUEST_ROOT/guest" "$GUEST_DIR"
  sudo cp -R "$TMP/$guest/bundle" "$TMP/$guest/release-public.key" "$GUEST_DIR/"
  sudo chown -R 0:0 "$GUEST_ROOT"
  sudo find "$GUEST_ROOT" -type d -exec chmod 0755 {} +
  sudo find "$GUEST_ROOT" -type f -exec chmod 0444 {} +
  sudo find "$GUEST_DIR/bundle/bin" -type f -exec chmod 0555 {} +
fi

echo "==> Installing Apple container $CONTAINER_VERSION"
if installed container && installed container-apiserver; then
  echo "    already installed"
else
  sudo installer -pkg "$TMP/container-$CONTAINER_VERSION-installer-signed.pkg" -target /
  if ! installed container || ! installed container-apiserver; then
    die "container $CONTAINER_VERSION is not active after the install"
  fi
fi

echo "Done. Continue with the live test in docs/apple-runtime.md."
