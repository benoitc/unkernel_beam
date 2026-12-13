# Compare the backends

This benchmark times the same guest work on `wasm`, `wasmtime` and `nif`, so
you can see what each backend costs before you pick one, and check that a
change to one backend left the others as fast as they were. Every run is a
fresh Erlang node; alternate the backends and write the host's load beside
each figure.

## Gates

Fixed before the first run. A result that misses one is reported as a miss,
not tuned away.

1. With 10 busy `nif` workers, an ordinary Erlang process that sleeps 20 ms
   wakes at most 10 ms late at the 99th percentile.
2. A snapshot saved on any backend restores on every other one and passes
   all of its checks (`uk_backend_SUITE`).
3. `wasm` and `wasmtime` are not slower on this branch than on `main`, at
   the same host load, for cold boot to the first command.

## Prepare

```sh
make unit                  # wasm: the kernel's compiled unit
make nif nif-freebsd       # nif: the compiled kernels
make freebsd alpine
curl -fL https://dl-cdn.alpinelinux.org/alpine/v3.24/main/aarch64/APKINDEX.tar.gz -o /tmp/APKINDEX.tar.gz
```

## Run

```sh
escript bench/backends/run.escript boot BACKEND linux|freebsd
escript bench/backends/run.escript restore BACKEND
escript bench/backends/run.escript apk BACKEND /tmp/APKINDEX.tar.gz
escript bench/backends/run.escript workers BACKEND N SECONDS
```

- `boot`: from `boot/1` to the first `uname -s` that answers, cold, then the
  node's peak RSS.
- `restore`: boots once, saves a snapshot, then times a fresh node from
  `boot/1` with `restore` to the first `true` that answers.
- `apk`: three offline `apk search -x python3` lookups in a 512 MiB Alpine
  guest, as in `bench/apk-search`.
- `workers`: `N` base machines of 64 MiB each run `seq 300000 | sha256sum`
  in a loop for `SECONDS`. It prints completed jobs per minute, the median
  job time, the node's peak RSS, and how late a process sleeping 20 ms woke
  (p50, p99, max).

Every line starts with the backend, the host's load at the start and at
the end, and the OTP release.
