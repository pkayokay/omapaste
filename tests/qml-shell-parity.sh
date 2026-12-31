#!/usr/bin/env bash
# Shell-level parity checks for capture.sh / paste.sh.
# Run from repo root: bash tests/qml-shell-parity.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

export XDG_STATE_HOME="$TMP/state"
mkdir -p "$XDG_STATE_HOME"
STATE="$XDG_STATE_HOME/omapaste"
PASS=0
FAIL=0

ok() { PASS=$((PASS + 1)); echo "ok: $*"; }
bad() { FAIL=$((FAIL + 1)); echo "FAIL: $*" >&2; }

# --- text capture ---
line=$(printf 'hello-parity' | "$ROOT/capture.sh" text)
type=$(jq -r '.type' <<<"$line")
text=$(jq -r '.text' <<<"$line")
hash=$(jq -r '.hash' <<<"$line")
[[ "$type" == "text" && "$text" == "hello-parity" && -n "$hash" ]] && ok "capture text json" || bad "capture text json ($line)"

# --- ignore-hash skips re-capture ---
printf '%s' "$hash" >"$STATE/qml-ignore-hash"
out=$(printf 'hello-parity' | "$ROOT/capture.sh" text || true)
[[ -z "$out" ]] && ok "ignore-hash skips text" || bad "ignore-hash still emitted: $out"
[[ ! -f "$STATE/qml-ignore-hash" ]] && ok "ignore-hash consumed" || bad "ignore-hash file left behind"

# --- empty / whitespace skipped ---
out=$(printf '   ' | "$ROOT/capture.sh" text || true)
[[ -z "$out" ]] && ok "blank text skipped" || bad "blank text emitted"

# --- image capture (valid PNG from repo samples) ---
png="$ROOT/share/sample-images/sample-red.png"
[[ -f "$png" ]] || { bad "missing sample-red.png"; exit 1; }
line=$(cat "$png" | "$ROOT/capture.sh" "image/png")
itype=$(jq -r '.type' <<<"$line")
ipath=$(jq -r '.path' <<<"$line")
ihash=$(jq -r '.hash' <<<"$line")
[[ "$itype" == "image" && -f "$ipath" && -n "$ihash" ]] && ok "capture image json+file" || bad "capture image ($line)"

# corrupt PNG rejected
badpng="$TMP/corrupt.png"
printf '\x89PNG\r\n\x1a\n\x00\x00\x00\rIHDR\x00\x00\x00\x01\x00\x00\x00\x01\x08\x02\x00\x00\x00\x90wS\xde\x00\x00\x00\x0cIDATx\x9cc\xf8\x0f\x00\x00\x01\x01\x00\x05\x18\xd8N\x00\x00\x00\x00IEND\xaeB`\x82' >"$badpng"
out=$(cat "$badpng" | "$ROOT/capture.sh" "image/png" || true)
[[ -z "$out" ]] && ok "corrupt PNG rejected" || bad "corrupt PNG accepted: $out"

# --- paste.sh copy-text writes ignore + clipboard ---
if command -v wl-copy >/dev/null && command -v wl-paste >/dev/null; then
  printf '%s' "paste-check-body" | "$ROOT/paste.sh" copy-text "pastehash123"
  [[ -f "$STATE/qml-ignore-hash" ]] || bad "paste copy-text missing ignore-hash"
  got=$(cat "$STATE/qml-ignore-hash")
  [[ "$got" == "pastehash123" ]] && ok "paste copy-text ignore-hash" || bad "paste ignore-hash content=$got"
  clip=$(wl-paste --type text --no-newline 2>/dev/null || true)
  [[ "$clip" == "paste-check-body" ]] && ok "paste copy-text wl-copy" || bad "clipboard=$clip"
  [[ -f "$STATE/qml-ignore-until" ]] && ok "paste copy-text ignore-until" || bad "paste missing ignore-until"
else
  bad "wl-copy/wl-paste missing"
fi

out=$(printf 'during-ignore-window' | "$ROOT/capture.sh" text || true)
[[ -z "$out" ]] && ok "ignore-until skips capture" || bad "ignore-until still emitted: $out"

"$ROOT/paste.sh" arm-ignore "" 3
out=$(printf 'still-ignored' | "$ROOT/capture.sh" text || true)
[[ -z "$out" ]] && ok "arm-ignore extends window" || bad "arm-ignore still emitted: $out"

