#!/usr/bin/env bash
# Build the maintained kernel in an isolated Linux source and output tree.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
repo=$(cd "$here/../.." && pwd)
upstream=3ef745b6d1bbe3c0af1f96cb0ed5591bf7ea2d56
patch=0001-headless-worker.patch
work="$repo/_build/beam-linux"
recipe=$(sha256sum "$here/$patch" | cut -d' ' -f1)
src="$work/pinned-dates-$upstream-$recipe"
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
# git am creates new LLVM commits. LLD embeds their hash in its version
# string, which Kbuild copies into the kernel banner.
GIT_COMMITTER_DATE=$(git show -s --format=%cI "$upstream")
export GIT_COMMITTER_DATE
export KW_SMP=0 KW_RELEASE=1 KW_VK=0 KW_VA=0
if [[ ${1:-} == toolchain ]]; then
    if [[ ! -x vendor/toolchain/bin/wasm-ld ]]; then kernel/build.sh toolchain; fi
    exit 0
fi
# Alpine mirrors retire older revisions. Seed the port's verified download cache.
source guest/base/pins.sh
printf '%s  %s\n' "$BUSYBOX_STATIC_SHA256" "$here/vendor/$BUSYBOX_STATIC_APK" | sha256sum -c -
mkdir -p vendor/downloads
cp "$here/vendor/$BUSYBOX_STATIC_APK" "vendor/downloads/$BUSYBOX_STATIC_APK"

kernel/build.sh kernel
kernel/build.sh datadisk
kernel/build.sh base
out="$work/artifacts"
mkdir -p "$out"
# Fail if a future base silently changes the selected profile.
grep -Fxq 'CONFIG_LOCALVERSION="-beam-linux"' vendor/build/kernel/.config
for option in HVC_WASM UNIX98_PTYS KWVSOCK KWNET BLK_DEV_KWBLK 9P_FS EROFS_FS EXT4_FS; do
    grep -Fxq "CONFIG_$option=y" vendor/build/kernel/.config
done
for option in SMP DRM FB BT SOUND MEDIA_SUPPORT USB_SUPPORT; do
    if grep -Eq "^CONFIG_$option=[ym]$" vendor/build/kernel/.config; then
        echo "Unexpected worker feature: CONFIG_$option" >&2
        exit 1
    fi
done
cp vendor/build/kernel/.config "$out/linux.config"
cp vendor/build/bundle/unkernel.wasm "$out/unkernel.wasm"
cp "$here/$patch" "$out/"
cp LICENSE THIRD-PARTY.md "$out/"
printf 'unkernel=%s\nlinux=%s\nprofile=beam-linux\nconfig_patch_sha256=%s\n' \
    "$upstream" "$(sed -n 's/^LINUX_BASE=//p' kernel/build.sh)" "$recipe" > "$out/BUILDINFO"
(cd "$out" && sha256sum unkernel.wasm linux.config "$patch" LICENSE THIRD-PARTY.md BUILDINFO > SHA256SUMS)
