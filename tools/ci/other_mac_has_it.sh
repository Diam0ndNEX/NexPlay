#!/bin/bash
# Prints the id of another run of this workflow whose main job already works on a Mac (nothing = none).
set -uo pipefail
for id in $(gh api "repos/$GITHUB_REPOSITORY/actions/workflows/build-windows-runtime.yml/runs?per_page=20" \
    -q '.workflow_runs[]|select(.status!="completed")|.id'); do
  [ "$id" = "$GITHUB_RUN_ID" ] && continue
  n=$(gh api "repos/$GITHUB_REPOSITORY/actions/runs/$id/jobs" -q '[.jobs[]|select(.name=="runtime" and .status=="in_progress")]|length' 2>/dev/null || echo 0)
  if [ "$n" = 1 ]; then echo "$id"; exit 0; fi
done
