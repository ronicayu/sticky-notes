#!/usr/bin/env bash
# Publish a notarized DMG on the update site: a release in the site repository
# and a signed item in the Sparkle feed it serves (on the beta channel for a
# pre-release).
#
# usage: publish-update-site.sh VERSION BUILD DMG NOTES_FILE
# env:   SITE_REPO_TOKEN     token with Contents read/write on the site repo
#        SPARKLE_PRIVATE_KEY the EdDSA key that signs the DMG and the feed
set -euo pipefail

version=$1 build=$2 dmg=$3 notes=$4
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
site_repo=ronicayu/ronicayu.github.io
feed_path=updates/sticky-notes/appcast.xml
tag="sticky-notes-v${version}"
asset=$(basename "$dmg")

if [ -z "${SITE_REPO_TOKEN:-}" ]; then
  echo "::error::SITE_REPO_TOKEN is not set: add a fine-grained token for ${site_repo} (Contents read/write) as a repository secret"
  exit 1
fi
if [ -z "${SPARKLE_PRIVATE_KEY:-}" ]; then
  echo "::error::SPARKLE_PRIVATE_KEY is not set"
  exit 1
fi
export GH_TOKEN="$SITE_REPO_TOKEN"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

if gh release view "$tag" --repo "$site_repo" >/dev/null 2>&1; then
  if gh release download "$tag" --repo "$site_repo" --pattern "$asset" --dir "$work/existing" 2>/dev/null; then
    if ! cmp -s "$work/existing/$asset" "$dmg"; then
      echo "::error::${site_repo} release ${tag} already has a different ${asset}"
      exit 1
    fi
  else
    gh release upload "$tag" "$dmg" --repo "$site_repo"
  fi
else
  body="$work/notes.md"
  if [ -n "$(tr -d '[:space:]' < "$notes")" ]; then cp "$notes" "$body"; else echo "Sticky Notes ${version}" > "$body"; fi
  flags=(--latest=false)
  [[ "$version" == *-* ]] && flags+=(--prerelease)
  gh release create "$tag" "$dmg" --repo "$site_repo" --title "Sticky Notes ${version}" \
    --notes-file "$body" "${flags[@]}"
fi

# A pre-release enters the feed on the beta channel, which only copies with
# Receive Beta Updates turned on are offered.
channel=()
[[ "$version" == *-* ]] && channel=(beta)

sdk=$("$here/prepare-sparkle.sh" "$work/sparkle-sdk")
sign() { printf '%s' "$SPARKLE_PRIVATE_KEY" | "$sdk/bin/sign_update" --ed-key-file - "$@"; }
signature=$(sign -p "$dmg")
url="https://github.com/${site_repo}/releases/download/${tag}/${asset}"

site="$work/site"
git clone --quiet --depth 1 "https://x-access-token:${SITE_REPO_TOKEN}@github.com/${site_repo}.git" "$site"
git -C "$site" config user.name "github-actions[bot]"
git -C "$site" config user.email "41898282+github-actions[bot]@users.noreply.github.com"
feed="$site/$feed_path"

# Other projects push to the site repository too, so a push can lose a race.
for attempt in 1 2 3 4 5; do
  git -C "$site" fetch --quiet --depth 1 origin HEAD
  git -C "$site" reset --quiet --hard FETCH_HEAD
  mkdir -p "$(dirname "$feed")"
  [ -f "$feed" ] && sign --verify "$feed"
  python3 "$here/update-appcast.py" "$feed" "$version" "$build" "$dmg" "$signature" "$url" ${channel[@]+"${channel[@]}"}
  sign "$feed"
  sign --verify "$feed"
  git -C "$site" add "$feed_path"
  if git -C "$site" diff --cached --quiet; then
    echo "The feed already lists ${version}"
    exit 0
  fi
  git -C "$site" commit --quiet -m "Sticky Notes ${version}: update feed"
  if git -C "$site" push --quiet origin HEAD; then
    exit 0
  fi
  echo "Push ${attempt} lost a race; retrying"
  sleep $((attempt * 3))
done
echo "::error::Could not push the feed to ${site_repo}"
exit 1
