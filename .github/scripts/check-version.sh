#!/usr/bin/env bash
set -euo pipefail

if [[ "$GITHUB_REF" != refs/heads/main || ! "$VERSION" =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]]; then
  echo "::error::Run on main with a version like 0.17.1"
  exit 1
fi
latest=$(gh api "repos/$GITHUB_REPOSITORY/releases/latest" --jq .tag_name)
if [[ "$(printf '%s\n' "$latest" "$VERSION" | sort -V | head -1)" != "$latest" || "$latest" == "$VERSION" ]]; then
  echo "::error::Version must be newer than $latest"
  exit 1
fi
tags=$(gh api "repos/$GITHUB_REPOSITORY/git/matching-refs/tags/$VERSION")
jq -e --arg tag "refs/tags/$VERSION" 'all(.[]; .ref != $tag)' <<< "$tags"