omapaste_uri="file://$STATE/qml-images/sample-ref.png"
out=$(printf '%s' "$omapaste_uri" | "$ROOT/capture.sh" text || true)
[[ -z "$out" ]] && ok "omapaste file uri skipped" || bad "omapaste uri captured: $out"
omapaste_path="$STATE/qml-images/sample-ref.png"
out=$(printf '%s' "$omapaste_path" | "$ROOT/capture.sh" text || true)
[[ -z "$out" ]] && ok "omapaste image path skipped" || bad "omapaste path captured: $out"
gnome_clip=$'copy\nfile://'"$omapaste_path"
out=$(printf '%s' "$gnome_clip" | "$ROOT/capture.sh" text || true)
[[ -z "$out" ]] && ok "omapaste gnome copy block skipped" || bad "gnome block captured: $out"
out=$(printf '%s' "$(basename "$omapaste_path")" | "$ROOT/capture.sh" text || true)
[[ -z "$out" ]] && ok "omapaste hash basename skipped" || bad "hash basename captured: $out"
enc_uri=$(python3 -c "import urllib.parse; print('file://' + urllib.parse.quote('$omapaste_path', safe=''))")
out=$(printf '%s' "$enc_uri" | "$ROOT/capture.sh" text || true)
[[ -z "$out" ]] && ok "encoded file uri skipped" || bad "encoded uri captured: $out"
rm -f "$STATE/qml-ignore-until" "$STATE/qml-ignore-hash"
out=$(printf 'file:///tmp/not-omapaste.png' | "$ROOT/capture.sh" text || true)
[[ -n "$out" ]] && ok "other file uri still captured" || bad "external file uri skipped"

# --- paste.sh copy-image ---
if [[ -f "$ipath" ]]; then
  "$ROOT/paste.sh" copy-image "$ipath" "image/png" "$ihash"
  [[ "$(cat "$STATE/qml-ignore-hash")" == "$ihash" ]] && ok "paste copy-image ignore-hash" || bad "copy-image ignore"
fi

# --- paste rejects image paths outside qml-images ---
outside="$TMP/outside.png"
cp "$png" "$outside"
if "$ROOT/paste.sh" copy-image "$outside" "image/png" "evilhash" 2>/dev/null; then
  bad "paste allowed path outside qml-images"
else
  ok "paste rejects path outside qml-images"
fi

# --- paste.sh paste-many pastes each part in order (stubbed clipboard and keys) ---
MANY="$TMP/many"
mkdir -p "$MANY"
export MANY_LOG="$TMP/many.log"
printf '%s\n' '#!/bin/bash' 'echo "copy ${2:-text} $(sha256sum | cut -c1-64)" >>"$MANY_LOG"' >"$MANY/wl-copy"
printf '%s\n' '#!/bin/bash' 'echo key >>"$MANY_LOG"' >"$MANY/wtype"
chmod +x "$MANY/wl-copy" "$MANY/wtype"
jq -cn --arg good "$ipath" --arg evil "$outside" --arg hash "$ihash" '[
  {type:"text", text:"one\ntwo $(x) \"q\""},
  {type:"image", path:$evil, mime:"image/png", hash:"evil"},
  {type:"image", path:$good, mime:"image/png", hash:$hash},
  {type:"text", text:"three"}
]' | PATH="$MANY:$PATH" "$ROOT/paste.sh" paste-many "" ctrl-v
expected="copy text $(printf 'one\ntwo $(x) "q"' | sha256sum | cut -c1-64)
key
copy image/png $ihash
key
copy text $(printf 'three' | sha256sum | cut -c1-64)
key"
[[ "$(cat "$MANY_LOG")" == "$expected" ]] && ok "paste-many keeps order and skips unmanaged image" || bad "paste-many log: $(cat "$MANY_LOG")"

# --- capture sanitizes evil mime extensions ---
evil_out=$(cat "$png" | "$ROOT/capture.sh" 'image/../../../tmp/evil' || true)
if [[ -n "$evil_out" ]]; then
  epath=$(jq -r '.path // empty' <<<"$evil_out")
  [[ "$epath" == "$STATE/qml-images/"* && "$epath" != *".."* ]] && ok "evil mime stays in qml-images" || bad "evil mime path=$epath"
else
  # PNG validation may reject if mime is not image/png — also fine
  ok "evil mime rejected or contained"
fi

# --- secret MIME stub ---
STUB="$TMP/bin"
mkdir -p "$STUB"
cat >"$STUB/wl-paste" <<'EOF'
#!/bin/bash
if [[ "${1:-}" == "--list-types" ]]; then
  printf '%s\n' 'text/plain' 'x-kde-passwordManagerHint'
  exit 0
