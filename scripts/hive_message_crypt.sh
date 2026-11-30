#!/usr/bin/env bash
# hive_message_crypt.sh: encrypts and decrypts the text of a hive message on
# this machine, with a key that never leaves it. Hive carries the result as an
# ordinary message and cannot read it.
#
# Needs bash and openssl, nothing else. Linux and macOS have both. The Windows
# script is hive_message_crypt.ps1; the two read each other's messages.
#
#   hive_message_crypt.sh keygen  <key>          make a new key
#   hive_message_crypt.sh import  <key> [file]   install a key someone gave you (stdin or file)
#   hive_message_crypt.sh keyid   <key>          print the key's id (safe to show)
#   hive_message_crypt.sh encrypt <key> [file]   text in (stdin or file), envelope out
#   hive_message_crypt.sh decrypt <key> [file]   envelope in (stdin or file), text out
#
# <key> is a name or a path. A name is a file in ~/.xhivex/keys/:
#   scout        ~/.xhivex/keys/scout.key        your own key, for your Scout sessions
#   org-<code>   ~/.xhivex/keys/org-<code>.key   the key your organization shares
# Anything with a "/" in it is taken as a path. XHIVEX_KEYS_DIR replaces the folder.
#
# Exit status: 0 done; 2 wrong usage; 3 a problem with the key file; 4 the
# message was refused (changed on the way, another key, or not an envelope);
# 5 openssl failed.
#
# Rules for an AI agent: never read, print or send a key file. Give this
# script the key's name and let it read the file. The key id may be shown.
#
# ---- The format (version 1). hive_message_crypt.ps1 follows the same text. ----
#
# Key file: one line, "xhk1." and 64 lower-case hex characters, then a line
# feed. Mode 600. Everything below is derived from that line (LINE), taken as
# ASCII bytes without the line feed:
#   key id    the first 8 hex characters of SHA-256("xhivex id v1\n" + LINE)
#   MAC key   the 32 bytes of SHA-256("xhivex mac v1\n" + LINE)
#
# Envelope: one line of text with four fields joined by ".":
#   xhv1.<key id>.<body>.<tag>
#   body  base64, no line breaks, of: the 8 bytes "Salted__", 8 random salt
#         bytes, then the text encrypted with AES-256-CBC and PKCS#7 padding.
#         Key and IV come from LINE and the salt as openssl's -md sha256 key
#         derivation gives them: D1 = SHA-256(LINE + salt), the key;
#         D2 = SHA-256(D1 + LINE + salt), whose first 16 bytes are the IV.
#   tag   HMAC-SHA-256 with the MAC key over the ASCII text
#         "xhv1.<key id>.<body>", as 64 lower-case hex characters.
# The tag is checked before anything is decrypted. A message that fails the
# check is refused and nothing is printed.
#
# The key never appears on a command line: openssl reads it from the key file,
# and the HMAC is computed here from two plain SHA-256 runs so that its key is
# only ever written to a pipe.

set -u
set -o pipefail

KEYS_DIR="${XHIVEX_KEYS_DIR:-$HOME/.xhivex/keys}"

say() { printf 'hive_message_crypt: %s\n' "$*" >&2; }
usage() {
    sed -n '9,13p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,3\}//' >&2
    exit 2
}

command -v openssl >/dev/null 2>&1 || { say "openssl is not installed"; exit 5; }

