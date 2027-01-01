{{/* Chart name (overridable) */}}
{{- define "goscape.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{/* Fully qualified app name */}}
{{- define "goscape.fullname" -}}
{{- if .Values.fullnameOverride -}}
{{- .Values.fullnameOverride | trunc 63 | trimSuffix "-" -}}
{{- else -}}
{{- $name := default .Chart.Name .Values.nameOverride -}}
{{- if contains $name .Release.Name -}}
{{- .Release.Name | trunc 63 | trimSuffix "-" -}}
{{- else -}}
{{- printf "%s-%s" .Release.Name $name | trunc 63 | trimSuffix "-" -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/* Chart label */}}
{{- define "goscape.chart" -}}
{{- printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{/* goscape.annotations: the annotations of a resource: those for all, and its own
(call with dict "ctx" . "own" <map>). Empty when there are none. */}}
{{- define "goscape.annotations" -}}
{{- with mergeOverwrite (dict) .ctx.Values.commonAnnotations (.own | default dict) -}}
annotations:
  {{- toYaml . | nindent 2 }}
{{- end -}}
{{- end -}}

{{/* goscape.version: what the version label says of an image: its tag, as far as a
label can hold it. A digest says nothing about the version (call with the reference). */}}
{{- define "goscape.version" -}}
{{- if not (contains "@" .) -}}
app.kubernetes.io/version: {{ regexReplaceAll "^.*:" . "" | trunc 63 | trimAll "-_." | quote }}
{{- end -}}
{{- end -}}

{{/* goscape.seconds: how many seconds a duration such as 1m30s is */}}
{{- define "goscape.seconds" -}}
{{- if not (regexMatch "^([0-9]+h)?([0-9]+m)?([0-9]+s)?$" .) -}}
{{- fail (printf "%q is not a duration in hours, minutes and seconds, such as 1m30s" .) -}}
{{- end -}}
{{- $n := 0 -}}
{{- range $unit, $seconds := dict "h" 3600 "m" 60 "s" 1 -}}
{{- with regexFind (printf "[0-9]+%s" $unit) $ -}}
{{- $n = add $n (mul (trimSuffix $unit . | atoi) $seconds) -}}
{{- end -}}
{{- end -}}
{{- $n -}}
{{- end -}}

{{/* goscape.gracePeriod: how long a pod may take to stop before Kubernetes kills it.
What the players did since their last autosave is lost then, so it is as long as the
server may need by its own settings, and half a minute. */}}
{{- define "goscape.gracePeriod" -}}
{{- $g := .Values.goscape -}}
{{- add (include "goscape.seconds" $g.shutdownDelay | atoi) (include "goscape.seconds" $g.shutdownSaveTimeout | atoi) 30 -}}
{{- end -}}

{{/* Common labels */}}
{{- define "goscape.labels" -}}
helm.sh/chart: {{ include "goscape.chart" . }}
{{ include "goscape.selectorLabels" . }}
{{- with include "goscape.version" (include "goscape.image" .) }}
{{ . }}
{{- end }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
app.kubernetes.io/component: {{ .Values.deploymentMode | lower }}
{{- with .Values.commonLabels }}
{{ toYaml . }}
{{- end }}
{{- end -}}

{{/* Selector labels */}}
{{- define "goscape.selectorLabels" -}}
app.kubernetes.io/name: {{ include "goscape.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end -}}

{{/* ServiceAccount name */}}
{{- define "goscape.serviceAccountName" -}}
{{- if .Values.serviceAccount.create -}}
{{- default (include "goscape.fullname" .) .Values.serviceAccount.name -}}
{{- else -}}
{{- default "default" .Values.serviceAccount.name -}}
{{- end -}}
{{- end -}}

{{/* Fully qualified image reference */}}
{{- define "goscape.image" -}}
{{- $repo := .Values.image.repository -}}
{{- if .Values.image.registry -}}{{- $repo = printf "%s/%s" .Values.image.registry $repo -}}{{- end -}}
{{- if .Values.image.digest -}}
{{- printf "%s@%s" $repo .Values.image.digest -}}
{{- else -}}
{{- printf "%s:%s" $repo (.Values.image.tag | default .Chart.AppVersion) -}}
{{- end -}}
{{- end -}}

{{/* How many of the server: one, or none while it is stopped. The schema says so too,
but that can be skipped, and what a second one destroys does not come back. */}}
{{- define "goscape.replicas" -}}
{{- $key := dict "SingleBinary" "singleBinary" "Management" "management" "World" "world" | dig .Values.deploymentMode "" -}}
{{- $n := int (index .Values $key).replicas -}}
{{- if gt $n 1 -}}
{{- if eq $key "world" -}}
{{- fail "world.replicas must be 1, or 0: two worlds of one number log each other's players out and write over their saves. For another world, install another release with a goscape.node.id of its own" -}}
{{- end -}}
{{- fail (printf "%s.replicas must be 1, or 0: each replica would have a database and saves of its own" $key) -}}
{{- end -}}
{{- $n -}}
{{- end -}}

{{/* What the game calls a world: World 1 is node 10. */}}
{{- define "goscape.nodeId" -}}
{{- add .Values.goscape.node.id 9 -}}
{{- end -}}

{{/* The browser client goes by names and labels of its own, so that the server's
Service and NetworkPolicy do not take its pods for the server's. */}}
{{- define "goscape.clientName" -}}
{{- printf "%s-client" (include "goscape.fullname" . | trunc 56 | trimSuffix "-") -}}
{{- end -}}

{{- define "goscape.clientSelectorLabels" -}}
app.kubernetes.io/name: {{ printf "%s-client" (include "goscape.name" . | trunc 56 | trimSuffix "-") }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end -}}

{{- define "goscape.clientLabels" -}}
helm.sh/chart: {{ include "goscape.chart" . }}
{{ include "goscape.clientSelectorLabels" . }}
{{- with include "goscape.version" (include "goscape.clientImage" .) }}
{{ . }}
{{- end }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
app.kubernetes.io/component: client
{{- with .Values.commonLabels }}
{{ toYaml . }}
{{- end }}
{{- end -}}

{{/* The client's image: of the server's revision, or no login is possible */}}
{{- define "goscape.clientImage" -}}
{{- $i := .Values.client.image -}}
{{- $repo := $i.repository -}}
{{- if $i.registry -}}{{- $repo = printf "%s/%s" $i.registry $repo -}}{{- end -}}
{{- if $i.digest -}}
{{- printf "%s@%s" $repo $i.digest -}}
{{- else if $i.tag -}}
{{- printf "%s:%s" $repo $i.tag -}}
{{- else -}}
{{- $server := .Values.image.tag -}}
{{- if and (not $server) (not .Values.image.digest) -}}{{- $server = .Chart.AppVersion -}}{{- end -}}
{{- $rev := regexFind "^rev[0-9]+([.][0-9]+)?" $server -}}
{{- if not $rev -}}
{{- fail "client.image.tag is required: the server's image does not say which revision of the game it is, and the client has to be of the same one" -}}
{{- end -}}
{{- printf "%s:%s-%s" $repo $rev $i.version -}}
{{- end -}}
{{- end -}}

{{/* Where people play in their browser. The page takes itself for one of World 1
with members content, unless its address says otherwise. */}}
{{- define "goscape.clientUrl" -}}
{{- $n := .Values.goscape.node -}}
{{- $url := trimSuffix "/" .Values.client.publicUrl -}}
{{- if or (ne (int $n.id) 1) (not $n.members) -}}
{{- printf "%s/?argv=%s" $url (printf "-node-id %s -world-type %s" (include "goscape.nodeId" .) (ternary "members" "free" $n.members) | urlquery) -}}
{{- else -}}
{{- $url -}}
{{- end -}}
{{- end -}}

{{/* The backup's pods have names and labels of their own for the same reason. */}}
{{- define "goscape.backupName" -}}
{{- printf "%s-backup" (include "goscape.fullname" . | trunc 45 | trimSuffix "-") -}}
{{- end -}}

{{- define "goscape.backupSelectorLabels" -}}
app.kubernetes.io/name: {{ printf "%s-backup" (include "goscape.name" . | trunc 56 | trimSuffix "-") }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end -}}

{{- define "goscape.backupLabels" -}}
helm.sh/chart: {{ include "goscape.chart" . }}
{{ include "goscape.backupSelectorLabels" . }}
{{- with include "goscape.version" (include "goscape.image" .) }}
{{ . }}
{{- end }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
app.kubernetes.io/component: backup
{{- with .Values.commonLabels }}
{{ toYaml . }}
{{- end }}
{{- end -}}

{{/* goscape.baseConfig — the generated config.yaml before extraConfig merge */}}
{{- define "goscape.baseConfig" -}}
{{- $mode := .Values.deploymentMode -}}
{{- $g := .Values.goscape -}}
{{- $acct := $g.account -}}
{{- $stateful := or (eq $mode "SingleBinary") (eq $mode "Management") -}}
{{- if and $acct.enabled (not $stateful) -}}
{{- fail "goscape.account.enabled requires deploymentMode SingleBinary or Management: the portal is a client of the central database, which World mode does not render" -}}
{{- end -}}
{{- $web := $g.website -}}
{{- if and $web.enabled (not $stateful) -}}
{{- fail "goscape.website.enabled requires deploymentMode SingleBinary or Management: the website reads the central database, which World mode does not render" -}}
{{- end -}}
{{- if and $acct.staffService.existingSecret (not $acct.enabled) -}}
{{- fail "goscape.account.staffService needs goscape.account.enabled: the service is the portal's" -}}
{{- end -}}
{{- $dev := $g.developer -}}
{{- if and $dev.enabled (not $stateful) -}}
{{- fail "goscape.developer.enabled requires deploymentMode SingleBinary or Management: the developer portal is a client of the central database, which World mode does not render" -}}
{{- end -}}
{{- if and $dev.enabled (not $acct.enabled) -}}
{{- fail "goscape.developer.enabled requires goscape.account.enabled: the account portal is where people log in to the developer portal" -}}
{{- end -}}
{{- if and $g.feed.enabled (not $dev.enabled) -}}
{{- fail "goscape.feed.enabled requires goscape.developer.enabled: every request to the event feed needs a token, and software gets access there" -}}
{{- end -}}
{{- if and $g.playerdata.enabled (not $dev.enabled) -}}
{{- fail "goscape.playerdata.enabled requires goscape.developer.enabled: every request to the player data API needs a token, and software gets access there" -}}
{{- end -}}
{{- $sharesLogin := or $web.enabled $dev.enabled -}}
{{- if and $acct.gameLogin (not $acct.enabled) -}}
{{- fail "goscape.account.gameLogin requires goscape.account.enabled: login would be pointed at an AccountService that this release does not run" -}}
{{- end -}}
target: all
log_level: {{ $g.logLevel | quote }}
log_format: {{ $g.logFormat | quote }}
shutdown_delay: {{ $g.shutdownDelay | quote }}
{{- if .Values.admin.enabled }}
# Supervisor listener for the container's probes. Bound on all interfaces
# because the kubelet reaches it on the pod IP, never published through a
# Service.
admin:
  listen: {{ printf ":%d" (int .Values.admin.port) | quote }}
  {{- if .Values.admin.pprof }}
  pprof: true
  {{- end }}
{{- else if .Values.admin.pprof }}
{{- fail "admin.pprof needs admin.enabled: the profiler is served on the admin listener" }}
{{- end }}
{{- if $g.internalGrpc.existingSecret }}
# Shared secret the goscape services present to each other over gRPC. Every
# release that talks to another one (a World release and its Management
# release) must be given the same value.
internal_grpc:
  token: "${GOSCAPE_INTERNAL_GRPC_TOKEN}"
{{- end }}
{{- if or (eq $mode "SingleBinary") (eq $mode "Management") }}
database:
{{- if eq $g.database.backend "postgres" }}
  backend: postgres
  postgres:
    dsn: {{ include "goscape.postgresDSN" . | quote }}
{{- else }}
  backend: sqlite
  sqlite:
    dsn: {{ printf "%s/goscape.db" $g.dataPath | quote }}
{{- end }}
{{- end }}
ondemand:
  enable: {{ or (eq $mode "SingleBinary") (eq $mode "World") }}
  http_listen_network: tcp
  http_listen_address: 0.0.0.0
  http_listen_port: {{ $g.ports.ondemandHTTP }}
  cache_path: {{ $g.cachePath | quote }}
  # ondemand keeps its own copy of the world's identity — the two modules do
  # not cross-import — and /rs2.cgi advertises it to the Java applet, which
  # then connects on node_port. Mirror both from one set of values so the
  # applet is never handed a world id or port the world does not answer on.
  node_id: {{ include "goscape.nodeId" . }}
  node_members: {{ $g.node.members }}
  node_port: {{ $g.ports.worldTCP }}
  node_debug: {{ $g.node.debug }}
  {{- with .Values.gateway.trustedProxies }}
  # Players in a browser come through the gateway, by WebSocket.
  websocket:
    trusted_proxies:
      {{- toYaml . | nindent 6 }}
  {{- end }}
login:
  enable: {{ or (eq $mode "SingleBinary") (eq $mode "Management") }}
  grpc_listen_address: 0.0.0.0
  grpc_listen_port: {{ $g.ports.loginGRPC }}
  save_path: {{ printf "%s/players" $g.dataPath | quote }}
{{- if and $acct.gameLogin $stateful }}
  # Portal-password game login. auto_register must go off with it: the two are
  # a validation conflict, because accounts are created in the portal rather
  # than on first game login.
  auth_mode: account
  account_grpc_address: {{ printf "127.0.0.1:%d" (int $g.ports.accountGRPC) | quote }}
  auto_register: false
{{- end }}
friends:
  enable: {{ or (eq $mode "SingleBinary") (eq $mode "Management") }}
  grpc_listen_address: 0.0.0.0
  grpc_listen_port: {{ $g.ports.friendsGRPC }}
  profile: {{ $g.node.profile | quote }}
hiscore:
  enable: {{ or (eq $mode "SingleBinary") (eq $mode "Management") }}
  http_listen_network: tcp
  http_listen_address: 0.0.0.0
  http_listen_port: {{ $g.ports.hiscoreHTTP }}
  profile: {{ $g.node.profile | quote }}
  {{- with $.Values.gateway.trustedProxies }}
  trusted_proxies:
    {{- toYaml . | nindent 4 }}
  {{- end }}
  {{- with $g.hiscore.corsOrigins }}
  cors_origins:
    {{- toYaml . | nindent 4 }}
  {{- end }}
{{- if $g.feed.enabled }}
feed:
  enable: true
  http_listen_network: tcp
  http_listen_address: 0.0.0.0
  http_listen_port: {{ $g.ports.feedHTTP }}
  {{- with $.Values.gateway.trustedProxies }}
  trusted_proxies:
    {{- toYaml . | nindent 4 }}
  {{- end }}
{{- if $g.feed.webhooks }}
  webhooks:
    enable: true
{{- end }}
{{- end }}
{{- if $g.playerdata.enabled }}
playerdata:
  enable: true
  http_listen_network: tcp
  http_listen_address: 0.0.0.0
  http_listen_port: {{ $g.ports.playerdataHTTP }}
  profile: {{ $g.node.profile | quote }}
  {{- with $.Values.gateway.trustedProxies }}
  trusted_proxies:
    {{- toYaml . | nindent 4 }}
  {{- end }}
{{- end }}
{{- if and $acct.enabled $stateful }}
account:
  enable: true
  http_listen_address: 0.0.0.0
  http_listen_port: {{ $g.ports.accountHTTP }}
  grpc_listen_address: 0.0.0.0
  grpc_listen_port: {{ $g.ports.accountGRPC }}
  public_url: {{ required "goscape.account.publicUrl is required when goscape.account.enabled (it is the base of every emailed link and the OAuth redirect)" $acct.publicUrl | quote }}
  character_limit: {{ $acct.characterLimit }}
  {{- if $sharesLogin }}
  # Share the login with the sites beside the portal: send people back to
  # them, and set the session cookie for a domain that covers them all.
  website:
    origins:
      {{- if $web.enabled }}
      - {{ $web.publicUrl | quote }}
      {{- end }}
      {{- if $dev.enabled }}
      - {{ $dev.publicUrl | quote }}
      {{- end }}
  {{- end }}
  {{- if or $acct.cookieDomain $sharesLogin }}
  session:
    cookie_domain: {{ required "goscape.account.cookieDomain is required when goscape.website.enabled or goscape.developer.enabled runs with the portal: without it those sites never see who is logged in. Set it to the parent domain of all their host names." $acct.cookieDomain | quote }}
  {{- end }}
  # The friends service runs in this same pod (both need SingleBinary or
  # Management): it is what tells a world to log a character out when the
  # character's account is disabled or its password replaced.
  friends_server_addresses:
    - {{ printf "127.0.0.1:%d" (int $g.ports.friendsGRPC) | quote }}
  {{- with $.Values.gateway.trustedProxies }}
  trusted_proxies:
    {{- toYaml . | nindent 4 }}
  {{- end }}
  two_factor:
    admin_required: {{ $acct.twoFactor.adminRequired }}
    {{- if $acct.existingSecret }}
    encryption_key: "${GOSCAPE_ACCOUNT_TWO_FACTOR_ENCRYPTION_KEY}"
    {{- end }}
  gate:
    providers:
      {{- toYaml $acct.gate.providers | nindent 6 }}
  {{- if or $acct.disposableEmail.extra $acct.disposableEmail.allow }}
  disposable_email:
    {{- toYaml $acct.disposableEmail | nindent 4 }}
  {{- end }}
  {{- with $acct.oidc.clients }}
  oidc:
    signing_keys:
      {{- range $acct.oidc.signingKeys }}
      - {{ printf "/etc/goscape-oidc/%s" . | quote }}
      {{- end }}
    clients:
      {{- range $i, $c := . }}
      - id: {{ required "goscape.account.oidc.clients: every client needs an id" $c.id | quote }}
        name: {{ required (printf "goscape.account.oidc.clients: %s needs a name, which people are asked about" $c.id) $c.name | quote }}
        {{- if $c.public }}
        public: true
        {{- else }}
        secret: "${GOSCAPE_ACCOUNT_OIDC_CLIENT_{{ $i }}}"
        {{- end }}
        email: {{ default false $c.email }}
        redirect_uris:
          {{- toYaml $c.redirectUris | nindent 10 }}
        {{- with $c.postLogoutRedirectUris }}
        post_logout_redirect_uris:
          {{- toYaml . | nindent 10 }}
        {{- end }}
      {{- end }}
  {{- end }}
  smtp:
    host: {{ $acct.smtp.host | quote }}
    port: {{ $acct.smtp.port }}
    {{- if $acct.smtp.host }}
    from: {{ required "goscape.account.smtp.from says who the mail is from, and smtp.host needs it" $acct.smtp.from | quote }}
    {{- end }}
    username: {{ $acct.smtp.username | quote }}
    tls: {{ $acct.smtp.tls }}
    {{- if $acct.existingSecret }}
    password: "${GOSCAPE_ACCOUNT_SMTP_PASSWORD}"
    {{- end }}
  providers:
    discord:
      client_id: {{ $acct.providers.discord.clientId | quote }}
      {{- if $acct.existingSecret }}
      client_secret: "${GOSCAPE_ACCOUNT_DISCORD_CLIENT_SECRET}"
      {{- end }}
  {{- if $acct.existingSecret }}
  admin_token: "${GOSCAPE_ACCOUNT_ADMIN_TOKEN}"
  {{- end }}
  {{- if $acct.staffService.existingSecret }}
  {{- if not $g.internalGrpc.existingSecret }}
  {{- fail "goscape.account.staffService needs goscape.internalGrpc.existingSecret: on the port that it opens, anybody could otherwise try out the passwords of characters" }}
  {{- end }}
  staff_token: "${GOSCAPE_ACCOUNT_STAFF_TOKEN}"
  {{- end }}
{{- end }}
{{- if $web.enabled }}
website:
  enable: true
  http_listen_network: tcp
  http_listen_address: 0.0.0.0
  http_listen_port: {{ $g.ports.websiteHTTP }}
  public_url: {{ required "goscape.website.publicUrl is required when goscape.website.enabled" $web.publicUrl | quote }}
  title: {{ $web.title | quote }}
  {{- if and (not $web.playUrl) .Values.client.enabled .Values.client.publicUrl }}
  play_url: {{ include "goscape.clientUrl" . | quote }}
  {{- else }}
  play_url: {{ $web.playUrl | quote }}
  {{- end }}
  profile: {{ $g.node.profile | quote }}
  news_dir: /etc/goscape-news
  {{- if $acct.enabled }}
  # The portal of this same pod, asked over loopback whose session a visitor
  # has.
  portal:
    url: {{ $acct.publicUrl | quote }}
    internal_url: {{ printf "http://127.0.0.1:%d" (int $g.ports.accountHTTP) | quote }}
  {{- end }}
  {{- with $.Values.gateway.trustedProxies }}
  trusted_proxies:
    {{- toYaml . | nindent 4 }}
  {{- end }}
{{- end }}
{{- if $dev.enabled }}
developer:
  enable: true
  http_listen_network: tcp
  http_listen_address: 0.0.0.0
  http_listen_port: {{ $g.ports.developerHTTP }}
  public_url: {{ required "goscape.developer.publicUrl is required when goscape.developer.enabled" $dev.publicUrl | quote }}
  title: {{ $dev.title | quote }}
  # The portal of this same pod, as for the website.
  portal:
    url: {{ $acct.publicUrl | quote }}
    internal_url: {{ printf "http://127.0.0.1:%d" (int $g.ports.accountHTTP) | quote }}
  {{- if or $dev.apis.hiscores.url $dev.apis.feed.url $dev.apis.playerdata.url }}
  apis:
    {{- range $name := list "hiscores" "feed" "playerdata" }}
    {{- with index $dev.apis $name }}
    {{- if .url }}
    {{ $name }}:
      url: {{ .url | quote }}
      {{- with .approval }}
      approval: {{ . | quote }}
      {{- end }}
      per_minute: {{ int .perMinute }}
    {{- end }}
    {{- end }}
    {{- end }}
  {{- end }}
  {{- with $.Values.gateway.trustedProxies }}
  trusted_proxies:
    {{- toYaml . | nindent 4 }}
  {{- end }}
{{- end }}
{{- with $g.telemetry }}
{{- if .enabled }}
telemetry:
  enabled: true
  otlp:
    endpoint: {{ required "goscape.telemetry.otlp.endpoint is required with goscape.telemetry.enabled: the address of the collector" .otlp.endpoint | quote }}
    insecure: {{ .otlp.insecure }}
    sample_ratio: {{ .otlp.sampleRatio }}
  {{- with .kafka.brokers }}
  kafka:
    brokers:
      {{- toYaml . | nindent 6 }}
  {{- end }}
{{- end }}
{{- end }}
{{- if and $g.packetCapture.enabled (ne $mode "Management") }}
packetcapture:
  enabled: true
  kafka:
    brokers:
      {{- $none := "goscape.packetCapture needs the brokers to send to, in goscape.packetCapture.brokers or goscape.telemetry.kafka.brokers" }}
      {{- required $none ($g.packetCapture.brokers | default $g.telemetry.kafka.brokers | default nil) | toYaml | nindent 6 }}
{{- end }}
world:
  enable: {{ or (eq $mode "SingleBinary") (eq $mode "World") }}
  tcp_listen_network: tcp
  tcp_listen_address: 0.0.0.0
  tcp_listen_port: {{ $g.ports.worldTCP }}
  node_id: {{ include "goscape.nodeId" . }}
  node_members: {{ $g.node.members }}
  node_profile: {{ $g.node.profile | quote }}
  node_debug: {{ $g.node.debug }}
  node_production: {{ $g.node.production }}
  shutdown_save_timeout: {{ $g.shutdownSaveTimeout | quote }}
  cache_path: {{ $g.cachePath | quote }}
{{- if and $g.loginRsaKey.existingSecret (or (eq $mode "SingleBinary") (eq $mode "World")) }}
  rsa_private_key_path: {{ printf "/etc/goscape-login-rsa/%s" $g.loginRsaKey.key | quote }}
{{- end }}
{{- if eq $mode "SingleBinary" }}
  login_server_enabled: true
  login_server_address: {{ printf "127.0.0.1:%d" (int $g.ports.loginGRPC) | quote }}
  friends_server_enabled: true
  friends_server_address: {{ printf "127.0.0.1:%d" (int $g.ports.friendsGRPC) | quote }}
{{- else if eq $mode "World" }}
  login_server_enabled: true
  login_server_address: {{ required "goscape.loginServerAddress is required when deploymentMode=World" $g.loginServerAddress | quote }}
  friends_server_enabled: true
  friends_server_address: {{ required "goscape.friendsServerAddress is required when deploymentMode=World" $g.friendsServerAddress | quote }}
{{- end }}
{{- end -}}

{{/* The ConfigMap with the website's news. There is one even without news, so
     that the first item does not change the pod and restart it. */}}
{{- define "goscape.newsConfigMap" -}}
{{- .Values.goscape.website.existingNewsConfigMap | default (printf "%s-news" (include "goscape.fullname" .)) -}}
{{- end -}}

{{/* goscape.postgresDSN: where the database is, and how goscape logs in to it. The
     password is not in it, since a URL has characters of its own: one with a
     slash in it would name another host. goscape takes it from PGPASSWORD. The
     files are read again for each new connection, so a renewed certificate needs
     no restart. */}}
{{- define "goscape.postgresDSN" -}}
{{- $pg := .Values.goscape.database.postgres -}}
{{- $host := required "goscape.database.postgres.host is required when backend=postgres" $pg.host -}}
{{- if not (or $pg.existingSecret $pg.tls.clientSecret) -}}
{{- fail "goscape.database.postgres.existingSecret or .tls.clientSecret is required when backend=postgres: goscape logs in with a password or a certificate" -}}
{{- end -}}
{{- if and (or $pg.tls.caConfigMap $pg.tls.clientSecret) (has $pg.sslmode (list "disable" "allow" "prefer")) -}}
{{- fail "goscape.database.postgres.tls requires sslmode verify-full (or verify-ca, require): any other goes on without TLS, or without a look at the server's certificate" -}}
{{- end -}}
{{- $user := urlquery $pg.user | replace "+" "%20" -}}
{{- $database := urlquery $pg.database | replace "+" "%20" -}}
{{- printf "postgres://%s@%s:%d/%s?sslmode=%s" $user $host (int $pg.port) $database $pg.sslmode -}}
{{- if $pg.tls.caConfigMap -}}&sslrootcert=/etc/goscape-postgres/ca.crt{{- end -}}
{{- if $pg.tls.clientSecret -}}&sslcert=/etc/goscape-postgres/tls.crt&sslkey=/etc/goscape-postgres/tls.key{{- end -}}
{{- end -}}

{{/* goscape.config — baseConfig with extraConfig deep-merged over it. The server puts
     the secrets into the text before it reads it as YAML, so each is in single
     quotes here, and the expression doubles the one character that means
     something between them. Any password will do then. */}}
{{- define "goscape.config" -}}
{{- $base := include "goscape.baseConfig" . | fromYaml -}}
{{- $extra := deepCopy (.Values.goscape.extraConfig | default dict) -}}
{{- $text := mergeOverwrite $base $extra | toYaml -}}
{{- regexReplaceAll "(?m)(: |- )[$][{](GOSCAPE_[A-Z0-9_]+)[}]$" $text "${1}'$${${2}//'/''}'" -}}
{{- end -}}

{{/* goscape.podTemplate — the pod template body (metadata + spec) shared by all workloads.
     Call with (dict "ctx" $ "workload" $w). */}}
{{/* goscape.upProbe: how to ask whether the process is up */}}
{{- define "goscape.upProbe" -}}
{{- if .Values.admin.enabled -}}
httpGet:
  path: /healthz
  port: admin
{{- else -}}
tcpSocket:
  port: {{ ternary "login-grpc" "world-tcp" (eq .Values.deploymentMode "Management") }}
{{- end -}}
{{- end -}}

{{/* goscape.memoryLimit: nine tenths of the container's memory limit, for GOMEMLIMIT.
Go lets the heap double before it cleans up, and does not know the limit, so that the
kernel would end a world that still had plenty to clean up (call with dict "ctx" .
"workload" <map>). Empty without a limit, and when extraEnv sets the variable. Also for a
world with less than 1Gi: what it always holds counts as 0.7Gi, although the kernel has
given it less, and close to that Go would do nothing but clean up. */}}
{{- define "goscape.memoryLimit" -}}
{{- $set := false -}}
{{- range .workload.extraEnv }}{{ if eq .name "GOMEMLIMIT" }}{{ $set = true }}{{ end }}{{ end -}}
{{- $limit := dig "limits" "memory" "" .workload.resources | toString -}}
{{- $least := ternary 0 1073741824 (eq .ctx.Values.deploymentMode "Management") | float64 -}}
{{- $units := dict "" 1 "k" 1e3 "M" 1e6 "G" 1e9 "T" 1e12 "Ki" 1024 "Mi" 1048576 "Gi" 1073741824 "Ti" 1099511627776 -}}
{{- $unit := regexFind "[A-Za-z]*$" $limit -}}
{{- if and $limit (not $set) (hasKey $units $unit) -}}
{{- $bytes := mulf (trimSuffix $unit $limit | float64) (get $units $unit) -}}
{{- if ge $bytes $least -}}
{{- printf "%dMiB" (divf (mulf $bytes 0.9) 1048576 | floor | int64) -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/* goscape.secretVersions: which version of each Secret the release reads at its start
it has now. A change of one then restarts the pod at the next `helm upgrade`, as a
change of a value does. It is the version and not a hash of what is in it, which would
tell something about a short password to whoever may read pods. Empty where Helm does
not ask the cluster (helm template), and for Secrets that are not there yet. The
database's certificate is left out: goscape reads that one again by itself. */}}
{{- define "goscape.secretVersions" -}}
{{- $g := .Values.goscape -}}
{{- $w := index .Values (dict "SingleBinary" "singleBinary" "Management" "management" "World" "world" | dig .Values.deploymentMode "") -}}
{{- $names := list $g.internalGrpc.existingSecret -}}
{{- if ne .Values.deploymentMode "Management" }}{{- $names = append $names $g.loginRsaKey.existingSecret }}{{- end -}}
{{- if ne .Values.deploymentMode "World" -}}
{{- if eq $g.database.backend "postgres" }}{{- $names = append $names $g.database.postgres.existingSecret }}{{- end -}}
{{- if $g.account.enabled -}}
{{- $names = concat $names (list $g.account.existingSecret $g.account.staffService.existingSecret $g.account.oidc.existingSecret) -}}
{{- end -}}
{{- end -}}
{{- range $w.extraEnv }}{{- $names = append $names (dig "valueFrom" "secretKeyRef" "name" "" .) }}{{- end -}}
{{- range $names | compact | uniq | sortAlpha -}}
{{- with lookup "v1" "Secret" $.Release.Namespace . }}{{ .metadata.name }}={{ .metadata.resourceVersion }} {{ end -}}
{{- end -}}
{{- end -}}

{{- define "goscape.podTemplate" -}}
{{- $ctx := .ctx -}}
{{- $w := .workload -}}
{{- $mode := $ctx.Values.deploymentMode -}}
{{- $g := $ctx.Values.goscape -}}
{{- $pgActive := and (eq $g.database.backend "postgres") (or (eq $mode "SingleBinary") (eq $mode "Management")) -}}
{{- $pgPassword := and $pgActive $g.database.postgres.existingSecret -}}
{{- $pgFiles := and $pgActive (or $g.database.postgres.tls.caConfigMap $g.database.postgres.tls.clientSecret) -}}
{{- $acct := $g.account -}}
{{- $acctActive := and $acct.enabled (or (eq $mode "SingleBinary") (eq $mode "Management")) -}}
{{- $acctSecret := and $acctActive $acct.existingSecret -}}
{{- $staffSecret := and $acctActive $acct.staffService.existingSecret -}}
{{- $internalSecret := $g.internalGrpc.existingSecret -}}
{{- $oidcActive := and $acctActive $acct.oidc.clients -}}
{{- $oidcSecret := "" -}}
{{- if $oidcActive -}}
{{- $oidcSecret = required "goscape.account.oidc.existingSecret is required with goscape.account.oidc.clients: it holds the key that signs logins and the clients' secrets" $acct.oidc.existingSecret -}}
{{- end -}}
metadata:
  annotations:
    checksum/config: {{ include "goscape.config" $ctx | sha256sum }}
    {{- with include "goscape.secretVersions" $ctx }}
    checksum/secrets: {{ . | sha256sum }}
    {{- end }}
    {{- with $w.podAnnotations }}
    {{- toYaml . | nindent 4 }}
    {{- end }}
  labels:
    {{- include "goscape.selectorLabels" $ctx | nindent 4 }}
    {{- with $w.podLabels }}
    {{- toYaml . | nindent 4 }}
    {{- end }}
spec:
  serviceAccountName: {{ include "goscape.serviceAccountName" $ctx }}
  # Also set at pod level, not just on the ServiceAccount: with
  # serviceAccount.create=false the chart does not own the SA object, so the
  # pod-level field is the only thing that keeps the token unmounted.
  automountServiceAccountToken: {{ $ctx.Values.serviceAccount.automountServiceAccountToken }}
  {{- with $ctx.Values.image.pullSecrets }}
  imagePullSecrets:
    {{- toYaml . | nindent 4 }}
  {{- end }}
  {{- with $w.podSecurityContext }}
  securityContext:
    {{- toYaml . | nindent 4 }}
  {{- end }}
  terminationGracePeriodSeconds: {{ include "goscape.gracePeriod" $ctx }}
  containers:
    - name: goscape
      image: {{ include "goscape.image" $ctx }}
      imagePullPolicy: {{ $ctx.Values.image.pullPolicy }}
      args:
        - "--config.file=/etc/goscape/config.yaml"
        - "--config.expand-env=true"
        {{- with $w.extraArgs }}
        {{- toYaml . | nindent 8 }}
        {{- end }}
      {{- $memory := include "goscape.memoryLimit" . }}
      {{- if or $pgPassword $acctSecret $staffSecret $internalSecret $memory $w.extraEnv }}
      env:
        {{- with $memory }}
        - name: GOMEMLIMIT
          value: {{ . | quote }}
        {{- end }}
        {{- if $internalSecret }}
        {{- /* Not optional: a missing key must stop the pod, never start it
               with the check silently off. */}}
        - name: GOSCAPE_INTERNAL_GRPC_TOKEN
          valueFrom:
            secretKeyRef:
              name: {{ $internalSecret }}
              key: {{ $g.internalGrpc.secretKey }}
        {{- end }}
        {{- if $pgPassword }}
        - name: PGPASSWORD
          valueFrom:
            secretKeyRef:
              name: {{ $g.database.postgres.existingSecret }}
              key: {{ $g.database.postgres.secretKey }}
        {{- end }}
        {{- if $acctSecret }}
        {{- /* optional: true is what lets one Secret carry only the keys this
               deployment actually uses — an absent key leaves the variable
               unset, config expansion turns it into the empty string, and
               empty is already each field's "feature off" value. */}}
        - name: GOSCAPE_ACCOUNT_ADMIN_TOKEN
          valueFrom:
            secretKeyRef:
              name: {{ $acct.existingSecret }}
              key: admin-token
              optional: true
        - name: GOSCAPE_ACCOUNT_SMTP_PASSWORD
          valueFrom:
            secretKeyRef:
              name: {{ $acct.existingSecret }}
              key: smtp-password
              optional: true
        - name: GOSCAPE_ACCOUNT_DISCORD_CLIENT_SECRET
          valueFrom:
            secretKeyRef:
              name: {{ $acct.existingSecret }}
              key: discord-client-secret
              optional: true
        - name: GOSCAPE_ACCOUNT_TWO_FACTOR_ENCRYPTION_KEY
          valueFrom:
            secretKeyRef:
              name: {{ $acct.existingSecret }}
              key: two-factor-encryption-key
              optional: true
        {{- end }}
        {{- if $staffSecret }}
        - name: GOSCAPE_ACCOUNT_STAFF_TOKEN
          valueFrom:
            secretKeyRef:
              name: {{ $staffSecret }}
              key: {{ $acct.staffService.secretKey }}
        {{- end }}
        {{- if $oidcActive }}
        {{- /* Not optional: a client without its secret is a mistake, and the
               portal would refuse to start over it anyway. */}}
        {{- range $i, $c := $acct.oidc.clients }}
        {{- if not $c.public }}
        - name: GOSCAPE_ACCOUNT_OIDC_CLIENT_{{ $i }}
          valueFrom:
            secretKeyRef:
              name: {{ $oidcSecret }}
              key: client-{{ $c.id }}
        {{- end }}
        {{- end }}
        {{- end }}
        {{- with $w.extraEnv }}
        {{- toYaml . | nindent 8 }}
        {{- end }}
      {{- end }}
      ports:
        {{- if or (eq $mode "SingleBinary") (eq $mode "World") }}
        - name: ondemand-http
          containerPort: {{ $ctx.Values.goscape.ports.ondemandHTTP }}
        - name: world-tcp
          containerPort: {{ $ctx.Values.goscape.ports.worldTCP }}
        {{- end }}
        {{- if or (eq $mode "SingleBinary") (eq $mode "Management") }}
        - name: login-grpc
          containerPort: {{ $ctx.Values.goscape.ports.loginGRPC }}
        - name: friends-grpc
          containerPort: {{ $ctx.Values.goscape.ports.friendsGRPC }}
        - name: hiscore-http
          containerPort: {{ $ctx.Values.goscape.ports.hiscoreHTTP }}
        {{- end }}
        {{- if $acctActive }}
        - name: account-http
          containerPort: {{ $ctx.Values.goscape.ports.accountHTTP }}
        - name: account-grpc
          containerPort: {{ $ctx.Values.goscape.ports.accountGRPC }}
        {{- end }}
        {{- if $g.website.enabled }}
        - name: website-http
          containerPort: {{ $ctx.Values.goscape.ports.websiteHTTP }}
        {{- end }}
        {{- if $g.developer.enabled }}
        - name: developer-http
          containerPort: {{ $ctx.Values.goscape.ports.developerHTTP }}
        {{- end }}
        {{- if $g.feed.enabled }}
        - name: feed-http
          containerPort: {{ $ctx.Values.goscape.ports.feedHTTP }}
        {{- end }}
        {{- if $g.playerdata.enabled }}
        - name: playerdata-http
          containerPort: {{ $ctx.Values.goscape.ports.playerdataHTTP }}
        {{- end }}
        {{- if $ctx.Values.admin.enabled }}
        {{- /* Every mode gets this one: the admin listener is owned by the
               process root, not by a module, so it exists even in Management
               where no module serves HTTP. Deliberately absent from the
               Services and the routes — /readyz names the modules and their
               states. */}}
        - name: admin
          containerPort: {{ $ctx.Values.admin.port }}
        {{- end }}
      startupProbe:
        {{- include "goscape.upProbe" $ctx | nindent 8 }}
        periodSeconds: {{ $w.startupProbe.periodSeconds }}
        failureThreshold: {{ $w.startupProbe.failureThreshold }}
      readinessProbe:
        {{- if $ctx.Values.admin.enabled }}
        {{- /* /readyz is the whole-process verdict: no shutdown in progress,
               every module Running, and the world's tick loop still moving. */}}
        httpGet:
          path: /readyz
          port: admin
        {{- else if eq $mode "Management" }}
        {{- /* Management runs login-grpc/friends-grpc/hiscore-http — no
               ondemand HTTP port exists to httpGet /healthz against (the
               hiscore listener serves the API only, not /healthz), so this
               deployment keeps the coarser tcpSocket check (arch-29.6). */}}
        tcpSocket:
          port: login-grpc
        {{- else }}
        {{- /* SingleBinary and World both always run ondemand alongside
               world (see the ports block above), so /healthz's tick-
               liveness check is available and replaces the old tcpSocket
               probe, which only proved the TCP listener was up — not
               that the tick loop was still moving (arch-29.6). */}}
        httpGet:
          path: /healthz
          port: ondemand-http
        {{- end }}
        periodSeconds: {{ $w.readinessProbe.periodSeconds }}
        failureThreshold: {{ $w.readinessProbe.failureThreshold }}
      {{- if $w.livenessProbe.enabled }}
      livenessProbe:
        {{- if $ctx.Values.admin.enabled }}
        {{- /* /healthz checks nothing by design, so liveness keeps meaning
               "the process is up" — a pod whose tick loop has stalled or whose
               cold cache is still loading is removed from endpoints by the
               readiness probe above and must NOT be restart-looped. */}}
        {{- end }}
        {{- include "goscape.upProbe" $ctx | nindent 8 }}
        periodSeconds: {{ $w.livenessProbe.periodSeconds }}
        failureThreshold: {{ $w.livenessProbe.failureThreshold }}
      {{- end }}
      {{- with $w.containerSecurityContext }}
      securityContext:
        {{- toYaml . | nindent 8 }}
      {{- end }}
      {{- with $w.resources }}
      resources:
        {{- toYaml . | nindent 8 }}
      {{- end }}
      volumeMounts:
        - name: config
          mountPath: /etc/goscape
        - name: tmp
          mountPath: /tmp
        {{- if $g.website.enabled }}
        {{- /* The directory, not single files (subPath): that is what lets a
               changed ConfigMap reach a running pod. */}}
        - name: news
          mountPath: /etc/goscape-news
          readOnly: true
        {{- end }}
        {{- if and $ctx.Values.goscape.loginRsaKey.existingSecret (or (eq $mode "SingleBinary") (eq $mode "World")) }}
        - name: login-rsa
          mountPath: /etc/goscape-login-rsa
          readOnly: true
        {{- end }}
        {{- if $oidcActive }}
        - name: oidc
          mountPath: /etc/goscape-oidc
          readOnly: true
        {{- end }}
        {{- if $pgFiles }}
        - name: postgres
          mountPath: /etc/goscape-postgres
          readOnly: true
        {{- end }}
        {{- if or (eq $mode "SingleBinary") (eq $mode "Management") }}
        - name: data
          mountPath: {{ $ctx.Values.goscape.dataPath }}
        {{- end }}
        {{- with $w.extraVolumeMounts }}
        {{- toYaml . | nindent 8 }}
        {{- end }}
  {{- with $w.nodeSelector }}
  nodeSelector:
    {{- toYaml . | nindent 4 }}
  {{- end }}
  {{- with $w.tolerations }}
  tolerations:
    {{- toYaml . | nindent 4 }}
  {{- end }}
  {{- with $w.affinity }}
  affinity:
    {{- toYaml . | nindent 4 }}
  {{- end }}
  {{- with $w.topologySpreadConstraints }}
  topologySpreadConstraints:
    {{- toYaml . | nindent 4 }}
  {{- end }}
  {{- with $w.priorityClassName }}
  priorityClassName: {{ . | quote }}
  {{- end }}
  volumes:
    - name: config
      configMap:
        name: {{ include "goscape.fullname" $ctx }}
    - name: tmp
      emptyDir: {}
    {{- if $g.website.enabled }}
    - name: news
      configMap:
        name: {{ include "goscape.newsConfigMap" $ctx }}
    {{- end }}
    {{- if and $ctx.Values.goscape.loginRsaKey.existingSecret (or (eq $mode "SingleBinary") (eq $mode "World")) }}
    - name: login-rsa
      secret:
        secretName: {{ $ctx.Values.goscape.loginRsaKey.existingSecret | quote }}
    {{- end }}
    {{- if $oidcActive }}
    - name: oidc
      secret:
        secretName: {{ $oidcSecret | quote }}
        items:
          {{- range $acct.oidc.signingKeys }}
          - key: {{ . | quote }}
            path: {{ . | quote }}
          {{- end }}
    {{- end }}
    {{- if $pgFiles }}
    - name: postgres
      projected:
        # Readable to the group, which is that of the process (fsGroup).
        defaultMode: 0440
        sources:
          {{- with $g.database.postgres.tls.caConfigMap }}
          - configMap:
              name: {{ . | quote }}
              items:
                - key: ca.crt
                  path: ca.crt
          {{- end }}
          {{- with $g.database.postgres.tls.clientSecret }}
          - secret:
              name: {{ . | quote }}
              items:
                - key: tls.crt
                  path: tls.crt
                - key: tls.key
                  path: tls.key
          {{- end }}
    {{- end }}
    {{- if or (eq $mode "SingleBinary") (eq $mode "Management") }}
    {{- if not $ctx.Values.persistence.enabled }}
    - name: data
      emptyDir: {}
    {{- else if $ctx.Values.persistence.existingClaim }}
    - name: data
      persistentVolumeClaim:
        claimName: {{ $ctx.Values.persistence.existingClaim | quote }}
    {{- end }}
    {{- end }}
    {{- with $w.extraVolumes }}
    {{- toYaml . | nindent 4 }}
    {{- end }}
{{- end -}}