fi
# text paste for capture.sh text mode
if [[ "${1:-}" == "--type" && "${2:-}" == "text" ]]; then
  cat
  exit 0
fi
exit 1
EOF
chmod +x "$STUB/wl-paste"

# --- ignore_secrets false: sensitive clipboard is still captured ---
mkdir -p "$TMP/config/omapaste"
printf '%s\n' '{"ignore_secrets": false}' >"$TMP/config/omapaste/qml-config.json"
rm -f "$STATE/qml-ignore-until" "$STATE/qml-ignore-hash"
out=$(CLIPBOARD_STATE=sensitive printf 'visible-secret' | PATH="$STUB:$PATH" XDG_CONFIG_HOME="$TMP/config" XDG_STATE_HOME="$XDG_STATE_HOME" "$ROOT/capture.sh" text 2>/dev/null || true)
[[ -n "$out" ]] && ok "ignore_secrets false captures text" || bad "ignore_secrets false still blocked: $out"

# default ignore_secrets (no config / true)
rm -f "$STATE/qml-ignore-until" "$STATE/qml-ignore-hash"
out=$(PATH="$STUB:$PATH" XDG_CONFIG_HOME="$TMP/empty-config" XDG_STATE_HOME="$XDG_STATE_HOME" "$ROOT/capture.sh" 2>/dev/null || true)
[[ -z "$out" ]] && ok "secret MIME skipped" || bad "secret MIME emitted: $out"

# --- CLIPBOARD_STATE=sensitive ---
rm -f "$STATE/qml-ignore-until" "$STATE/qml-ignore-hash"
out=$(CLIPBOARD_STATE=sensitive PATH="$STUB:$PATH" XDG_CONFIG_HOME="$TMP/empty-config" XDG_STATE_HOME="$XDG_STATE_HOME" "$ROOT/capture.sh" 2>/dev/null || true)
[[ -z "$out" ]] && ok "CLIPBOARD_STATE=sensitive skipped" || bad "sensitive emitted"

# --- history.py SQLite list/save/migrate ---
HDB="$STATE/history.sqlite"
rm -f "$HDB" "$HDB.stamp" "$STATE/qml-history.json" "$STATE/qml-history.json.migrated"
payload='[{"type":"text","text":"hello-sqlite","hash":"h1","ts":1,"kind":"Text","keep":"1d","keep_until":null}]'
printf '%s\n' "$payload" >"$STATE/qml-history.stage.json"
"$ROOT/history.py" save "$HDB" "$STATE/qml-history.stage.json"
listed=$("$ROOT/history.py" list "$HDB")
echo "$listed" | jq -e '.[0].text == "hello-sqlite"' >/dev/null && ok "history.py save+list" || bad "history list: $listed"
[[ -f "$HDB.stamp" ]] && ok "history.py stamp" || bad "missing stamp"
# migrate from legacy JSON when DB empty
rm -f "$HDB" "$HDB.stamp"
printf '%s\n' '[{"type":"text","text":"from-json","hash":"hj","ts":2,"kind":"Text","keep":"forever","keep_until":null}]' >"$STATE/qml-history.json"
migrated=$("$ROOT/history.py" list "$HDB")
echo "$migrated" | jq -e '.[0].text == "from-json"' >/dev/null && ok "history.py migrates json" || bad "migrate: $migrated"
[[ -f "$STATE/qml-history.json.migrated" ]] && ok "legacy json renamed" || bad "json not renamed"

# --- history.py board column + legacy DB migration + same hash across boards ---
rm -f "$HDB" "$HDB.stamp"
python3 - "$HDB" <<'PY'
import sqlite3, sys
conn = sqlite3.connect(sys.argv[1])
conn.execute("""
CREATE TABLE clips (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  type TEXT NOT NULL, hash TEXT NOT NULL, text TEXT, path TEXT,
  mime TEXT, kind TEXT, keep TEXT, keep_until REAL, ts REAL NOT NULL
)
""")
conn.execute("CREATE UNIQUE INDEX idx_clips_hash ON clips(hash) WHERE hash != ''")
conn.execute("INSERT INTO clips (type, hash, text, kind, keep, keep_until, ts) VALUES ('text','hdup','same-clip','Text','1d',NULL,10)")
conn.commit()
conn.close()
PY
board_payload='[{"type":"text","text":"same-clip","hash":"hdup","ts":20,"kind":"Text","keep":"forever","keep_until":null,"board":"Pinned"},{"type":"text","text":"same-clip","hash":"hdup","ts":10,"kind":"Text","keep":"1d","keep_until":null}]'
printf '%s\n' "$board_payload" >"$STATE/qml-history.stage.json"
"$ROOT/history.py" save "$HDB" "$STATE/qml-history.stage.json"
board_listed=$("$ROOT/history.py" list "$HDB")
echo "$board_listed" | jq -e 'length == 2 and .[0].board == "Pinned" and (.[1].board // "") == ""' >/dev/null \
  && ok "history.py migrates board column and allows same hash in clipboard + pinboard" \
  || bad "history board migration: $board_listed"

