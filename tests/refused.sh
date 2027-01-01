#!/usr/bin/env bash
# refused.sh: values that cannot work do not render, and the reason given is the right one.
#
# A release that is refused costs a minute. One that is installed with a value that does
# nothing, or with two worlds of one number, costs players their saves.
set -euo pipefail
cd "$(dirname "$0")/.."

chart=charts/goscape
bad=0
# refused <what the message has to say> <helm flags>...
refused() {
	local want=$1 out
	shift
	if out=$(helm template goscape-test "$chart" "$@" 2>&1); then
		echo "FAIL: renders with $*" >&2
		bad=1
	elif ! grep -q -- "$want" <<<"$out"; then
		echo "FAIL: $* is refused for another reason than \"$want\":" >&2
		tail -3 <<<"$out" >&2
		bad=1
	fi
}
world=(--set "deploymentMode=World,goscape.loginServerAddress=m:2004,goscape.friendsServerAddress=m:2005")

# Mistyped names, one in each kind of place.
for typo in goscape.node.producton=false networkPolicy.enable=true goscape.internalGrpc.existingsecret=s \
	goscape.account.gamelogin=true image.tags=rev225 persistance.enabled=false world.resource.limits.memory=1Gi \
	gateway.routes.hiscores.enabled=true client.image.tags=x 'world.extraEnv[0].name=A,world.extraEnv[0].valeu=b' \
	'goscape.account.oidc.clients[0].id=a,goscape.account.oidc.clients[0].name=A,goscape.account.oidc.clients[0].redirectUris[0]=https://a.test,goscape.account.oidc.clients[0].redirectUri=x'; do
	refused "additional properties" --set "$typo"
done

# Values of the wrong kind.
refused /goscape/ports/worldTCP --set goscape.ports.worldTCP=99999
refused /persistence/enabled --set persistence.enabled=maybe
refused /persistence/size --set persistence.size=5GB
refused /goscape/node/production --set goscape.node.production=yes
refused /goscape/logLevel --set goscape.logLevel=verbose
refused /goscape/shutdownDelay --set goscape.shutdownDelay=soon
refused /goscape/website/news --set 'goscape.website.news.welcome\.md=# Welcome'

# A collector nobody named, brokers nobody named, and an address that is none.
refused "otlp.endpoint is required" --set goscape.telemetry.enabled=true
refused "needs the brokers" --set goscape.packetCapture.enabled=true
refused /goscape/telemetry/kafka/brokers/0 --set 'goscape.telemetry.kafka.brokers[0]=kafka'

# Mail from nobody.
refused "smtp.from" --set goscape.account.enabled=true,goscape.account.publicUrl=https://a.example.test --set goscape.account.smtp.host=mail

# A service of the portal without the portal.
refused "needs goscape.account.enabled" --set goscape.account.staffService.existingSecret=s

# A backup of nothing, of what is gone with the pod, and of what no other pod may read.
refused "nothing of the players" "${world[@]}" --set backup.enabled=true
refused "needs persistence.enabled" --set backup.enabled=true,persistence.enabled=false
refused "ReadWriteOncePod no pod" --set backup.enabled=true --set 'persistence.accessModes={ReadWriteOncePod}'
refused /backup/schedule --set backup.schedule=daily
refused /backup/keep --set backup.keep=0

# A second copy of the server, also for somebody who skips the schema.
for skip in "" --skip-schema-validation; do
	for w in singleBinary management; do
		refused "${w}[./]replicas" --set "deploymentMode=${w^},$w.replicas=2" $skip
	done
	refused 'world[./]replicas' "${world[@]}" --set world.replicas=2 $skip
done

[ "$bad" = 0 ] && echo "ok: what cannot work is refused"
exit "$bad"
