# The goscape charts. `make` needs no cluster: the chart is only rendered.
#
#   make            lint the chart and render it every way we promise
#   make test-images  every published server accepts the config the chart writes
#   make test-install install it in a cluster made for the purpose, and deleted again

SHELL := /usr/bin/env bash -o pipefail
CHART := charts/goscape

.DEFAULT_GOAL := all
.PHONY: all help lint lint-scripts test test-schema test-refused snapshots test-snapshots test-kubernetes test-admin-pprof test-production test-networkpolicy test-internal-grpc test-account test-website test-developer test-routes test-feed test-playerdata test-client test-postgres test-memory test-stopping test-images test-install check-version check-workflows

all: lint test check-workflows

help: ## Display this help
	@awk 'BEGIN {FS = ":.*##"} /^[a-zA-Z_-]+:.*?##/ { printf "  \033[36m%-25s\033[0m %s\n", $$1, $$2 }' $(MAKEFILE_LIST)

lint: ## lint the helm chart against each example values file
	helm lint $(CHART) -f $(CHART)/single-binary-values.yaml
	helm lint $(CHART) -f $(CHART)/management-values.yaml
	helm lint $(CHART) -f $(CHART)/world-values.yaml \
		--set goscape.loginServerAddress=mgmt:2004 \
		--set goscape.friendsServerAddress=mgmt:2005
	helm lint $(CHART) -f $(CHART)/management-values.yaml \
		--set goscape.account.enabled=true \
		--set goscape.account.publicUrl=https://portal.example.test \
		--set goscape.account.existingSecret=goscape-account

