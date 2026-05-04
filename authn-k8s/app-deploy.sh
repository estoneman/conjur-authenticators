#!/usr/bin/env bash

set -o errexit
set -o nounset
set -o pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
source "$SCRIPT_DIR/lib/common.sh"

readonly -a CONJUR_SETUP_METHODS=(
    "secrets-provider-for-k8s"
    "k8s-authenticator-client"
)

APP=""
APP_NAMESPACE=""
CONJUR_SETUP_METHOD=""

usage() {
    log "usage: $0 --app NAME --namespace NS --setup-method METHOD"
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
    [[ -n "$CONJUR_SETUP_METHOD" ]] || usage_error "--setup-method is required"
    valid_setup_method "$CONJUR_SETUP_METHOD" || usage_error "$CONJUR_SETUP_METHOD: invalid setup method"
}

render_deployment_template() {
    # $1 => output directory

    local output_dir deployment_variables
    output_dir="${1:?missing output directory}"

    deployment_variables="$SCRIPT_DIR/deployment/variables/$APP.json"
    if ! [ -r "$deployment_variables" ]; then
        die "$deployment_variables: file not found"
    fi

    python "$SCRIPT_DIR/render-template.py" \
        --template deployment.yml \
        --directory "$SCRIPT_DIR/deployment/templates" \
        --output "$output" \
        --variables-file "$deployment_variables"
}

main() {
    parse_args "$@"
    require_commands python

    local kubectl_cmd
    local deployment_out

    kubectl_cmd="$(resolve_kubectl $APP_NAMESPACE)"
    deployment_out="$SCRIPT_DIR/deployment/apps/$APP"

    render_deployment_template $deployment_out
    $kubectl_cmd apply -f "$deployment_out/deployment.yml"
}

main "$@"
