#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
test -f .build/latest || bash Scripts/build.sh
swiftc -parse-as-library -swift-version 5 -D PREVIEW Sources/*.swift Scripts/Preview.swift -o .build/preview
.build/preview "$(cat .build/latest)/Contents/Resources/AppIcon.icns" Docs/Setup.png
