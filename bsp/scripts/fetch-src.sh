#!/usr/bin/env bash
# Fetch a source tree at a pinned tag (shallow clone) and apply local patches.
#
# Usage: fetch-src.sh <dest-dir> <repo-url> <tag> <patch-dir>...
#
# Re-running is cheap: if <dest-dir> is already at <tag> with the same set of
# patches applied, nothing happens. If the tag or any patch changed, the tree
# is reset (or re-cloned) and the patches are applied again.
set -euo pipefail

if [[ $# -lt 4 ]]; then
	echo "usage: $0 <dest-dir> <repo-url> <tag> <patch-dir>..." >&2
	exit 2
fi

dest=$1
repo=$2
tag=$3
shift 3
stamp="${dest}.fetched"

# Patches from each directory in order, sorted by name within a directory.
patches=()
for patchdir in "$@"; do
	[[ -d $patchdir ]] || continue
	patchdir=$(cd "$patchdir" && pwd) # git -C below changes directory
	mapfile -t -O "${#patches[@]}" patches < <(find "$patchdir" -maxdepth 1 -name '*.patch' | sort)
done

# Identity of what the tree should contain: tag + content of every patch.
want="$tag $(cat /dev/null "${patches[@]}" | sha256sum | cut -d' ' -f1)"

if [[ -f $stamp && -d $dest/.git && "$(cat "$stamp")" == "$want" ]]; then
	exit 0
fi

if [[ -d $dest/.git ]] && git -C "$dest" rev-parse -q --verify "refs/tags/$tag^{commit}" >/dev/null; then
	echo ">> Resetting $(basename "$dest") to $tag"
	git -C "$dest" reset -q --hard "refs/tags/$tag"
	git -C "$dest" clean -q -fdx
else
	echo ">> Cloning $repo at $tag"
	rm -rf "$dest" "$stamp"
	mkdir -p "$(dirname "$dest")"
	git -c advice.detachedHead=false clone -q --depth 1 --branch "$tag" "$repo" "$dest"
fi

for p in "${patches[@]}"; do
	echo ">> Applying $(basename "$p")"
	git -C "$dest" apply --whitespace=nowarn "$p"
done

echo "$want" >"$stamp"
