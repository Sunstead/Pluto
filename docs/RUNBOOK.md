# Runbook

Commands run on Pluto from `/opt/pluto` unless they say otherwise.

## DNS

`$PUBLIC_DOMAIN` is on Cloudflare. Every record is **DNS only** (grey cloud):
Cloudflare's proxy would end TLS before Pluto and cap uploads at 100 MB.

| Type | Name | Value |
| --- | --- | --- |
| A | `auth`, `photos`, `files`, `git`, `atlas`, `helion`, `notes`, `lodestone`, `dav`, `play`, `ntfy` | Pluto's IPv4 |
| AAAA | the same eleven | Pluto's IPv6, once `curl -6 https://photos.$PUBLIC_DOMAIN` works from a v6 network |
| CAA | `@` | `0 issue "letsencrypt.org"` |
| CAA | `@` | `0 issuewild "letsencrypt.org"` (Jupiter's wildcard) |

`$LUME_DOMAIN` is in another zone, also on Cloudflare, and takes one record of
its own: A (and AAAA, as above) to Pluto, **DNS only** too. So does each name in
`$SWINDLE_DOMAINS`.

`helion` is new with Helion 0.17: add its record before deploying the Caddyfile
that serves it, or Caddy can't get a certificate for it (the other sites keep
working; it retries once the record exists).

No wildcard record: a name only resolves once it's meant to be public.

`play` is the one name that isn't a website: Minecraft players connect to it on
the game ports (below). Grey cloud matters most there, since Cloudflare's proxy
only carries HTTP. It has no certificate and no site in `caddy/Caddyfile`.

Servers' address names (`survival.play.$PUBLIC_DOMAIN`) are SRV records that
Lodestone on Jupiter keeps in Cloudflare itself, tagged with a `lodestone:`
comment, all pointing at `play.$PUBLIC_DOMAIN` on a game port. Nothing to do
here for them; don't edit those records by hand.
Jupiter's own `*.$PUBLIC_DOMAIN` certificate comes from a DNS-01 challenge with
its Cloudflare token, which needs **Zone > DNS > Edit** on `$PUBLIC_DOMAIN` too.

A new public site: the record here, a block in `caddy/Caddyfile`, and a route
in Jupiter's `*.$PUBLIC_DOMAIN` site (except ntfy, Lume and Swindle Games, which are served here).

## CrowdSec

`cscli` runs inside the container:

```bash
docker compose exec crowdsec cscli metrics            # is Caddy's log being parsed?
docker compose exec crowdsec cscli alerts list        # what tripped, and on what
docker compose exec crowdsec cscli decisions list     # who's banned now (local)
docker compose exec crowdsec cscli bouncers list      # Caddy's bouncer, last pull
```

**Unban someone** (yourself, after a false positive):

```bash
docker compose exec crowdsec cscli decisions delete --ip 203.0.113.7
```

An alert whose decision reads `(simul)ban` banned no one: its scenario is in
`crowdsec/simulation.yaml`. `cscli decisions list --ip <address>` says
whether an address is really banned; check it before touching the whitelist.

Then make it not happen again. `cscli alerts inspect -d <id>` shows the
requests behind an alert. If they're normal app traffic, add the narrowest
expression that matches them to
`crowdsec/parsers/s02-enrich/pluto-whitelist.yaml`. If a whole scenario
doesn't fit these apps, list it in `crowdsec/simulation.yaml` (alerts, no
bans). Commit, deploy.

**AppSec blocked a real request:** `cscli alerts list` shows an
`crowdsecurity/appsec-*` or `vpatch-*` alert. Excluding a rule is a
`crowdsec/appsec-configs` override; write it up with the alert before changing
anything.

**Test a ban end to end:**

```bash
docker compose exec crowdsec cscli decisions add --ip <your phone's IP> --duration 5m
# the phone (off Wi-Fi) now gets 403 from every site within ~15 s
docker compose exec crowdsec cscli decisions delete --ip <your phone's IP>
```

**Rotate the bouncer key:** put a new `CROWDSEC_BOUNCER_KEY` in `.env`, then

```bash
docker compose exec crowdsec cscli bouncers delete caddy
docker compose up -d --force-recreate crowdsec caddy
```

CrowdSec registers the bouncer again with the new key when it starts.

If CrowdSec is down, Caddy fails closed: AppSec can't answer, so requests
get an error instead of passing unchecked. `docker compose ps` and
`docker compose logs crowdsec` first.

## Is the tunnel healthy?

```bash
PUBLIC_DOMAIN=$(sed -n 's/^PUBLIC_DOMAIN=//p' .env)
tailscale status
tailscale ping jupiter             # "via <ip>:<port>" is direct; "via DERP" is a slow relay
curl -sI --resolve photos.$PUBLIC_DOMAIN:443:$(sed -n 's/^JUPITER_TS_IP=//p' .env) https://photos.$PUBLIC_DOMAIN
```

