#!/usr/bin/env bash
# Tests hive_message_crypt.sh. Run it from anywhere:
#
#   github/scripts/tests/hive_message_crypt_test.sh
#
# It works in a temporary folder and touches no real key. With Node.js on the
# machine it also checks the format against a second implementation written
# from the format text alone, in both directions. That second implementation
# follows the same steps as hive_message_crypt.ps1. Node is used by this test
# only; the scripts themselves do not need it.

set -u
HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
CRYPT="$HERE/../hive_message_crypt.sh"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
export XHIVEX_KEYS_DIR="$TMP/keys"

pass=0 fail=0
ok() { pass=$((pass + 1)); printf '  ok    %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf '  FAIL  %s\n' "$1"; }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (got '$2', wanted '$3')"; fi; }

echo "keys"
"$CRYPT" keygen scout 2>/dev/null; check "keygen makes a key" $? 0
check "key file is mode 600" "$(stat -c %a "$XHIVEX_KEYS_DIR/scout.key" 2>/dev/null || stat -f %Lp "$XHIVEX_KEYS_DIR/scout.key")" 600
grep -Eq '^xhk1\.[0-9a-f]{64}$' "$XHIVEX_KEYS_DIR/scout.key" && ok "key file has the documented shape" || bad "key file shape"
"$CRYPT" keygen scout 2>/dev/null; check "keygen refuses to replace a key" $? 3
id=$("$CRYPT" keyid scout); [[ "$id" =~ ^[0-9a-f]{8}$ ]] && ok "keyid prints 8 hex characters" || bad "keyid: $id"
"$CRYPT" import org-abc234 < "$XHIVEX_KEYS_DIR/scout.key" 2>/dev/null; check "import installs a key from stdin" $? 0
check "an imported key has the same id" "$("$CRYPT" keyid org-abc234)" "$id"
printf 'not a key\n' | "$CRYPT" import other 2>/dev/null; check "import refuses text that is not a key" $? 3
"$CRYPT" keyid missing 2>/dev/null; check "a missing key file is reported" $? 3
"$CRYPT" keyid '../x' 2>/dev/null; check "a path to a missing key is reported" $? 3
"$CRYPT" keyid 'bad name' 2>/dev/null; check "a bad key name is refused" $? 2

echo "round trips"
roundtrip() { # $1 = label, $2 = file with the text
    "$CRYPT" encrypt scout "$2" > "$TMP/env" 2>"$TMP/err" || { bad "$1: encrypt failed: $(cat "$TMP/err")"; return; }
    "$CRYPT" decrypt scout "$TMP/env" > "$TMP/out" 2>"$TMP/err" || { bad "$1: decrypt failed: $(cat "$TMP/err")"; return; }
    if cmp -s "$2" "$TMP/out"; then ok "$1"; else bad "$1: the text came back different"; fi
}
: > "$TMP/m0"; roundtrip "empty text" "$TMP/m0"
printf 'a' > "$TMP/m1"; roundtrip "1 byte" "$TMP/m1"
printf '%015d' 0 > "$TMP/m15"; roundtrip "15 bytes" "$TMP/m15"
printf '%016d' 0 > "$TMP/m16"; roundtrip "16 bytes (one cipher block)" "$TMP/m16"
printf '%017d' 0 > "$TMP/m17"; roundtrip "17 bytes" "$TMP/m17"
printf 'Deploy at 14:00 \xe2\x80\x94 "quotes", \xc3\xbcn\xc3\xafc\xc3\xb6d\xc3\xa9, $HOME, `x`, back\\slash\n\nlast line, no newline' > "$TMP/mtext"
roundtrip "text with quotes, UTF-8 and blank lines" "$TMP/mtext"
printf 'ends with newlines\n\n\n' > "$TMP/mnl"; roundtrip "trailing newlines are kept" "$TMP/mnl"
head -c 20000 /dev/urandom | base64 > "$TMP/m20k"; roundtrip "27,000 characters" "$TMP/m20k"
head -c 300000 /dev/urandom | base64 > "$TMP/m400k"; roundtrip "400,000 characters" "$TMP/m400k"
head -c 5000 /dev/urandom > "$TMP/mbin"; roundtrip "5,000 arbitrary bytes" "$TMP/mbin"
check "stdin to stdout gives the text back" "$(printf 'via pipes' | "$CRYPT" encrypt scout | "$CRYPT" decrypt scout)" "via pipes"

echo "the envelope"
env=$(printf 'hello hive' | "$CRYPT" encrypt scout)
[[ "$env" =~ ^xhv1\.[0-9a-f]{8}\.[A-Za-z0-9+/]+=*\.[0-9a-f]{64}$ ]] && ok "has the documented shape, on one line" || bad "shape: $env"
check "carries the key id" "$(printf '%s' "$env" | cut -d. -f2)" "$id"
env2=$(printf 'hello hive' | "$CRYPT" encrypt scout)
[ "$env" != "$env2" ] && ok "the same text encrypts differently each time" || bad "two encryptions were identical"
wrapped=$(printf '%s' "$env" | fold -w 50)
check "an envelope broken across lines still decrypts" "$(printf '  %s\r\n\n' "$wrapped" | "$CRYPT" decrypt scout 2>/dev/null)" "hello hive"

echo "refusals"
refused() { # $1 = label, $2 = envelope, $3 = key
    local out st
    out=$(printf '%s' "$2" | "$CRYPT" decrypt "$3" 2>/dev/null); st=$?
    if [ "$st" = 4 ] && [ -z "$out" ]; then ok "$1"; else bad "$1 (status $st, printed '${out:0:20}')"; fi
}
IFS=. read -r v eid body tag <<< "$env"
flip() { local s=$1 c=${1:10:1}; if [ "$c" = A ]; then c=B; else c=A; fi; printf '%s' "${s:0:10}$c${s:11}"; }
refused "one character of the body changed" "$v.$eid.$(flip "$body").$tag" scout
refused "one character of the tag changed" "$v.$eid.$body.$(printf '%s' "$tag" | tr '0-9a-f' '1-9a-f0')" scout
refused "the body cut short" "$v.$eid.${body:0:24}.$tag" scout
refused "the body of another message with this tag" "$v.$eid.$(printf '%s' "$env2" | cut -d. -f3).$tag" scout
refused "plain text" "the build is green" scout
refused "an unknown version" "xhv2.$eid.$body.$tag" scout
refused "a fifth part" "$env.extra" scout
"$CRYPT" keygen other 2>/dev/null
refused "a message for another key" "$env" other
oid=$("$CRYPT" keyid other)
refused "another key's id put on the message" "$v.$oid.$body.$tag" other

echo "the key stays off command lines"
if [ -r /proc/self/cmdline ]; then
    secret=$(cut -d. -f2 "$XHIVEX_KEYS_DIR/scout.key")
    mac=$(printf 'xhivex mac v1\n%s' "$(cat "$XHIVEX_KEYS_DIR/scout.key")" | openssl dgst -sha256 -r | cut -d' ' -f1)
    seen=0
    ( while :; do "$CRYPT" encrypt scout "$TMP/m400k" 2>/dev/null | "$CRYPT" decrypt scout >/dev/null 2>&1; done ) &
    loop=$!
    for _ in $(seq 1 400); do
        # Matched inside bash: a grep would carry the two values as its own arguments.
        all=$(cat /proc/[0-9]*/cmdline 2>/dev/null | tr '\0' ' ')
        case "$all" in *"$secret"* | *"$mac"*) seen=1; break ;; esac
    done
    kill "$loop" 2>/dev/null; wait "$loop" 2>/dev/null
    check "no process argument held the key or the MAC key in 400 looks" "$seen" 0
