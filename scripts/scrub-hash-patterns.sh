#!/usr/bin/env bash
# Turn a plain-text client name list into HMAC-SHA256 hashes for
# CLIENT_SCRUB_PATTERNS.  One name per input line, one hash per output line.
#
#   export CLIENT_SCRUB_KEY=<key>
#   printf 'Acme Widgets\nglobex.example\n' | bash scripts/scrub-hash-patterns.sh
#
# The key is read from the CLIENT_SCRUB_KEY environment variable so it
# does not appear in shell history or the process list.  Each name is
# lowercased, split on non-alphanumeric boundaries, and the tokens are
# joined by a single space before hashing, so "Acme-Widgets",
# "acme widgets" and "acme.widgets" all produce the same hash.  Names
# longer than five tokens are refused, because the step checks n-grams
# of up to five tokens and would never match them.
set -euo pipefail
[ "${CLIENT_SCRUB_KEY:-}" ] || { echo "error: set CLIENT_SCRUB_KEY in the environment" >&2; exit 1; }
python3 -I -c "
import hmac, hashlib, re, sys, os
MAX_N = 5
key = os.environ['CLIENT_SCRUB_KEY'].encode()
for line in sys.stdin:
    text = line.strip()
    if not text:
        continue
    tokens = [t for t in re.split(r'[^a-z0-9]+', text.lower()) if t]
    if len(tokens) > MAX_N:
        print(f'error: \"{text}\" has {len(tokens)} tokens, max is {MAX_N}', file=sys.stderr)
        sys.exit(1)
    print(hmac.new(key, ' '.join(tokens).encode(), hashlib.sha256).hexdigest())
"
