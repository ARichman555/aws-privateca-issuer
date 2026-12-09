#!/usr/bin/env bash
# Builds the complete GitHub Pages site for the Helm repository: the root holds the
# release channel and beta/ the beta channel. Pages from Actions replaces the whole
# site on every deploy, so the current site is downloaded first and every existing
# index entry is carried over unchanged.
set -euo pipefail

SITE_URL=${1:?usage: build-chart-site.sh <site-url> <out-dir> [<channel> <chart-tgz>]}
OUT=${2:?usage: build-chart-site.sh <site-url> <out-dir> [<channel> <chart-tgz>]}
CHANNEL=${3:-}
CHART_TGZ=${4:-}
SITE_URL=${SITE_URL%/}

declare -A CHANNEL_PATH=([release]="" [beta]="beta")
if [[ -n "$CHANNEL" && -z "${CHANNEL_PATH[$CHANNEL]+x}" ]]; then
  echo "unknown channel '$CHANNEL'" >&2
  exit 1
fi

mkdir -p "$OUT"
if [[ -n "$(ls -A "$OUT")" ]]; then
  echo "$OUT must be empty" >&2
  exit 1
fi
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

fetch() {
  # The query string makes the Pages CDN miss its cache, so a deploy never rebuilds
  # from a copy that predates the previous deploy (Pages caches for max-age=600).
  curl -fsSL --retry 3 -o "$2" "$1?nocache=$(date +%s%N)"
}

for ch in release beta; do
  path=${CHANNEL_PATH[$ch]}
  dir="$OUT${path:+/$path}"
  base="$SITE_URL${path:+/$path}"
  mkdir -p "$dir"
  if fetch "$base/index.yaml" "$dir/index.yaml" 2>/dev/null; then
    src=live
  else
    seed_var="SEED_DIR_${ch^^}"
    seed=${!seed_var:-}
    if [[ -z "$seed" ]]; then
      echo "$base/index.yaml is unreachable and $seed_var is not set" >&2
      exit 1
    fi
    cp "$seed/index.yaml" "$dir/index.yaml"
    from_var="SEED_URL_FROM_${ch^^}"
    if [[ -n "${!from_var:-}" ]]; then
      FROM="${!from_var%/}/" TO="$base/" yq -i '(.entries[][].urls[]) |= sub("^" + strenv(FROM), strenv(TO))' "$dir/index.yaml"
    fi
    src=seed
  fi
  cp "$dir/index.yaml" "$WORK/$ch-before.yaml"

  # Re-host every archive the index serves from this site; entries pointing at other
  # hosts are kept as they are.
  yq -r '.entries[][] | .urls[0] + " " + .digest' "$dir/index.yaml" | while read -r url digest; do
    [[ "$url" == "$base/"* ]] || continue
    name=${url#"$base/"}
    if [[ "$src" == seed ]]; then
      cp "$seed/$name" "$dir/$name"
    else
      fetch "$url" "$dir/$name"
    fi
    echo "$digest  $dir/$name" | sha256sum -c --quiet - || { echo "$url does not match its index digest" >&2; exit 1; }
  done
  echo "$ch: $(yq '[.entries[][]] | length' "$dir/index.yaml") versions from $src"
done

if [[ -n "$CHANNEL" ]]; then
  path=${CHANNEL_PATH[$CHANNEL]}
  dir="$OUT${path:+/$path}"
  name=$(basename "$CHART_TGZ")
  version=$(helm show chart "$CHART_TGZ" | yq .version)
  # Released charts are append-only: a second publish of a version would replace bytes
  # that users have already installed.
  if [[ -e "$dir/$name" ]] || [[ $(V="$version" yq '[.entries[][] | select(.version == strenv(V))] | length' "$dir/index.yaml") != 0 ]]; then
    echo "$version is already published on the $CHANNEL channel; refusing to overwrite it" >&2
    exit 1
  fi
  mkdir "$WORK/new"
  cp "$CHART_TGZ" "$WORK/new/$name"
  helm repo index "$WORK/new" --url "$SITE_URL${path:+/$path}" --merge "$dir/index.yaml"
  cp "$WORK/new/$name" "$WORK/new/index.yaml" "$dir/"
fi

# A rebuild may only add versions to what it downloaded.
for ch in release beta; do
  path=${CHANNEL_PATH[$ch]}
  missing=$(yq -r '.entries[][] | .name + " " + .version' "$WORK/$ch-before.yaml" | sort | comm -23 - <(yq -r '.entries[][] | .name + " " + .version' "$OUT${path:+/$path}/index.yaml" | sort))
  if [[ -n "$missing" ]]; then
    echo "the rebuilt $ch index would drop: $missing" >&2
    exit 1
  fi
done
