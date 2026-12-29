#!/bin/bash
# Metadata is resolved from the checkout, never interpolated from a tag in shell code.
set -euo pipefail
fail() { printf 'release: %s\n' "$*" >&2; exit 1; }
case "${1:-}" in
    check|draft) ;;
    *) fail 'Usage: Scripts/github-release.sh check|draft' ;;
esac
repo=${GITHUB_REPOSITORY:?}
commit=$(git rev-parse HEAD)
mode=$1
shift
case ${GITHUB_REF:?} in
    refs/tags/*) set -- "$@" --tag "${GITHUB_REF#refs/tags/}" ;;
    refs/heads/main) ;;
    *) fail 'Run Release from main or a matching version tag' ;;
esac
if [[ $mode == check ]]; then set -- "$@" --github-output "$GITHUB_OUTPUT"; fi
version=$(python3 Scripts/version.py "$@")
tag=v$version
# Treat API failures as errors. Never assume an inaccessible release is absent.
states=$(gh api --paginate "repos/$repo/releases?per_page=100" \
    --jq ".[] | select(.tag_name == \"$tag\") | if .draft then \"draft\" else \"published\" end")
if grep -qx published <<< "$states"; then
    echo "::notice::$tag is already published. Skipping."
    if [[ $mode == check ]]; then echo 'published=true' >> "$GITHUB_OUTPUT"; fi
    exit 0
fi
[[ -z $states || $states == draft ]] || fail "Ambiguous release state for $tag"

# Publishing a draft cannot retarget an existing tag. Resolve annotated tags
# to commits as well, and do this again after the macOS build.
ref=$(gh api "repos/$repo/git/matching-refs/tags/$tag" --jq ".[] | select(.ref == \"refs/tags/$tag\") | .ref")
if [[ -n $ref ]]; then
    target=$(gh api "repos/$repo/commits/$tag" --jq .sha)
    [[ $target == "$commit" ]] || fail "$tag already points at a different commit"
elif [[ $GITHUB_REF == refs/tags/* ]]; then
    fail "The triggering tag $tag no longer exists"
fi

if [[ $mode == check ]]; then
    echo 'published=false' >> "$GITHUB_OUTPUT"
    exit 0
fi

cd artifacts
stem="keyboard-$version-arm64"
notes="keyboard-$version.md"
files=("$stem.dmg" "$stem.zip" SHA256SUMS.txt)
for file in "${files[@]}" "$notes"; do
    [[ -s "$file" && -f "$file" && ! -L "$file" ]] || fail "Invalid release asset: $file"
done
# Compare the complete manifest. A checksum file omitting a download must fail too.
sha256sum "$stem.dmg" "$stem.zip" | cmp - SHA256SUMS.txt || fail 'Checksum mismatch'
options=(--repo "$repo" --title "$tag" --target "$commit" --notes-file "$notes")
if [[ $states == draft ]]; then
    [[ $(gh release view "$tag" --repo "$repo" --json isDraft --jq .isDraft) == true ]] ||
        fail 'Release is no longer a draft'
    gh release edit "$tag" "${options[@]}"
    gh release upload "$tag" --repo "$repo" --clobber "${files[@]}"
else
    gh release create "$tag" --draft "${options[@]}" "${files[@]}"
fi
gh release view "$tag" --repo "$repo" --json url,isDraft,assets \
    --jq '{url, isDraft, files: [.assets[].name]}'
