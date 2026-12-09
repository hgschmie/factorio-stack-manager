#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat <<'EOF'
Usage: build-images.sh [VERSION] [--push REPOSITORY [--release-aliases]]

Build the manager for linux/amd64 and linux/arm64 from this checkout.
By default VERSION is dev and the OCI archive is written to
dist/factorio-stack-manager-VERSION.oci.tar.

  --push REPOSITORY  Publish VERSION to the named Docker repository.
  --release-aliases  Also publish MAJOR.MINOR, MAJOR and latest for an X.Y.Z release.

Set BUILDX_BUILDER to use an existing multi-platform builder.
EOF
}

die() { echo "$*" >&2; exit 1; }

case ${1:-} in -h|--help) usage; exit 0 ;; esac
version=dev
if [[ $# -gt 0 && $1 != --* ]]; then
  version=$1
  shift
fi
[[ $version =~ ^[a-zA-Z0-9_][a-zA-Z0-9_.-]{0,127}$ ]] || die "Invalid Docker version tag: $version"

repo_dir=$(cd "$(dirname "$0")/.." && pwd)
repository=factorio-stack-manager
publish=false
if [[ ${1:-} == --push ]]; then
  repository=${2:-}
  [[ -n $repository && $repository != -* && $repository != */ && $repository != *@* && ${repository##*/} != *:* ]] ||
    die "Pass an image repository without a tag or digest after --push."
  publish=true
  shift 2
fi
tags=(--tag "$repository:$version")
if [[ ${1:-} == --release-aliases ]]; then
  [[ $publish == true ]] || die "--release-aliases requires --push REPOSITORY."
  number='(0|[1-9][0-9]*)'
  [[ $version =~ ^$number\.$number\.$number$ ]] || die "--release-aliases requires an X.Y.Z version."
  tags+=(--tag "$repository:${version%.*}" --tag "$repository:${version%%.*}" --tag "$repository:latest")
  shift
fi
[[ $# == 0 ]] || { usage >&2; exit 1; }

# The docker-container driver can export both architectures even when the
# local Docker image store only supports one. Reuse its cache between builds.
builder=${BUILDX_BUILDER:-fsm-images}
if [[ -z ${BUILDX_BUILDER:-} ]] && ! docker buildx inspect "$builder" >/dev/null 2>&1; then
  docker buildx create --driver docker-container --name "$builder" >&2 ||
    docker buildx inspect "$builder" >/dev/null
fi
args=(--builder "$builder" --platform linux/amd64,linux/arm64
      --build-arg "APP_VERSION=$version" --label "org.opencontainers.image.version=$version")
if revision=$(git -C "$repo_dir" rev-parse --verify HEAD 2>/dev/null); then
  args+=(--label "org.opencontainers.image.revision=$revision")
fi

if [[ $publish == true ]]; then
  docker buildx build "${args[@]}" "${tags[@]}" --push "$repo_dir"
else
  mkdir -p "$repo_dir/dist"
  archive="$repo_dir/dist/factorio-stack-manager-$version.oci.tar"
  tmp=$(mktemp "$archive.XXXXXX")
  trap 'rm -f -- "$tmp"' EXIT
  docker buildx build "${args[@]}" "${tags[@]}" --output type=oci,dest=- "$repo_dir" > "$tmp"
  mv -f -- "$tmp" "$archive"
  echo "Built $archive"
fi