lint-scripts: ## look for mistakes in the shell scripts (needs shellcheck)
	shellcheck -x tests/*.sh

test: test-schema test-refused test-snapshots ## render the chart for each example values file (cluster-free smoke)
	helm template goscape-test $(CHART) -f $(CHART)/single-binary-values.yaml >/dev/null
	helm template goscape-test $(CHART) -f $(CHART)/management-values.yaml >/dev/null
	helm template goscape-test $(CHART) -f $(CHART)/world-values.yaml \
		--set goscape.loginServerAddress=mgmt:2004 \
		--set goscape.friendsServerAddress=mgmt:2005 >/dev/null
	$(MAKE) test-account
	$(MAKE) test-networkpolicy
	$(MAKE) test-internal-grpc
	$(MAKE) test-admin-pprof
	$(MAKE) test-production
	$(MAKE) test-website
	$(MAKE) test-developer
	$(MAKE) test-routes
	$(MAKE) test-client
	$(MAKE) test-postgres
	$(MAKE) test-feed
	$(MAKE) test-playerdata
	$(MAKE) test-stopping
	$(MAKE) test-memory

# values.schema.json is what turns a mistyped value into an error. It does so only
# for what it knows, and a new value is easily left out of it.
test-schema: ## the schema and values.yaml have the same values, and the schema takes no others
	@python3 tests/schema.py $(CHART)

test-refused: ## values that cannot work are refused, each with the right reason
	@tests/refused.sh

test-snapshots: ## the chart writes what it wrote, for a dozen sets of values (tests/values)
	@tests/snapshots.sh

snapshots: ## write tests/snapshots anew, after a change that is meant
	@tests/snapshots.sh --update

# Helm does not know what Kubernetes takes. Needs Go and the network, where the schemas
# of Kubernetes and of the Gateway API are.
KUBECONFORM     ?= go run github.com/yannh/kubeconform/cmd/kubeconform@v0.8.0
GATEWAY_SCHEMAS := https://raw.githubusercontent.com/datreeio/CRDs-catalog/30883252474b5f2f5eba6a187d7bdc40da0678da
KUBERNETES      ?= 1.27.0 1.35.0
test-kubernetes: ## what the chart writes is what Kubernetes takes, in the oldest and the newest version
	@set -e; for v in $(KUBERNETES); do echo "Kubernetes $$v"; $(KUBECONFORM) -strict -summary -kubernetes-version $$v \
		-schema-location default -schema-location '$(GATEWAY_SCHEMAS)/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json' \
		tests/snapshots; done

# The profiler shows what the process holds in memory, so it is opt-in: a
# default render must not turn it on, the value must reach the config when it
# is set, and it must not be accepted with the admin listener off (the server
# would refuse to start).
test-admin-pprof: ## the profiler is off unless asked for, in every deployment mode
	@set -e; \
	for mode in single-binary management world; do \
		case $$mode in \
		world) addr="--set goscape.loginServerAddress=mgmt:2004 --set goscape.friendsServerAddress=mgmt:2005";; \
		*) addr="";; \
		esac; \
		echo "  $$mode: default render has no pprof"; \
		if helm template goscape-test $(CHART) -f $(CHART)/$$mode-values.yaml $$addr \
			| tests/has.sh -q 'pprof'; then \
			echo "    FAIL: $$mode default render mentions pprof"; \
			exit 1; \
		fi; \
		echo "  $$mode: admin.pprof=true reaches the config"; \
		helm template goscape-test $(CHART) -f $(CHART)/$$mode-values.yaml \
			$$addr --set admin.pprof=true | grep -A2 '^ *admin:$$' | tests/has.sh -q '^ *pprof: true$$'; \
		echo "  $$mode: admin.pprof=true with the listener off is refused"; \
		if helm template goscape-test $(CHART) -f $(CHART)/$$mode-values.yaml \
			$$addr --set admin.pprof=true --set admin.enabled=false >/dev/null 2>&1; then \
			echo "    FAIL: $$mode renders with pprof on and the admin listener off"; \
			exit 1; \
		fi; \
	done

# With production mode off every player who logs in is a developer, and off is
# the engine's own default: a chart that forgets to say so hands that to
# whoever can reach the world.
test-production: ## production mode is on unless switched off, wherever a world runs
	@set -e; \
	for mode in single-binary world; do \
		case $$mode in \
		world) addr="--set goscape.loginServerAddress=mgmt:2004 --set goscape.friendsServerAddress=mgmt:2005";; \
		*) addr="";; \
		esac; \
		echo "  $$mode: default render runs in production mode"; \
		helm template goscape-test $(CHART) -f $(CHART)/$$mode-values.yaml $$addr \
			| grep -A12 '^ *world:$$' | tests/has.sh -q '^ *node_production: true$$'; \
		echo "  $$mode: goscape.node.production=false reaches the config"; \
		helm template goscape-test $(CHART) -f $(CHART)/$$mode-values.yaml \
			$$addr --set goscape.node.production=false | grep -A12 '^ *world:$$' | tests/has.sh -q '^ *node_production: false$$'; \
	done

# The probes hit the admin container port, which the NetworkPolicy deliberately
# leaves closed: kubelet probes come from the node the pod runs on, and
# Kubernetes documents that "traffic to and from the node where a Pod is
# running is always allowed, regardless of the IP address of the Pod or the
# node" — so a rule would buy nothing and would expose /readyz, which names
# this pod's modules and their states, to every other pod. Pinned here so the
# port cannot drift into the policy unnoticed, and so the probes cannot quietly
# move off it.
test-networkpolicy: ADMIN_PORT := 8083
test-networkpolicy: ## the admin port stays out of the NetworkPolicy in every deployment mode
	@set -e; \
	for mode in single-binary management world; do \
		case $$mode in \
		world) addr="--set goscape.loginServerAddress=mgmt:2004 --set goscape.friendsServerAddress=mgmt:2005";; \
		*) addr="";; \
		esac; \
		echo "  $$mode: no admin-port ingress rule"; \
		np=$$(helm template goscape-test $(CHART) -f $(CHART)/$$mode-values.yaml \
			$$addr --set networkPolicy.enabled=true -s templates/networkpolicy.yaml); \
		echo "$$np" | tests/has.sh -q 'kind: NetworkPolicy'; \
		if echo "$$np" | tests/has.sh -q 'port: $(ADMIN_PORT)'; then \
			echo "    FAIL: $$mode NetworkPolicy has an ingress rule for admin port $(ADMIN_PORT)"; \
			exit 1; \
		fi; \
		echo "  $$mode: workload still probes the admin port"; \
		wl=$$(helm template goscape-test $(CHART) -f $(CHART)/$$mode-values.yaml \
			$$addr --set networkPolicy.enabled=true); \
		echo "$$wl" | tests/has.sh -q 'containerPort: $(ADMIN_PORT)'; \
		echo "$$wl" | grep -A1 'path: /readyz' | tests/has.sh -q 'port: admin'; \
		echo "$$wl" | grep -A1 'path: /healthz' | tests/has.sh -q 'port: admin'; \
	done

# The shared secret between the services (internal_grpc.token) only works when
# every pod of every release gets it: a mode that rendered the config key
# without the environment variable would boot with an empty token and the check
# off, and one that rendered neither would be locked out by the others.
test-internal-grpc: ## the shared secret reaches the config and the environment in every deployment mode
	@set -e; \
	for mode in single-binary management world; do \
		case $$mode in \
		world) addr="--set goscape.loginServerAddress=mgmt:2004 --set goscape.friendsServerAddress=mgmt:2005";; \
		*) addr="";; \
		esac; \
		echo "  $$mode: token in the config and in the environment"; \
		out=$$(helm template goscape-test $(CHART) -f $(CHART)/$$mode-values.yaml \
			$$addr --set goscape.internalGrpc.existingSecret=goscape-internal); \
		echo "$$out" | grep -A1 '^ *internal_grpc:$$' | tests/has.sh -qF "token: '\$${GOSCAPE_INTERNAL_GRPC_TOKEN//'/''}'"; \
		echo "$$out" | grep -A3 'name: GOSCAPE_INTERNAL_GRPC_TOKEN' | tests/has.sh -q 'name: goscape-internal'; \
		if echo "$$out" | grep -A5 'name: GOSCAPE_INTERNAL_GRPC_TOKEN' | tests/has.sh -q 'optional: true'; then \
			echo "    FAIL: $$mode marks the token optional, so a missing key would start the pod unprotected"; \
			exit 1; \
		fi; \
		echo "  $$mode: default render has neither"; \
		if helm template goscape-test $(CHART) -f $(CHART)/$$mode-values.yaml $$addr \
			| tests/has.sh -qi 'internal_grpc'; then \
			echo "    FAIL: $$mode default render mentions internal_grpc"; \
			exit 1; \
		fi; \
	done

# The account module is opt-in and has guard rails the other modules do not
# (a required public_url, a database it can only reach in the stateful modes,
# and a game-login switch that must not be set without it), so each branch is
# rendered here rather than left to a reviewer's eye.
test-account: ACCOUNT_ON := --set goscape.account.enabled=true \
		--set goscape.account.publicUrl=https://portal.example.test \
		--set goscape.account.existingSecret=goscape-account
test-account: ## render the account-enabled chart variants, including the guard rails
	@set -e; \
	echo "  portal on SingleBinary"; \
	helm template goscape-test $(CHART) -f $(CHART)/single-binary-values.yaml \
		$(ACCOUNT_ON) | tests/has.sh -q 'public_url: https://portal.example.test'; \
	echo "  portal reaches the pod's own friends service, to log characters out"; \
	helm template goscape-test $(CHART) -f $(CHART)/single-binary-values.yaml \
		$(ACCOUNT_ON) | grep -A1 'friends_server_addresses:' | tests/has.sh -q '127.0.0.1:'; \
	echo "  portal on Management, with portal-password game login"; \
	helm template goscape-test $(CHART) -f $(CHART)/management-values.yaml \
		$(ACCOUNT_ON) --set goscape.account.gameLogin=true | tests/has.sh -q 'auth_mode: account'; \
	echo "  OpenID Connect clients, their secrets by reference and the signing key as a file"; \
	OIDC="--set goscape.account.oidc.clients[0].id=forum --set goscape.account.oidc.clients[0].name=Forum \
		--set goscape.account.oidc.clients[0].redirectUris[0]=https://forum.example.test/cb"; \
	out=$$(helm template goscape-test $(CHART) -f $(CHART)/single-binary-values.yaml \
		$(ACCOUNT_ON) $$OIDC --set goscape.account.oidc.existingSecret=goscape-oidc); \
	for want in "secret: '\$${GOSCAPE_ACCOUNT_OIDC_CLIENT_0//'/''}'" '/etc/goscape-oidc/signing-key.pem' 'key: client-forum' 'secretName: "goscape-oidc"'; do \
		echo "$$out" | tests/has.sh -qF "$$want" || { echo "    FAIL: no $$want"; exit 1; }; \
	done; \
	echo "  guard: OpenID Connect needs its Secret"; \
	if helm template goscape-test $(CHART) -f $(CHART)/single-binary-values.yaml \
		$(ACCOUNT_ON) $$OIDC >/dev/null 2>&1; then \
		echo "    FAIL: clients rendered without goscape.account.oidc.existingSecret"; \
		exit 1; \
	fi; \
	echo "  staff software: its key, the port on the Service and in the NetworkPolicy"; \
	STAFF="--set goscape.account.staffService.existingSecret=goscape-staff --set networkPolicy.enabled=true"; \
	out=$$(helm template goscape-test $(CHART) -f $(CHART)/single-binary-values.yaml \
		$(ACCOUNT_ON) $$STAFF --set goscape.internalGrpc.existingSecret=goscape-internal); \
	for want in "staff_token: '\$${GOSCAPE_ACCOUNT_STAFF_TOKEN//'/''}'" 'name: goscape-staff' 'targetPort: account-grpc' '- podSelector: {}' '- port: 2006'; do \
		echo "$$out" | tests/has.sh -qF -- "$$want" || { echo "    FAIL: no $$want"; exit 1; }; \
	done; \
	if helm template goscape-test $(CHART) -f $(CHART)/single-binary-values.yaml \
		$(ACCOUNT_ON) --set networkPolicy.enabled=true | tests/has.sh -qE 'targetPort: account-grpc|^ +(- )?port: 2006'; then \
		echo "    FAIL: the portal's gRPC port can be reached without staff software"; exit 1; \
	fi; \
	echo "  guard: it needs goscape.internalGrpc, or passwords could be tried out on that port"; \
	if helm template goscape-test $(CHART) -f $(CHART)/single-binary-values.yaml \
		$(ACCOUNT_ON) $$STAFF >/dev/null 2>&1; then \
		echo "    FAIL: the service for staff software rendered without goscape.internalGrpc"; exit 1; \
	fi; \
	echo "  default render still has no account block"; \
	if helm template goscape-test $(CHART) -f $(CHART)/single-binary-values.yaml \
		| tests/has.sh -qE '^ +account:$$'; then \
		echo "    FAIL: the default render carries an account: config block"; \
		exit 1; \
	fi; \
	echo "  guard: World mode cannot run the portal"; \
	if helm template goscape-test $(CHART) -f $(CHART)/world-values.yaml \
		--set goscape.loginServerAddress=mgmt:2004 --set goscape.friendsServerAddress=mgmt:2005 \
		$(ACCOUNT_ON) >/dev/null 2>&1; then \
		echo "    FAIL: World mode rendered with goscape.account.enabled=true"; \
		exit 1; \
	fi; \
	echo "  guard: public_url is required"; \
	if helm template goscape-test $(CHART) -f $(CHART)/single-binary-values.yaml \
		--set goscape.account.enabled=true >/dev/null 2>&1; then \
		echo "    FAIL: the portal rendered without goscape.account.publicUrl"; \
		exit 1; \
	fi; \
	echo "  guard: gameLogin needs the portal"; \
	if helm template goscape-test $(CHART) -f $(CHART)/single-binary-values.yaml \
		--set goscape.account.gameLogin=true >/dev/null 2>&1; then \
		echo "    FAIL: goscape.account.gameLogin rendered without the portal enabled"; \
		exit 1; \
	fi

# The website shares the portal's login through two settings of the portal's
# that nobody misses until people complain they are always logged out, so the
# chart sets one and insists on the other. The news must stay out of the pod
# template: an item that restarts the pod logs every player out.
test-website: WEBSITE_ON := --set goscape.website.enabled=true \
		--set goscape.website.publicUrl=https://www.example.test
test-website: PORTAL_ON := --set goscape.account.enabled=true \
		--set goscape.account.publicUrl=https://account.example.test \
		--set goscape.account.cookieDomain=example.test
test-website: ## render the website variants, including the guard rails
	@set -e; \
	T="helm template goscape-test $(CHART) -f $(CHART)/single-binary-values.yaml"; \
	echo "  website alone"; \
	$$T $(WEBSITE_ON) | tests/has.sh -q 'public_url: https://www.example.test'; \
	echo "  with the portal: it sends people back, and the cookie covers both"; \
	$$T $(WEBSITE_ON) $(PORTAL_ON) | grep -A1 'origins:' | tests/has.sh -q 'https://www.example.test'; \
	$$T $(WEBSITE_ON) $(PORTAL_ON) | tests/has.sh -q 'cookie_domain: example.test'; \
	$$T $(WEBSITE_ON) $(PORTAL_ON) | tests/has.sh -q 'internal_url: http://127.0.0.1:8081'; \
	echo "  on Management, with a route and a NetworkPolicy rule"; \
	helm template goscape-test $(CHART) -f $(CHART)/management-values.yaml \
		$(WEBSITE_ON) --set networkPolicy.enabled=true \
		--set gateway.parentRefs[0].name=public --set gateway.routes.website.enabled=true \
		| grep -c '^ *\(- port\|number\|port\|containerPort\): 8084$$' | tests/has.sh -qx 4; \
	echo "  news are mounted, and a new item does not restart the pod"; \
	one="$$($$T $(WEBSITE_ON) -s templates/statefulset.yaml)"; \
	two="$$($$T $(WEBSITE_ON) --set 'goscape.website.news.2026-12-27-a\.md=# A' -s templates/statefulset.yaml)"; \
	echo "$$one" | tests/has.sh -q 'mountPath: /etc/goscape-news'; \
	[ "$$one" = "$$two" ] || { echo "    FAIL: a news item changes the pod template"; exit 1; }; \
	$$T $(WEBSITE_ON) --set 'goscape.website.news.2026-12-27-a\.md=# A' -s templates/configmap.yaml | tests/has.sh -q '2026-12-27-a.md: .# A'; \
	echo "  default render has no website"; \
	if $$T | tests/has.sh -q 'website'; then echo "    FAIL: the default render mentions the website"; exit 1; fi; \
	echo "  guards: public URL, cookie domain, World mode"; \
	if $$T --set goscape.website.enabled=true >/dev/null 2>&1; then echo "    FAIL: no publicUrl"; exit 1; fi; \
	if $$T $(WEBSITE_ON) $(PORTAL_ON) --set goscape.account.cookieDomain= >/dev/null 2>&1; then echo "    FAIL: no cookieDomain"; exit 1; fi; \
	if helm template goscape-test $(CHART) -f $(CHART)/world-values.yaml \
		--set goscape.loginServerAddress=mgmt:2004 --set goscape.friendsServerAddress=mgmt:2005 \
		$(WEBSITE_ON) >/dev/null 2>&1; then echo "    FAIL: World mode"; exit 1; fi

# The developer portal is no use without the account portal's login, so the
# chart insists on everything that takes.
test-developer: DEVELOPER_ON := --set goscape.developer.enabled=true \
		--set goscape.developer.publicUrl=https://developers.example.test
test-developer: PORTAL_ON := --set goscape.account.enabled=true \
		--set goscape.account.publicUrl=https://account.example.test \
		--set goscape.account.cookieDomain=example.test
test-developer: ## render the developer portal variants, including the guard rails
	@set -e; \
	T="helm template goscape-test $(CHART) -f $(CHART)/single-binary-values.yaml"; \
	echo "  alone beside the portal, and with the website: both are named to it"; \
	$$T $(DEVELOPER_ON) $(PORTAL_ON) | grep -A1 'origins:' | tests/has.sh -q 'https://developers.example.test'; \
	$$T $(DEVELOPER_ON) $(PORTAL_ON) | tests/has.sh -q 'cookie_domain: example.test'; \
	$$T $(DEVELOPER_ON) $(PORTAL_ON) | tests/has.sh -q 'public_url: https://developers.example.test'; \
	$$T $(DEVELOPER_ON) $(PORTAL_ON) --set goscape.website.enabled=true --set goscape.website.publicUrl=https://www.example.test \
		| grep -A2 'origins:' | grep -c 'https://\(www\|developers\).example.test' | tests/has.sh -qx 2; \
	echo "  the hiscores API is offered when its address is given, and not otherwise"; \
	$$T $(DEVELOPER_ON) $(PORTAL_ON) --set goscape.developer.apis.hiscores.url=https://api.example.test \
		| grep -A4 ' apis:' | grep -c 'url: https://api.example.test\|approval: automatic\|per_minute: 600' | tests/has.sh -qx 3; \
	if $$T $(DEVELOPER_ON) $(PORTAL_ON) | tests/has.sh -q ' apis:'; then echo "    FAIL: an API without an address"; exit 1; fi; \
	echo "  on Management, with a route and a NetworkPolicy rule"; \
	helm template goscape-test $(CHART) -f $(CHART)/management-values.yaml \
		$(DEVELOPER_ON) $(PORTAL_ON) --set networkPolicy.enabled=true \
		--set gateway.parentRefs[0].name=public --set gateway.routes.developer.enabled=true \
		| grep -c '^ *\(- port\|number\|port\|containerPort\): 8085$$' | tests/has.sh -qx 4; \
	echo "  default render has no developer portal"; \
	if $$T | tests/has.sh -q 'developer'; then echo "    FAIL: the default render mentions the developer portal"; exit 1; fi; \
	echo "  guards: public URL, account portal, cookie domain, World mode"; \
	if $$T $(PORTAL_ON) --set goscape.developer.enabled=true >/dev/null 2>&1; then echo "    FAIL: no publicUrl"; exit 1; fi; \
	if $$T $(DEVELOPER_ON) >/dev/null 2>&1; then echo "    FAIL: no account portal"; exit 1; fi; \
	if $$T $(DEVELOPER_ON) $(PORTAL_ON) --set goscape.account.cookieDomain= >/dev/null 2>&1; then echo "    FAIL: no cookieDomain"; exit 1; fi; \
	if helm template goscape-test $(CHART) -f $(CHART)/world-values.yaml \
		--set goscape.loginServerAddress=mgmt:2004 --set goscape.friendsServerAddress=mgmt:2005 \
		$(DEVELOPER_ON) >/dev/null 2>&1; then echo "    FAIL: World mode"; exit 1; fi

# What reaches the cluster's gateway: one route for each site and API that runs,
# on the host name it goes by. A route that is refused, or that points at nothing,
# shows only once it is in a cluster, so each way to get one wrong is tried here.
test-routes: EVERYTHING_ON := --set goscape.account.enabled=true \
		--set goscape.account.publicUrl=https://account.example.test --set goscape.account.cookieDomain=example.test \
		--set goscape.website.enabled=true --set goscape.website.publicUrl=https://www.example.test:8443 \
		--set goscape.developer.enabled=true --set goscape.developer.publicUrl=https://developers.example.test/ \
		--set goscape.feed.enabled=true --set goscape.developer.apis.feed.url=https://feed.example.test \
		--set goscape.playerdata.enabled=true --set goscape.developer.apis.playerdata.url=https://players.example.test \
		--set goscape.developer.apis.hiscores.url=https://hiscores.example.test
test-routes: PARENT := --set gateway.parentRefs[0].name=public --set gateway.parentRefs[0].namespace=gateways
test-routes: ## render the Gateway API routes and the game's own Service, including the guard rails
	@set -e; \
	T="helm template goscape-test $(CHART) -f $(CHART)"; \
	WORLD="$$T/world-values.yaml --set goscape.loginServerAddress=mgmt:2004 --set goscape.friendsServerAddress=mgmt:2005"; \
	ALL="--set gateway.routes.ondemand.hostnames[0]=play.example.test"; \
	for m in ondemand account website developer hiscore feed playerdata; do ALL="$$ALL --set gateway.routes.$$m.enabled=true"; done; \
	echo "  a route for each, on the host name of its address"; \
	routes="$$($$T/single-binary-values.yaml $(EVERYTHING_ON) $(PARENT) $$ALL -s templates/httproutes.yaml)"; \
	echo "$$routes" | grep -c '^kind: HTTPRoute$$' | tests/has.sh -qx 7; \
	for want in play:8080 account:8081 hiscores:8082 www:8084 developers:8085 feed:8086 players:8087; do \
		echo "$$routes" | grep -A6 "^    - $${want%:*}.example.test$$" | tests/has.sh -q "port: $${want#*:}$$" || { echo "    FAIL: no route for $$want"; exit 1; }; \
	done; \
	echo "  no limit on how long an answer takes, for the two that need it"; \
	echo "$$routes" | grep -c 'request: 0s' | tests/has.sh -qx 2; \
	echo "$$routes" | grep -A25 'name: goscape-test-feed$$' | tests/has.sh -q 'request: 0s'; \
	echo "  a route's own Gateway, host names and filters come before the shared ones"; \
	own="$$($$T/single-binary-values.yaml $(PARENT) --set gateway.routes.hiscore.enabled=true \
		--set 'gateway.routes.hiscore.hostnames={a.example.test,b.example.test}' --set gateway.routes.hiscore.parentRefs[0].name=inside \
		--set gateway.routes.hiscore.filters[0].type=ExtensionRef -s templates/httproutes.yaml)"; \
	echo "$$own" | grep -c 'name: inside\|[ab].example.test\|type: ExtensionRef' | tests/has.sh -qx 4; \
	if echo "$$own" | tests/has.sh -q 'name: public'; then echo "    FAIL: the shared Gateway as well"; exit 1; fi; \
	echo "  the gateway's network reaches every module that goes by addresses"; \
	$$T/single-binary-values.yaml $(EVERYTHING_ON) --set 'gateway.trustedProxies={10.42.0.0/16}' -s templates/configmap.yaml \
		| grep -A1 'trusted_proxies:' | grep -c '10.42.0.0/16' | tests/has.sh -qx 7; \
	echo "  on World, the client alone, with the game's own Service"; \
	$$WORLD $(PARENT) --set gateway.routes.ondemand.enabled=true --set gateway.routes.ondemand.hostnames[0]=w1.example.test \
		--set gameService.enabled=true --set gameService.port=443 \
		| grep -c '^kind: HTTPRoute$$\|type: LoadBalancer\|externalTrafficPolicy: Local\|^      port: 443$$' | tests/has.sh -qx 4; \
	echo "  default render has none of it"; \
	if $$T/single-binary-values.yaml | tests/has.sh -q 'HTTPRoute\|trusted_proxies\|LoadBalancer'; then echo "    FAIL: the default render has a route"; exit 1; fi; \
	refused() { why="$$1"; want="$$2"; shift 2; \
		if out="$$("$$@" 2>&1)"; then echo "    FAIL: rendered with $$why"; exit 1; fi; \
		echo "$$out" | tests/has.sh -q -- "$$want" || { echo "    FAIL: $$why is refused with: $$out"; exit 1; }; }; \
	echo "  guards: no Gateway, no host name, an address with a path, a module that does not run, an unknown one"; \
	refused "no Gateway" "gateway.parentRefs is required" $$T/single-binary-values.yaml --set gateway.routes.hiscore.enabled=true --set gateway.routes.hiscore.hostnames[0]=a.example.test; \
	refused "no host name" "ondemand.hostnames is required" $$T/single-binary-values.yaml $(PARENT) --set gateway.routes.ondemand.enabled=true; \
	refused "a path" "has a path" $$T/single-binary-values.yaml $(PARENT) --set gateway.routes.hiscore.enabled=true --set goscape.developer.apis.hiscores.url=https://example.test/api; \
	for m in account website developer feed playerdata; do \
		refused "a route to $$m, which is off" "does not run $$m" $$T/single-binary-values.yaml $(PARENT) --set gateway.routes.$$m.enabled=true; \
	done; \
	refused "a route to the hiscores of a world" "does not run hiscore" $$WORLD $(PARENT) --set gateway.routes.hiscore.enabled=true; \
	refused "a route to the client on Management" "does not run ondemand" $$T/management-values.yaml $(PARENT) --set gateway.routes.ondemand.enabled=true; \
	refused "the game's Service on Management" "has no world" $$T/management-values.yaml --set gameService.enabled=true; \
	refused "a route to nobody knows what" "hiscores" $$T/single-binary-values.yaml $(PARENT) --set gateway.routes.hiscores.enabled=true; \
	echo "  the origins of web pages reach the hiscores"; \
	$$T/single-binary-values.yaml --set 'goscape.hiscore.corsOrigins={*}' | grep -A8 '^    hiscore:' | grep -A1 'cors_origins:' | tests/has.sh -q "'\*'"

# The event feed is no use without the developer portal, where software gets the
# right to read it.
test-feed: FEED_ON := --set goscape.feed.enabled=true \
		--set goscape.developer.enabled=true \
		--set goscape.developer.publicUrl=https://developers.example.test \
		--set goscape.account.enabled=true \
		--set goscape.account.publicUrl=https://account.example.test \
		--set goscape.account.cookieDomain=example.test
test-feed: ## render the event feed variants, including the guard rails
	@set -e; \
	T="helm template goscape-test $(CHART) -f $(CHART)/single-binary-values.yaml"; \
	echo "  the module runs, and is offered beside the hiscores or alone"; \
	$$T $(FEED_ON) | grep -A4 '^    feed:' | grep -c 'enable: true\|http_listen_address: 0.0.0.0\|http_listen_port: 8086' | tests/has.sh -qx 3; \
	$$T $(FEED_ON) --set goscape.developer.apis.feed.url=https://feed.example.test \
		| grep -A4 ' apis:' | grep -c 'url: https://feed.example.test\|approval: review\|per_minute: 60$$' | tests/has.sh -qx 3; \
	$$T $(FEED_ON) --set goscape.developer.apis.feed.url=https://feed.example.test --set goscape.developer.apis.hiscores.url=https://api.example.test \
		| grep -A9 ' apis:' | grep -c 'url: https://\(feed\|api\).example.test' | tests/has.sh -qx 2; \
	echo "  on Management, with a route and a NetworkPolicy rule"; \
	helm template goscape-test $(CHART) -f $(CHART)/management-values.yaml \
		$(FEED_ON) --set networkPolicy.enabled=true \
		--set gateway.parentRefs[0].name=public --set gateway.routes.feed.enabled=true --set gateway.routes.feed.hostnames[0]=feed.example.test \
		| grep -c '^ *\(- port\|number\|port\|containerPort\): 8086$$' | tests/has.sh -qx 4; \
	echo "  webhooks only when asked for"; \
	$$T $(FEED_ON) --set goscape.feed.webhooks=true | grep -A7 '^    feed:' | grep -A1 '^      webhooks:' | tests/has.sh -q '^        enable: true$$'; \
	if $$T $(FEED_ON) | tests/has.sh -q 'webhooks:'; then echo "    FAIL: webhooks without being asked for"; exit 1; fi; \
	echo "  default render has no feed"; \
	if $$T | tests/has.sh -q 'feed'; then echo "    FAIL: the default render mentions the event feed"; exit 1; fi; \
	echo "  guard: developer portal"; \
	if $$T --set goscape.feed.enabled=true >/dev/null 2>&1; then echo "    FAIL: no developer portal"; exit 1; fi

# The player data API takes the developer portal too, and the account portal is
# where players say yes.
test-playerdata: PLAYERDATA_ON := --set goscape.playerdata.enabled=true \
		--set goscape.developer.enabled=true \
		--set goscape.developer.publicUrl=https://developers.example.test \
		--set goscape.account.enabled=true \
		--set goscape.account.publicUrl=https://account.example.test \
		--set goscape.account.cookieDomain=example.test
test-playerdata: ## render the player data API variants, including the guard rails
	@set -e; \
	T="helm template goscape-test $(CHART) -f $(CHART)/single-binary-values.yaml"; \
	echo "  the module runs, and is offered beside the others or alone"; \
	$$T $(PLAYERDATA_ON) --set goscape.node.profile=beta | grep -A5 '^    playerdata:' \
		| grep -c 'enable: true\|http_listen_address: 0.0.0.0\|http_listen_port: 8087\|profile: beta' | tests/has.sh -qx 4; \
	$$T $(PLAYERDATA_ON) --set goscape.developer.apis.playerdata.url=https://players.example.test \
		| grep -A3 ' apis:' | grep -c 'playerdata:\|url: https://players.example.test\|per_minute: 120$$' | tests/has.sh -qx 3; \
	$$T $(PLAYERDATA_ON) --set goscape.developer.apis.playerdata.url=https://players.example.test --set goscape.developer.apis.hiscores.url=https://api.example.test \
		| grep -A9 ' apis:' | grep -c 'url: https://\(players\|api\).example.test' | tests/has.sh -qx 2; \
	echo "  on Management, with a route and a NetworkPolicy rule"; \
	helm template goscape-test $(CHART) -f $(CHART)/management-values.yaml \
		$(PLAYERDATA_ON) --set networkPolicy.enabled=true \
		--set gateway.parentRefs[0].name=public --set gateway.routes.playerdata.enabled=true --set gateway.routes.playerdata.hostnames[0]=players.example.test \
		| grep -c '^ *\(- port\|number\|port\|containerPort\): 8087$$' | tests/has.sh -qx 4; \
	echo "  default render has no player data API"; \
	if $$T | tests/has.sh -q 'playerdata'; then echo "    FAIL: the default render mentions the player data API"; exit 1; fi; \
	echo "  guard: developer portal"; \
	if $$T --set goscape.playerdata.enabled=true >/dev/null 2>&1; then echo "    FAIL: no developer portal"; exit 1; fi

# The browser client is a program of its own, in a pod of its own. What can go wrong
# quietly: a client of another revision, or of another world, than the server's; its
# pod taken for the server's; the game going through it.
test-client: CLIENT_ON := --set client.enabled=true --set client.publicUrl=https://play.example.test
test-client: ROUTE_ON := --set gateway.parentRefs[0].name=public --set gateway.routes.client.enabled=true
test-client: ## render the browser client variants, including the guard rails
	@set -e; \
	T="helm template goscape-test $(CHART) -f $(CHART)"; ONE="$$T/single-binary-values.yaml"; \
	WORLD="$$T/world-values.yaml --set goscape.loginServerAddress=mgmt:2004 --set goscape.friendsServerAddress=mgmt:2005"; \
	image() { "$$@" -s templates/client.yaml | sed -n 's/^ *image: //p'; }; \
	is() { [ "$$2" = "$$3" ] || { echo "    FAIL: $$1 is $$2, not $$3"; exit 1; }; }; \
	v=$$(sed -n '/^client:/,$$s/^    version: //p' $(CHART)/values.yaml); \
	echo "  the client is of the server's revision"; \
	is "the default" "$$(image $$ONE $(CLIENT_ON))" "ghcr.io/goscape/goscape-client-web:rev291-$$v"; \
	is "a release" "$$(image $$ONE $(CLIENT_ON) --set image.tag=rev245.2-v0.1.0)" "ghcr.io/goscape/goscape-client-web:rev245.2-$$v"; \
	is "the newest" "$$(image $$ONE $(CLIENT_ON) --set image.tag=rev225)" "ghcr.io/goscape/goscape-client-web:rev225-$$v"; \
	is "a tag" "$$(image $$ONE $(CLIENT_ON) --set image.tag=mine --set client.image.tag=other)" "ghcr.io/goscape/goscape-client-web:other"; \
	echo "  its pod is not the server's, for any selector"; \
	$$ONE $(CLIENT_ON) --set networkPolicy.enabled=true | awk '/^# Source/ {client = /client.yaml/} \
		/app.kubernetes.io\/name: / {if (client != ($$2 == "goscape-client")) bad = 1; n++} END {exit bad || n < 10}' \
		|| { echo "    FAIL: the client goes by the server's name, or the other way round"; exit 1; }; \
	echo "  the game goes to the server and the page to the client, on World too"; \
	for t in "$$ONE" "$$WORLD"; do \
		r="$$($$t $(CLIENT_ON) $(ROUTE_ON) -s templates/httproutes.yaml | tr -s ' \n' ' ')"; \
		echo "$$r" | tests/has.sh -q -- '- play.example.test rules:.* - matches: - headers: - name: Upgrade value: websocket backendRefs: - name: goscape-test port: 8080 .* - backendRefs: - name: goscape-test-client port: 8080' \
			|| { echo "    FAIL: $$r"; exit 1; }; \
	done; \
	echo "  World 1 is node 10, and the page is told of any other world"; \
	is "the server's number" "$$($$ONE | grep -c '^      node_id: 10$$')" 2; \
	W=(--set goscape.website.enabled=true --set goscape.website.publicUrl=https://www.example.test); \
	play() { $$ONE $(CLIENT_ON) "$${W[@]}" "$$@" | sed -n 's/^      play_url: //p'; }; \
	is "World 1" "$$(play)" "https://play.example.test"; \
	is "World 2" "$$(play --set goscape.node.id=2)" "https://play.example.test/?argv=-node-id+11+-world-type+members"; \
	is "a free world" "$$(play --set goscape.node.members=false)" "https://play.example.test/?argv=-node-id+10+-world-type+free"; \
	is "another address" "$$(play --set goscape.website.playUrl=https://other.example.test)" "https://other.example.test"; \
	echo "  default render has no client"; \
	if $$ONE | tests/has.sh -q 'client-web\|goscape-test-client'; then echo "    FAIL: the default render has the client"; exit 1; fi; \
	refused() { why="$$1"; want="$$2"; shift 2; \
		if out="$$("$$@" 2>&1)"; then echo "    FAIL: rendered with $$why"; exit 1; fi; \
		echo "$$out" | tests/has.sh -q -- "$$want" || { echo "    FAIL: $$why is refused with: $$out"; exit 1; }; }; \
	echo "  guards: no world, an own login key, an unknown revision, a route to nothing, World 0"; \
	refused "the client on Management" "no world to play in" $$T/management-values.yaml $(CLIENT_ON); \
	refused "the published client and an own key" "loginRsaKey" $$ONE $(CLIENT_ON) --set goscape.loginRsaKey.existingSecret=key; \
	$$ONE $(CLIENT_ON) --set goscape.loginRsaKey.existingSecret=key --set client.image.repository=mine/client >/dev/null; \
	refused "a server of no known revision" "client.image.tag is required" $$ONE $(CLIENT_ON) --set image.tag=mine; \
	refused "a server known by its digest" "client.image.tag is required" $$ONE $(CLIENT_ON) --set image.digest=sha256:$$(printf '%064d' 0); \
	refused "a route to a client that is off" "does not run client" $$ONE $(ROUTE_ON); \
	refused "World 0" "goscape/node/id\|goscape.node.id" $$ONE --set goscape.node.id=0

# The password of a database and the certificate that stands in for it. A setup that
# asks for certificates and does not check the server's must not render: it looks safe.
test-postgres: PG := --set goscape.database.backend=postgres --set goscape.database.postgres.host=db
test-postgres: CERT := --set goscape.database.postgres.sslmode=verify-full --set goscape.database.postgres.tls.caConfigMap=ca --set goscape.database.postgres.tls.clientSecret=db-client
test-postgres: ## render the PostgreSQL variants, including the guard rails
	@set -e; T="helm template goscape-test $(CHART) -f $(CHART)"; P=goscape.database.postgres; \
	has() { echo "$$out" | tests/has.sh -qF -- "$$1" || { echo "    FAIL: $$mode has no $$1"; exit 1; }; }; \
	hasnot() { ! echo "$$out" | tests/has.sh -qF -- "$$1" || { echo "    FAIL: $$mode has $$1"; exit 1; }; }; \
	for mode in single-binary management; do \
		out="$$($$T/$$mode-values.yaml $(PG) --set $$P.existingSecret=pw)"; \
		has 'dsn: postgres://goscape@db:5432/goscape?sslmode=prefer'; has 'name: PGPASSWORD'; hasnot goscape-postgres; \
		out="$$($$T/$$mode-values.yaml $(PG) $(CERT))"; \
		has 'dsn: postgres://goscape@db:5432/goscape?sslmode=verify-full&sslrootcert=/etc/goscape-postgres/ca.crt&sslcert=/etc/goscape-postgres/tls.crt&sslkey=/etc/goscape-postgres/tls.key'; \
		has 'mountPath: /etc/goscape-postgres'; has 'name: "db-client"'; hasnot PGPASSWORD; \
		out="$$($$T/$$mode-values.yaml $(PG) $(CERT) --set $$P.tls.clientSecret= --set $$P.existingSecret=pw)"; \
		has 'goscape@db:5432/goscape?sslmode=verify-full&sslrootcert=/etc/goscape-postgres/ca.crt'; hasnot sslcert=; \
	done; echo "  a password, a certificate, and a password with the server checked"; \
	mode=world; out="$$($$T/world-values.yaml --set goscape.loginServerAddress=m:1 --set goscape.friendsServerAddress=m:2 $(PG) $(CERT))"; \
	hasnot goscape-postgres; hasnot postgres://; echo "  a world has nothing of it"; \
	refused() { why="$$1"; want="$$2"; shift 2; \
		if out="$$("$$@" 2>&1)"; then echo "    FAIL: rendered with $$why"; exit 1; fi; \
		echo "$$out" | tests/has.sh -q -- "$$want" || { echo "    FAIL: $$why is refused with: $$out"; exit 1; }; }; \
	refused "no way to log in" "existingSecret or" $$T/single-binary-values.yaml $(PG); \
	refused "a certificate and no check of the server" "sslmode" $$T/single-binary-values.yaml $(PG) $(CERT) --set $$P.sslmode=prefer; \
	refused "a made-up sslmode" "sslmode" $$T/single-binary-values.yaml $(PG) $(CERT) --set $$P.sslmode=yes; \
	echo "  guards: no way to log in, a server that is not checked, an unknown sslmode"

test-memory: ## goscape is told to stay under nine tenths of the memory limit
	@set -e; for c in 2Gi=1843MiB 1536Mi=1382MiB 1.5Gi=1382MiB 2G=1716MiB 1073741824=921MiB; do \
		helm template goscape-test $(CHART) --set singleBinary.resources.limits.memory=$${c%=*} \
			| grep -A1 'name: GOMEMLIMIT' | tests/has.sh -q "\"$${c#*=}\"" || { echo "$${c%=*} is not $${c#*=}"; exit 1; }; done; \
	if helm template goscape-test $(CHART) --set singleBinary.resources.limits=null | tests/has.sh -q GOMEMLIMIT; then echo "a limit without a limit"; exit 1; fi; \
	if helm template goscape-test $(CHART) --set singleBinary.resources.limits.memory=900Mi | tests/has.sh -q GOMEMLIMIT; then echo "a world that only cleans up"; exit 1; fi; \
	helm template goscape-test $(CHART) --set deploymentMode=Management,management.resources.limits.memory=500Mi | tests/has.sh -q '"450MiB"' || { echo "no limit without a world"; exit 1; }; \
	[ "$$(helm template goscape-test $(CHART) --set 'singleBinary.extraEnv[0].name=GOMEMLIMIT,singleBinary.extraEnv[0].value=1GiB' | grep -c 'name: GOMEMLIMIT')" = 1 ] \
		|| { echo "two memory limits"; exit 1; }
	@echo "ok: memory"

test-stopping: ## a pod gets the time its players' saves may take, and two worlds never overlap
	@set -e; \
	for mode in single-binary management world; do \
		out=$$(helm template goscape-test $(CHART) -f $(CHART)/$$mode-values.yaml \
			$$([ $$mode = world ] && echo "--set goscape.loginServerAddress=mgmt:2004 --set goscape.friendsServerAddress=mgmt:2005") \
			--set goscape.shutdownSaveTimeout=1h2m --set goscape.shutdownDelay=15s); \
		echo "$$out" | tests/has.sh -q '^      terminationGracePeriodSeconds: 3765$$' || { echo "$$mode: no grace period"; exit 1; }; \
		echo "$$out" | tests/has.sh -q 'shutdown_save_timeout: 1h2m$$' || { echo "$$mode: no save timeout"; exit 1; }; \
		if [ $$mode = world ]; then echo "$$out" | tests/has.sh -q '^    type: Recreate$$' || { echo "a new world may start beside the old one"; exit 1; }; fi; \
	done
	@echo "ok: stopping"

# goscape does not start with a key in its config that it does not know, and
# every revision has a program of its own. OCI=podman for podman, and IMAGES for
# others than those a release was last made of.
OCI    ?= docker
IMAGES ?= $(foreach rev,225 244 245.2 254 274 289 291,ghcr.io/goscape/goscape:rev$(rev))
test-images: ## every published server accepts the config the chart writes, and has a client
	@OCI=$(OCI) tests/images.sh $(IMAGES)
	@v=$$(sed -n '/^client:/,$$s/^    version: //p' $(CHART)/values.yaml); for i in $(IMAGES); do \
		rev=$$(sed 's/.*:\(rev[0-9.]*\).*/\1/' <<<"$$i"); c=ghcr.io/goscape/goscape-client-web:$$rev-$$v; \
		$(OCI) manifest inspect "$$c" >/dev/null || { echo "$$c does not exist" >&2; exit 1; }; echo "ok: $$c"; done