else
    echo "  skip  no /proc on this system"
fi

echo "the tag is a standard HMAC-SHA-256"
mac=$(printf 'xhivex mac v1\n%s' "$(cat "$XHIVEX_KEYS_DIR/scout.key")" | openssl dgst -sha256 -r | cut -d' ' -f1)
std=$(printf '%s' "$v.$eid.$body" | openssl dgst -sha256 -mac HMAC -macopt "hexkey:$mac" -r | cut -d' ' -f1)
check "openssl's own HMAC gives the same tag" "$tag" "$std"

echo "the fixed test message in the header of hive_message_crypt.ps1"
printf 'xhk1.000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f\n' | "$CRYPT" import vector 2>/dev/null
check "the published test key has the id the header names" "$("$CRYPT" keyid vector)" 214dc757
vec='xhv1.214dc757.U2FsdGVkX19mWhvlmVjXfq4si0e5Iuy1kb3inkRaWkQ=.c726d9a2f594dac32975f8d45728e95e66214006b177f3356b4f867832a20d78'
check "the published envelope decrypts to its text" "$(printf '%s' "$vec" | "$CRYPT" decrypt vector 2>/dev/null)" "hello hive"
grep -qF "$vec" "$HERE/../hive_message_crypt.ps1" && ok "the Windows script's header holds that envelope" || bad "the envelope in hive_message_crypt.ps1 differs"

