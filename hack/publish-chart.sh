#!/usr/bin/env bash
set -euo pipefail

CHART_TGZ=${1:?usage: publish-chart.sh <chart-tgz> <branch> <charts-url>}
BRANCH=${2:?usage: publish-chart.sh <chart-tgz> <branch> <charts-url>}
CHARTS_URL=${3:?usage: publish-chart.sh <chart-tgz> <branch> <charts-url>}
REPOSITORY=${GITHUB_REPOSITORY:?GITHUB_REPOSITORY must be set}

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

# CHART_REMOTE is overridden only by hack/test-chart-digest.sh, which pushes to a local bare repo.
if [[ -z "${CHART_REMOTE:-}" ]]; then
  install -m 600 /dev/null "$WORK/key"
  printf '%s\n' "${CHART_DEPLOY_KEY:?CHART_DEPLOY_KEY must be set}" > "$WORK/key"
  echo 'github.com ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl' > "$WORK/known_hosts"
  export GIT_SSH_COMMAND="ssh -i $WORK/key -o IdentitiesOnly=yes -o UserKnownHostsFile=$WORK/known_hosts"
  CHART_REMOTE=git@github.com:${REPOSITORY}.git
fi

git clone --quiet --depth 1 --branch "$BRANCH" "$CHART_REMOTE" "$WORK/site"

NAME=$(basename "$CHART_TGZ")
# Released charts are append-only: a second publish of a version would replace bytes
# that users have already installed while index.yaml keeps the old digest.
if [[ -e "$WORK/site/$NAME" ]]; then
  echo "$NAME is already published on $BRANCH; refusing to overwrite it" >&2
  exit 1
fi

mkdir "$WORK/new"
cp "$CHART_TGZ" "$WORK/new/$NAME"
if [[ -f "$WORK/site/index.yaml" ]]; then
  helm repo index "$WORK/new" --url "$CHARTS_URL" --merge "$WORK/site/index.yaml"
else
  helm repo index "$WORK/new" --url "$CHARTS_URL"
fi
mv -f "$WORK/new/$NAME" "$WORK/new/index.yaml" "$WORK/site/"

git -C "$WORK/site" add "$NAME" index.yaml
git -C "$WORK/site" -c user.name="github-actions[bot]" -c user.email="41898282+github-actions[bot]@users.noreply.github.com" \
  commit --quiet -m "Publish $NAME"
git -C "$WORK/site" push --quiet origin "HEAD:${BRANCH}"
