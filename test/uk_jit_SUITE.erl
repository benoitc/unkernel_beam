-module(uk_jit_SUITE).
-include_lib("stdlib/include/assert.hrl").
-export([all/0, capabilities/1, replacing_a_slot/1]).

all() -> [capabilities, replacing_a_slot].

capabilities(_) ->
    {ok, _} = application:ensure_all_started(wasm),
    Vm = self(),
    put(uk_vm, Vm),
    {ok, Server} = uk_jit:start_link(#{vm => Vm, mem => undefined, table => undefined}),
    try
        persistent_term:put({uk_vm, Vm}, #{}),
        ?assertEqual(0, uk_jit:caps()),
        Conf = uk_jit:conf(Server),
        persistent_term:put({uk_vm, Vm}, #{jit => Conf}),
        %% Fixed-width SIMD on the pinned runtime. Fused multiply-add,
        %% tail calls and cross-module chaining have independent bits.
        ?assertEqual(1 bor 2 bor 16 bor 32, uk_jit:caps()),
        persistent_term:put({uk_vm, Vm}, #{jit => maps:remove(caps, Conf)}),
        ?assertEqual(1 bor 2 bor 16, uk_jit:caps())
    after
        gen_server:stop(Server),
        persistent_term:erase({uk_vm, Vm}),
        erase(uk_vm)
    end.

%% Two guest tasks can remember an old slot when kwemu replaces it. The
%% resumed task must discover its replacement even after the old index key
%% was deleted, and freeing the slot must put the original function back.
replacing_a_slot(_) ->
    {ok, _} = application:ensure_all_started(wasm),
    {ok, Mod} = wasm:compile({wat, <<"(module (type $t (func (result i32))) "
        "(table (export \"table\") 3 funcref) (memory (export \"mem\") 1) "
        "(func $stub (type $t) i32.const 0) (elem (i32.const 1) $stub) "
        "(func (export \"run\") (result i32) i32.const 1 call_indirect (type $t)))">>}),
    {ok, Inst} = wasm:instantiate(Mod, #{}),
    {ok, Table} = wasm:extern(Inst, <<"table">>),
    {ok, Mem} = wasm:extern(Inst, <<"mem">>),
    Vm = self(),
    {ok, Server} = uk_jit:start_link(#{vm => Vm, mem => Mem, table => Table}),
    persistent_term:put({uk_vm, Vm}, #{jit => uk_jit:conf(Server)}),
    put(uk_vm, Vm),
    put(uk_inst, Inst),
    Task = spawn_link(fun() ->
                              put(uk_vm, Vm),
                              put(uk_inst, Inst),
                              task(Vm, Inst)
                      end),
    try
        Stub = wasm_table:get(Table, 1),
        0 = compile_block(Inst, 1, 1),
        [-1, -1, -1] = [compile_block(Inst, S, 9) || S <- [0, 2, 3]],
        {funcref, Old, _} = wasm_table:get(Table, 1),
        check(Task, 1),
        0 = compile_block(Inst, 1, 2),
        ?assertEqual(gone, persistent_term:get({uk_jit, Vm, Old}, gone)),
        check(Task, 2),
        {funcref, New, _} = wasm_table:get(Table, 1),
        ok = uk_jit:free(1),
        ?assertEqual(gone, persistent_term:get({uk_jit, Vm, New}, gone)),
        ?assertEqual(Stub, wasm_table:get(Table, 1)),
        check(Task, 0),
        #{live := 0, compiled := 2, freed := 2, failed := 3} = uk_jit:stats(Vm)
    after
        Task ! stop,
        gen_server:stop(Server),
        persistent_term:erase({uk_vm, Vm}),
        [persistent_term:erase(K) || {{uk_jit, V, _} = K, _} <- persistent_term:get(),
                                     V =:= Vm],
        wasm:destroy(Inst)
    end.

compile_block(Inst, Slot, N) ->
    Wat = iolist_to_binary(["(module (func (export \"f\") (result i32) i32.const ",
                            integer_to_list(N), "))"]),
    {ok, B} = wasm:encode({wat, Wat}),
    ok = wasm:write_memory(Inst, 0, B),
    uk_jit:compile(Inst, 0, byte_size(B), Slot, 0).

check(Pid, Want) ->
    Pid ! run,
    receive {Pid, Result} -> ?assertEqual({ok, [Want]}, Result)
    after 5000 -> error(task_timeout)
    end.

task(Parent, Inst) ->
    receive
        run ->
            ok = uk_jit:sync(),
            Parent ! {self(), wasm:call(Inst, <<"run">>, [])},
            task(Parent, Inst);
        stop -> ok
    end.
