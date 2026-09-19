#!/usr/bin/env bash
# Regression check for the create-path resource limits (title cap, multipart part cap).
# Every case must be REJECTED or CLAMPED, never accepted verbatim — each one was a single
# request that could OOM-kill the 250 MB container or store an unmetered multi-MB row.
#
#   nim c -o:/tmp/pb pastebin-api/src/main.nim
#   pastebin-api/tests/e2e_limits.sh /tmp/pb /tmp/pb-data
set -uo pipefail
BIN="$1"; DIR="$2"; PORT="${3:-18080}"
rm -rf "$DIR"; mkdir -p "$DIR/blobs"
SQLITE_PATH="$DIR/db.sqlite" BLOB_STORAGE_PATH="$DIR/blobs" PORT="$PORT" ADMIN_TOKEN=tok "$BIN" >"$DIR/log" 2>&1 &
API=$!; trap 'kill $API 2>/dev/null' EXIT
for i in $(seq 40); do curl -sf "http://127.0.0.1:$PORT/api/pastes" >/dev/null && break; sleep 0.25; done
fail=0
chk(){ if [ "$2" = "$3" ]; then echo "ok   $1 ($2)"; else echo "FAIL $1: got $2 want $3"; fail=1; fi; }

# 1. title cap — a 1 MB title must come back clamped to 100 runes + ellipsis, not stored verbatim
python3 -c 'import json;print(json.dumps({"content":"x","title":"A"*1000000}))' > "$DIR/t.json"
id=$(curl -s -XPOST -H 'Content-Type: application/json' --data-binary @"$DIR/t.json" \
      "http://127.0.0.1:$PORT/api/pastes" | python3 -c 'import sys,json;print(json.load(sys.stdin)["id"])')
tlen=$(curl -s "http://127.0.0.1:$PORT/api/pastes/$id" | python3 -c 'import sys,json;print(len(json.load(sys.stdin)["title"]))')
chk "title clamped to 101 chars" "$tlen" "101"

# 2. derived title — an untitled paste's title comes off the first line under the SAME cap
python3 -c 'import json;print(json.dumps({"content":"B"*1000}))' > "$DIR/u.json"
id=$(curl -s -XPOST -H 'Content-Type: application/json' --data-binary @"$DIR/u.json" \
      "http://127.0.0.1:$PORT/api/pastes" | python3 -c 'import sys,json;print(json.load(sys.stdin)["id"])')
tlen=$(curl -s "http://127.0.0.1:$PORT/api/pastes/$id" | python3 -c 'import sys,json;print(len(json.load(sys.stdin)["title"]))')
chk "derived title clamped to 101 chars" "$tlen" "101"

# 3. multipart part cap — 5000 empty parts must be refused
python3 -c 'import sys;sys.stdout.write("--x\r\n\r\n"*5000 + "--x--\r\n")' > "$DIR/parts.bin"
code=$(curl -s -o /dev/null -w '%{http_code}' -XPOST \
        -H 'Content-Type: multipart/form-data; boundary=x' \
        --data-binary @"$DIR/parts.bin" "http://127.0.0.1:$PORT/api/files/upload")
chk "part-count flood rejected" "$code" "400"

# 4. control — a normal paste still works
code=$(curl -s -o /dev/null -w '%{http_code}' -XPOST -H 'Content-Type: application/json' \
        -d '{"content":"hello","title":"normal"}' "http://127.0.0.1:$PORT/api/pastes")
chk "normal paste still accepted" "$code" "200"
exit $fail