echo "a second implementation of the format (the steps of the Windows script)"
if command -v node >/dev/null 2>&1; then
    cat > "$TMP/ref.js" <<'JS'
// Written from the format text in hive_message_crypt.sh, not from its code.
const c = require('crypto'), fs = require('fs');
const [op, keyFile, inFile] = process.argv.slice(2);
const line = fs.readFileSync(keyFile, 'ascii').split('\n')[0].trim();
const sha = (...b) => c.createHash('sha256').update(Buffer.concat(b.map((x) => Buffer.from(x)))).digest();
const id = sha('xhivex id v1\n' + line).toString('hex').slice(0, 8);
const macKey = sha('xhivex mac v1\n' + line);
const derive = (salt) => { const d1 = sha(line, salt); const d2 = sha(d1, line, salt); return [d1, d2.subarray(0, 16)]; };
const input = fs.readFileSync(inFile);
if (op === 'encrypt') {
  const salt = c.randomBytes(8), [key, iv] = derive(salt);
  const e = c.createCipheriv('aes-256-cbc', key, iv);
  const body = Buffer.concat([Buffer.from('Salted__'), salt, e.update(input), e.final()]).toString('base64');
  const head = `xhv1.${id}.${body}`;
  process.stdout.write(`${head}.${c.createHmac('sha256', macKey).update(head).digest('hex')}\n`);
} else {
  const [v, eid, body, tag] = input.toString('ascii').replace(/\s/g, '').split('.');
  const want = c.createHmac('sha256', macKey).update(`${v}.${eid}.${body}`).digest('hex');
  if (v !== 'xhv1' || eid !== id || want !== tag) process.exit(4);
  const blob = Buffer.from(body, 'base64'), [key, iv] = derive(blob.subarray(8, 16));
  const d = c.createDecipheriv('aes-256-cbc', key, iv);
  process.stdout.write(Buffer.concat([d.update(blob.subarray(16)), d.final()]));
}
JS
    key="$XHIVEX_KEYS_DIR/scout.key"
    for m in m0 m16 mtext m20k mbin; do
        "$CRYPT" encrypt scout "$TMP/$m" > "$TMP/env" && node "$TMP/ref.js" decrypt "$key" "$TMP/env" > "$TMP/out" \
            && cmp -s "$TMP/$m" "$TMP/out" && ok "$m: made by the script, read by the second implementation" || bad "$m: script to second implementation"
        node "$TMP/ref.js" encrypt "$key" "$TMP/$m" > "$TMP/env" && "$CRYPT" decrypt scout "$TMP/env" > "$TMP/out" 2>/dev/null \
            && cmp -s "$TMP/$m" "$TMP/out" && ok "$m: made by the second implementation, read by the script" || bad "$m: second implementation to script"
    done
else
    echo "  skip  Node.js is not installed"
fi

echo
echo "$pass passed, $fail failed (openssl: $(openssl version))"
[ "$fail" -eq 0 ]
