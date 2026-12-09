#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat <<'EOF'
Usage: build-images.sh [VERSION] [--load | --push REPOSITORY [--release-aliases]]

Build the manager for linux/amd64 and linux/arm64 from this checkout.
By default VERSION comes from .patched-version and the OCI archive is written to
dist/factorio-stack-manager-VERSION.oci.tar.

  --load             Build for the local Docker host and load the image there.
  --push REPOSITORY  Publish VERSION to the named Docker repository.
  --release-aliases  Also publish MAJOR.MINOR, MAJOR and latest for an X.Y.Z release.

Set BUILDX_BUILDER to use an existing multi-platform builder.
EOF
}

die() { echo "$*" >&2; exit 1; }

case ${1:-} in -h|--help) usage; exit 0 ;; esac
repo_dir=$(cd "$(dirname "$0")/.." && pwd)
number='(0|[1-9][0-9]*)'
if [[ $# -gt 0 && $1 != --* ]]; then
  version=$1
  shift
else
  version=$(cat "$repo_dir/.patched-version")
  [[ $version =~ ^$number\.$number\.$number-patched-[1-9][0-9]*$ ]] ||
    die "Expected UPSTREAM_VERSION-patched-N in .patched-version, with N starting at 1."
fi
[[ $version =~ ^[a-zA-Z0-9_][a-zA-Z0-9_.-]{0,127}$ ]] || die "Invalid Docker version tag: $version"

repository=factorio-stack-manager
output=archive
if [[ ${1:-} == --push ]]; then
  repository=${2:-}
  [[ -n $repository && $repository != -* && $repository != */ && $repository != *@* && ${repository##*/} != *:* ]] ||
    die "Pass an image repository without a tag or digest after --push."
  output=push
  shift 2
elif [[ ${1:-} == --load ]]; then
  output=load
  shift
fi
tags=(--tag "$repository:$version")
if [[ ${1:-} == --release-aliases ]]; then
  [[ $output == push ]] || die "--release-aliases requires --push REPOSITORY."
  [[ $version =~ ^$number\.$number\.$number$ ]] || die "--release-aliases requires an X.Y.Z version."
  tags+=(--tag "$repository:${version%.*}" --tag "$repository:${version%%.*}" --tag "$repository:latest")
  shift
fi
[[ $# == 0 ]] || { usage >&2; exit 1; }

# The docker-container driver can export both architectures even when the
# local Docker image store only supports one. Reuse its cache between builds.
builder=${BUILDX_BUILDER:-fsm-images}
platform=linux/amd64,linux/arm64
if [[ $output == load ]]; then
  builder=${BUILDX_BUILDER:-default}
  platform=$(docker version --format '{{.Server.Os}}/{{.Server.Arch}}')
elif [[ -z ${BUILDX_BUILDER:-} ]] && ! docker buildx inspect "$builder" >/dev/null 2>&1; then
  docker buildx create --driver docker-container --name "$builder" >&2 ||
    docker buildx inspect "$builder" >/dev/null
fi
args=(--builder "$builder" --platform "$platform"
      --build-arg "APP_VERSION=$version" --label "org.opencontainers.image.version=$version")
if revision=$(git -C "$repo_dir" rev-parse --verify HEAD 2>/dev/null); then
  args+=(--label "org.opencontainers.image.revision=$revision")
fi

if [[ $output != archive ]]; then
  docker buildx build "${args[@]}" "${tags[@]}" "--$output" "$repo_dir"
else
  mkdir -p "$repo_dir/dist"
  archive="$repo_dir/dist/factorio-stack-manager-$version.oci.tar"
  tmp=$(mktemp "$archive.XXXXXX")
  trap 'rm -f -- "$tmp"' EXIT
  docker buildx build "${args[@]}" "${tags[@]}" --output type=oci,dest=- "$repo_dir" > "$tmp"
  mv -f -- "$tmp" "$archive"
  echo "Built $archive"
fi
