#!/usr/bin/env bash
# install.sh: installs the xhivex agent skills from this repo into Claude Code and Codex.
#
# Usage:
#   ./install.sh [--client claude|codex|all] [--skill hive|hive-layout|all] [--force] [--dry-run]
#
# What it does
#   Each skill is assembled from this repo into the client's skill folder:
#     claude  ~/.claude/skills/<skill>
#     codex   ~/.codex/skills/<skill>    (or $CODEX_HOME/skills/<skill>)
#   hive         SKILL.md, scout-integration/, org-integration/, encryption/, scripts/
#   hive-layout  SKILL.md, and the wizard guides from wizards/ (not wizards/examples/)
#   The installed folder is a plain copy: no links back to this repo.
#
# Updating
#   Run it again after git pull. The old installed folder is replaced as a whole, so files
#   removed from the repo are removed there too. Edits made inside an installed folder are lost.
#
# Safety
#   Every folder this script installs gets a file .xhivex-install that records the repo commit.
#   A folder without that file was not installed by this script, and is replaced only with
#   --force. --dry-run prints what would happen and changes nothing.
#
# Defaults: --client all (each client whose home folder exists), --skill all.
# Needs: bash, cp, mv, rm. git is used only to record the commit.

set -euo pipefail

repo="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
client="all"
skill="all"
force=0
dry=0

usage() {
  sed -n '3,4p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --client) [ "$#" -ge 2 ] || { usage >&2; exit 2; }; client="$2"; shift 2 ;;
    --skill)  [ "$#" -ge 2 ] || { usage >&2; exit 2; }; skill="$2"; shift 2 ;;
    --force)  force=1; shift ;;
    --dry-run) dry=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) printf 'Unknown argument: %s\n' "$1" >&2; usage >&2; exit 2 ;;
  esac
done

case "$client" in claude|codex|all) ;; *) printf -- '--client must be claude, codex or all.\n' >&2; exit 2 ;; esac
case "$skill" in hive|hive-layout|all) ;; *) printf -- '--skill must be hive, hive-layout or all.\n' >&2; exit 2 ;; esac

commit="$(git -C "$repo" rev-parse --short HEAD 2>/dev/null || echo unknown)"
if [ -n "$(git -C "$repo" status --porcelain 2>/dev/null || true)" ]; then commit="$commit+local-changes"; fi

# The skill folders of each client.
skills_dir() {
  case "$1" in
    claude) printf '%s\n' "$HOME/.claude/skills" ;;
    codex)  printf '%s\n' "${CODEX_HOME:-$HOME/.codex}/skills" ;;
  esac
}

# Copies one skill's files into an empty folder.
assemble() {
  local name="$1" out="$2"
  mkdir -p "$out"
  cp "$repo/skills/$name/SKILL.md" "$out/SKILL.md"
  case "$name" in
    hive)
      for d in scout-integration org-integration encryption; do
        cp -R "$repo/$d" "$out/$d"
      done
      mkdir -p "$out/scripts"
      # The scripts, without their tests.
      find "$repo/scripts" -maxdepth 1 -type f -exec cp -p {} "$out/scripts/" \;
      ;;
    hive-layout)
      mkdir -p "$out/wizards"
      find "$repo/wizards" -maxdepth 1 -type f -name '*.md' -exec cp {} "$out/wizards/" \;
      for d in software video tools; do
        [ -d "$repo/wizards/$d" ] && cp -R "$repo/wizards/$d" "$out/wizards/$d"
      done
      ;;
  esac
  printf 'commit=%s\ninstalled=%s\nsource=%s\n' "$commit" "$(date -u +%FT%TZ)" "$repo" > "$out/.xhivex-install"
}

install_one() {
  local c="$1" name="$2" base dest stage
  base="$(skills_dir "$c")"
  dest="$base/$name"
  [ -f "$repo/skills/$name/SKILL.md" ] || { printf 'No skills/%s/SKILL.md in %s.\n' "$name" "$repo" >&2; exit 1; }

  if [ -e "$dest" ] && [ ! -f "$dest/.xhivex-install" ] && [ "$force" = 0 ]; then
    printf 'skip    %s: it exists and was not installed by this script. Run with --force to replace it.\n' "$dest"
    return 0
  fi
  local old=""
  [ -f "$dest/.xhivex-install" ] && old="$(sed -n 's/^commit=//p' "$dest/.xhivex-install")"

  if [ "$dry" = 1 ]; then
    if [ -e "$dest" ]; then printf 'replace %s (%s -> %s)\n' "$dest" "${old:-not installed by this script}" "$commit"
    else printf 'install %s (%s)\n' "$dest" "$commit"; fi
    return 0
  fi

  mkdir -p "$base"
  # Build beside the destination, then swap, so a failed copy leaves the old skill in place.
  stage="$(mktemp -d "$base/.$name.new.XXXXXX")"
  assemble "$name" "$stage/$name"
  if [ -e "$dest" ]; then
    rm -rf -- "$dest"
    printf 'replace %s (%s -> %s)\n' "$dest" "${old:-not installed by this script}" "$commit"
  else
    printf 'install %s (%s)\n' "$dest" "$commit"
  fi
  mv -- "$stage/$name" "$dest"
  rmdir -- "$stage"
}

clients=()
if [ "$client" = all ]; then
  [ -d "$HOME/.claude" ] && clients+=(claude)
  [ -d "${CODEX_HOME:-$HOME/.codex}" ] && clients+=(codex)
  [ "${#clients[@]}" -gt 0 ] || { printf 'Neither ~/.claude nor ~/.codex exists. Name one with --client.\n' >&2; exit 1; }
else
  clients=("$client")
fi
skills=()
if [ "$skill" = all ]; then skills=(hive hive-layout); else skills=("$skill"); fi

for c in "${clients[@]}"; do
  for s in "${skills[@]}"; do
    install_one "$c" "$s"
  done
done
[ "$dry" = 1 ] && printf 'Dry run: nothing was changed.\n'
exit 0
