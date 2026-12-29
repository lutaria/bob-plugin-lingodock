#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
node --check Plugin/main.js
swiftc -swift-version 5 -parse-as-library -D TESTING -target "$(uname -m)-apple-macos13.0" \
    Sources/{Account,Bridge,Credentials,LocalHTTP,Translate}.swift Tests/{Checks,TestTransport}.swift -o .build/checks
node Tests/BobHarness.cjs
