-module(uk_jit).
-moduledoc """
The host side of kwemu's JIT tier. kwemu, the aarch64 emulator inside the
kernel, turns a block of guest code that runs often into a small wasm
module and hands it over (`kw_host_jit_compile`). The host compiles it,
instantiates it against the kernel's memory and function table, and puts
its function `f` in the table slot kwemu names: kwemu then calls the block
instead of interpreting it. `kw_host_jit_free` puts back what the slot held
before. The slots are a pool of stubs kwemu keeps in the kernel's table, so
the table never grows. The contract is unkernel's (`js/core/jit.ts`).

Each machine with the JIT on has one of these processes, which owns its
blocks' instances, so the task that compiled one may stop without taking it
away. A block is reached by `call_indirect` from whichever task runs it, and
erlang_wasm resolves such a call only to an instance that process knows:
every task learns its machine's live blocks on its way in (`sync/0`),
cheaply when none changed.

What the tasks read without a message, the live blocks and the counters, is
in the machine's context (`uk_vm:context/0`), under `jit`. A block's
instance lives in persistent_term while its slot is live. An ordered ETS
table lets a task find the additions since its last switch in.
""".
-behaviour(gen_server).

-export([start_link/1, conf/1, caps/0, compile/5, free/1, sync/0, stats/1]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2, terminate/2]).

-include_lib("wasm/include/wasm.hrl").

%% `kw_host_jit_caps' bits: available, 32-bit memory (the kernel is lowered
%% to it), the kernel's table offered as `env.table', and fixed-width SIMD.
-define(CAP_AVAILABLE, 1).
-define(CAP_MEM32, 2).
-define(CAP_TABLE, 16).
-define(CAP_SIMD, 32).
-define(BASE_CAPS, (?CAP_AVAILABLE bor ?CAP_MEM32 bor ?CAP_TABLE)).
%% kwemu's emit buffer is 32 KiB: anything much larger is not from kwemu.
-define(MAX_MODULE, (1 bsl 20)).

-define(C_COMPILED, 1).
-define(C_FAILED, 2).
-define(C_FREED, 3).
-define(C_BYTES, 4).
-define(C_COMPILE_US, 5).
-define(COUNTERS, 5).

