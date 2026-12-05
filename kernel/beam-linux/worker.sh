#!/usr/bin/env bash
set -euo pipefail
repo=$(cd "$(dirname "$0")/../.." && pwd)
distro_version=$2
root="$repo/_build/beam-linux"
mkdir -p "$root"
stage=$(mktemp -d "$root/worker.XXXXXX")
if [[ -n $1 ]]; then
    artifacts=$(cd "$1" && pwd)
else
    artifacts="$stage/source"
    mkdir "$artifacts"
    tar xzf "$repo/kernel/beam-linux/beam-linux.tar.gz" -C "$artifacts"
fi
(cd "$artifacts" && shasum -a 256 -c SHA256SUMS)
grep -Fxq 'profile=beam-linux' "$artifacts/BUILDINFO"
echo "beam-linux worker build directory: $stage"
cp -R "$repo/src" "$repo/test" "$repo/rebar.config" "$repo/rebar.lock" "$repo/NOTICE" "$stage/"
cd "$stage"
# Build against a local erlang_wasm in place of the Hex release, to measure a
# branch. rebar3 builds a checkout under `checkouts'; ERL_LIBS shows it to the
# escripts and to `erl'. The directory gets build output: pass an export.
units=_build/default/lib/wasm/scripts/wasm-units.escript
if [[ -n ${ERLANG_WASM_DIR:-} ]]; then
    wasm=$(cd "$ERLANG_WASM_DIR" && pwd)
    mkdir _checkouts
    ln -s "$wasm" _checkouts/wasm
    export ERL_LIBS="$stage/_build/default/checkouts${ERL_LIBS:+:$ERL_LIBS}"
    units="$wasm/scripts/wasm-units.escript"
fi
mkdir priv
cp "$artifacts/unkernel.wasm" priv/
rebar3 compile
escript "$repo/scripts/hot-functions.escript" --from-names linux "$repo/kernel/beam-linux/worker-hot-names.txt"
escript "$units" _build/default/lib/unkernel_beam
# UK_MEMORY=native or words32 also builds the unit for that kind of guest
# memory, which `boot/1` loads when asked for it with `memory`.
if [[ -n ${UK_MEMORY:-} ]]; then
    erl -noshell -pa _build/default/lib/*/ebin -eval '
        Kind = list_to_atom(os:getenv("UK_MEMORY")),
        {ok, _} = application:ensure_all_started(wasm),
        {ok, H} = wasm:load_file("priv/unkernel.wasm"),
        {ok, Hot} = file:read_file("priv/unkernel.hot"),
        Fs = [binary_to_integer(L) || L <- binary:split(Hot, <<"\n">>, [global, trim_all])],
        {ok, Unit, Info} = wasm:precompile(H, #{functions => Fs, quality => full, memory => Kind}),
        File = "priv/unkernel.wasm." ++ atom_to_list(Kind) ++ ".unit",
        ok = file:write_file(File, Unit),
        io:format("~s: ~p, ~b bytes~n", [File, Info, byte_size(Unit)]),
        halt().'
fi
escript "$repo/scripts/package-kernel.escript" --beam-linux "$artifacts" "$stage/beam-linux-worker.tar.gz"
erl -noshell -pa _build/default/lib/*/ebin -eval '
    {ok,V} = unkernel_beam:boot(#{memory_mib => 64}),
    {ok,#{exit_code := 0, stdout := Release}} =
        unkernel_beam:exec(V, "uname", ["-r"], #{timeout => 120000}),
    {_,_} = binary:match(Release, <<"-beam-linux">>),
    io:format("Verified beam-linux kernel ~s", [Release]),
    ok = unkernel_beam:stop(V), halt().'
if [[ ${CHECK_WORKER:-0} == 1 ]]; then
    escript "$repo/scripts/fetch-distro.escript" "$distro_version" alpine
    UNKERNEL_BOOT=1 UNKERNEL_DISTRO=1 rebar3 ct --suite uk_boot_SUITE,uk_restore_SUITE,uk_distro_SUITE
fi
mv "$stage/beam-linux-worker.tar.gz" "$root/beam-linux-worker.tar.gz"
echo "$root/beam-linux-worker.tar.gz"
