#!/usr/bin/env bash

set -o errexit
set -o nounset
set -o pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
source "$SCRIPT_DIR/lib/common.sh"

readonly CONJUR_ACCOUNT="myorg"
readonly CONJUR_NAMESPACE="cyberark-conjur"
readonly CONJUR_OSS_K8S_SVC="conjur-oss"
readonly CONJUR_CERT_FILE="conjur-server.pem"
readonly CONJUR_APPLIANCE_URL="conjur.myorg.com"
readonly CHART="cyberark/conjur-config-cluster-prep"
readonly CYBERARK_REPO_URL="https://cyberark.github.io/helm-charts"
readonly TMP_SCRIPT="$(mktemp -p /tmp load-webservice-XXXXXX)"

AUTHENTICATOR_ID=""

usage() {
    log "usage: $0 --authenticator-id ID"
}

parse_args() {
    while [[ $# -gt 0 ]]; do
      case "$1" in
        --authenticator-id)
          AUTHENTICATOR_ID="${2:-}"
          shift 2
          ;;
        -h|--help)
          usage
          exit 0
          ;;
        *)
          usage_error "unknown argument: $1"
          ;;
      esac
    done

    [[ -n "$AUTHENTICATOR_ID" ]] || usage_error "--authenticator-id is required"
}

conjur_cert() {
    local kubectl_conjur="${1:?missing kubectl command}"
    local node_port

    node_port="$(
      $kubectl_conjur get svc "$CONJUR_OSS_K8S_SVC" \
        -o jsonpath='{.spec.ports[0].nodePort}'
    )"

    openssl s_client \
      -connect "${CONJUR_APPLIANCE_URL}:${node_port}" \
      -servername "$CONJUR_APPLIANCE_URL" \
      -showcerts \
      2>/dev/null <<<"q" | sed -ne '/BEGIN/,/END/p'
}

gen_authn_ca() {
    local outdir="${1:?missing output directory}"
    local keyout certout ca_config

    keyout="$outdir/${AUTHENTICATOR_ID}-ca.key"
    certout="$outdir/${AUTHENTICATOR_ID}-ca.cert"

    if [[ -f "$keyout" && -f "$certout" ]]; then
      log_info "$AUTHENTICATOR_ID: ca already generated"
      return 0
    fi

    mkdir -p "$outdir"

    openssl genrsa -out "$keyout" 4096

    ca_config='
[ req ]
distinguished_name = dn
x509_extensions = v3_ca
[ dn ]
[ v3_ca ]
basicConstraints = critical,CA:TRUE
keyUsage = critical,keyCertSign
subjectKeyIdentifier = hash
authorityKeyIdentifier = keyid:always,issuer:always
'

    openssl req -x509 -new -nodes -key "$keyout" -sha1 \
      -days 3650 \
      -set_serial 0x0 \
      -out "$certout" \
      -subj "/CN=conjur.authn-k8s.${AUTHENTICATOR_ID}/OU=Conjur Kubernetes CA/O=${CONJUR_ACCOUNT}" \
      -config <(printf '%s\n' "$ca_config")
}

install_cluster_prep_chart() {
    local helm_cmd="helm -n $CONJUR_NAMESPACE"
    local release_name="${AUTHENTICATOR_ID}-authenticator-setup"
    local cert_base64="${1:?missing certificate}"

    if helm_release_exists "$helm_cmd" "$release_name"; then
      log_info "${AUTHENTICATOR_ID}: already installed"
      return 0
    fi

    $helm_cmd install "$release_name" "$CHART" \
      --set "conjur.account=$CONJUR_ACCOUNT" \
      --set "conjur.applianceUrl=https://${CONJUR_OSS_K8S_SVC}.${CONJUR_NAMESPACE}.svc.cluster.local" \
      --set "conjur.certificateBase64=$cert_base64" \
      --set "authnK8s.configMap.name=${AUTHENTICATOR_ID}-conjur-configmap" \
      --set "authnK8s.authenticatorID=$AUTHENTICATOR_ID" \
      --set "authnK8s.serviceAccount.name=${AUTHENTICATOR_ID}-authn-k8s-sa" \
      --set "authnK8s.clusterRole.name=${AUTHENTICATOR_ID}-conjur-authn-role"
}

