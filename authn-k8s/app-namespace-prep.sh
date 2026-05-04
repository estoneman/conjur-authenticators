#!/usr/bin/env bash

set -o errexit
set -o nounset
set -o pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
source "$SCRIPT_DIR/lib/common.sh"

readonly CONJUR_NAMESPACE="cyberark-conjur"
readonly CHART="cyberark/conjur-config-namespace-prep"
readonly CHART_DIR="${CHART#*/}"
readonly CONJUR_HOST="conjur.myorg.com"
readonly TMP_SCRIPT="$(mktemp -p /tmp app-policy-load-XXXXXX)"

readonly -a CONJUR_SETUP_METHODS=(
    "secrets-provider-for-k8s"
    "k8s-authenticator-client"
)

APP=""
APP_NAMESPACE=""
AUTHENTICATOR_ID=""
CONJUR_SETUP_METHOD=""

usage() {
    log "usage: $0 --app NAME --namespace NS --authenticator-id ID --setup-method METHOD"
    log "valid setup methods:"
    local method
    for method in "${CONJUR_SETUP_METHODS[@]}"; do
      log "  - $method"
    done
}

valid_setup_method() {
    local candidate="${1:?missing setup method}"
    local method
    for method in "${CONJUR_SETUP_METHODS[@]}"; do
      [[ "$candidate" == "$method" ]] && return 0
    done
    return 1
}

parse_args() {
    while [[ $# -gt 0 ]]; do
      case "$1" in
        --app)
          APP="${2:-}"
          shift 2
          ;;
        --namespace)
          APP_NAMESPACE="${2:-}"
          shift 2
          ;;
        --authenticator-id)
          AUTHENTICATOR_ID="${2:-}"
          shift 2
          ;;
        --setup-method)
          CONJUR_SETUP_METHOD="${2:-}"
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

    [[ -n "$APP" ]] || usage_error "--app is required"
    [[ -n "$APP_NAMESPACE" ]] || usage_error "--namespace is required"
    [[ -n "$AUTHENTICATOR_ID" ]] || usage_error "--authenticator-id is required"
    [[ -n "$CONJUR_SETUP_METHOD" ]] || usage_error "--setup-method is required"
    valid_setup_method "$CONJUR_SETUP_METHOD" || usage_error "$CONJUR_SETUP_METHOD: invalid setup method"
}

ensure_chart_ready() {
    ensure_helm_repo "cyberark" "https://cyberark.github.io/helm-charts"

    if [[ ! -d "$CHART_DIR" ]]; then
      helm pull --untar "$CHART"
    fi

    yq -i '.test.mock.conjurSslCertificate = ""' "$CHART_DIR/values.yaml"
}

install_namespace_prep_chart() {
    local helm_cmd="helm -n $APP_NAMESPACE"
    local release_name="${APP_NAMESPACE}-ns-prep"

    if helm_release_exists "$helm_cmd" "$release_name"; then
      log_info "${APP_NAMESPACE}: namespace already prepared"
      return 0
    fi

    $helm_cmd install "$release_name" "$CHART_DIR" \
      --create-namespace \
      --set "authnK8s.namespace=$CONJUR_NAMESPACE" \
      --set "authnK8s.goldenConfigMap=${AUTHENTICATOR_ID}-conjur-configmap"
}

ensure_service_account() {
    local kubectl_cmd="${1:?missing kubectl command}"
    local sa_name

    sa_name="$(
      $kubectl_cmd -n "$APP_NAMESPACE" get sa \
        -o jsonpath="{.items[?(@.metadata.name == \"${APP}\")].metadata.name}"
    )"

    if [[ -z "$sa_name" ]]; then
      $kubectl_cmd -n "$APP_NAMESPACE" create sa "$APP"
      log_ok "${APP_NAMESPACE}/${APP}: service account created"
    else
      log_info "${APP_NAMESPACE}/${APP}: service account already exists"
    fi
}

render_policy_templates() {
    local host_variables secrets_variables

    host_variables="$SCRIPT_DIR/policy/variables/apps/$APP/$CONJUR_SETUP_METHOD.json"
    if ! [ -r "$host_variables" ]; then
        die "$host_variables: file not found"
    fi

    python render-template.py \
      --template "$CONJUR_SETUP_METHOD.yml" \
      --directory "$SCRIPT_DIR/policy/templates" \
      --output "$SCRIPT_DIR/mnt/policy/apps/$APP" \
      --variables-file "$host_variables"

    secrets_variables="$SCRIPT_DIR/policy/variables/apps/$APP/secrets.json"
    if ! [ -f "$secrets_variables" ]; then
        die "$secrets_variables: file not found"
    fi

    python render-template.py \
      --template secrets.yml \
      --directory policy/templates \
      --output "mnt/policy/apps/$APP" \
      --variables-file "$secrets_variables"
}

load_app_policy() {
    local kubectl_conjur
    local conjur_deployment
    local node_port
    local tmp_script

    kubectl_conjur="$(resolve_kubectl "$CONJUR_NAMESPACE")"
    conjur_deployment="$(get_conjur_deployment "$kubectl_conjur")"
    node_port="$(get_conjur_node_port "$kubectl_conjur" "$conjur_deployment")"

    trap 'cleanup_file "$TMP_SCRIPT"' EXIT

    cat >"$TMP_SCRIPT" <<EOF
#!/usr/bin/env bash
set -o errexit
set -o nounset
set -o pipefail

/mnt/scripts/conjur-login.sh
conjur policy load -b root -f /mnt/policy/apps/$APP/$CONJUR_SETUP_METHOD.yml
conjur policy load -b root -f /mnt/policy/apps/$APP/secrets.yml
echo please load values into the following variables:
conjur list -k variable -s $APP
EOF

    chmod 0755 "$TMP_SCRIPT"
    conjur_run_script "$TMP_SCRIPT" "$node_port" "$CONJUR_HOST"
}

main() {
    parse_args "$@"
    require_commands helm yq podman python

    local kubectl_cmd
    kubectl_cmd="$(resolve_kubectl)"

    ensure_chart_ready
    install_namespace_prep_chart
    ensure_service_account "$kubectl_cmd"
    render_policy_templates
    load_app_policy
}

main "$@"
