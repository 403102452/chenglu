#!/bin/zsh
set -e
cd -- "${0:A:h}"
# Enable the already authenticated desktop-license workflow for the local launcher.
# An explicit 0 remains available for maintenance.
export CHENGLU_CLIENT_AUTHORITY="${CHENGLU_CLIENT_AUTHORITY:-1}"
# Load the operator-provisioned IPQS key path on every local launch.
# The lookup service still validates the private file before using it.
if [[ -z "${CHENGLU_IPQS_KEY_FILE:-}" && -f .secrets/ipqs-api-key.txt && ! -L .secrets/ipqs-api-key.txt ]]; then
  export CHENGLU_IPQS_KEY_FILE="$PWD/.secrets/ipqs-api-key.txt"
fi
print '澄路前台：http://127.0.0.1:4178/'
print '澄路后台：http://127.0.0.1:4178/admin.html'
if [[ -x .venv/bin/python ]]; then
  exec .venv/bin/python server.py
else
  exec python3 server.py
fi
