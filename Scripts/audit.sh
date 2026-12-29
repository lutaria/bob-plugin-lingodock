#!/bin/bash
# Check a clean source tree or an expanded distribution. Print only paths on failure.
set -euo pipefail
target="${1:?Provide a clean archive directory to inspect}"
test -d "$target"
cd "$target"
export LC_ALL=C
if find . \( -name .git -o -name node_modules -o -name .build -o -name '*.bobplugin' -o -name install.json -o -name 'auth.json' -o -name '*.key' -o -name '*.log' -o -name '.env*' -o -name '*.pem' -o -name '*.mobileprovision' \) -print | grep .; then
    echo "Unexpected local data in archive" >&2
    exit 1
fi
find . -type f -exec /usr/bin/perl -0777 -ne '
  if (m{(?:/[U]sers/[^/\s]{1,60}/|/var/folders/[a-zA-Z0-9]{2}/[a-zA-Z0-9_-]{10,}/|-----BEGIN [A-Z ]*PRIVATE KEY-----|\bsk-(?:proj-)?[A-Za-z0-9_-]{20,}|\b(?:gh[pousr]_|github_pat_)[A-Za-z0-9_]{24,}|eyJ[A-Za-z0-9_-]{15,}\.[A-Za-z0-9_-]{12,}\.|"(?:(?:access|id|refresh)_token|pairKey|ticket|bootstrap)"\s*:\s*"[A-Za-z0-9_-]{24,}"|Bearer [a-zA-Z0-9._-]{24,})}) {
    print STDERR "Possible private material in $ARGV\n";
    $bad=1;
  }
  END {exit 1 if $bad}
' {} +
echo "PASS distribution file and credential checks"
