#!/bin/bash
# Package one already signed QA build as two independently installed apps.
set -euo pipefail
umask 077

if [[ $# -lt 2 || $# -gt 3 ]]; then
  echo "Usage: $0 /path/to/signed-QA/Runner.app /path/to/output [device-id]" >&2
  exit 2
fi

source_app="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"
dest="$(cd "$2" && pwd)"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
base_id="io.github.zuohang1412.yangyang"
plist="/usr/libexec/PlistBuddy"

codesign --verify --deep --strict "$source_app"
[[ "$("$plist" -c 'Print :CFBundleIdentifier' "$source_app/Info.plist")" == "$base_id" ]]
[[ "$("$plist" -c 'Print :CFBundleDisplayName' "$source_app/Info.plist")" == "秧秧 A" ]]
security cms -D -i "$source_app/embedded.mobileprovision" > "$scratch/profile.plist"
codesign -d --entitlements - --xml "$source_app" > "$scratch/original.plist" 2>/dev/null
identity="$(python3 - "$scratch/profile.plist" "$scratch/original.plist" "$base_id" <<'PY'
import hashlib
import plistlib
import sys

profile = plistlib.load(open(sys.argv[1], "rb"))
original = plistlib.load(open(sys.argv[2], "rb"))
team = profile["TeamIdentifier"][0]
assert profile["ProvisionedDevices"]
assert profile["Entitlements"]["get-task-allow"]
assert profile["Entitlements"]["application-identifier"] == team + ".*"
assert original["application-identifier"] == team + "." + sys.argv[3]
assert original["get-task-allow"]
assert set(original) <= {"application-identifier", "com.apple.developer.team-identifier", "get-task-allow"}
print(hashlib.sha1(profile["DeveloperCertificates"][0]).hexdigest())
PY
)"

version="$("$plist" -c 'Print :CFBundleShortVersionString' "$source_app/Info.plist")"
build="$("$plist" -c 'Print :CFBundleVersion' "$source_app/Info.plist")"
mkdir -p "$scratch/A/Payload" "$scratch/B/Payload"
ditto "$source_app" "$scratch/A/Payload/Runner.app"
ditto "$source_app" "$scratch/B/Payload/Runner.app"
app_b="$scratch/B/Payload/Runner.app"
team="$("$plist" -c 'Print :com.apple.developer.team-identifier' "$scratch/original.plist")"
"$plist" -c "Set :CFBundleIdentifier $base_id.qa.b" "$app_b/Info.plist"
"$plist" -c 'Set :CFBundleDisplayName 秧秧 B' "$app_b/Info.plist"
"$plist" -c "Set :application-identifier $team.$base_id.qa.b" "$scratch/original.plist"
codesign --force --sign "$identity" --entitlements "$scratch/original.plist" "$app_b"
codesign --verify --deep --strict "$app_b"
for slot in A B; do
  name="YangYang-$version+$build-USB-$slot.ipa"
  (cd "$scratch/$slot" && COPYFILE_DISABLE=1 /usr/bin/zip -qry "$scratch/$name" Payload)
  mv "$scratch/$name" "$dest/$name"
  echo "$name"
done

if [[ $# -eq 3 ]]; then
  for slot in B A; do
    xcrun devicectl device install app --device "$3" "$scratch/$slot/Payload/Runner.app"
  done
  xcrun devicectl device info apps --device "$3" --bundle-id "$base_id"
  xcrun devicectl device info apps --device "$3" --bundle-id "$base_id.qa.b"
fi
