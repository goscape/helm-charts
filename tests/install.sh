#!/usr/bin/env bash
# install.sh: install the chart in a cluster of its own, and see that it runs.
#
# Needs kind, helm and kubectl. It makes a cluster and deletes it again, and
# talks to that one alone: whatever cluster you work with is not touched.
set -euo pipefail
cd "$(dirname "$0")/.."

chart=charts/goscape
cluster=goscape-charts-test
KUBECONFIG=$(mktemp)
export KUBECONFIG
unset HELM_KUBECONTEXT HELM_KUBEAPISERVER HELM_NAMESPACE

kind create cluster --name "$cluster" --wait 2m
done=
finish() {
	if [ -z "$done" ]; then
		kubectl get pods,services,pvc,events -A || true
		kubectl logs -l 'app.kubernetes.io/name in (goscape, goscape-client)' --all-containers --tail 60 --prefix || true
	fi
	kind delete cluster --name "$cluster"
	rm -f "$KUBECONFIG"
}
trap finish EXIT

# Nothing the chart installs may need more than the strictest level allows.
kubectl label namespace default pod-security.kubernetes.io/enforce=restricted >/dev/null

# Two worlds, their Management, and beside them everything in one pod: small
# enough together for a CI machine.
small=(--set-string singleBinary.resources.requests.cpu=100m --set-string management.resources.requests.cpu=100m
	--set-string world.resources.requests.cpu=100m --set persistence.size=100Mi)
install() {
	local name=$1
	shift
	echo "== $name"
	helm install "$name" "$chart" "${small[@]}" "$@" --wait --timeout 5m >/dev/null
	helm test "$name"
}
install goscape --set client.enabled=true
install goscape-mgmt --set deploymentMode=Management
for id in 1 2; do
	install "goscape-world-$id" --set deploymentMode=World --set "goscape.node.id=$id" --set client.enabled=true \
		--set goscape.loginServerAddress=goscape-mgmt:2004 --set goscape.friendsServerAddress=goscape-mgmt:2005
done
kubectl get pods
echo "== an upgrade"
helm upgrade goscape "$chart" "${small[@]}" --set client.enabled=true --set goscape.logLevel=debug --wait --timeout 5m >/dev/null
helm test goscape >/dev/null
done=yes
echo "ok: installed, tested and upgraded"
