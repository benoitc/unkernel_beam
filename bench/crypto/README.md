# OpenSSL guest JIT benchmark

On 2026-12-04 the Apple M5 Pro Mac mini ran OTP 29.1.3 with erlang_wasm 0.18.1, and Node 26.13.1 with V8 14.6. Both executed the same AArch64 ELF against Alpine's OpenSSL 3.5.9 default provider with HWCAP `0x2209fb`. Each engine and JIT setting started in a fresh 512 MiB, single-CPU guest. The fixture verifies AES-128-GCM ciphertext and tag and SHA-256 of `abc`, then hashes or encrypts 16 KiB zero buffers. It checks the bulk results against independently generated tags and digests. One 256 KiB warm-up precedes three 4 MiB passes. Throughput uses the median pass and the guest monotonic clock. The TSV also records host elapsed time for the complete invocation, including process startup and all four passes. Other work ran on the mini. [Individual measurements](measurements.tsv)

| Workload | BEAM JIT off | BEAM JIT on | Node/V8 JIT off | Node/V8 JIT on |
|---|---:|---:|---:|---:|
| AES-128-GCM, decimal MB/s | 0.106 | 0.666 | 34.93 | 263.35 |
| SHA-256, decimal MB/s | 0.246 | 1.100 | 69.03 | 306.04 |
| 30,000-iteration ash loop, seconds | 99.32 | 153.47 | 1.88 | 0.63 |
| Sort 100,000 lines, seconds | 277.53 | 188.66 | 3.00 | 1.15 |

The shell rows are single observations. The loop increments a shell variable and prints the final value. Sort runs `seq 100000 | LC_ALL=C sort -r > /tmp/sorted`. All four results had SHA-256 `5f045047274076ee85fcf06db309cda8066c06a31e86ae7e1b104b36ce8d7f07`. The pinned upstream AArch64 crypto self-test completed with zero failures and identical output across the four configurations. The AdvSIMD fixture also returned identical state hashes for the actual PMULL and PMULL2 instruction words from OpenSSL.

## Where the crypto time went

The sampler traces module validation/installation on the JIT server. It pairs input bytes with the validated identity and samples the leaf stack frame of active guest tasks. A sample is attributed to a generated module when its code-slot identity agrees immediately before and after the observation. The report saves sampled modules emitted during the phase, SHA-256 identities, and aligned i64 constants that fall in the guest process's executable libcrypto mapping. Whole-process profiles include OpenSSL initialization and the known-answer checks. The leaf percentages use active-task samples and exclude background compilation.

| Phase | Samples | wasm_exec | wasm_simd | Generated guest code | Compiled kernel code |
|---|---:|---:|---:|---:|---:|
| AES-GCM | 3,438 | 46.7% | 23.2% | 8.6% | 5.5% |
| SHA-256 | 1,821 | 34.6% | 26.0% | 18.2% | 8.8% |

The `wasm_exec` column includes helpers called by compiled code, as well as interpreter execution. For AES-GCM, 289 of 294 generated-code samples landed in one module, whose constants map to libcrypto offsets `0x16352c–0x16382c`. Disassembly of that region contains AESE, AESMC, PMULL and PMULL2. For SHA-256, 330 of 332 landed in a module referencing `0x1a2354–0x1a2528`, which contains SHA256H/H2 and SHA256SU0/SU1. Each module has one function. Offline baseline compilation accepted function 0 in both with zero omitted functions. The captured library's SHA-256 is `699d362147ff3d99d23aa84bdb353a86cc5cdc56a6bf3e1fafea7a9304f37b3e`. ASLR affects the numeric constants and the module hashes across boots.

## Host experiments

Full compiler quality took **343 and 375 s** for the two apk install controls, compared with **151 and 215 s** at baseline quality. In separate crypto trials, full quality gave a small AES gain, reached **2.13–2.37 GB** peak host RSS, and left SHA throughput near baseline. Baseline in the same trials peaked at **1.75–1.78 GB**. Peak RSS covers the whole Erlang VM. Warming the export on the emitter's WARM flag, starting compilation early, and keying generated modules by content hash each produced overlapping crypto results across two fresh guests per setting. The host therefore retains the existing compiler settings. The next runtime experiment can target `wasm_exec` and `wasm_simd` using real emitted code. [Runtime task](../apk/erlang-wasm-prompt.md)

## Reproduce

1. Build `crypto.c` for **AArch64 Alpine Linux**, using Alpine's OpenSSL headers. In an AArch64 Alpine build environment with `build-base` and `openssl-dev` installed, run `cc -O2 -Wall -Wextra -Werror crypto.c -o crypto -lcrypto`. Place the executable in a dedicated local directory. Both runners copy it into the guest and use the libcrypto from the guest image.
2. From the host repository root, run the following, substituting the executable's directory.

```sh
make unit alpine
escript bench/crypto/run.escript off /path/to/fixture
escript bench/crypto/run.escript on /path/to/fixture
escript bench/crypto/run.escript on /path/to/fixture /tmp/crypto-capture
```

3. Run the V8 comparison with the matching npm release.

```sh
runner=$(mktemp -d)
npm install --ignore-scripts --prefix "$runner" unkernel@0.3.0-261130-3ef745b
cp bench/crypto/run.mjs "$runner/"
node "$runner/run.mjs" priv/alpine.erofs /path/to/fixture on
node "$runner/run.mjs" priv/alpine.erofs /path/to/fixture off
```

Each capture subdirectory contains `leaves.tsv`, `blocks.tsv` and the sampled Wasm modules. Use a fresh capture directory for each run. To resolve offsets to instructions, take `/usr/lib/libcrypto.so.3` from the exact guest and use an AArch64-aware disassembler. Check the ELF program headers when translating a file offset to a virtual address. In the measured library, its executable segment started at zero in both spaces.