The last one goes straight to Jupiter's Caddy, skipping Pluto's. If it works
but the public name doesn't, the problem is on Pluto.

Pluto shouldn't be able to reach anything else on Jupiter but 443 and the
game ports. These should time out:
`curl -m 5 http://$(sed -n 's/^JUPITER_TS_IP=//p' .env):7700/healthz`,
`nc -zv -w 5 $(sed -n 's/^JUPITER_TS_IP=//p' .env) 25575` (the first RCON port).

## Game connections

`play.$PUBLIC_DOMAIN:<port>` reaches Lodestone's Minecraft servers on Jupiter.
`compose/game.yml` runs HAProxy (`game/haproxy.cfg`), which forwards each
port in `LODESTONE_GAME_PORTS` to the same port on Jupiter over the tailnet,
and nothing else. It limits each address to 8 open connections and 15 new
ones in 10 seconds, and logs every connection.

```bash
docker compose logs --tail 50 game                       # who connected, for how long
nc -zv $(sed -n 's/^JUPITER_TS_IP=//p' .env) 30000       # Jupiter's side, if a server uses it
```

- **The range** is in four places: `.env` here, `host/nftables.conf`, the
  tailnet policy, and `LODESTONE_GAME_PORTS` in Jupiter's `.env`. Change them
  together, then `scripts/deploy.sh` and `sudo scripts/bootstrap.sh` (for the
  firewall).
- **CrowdSec doesn't see this traffic.** Its bans cover the websites only.
  Block an address from the game ports by hand in `host/nftables.conf`, or
  ban the player by name on the server.
- **Servers see Pluto, not the player.** Every connection reaches a server
  from Jupiter's side of the tunnel, so bans by IP in Minecraft ban everyone.
  The real address is in this log. PROXY protocol would fix it, but only
  Paper understands it; vanilla and modded servers refuse every connection
  that has it, so it's off.
- **Players can't connect, the website works:** is the port in the range, and
  does `docker compose logs game` show the connection? `<NOSRV>` or a
  connection that ends at once means Jupiter refused it: the server isn't
  running, or the tailnet policy is missing the range.

Check from outside (another network, not the tailnet) that only these are
open:

```bash
nmap -Pn -p 1-65535 --open <Pluto's IPv4>     # 80, 443 and the game range
nmap -Pn -sU -p 30000,41641 <Pluto's IPv4>    # no query port
```

## Notifications (ntfy)

```bash
PUBLIC_DOMAIN=$(sed -n 's/^PUBLIC_DOMAIN=//p' .env)
docker compose ps ntfy                                   # healthy?
docker compose logs --tail 50 ntfy
curl -s https://ntfy.$PUBLIC_DOMAIN/v1/health            # through Caddy and CrowdSec
```

- **Send test** on a channel in Helion (Settings > Notifications) reports the
  error at once: `HTTP 403` is the token or the ACL, `couldn't connect` the
  address.
- **The phone stops getting them:** a wrong password in the ntfy app gets 401s,
  and enough of those look like brute force to CrowdSec. Check
  `cscli decisions list` for the phone's address before anything else.
- **Rotating a secret:** change it in `.env` and `scripts/deploy.sh` (or
  `docker compose up -d --force-recreate ntfy`); ntfy re-applies the accounts
  on start. Then update the token in that node's Helion channel, or for
  `NTFY_JUPITER_UPS_TOKEN`, in Jupiter's `.env` as `UPS_NTFY_TOKEN` (and run
  its `scripts/install-nut.sh` again).
- **Jupiter's power-cut messages** (`jupiter-ups`, topic `helion-jupiter-ups`)
  come from a script, not Helion, so there's no Send test. From Jupiter:
  `curl -H "Authorization: Bearer <UPS_NTFY_TOKEN>" -d test https://ntfy.$PUBLIC_DOMAIN/helion-jupiter-ups`.

## Lume

The hub at `https://$LUME_DOMAIN` (`compose/lume.yml`). The lights' own nodes
connect to it from outside, and keep working when it's down.

```bash
LUME_DOMAIN=$(sed -n 's/^LUME_DOMAIN=//p' .env)
docker compose logs --tail 50 lume
curl -s https://$LUME_DOMAIN/api/session      # through Caddy and CrowdSec
```

- **First start:** the log has a single-use link, good for 10 minutes, that
  makes the owner's account. `docker compose restart lume` makes a new one for
  as long as there is no account.
- **A copy of its data** (accounts, sharing, and what was set up on the hub).
  Take one before a new version or a rebuild. It holds sign-in keys, so move it
  off Pluto and keep it private.
  ```bash
  umask 077
  docker compose stop lume
  docker compose run --rm --no-deps -T --entrypoint tar lume -C /var/lib/lume -c . > ~/lume.tar
  docker compose start lume
  ```
