# Profile the Alpine package manager

Each invocation boots a fresh single-CPU Alpine guest with 512 MiB of RAM, its image and an in-memory writable layer. It times a signed index refresh and a real installation separately, then checks that the installed jq evaluates `6*7` to 42. Boot and verification are outside both timers. Run from the repository root.

Prepare a local mirror once so that each engine receives the same files. The following fixture uses URLs from the Alpine 3.24 run on 2026-12-04. When Alpine replaces a package, use the versions selected by the new index and record all four hashes. Keep one fixture for the whole comparison.

```sh
make unit alpine
mirror=$(mktemp -d)
for repo in main community; do
    dir="$mirror/v3.24/$repo/aarch64"
    mkdir -p "$dir"
    curl -fL "https://dl-cdn.alpinelinux.org/alpine/v3.24/$repo/aarch64/APKINDEX.tar.gz" -o "$dir/APKINDEX.tar.gz"
done
for pkg in oniguruma-6.9.10-r0 jq-1.8.2-r0; do
    curl -fL "https://dl-cdn.alpinelinux.org/alpine/v3.24/main/aarch64/$pkg.apk" -o "$mirror/v3.24/main/aarch64/$pkg.apk"
done
shasum -a 256 "$mirror"/v3.24/*/aarch64/*
python3 -m http.server 8080 --bind 127.0.0.1 --directory "$mirror"
```

In another terminal, choose the JIT setting, repository set, and whether to sample. Repeat uninstrumented runs in alternating order for wall-clock comparisons.

```sh
escript bench/apk/profile.escript 8080 on both sample
escript bench/apk/profile.escript 8080 on both time
escript bench/apk/profile.escript 8080 off both time
escript bench/apk/profile.escript 8080 on main time
```

To time apk without a mirror, a network or an installation, use the [offline index lookup](../apk-search/README.md): it runs in under a minute and is the repeatable test for runtime changes.

The host samples the current Erlang function of running, runnable and garbage-collecting guest tasks approximately every 10 ms. Percentages use active-task observations as their denominator. Waiting and empty sweeps are excluded. Background compiler and socket processes execute outside this sample. The JIT counters are cumulative. Their compile time covers successful host callbacks and can exclude later asynchronous compilation. An accepted module may still have interpreted functions. Use separate CPU profiling and block replay if a guest function needs deeper attribution.
