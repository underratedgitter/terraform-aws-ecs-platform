#!/usr/bin/env bash
# Checks render-task-definition.sh against a recorded describe-task-definition
# response. Needs only bash and jq.
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
render="$here/render-task-definition.sh"
fixture="$here/testdata/describe-task-definition.json"
repository="123456789012.dkr.ecr.ap-south-1.amazonaws.com/ecs-platform-dev"
image="${repository}@sha256:$(printf 'a%.0s' {1..64})"
fail=0

check() { # description, jq filter that must print true
  if [ "$(jq -r "$2" <<<"$out")" != "true" ]; then
    echo "FAIL: $1" >&2
    fail=1
  else
    echo "ok:   $1"
  fi
}

out="$("$render" "$fixture" "$image")"

check "image is replaced" ".containerDefinitions[0].image == \"$image\""
check "other container settings are kept" '.containerDefinitions[0].memory == 256 and (.containerDefinitions[0].secrets | length) == 1'
check "roles and network mode are kept" '.networkMode == "bridge" and (.taskRoleArn | endswith("-task")) and (.executionRoleArn | endswith("-execution"))'
check "tags come across" '.tags == [{"key": "Environment", "value": "dev"}]'
check "read-only fields are dropped" 'has("taskDefinitionArn") | not'
check "read-only fields are dropped (revision, status, registeredAt)" '(has("revision") or has("status") or has("registeredAt") or has("requiresAttributes") or has("compatibilities")) | not'
check "empty lists are dropped" '(has("volumes") or has("placementConstraints")) | not'

# A tag can be moved or missing; only a full digest names one image.
for bad in "${repository}:abc1234" "${repository}@sha256:abc1234" "${repository}@"; do
  if "$render" "$fixture" "$bad" >/dev/null 2>&1; then
    echo "FAIL: ${bad} must be rejected" >&2
    fail=1
  else
    echo "ok:   ${bad} is rejected"
  fi
done

# More than one container must fail loudly, not silently swap the wrong image.
two="$(mktemp)"
trap 'rm -f "$two"' EXIT
jq '.taskDefinition.containerDefinitions += [{"name": "sidecar", "image": "x"}]' "$fixture" >"$two"
if "$render" "$two" "$image" >/dev/null 2>&1; then
  echo "FAIL: two containers must be rejected" >&2
  fail=1
else
  echo "ok:   two containers are rejected"
fi

exit "$fail"
