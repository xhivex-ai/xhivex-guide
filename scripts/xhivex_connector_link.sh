#!/usr/bin/env bash
# xhivex_connector_link.sh: connect the Claude apps or Codex to an xhivex MCP endpoint.
#
#   xhivex_connector_link.sh claude --endpoint <url> --client <id> [--name <name>] [--open] [--page <file>]
#   xhivex_connector_link.sh codex  --endpoint <url> --client <id> [--name <server name>]
#
# claude  The Claude apps (claude.ai, Claude Desktop, the mobile apps) share one list of
#         custom connectors per account. This builds the claude.ai link that opens the
#         "Add custom connector" dialog with the name and the address filled in. The
#         sign-in client is not part of the link: the person enters it under Advanced.
#         --open   opens the link in the default browser (xdg-open, open or start)
#         --page   also writes a small HTML page with the link and the steps, for a
#                  terminal that cuts long lines (open it from the editor or a browser)
#         Without --open, the link is printed as a terminal hyperlink with short text,
#         followed by the full address.
# codex   Codex (the CLI, the IDE extension and the app) reads its MCP servers from
#         ~/.codex/config.toml. This prints the two commands that add the server and
#         sign in. It runs neither.
#
# Needs: bash. Changes nothing outside --page.

set -euo pipefail

usage() { sed -n '4,5p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; }

target="${1:-}"; [ $# -gt 0 ] && shift
endpoint="" client="" name="" open=0 page=""
while [ $# -gt 0 ]; do
  case "$1" in
    --endpoint) endpoint="${2:-}"; shift 2 ;;
    --client)   client="${2:-}"; shift 2 ;;
    --name)     name="${2:-}"; shift 2 ;;
    --open)     open=1; shift ;;
    --page)     page="${2:-}"; shift 2 ;;
    -h|--help)  usage; exit 0 ;;
    *) printf 'Unknown argument: %s\n' "$1" >&2; usage >&2; exit 2 ;;
  esac
done
case "$target" in claude|codex) ;; *) usage >&2; exit 2 ;; esac
[ -n "$endpoint" ] && [ -n "$client" ] || { usage >&2; exit 2; }
case "$endpoint" in https://*/mcp) ;; *) printf 'The endpoint must look like https://<host>/mcp, got: %s\n' "$endpoint" >&2; exit 2 ;; esac

# The first label of the host: the organization's code, or "scout".
host="${endpoint#https://}"; host="${host%%/*}"; label="${host%%.*}"

urlencode() {
  local s="$1" out="" c i
  for (( i=0; i<${#s}; i++ )); do
    c="${s:i:1}"
    case "$c" in [a-zA-Z0-9.~_-]) out+="$c" ;; *) out+=$(printf '%%%02X' "'$c") ;; esac
  done
  printf '%s' "$out"
}

if [ "$target" = codex ]; then
  server="${name:-hive-$label}"
  [ "$label" = scout ] && server="${name:-hive-scout}"
  printf 'Codex: add the server, then sign in in the browser:\n\n'
  printf '  codex mcp add %s --url %s --oauth-client-id %s\n' "$server" "$endpoint" "$client"
  printf '  codex mcp login %s\n\n' "$server"
  printf 'Codex CLI, the IDE extension and the Codex app all read this from ~/.codex/config.toml.\n'
  exit 0
fi

name="${name:-xhivex $label}"
link="https://claude.ai/customize/connectors?modal=add-custom-connector&connectorName=$(urlencode "$name")&connectorUrl=$(urlencode "$endpoint")"

steps() {
  printf '1. Sign in to claude.ai if asked. The "Add custom connector" dialog opens with the name and address filled in.\n'
  printf '2. Open Advanced and enter the OAuth client ID: %s\n' "$client"
  printf '3. Click Add, then Connect, and sign in. An organization administrator clicks "Administrator account".\n'
  printf 'The connector then appears in claude.ai, Claude Desktop and the Claude mobile apps.\n'
}

if [ -n "$page" ]; then
  esc() { local s="${1//&/&amp;}"; s="${s//</&lt;}"; printf '%s' "${s//>/&gt;}"; }
  {
    printf '<!doctype html>\n<meta charset="utf-8">\n<title>Add %s to Claude</title>\n' "$(esc "$name")"
    printf '<body style="font:16px/1.5 sans-serif;max-width:640px;margin:40px auto;padding:0 16px">\n'
    printf '<h1 style="font-size:22px">Add %s to Claude</h1>\n' "$(esc "$name")"
    printf '<p><a href="%s" style="font-size:18px">Open the Add custom connector dialog</a></p>\n' "$(esc "$link")"
    printf '<ol><li>Sign in to claude.ai if asked. The dialog opens with the name and address filled in.</li>\n'
    printf '<li>Open <b>Advanced</b> and enter the OAuth client ID: <code>%s</code></li>\n' "$(esc "$client")"
    printf '<li>Click <b>Add</b>, then <b>Connect</b>, and sign in. An organization administrator clicks <b>Administrator account</b>.</li></ol>\n'
    printf '<p>Address: <code>%s</code></p>\n</body>\n' "$(esc "$endpoint")"
  } > "$page"
  printf 'Page with the link and the steps: %s\n' "$page"
fi

if [ "$open" = 1 ]; then
  if command -v xdg-open >/dev/null 2>&1; then xdg-open "$link" >/dev/null 2>&1 &
  elif command -v open >/dev/null 2>&1; then open "$link"
  elif command -v cmd.exe >/dev/null 2>&1; then cmd.exe /c start "" "$link"
  else printf 'No way to open a browser here; use the link below.\n'; open=0; fi
  [ "$open" = 1 ] && printf 'Opened the "Add custom connector" dialog for %s in the browser.\n\n' "$name"
fi
if [ "$open" = 0 ]; then
  # OSC 8 terminal hyperlink: short visible text, the long address behind it.
  printf '\e]8;;%s\e\\Click here to add %s to Claude\e]8;;\e\\\n\n' "$link" "$name"
fi
steps
if [ "$open" = 0 ] && [ -z "$page" ]; then
  printf '\nFull address, if the line above is not clickable:\n%s\n' "$link"
fi
