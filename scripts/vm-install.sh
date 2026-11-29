#!/usr/bin/env bash
# Copies build/scuttle.app into the Tart VM `scuttle` and launches it there.
set -euo pipefail
cd "$(dirname "$0")/.."

IP="$(tart ip scuttle)"
KEY="${SCUTTLE_VM_KEY:-$(ls ~/.ssh/id_ed25519 ~/.ssh/id_rsa 2>/dev/null | head -1)}"
SSH_OPTS=(-i "$KEY" -o IdentitiesOnly=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/tmp/scuttle-known-hosts)

ssh "${SSH_OPTS[@]}" "admin@$IP" 'pkill -f scuttle.app; mkdir -p ~/Applications && rm -rf ~/Applications/scuttle.app'
scp -rq "${SSH_OPTS[@]}" build/scuttle.app "admin@$IP:Applications/"
ssh "${SSH_OPTS[@]}" "admin@$IP" 'open ~/Applications/scuttle.app'
echo "launched scuttle.app in the VM at $IP"
