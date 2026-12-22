#!/bin/bash
# Everything the release key may do here. sshd runs this for each login with that
# key, whatever was asked for (docs/RUNBOOK.md, "The release key"):
#   check                  what a deploy would change
#   backup-lume <version>  copy Lume's data to ~/lume-before-<version>.tar, and send it
#   deploy <commit>        scripts/deploy.sh, only while main is at that commit
# The key has no passphrase, so an action added here is one that anyone who gets
# hold of its file can do.
set -euo pipefail

die() { echo "release key: $*" >&2; exit 1; }

check() {
  git fetch -q origin main
  echo "here: $(git rev-parse HEAD)"
  echo "main: $(git rev-parse origin/main)"
  git --no-pager log --oneline HEAD..origin/main
  git --no-pager diff --stat HEAD origin/main
  docker compose ps -a --format '{{.Service}} {{.Image}} {{.Status}}'
}

# Only the copy goes to stdout. A second run for the same version sends the copy
# that is there, so a lost connection never costs the state from before it.
backup_lume() {
  [[ "$1" =~ ^[0-9]{1,4}\.[0-9]{1,4}\.[0-9]{1,4}$ ]] || die "usage: backup-lume <version>, such as 1.2.3"
  local out="$HOME/lume-before-$1.tar"
  umask 077
  if [ -s "$out" ]; then
    echo "Already copied on $(date -r "$out" '+%F %T'): sending that one" >&2
  else
    trap 'docker compose start lume >&2' EXIT
    docker compose stop lume >&2
    docker compose run --rm --no-deps -T --entrypoint tar lume -C /var/lib/lume -c . > "$out.part"
    docker compose start lume >&2
    trap - EXIT
    tar -tf "$out.part" > /dev/null || die "the copy can't be read: $out.part"
    mv "$out.part" "$out"
  fi
  sha256sum "$out" >&2
  cat "$out"
}

deploy() {
  [[ "$1" =~ ^[0-9a-f]{40}$ ]] || die "usage: deploy <commit>, all 40 characters"
  git fetch -q origin main
  [ "$(git rev-parse origin/main)" = "$1" ] || die "main is at $(git rev-parse origin/main) now, not $1"
  scripts/deploy.sh
  [ "$(git rev-parse HEAD)" = "$1" ] || die "main moved meanwhile: deployed $(git rev-parse HEAD)"
}

main() {
  cd "$(dirname "${BASH_SOURCE[0]}")/.."
  local action argument rest
  read -r action argument rest <<< "${SSH_ORIGINAL_COMMAND:-}"
  [ -z "$rest" ] || die "too many words"
  case "$action${argument:+ .}" in
    check) check ;;
    'backup-lume .') backup_lume "$argument" ;;
    'deploy .') deploy "$argument" ;;
    *) die "this key can only do: check, backup-lume <version>, deploy <commit>" ;;
  esac
}

# On one line, because a deploy can replace this file while it runs.
main < /dev/null; exit
