#!/bin/sh
# The app target's "Stamp git sha" phase: writes TeemoonBuild.plist into the bundle's resources; Settings' version line
# reads "beta" when it carries TeemoonGitSHA; TeemoonBuildTime (UTC, ISO 8601) is written only beside a sha. Never touch the processed Info.plist: that made a cycle with the extension
# embed. Never stamp when ACTION=install (Archive: TestFlight, App Store). Source: TEEMOON_GIT_SHA in any
# configuration (the Mac's Release dev install from a git archive), else git in Debug. Hex only, so the XML stays XML.
set -u
dir="${TARGET_BUILD_DIR}/${UNLOCALIZED_RESOURCES_FOLDER_PATH}"
out="$dir/TeemoonBuild.plist"
# The phase's second declared output: its path names the sha and action, so a new TEEMOON_GIT_SHA reruns the phase.
stamp="${DERIVED_FILE_DIR}/TeemoonGitSHA-${TEEMOON_GIT_SHA:-}-${ACTION:-}.stamp"

sha=""
if [ "${ACTION:-}" != "install" ]; then
    sha=$(printf '%s' "${TEEMOON_GIT_SHA:-}" | tr -cd '0-9a-fA-F')
    [ "$sha" = "$(printf '%s' "${TEEMOON_GIT_SHA:-}" | tr -d '[:space:]')" ] || sha=""
    if [ -z "$sha" ] && [ -z "$(printf '%s' "${TEEMOON_GIT_SHA:-}" | tr -d '[:space:]')" ] && [ "${CONFIGURATION:-}" = "Debug" ]; then
        sha=$(git -C "${SRCROOT}" rev-parse --short HEAD 2>/dev/null | tr -cd '0-9a-fA-F') || sha=""
        [ -n "$sha" ] || echo "warning: stamp_git_sha: git rev-parse failed; the version line will read 'dev' without a sha"
    fi
fi

if [ -n "$sha" ]; then
    built=$(date -u +%Y-%m-%dT%H:%M:%SZ | tr -cd '0-9TZ:-')
    entry="	<key>TeemoonGitSHA</key>
	<string>$sha</string>
"
    [ -n "$built" ] && entry="${entry}	<key>TeemoonBuildTime</key>
	<string>$built</string>
"
else entry=""; fi
body="<?xml version=\"1.0\" encoding=\"UTF-8\"?>
<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">
<plist version=\"1.0\">
<dict>
${entry}</dict>
</plist>"

mkdir -p "$dir" "${DERIVED_FILE_DIR}" || exit 1
printf '%s\n' "$body" >"$out" || exit 1
touch "$stamp" 2>/dev/null || echo "warning: stamp_git_sha: TEEMOON_GIT_SHA is not a file-name-safe sha; the phase may rerun"
exit 0
