#!/usr/bin/env bash
# images.sh <image>...: does each server accept the config the chart writes?
#
# goscape refuses to start with a key it does not know, and the chart is one for
# all revisions, so this is what tells that a chart and a server do not go
# together. The server only reads the config here; it does not start.
set -euo pipefail
cd "$(dirname "$0")/.."

tool=${OCI:-docker}
chart=charts/goscape
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
chmod 755 "$work"

# What Kubernetes would take from Secrets. A password may have anything in it that
# means something in YAML or in an address.
openssl genrsa -out "$work/private.pem" 2048 2>/dev/null
cp "$work/private.pem" "$work/signing-key.pem"
cat >"$work/env" <<EOF
GOSCAPE_INTERNAL_GRPC_TOKEN=$(openssl rand -hex 32)
PGPASSWORD=p@ss/w: #1 {it's} %zz "a%41" \\
GOSCAPE_ACCOUNT_TWO_FACTOR_ENCRYPTION_KEY=$(openssl rand -base64 32)
GOSCAPE_ACCOUNT_STAFF_TOKEN=$(openssl rand -hex 32)
GOSCAPE_ACCOUNT_SMTP_PASSWORD=p@ss/w: #1 {it's} %zz "a%41" \\
GOSCAPE_ACCOUNT_DISCORD_CLIENT_SECRET=
GOSCAPE_ACCOUNT_ADMIN_TOKEN=$(openssl rand -hex 32)
GOSCAPE_ACCOUNT_OIDC_CLIENT_0=$(openssl rand -hex 32)
EOF

# config <name> <helm flags>...: the config.yaml of a release, as the pod gets it.
config() {
	local name=$1
	shift
	helm template goscape-test "$chart" -s templates/configmap.yaml "$@" |
		awk '/^  config.yaml: \|/ {p = 1; next} p && /^[^ ]/ {exit} p {sub(/^    /, ""); print}' \
			>"$work/$name.yaml"
	[ -s "$work/$name.yaml" ] || { echo "no config rendered for $name" >&2; exit 1; }
	names+=("$name")
}
names=()
world=(--set goscape.loginServerAddress=mgmt:2004 --set goscape.friendsServerAddress=mgmt:2005)
config default
config single-binary -f $chart/single-binary-values.yaml
config management -f $chart/management-values.yaml
config world -f $chart/world-values.yaml "${world[@]}"
config world-secrets -f $chart/world-values.yaml "${world[@]}" \
	--set goscape.internalGrpc.existingSecret=s --set goscape.loginRsaKey.existingSecret=s
config everything -f tests/everything-values.yaml
config everything-postgres -f tests/everything-values.yaml --set deploymentMode=Management --set client.enabled=false \
	--set goscape.loginRsaKey.existingSecret= \
	--set goscape.database.backend=postgres --set goscape.database.postgres.host=db \
	--set goscape.database.postgres.existingSecret=s
config certificates -f $chart/management-values.yaml \
	--set goscape.database.backend=postgres --set goscape.database.postgres.host=db \
	--set goscape.database.postgres.sslmode=verify-full --set goscape.database.postgres.tls.caConfigMap=ca \
	--set goscape.database.postgres.tls.clientSecret=s
chmod -R a+rX "$work"

bad=0
for image in "$@"; do
	refused=
	for name in "${names[@]}"; do
		if ! out=$("$tool" run --rm --env-file "$work/env" \
			-v "$work/$name.yaml:/etc/goscape/config.yaml:ro" \
			-v "$work/private.pem:/etc/goscape-login-rsa/private.pem:ro" \
			-v "$work/signing-key.pem:/etc/goscape-oidc/signing-key.pem:ro" \
			"$image" --config.file=/etc/goscape/config.yaml --config.expand-env=true \
			--config.verify=true 2>&1); then
			refused+=" $name"
			echo "$image refuses the config \"$name\":" >&2
			tail -5 <<<"$out" | sed 's/^/    /' >&2
		fi
	done
	if [ -n "$refused" ]; then bad=1; else echo "ok: $image (${#names[@]} configs)"; fi
done
exit "$bad"
