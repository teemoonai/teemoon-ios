#!/usr/bin/env bash
# Makes sure an Android SDK with what kotlin/android needs (platform 36, build-tools 36.0.0) is
# present, without sudo. Uses $ANDROID_HOME when it already has both, as GitHub's Ubuntu images
# do; otherwise installs Google's command-line tools (pinned by sha256) into a cache under $HOME
# and lets sdkmanager fetch the two packages. Writes ANDROID_HOME to $GITHUB_ENV when set.
set -euo pipefail
packages=("platforms;android-36" "build-tools;36.0.0")
has_all() { [ -d "$1/platforms/android-36" ] && [ -d "$1/build-tools/36.0.0" ]; }

sdk="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}"
if [ -z "${NEARAI_CI_FORCE_INSTALL:-}" ] && [ -n "$sdk" ] && has_all "$sdk"; then
  echo "$sdk"
  exit 0
fi

sdk="${NEARAI_CI_CACHE:-$HOME/.cache/nearai-ci}/android-sdk"
tools="$sdk/cmdline-tools/latest"
if [ ! -x "$tools/bin/sdkmanager" ]; then
  # Google's command-line tools 19.0; the sha1 Google publishes in repository2-3.xml is
  # 5fdcc763663eefb86a5b8879697aa6088b041e70.
  zip="$sdk/commandlinetools.zip"
  mkdir -p "$sdk"
  curl -fsSL -o "$zip" https://dl.google.com/android/repository/commandlinetools-linux-13114758_latest.zip
  echo "7ec965280a073311c339e571cd5de778b9975026cfcbe79f2b1cdcb1e15317ee  $zip" | sha256sum -c -
  rm -rf "$sdk/cmdline-tools.tmp"
  python3 -c 'import sys, zipfile; zipfile.ZipFile(sys.argv[1]).extractall(sys.argv[2])' "$zip" "$sdk/cmdline-tools.tmp"
  mkdir -p "$sdk/cmdline-tools"
  rm -rf "$tools"
  mv "$sdk/cmdline-tools.tmp/cmdline-tools" "$tools"
  rm -rf "$sdk/cmdline-tools.tmp" "$zip"
  chmod +x "$tools"/bin/*
fi
if ! has_all "$sdk"; then
  yes | "$tools/bin/sdkmanager" --sdk_root="$sdk" --licenses >/dev/null || true
  "$tools/bin/sdkmanager" --sdk_root="$sdk" "${packages[@]}"
fi
has_all "$sdk"
if [ -n "${GITHUB_ENV:-}" ]; then echo "ANDROID_HOME=$sdk" >>"$GITHUB_ENV"; fi
echo "$sdk"
