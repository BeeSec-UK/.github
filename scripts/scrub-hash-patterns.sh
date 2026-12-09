#!/usr/bin/env bash
# Turn a plain-text client name list into HMAC-SHA256 hashes for
# CLIENT_SCRUB_PATTERNS.  One name per input line, one hash per output line.
#
#   printf 'Acme Widgets\nglobex.example\n' | bash scripts/scrub-hash-patterns.sh <key>
#
# The key is CLIENT_SCRUB_KEY.  Each name is lowercased, split on
# non-alphanumeric boundaries, and the tokens are joined by a single space
# before hashing, so "Acme-Widgets", "acme widgets" and "acme.widgets" all
# produce the same hash.
set -euo pipefail
[ "${1:-}" ] || { echo "usage: scrub-hash-patterns.sh <hmac-key>" >&2; exit 1; }
python3 -I -c "
import hmac, hashlib, re, sys
key = sys.argv[1].encode()
for line in sys.stdin:
    text = line.strip()
    if not text:
        continue
    tokens = [t for t in re.split(r'[^a-z0-9]+', text.lower()) if t]
    print(hmac.new(key, ' '.join(tokens).encode(), hashlib.sha256).hexdigest())
" "$1"
