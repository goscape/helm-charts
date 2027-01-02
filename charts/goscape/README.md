# goscape Helm chart

Helm chart for the [goscape](https://github.com/goscape/goscape) game server.
Installed **once per role**, selected by `deploymentMode`.

```bash
helm repo add goscape https://goscape.github.io/helm-charts
helm install goscape goscape/goscape
```

## Prerequisites

- Kubernetes, and Helm 3 or 4.

## Game revisions

Every revision of the game is a server of its own, and `image.tag` picks it:

| `image.tag` | What you get |
|---|---|
| empty | the release this chart was made with, of the newest revision (`appVersion`) |
| `rev274-v0.1.0` | that release of revision 274 |
| `rev274` | the newest release of revision 274, as of when the node pulls it |

There are `rev225`, `rev244`, `rev245.2`, `rev254`, `rev274`, `rev289` and `rev291`, for
amd64 and arm64. The client has to be of the same revision: the one
[for the browser](#browser-client) is picked to match.

The images have the game's files in them, at `/usr/share/goscape/pack`. For a server
with content of your own, build one from a checkout of the revision's branch: put the
content at `data/src`, run `make goscape-image PACK_FLAGS=--verify=false`, and name it in
`image.registry`, `image.repository` and `image.tag`.

## Deployment modes

| `deploymentMode` | Workload | Modules | State |
|---|---|---|---|
| `SingleBinary` | StatefulSet | ondemand + world + login + friends + hiscore | PVC |
| `Management` | StatefulSet | login + friends + hiscore | PVC |
| `World` | Deployment | ondemand + world (dials Management) | none |

The `account` module (player portal + AccountService gRPC) rides on the two
stateful modes and is off by default — see [Account portal](#account-portal).

A release with a world can have the game's [client for the browser](#browser-client)
beside it, in a Deployment of its own.

## Install

Kubernetes 1.27 or newer, and Helm 3 or newer.

Single binary (everything in one pod):

```bash
helm install goscape goscape/goscape
```

Central management + multiple worlds:

```bash
helm install goscape-mgmt goscape/goscape --set deploymentMode=Management

helm install goscape-world-1 goscape/goscape --set deploymentMode=World \
  --set goscape.node.id=1 \
  --set goscape.loginServerAddress=goscape-mgmt:2004 \
  --set goscape.friendsServerAddress=goscape-mgmt:2005

helm install goscape-world-2 goscape/goscape --set deploymentMode=World \
  --set goscape.node.id=2 \
  --set goscape.loginServerAddress=goscape-mgmt:2004 \
  --set goscape.friendsServerAddress=goscape-mgmt:2005
```

Each release has one pod of the server, and `replicas` is 1 or 0. A world is a release of
its own because two with the same number would log each other's players out and write over
their saves.

`goscape.node.id` is the number of the world as players see it. (The game itself counts
from 10, so logs and events call World 1 node 10.)

The Management release's NOTES prints the exact `loginServerAddress` /
`friendsServerAddress` to use.

`single-binary-values.yaml`, `management-values.yaml` and `world-values.yaml`, beside
this file, are values files to start from. `helm show values goscape/goscape` prints
every value with what it does.

## Configuration

Common values live under `goscape.*` (rendered into goscape's `config.yaml`).
Any setting without a dedicated key can be set via `goscape.extraConfig`, which
is deep-merged over the generated config. Workload knobs (resources, scheduling,
security contexts, `extraEnv`/`extraArgs`) live under the per-mode section
(`singleBinary` / `management` / `world`).

> **`extraConfig` keys must match goscape's config schema exactly.** goscape loads its config with strict unmarshalling — any unknown key under `goscape.extraConfig` will cause the pod to fail at startup.

### Custom login RSA key

By default the world server decrypts RuneScape login packets with a built-in RSA key. To use your own (World / SingleBinary modes), pre-create a Secret holding the PEM-encoded private key and reference it via `goscape.loginRsaKey.existingSecret`:

```bash
goscape-cli rsa gen --bits 1024 --out-dir ./keys
kubectl create secret generic goscape-login-rsa --from-file=private.pem=./keys/private.pem
helm upgrade --install <release> goscape/goscape \
  --set goscape.loginRsaKey.existingSecret=goscape-login-rsa
```

The Secret is mounted read-only at `/etc/goscape-login-rsa` and wired into `world.rsa_private_key_path`. The matching public key must be baked into the Java client (`Client.java` `LOGIN_RSAN` / `LOGIN_RSAE`), or every login fails. That goes for the [browser client](#browser-client) too: the published image knows the built-in key alone, so with a key of your own build one and name it in `client.image`. Leave `existingSecret` empty to keep the built-in key.

### Shared secret between the services

The world calls the login and friends servers over gRPC, and by default those ports accept any caller that can reach them — including RPCs that ban, mute and kick players. Give the services a shared secret and they refuse every call that does not carry it:

```bash
kubectl create secret generic goscape-internal --from-literal=token="$(openssl rand -hex 32)"
helm upgrade --install <release> goscape/goscape \
  --set goscape.internalGrpc.existingSecret=goscape-internal
```

The Secret's `token` key (rename it with `goscape.internalGrpc.secretKey`) becomes `internal_grpc.token` in every pod of the release. **Every release that talks to another must be given the same value**: set it on the Management release and on each World release, and copy the Secret into each namespace they run in. A World release without it, or with a different value, is refused by the Management release, and its players are told the login server is offline. The pod does not start if the Secret or the key is missing.

Roll it out in one step. A release that has the token refuses callers that do not, so upgrading the Management release first locks the World releases out until they are upgraded too; plan a short maintenance window, or upgrade them together.

The token is sent in clear text inside the cluster. It stops a pod that can merely reach the ports; use `networkPolicy.enabled` (or a mesh) as well.

> **NetworkPolicy is same-namespace.** When `networkPolicy.enabled=true` in Management mode, only goscape pods carrying `app.kubernetes.io/name: goscape` in the **same namespace** may reach the login/friends gRPC ports. Install World releases in the same namespace as the Management release (or adjust the policy). The ports of the sites and APIs are open to the whole cluster, for the gateway.

### PostgreSQL

The central database is SQLite on the release's volume unless you name a PostgreSQL
server. The players' saves stay on the volume either way.

```yaml
goscape:
  database:
    backend: postgres
    postgres:
      host: db.example.com
      existingSecret: goscape-db    # its key "password"
      sslmode: verify-full
      tls:
        caConfigMap: my-ca          # its key "ca.crt"
```

`tls.clientSecret` names a Secret with a certificate for the database user, such as
cert-manager makes, and goscape then logs in with that and needs no password. A renewed
certificate is used without a restart.

goscape creates its tables itself, so the database user has to own the database.

### Browser client

`client.enabled=true` adds the game's client for the browser to a `SingleBinary` or
`World` release, so that people play without installing anything:

```yaml
client:
  enabled: true
  publicUrl: https://play.example.com
goscape:
  website:
    enabled: true
    publicUrl: https://www.example.com   # its "Play now" leads to the client
```

To try it without a gateway, forward a port and open <http://localhost:8088>:

```bash
kubectl port-forward service/goscape-client 8088:8080
```

It is [goscape-client](https://github.com/goscape/goscape-client), of the server's
revision and the release `client.image.version`. When `image` names a server of your own
whose tag does not begin with the revision (`rev291…`), or a digest, say which client
goes with it in `client.image.tag`.

The page plays in the world of its own release: with several worlds, give each `World`
release its client and a host name. It takes itself for World 1 with members content.
For any other world the link has to say so, which is what "Play now" does, and the
notes of the release print it.

`gateway.routes.client` [publishes it](#publishing-it). Over that route the browser gets
the page and the game's files from the client's pod, and plays with the server itself, so
that goscape sees the players' own addresses and nobody's game ends when the client's pod
is replaced.

### Publishing it

The sites and APIs of a release are published by [Gateway API](https://gateway-api.sigs.k8s.io/)
routes. **The chart brings the routes, and the cluster the Gateway**: it is where
TLS ends, and is shared by everything in the cluster. You need the Gateway API's
own objects installed (v1.2 or newer, standard channel), software that serves them,
such as Traefik (switch its `kubernetesGateway` provider on), Envoy Gateway,
Istio or Cilium, and a Gateway that takes routes from this namespace:

```yaml
apiVersion: gateway.networking.k8s.io/v1
kind: Gateway
metadata:
  name: public
  namespace: gateways
spec:
  gatewayClassName: traefik
  listeners:
    - name: https
      port: 443
      protocol: HTTPS
      tls:
        certificateRefs:
          - name: example-com-tls     # a certificate for *.example.com
      allowedRoutes:
        namespaces:
          from: All                   # or a Selector
```

With Traefik a listener's port has to be the port of one of its entrypoints. To
send people on from `http://`, give the Gateway a listener for it, and that listener
one route of its own with a `RequestRedirect` filter: it does for every site.

Then switch on the routes you want:

```yaml
gateway:
  parentRefs:
    - name: public
      namespace: gateways
      sectionName: https
  trustedProxies: ["10.42.0.0/16"]    # the network of the gateway's pods
  routes:
    client:
      enabled: true                   # on the host name of client.publicUrl
    account:
      enabled: true                   # on the host name of goscape.account.publicUrl
    website:
      enabled: true
    hiscore:
      enabled: true                   # goscape.developer.apis.hiscores.url
```

| Route | What it publishes | Its host name, unless `hostnames` says otherwise |
|---|---|---|
| `client` | The [browser client](#browser-client), and the game for it | that of `client.publicUrl` |
| `ondemand` | The game's files, and the game by WebSocket, for a client you run elsewhere | none: `hostnames` is required |
| `account`, `website`, `developer` | The account portal, the game's website, the developer portal | that of `goscape.<name>.publicUrl` |
| `hiscore`, `feed`, `playerdata` | The APIs | that of `goscape.developer.apis.<name>.url` (`hiscores` for `hiscore`) |

**Set `gateway.trustedProxies`.** Every request reaches goscape from the gateway,
so all limits that go by address (registrations, logins, mail, requests) would be
one for everybody, and one address ban would be for all who play in a browser. With
it the visitor's address is read from `X-Forwarded-For`, on connections from these
addresses alone. The gateway has to see that address itself: its own Service needs
`externalTrafficPolicy: Local`, or whatever your load balancer has for it.

A route can have an HTTPRoute's `filters`, for example a middleware of the
gateway's, `annotations`, and `parentRefs` of its own, when it is for another
Gateway or listener than the rest. For anything else, and in a cluster that has an
ingress controller and no gateway, write an object of your own in
`extraManifests`: the ports of the release's Service are all it needs.

**The game's port does not go through the gateway.** It is not HTTP, and goscape
has to see each player's own address: for address bans, login limits and the places
people log in from. A gateway would put its own in the place of all of them.
`gameService.enabled=true` adds a LoadBalancer Service for that port alone:

```yaml
gameService:
  enabled: true
  externalTrafficPolicy: Local   # keeps the players' addresses
```

`gameService.loadBalancerClass` and `.loadBalancerSourceRanges` are the Service's own: which
load balancer to use, and which networks may connect.

The release's other Service has all its ports, without TLS. Leave its
`service.type` at `ClusterIP`.

### Account portal

The portal is opt-in, because it is the one module that cannot run on defaults
alone: `publicUrl` has no sensible default and the module refuses to start
without it. Enable it on a `SingleBinary` or `Management` release:

```bash
kubectl create secret generic goscape-account \
  --from-literal=admin-token="$(openssl rand -hex 32)"
helm upgrade --install <release> goscape/goscape \
  --set goscape.account.enabled=true \
  --set goscape.account.publicUrl=https://portal.example.com \
  --set goscape.account.existingSecret=goscape-account
```

That renders the `account:` config block, adds the portal (8081) and
AccountService (2006) container ports, and publishes the portal on the release's
Service. `gateway.routes.account.enabled=true` [publishes it](#publishing-it) on
the host name of `publicUrl`, which is the base of every emailed
verification/reset link and the OAuth redirect URI.

`existingSecret` names one Secret read for four optional keys: `admin-token`
(guards the admin gRPC surface), `smtp-password`, `discord-client-secret`, and
`two-factor-encryption-key` (32 random bytes, base64, for example
`openssl rand -base64 32`; it encrypts the authenticator secrets of two-factor
login at rest, and once secrets are stored with it, it has to stay).
Only the keys you create are used — an absent key leaves the variable unset,
which expands to the empty string, which is already each field's "feature off"
value. Any characters will do, also for the PostgreSQL password.

**Other software can log people in with their portal account** (a forum, a wiki),
through OpenID Connect. Put the key that signs the logins and each client's
secret into a Secret, and list the clients in the values:

```bash
openssl genrsa -out signing-key.pem 2048
kubectl create secret generic goscape-oidc \
  --from-file=signing-key.pem \
  --from-literal=client-forum="$(openssl rand -hex 32)"
```

```yaml
goscape:
  account:
    oidc:
      existingSecret: goscape-oidc
      clients:
        - id: forum
          name: The Forum
          redirectUris: ["https://forum.example.com/auth/oidc/callback"]
          email: true
```

`goscape.account.twoFactor.adminRequired=true` closes the portal's admin pages
to an admin account that has not turned two-factor login on. Players can turn it
on for themselves either way.

Settings without a dedicated key — argon2 cost, session TTLs — go in
`goscape.extraConfig` under `account:`. Hashing a password takes 64 MiB, and the portal
does four at a time, so leave it 256 MiB beside what the release needs otherwise.

`goscape.account.gameLogin=true` additionally points game login at the portal:
it sets `login.auth_mode: account`, dials AccountService over loopback, and
turns `login.auto_register` off, which that mode requires (with the portal in
charge, accounts are created there, not on first game login). It is deliberately
a separate switch: running the portal is not the same decision as changing how
every player authenticates. Existing players' saves are unaffected, but the
credentials they log in with change, so plan that switch with a maintenance
window.

The portal's gRPC port (2006) is not on the Service: `login` is in the same pod, and
for `goscape-cli account` there is `kubectl port-forward`.

**Staff software of your own** is what it is put there for. It can look players and
accounts up by that port and act on them: ban, mute, kick, rename, disable an account,
send everybody a message. It has to show a key, which can do less than `admin-token`,
and it says who did what and why, for the audit log. Give the key to nothing that does
not make sure of who its users are:

```yaml
goscape:
  internalGrpc:
    existingSecret: goscape-internal     # needed, since the port answers the login service, too
  account:
    staffService:
      existingSecret: goscape-staff      # its key "token"
      from:                              # with networkPolicy.enabled; empty is this namespace
        - namespaceSelector:
            matchLabels:
              kubernetes.io/metadata.name: staff
```

What it is asked is in goscape's `proto/staff/staff.proto`.

#### The admin portal

[goscape-admin](https://github.com/goscape/goscape-admin) is such software, ready made: a
website for the people who run the server. It asks by that port, and its users sign in
with their goscape account. So it needs the service and a client of the portal's logins:

```bash
openssl genrsa -out signing-key.pem 2048
kubectl create secret generic goscape-internal --from-literal=token="$(openssl rand -hex 32)"
kubectl create secret generic goscape-staff --from-literal=token="$(openssl rand -hex 32)"
kubectl create secret generic goscape-oidc \
  --from-file=signing-key.pem \
  --from-literal=client-goscape-admin="$(openssl rand -hex 32)"
```

```yaml
goscape:
  internalGrpc:
    existingSecret: goscape-internal
  account:
    enabled: true
    publicUrl: https://account.example.com
    staffService:
      existingSecret: goscape-staff
      from:                              # where goscape-admin runs
        - namespaceSelector:
            matchLabels:
              kubernetes.io/metadata.name: goscape-admin
    oidc:
      existingSecret: goscape-oidc
      clients:
        - id: goscape-admin
          name: Staff portal
          redirectUris: ["https://staff.example.com/login/goscape/callback"]
```

goscape-admin itself is not part of this chart. In its configuration,
`staffportal.game.address` is this release's Service with port 2006
(`goscape.game:2006` for a release `goscape` in the namespace `game`),
`staffportal.game.staff_token` the key in `goscape-staff`, and under
`staffportal.auth.goscape` are `publicUrl` as the `issuer` and `client-goscape-admin` as
the `client_secret`. It asks the portal by `publicUrl` too, so its pod has to reach that.

For its analysis (alerts, recorded sessions) the server also has to send
[records](#metrics-traces-and-records). The whole of it is in
[goscape's documentation](https://goscape.github.io/goscape/latest/admin/admin-portal/).

### Game website

`goscape.website.enabled=true` adds the game's website to a `SingleBinary` or
`Management` release: news, hiscores and how many players are online. It has a
host name of its own (`gateway.routes.website`), beside the portal's:

```yaml
goscape:
  account:
    enabled: true
    publicUrl: https://account.example.com
    cookieDomain: example.com
  website:
    enabled: true
    publicUrl: https://www.example.com
    news:
      2026-12-27-new-world.md: |
        # A new world

        World 2 opened today.
```

The website has no accounts. With the portal in the same release, "Log in" on
the website goes to the portal and comes back, and the website knows who is
logged in. For that the browser has to send it the portal's session cookie,
which is what `goscape.account.cookieDomain` is for: the parent domain of both
host names. **Every site under that domain is sent the cookie**, so all of them
have to be yours. The chart refuses to render the two together without it.

News items are files named after their date and address. They are mounted from
a ConfigMap of their own, and the website reads it again every few seconds: a
new item is on the site about a minute after `helm upgrade`, and the pod, with
the players on it, is not restarted. To keep the news out of your values, name
your own ConfigMap in `goscape.website.existingNewsConfigMap`.

### Developer portal

`goscape.developer.enabled=true` adds the site on which people register the
software they write for the APIs, to a release that runs the account portal:

```yaml
goscape:
  account:
    enabled: true
    publicUrl: https://account.example.com
    cookieDomain: example.com
  developer:
    enabled: true
    publicUrl: https://developers.example.com
```

It has a host name of its own (`gateway.routes.developer`) and shares the
portal's login the way the website does, so `goscape.account.cookieDomain` is
needed here too.

To let people get access to the hiscores API there, say where software reaches
it:

```yaml
goscape:
  developer:
    apis:
      hiscores:
        url: https://api.example.com   # what comes before /v1
        approval: automatic            # or review
        perMinute: 600
```

The hiscores API runs in every `SingleBinary` and `Management` release, and
`gateway.routes.hiscore` publishes it. `goscape.hiscore.corsOrigins` names the
sites whose scripts may use it from a browser, or `*` for all.

### Event feed

`goscape.feed.enabled=true` adds the public event feed, which tells other
software which player has reached a new level, as a list and as a live stream.
Every request needs a token, so it takes the developer portal in the same
release, and has to be offered there:

```yaml
goscape:
  feed:
    enabled: true
  developer:
    apis:
      feed:
        url: https://feed.example.com  # what comes before /v1
        approval: review               # or automatic
        perMinute: 60
```

It has a host name of its own (`gateway.routes.feed`): its paths begin with `/v1`
as those of the hiscores API do. A stream is an answer that does not end, with
something in it every 15 seconds. That suits a gateway that closes silent
connections after a minute; it asks nginx not to hold the answer back
(`X-Accel-Buffering`). The chart's route takes away the limit on how long an
answer may take, which would cut a stream off after 15 seconds in Envoy.

Worlds send what goes into the feed to the login service, which keeps it only
while there is a feed: nothing from before it was switched on is in it.

`goscape.feed.webhooks=true` sends it to the addresses that teams set up in the
developer portal, too. The pod then makes requests to other people's servers,
which is why it is off by default: HTTPS, to port 443 or one from 1024 on, on
the public internet only, and never by a proxy. A NetworkPolicy of your own that
restricts what pods may reach has to let that through; the chart's does not
restrict it.

### Player data API

`goscape.playerdata.enabled=true` adds the API for what is a player's own: the
history of their experience, for software that this player lets see it. It takes
the developer portal in the same release, where the software gets access and
names the addresses that players come back to, and the account portal, which asks
the players:

```yaml
goscape:
  playerdata:
    enabled: true
  developer:
    apis:
      playerdata:
        url: https://players.example.com  # what comes before /v1
        perMinute: 120                    # for all players of an app together
```

An administrator looks at every app that asks for it: that cannot be switched
off. It has a host name of its own (`gateway.routes.playerdata`).

While it is on, the login service keeps what every player gains in each skill,
hour by hour, for 365 days, whether or not they use such software. That is one
row in the central database for each hour and skill in which a player gained
something: about 2,200 in a year for somebody who trains three skills for two
hours a day.

### Metrics, traces and records

`goscape.telemetry.enabled=true` sends metrics (players online, how long a tick of the
world's clock takes, requests to the APIs), traces and the log to an OpenTelemetry
collector:

```yaml
goscape:
  telemetry:
    enabled: true
    otlp:
      endpoint: otel-collector.monitoring:4317
    kafka:
      brokers: ["kafka.data:9092"]    # only for the records below
```

With `kafka.brokers` goscape also writes down what happens in the game (logins, trades,
chat, staff commands) for programs of your own to read. That is personal data: keep it as
short a time as you can. `goscape.packetCapture.enabled=true` adds every packet of every
player. Nothing is sent anywhere by default, and a collector or broker that is away costs
records and never the game's time.

### Security defaults

Pods run as uid `65532` with a read-only root filesystem and all capabilities
dropped; the ServiceAccount token is not mounted (goscape never talks to the
Kubernetes API).

### Storage, memory and placement

The saves and the SQLite database of a `SingleBinary` or `Management` release are on a
volume that the chart asks the cluster for (`persistence.size`, `.storageClass`). It is
kept when the release is uninstalled, unless `persistence.retentionPolicy.whenDeleted` is
`Delete`. To use a claim of your own, name it in `persistence.existingClaim`.

The memory limit is `2Gi`. goscape fills what it is given before it cleans up, and is told
to do so at nine tenths of the limit (`GOMEMLIMIT`, which the chart works out). Give a
world `1Gi` at least: it always holds about 0.7Gi.

`<mode>.extraVolumes` and `.extraVolumeMounts`, `.nodeSelector`, `.tolerations`,
`.affinity`, `.topologySpreadConstraints` and `.priorityClassName` are a pod's own.

**A Secret that changes** is noticed at the next `helm upgrade`, which restarts the pod
that reads it, as a changed value does. Tools that only render the chart do not ask the
cluster and do not see it: restart the pod yourself there.

### Backup and restore

What the players have done is in two places: the save of each character, which is a file
on the release's volume, and the database, which has the accounts, friends, bans and
hiscores. They belong together, so back up both, and put both back.

With SQLite, the default, both are on the volume, and the chart can copy them every night
while the game goes on:

```yaml
backup:
  enabled: true
  schedule: "30 4 * * *"
  timeZone: Europe/Berlin
  keep: 14
  persistence:
    storageClass: another-storage   # so that a lost disk does not take the copies along
```

The copies go to a volume of their own, which stays when the release is uninstalled. Each
is a folder that is called by its time. Copy them out of the cluster from time to time as
well. A release in the `World` mode has nothing to back up; switch this on in the
`Management` release.

Storage that makes a volume only when something uses it (`volumeBindingMode:
WaitForFirstConsumer`) makes this one at the first backup. Until then the claim is
`Pending`, and `helm upgrade --wait` would wait for it in vain: switch backups on without
`--wait`, and make the first copy yourself.

Make a copy right now, for example before an upgrade, and see what it is called:

```bash
kubectl create job backup-now --from=cronjob/goscape-backup
kubectl wait job/backup-now --for=condition=complete --timeout=10m
kubectl logs job/backup-now
```

**To put one back**, stop the server, because it would write over what you restore, and
start it again afterwards. What has happened in the game since the copy is lost. The
command makes a job out of the one that makes the copies (it needs `jq`):

```bash
kubectl scale statefulset goscape --replicas=0
kubectl wait pod/goscape-0 --for=delete --timeout=5m
kubectl create job restore --from=cronjob/goscape-backup --dry-run=client -o json |
  jq --arg from /backup/20270101T043000Z 'del(.spec.template.spec.affinity) |
    .spec.template.spec.containers[0].args |=
      ["restore", "--from-dir=" + $from] + map(select(test("^--(database|saves-dir)=")))' |
  kubectl create -f -
kubectl wait job/restore --for=condition=complete --timeout=10m
kubectl scale statefulset goscape --replicas=1
```

**With PostgreSQL** the job copies the saves only. Back the database up with its own
tools, such as `pg_dump --format=custom`, shortly before the job's time: a save without an
account does nothing, and an account without its save begins anew. To restore, stop the
server, `pg_restore --clean` the database, put the saves back as above and start it again.

If you would rather take snapshots of the volume, one snapshot of it has both, with SQLite:
it is as if the machine had lost its power at that moment, which the database gets over.

### Probes

`admin.enabled` (default `true`) runs goscape's admin listener on
`admin.port` (default `8083`) and probes **every** workload through it:

| Probe | Endpoint | What it proves |
| --- | --- | --- |
| `startupProbe` | `httpGet /healthz` on `admin` | the process has started. The other two wait for it, 5 minutes at most. |
| `livenessProbe` | `httpGet /healthz` on `admin` | the process is up. It checks nothing else, on purpose. |
| `readinessProbe` | `httpGet /readyz` on `admin` | no shutdown in progress, every module `Running`, and — where a world runs — its tick loop ticked recently. |

That split is load-bearing: a stalled tick loop or a slow cold-cache boot must
take the pod out of Service endpoints (readiness) and must **not** restart-loop
it (liveness). The timing of each is `<mode>.<probe>.periodSeconds`
and `failureThreshold`.

The ondemand port has a `/healthz` route of its own, which the chart does not use
while the admin listener is on.

`admin.pprof` (default `false`) also serves the Go runtime profiler under
`/debug/pprof/` on that port, for finding out where a slow tick or a growing
heap comes from:

```sh
kubectl port-forward pod/<pod> 8083:8083
go tool pprof 'http://127.0.0.1:8083/debug/pprof/profile?seconds=30'   # CPU
go tool pprof http://127.0.0.1:8083/debug/pprof/heap                   # memory
```

Leave it off when you are not using it: a heap profile shows what the process
holds in memory. The command line is never served.

The admin port is a named `containerPort` only. It is deliberately absent from
every Service and route, because `/readyz` reports the module
names this pod runs and the state of each. It is likewise absent from the
NetworkPolicy, and that is correct rather than an omission: kubelet probes
originate on the node the pod runs on, and Kubernetes documents that ingress
policy never applies to them — "traffic to and from the node where a Pod is
running is always allowed, regardless of the IP address of the Pod or the
node", and Pods have no "ability to block access from their resident node"
([NetworkPolicy concepts](https://kubernetes.io/docs/concepts/services-networking/network-policies/)).
So the probes keep working with `networkPolicy.enabled=true` while `/readyz` —
whose body names the modules this pod runs and the state of each — stays
unreachable from every other pod. Opening the port would give that up for
nothing. A CNI that enforces policy on probe traffic anyway is outside what the
docs promise; add a rule via `extraManifests` there.

Set `admin.enabled: false` to bind nothing and fall back to the previous probes
(`tcpSocket` liveness on `world-tcp`/`login-grpc`; `httpGet /healthz` on
`ondemand-http`, or `tcpSocket` on `login-grpc` in Management).

The same readiness verdict is also served over the standard
`grpc.health.v1.Health` service on each gRPC port (login, friends, account) —
usable from `grpc_health_probe` or a service mesh with no extra configuration
and no extra port. It reports whole-process status; the request's `service`
field is ignored.

`goscape.shutdownDelay` (default `0s`) makes the process keep serving for that
long after SIGTERM while both readiness surfaces already report not-ready, so
the pod leaves its Service endpoints before it stops accepting.

A world that stops hands its players' saves to the login service, and waits for
that service when it is away: `goscape.shutdownSaveTimeout` (default `1m`) at
most. A `helm upgrade` that restarts both needs this. What has not arrived by then
is lost, and the players go back to their last autosave. The pod's
`terminationGracePeriodSeconds` follows from these two: as long as both together, and
half a minute.

`--config.expand-env=true` is always on, so `${VAR}` references inside
`goscape.extraConfig` resolve from the container's environment — set the var
via `<mode>.extraEnv`, using `secretKeyRef` for secrets rather than a literal
value. (The portal's own secrets need none of that; see
[Account portal](#account-portal).)
The value becomes a part of the YAML text, so one that may have characters with a
meaning there belongs in quotes. Give the variable a name that begins with
`GOSCAPE_` and use it as the whole value, and the chart puts them around it.
Because expansion is unconditional, a literal `${` in `extraConfig` has to be
written `$${`; a `$` before anything else stays as it is.

`goscape.node.debug` is the engine's debug mode (one value, rendered into both
`world.node_debug` and `ondemand.node_debug`, which the modules keep separately).
It sends players extra debug information such as missing-trigger messages, and it
is the gate on `/rs2.cgi` serving the Java applet bootstrap for `plugin=1`. The
chart defaults it **off**, unlike the engine, whose `true` default suits
development rather than a public server. Set it `true` if you serve the applet.

`goscape.node.production` is `world.node_production`. The chart defaults it
**on**, unlike the engine: with it off, *every* player who logs in gets staff
level 4, which includes the developer commands. It also switches on the login
rate limits and `::reboot`, and a player whose script fails is logged out.

`image.digest` pins the image by digest (`repo@sha256:...`); when set, `image.tag` is ignored.

#### Before you go live

- **Give your staff their levels.** With `goscape.node.production` on, a character
  has the staff level stored for it (`account.staff_mod_level` in the central
  database), and that is none until you set it.
- **Let the players' own addresses through.** One address can log in 30 times a
  minute and one device 5 times in 15 seconds. Behind a load balancer that hides
  the addresses (`externalTrafficPolicy: Cluster`) all players share one:
  `gameService` keeps them, and `world.node_ratelimit_address_login: 0` in
  `goscape.extraConfig` switches that limit off.
- **Some volumes need their owner set by hand.** The pods run as uid `65532` and
  rely on `fsGroup` to be able to write to the volume. On NFS, and on any driver
  whose CSIDriver object sets `fsGroupPolicy: None`, the kubelet does not apply it:
  `chown -R 65532:65532` the volume first, or the world cannot write its saves.
- **Keep SQLite off network storage.** SQLite does not support its write-ahead log,
  which goscape uses, on a network filesystem, and an NFS volume is one. Where that
  is all your cluster has, use PostgreSQL (`goscape.database.backend: postgres`); the
  saves themselves are plain files and may stay on it.
- **Leave `world.content_watch` off.** It writes a stamp file into `cache_path`,
  which the container's read-only root filesystem does not allow, unless you mount
  that path writable.

## Testing

Run the in-cluster connectivity test against a deployed release (requires a live cluster):

```bash
helm test <release>
```

What is tried without a cluster, before a release, is in the
[repository's README](https://github.com/goscape/helm-charts#changing-a-chart).
