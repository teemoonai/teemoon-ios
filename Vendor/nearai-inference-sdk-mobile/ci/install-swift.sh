#!/usr/bin/env bash
# Installs the Swift toolchain CI builds with, from download.swift.org, and checks its signature.
#   ci/install-swift.sh VERSION    (Linux: the Ubuntu 24.04 build; macOS: the .pkg toolchain)
#
# On Linux it needs no sudo: the toolchain goes to a cache under $HOME, reused when present, and
# gpg uses a keyring of its own. The system libraries the toolchain links against (libcurl,
# libxml2, libstdc++ and so on) must already be on the machine.
set -euo pipefail
version="$1"
base="https://download.swift.org/swift-$version-release"
work="$(mktemp -d)"
cd "$work"
case "$(uname -s)" in
  Linux)
    prefix="${NEARAI_CI_CACHE:-$HOME/.cache/nearai-ci}/swift-$version"
    if [ ! -x "$prefix/usr/bin/swift" ]; then
      name="swift-$version-RELEASE-ubuntu24.04"
      curl -fsSLO "$base/ubuntu2404/swift-$version-RELEASE/$name.tar.gz"
      curl -fsSLO "$base/ubuntu2404/swift-$version-RELEASE/$name.tar.gz.sig"
      export GNUPGHOME="$work/gnupg"
      mkdir -m 700 "$GNUPGHOME"
      curl -fsSL --compressed https://www.swift.org/keys/all-keys.asc | gpg --import -q
      gpg --verify "$name.tar.gz.sig" "$name.tar.gz"
      rm -rf "$prefix.tmp"
      mkdir -p "$prefix.tmp"
      tar xzf "$name.tar.gz" -C "$prefix.tmp" --strip-components=1
      rm -rf "$prefix"
      mv "$prefix.tmp" "$prefix"
    fi
    # The toolchain is built for Ubuntu 24.04. Newer releases dropped libxml2.so.2 (Ubuntu 25.10
    # ships libxml2.so.16), so when it is missing, take 24.04's libxml2 and the ICU it links
    # against from the noble release pocket, pinned by sha256, into the toolchain's cache.
    compat="$prefix/compat-lib"
    missing() { LD_LIBRARY_PATH="$compat${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}" ldd "$@" 2>/dev/null | grep 'not found' | sort -u || true; }
    if [ -n "${NEARAI_CI_FORCE_INSTALL:-}" ] || missing "$prefix/usr/bin/swift-test" | grep -q 'libxml2.so.2'; then
      mkdir -p "$compat"
      for deb in \
        "main/libx/libxml2/libxml2_2.9.14+dfsg-1.3ubuntu3_amd64.deb 8c4efd7abe155df3cf0f9b64d659f2d866215785f8e8c44234fbb341d58cc967" \
        "main/i/icu/libicu74_74.2-1ubuntu3_amd64.deb d29c97a21a3e3254731cfac186e4d4e611e5e67d2c9a0430f6acfbd9acaefa2e"; do
        read -r path sum <<<"$deb"
        curl -fsSL -o pkg.deb "http://archive.ubuntu.com/ubuntu/pool/$path"
        echo "$sum  pkg.deb" | sha256sum -c -
        rm -rf pkg && dpkg-deb -x pkg.deb pkg
        cp -a pkg/usr/lib/x86_64-linux-gnu/*.so* "$compat/"
      done
    fi
    if [ -d "$compat" ]; then
      echo "LD_LIBRARY_PATH=$compat${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}" >>"${GITHUB_ENV:-/dev/stdout}"
    fi
    # SwiftPM compiles the package manifest into the temporary directory and runs it there. Where
    # that directory is mounted noexec (as /tmp is on some self-hosted runners), use one that is not.
    probe="$(mktemp "${TMPDIR:-/tmp}/exec-probe.XXXXXX")"
    printf '#!/bin/sh\nexit 0\n' >"$probe" && chmod +x "$probe"
    if ! "$probe" 2>/dev/null; then
      tmp="${RUNNER_TEMP:-$prefix/..}/swift-tmp"
      mkdir -p "$tmp"
      echo "TMPDIR=$tmp" >>"${GITHUB_ENV:-/dev/stdout}"
      echo "${TMPDIR:-/tmp} is noexec: TMPDIR=$tmp"
    fi
    rm -f "$probe"
    # Any other library the toolchain needs must already be on the machine. (6.3's libXCTest.so does not say that its own lie beside it.)
    unresolved="$(LD_LIBRARY_PATH="$prefix/usr/lib/swift/linux${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}" missing "$prefix"/usr/bin/swift-* "$prefix"/usr/lib/swift/linux/*.so)"
    if [ -n "$unresolved" ]; then
      echo "the Swift toolchain needs libraries this machine lacks:" >&2
      echo "$unresolved" >&2
      exit 1
    fi
    echo "$prefix/usr/bin" >>"${GITHUB_PATH:-/dev/stdout}"
    ;;
  Darwin)
    name="swift-$version-RELEASE-osx"
    curl -fsSLO "$base/xcode/swift-$version-RELEASE/$name.pkg"
    pkgutil --check-signature "$name.pkg"
    sudo installer -pkg "$name.pkg" -target /
    echo "/Library/Developer/Toolchains/swift-$version-RELEASE.xctoolchain/usr/bin" >>"$GITHUB_PATH"
    ;;
esac
