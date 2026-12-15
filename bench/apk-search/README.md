# Time an offline apk index lookup

This benchmark times `apk search -x python3` against an index that is already on the guest's disk. Nothing is fetched, verified over TLS or installed, so the time is the emulator running apk: gunzip, parse, look up. Use it to compare two builds of erlang_wasm or of the kernel's compiled unit, and to see where the node spends the time.

Each run boots a fresh single-CPU Alpine guest with 512 MiB of RAM and no network, writes the index over the command's standard input, and times three lookups apart. The first one also pays for what the guest runs for the first time. Boot and setup are outside the timers. A run stops with an error when the kernel's compiled unit did not load: a machine boots interpreted in that case, without saying so.

## Prepare

Fetch the index once and keep the same file for a whole comparison. Every run prints its size and SHA-256.

```sh
make unit alpine
curl -fL https://dl-cdn.alpinelinux.org/alpine/v3.24/main/aarch64/APKINDEX.tar.gz -o /tmp/APKINDEX.tar.gz
```

## Run

From the repository root, or from a worker stage that has `priv/alpine.erofs`:

```sh
escript bench/apk-search/run.escript /tmp/APKINDEX.tar.gz off time
escript bench/apk-search/run.escript /tmp/APKINDEX.tar.gz on time
escript bench/apk-search/run.escript /tmp/APKINDEX.tar.gz off sample
escript bench/apk-search/run.escript /tmp/APKINDEX.tar.gz off dump /tmp/core
```

The second argument turns the guest JIT on or off. `time` prints one line a lookup. `sample` also reads the stack of every running kernel task about every 4 ms and reports which tier it was in, the 30 most frequent leaves, and the emulator functions the lookup's tasks ran interpreted. `dump` writes the Core Erlang erlang_wasm generates for `kw_run` and `a64.decode.exec`.

The header of a run says what ran:

```text
otp=29 erlang_wasm=0.18.1 abi=24 wasm_jit=/path/to/ebin/wasm_jit.beam
jit=off mode=time index=APKINDEX.tar.gz index_bytes=529922 index_sha256=...
unit=wasm_code_1 ready_ms=6079 load_start=4.07 3.09 2.05
```

A run ends with `jit_stats`, the guest JIT's blocks compiled, live and freed, and `slots_loaded`, how many of erlang_wasm's compiled-module slots hold code. Set `WASM_MAX_COMPILED_MODULES` to size that pool (erlang_wasm 0.26.0 and later).

For a comparison, start a fresh node for every run, alternate the two sides, and write the load beside each figure. A sampled run is slower than a timed one: do not compare the two.

## Measure a branch of erlang_wasm

Build a worker stage against a local erlang_wasm instead of the Hex release, one stage for each side:

```sh
mkdir /tmp/ew-main && git -C ~/src/erlang_wasm archive main | tar -x -C /tmp/ew-main
ERLANG_WASM_DIR=/tmp/ew-main WASM_NIF=off make beam-linux-worker
cp priv/alpine.erofs _build/beam-linux/worker.XXXXXX/priv/
cd _build/beam-linux/worker.XXXXXX
escript ../../../bench/apk-search/run.escript /tmp/APKINDEX.tar.gz off time
```

The stage links the directory as a rebar3 checkout and builds the unit with that tree's `wasm-units.escript`. The build writes into the directory, so give it an export and not a working tree. Two branches with one version and one ABI produce units that look alike: the `wasm_jit=` path in the header is what tells the stages apart.

## See where the node spends the time

On macOS, sample the node while a lookup runs, then group the samples:

```sh
escript bench/apk-search/run.escript /tmp/APKINDEX.tar.gz off time &
sleep 22
sample "$(pgrep -f apk-search/run.escript | head -1)" 20 1 -file /tmp/native.txt
escript bench/apk-search/shares.escript /tmp/native.txt
```

`shares.escript` counts each frame's own samples on the threads that were not idle. An address with no symbol is code the BEAM's JIT emitted. The big-integer helpers run only when an operand or a result is not a small integer.

To list what a unit holds, by name and size:

```sh
escript bench/apk-search/unit.escript priv/unkernel.wasm priv/unkernel.wasm.unit
```

To count the instructions of a generated function, compile its dump: `erlc +from_core -S` on a copy named `dump.core`.

## Results

On 2026-12-05 the Apple M5 Pro Mac mini ran OTP 29.1.3 with erlang_wasm 0.18.1 and the beam-linux kernel (unkernel 3ef745b) with its 329-function unit, built at full quality. The 1-minute load was between 1.3 and 4.1 for the runs with the guest JIT off and between 3.9 and 6.7 for the one with it on; a virtual machine on the host used about a third of a core. The WebKit column is the maintainer's run of the same kernel, image and index on the same host. [Individual measurements](measurements.tsv)

| Lookup, seconds | BEAM, guest JIT off | BEAM, guest JIT on | WebKit, JIT off | WebKit, JIT on |
|---|---:|---:|---:|---:|
| First | 44.0 to 44.4 | 38.9 | 0.36 | 0.28 |
| Later | 37.7 to 38.8 | 33.4 to 33.7 | 0.35 | 0.26 |

The BEAM column with the JIT off has two timed runs, the one with it on a single run.

erlang_wasm main (0.19.0, generated-code ABI 26), built into a stage as a checkout, took 40.1 s for the first lookup and 35.5 s for the later ones in one timed run at a load of 2.5. That stage is the base for a runtime comparison: unkernel_beam itself is on 0.18.1.

