#!/usr/bin/env bash

set -uo pipefail

CONJUR_NAMESPACE='cyberark-conjur'
CONJUR_ACCOUNT='myorg'
RELEASE_NAME='conjur-oss'
VERSION='2.1.2'
CHART=https://github.com/cyberark/conjur-oss-helm-chart/releases/download/v$VERSION/conjur-oss-$VERSION.tgz

TMP_VALUES=$(mktemp --tmpdir=/tmp values.yaml.XXXXXX)
if ! [ -r "$TMP_VALUES" ]; then
    printf 'failed to create tmp file %s' "$TMP_VALUES" >&2
    exit 1
fi

DATA_KEY="$(podman run --rm quay.io/cyberark/conjur data-key generate)"
INIT_AUTHENTICATORS='authn'
LOG_LEVEL=info
cat >"$TMP_VALUES" <<EOF
authenticators: "$INIT_AUTHENTICATORS"
dataKey: $DATA_KEY
account:
  create: true
  name: $CONJUR_ACCOUNT
service:
  external:
    enabled: false
logLevel: $LOG_LEVEL
EOF

HELM="helm -n $CONJUR_NAMESPACE"

RELEASE=$($HELM list -q --filter="^${RELEASE_NAME}$")
if [ -z "$RELEASE" ]; then
    $HELM install \
        --create-namespace \
        -f "$TMP_VALUES" \
        $RELEASE_NAME $CHART
    rm -f "$TMP_VALUES"
else
    echo "$RELEASE_NAME already exists, not sure what to code in here to operate on an existing release" >&2
fi
