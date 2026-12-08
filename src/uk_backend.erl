-module(uk_backend).
-moduledoc """
WebAssembly runtime backend selection and shared operations.

`unkernel_beam` supports two backends:

- `wasm` ([erlang_wasm](https://github.com/benoitc/erlang_wasm), default):
  pure Erlang, no NIFs in the BEAM address space, per-reduction preemption,
  optional ahead-of-time compiled units (`make unit`), and cross-instance table
  sharing for kwemu's dynamic guest JIT (`jit => true`).
- `wasmtime` ([erlang_wasmtime](https://github.com/benoitc/erlang-wasmtime)):
  Wasmtime C API NIF with Cranelift native compilation and OS-level cooperative
  fibers (`StoreFiber`). Much faster boot and execution with lower per-machine
  BEAM memory, without needing `.unit` files; runs native code inside the VM's
  address space and does not support kwemu's cross-instance table JIT.

Snapshots (`uk_snapshot`) hold guest memory and host device state only, so a
snapshot taken on one backend can be restored on the other.
""".

-export([default/0, resolve/1, ensure_started/1, load/2, inspect/2, claims/2,
         new_memory/2, destroy/2]).
-export_type([backend/0]).

-include_lib("wasm/include/wasm.hrl").

-type backend() :: wasm | wasmtime.

-doc "The default backend: the `backend` application env, `UNKERNEL_BACKEND`, or `wasm`.".
-spec default() -> backend().
default() ->
    case application:get_env(unkernel_beam, backend) of
        {ok, B} ->
            case normalize(B) of
                {ok, Backend} -> Backend;
                {error, Why} -> error(Why)
            end;
        undefined ->
            case os:getenv("UNKERNEL_BACKEND") of
                false -> wasm;
                "" -> wasm;
                "wasm" -> wasm;
                "wasmtime" -> wasmtime;
                Other -> error({bad_backend, Other})
            end
    end.

-doc "Resolve `backend` from an options map or fall back to `default/0`.".
-spec resolve(map()) -> {ok, backend()} | {error, {backend, term()}}.
resolve(Opts) ->
    case maps:find(backend, Opts) of
        {ok, B} -> normalize(B);
        error -> {ok, default()}
    end.

-spec normalize(term()) -> {ok, backend()} | {error, {backend, term()}}.
normalize(wasm) -> {ok, wasm};
normalize(wasmtime) -> {ok, wasmtime};
normalize(Other) -> {error, {backend, Other}}.

-doc "Ensure the OTP application behind `Backend` is started.".
-spec ensure_started(backend()) -> ok.
ensure_started(wasm) ->
    {ok, _} = application:ensure_all_started(wasm),
    ok;
ensure_started(wasmtime) ->
    {ok, _} = application:ensure_all_started(erlang_wasmtime),
    ok.

-doc "Compile/parse and cache `Bin` in `Backend`'s module cache.".
-spec load(backend(), binary()) -> {ok, term()} | {error, term()}.
load(wasm, Bin) -> wasm:load(Bin);
load(wasmtime, Bin) -> wasmtime:load(Bin).

-doc """
Metadata `uk_vm` and `uk_host` need from a cached kernel handle: its SHA-256
identity, top-level custom sections, whether `kw_resume` is exported, and its
function imports as `{Module, Name, ResultCount}`.
""".
-spec inspect(backend(), term()) ->
          #{kernel := binary(),
            customs := [{binary(), binary()}],
            resumable := boolean(),
            imports := [{binary(), binary(), non_neg_integer()}]}.
inspect(wasm, Handle) ->
    {ok, #module{identity = {sha256, Kernel}, customs = Cs, exports = Es,
                 imports = Imports, types = Types}} = wasm_module_cache:get(Handle),
    ImportSpecs = [{M, N, length(results(Types, T))}
                   || #import{module = M, name = N, desc = {func, T}} <- Imports],
    #{kernel => Kernel, customs => Cs,
      resumable => lists:keymember(<<"kw_resume">>, #export.name, Es),
      imports => ImportSpecs};
inspect(wasmtime, Handle) ->
    {ok, WasmBytes, _} = wasmtime_module_cache:source(Handle),
    {ok, Cs} = wasmtime:custom_sections(Handle),
    {ok, ImportTypes} = wasmtime:import_types(Handle),
    ImportSpecs = [{M, N, length(Results)}
                   || {{M, N}, {_Params, Results}} <- maps:to_list(ImportTypes)],
    Resumable = case wasmtime:func_type_of(Handle, <<"kw_resume">>) of
                    {error, _} -> false;
                    _ -> true
                end,
    #{kernel => crypto:hash(sha256, WasmBytes), customs => Cs,
      resumable => Resumable, imports => ImportSpecs}.

-doc "Number of module-cache claims held by `Pid` on `Backend`.".
-spec claims(backend(), pid()) -> non_neg_integer().
claims(wasm, Pid) ->
    case wasm_module_cache:claims(Pid) of
        {ok, Claims} -> lists:sum([N || {_, N} <- Claims]);
        _ -> 0
    end;
claims(wasmtime, Pid) ->
    wasmtime_module_cache:claims(Pid).

-doc "Allocate a fixed-size linear memory of `MiB` MiB for `env.memory`.".
-spec new_memory(backend(), pos_integer()) -> {ok, term()} | {error, term()}.
new_memory(wasm, MiB) -> wasm_memory:new(MiB * 16, MiB * 16);
new_memory(wasmtime, MiB) -> wasmtime_memory:new(MiB * 16, MiB * 16).

-doc "Tear down `Inst` when the backend needs explicit teardown.".
-spec destroy(backend(), term()) -> ok.
destroy(wasm, _Inst) ->
    ok;
destroy(wasmtime, Inst) ->
    _ = wasmtime:destroy(Inst),
    ok.

results(Types, T) ->
    #subtype{body = #functype{results = Rs}} = lists:nth(T + 1, Types),
    Rs.
