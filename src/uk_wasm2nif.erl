-module(uk_wasm2nif).
-moduledoc """
The `nif` backend: a kernel compiled ahead of time to C by
[wasm2nif](https://github.com/benoitc/wasm2nif) and loaded as a NIF.

`make nif` compiles `priv/unkernel.wasm` into the module `uk_linux_nif` and
`make nif-freebsd` compiles `priv/freebsd.wasm` into `uk_freebsd_nif`. Each
writes `priv/<module>.beam` and `priv/<module>.so`, which this module loads
on first use. Nothing else in the application needs them: a node where
`make nif` never ran boots on the other backends as before, and asking for
`nif` there answers `{nif_not_built, Os}`.

A compiled module knows the SHA-256 of the kernel it was built from. A
kernel whose bytes say otherwise, after a kernel upgrade without a new
`make nif`, is refused with `{nif_kernel_mismatch, Details}` instead of
running code that is not the kernel's.

Every import of the kernel is the Erlang function `uk_host` gives it, as on
the other backends. The kernel runs on a fiber of the instance, a C stack of
its own, on a dirty CPU scheduler; each host call returns to the task's
process, which runs the function and resumes the fiber. A host function
that parks the task (`wasm_switch_to`, `proc_exit`, the snapshot's stop)
answers `{suspend, Payload}`, and the fiber stays parked without holding a
scheduler, as on `wasmtime`.

The instance is `{Module, Instance}`: the host functions get it as their
context, and `read_memory/3` and the others below call the module it names.
""".

-export([load/1, load_binary/1, inspect/1, modules/0, claim/1, claims/1]).
-export([instantiate/3, destroy/1]).
-export([read_memory/3, write_memory/3, memory_size/1, get_global/2]).
-export([start_fiber/4, resume_fiber/4, drop_fiber/2]).

-export_type([handle/0, instance/0]).

-doc "A verified compiled kernel.".
-type handle() :: #{module := module(), kernel := binary(),
                    customs := [{binary(), binary()}]}.

-doc "An instance of a compiled kernel, with the module that made it.".
-type instance() :: {module(), term()}.

%% The kernels `make nif' compiles, and the module each one becomes.
-define(KERNELS, [{linux, uk_linux_nif}, {freebsd, uk_freebsd_nif}]).

%% The C stack of each kernel task: demand-paged, so only the depth a task
%% reaches is resident. The call depth matches the `wasm' backend's.
-define(FIBER_STACK_BYTES, (8 * 1024 * 1024)).
-define(MAX_CALL_DEPTH, 16384).

-define(CLAIM, {?MODULE, claim}).

%%% ------------------------------------------------------------- kernels ---

-doc """
Load the compiled module of the kernel at `Path`. A kernel of ours, the
Linux or the FreeBSD one in `priv`, must have its module built and built
from these bytes; any other path is accepted when one of the built modules
was compiled from the same bytes.
""".
-spec load(file:filename_all()) -> {ok, handle()} | {error, term()}.
load(Path) ->
    case os_of(Path) of
        {ok, Os} ->
            Mod = module_of(Os),
            %% Whether the NIF is built comes first: without it, the kernel's
            %% bytes are of no use.
            case ensure_loaded(Mod) of
                ok -> with_bytes(Path, fun(Bin) -> verify(Mod, Path, Bin) end);
                {error, not_built} -> {error, {nif_not_built, Os}};
                {error, Why} -> {error, {nif_load_failed, Mod, Why}}
            end;
        error ->
            with_bytes(Path, fun load_binary/1)
    end.

with_bytes(Path, Fun) ->
    case file:read_file(Path) of
        {ok, Bin} -> Fun(Bin);
        {error, _} = E -> E
    end.

