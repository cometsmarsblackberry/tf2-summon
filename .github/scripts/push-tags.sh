#!/usr/bin/env bash
# Tag a local image with each tag listed on standard input, one per line, and
# push it.
#
# GHCR sometimes answers 404 when asked for a layer it has just accepted.
# Docker reports that as "unknown blob" and gives up without retrying. Layers
# that were already uploaded are kept, so each new attempt has less to push.
set -Eeuo pipefail

source_image="${1:?Usage: push-tags.sh SOURCE_IMAGE <TAGS}"
max_attempts=5

push_tag() {
  local tag="$1"
  local attempt delay

  for ((attempt = 1; attempt <= max_attempts; attempt++)); do
    if docker push "${tag}"; then
      return 0
    fi

    if ((attempt < max_attempts)); then
      delay=$((attempt * 10))
      echo "::warning::Push ${attempt} of ${max_attempts} failed for ${tag}; retrying in ${delay} seconds"
      sleep "${delay}"
    fi
  done

  echo "::error::Unable to push ${tag} after ${max_attempts} attempts"
  return 1
}

mapfile -t tags
for tag in "${tags[@]}"; do
  test -n "${tag}" || continue
  docker tag "${source_image}" "${tag}"
  push_tag "${tag}"
done
