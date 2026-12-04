#!/usr/bin/env bash
# Build the maintained kernel in an isolated Linux source and output tree.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
repo=$(cd "$here/../.." && pwd)
upstream=3ef745b6d1bbe3c0af1f96cb0ed5591bf7ea2d56
patch=0001-headless-worker.patch
work="$repo/_build/custom-linux"
recipe=$(sha256sum "$here/$patch" | cut -d' ' -f1)
src="$work/$upstream-$recipe"
mkdir -p "$src"
if [[ ! -d "$src/.git" ]]; then git -C "$src" init -q; fi
if ! git -C "$src" cat-file -e "$upstream^{commit}" 2>/dev/null; then
    git -C "$src" fetch --depth 1 https://github.com/pithings/unkernel.git "$upstream"
fi
git -C "$src" checkout --quiet --detach "$upstream"
series="$src/kernel/patches/linux/series"
cp "$here/$patch" "$src/kernel/patches/linux/$patch"
if ! grep -Fxq "$patch" "$series"; then printf '%s\n' "$patch" >> "$series"; fi

cd "$src"
export KW_SMP=0
kernel/build.sh kernel
kernel/build.sh datadisk
kernel/build.sh base
out="$work/artifacts"
mkdir -p "$out"
cp vendor/build/kernel/.config "$out/linux.config"
cp vendor/build/bundle/unkernel.wasm "$out/unkernel.wasm"
cp "$here/$patch" "$out/"
cp LICENSE THIRD-PARTY.md "$out/"
printf 'unkernel=%s\nlinux=%s\nprofile=beam-headless\n' "$upstream" \
    "$(sed -n 's/^LINUX_BASE=//p' kernel/build.sh)" > "$out/BUILDINFO"
(cd "$out" && sha256sum unkernel.wasm linux.config "$patch" LICENSE THIRD-PARTY.md BUILDINFO > SHA256SUMS)