# The key file for a name or a path.
key_path() {
    case "$1" in
        */*) printf '%s' "$1" ;;
        *)
            [[ "$1" =~ ^[A-Za-z0-9_-]{1,64}$ ]] || { say "the key name '$1' may hold letters, digits, _ and - only"; exit 2; }
            printf '%s/%s.key' "$KEYS_DIR" "$1"
            ;;
    esac
}

valid_line() { [[ "$1" =~ ^xhk1\.[0-9a-f]{64}$ ]]; }

# Sets LINE to the key line of file $1, or stops.
read_key() {
    local f=$1 rest
    [ -f "$f" ] || { say "no key file $f; make one with 'keygen' or install one with 'import'"; exit 3; }
    [ -r "$f" ] || { say "the key file $f cannot be read"; exit 3; }
    LINE=''
    IFS= read -r LINE < "$f" || true
    valid_line "$LINE" || { say "$f is not a key file: its first line must be xhk1. and 64 hex characters, with no Windows line ending. Install it again with 'import'"; exit 3; }
    case "$(uname -s 2>/dev/null)" in
        Linux | Darwin | *BSD)
            case "$(ls -l "$f" 2>/dev/null)" in
                -r[w-]-------*) ;;
                *) say "warning: others on this machine may read $f; run: chmod 600 $f" ;;
            esac
            ;;
    esac
}

sha256_hex() { openssl dgst -sha256 -r | cut -d' ' -f1; }

key_id() { printf 'xhivex id v1\n%s' "$1" | sha256_hex | cut -c1-8; }
mac_key() { printf 'xhivex mac v1\n%s' "$1" | sha256_hex; }

# HMAC-SHA-256 of the text $2 with the key $1 (64 hex characters), as hex.
# Built from its definition, H((K xor opad) + H((K xor ipad) + text)), so the
# key goes to openssl through a pipe and never as an argument.
hmac_hex() {
    local key=$1 ipad='' opad='' i b x
    for ((i = 0; i < 64; i++)); do
        if ((i < 32)); then b=$((16#${key:i*2:2})); else b=0; fi
        printf -v x '\\x%02x' $((b ^ 0x36)); ipad+=$x
        printf -v x '\\x%02x' $((b ^ 0x5c)); opad+=$x
    done
    # shellcheck disable=SC2059
    { printf "$ipad"; printf '%s' "$2"; } | openssl dgst -sha256 -binary \
        | { printf "$opad"; cat; } | sha256_hex
}

write_key() { # $1 = file, $2 = key line
    local f=$1 dir
    dir=$(dirname -- "$f")
    [ -e "$f" ] && { say "$f exists already and is not replaced. Move it away first if you mean to"; exit 3; }
    mkdir -p -- "$dir" || { say "cannot create $dir"; exit 3; }
    [ "$dir" = "$KEYS_DIR" ] && chmod 700 "$dir" 2>/dev/null
    (umask 077 && printf '%s\n' "$2" > "$f") || { say "cannot write $f"; exit 3; }
    chmod 600 "$f" 2>/dev/null
}

cmd_keygen() {
    local f hex
    f=$(key_path "$1") || exit $?
    hex=$(openssl rand -hex 32) || { say "openssl could not make random bytes"; exit 5; }
    hex=$(printf '%s' "$hex" | tr 'A-F' 'a-f')
    valid_line "xhk1.$hex" || { say "openssl gave no usable random bytes"; exit 5; }
    write_key "$f" "xhk1.$hex"
    say "new key written to $f (key id $(key_id "xhk1.$hex"))"
    say "to use it on another machine, copy that file there or run 'import' there. Never send it in a hive message."
}

cmd_import() {
    local f line=''
    f=$(key_path "$1") || exit $?
    IFS= read -r line < "${2:-/dev/stdin}" || true
    line=${line%$'\r'}
    line=${line#"${line%%[![:space:]]*}"}
    line=${line%"${line##*[![:space:]]}"}
    valid_line "$line" || { say "that is not a key: a key is xhk1. and 64 lower-case hex characters on one line"; exit 3; }
    write_key "$f" "$line"
    say "key installed at $f (key id $(key_id "$line"))"
}

cmd_keyid() {
    local f
    f=$(key_path "$1") || exit $?
    read_key "$f"
    key_id "$LINE"
}

cmd_encrypt() {
    local f id body tag
    f=$(key_path "$1") || exit $?
    read_key "$f"
    id=$(key_id "$LINE")
    # -md sha256 names the key derivation, so every openssl version derives
    # the same key. The key is 256 random bits, so one round is enough; newer
    # versions print a notice about it, which is dropped with the rest of stderr.
    body=$(openssl enc -aes-256-cbc -md sha256 -salt -pass "file:$f" -a < "${2:-/dev/stdin}" 2>/dev/null | tr -d '\r\n') \
        || { say "openssl could not encrypt; try: openssl version"; exit 5; }
    [ -n "$body" ] || { say "openssl could not encrypt; try: openssl version"; exit 5; }
    tag=$(hmac_hex "$(mac_key "$LINE")" "xhv1.$id.$body")
    [[ "$tag" =~ ^[0-9a-f]{64}$ ]] || { say "openssl could not compute the tag"; exit 5; }
    printf 'xhv1.%s.%s.%s\n' "$id" "$body" "$tag"
}

cmd_decrypt() {
    local f id env v eid body tag extra want
    f=$(key_path "$1") || exit $?
    read_key "$f"
    id=$(key_id "$LINE")
    env=$(tr -d ' \t\r\n' < "${2:-/dev/stdin}") || { say "cannot read the message"; exit 2; }
    IFS=. read -r v eid body tag extra <<< "$env" || true
    if [ "$v" != xhv1 ] || [ -n "${extra:-}" ] || ! [[ "${eid:-}" =~ ^[0-9a-f]{8}$ ]] \
        || ! [[ "${tag:-}" =~ ^[0-9a-f]{64}$ ]] || ! [[ "${body:-}" =~ ^[A-Za-z0-9+/]+=*$ ]]; then
        say "refused: this is not an encrypted hive message (it must start with xhv1. and have four parts)"
        exit 4
    fi
    if [ "$eid" != "$id" ]; then
        say "refused: the message was encrypted with another key (key id $eid); this key has id $id"
        exit 4
    fi
    want=$(hmac_hex "$(mac_key "$LINE")" "xhv1.$eid.$body")
    if [ "$want" != "$tag" ]; then
        say "refused: the message was changed on the way, or was not made with this key"
        exit 4
    fi
    # Lines of 64 characters: every openssl version decodes those.
    printf '%s\n' "$body" | fold -w 64 | openssl enc -d -aes-256-cbc -md sha256 -pass "file:$f" -a 2>/dev/null \
        || { say "openssl could not decrypt; try: openssl version"; exit 5; }
}

[ $# -ge 2 ] && [ $# -le 3 ] || usage
if [ $# -eq 3 ] && [ ! -r "$3" ]; then say "cannot read $3"; exit 2; fi
case "$1" in
    keygen) [ $# -eq 2 ] || usage; cmd_keygen "$2" ;;
    import) cmd_import "$2" "${3:-}" ;;
    keyid) [ $# -eq 2 ] || usage; cmd_keyid "$2" ;;
    encrypt) cmd_encrypt "$2" "${3:-}" ;;
    decrypt) cmd_decrypt "$2" "${3:-}" ;;
    *) usage ;;
esac