- **Putting it back**, with the same `LUME_DOMAIN`:
  ```bash
  docker compose stop lume
  docker compose run --rm --no-deps -T --entrypoint tar lume -C /var/lib/lume -x < ~/lume.tar
  docker compose up -d lume
  ```
- **Without a copy**, the owner makes a new account and pairs each node again.
  Lights, themes and automations on the nodes are still there.

## Swindle Games

The game server at every name in `$SWINDLE_DOMAINS` (`compose/swindle.yml`). The
website is on Cloudflare Pages, built with those names: it tries the first, then
the second, for players whose network blocks one.

```bash
docker compose ps swindle          # healthy?
docker compose logs --tail 50 swindle
curl -s -o /dev/null -w '%{http_code}\n' https://<name>/__healthcheck    # 200
```

- **Restarting it ends every game being played.** Lobbies live in its memory.
  Deploys only recreate it when its image or `compose/swindle.yml` changes.
  Restarting Caddy only drops connections, and players' browsers reconnect.
- **A new version** arrives by itself: a push to `master` in its repository that
  changes the server runs the tests, builds the image, joins the tailnet as
  `tag:swindle-ci` and sends it to `scripts/receive-swindle.sh`. One that isn't
  healthy within 90 s is replaced by the version before it, and the workflow fails.
- **Statistics and switches:** it sends anonymous statistics to its admin service on
  Jupiter (`swindle.$HOME_DOMAIN`, tailnet only) with `SWINDLE_INSIGHTS_TOKEN`, and follows
  that service's switches. Can it get there? This should print 200:
  ```bash
  docker compose exec swindle node -e 'fetch(process.env.INSIGHTS_URL + "/healthz").then((r) => console.log(r.status), (e) => console.log(e.cause ?? e))'
  ```
  Nothing is kept here, and games don't notice when it's away.
- **By hand:** run that repository's CI workflow from GitHub's Actions page. A
  new Pluto needs that before its first `scripts/deploy.sh`, since the image is
  private and in no registry.
- **What GitHub holds:** an SSH key that can only run `receive-swindle.sh`, so at
  worst it replaces what runs in this one container. No stored Tailscale secret:
  the tailnet trusts that repository's `master` branch (admin console > Trust
  credentials), and the policy lets it reach Pluto's port 22 only. Pluto still
  holds nothing of GitHub's. The key's line in `~/.ssh/authorized_keys`; delete it
  to turn this off:
  ```
  restrict,command="/opt/pluto/scripts/receive-swindle.sh" ssh-ed25519 ...
  ```
- **Another name:** point its DNS record here first, then add it to
  `SWINDLE_DOMAINS` in `.env` and run `docker compose up -d caddy`.

## The release key

An SSH key without a passphrase, for releases from one computer. sshd runs
`scripts/release-key.sh` for every login with it, so it can only do this:

```bash
ssh -i ~/.ssh/pluto-release -o IdentitiesOnly=yes <admin>@pluto check
ssh -i ~/.ssh/pluto-release -o IdentitiesOnly=yes <admin>@pluto backup-lume 1.2.3 > hub-before-1.2.3.tar
ssh -i ~/.ssh/pluto-release -o IdentitiesOnly=yes <admin>@pluto deploy <commit on main>
```

- **Before a deploy:** `check` lists every commit that `deploy` would bring,
  not only Lume's. `deploy` takes the commit you looked at, and refuses if main
  has moved since.
- **It isn't harmless.** Whoever has the file, on that computer's tailnet
  address, can copy Lume's data, which holds sign-in keys, and stop Lume while
  it's copied. They can't open a shell, a tunnel or another file.
- **Its line** in the admin account's `~/.ssh/authorized_keys` (only there, not
  in this repository). Everything before the key matters:
  ```
  restrict,from="<the computer's tailnet addresses>",command="/opt/pluto/scripts/release-key.sh" ssh-ed25519 ...
  ```
- **Turning it off:** delete that line.

## Can't get in

- **SSH over the tailnet fails:** the OVH control panel's KVM console logs in
  with the password bootstrap.sh had you set. Then `sudo tailscale status`,
  `sudo systemctl status tailscaled ssh`.
- **No console password, or the system won't boot:** OVH rescue mode, mount
  the disk, fix it from there. Or rebuild (README.md). Only Lume's data is
  worth saving first ("Lume" above).
- **Locked yourself out with the firewall:** from the console,
  `sudo nft delete table inet pluto` opens everything again until the next
  boot or `sudo systemctl restart nftables`.

## Updates

Debian, Tailscale and Docker update themselves (`host/apt.conf.d`), with a
reboot at 04:30 when a kernel update needs one. Container images are pinned:
Helion shows newer tags on its Updates page, and they're bumped by hand here,
the Caddy build in `caddy/Dockerfile`. Then `scripts/deploy.sh`.