emoji_board="aaaaaaaaaaaaaaaaaaaaaaa📌"
printf '[{"type":"text","text":"emoji-board-clip","hash":"hemoji","ts":30,"kind":"Text","keep":"forever","keep_until":null,"board":"%s"}]\n' "$emoji_board" >"$STATE/qml-history.stage.json"
"$ROOT/history.py" save "$HDB" "$STATE/qml-history.stage.json"
emoji_listed=$("$ROOT/history.py" list "$HDB")
echo "$emoji_listed" | jq -e --arg b "$emoji_board" '.[0].board == $b' >/dev/null \
  && ok "history.py round-trips 24-code-point emoji board name" \
  || bad "emoji board round-trip: $emoji_listed"

# --- scoped saves: save-clipboard preserves pins, save-boards preserves clipboard ---
printf '[{"type":"text","text":"fresh-clip","hash":"hclip1","ts":40,"kind":"Text","keep":"1d","keep_until":null}]\n' >"$STATE/service.stage.json"
"$ROOT/history.py" save-clipboard "$HDB" "$STATE/service.stage.json"
scoped_listed=$("$ROOT/history.py" list "$HDB")
echo "$scoped_listed" | jq -e 'length == 2 and any(.[]; .hash == "hclip1" and (.board // "") == "") and any(.[]; .hash == "hemoji")' >/dev/null \
  && ok "history.py save-clipboard preserves existing pinboard rows" \
  || bad "save-clipboard lost pins: $scoped_listed"

printf '[{"type":"text","text":"pinned-clip","hash":"hpin1","ts":50,"kind":"Text","keep":"forever","keep_until":null,"board":"Work"}]\n' >"$STATE/overlay.stage.json"
"$ROOT/history.py" save-boards "$HDB" "$STATE/overlay.stage.json"
scoped_listed2=$("$ROOT/history.py" list "$HDB")
echo "$scoped_listed2" | jq -e 'length == 2 and any(.[]; .hash == "hclip1" and (.board // "") == "") and any(.[]; .hash == "hpin1" and .board == "Work")' >/dev/null \
  && ok "history.py save-boards preserves existing clipboard rows" \
  || bad "save-boards lost clipboard: $scoped_listed2"

# --- atomic image cleanup: pinned image survives clipboard expiry, picker guard protects until prune-image ---
img_pin="$STATE/qml-images/pinned-keep.png"
cp "$png" "$img_pin"
printf '[{"type":"image","path":"%s","mime":"image/png","hash":"himg1","ts":60,"kind":"Image","keep":"1d","keep_until":null},{"type":"image","path":"%s","mime":"image/png","hash":"himg1","ts":61,"kind":"Image","keep":"forever","keep_until":null,"board":"Pinned"}]\n' "$img_pin" "$img_pin" >"$STATE/all-img.stage.json"
"$ROOT/history.py" save "$HDB" "$STATE/all-img.stage.json"
printf '[]\n' >"$STATE/empty-clip.stage.json"
"$ROOT/history.py" save-clipboard "$HDB" "$STATE/empty-clip.stage.json"
[[ -f "$img_pin" ]] && ok "save-clipboard preserves image still referenced by pinboard" || bad "pinned image deleted on clipboard expiry"

printf '%s\n' "$img_pin" >"$STATE/qml-picker-image"
printf '[]\n' >"$STATE/empty-boards.stage.json"
"$ROOT/history.py" save-boards "$HDB" "$STATE/empty-boards.stage.json"
[[ -f "$img_pin" ]] && ok "picker guard protects unpinned image while picker is open" || bad "picker guard failed to protect image"

rm -f "$STATE/qml-picker-image"
"$ROOT/history.py" prune-image "$HDB" "$img_pin"
[[ ! -f "$img_pin" ]] && ok "prune-image removes unreferenced image after picker closes" || bad "prune-image left orphan behind"

echo
echo "shell parity: $PASS passed, $FAIL failed"
[[ "$FAIL" -eq 0 ]]