test-install: ## install the chart in a cluster made for it (kind, kubectl)
	@tests/install.sh

# A chart is published when its version is new, so a change without a new version
# would reach nobody, and nobody would be told.
check-version: ## fail if the chart differs from the release of its own version
	@v=$$(sed -n 's/^version: //p' $(CHART)/Chart.yaml); tag=goscape-$$v; \
	if ! git rev-parse -q --verify "refs/tags/$$tag" >/dev/null; then echo "$$v is new"; \
	elif git diff --quiet "$$tag" -- $(CHART); then echo "$$v is as released"; \
	else echo "$(CHART) has changed since $$tag was released: raise its version" >&2; exit 1; fi

# A tag such as @v7 is a name the action's owner can point at other code at any
# time, and that code runs with this repository's token. A full commit hash
# cannot be moved.
check-workflows: ## fail if a workflow runs an action not pinned by full commit hash
	@unpinned=$$(grep -rnE '^[[:space:]]*-?[[:space:]]*uses:[[:space:]]' .github \
		| grep -vE 'uses:[[:space:]]+([^@[:space:]]+@[0-9a-f]{40} # v[0-9]|\./)' || true); \
	if [ -n "$$unpinned" ]; then \
		echo "Not pinned by a full commit hash (write owner/repo@<40 hex digits> # vX.Y.Z):"; \
		echo "$$unpinned"; exit 1; \
	fi
