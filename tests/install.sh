#!/usr/bin/env bash
# install.sh: install the chart in a cluster of its own, and see that it runs.
#
# Needs kind, helm, kubectl, jq and Python. It makes a cluster and deletes it again, and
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

# What a player has done is what a release must never lose, and it is at stake each time
# a pod is replaced: the world has to hand the save over before it is gone, and it has to
# be on the volume. So somebody is in the game while the pod is deleted.
echo "== a save survives its pod"
forward() {
	kubectl port-forward service/goscape 43594:43594 8080:8080 >/dev/null &
	forward=$!
	for _ in $(seq 50); do
		if (exec 3<>/dev/tcp/127.0.0.1/43594 4<>/dev/tcp/127.0.0.1/8080) 2>/dev/null; then return; fi
		sleep 0.2
	done
	echo "FAIL: cannot reach the service" >&2
	exit 1
}
# expect <answer> <password>: what the game says to a login of the player "probe"
expect() {
	local got
	got=$(tests/login.py probe "$2")
	[ "$got" = "$1" ] || { echo "FAIL: a login is answered with $got, not $1" >&2; exit 1; }
}
# saves: the save files on the volume. The server's image has no shell to ask.
saves() {
	kubectl run look --image=busybox:1.36 --restart=Never --overrides='{"spec": {
		"securityContext": {"runAsNonRoot": true, "runAsUser": 65532, "runAsGroup": 65532, "seccompProfile": {"type": "RuntimeDefault"}},
		"volumes": [{"name": "data", "persistentVolumeClaim": {"claimName": "data-goscape-0"}}],
		"containers": [{"name": "look", "image": "busybox:1.36", "command": ["find", "/data", "-name", "*.sav", "-size", "+0"],
			"volumeMounts": [{"name": "data", "mountPath": "/data"}],
			"securityContext": {"allowPrivilegeEscalation": false, "capabilities": {"drop": ["ALL"]}}}]}}' >/dev/null
	kubectl wait pod/look --for=jsonpath='{.status.phase}'=Succeeded --timeout 2m >/dev/null
	kubectl logs look
	kubectl delete pod look >/dev/null
}
forward
tests/login.py probe right-one --stay 600 >/dev/null &
player=$!
sleep 5
if saves | tests/has.sh -q probe; then echo "FAIL: there is a save already, so this shows nothing" >&2; exit 1; fi
kubectl delete pod goscape-0 >/dev/null # waits until it is gone
kill "$player" "$forward" 2>/dev/null || true
wait "$player" "$forward" 2>/dev/null || true
kubectl rollout status statefulset/goscape --timeout 5m >/dev/null
saves | tests/has.sh -q '/probe[.]sav$' || { echo "FAIL: the player's save is gone" >&2; exit 1; }
forward
expect 3 wrong-one # the account is the same one
expect 2 right-one
kill "$forward"

echo "== an upgrade"
backup=(--set backup.enabled=true --set backup.persistence.size=100Mi)
# Without --wait: nothing uses the backups' volume before the first backup, and storage
# like kind's makes a volume when it is used. The upgrades after it do wait.
helm upgrade goscape "$chart" "${small[@]}" --set client.enabled=true --set goscape.logLevel=debug "${backup[@]}" >/dev/null
kubectl rollout status statefulset/goscape --timeout 5m >/dev/null
helm test goscape >/dev/null

# As the README says to do it. What is restored has to be there after something else was.
echo "== a backup, and back to it"
job() { kubectl wait "job/$1" --for=condition=complete --timeout 3m >/dev/null || { kubectl logs "job/$1" >&2; exit 1; }; }
kubectl create job backup-now --from=cronjob/goscape-backup >/dev/null
job backup-now
copy=$(kubectl logs job/backup-now | grep -oE '/backup/[0-9]{8}T[0-9]{6}Z' | tail -1)
[ -n "$copy" ] || { echo "FAIL: the backup does not say what it is called" >&2; exit 1; }
forward
tests/login.py later any-one >/dev/null
expect 3 wrong-one
kill "$forward"
kubectl scale statefulset goscape --replicas=0 >/dev/null
kubectl wait pod/goscape-0 --for=delete --timeout=5m >/dev/null
saves | tests/has.sh -q '/later[.]sav$' || { echo "FAIL: nothing has happened since the backup, so this shows nothing" >&2; exit 1; }
kubectl create job restore --from=cronjob/goscape-backup --dry-run=client -o json |
	jq --arg from "$copy" 'del(.spec.template.spec.affinity) |
		.spec.template.spec.containers[0].args |=
			["restore", "--from-dir=" + $from] + map(select(test("^--(database|saves-dir)=")))' |
	kubectl create -f - >/dev/null
job restore
restored=$(saves)
tests/has.sh -q '/probe[.]sav$' <<<"$restored" || { echo "FAIL: the save is not there after the restore" >&2; exit 1; }
if tests/has.sh -q '/later[.]sav$' <<<"$restored"; then echo "FAIL: a save from after the backup is still there" >&2; exit 1; fi
kubectl scale statefulset goscape --replicas=1 >/dev/null
kubectl rollout status statefulset/goscape --timeout 5m >/dev/null
forward
expect 2 right-one
kill "$forward"

# A Secret that changes restarts what reads it at the next upgrade, and only then.
echo "== a Secret that changes"
secret() { kubectl create secret generic goscape-internal --from-literal=token="$(openssl rand -hex 32)" --dry-run=client -o yaml | kubectl apply -f - >/dev/null; }
pod() { kubectl get pod goscape-0 -o jsonpath='{.metadata.uid}'; }
upgrade() { helm upgrade goscape "$chart" "${small[@]}" "${backup[@]}" --set client.enabled=true --set goscape.internalGrpc.existingSecret=goscape-internal --wait --timeout 5m >/dev/null; }
secret
upgrade
first=$(pod)
upgrade
[ "$(pod)" = "$first" ] || { echo "FAIL: an upgrade that changes nothing restarts the game" >&2; exit 1; }
secret
upgrade
[ "$(pod)" != "$first" ] || { echo "FAIL: the pod still has the old Secret" >&2; exit 1; }
helm test goscape >/dev/null
done=yes
echo "ok: installed, tested, restarted and upgraded"
