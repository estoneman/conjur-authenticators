#!/usr/bin/env bash

set -uo pipefail

[ -z "$NODE_PORT" ] && {
  echo 'NODE_PORT: environment variable not set'
  exit 1
}

conjur init oss -u https://conjur.myorg.com:$NODE_PORT -a myorg --self-signed
conjur login -i admin -p "$(awk '/myorg:user:admin/ { print $2 }' /mnt/scripts/.apikeys/user.admin)"
conjur whoami