-doc "Find the built module compiled from the kernel `Bin`.".
-spec load_binary(binary()) -> {ok, handle()} | {error, term()}.
load_binary(Bin) ->
    Sha = crypto:hash(sha256, Bin),
    Built = [M || {_, M} <- ?KERNELS, ensure_loaded(M) =:= ok],
    case [M || M <- Built, module_sha(M) =:= Sha] of
        [M | _] -> {ok, handle(M, Sha, Bin)};
        [] when Built =:= [] -> {error, nif_not_built};
        [] -> {error, {nif_kernel_mismatch, #{kernel_sha256 => hex(Sha),
                                               built => [{M, hex(module_sha(M))}
                                                         || M <- Built]}}}
    end.

verify(Mod, Path, Bin) ->
    Sha = crypto:hash(sha256, Bin),
    case module_sha(Mod) of
        Sha ->
            {ok, handle(Mod, Sha, Bin)};
        Built ->
            {error, {nif_kernel_mismatch,
                     #{module => Mod, kernel => unicode:characters_to_binary(Path),
                       kernel_sha256 => hex(Sha), built_from => hex(Built)}}}
    end.

handle(Mod, Sha, Bin) ->
    #{module => Mod, kernel => Sha, customs => custom_sections(Bin)}.

-doc "What `uk_backend:inspect/2` answers for a compiled kernel.".
-spec inspect(handle()) -> map().
inspect(#{module := Mod, kernel := Sha, customs := Cs}) ->
    #{kernel => Sha, customs => Cs,
      resumable => maps:is_key(<<"kw_resume">>, Mod:exports()),
      imports => [{M, N, length(Rs)}
                  || #{kind := func, module := M, name := N, results := Rs} <- Mod:imports()]}.

-doc "The kernels and their compiled modules, whether built or not.".
-spec modules() -> [{linux | freebsd, module()}].
modules() -> ?KERNELS.

-doc """
Mark the calling process as holding `Handle`'s module: `uk_kernel`'s holder
does, so that `claims/1` counts it as the other backends count theirs. The
module's code stays loaded either way.
""".
-spec claim(handle()) -> ok.
claim(#{module := Mod}) ->
    put(?CLAIM, [Mod | lists:delete(Mod, claimed())]),
    ok.

-doc "How many compiled kernels `Pid` holds.".
-spec claims(pid()) -> non_neg_integer().
claims(Pid) ->
    case erlang:process_info(Pid, dictionary) of
        {dictionary, D} ->
            case lists:keyfind(?CLAIM, 1, D) of
                {_, Mods} -> length(Mods);
                false -> 0
            end;
        undefined ->
            0
    end.

claimed() ->
    case get(?CLAIM) of
        undefined -> [];
        Mods -> Mods
    end.

os_of(Path) ->
    Abs = filename:absname(Path),
    case [Os || {Os, _} <- ?KERNELS, filename:absname(uk_kernel:path(Os)) =:= Abs] of
        [Os] -> {ok, Os};
        [] -> error
    end.

module_of(Os) ->
    {Os, Mod} = lists:keyfind(Os, 1, ?KERNELS),
    Mod.

module_sha(Mod) -> Mod:sha256().

%% The module and its `.so' sit in `priv': the application lists neither,
%% and a build without them is complete. The module's `on_load' finds the
%% `.so' beside its `.beam' by searching the code path, so `priv' goes at the
%% end of it, where only these modules are found.
ensure_loaded(Mod) ->
    case code:is_loaded(Mod) of
        {file, _} ->
            ok;
        false ->
            Priv = code:priv_dir(unkernel_beam),
            Base = filename:join(Priv, atom_to_list(Mod)),
            case filelib:is_regular(Base ++ ".beam") andalso filelib:is_regular(Base ++ ".so") of
                false ->
                    {error, not_built};
                true ->
                    _ = lists:member(Priv, code:get_path()) orelse code:add_pathz(Priv),
                    case code:ensure_loaded(Mod) of
                        {module, Mod} -> ok;
                        {error, Why} -> {error, Why}
                    end
            end
    end.

hex(Bin) -> binary:encode_hex(Bin, lowercase).

%% The top-level custom sections of a module, in order: the Linux kernel
%% carries its initrd, command line and data disk template in them.
custom_sections(<<"\0asm", 1:32/little, Rest/binary>>) ->
    sections(Rest, []).

sections(<<>>, Acc) ->
    lists:reverse(Acc);
sections(<<Id, Rest0/binary>>, Acc) ->
    {Size, Rest1} = leb(Rest0),
    <<Payload:Size/binary, Rest/binary>> = Rest1,
    case Id of
        0 ->
            {NameLen, P1} = leb(Payload),
            <<Name:NameLen/binary, Data/binary>> = P1,
            sections(Rest, [{Name, Data} | Acc]);
        _ ->
            sections(Rest, Acc)
    end.

leb(Bin) -> leb(Bin, 0, 0).

leb(<<1:1, B:7, Rest/binary>>, Shift, Acc) -> leb(Rest, Shift + 7, Acc bor (B bsl Shift));
leb(<<0:1, B:7, Rest/binary>>, Shift, Acc) -> {Acc bor (B bsl Shift), Rest}.

%%% ------------------------------------------------------------ instance ---

-doc """
An instance of `Handle`'s kernel with `MiB` of guest memory and room for
`MaxFibers` kernel tasks. `Imports` are `uk_host:imports/2`'s functions,
which get the instance as `{Module, Instance}`.
""".
-spec instantiate(handle(), map(), #{memory_mib := pos_integer(),
                                     max_fibers := pos_integer()}) ->
          {ok, instance()} | {error, term()}.
instantiate(#{module := Mod}, Imports, #{memory_mib := MiB, max_fibers := Max}) ->
    Wrapped = maps:map(fun(_, F) -> fun(Inst, Args) -> F({Mod, Inst}, Args) end end,
                       maps:remove({<<"env">>, <<"memory">>}, Imports)),
    case Mod:new(#{memory_pages => MiB * 16, max_memory_pages => MiB * 16,
                   max_fibers => Max, fiber_stack_bytes => ?FIBER_STACK_BYTES,
                   max_call_depth => ?MAX_CALL_DEPTH, imports => Wrapped}) of
        {ok, Inst} -> {ok, {Mod, Inst}};
        {error, _} = E -> E
    end.

-doc """
Free the instance's memory and fiber stacks. Refused while a call runs on
it, so the caller makes sure the process that ran it is gone first.
""".
-spec destroy(instance()) -> ok | {error, term()}.
destroy({Mod, Inst}) -> Mod:destroy(Inst).

-spec read_memory(instance(), non_neg_integer(), non_neg_integer()) ->
          {ok, binary()} | {error, term()}.
read_memory({Mod, Inst}, Addr, Len) -> Mod:read_memory(Inst, Addr, Len).

-spec write_memory(instance(), non_neg_integer(), iodata()) -> ok | {error, term()}.
write_memory({Mod, Inst}, Addr, Data) -> Mod:write_memory(Inst, Addr, Data).

-doc "The guest memory's size, in 64 KiB pages.".
-spec memory_size(instance()) -> {ok, non_neg_integer()} | {error, term()}.
memory_size({Mod, Inst}) -> Mod:memory_size(Inst).

-doc "An exported global, as `{ok, [Value]}` like the other backends.".
-spec get_global(instance(), binary()) -> {ok, [integer() | float()]} | {error, term()}.
get_global({Mod, Inst}, Name) ->
    case Mod:get_global(Inst, Name) of
        {ok, V} -> {ok, [V]};
        {error, _} = E -> E
    end.

start_fiber({Mod, Inst}, Entry, Args, Opts) -> Mod:start_fiber(Inst, Entry, Args, Opts).

resume_fiber({Mod, Inst}, Fiber, Res, Opts) -> Mod:resume_fiber(Inst, Fiber, Res, Opts).

drop_fiber({Mod, Inst}, Fiber) -> Mod:drop_fiber(Inst, Fiber).
