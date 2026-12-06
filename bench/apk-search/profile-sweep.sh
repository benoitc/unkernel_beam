#!/bin/sh
# The lookup on two worker stages, each on an ordinary and on a native guest
# memory: interleaved sweeps, forwards on odd ones and backwards on even ones,
# then the unit load of each. See README.md beside this file.
#
#   sh bench/apk-search/profile-sweep.sh REPO INDEX OUT SWEEPS A=STAGE B=STAGE
#
# REPO is the checkout whose bench/ runs; each STAGE is a worker stage built
# with UK_MEMORY=native, so that it holds both units.
set -eu
REPO=$1; INDEX=$2; OUT=$3; N=$4; shift 4
mkdir -p "$OUT"
arms=""
for a in "$@"; do arms="$arms ${a%%=*}/words64 ${a%%=*}/native"; done
stage() { for a in "$@"; do if [ "${a%%=*}" = "$LABEL" ]; then echo "${a#*=}"; fi; done; }
i=1
while [ "$i" -le "$N" ]; do
  order=$arms
  if [ $((i % 2)) -eq 0 ]; then order=""; for x in $arms; do order="$x $order"; done; fi
  for arm in $order; do
    LABEL=${arm%%/*}; KIND=${arm#*/}
    ST=$(stage "$@")
    while :; do
      L=$(sysctl -n vm.loadavg 2>/dev/null | awk '{print $3}' || awk '{print $2}' /proc/loadavg)
      if awk -v l="$L" 'BEGIN{exit !(l<4.5)}'; then break; fi
      sleep 20
    done
    f="$OUT/$i-$LABEL-$KIND.txt"
    (cd "$ST" && UK_MEMORY=$KIND escript "$REPO/bench/apk-search/run.escript" "$INDEX" off time) > "$f" 2>&1 || true
  done
  i=$((i + 1))
done
for a in "$@"; do
  for kind in words64 native; do
    for r in 1 2 3; do
      (cd "${a#*=}" && escript "$REPO/bench/apk-search/load.escript" $kind) >> "$OUT/load-${a%%=*}-$kind.txt" 2>&1
    done
  done
done
echo finished > "$OUT/done"