On 2026-12-06 the same host ran the lookup with erlang_wasm `main` at `ec2ad03`, the code that follows 0.19.0, and the same 329-function profile, six runs for each kind of guest memory:

| Lookup, seconds, guest JIT off | 0.18.1 | After 0.19.0, default memory | After 0.19.0, `memory => native` |
|---|---:|---:|---:|
| First | 44.0 to 44.4 | 26.3 to 27.4 | 22.1 to 23.4 |
| Later | 37.7 to 38.8 | 21.8 to 22.8 | 19.1 to 19.9 |

The rest of this section is the 0.18.1 profile that the runtime changes were chosen from.

Tier of the running task, from two sampled runs with the JIT off:

| Lookup | Samples | Compiled code | Interpreter |
|---|---:|---:|---:|
| First | 7,821 and 8,538 | 85.3% and 84.5% | 13.2% and 14.1% |
| Second | 6,616 and 6,619 | 94.9% and 95.1% | 5.0% and 4.7% |

Every generated function among the 30 most frequent leaves was a continuation taking 75 to 80 arguments. The lookup's tasks ran 18 emulator functions interpreted.

Own time of the node's schedulers during the first lookup, one 20 s sample at 1 ms, 14,943 samples that were not idle:

| Where | Share |
|---|---:|
| Generated BEAM code | 56.6% |
| Big-integer helpers | 30.5% |
| `atomics` get and put | 6.5% |
| Heap allocation and collection | 5.7% |
| Other runtime | 0.6% |

In the BEAM assembly of the dump of `kw_run`, 54.3% of 340,729 instructions were moves and 43.5% moved to or from the stack. The median continuation had 350 instructions, 225 of them moves, around 22 arithmetic operations and two `atomics` calls.

## The 18 functions the lookup runs interpreted

The lookup's tasks run 18 functions of the emulator that the 329-function
profile leaves interpreted (`.La64.dp_imm.addSub`, `store128`, `storeN`,
`storeConditional`, four SIMD helpers, and the eight slow paths of loads and
stores). A 365-function profile that held them was measured with erlang_wasm
0.18.1 and dropped: the first lookup was 3.9% faster where 5% was asked, and
the unit took 11.2% longer to load where 10% was allowed
([How it works](../../docs/how-it-works.md#boot-and-execution-measurements)).
The question was left for after the runtime's compiled code got faster and
its units smaller, with the 18 functions alone.

Gates, written before the runs, for a 347-function profile (the 329 and the
18) against the 329, on the default guest memory, the same erlang_wasm in
both, six interleaved sweeps:

| Gate | Pass |
|---|---|
| First lookup of a run | at least 5% faster |
| Later lookups | not slower: at most 1.01 in both orderings |
| Unit load, three fresh nodes a side | at most 10% longer |

The same on a native guest memory is reported and gates nothing.

Measured on 2026-12-06 on the Mac mini with erlang_wasm `main` at `ec2ad03`
(the code that follows 0.19.0, generated-code ABI 31), built into two stages
as a checkout, the 5-minute load between 0.6 and 1.6.
[Individual measurements](profile-sweep.tsv)

| | 329 functions | 347 functions | Paired ratio, 329 first / 347 first |
|---|---:|---:|---:|
| First lookup, default memory | 26.3 to 27.4 s | 25.2 to 27.0 s | 0.967 / 0.937, median of the six 0.943 |
| Later lookups, default memory | 21.8 to 22.8 s | 20.7 to 22.1 s | 0.947 / 0.925 |
| Unit load, default memory | 655 to 661 ms | 681 to 686 ms | 1.04 |
| Unit file, default memory | 14,207,714 bytes | 14,664,038 bytes | 1.03 |
| First lookup, native memory | 22.1 to 23.4 s | 21.0 to 22.3 s | 0.949 / 0.946 |
| Later lookups, native memory | 19.1 to 19.9 s | 17.9 to 19.7 s | 0.940 / 0.941 |
| Unit load, native memory | 299 to 303 ms | 308 to 311 ms | 1.04 |

The later lookups and the unit load pass. The first lookup is 5.7% faster
over the six sweeps and passes as the gate was written, with one ordering at
3.3% and the other at 6.3%: the first sweep of the six had the 347-function
stage 2.8% slower, and the other five between 3.3% and 7.9% faster. The 18
functions now give what the first experiment did not, because the code
around them got faster and a unit is 13% smaller than it was.

The 347-function profile appears in `kernel/beam-linux/worker-hot-names.txt`
and was used to generate `priv/unkernel.hot` for unkernel `3ef745b`.

To run it again, build one stage from each list of names with
`ERLANG_WASM_DIR` and `UK_MEMORY=native`, then:

```sh
sh bench/apk-search/profile-sweep.sh "$PWD" /tmp/APKINDEX.tar.gz /tmp/out 6 \
    p329=_build/beam-linux/worker.AAAAAA p347=_build/beam-linux/worker.BBBBBB
python3 bench/apk-search/profile-sweep.py /tmp/out p347-words64/p329-words64 p347-native/p329-native
```

## Notes

- The index changes when Alpine publishes packages. Record its SHA-256 with a result, and expect `python3-` followed by another version later.
- `ready_ms` is the time from the boot request to the first command's answer. It is printed to show the boot was a compiled one, not as a result.
- The sampler reads each task's stack from another process. It sees the function a task is in, not the time inside the built-in functions it calls: use the native sample for those.
