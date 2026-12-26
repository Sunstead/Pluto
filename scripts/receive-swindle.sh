#!/bin/bash
# Takes a new version of Swindle Games' game server from its repository's GitHub
# Actions, and goes back to the old one if it doesn't come up. sshd runs this for
# every login with that key, whatever was asked for (docs/RUNBOOK.md, "Swindle
# Games"). Input: the container's filesystem, a gzipped tar.
#
# The key can only ever replace what runs in that one container. It's a bare
# filesystem that `docker import` names here, not a `docker load`, whose archive
# picks its own names and could replace Caddy's image. How it runs is
# decided below and in compose/swindle.yml, not by the sender.
set -euo pipefail

image=swindle-server
max_bytes=1500000000   # unpacked; it's about 200 MB

die() { echo "receive-swindle: $*" >&2; exit 1; }

healthy() {
  local id status
  for _ in $(seq 45); do
    id="$(docker compose ps -q swindle)"
    status="$([ -z "$id" ] || docker inspect -f '{{.State.Health.Status}}' "$id")"
    [ "$status" != healthy ] || return 0
    sleep 2
  done
  return 1
}

main() {
  cd "$(dirname "${BASH_SOURCE[0]}")/.."
  exec 9> /tmp/receive-swindle.lock
  flock -n 9 || die "another version is being received"

  echo "Receiving"
  gzip -dc | head -c "$max_bytes" | docker import \
    --change 'WORKDIR /app' \
    --change 'ENV NODE_ENV=production' \
    --change 'ENV PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin' \
    --change 'USER node' \
    --change 'CMD ["node", "backend/build/index.js"]' \
    - "$image:incoming" > /dev/null || die "the image didn't arrive whole; nothing changed"

  # A name to go back to, absent on the very first run.
  docker image rm "$image:previous" > /dev/null 2>&1 || true
  docker tag "$image:local" "$image:previous" 2> /dev/null || true
  docker tag "$image:incoming" "$image:local"
  docker image rm "$image:incoming" > /dev/null

  echo "Starting it"
  if docker compose up -d swindle && healthy; then
    docker image prune -f > /dev/null
    echo "Running and healthy"
    return 0
  fi

  docker compose logs --tail 30 swindle || true
  docker image inspect "$image:previous" > /dev/null 2>&1 || die "it isn't healthy, and there's no older version"
  docker tag "$image:previous" "$image:local"
  docker compose up -d swindle
  healthy || die "it isn't healthy, and neither is the version before it"
  die "it isn't healthy; went back to the version before it"
}

# On one line, because a deploy can replace this file while it runs.
main; exit
