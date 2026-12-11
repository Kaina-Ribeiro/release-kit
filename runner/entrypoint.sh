#!/usr/bin/env bash
# Registers this runner on its repository once (a registration token lasts an hour) and keeps its
# identity in /state, so a restart needs no new token. Then waits for jobs.
set -euo pipefail
cd /home/runner
# A turn from before a restart: its process is gone, and its number may now be another one's.
rm -f /tmp/turn
identity=(.runner .credentials .credentials_rsaparams)
if [ -f /state/.runner ]; then
  for f in "${identity[@]}"; do cp "/state/$f" .; done
else
  : "${REPO:?REPO is empty: start it with ligar.ps1}"
  : "${RUNNER_TOKEN:?RUNNER_TOKEN is empty: start it with ligar.ps1, which asks GitHub for one}"
  ./config.sh --unattended --replace --url "https://github.com/$REPO" --token "$RUNNER_TOKEN" \
    --name "$RUNNER_NAME" --labels "$RUNNER_LABELS" --work /home/runner/_work
  cp "${identity[@]}" /state/
fi
unset RUNNER_TOKEN
exec ./run.sh
