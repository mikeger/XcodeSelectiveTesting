#!/usr/bin/env bash
set -euo pipefail

# A retry can happen long after the build, even after another release.
bash .github/scripts/check-version.sh

repo="repos/$GITHUB_REPOSITORY"
archive=xcode-selective-test.tar.gz
bundle=xcode-selective-test.artifactbundle.zip
archive_hash=$(sha256sum "dist/$archive" | cut -d' ' -f1)
checksum=$(swift package compute-checksum "dist/$bundle")

# Only resume a draft created by this workflow run for this exact commit.
draft_name="Release $VERSION (run $GITHUB_RUN_ID)"
draft=$(gh api --paginate "$repo/releases" | jq -cs --arg version "$VERSION" '
  [ .[][] | select(.tag_name == $version) ]
  | if length > 1 then error("Ambiguous release") else .[0] end')
if [[ "$draft" == null ]]; then
  draft=$(gh api "$repo/releases" -F draft=true -f tag_name="$VERSION" \
    -f target_commitish="$GITHUB_SHA" -f name="$draft_name")
fi
id=$(jq -er --arg name "$draft_name" --arg sha "$GITHUB_SHA" '
  select(.draft and .name == $name and .target_commitish == $sha) | .id' <<< "$draft") || {
  echo "::error::Existing release does not belong to this run"
  exit 1
}

gh release upload "$VERSION" "dist/$archive" "dist/$bundle" --clobber
gh api "$repo/releases/$id" | jq -e \
  --arg archive "$archive" --arg archive_hash "sha256:$archive_hash" \
  --arg bundle "$bundle" --arg bundle_hash "sha256:$checksum" '
  .draft and (.assets | length == 2) and
  any(.assets[]; .name == $archive and .state == "uploaded" and .digest == $archive_hash) and
  any(.assets[]; .name == $bundle and .state == "uploaded" and .digest == $bundle_hash)'

notes=$(gh api "$repo/releases/generate-notes" -f tag_name="$VERSION" \
  -f target_commitish="$GITHUB_SHA" --jq .body)
body=$(cat <<NOTES
$notes

### SwiftPM binary target
\`\`\`swift
.binaryTarget(
  name: "xcode-selective-test",
  url: "$GITHUB_SERVER_URL/$GITHUB_REPOSITORY/releases/download/$VERSION/$bundle",
  checksum: "$checksum"
)
\`\`\`
NOTES
)

gh api --method PATCH "$repo/releases/$id" -f name="$VERSION" -f body="$body" \
  -F draft=false --jq .html_url
