#!/usr/bin/env bash
# External model through MaaS (rhoai-maas-guide phase 8, RHOAI 3.5+). Applies the generated
# external-model.json (ExternalProvider/ExternalModel/MaaSModelRef + subscription/auth policy) and creates
# the provider API-key Secret imperatively (never rendered into generated/). Config-gated: set
# EXTERNAL_MODEL_ID, EXTERNAL_MODEL_URL and EXTERNAL_MODEL_KEY (e.g. in loaded-rhoai.env) to enable.
# Foundation for the external-model escalations (RHOAIENG-90257, RHOAIENG-101804).
cd "$(dirname "$0")/../.." && . lib/common.sh

MANIFEST="$GEN_DIR/$POP/external-model.json"
SECRET=${EXTERNAL_MODEL_SECRET:-lr-external-model-key}

if [ -z "${EXTERNAL_MODEL_ID:-}" ] || [ -z "${EXTERNAL_MODEL_URL:-}" ]; then
  log "no external model configured (set EXTERNAL_MODEL_ID, EXTERNAL_MODEL_URL, EXTERNAL_MODEL_KEY); skipping"
  exit 0
fi
[ -s "$MANIFEST" ] || die "no $MANIFEST; re-run phase 45 (generate) with EXTERNAL_MODEL_ID/URL set"
[ -n "${EXTERNAL_MODEL_KEY:-}" ] || die "EXTERNAL_MODEL_KEY is not set (the provider API key)"

log "external model $EXTERNAL_MODEL_ID via $EXTERNAL_MODEL_URL"
# The API-key Secret must exist (and carry the ipp-managed label) BEFORE the ExternalProvider reconciles,
# or the payload-processing ext-proc generates its credential-injection config without the key and upstream
# calls fail (401 "No api key passed in" / 500 "credentials not found"). So: namespace, then Secret, then CRs.
oc create namespace external-models --dry-run=client -o yaml | oc apply -f - >/dev/null
oc label namespace external-models maas.opendatahub.io/gateway-access=true \
  opendatahub.io/generated-namespace=true --overwrite >/dev/null
# API-key Secret, imperative (never stored in a manifest). The ipp-managed label is required or the
# payload-processing ext-proc won't inject the key.
oc create secret generic "$SECRET" -n external-models --from-literal=api-key="$EXTERNAL_MODEL_KEY" \
  --dry-run=client -o yaml | oc apply -f - || die "create api-key Secret $SECRET"
oc label secret "$SECRET" -n external-models inference.llm-d.ai/ipp-managed=true --overwrite >/dev/null
oc apply -f "$MANIFEST" || die "apply external-model.json"

name=$(python3 -c "import re,sys;print(re.sub(r'[^a-z0-9-]+','-',sys.argv[1].lower()).strip('-') or 'external-model')" "$EXTERNAL_MODEL_ID")
st=""
for i in $(seq 1 30); do
  st=$(oc get externalmodel "$name" -n external-models -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' 2>/dev/null)
  [ "$st" = True ] && break
  sleep 10
done
[ "$st" = True ] && log "ExternalModel $name Ready" \
  || warn "ExternalModel $name not Ready (status='${st:-none}'); check the endpoint/key. The variants section will report it."
log "phase 56 done"
