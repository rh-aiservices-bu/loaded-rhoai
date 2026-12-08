#!/usr/bin/env bash
# OGX external access (RHOAIENG-101618): at >=3.6 the operator exposes an OGXServer over an
# edge-terminated HTTPS Route when spec.network.externalAccess is set. generate.py builds the object
# (gated to >=3.6) into ogx-external.json with a placeholder hostname; here we fill the hostname from
# the cluster's ingress domain, mint the TLS secret the operator watches, and apply it. No-op below 3.6
# (the file is empty because the variant is gated off), so this phase is safe on every release.
cd "$(dirname "$0")/../.." && . lib/common.sh

MANIFEST="$GEN_DIR/$POP/ogx-external.json"
count=$(python3 -c "import json;print(len(json.load(open('$MANIFEST')).get('items',[])))" 2>/dev/null || echo 0)
if [ "$count" = 0 ]; then
  log "OGX external access is only built on >=3.6 (RHOAIENG-101618 gated off on $RHOAI_VERSION); skipping"
  exit 0
fi

D=$(domain)
HOST="ogx-ext.$D"                       # under *.apps, covered by the router wildcard cert
NS=$(python3 -c "import json;print([o['metadata']['namespace'] for o in json.load(open('$MANIFEST'))['items'] if o['kind']=='OGXServer'][0])")
log "OGX external access: host $HOST in $NS"

# TLS secret for the hostname, from the router's wildcard cert, labelled so the OGX operator watches it.
oc get secret router-certs-default -n openshift-ingress -o json \
  | python3 -c "import json,sys;s=json.load(sys.stdin);s['metadata']={'name':'ogx-ext-tls','namespace':'$NS','labels':{'ogx.io/watch':'true'}};s.pop('status',None);print(json.dumps(s))" \
  | oc apply -f - || die "create ogx-ext-tls secret"

# PG + ConfigMap + OGXServer (hostname placeholder filled in). ConfigMaps mounting the trusted CA come
# up fine here since the namespace already has ca-bundle.crt from phase 60.
sed "s/__OGX_EXT_HOST__/$HOST/" "$MANIFEST" | oc apply -f - || die "apply ogx-external.json"

log "waiting for status.externalURL to be populated (the fix under test)"
url=""
for i in $(seq 1 30); do
  url=$(oc get ogxserver ogx-ext -n "$NS" -o jsonpath='{.status.externalURL}' 2>/dev/null)
  case "$url" in https://*) break ;; esac
  sleep 10
done
case "$url" in
  https://*) log "OGX external access up: $url" ;;
  *) warn "status.externalURL not populated yet ('$url'); the variants section will report it" ;;
esac
log "phase 59 done"