-record(st, {vm, table, mem, conf, saved = #{}, live = #{}}).

%%% ------------------------------------------------------------------ api ---

-doc """
Start the JIT of machine `Vm`, on the kernel's memory and function table.
""".
start_link(#{vm := Vm, mem := Mem, table := Table}) ->
    gen_server:start_link(?MODULE, {Vm, Mem, Table}, []).

-doc "What the machine's tasks read without a message: `uk_vm` puts it in the context.".
conf(Jit) -> gen_server:call(Jit, conf).

-doc "What `kw_host_jit_caps` answers: 0 when the JIT is not running.".
caps() ->
    case conf() of
        undefined -> 0;
        Conf -> maps:get(caps, Conf, ?BASE_CAPS)
    end.

-doc """
`kw_host_jit_compile(ptr, len, slot, flags)`, in the task that asked: 0
once the block is in its slot, -1 if not (kwemu then interprets that block
for good).
""".
compile(Ctx, Ptr, Len0, Slot, _Flags) ->
    Len = Len0 band 16#FFFFFFFF,
    case conf() of
        undefined ->
            -1;
        _ when Len =:= 0; Len > ?MAX_MODULE ->
            -1;
        #{server := Jit} ->
            case wasm:read_memory(Ctx, Ptr, Len) of
                {ok, Bytes} ->
                    case gen_server:call(Jit, {compile, Slot, Bytes}, infinity) of
                        ok -> ok = sync(), 0;
                        error -> -1
                    end;
                _ ->
                    -1
            end
    end.

-doc "`kw_host_jit_free(slot)`: the slot gets back what it held first.".
free(Slot) ->
    case conf() of
        undefined -> ok;
        #{server := Jit} -> gen_server:call(Jit, {free, Slot}, infinity)
    end.

-doc """
Make every live block's instance known to this process, so a call into a
block resolves here. Nothing to do when no block changed since this process
last looked.
""".
sync() ->
    case conf() of
        undefined ->
            ok;
        #{gen := G, live := Tab} ->
            Now = atomics:get(G, 1),
            case get(uk_jit_gen) of
                Now -> ok;
                Last ->
                    Since = case Last of
                                undefined ->
                                    %% A block can call back into the kernel.
                                    ok = wasm_instance:remember(uk_vm:instance()),
                                    0;
                                _ -> Last
                            end,
                    remember_new(Tab, Since),
                    put(uk_jit_gen, Now),
                    ok
            end
    end.

%% Successive compilations have increasing keys. An ordered_set can seek
%% past a key even if its block was freed while this task was parked.
remember_new(Tab, Since) ->
    case ets:next_lookup(Tab, Since) of
        '$end_of_table' -> ok;
        {Key, [{Key, Name}]} ->
            ok = wasm_instance:remember(persistent_term:get(Name)),
            remember_new(Tab, Key)
    end.

-doc """
Machine `Vm`'s blocks compiled, failed and freed, bytes and time spent
compiling, and how many are live: empty when its JIT is off.
""".
stats(Vm) ->
    case maps:get(jit, uk_vm:context(Vm), undefined) of
        undefined ->
            #{};
        #{counters := C, live := Tab} ->
            Names = [compiled, failed, freed, bytes, compile_us],
            maps:from_list([{live, ets:info(Tab, size)} |
                            lists:zip(Names, [counters:get(C, I) || I <- lists:seq(1, ?COUNTERS)])])
    end.

%% The task's machine's JIT, `undefined' when it is off.
conf() -> maps:get(jit, uk_vm:context(), undefined).

%%% ------------------------------------------------------------ callbacks ---

init({Vm, Mem, Table}) ->
    Conf = #{server => self(), caps => ?BASE_CAPS bor simd_cap(),
             gen => atomics:new(1, []),
             live => ets:new(uk_jit_live, [ordered_set, protected, {read_concurrency, true}]),
             counters => counters:new(?COUNTERS, [write_concurrency])},
    {ok, #st{vm = Vm, table = Table, mem = Mem, conf = Conf}}.

handle_call(conf, _From, #st{conf = Conf} = St) ->
    {reply, Conf, St};
handle_call({compile, Slot, Bytes}, _From,
            #st{vm = Vm, table = Table, saved = Saved, conf = Conf} = St) ->
    #{counters := C, live := Tab, gen := G} = Conf,
    T0 = erlang:monotonic_time(microsecond),
    case build_slot(Slot, Bytes, St) of
        {ok, Inst, F} ->
            %% The slot's first function is kept for the free; a compile into
            %% a slot that holds a block replaces that block.
            St1 = case maps:is_key(Slot, Saved) of
                      true -> drop(Slot, St);
                      false -> St#st{saved = Saved#{Slot => wasm_table:get(Table, Slot)}}
                  end,
            Id = wasm_instance:id(Inst),
            Key = atomics:get(G, 1) + 1,
            ok = wasm_table:set(Table, Slot, {funcref, Id, F}),
            Name = {?MODULE, Vm, Id},
            persistent_term:put(Name, Inst),
            true = ets:insert(Tab, {Key, Name}),
            atomics:put(G, 1, Key),
            counters:add(C, ?C_COMPILED, 1),
            counters:add(C, ?C_BYTES, byte_size(Bytes)),
            counters:add(C, ?C_COMPILE_US, erlang:monotonic_time(microsecond) - T0),
            {reply, ok, St1#st{live = (St1#st.live)#{Slot => {Key, Inst}}}};
        {error, _} ->
            counters:add(C, ?C_FAILED, 1),
            {reply, error, St}
    end;
handle_call({free, Slot}, _From, #st{table = Table, saved = Saved} = St) ->
    case maps:take(Slot, Saved) of
        {First, Saved1} ->
            St1 = drop(Slot, St),
            ok = wasm_table:set(Table, Slot, First),
            {reply, ok, St1#st{saved = Saved1}};
        error ->
            {reply, ok, St}
    end.

handle_cast(_Msg, St) -> {noreply, St}.

handle_info(_Msg, St) -> {noreply, St}.

%% uk_vm releases any still-live block records after this process exits.
terminate(_Why, _St) -> ok.

%%% -------------------------------------------------------------- helpers ---

%% Probe the execution path used by guest blocks once per JIT lifetime.
%% Splat 0xAB across the lanes. Its population count is five in each lane.
simd_cap() ->
    Probe = <<"(module (func (export \"f\") (param i32) (result i32) "
              "local.get 0 i8x16.splat i8x16.popcnt i8x16.extract_lane_u 0))">>,
    maybe
        {ok, Mod} ?= wasm:compile({wat, Probe}),
        %% Request baseline compilation before the single probe call.
        {ok, Inst} ?= wasm:instantiate(Mod, #{}, (block_options())#{compile_after => 0}),
        try wasm:call(Inst, <<"f">>, [16#AB]) of
            {ok, [5]} -> ?CAP_SIMD;
            _ -> 0
        after
            wasm:destroy(Inst)
        end
    else
        {error, _} -> 0
    end.

block_options() ->
    #{fuel => infinity, timeout => infinity, max_depth => 16384, compile => true,
      compile_quality => baseline, compile_after => 1}.

%% kwemu reserves zero. A fresh slot must hold one of the kernel's stubs.
build_slot(Slot, Bytes, #st{table = Table} = St) ->
    maybe
        true ?= Slot > 0 andalso Slot < wasm_table:size(Table),
        {funcref, _, _} ?= wasm_table:get(Table, Slot),
        build(Bytes, St)
    else
        _ -> {error, bad_slot}
    end.

%% Compiled at baseline at once: a block is small, and it is here because it
%% runs often.
build(Bytes, #st{table = Table, mem = Mem}) ->
    maybe
        {ok, Mod} ?= wasm:compile(Bytes),
        {ok, F} ?= entry(Mod),
        {ok, Inst} ?= wasm:instantiate(Mod, #{{<<"env">>, <<"memory">>} => Mem,
                                              {<<"env">>, <<"table">>} => Table},
                                       block_options()),
        {ok, Inst, F}
    end.

entry(#module{exports = Es}) ->
    case [I || #export{name = <<"f">>, desc = {func, I}} <- Es] of
        [F] -> {ok, F};
        _ -> {error, no_f}
    end.

drop(Slot, #st{vm = Vm, live = Live, conf = Conf} = St) ->
    #{counters := C, live := Tab} = Conf,
    case maps:take(Slot, Live) of
        {{Key, Inst}, Live1} ->
            true = ets:delete(Tab, Key),
            counters:add(C, ?C_FREED, 1),
            _ = wasm:destroy(Inst),
            persistent_term:erase({?MODULE, Vm, wasm_instance:id(Inst)}),
            St#st{live = Live1};
        error ->
            St
    end.
