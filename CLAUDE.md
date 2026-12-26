# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Overview

Pluto is the public edge for the homelab: an OVH VPS (Debian 13) that answers
for `*.$PUBLIC_DOMAIN`, filters traffic with CrowdSec, and proxies it to Caddy
on Jupiter over the tailnet. It also runs ntfy (`ntfy.$PUBLIC_DOMAIN`) for both
nodes' Helion agents and Jupiter's UPS script, so an alert about Jupiter has somewhere to go, Lume's hub
(`$LUME_DOMAIN`) and Swindle Games' game server (`$SWINDLE_DOMAINS`). `README.md` has the picture and the setup steps,
`docs/RUNBOOK.md` the operations. Jupiter (`Sunstead/Jupiter`) and Helion
(`Sunstead/Helion`) are usually checked out beside this repo.

- `docker-compose.yml` only `include`s `compose/*.yml`: `edge.yml` (Caddy,
  CrowdSec), `helion.yml` (the Helion agent), `notify.yml` (ntfy), `lume.yml` (Lume's hub),
  `swindle.yml` (Swindle Games' game server) and
  `game.yml` (HAProxy forwarding Lodestone's game-port range to Jupiter,
  `game/haproxy.cfg`).
- `caddy/Caddyfile` has one site per public name, each `import edge` +
  `import to_jupiter <name>`, except `ntfy.$PUBLIC_DOMAIN`, which proxies to
  ntfy on 127.0.0.1:2586 here, `$LUME_DOMAIN`, which proxies to Lume's hub
  on 127.0.0.1:8421, and `$SWINDLE_DOMAINS`, which proxies to Swindle Games on
  127.0.0.1:2567. Caddy is built here (`caddy/Dockerfile`) with
  CrowdSec's `http` and `appsec` modules.
- `host/` is the machine's own config (nftables, sshd, sysctl, Docker, apt),
  installed by `scripts/bootstrap.sh`. `scripts/deploy.sh` deploys the stack.
- `docs/tailnet-policy.hujson` mirrors the live tailnet policy in the
  Tailscale admin console. It's the reason a compromised Pluto can only reach
  `jupiter:443`.
- **No real domain or address is in this repo** (it's public): `.env` holds
  `PUBLIC_DOMAIN` (the zone served here), `LUME_DOMAIN` (Lume's whole name, in
  another zone), `SWINDLE_DOMAINS` (a list of whole names, in other zones) and `HOME_DOMAIN` (Jupiter's
  tailnet zone), read by Compose (`${...}`), the Caddyfile (`{$...}`) and the
  agent's config (`${...}`, agent 0.12+). Docs write names as
  `photos.$PUBLIC_DOMAIN`; the tailnet policy's IP is a placeholder.

## Security model (don't weaken it by accident)

- **Nothing listens publicly except Caddy (80/443), the game proxy (the
  `LODESTONE_GAME_PORTS` range, TCP) and tailscaled (41641/udp).**
  Caddy and the agent use host networking; CrowdSec's, ntfy's, Lume's and Swindle's ports are
  published on 127.0.0.1 only; the agent binds 127.0.0.1:7700 and the tailnet reaches it
  through `tailscale serve` on :7700 of Pluto's Tailscale addresses. That
  listener is a real socket: it can't be :443 (Caddy holds every address
  there), and nftables has to allow it on `tailscale0`. A new port is a
  change to `host/nftables.conf` and the README.
- **`host/nftables.conf` must never `flush ruleset`.** Docker and Tailscale
  keep their own tables; it replaces only `table inet pluto`.
- **Pluto holds no DNS credentials and no GitHub token.** Certificates come
  from HTTP/TLS-ALPN challenges; deploys are `scripts/deploy.sh` by hand. Keep
  it that way. The one thing that deploys itself is Swindle Games' container:
  GitHub Actions pushes its image in, through a key that can only run
  `scripts/receive-swindle.sh`. Never let the sender name an image or a command.
- **The release key has no passphrase**, so `scripts/release-key.sh` is all that
  limits it (RUNBOOK, "The release key"). Add nothing there that takes a path, a
  command or a service name.
- **The tailnet policy is the containment.** Pluto (`tag:pluto`) may reach
  `jupiter:443` and the game-port range, and nothing else. The game proxy
  forwards only that range, never RCON, query or SSH; the range lives in
  `.env`, `host/nftables.conf`, the policy and Jupiter's `.env`. Anything new that needs more access is a
  policy change in both places, with its `tests` updated.
- Pluto terminates TLS and sees plaintext. Upstream connections to Jupiter
  are TLS too, verified against Jupiter's real certificate via a literal
  `tls_server_name` per site (a placeholder would clone the transport per
  request and lose pooling).

## Conventions

- **Secrets live only in Pluto's `.env`.** Add every new variable to
  `.env.example` with a placeholder and a comment. Nothing secret in git.
- **Images are pinned to explicit tags.** Caddy's version and the bouncer
  module's are build args in `caddy/Dockerfile`. The Helion agent is pinned
  to the same release as Jupiter's and bumped with `helion-agent.toml` in the
  same commit; an agent refuses a config it doesn't understand
  (`helion-agent --check-config <file>` from the Helion repo checks one).
- **Every service carries a `helion.service` label** (`system` for
  infrastructure), as on Jupiter.
- **Large uploads must keep working.** No request body limits or timeouts in
  Caddy; `appsec_max_body_bytes` stays a small cap (0 means AppSec buffers
  the whole body).
- **CrowdSec false positives** go in `crowdsec/parsers/s02-enrich/pluto-whitelist.yaml`
  (narrowest expression that fits) or `crowdsec/simulation.yaml` (a whole
  scenario that only alerts). Don't remove hub items: that taints their
  collection and stops its upgrades.
- Bind-mounted config is read at startup; `deploy.sh` restarts a service
  whose file is newer than its container. A new bind-mounted file needs
  adding to its `restart_if_newer` line.
- **This repository is public** (`Sunstead/Pluto`). Nothing in it may be
  secret, and it shouldn't say more about the setup than DNS and the tailnet
  policy already do.
- Never run commands against the server without explicit confirmation. Write
  the steps up first.
- Shell scripts: `set -euo pipefail`, and every step is safe to re-run.
