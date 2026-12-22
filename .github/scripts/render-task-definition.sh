#!/usr/bin/env bash
# Turn `aws ecs describe-task-definition --include TAGS` output into the input
# for `aws ecs register-task-definition`, with the application image replaced.
#
#   render-task-definition.sh <describe-output.json> <repository@sha256:digest>
#
# The image must be a digest: a tag would let the running image differ from the
# one the pipeline pushed.
#
# Whitelists the fields register-task-definition accepts, rather than deleting
# the read-only ones: a field AWS adds to the describe output later then cannot
# break registration.
set -euo pipefail

if [ "$#" -ne 2 ]; then
  echo "usage: $0 <describe-output.json> <repository@sha256:digest>" >&2
  exit 2
fi

if ! [[ "$2" =~ ^[^@]+@sha256:[0-9a-f]{64}$ ]]; then
  echo "expected repository@sha256:digest, got: $2" >&2
  exit 2
fi

jq --arg image "$2" '
  (.taskDefinition + {tags: (.tags // [])})
  | .containerDefinitions |= (
      if length == 1 then .[0].image = $image
      else error("expected exactly one container, found \(length)") end
    )
  | {
      family, taskRoleArn, executionRoleArn, networkMode, containerDefinitions,
      volumes, placementConstraints, requiresCompatibilities, cpu, memory, tags
    }
  | with_entries(select(.value != null and .value != []))
' "$1"
