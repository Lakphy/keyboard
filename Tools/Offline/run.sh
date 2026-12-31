#!/bin/sh
# Keep local IPC for Xcode, AppKit and the optional teacher. Deny outbound IP connections.
set -eu
[ "$#" -gt 0 ] || { echo "Usage: $0 command [arguments ...]" >&2; exit 2; }
export KEYBOARD_OFFLINE=1 PIP_NO_INDEX=1 PIP_DISABLE_PIP_VERSION_CHECK=1
export PYTHONDONTWRITEBYTECODE=1 GIT_NO_LAZY_FETCH=1
# SwiftPM's inner sandbox cannot nest inside this one on macOS.
export KEYBOARD_SWIFT_FLAGS=--disable-sandbox
exec /usr/bin/sandbox-exec -p '(version 1)(allow default)(deny network-outbound (remote ip "*:*"))' "$@"