render_webservice_template() {
    local webservice_variables

    webservice_variables="$SCRIPT_DIR/policy/variables/webservices/${AUTHENTICATOR_ID}.json"
    if ! [ -r "$webservice_variables" ]; then
        die "$webservice_variables: file not found"
    fi

    python render-template.py \
      --template webservice.yml \
      --directory "$SCRIPT_DIR/policy/templates" \
      --output "$SCRIPT_DIR/mnt/policy/webservices" \
      --variables-file "$webservice_variables"
}

load_webservice_policy_and_ca() {
    local kubectl_conjur="${1:?missing kubectl command}"
    local deployment pod node_port

    deployment="$(get_conjur_deployment "$kubectl_conjur")"
    pod="$(get_conjur_pod "$kubectl_conjur" "$deployment")"
    node_port="$(get_conjur_node_port "$kubectl_conjur" "$deployment")"

    trap 'cleanup_file "$TMP_SCRIPT"' EXIT

    cat >"$TMP_SCRIPT" <<EOF
#!/usr/bin/env bash
set -o errexit
set -o nounset
set -o pipefail

/mnt/scripts/conjur-login.sh
conjur policy load -b root -f /mnt/policy/webservices/$AUTHENTICATOR_ID.yml
conjur variable set \
    -i conjur/authn-k8s/$AUTHENTICATOR_ID/ca/key \
    -v "$(cat mnt/ca/${AUTHENTICATOR_ID}-ca.key)"
conjur variable set \
    -i conjur/authn-k8s/$AUTHENTICATOR_ID/ca/cert \
    -v "$(cat mnt/ca/${AUTHENTICATOR_ID}-ca.cert)"
EOF

    chmod 0755 "$TMP_SCRIPT"

    log_info "$AUTHENTICATOR_ID: adding policy and ca information"
    if ! conjur_run_script "$TMP_SCRIPT" "$node_port" "$CONJUR_APPLIANCE_URL"; then
        log_error "$TMP_SCRIPT: failed to run script in conjur podman container"
        log_info "make sure that you run 'k -n $CONJUR_NAMESPACE port-forward svc/$CONJUR_OSS_K8S_SVC $node_port:443"
        exit 1
    fi

    local authenticator authenticators
    authenticator="authn-k8s/$AUTHENTICATOR_ID"
    authenticators="$(
      $kubectl_conjur exec "$pod" -c "$deployment" -- \
        printenv CONJUR_AUTHENTICATORS 2>/dev/null \
      || true
    )"

    authenticators="${authenticators:-}"
    
    if [[ ",$authenticators," == *",$authenticator,"* ]]; then
      log_info "$authenticator already present in CONJUR_AUTHENTICATORS"
    else
      if [[ -z "$authenticators" ]]; then
        new_value="$authenticator"
      else
        new_value="${authenticators},${authenticator}"
      fi
    
      $kubectl_conjur set env "deployment/${deployment}" \
        "CONJUR_AUTHENTICATORS=$new_value"
    
      log_ok "added $authenticator to CONJUR_AUTHENTICATORS"
    fi
}

main() {
    parse_args "$@"
    require_commands helm openssl podman python base64 sed awk grep

    ensure_helm_repo "cyberark" "$CYBERARK_REPO_URL"

    local kubectl_conjur
    kubectl_conjur="$(resolve_kubectl "$CONJUR_NAMESPACE")"

    log_info "retrieving conjur server cert"
    conjur_cert "$kubectl_conjur" > "$CONJUR_CERT_FILE"

    local conjur_cert_base64
    conjur_cert_base64="$(base64 -w 0 "$CONJUR_CERT_FILE")"

    install_cluster_prep_chart "$conjur_cert_base64"

    log_info "generating ca information for $AUTHENTICATOR_ID"
    gen_authn_ca "mnt/ca"

    log_info "$AUTHENTICATOR_ID: rendering conjur webservice template"
    render_webservice_template

    load_webservice_policy_and_ca "$kubectl_conjur"
}

main "$@"
