#!/bin/bash
# Builds the Chrome Web Store upload for the "AgentPanda" Chrome extension (Google Meet speaker names):
#   dist/agentpanda-<version>.zip
# The zip leaves out tests and docs, and the manifest's "key": that key only pins the ID of the
# unpacked developer copy (jegnofpmgnfllifpdpkhcokaopeocpbb); the store gives the item its own ID,
# which must then be added to MeetExtensionBridge.extensionOrigins in the Mac app.
set -euo pipefail
cd "$(dirname "$0")/.."

version=$(python3 -I -c 'import json; print(json.load(open("extension/manifest.json"))["version"])')
out="dist/agentpanda-$version.zip"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

rsync -a --exclude tests --exclude '*.md' --exclude '*.svg' --exclude '.DS_Store' extension/ "$work/"
python3 -I - "$work/manifest.json" <<'PY'
import json, sys
path = sys.argv[1]
manifest = json.load(open(path))
manifest.pop("key", None)
assert len(manifest["description"]) <= 132, "the store allows 132 characters of description"
json.dump(manifest, open(path, "w"), indent=2, ensure_ascii=False)
PY

mkdir -p dist
rm -f "$out"
(cd "$work" && zip -qr -X - .) > "$out"
echo "$out"
