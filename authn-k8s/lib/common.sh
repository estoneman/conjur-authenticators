#!/usr/bin/env bash

set -o errexit
set -o nounset
set -o pipefail

readonly RESET=$'\e[0m'
readonly RED=$'\e[31m'
readonly GREEN=$'\e[32m'
readonly YELLOW=$'\e[33m'

log() {
  echo "$*" >&2
}

log_error() {
  log "[${RED}ERROR${RESET}] $*"
}

log_info() {
  log "[${YELLOW}INFO${RESET}] $*"
}

log_ok() {
  log "[${GREEN}OK${RESET}] $*"
}

die() {
  log_error "$*"
  exit 1
}

usage_error() {
  local msg="${1:-invalid arguments}"
  log_error "$msg"
  usage
  exit 1
}

cmd_exists() {
  local cmd="${1:?missing command name}"
  command -v "$cmd" >/dev/null 2>&1
}

require_commands() {
  local cmd
  for cmd in "$@"; do
    cmd_exists "$cmd" || die "$cmd: command not found"
  done
}

resolve_kubectl() {
  local namespace="${1:-}"
  local -a cmd

  if cmd_exists minikube; then
    cmd=(minikube kubectl --)
  elif cmd_exists kubectl; then
    cmd=(kubectl)
  else
    die "kubectl: command not found"
  fi

  if [[ -n "$namespace" ]]; then
    cmd+=(-n "$namespace")
  fi

  printf '%s\n' "${cmd[*]}"
}

helm_release_exists() {
  local helm_cmd="${1:?missing helm command}"
  local release_name="${2:?missing release name}"

  [[ -n "$($helm_cmd list -q --filter="^${release_name}$")" ]]
}

ensure_helm_repo() {
  local repo_name="${1:?missing repo name}"
  local repo_url="${2:?missing repo url}"

  if ! helm repo list | awk '{print $1}' | grep -qx "$repo_name"; then
    helm repo add "$repo_name" "$repo_url"
  fi
}

get_conjur_deployment() {
  local kubectl_cmd="${1:?missing kubectl command}"
  $kubectl_cmd get deploy -o jsonpath='{.items[0].metadata.name}'
}

get_conjur_pod() {
  local kubectl_cmd="${1:?missing kubectl command}"
  local deployment="${2:?missing deployment name}"
  $kubectl_cmd get pod -l app="$deployment" -o jsonpath='{.items[0].metadata.name}'
}

get_conjur_node_port() {
  local kubectl_cmd="${1:?missing kubectl command}"
  local deployment="${2:?missing deployment name}"
  $kubectl_cmd get svc -l app="$deployment" -o jsonpath='{.items[0].spec.ports[0].nodePort}'
}

conjur_run_script() {
  local script_path="${1:?missing script path}"
  local node_port="${2:?missing node port}"
  local conjur_host="${3:?missing conjur host}"

  podman run --rm \
    --env NODE_PORT="$node_port" \
    --userns=keep-id \
    --network host \
    --add-host "${conjur_host}:host-gateway" \
    -v ./mnt:/mnt:Z \
    -v "$script_path:/tmp/${script_path##*/}:Z" \
    --entrypoint "$script_path" \
    cyberark/conjur-cli:9
}

cleanup_file() {
  local path="${1:-}"
  [[ -n "$path" && -f "$path" ]] && rm -f "$path"
}
