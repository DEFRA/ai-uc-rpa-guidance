#!/bin/bash

# Fail if any dependency or container image is not pinned, as required by the
# AICE Python and Docker style guides:
#   - every pyproject.toml dependency (project and all dependency groups) uses ==
#   - every Dockerfile FROM has an exact tag (not latest) and is not built from an ARG
#   - every Compose image is pinned as image:tag@sha256:<digest>
set -euo pipefail

errors=0

fail() {
  echo "ERROR: $1"
  errors=$((errors + 1))
}

check_pyproject_toml() {
  local filename="$1"
  local unpinned

  unpinned=$(python3 - "$filename" <<'PYEOF'
import sys
import tomllib

with open(sys.argv[1], "rb") as handle:
    data = tomllib.load(handle)

requirements = list(data.get("project", {}).get("dependencies", []))
for group in data.get("dependency-groups", {}).values():
    requirements.extend(item for item in group if isinstance(item, str))

for requirement in requirements:
    if "==" not in requirement:
        print(requirement)
PYEOF
)

  if [[ -n "$unpinned" ]]; then
    fail "Unpinned dependencies found in $filename:"
    echo "$unpinned"
  fi
}

check_dockerfile() {
  local filename="$1"
  local stages=()
  local line image

  while IFS= read -r line; do
    [[ "$line" =~ ^[[:space:]]*[Ff][Rr][Oo][Mm][[:space:]]+ ]] || continue

    # Drop the FROM keyword and any --platform style flags
    image=$(echo "$line" | awk '{for (i = 2; i <= NF; i++) if ($i !~ /^--/) { print $i; exit }}')

    # Is this FROM building on an earlier stage?
    local stage is_stage=false
    for stage in "${stages[@]+"${stages[@]}"}"; do
      [[ "$image" == "$stage" ]] && is_stage=true
    done

    if [[ "$line" =~ [[:space:]][Aa][Ss][[:space:]]+([^[:space:]]+) ]]; then
      stages+=("${BASH_REMATCH[1]}")
    fi

    if [[ "$image" == *'${'* || "$image" == *'$'* ]]; then
      fail "$filename: FROM uses a build argument: $line"
      continue
    fi

    [[ "$image" == "scratch" ]] && continue

    [[ "$is_stage" == true ]] && continue

    local name_and_tag="${image%%@*}"
    local tag=""
    if [[ "${name_and_tag##*/}" == *:* ]]; then
      tag="${name_and_tag##*:}"
    fi

    if [[ -z "$tag" || "$tag" == "latest" ]]; then
      fail "$filename: FROM has no exact tag: $line"
    fi
  done < "$filename"
}

check_compose_file() {
  local filename="$1"
  local line

  while IFS= read -r line; do
    if [[ "$line" =~ ^[[:space:]]*image:[[:space:]]*(.+)$ ]]; then
      local image="${BASH_REMATCH[1]}"
      image="${image%%#*}"
      if [[ ! "$image" =~ ^[^@[:space:]]+:[^@[:space:]]+@sha256:[0-9a-f]{64}[[:space:]]*$ ]]; then
        fail "$filename: image is not pinned as image:tag@sha256:<digest>: $line"
      fi
    fi
  done < "$filename"
}

check_pyproject_toml "pyproject.toml"

while IFS= read -r -d '' dockerfile; do
  check_dockerfile "$dockerfile"
done < <(find . -path ./.venv -prune -o -path ./node_modules -prune -o \( -name 'Dockerfile' -o -name 'Dockerfile.*' -o -name '*.Dockerfile' \) -type f -print0)

while IFS= read -r -d '' compose_file; do
  check_compose_file "$compose_file"
done < <(find . -path ./.venv -prune -o -path ./node_modules -prune -o \( -name 'compose*.yaml' -o -name 'compose*.yml' -o -name 'docker-compose*.yaml' -o -name 'docker-compose*.yml' \) -type f -print0)

if [[ $errors -gt 0 ]]; then
  echo "Found $errors unpinned dependency problem(s)."
  exit 1
fi

echo "All dependencies are properly pinned."
exit 0
