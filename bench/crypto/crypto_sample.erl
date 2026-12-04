%% Only used by the benchmark. Compile against the pinned erlang_wasm headers.
-module(crypto_sample).
-export([measure/4]).
-include_lib("wasm/include/wasm.hrl").

measure(Vm, Algorithm, Directory, Run) ->
    #{jit := #{server := Jit}} = uk_vm:context(Vm),
    Dir = filename:join(Directory, Algorithm),
    ok = filelib:ensure_dir(filename:join(Dir, "blocks.tsv")),
    Parent = self(),
    Tracer = spawn_link(fun() -> collect(Vm, undefined, #{}, #{}, #{}) end),
    Session = trace:session_create(crypto_blocks, Tracer, []),
    try
        %% The JIT server builds one module at a time. Pair its input bytes
        %% with the validated module identity passed to instantiate/3.
        1 = trace:function(Session, {wasm, compile, 1},
                           [{['$1'], [ {is_binary, '$1'} ], [{message, '$1'}]}], []),
        1 = trace:function(Session, {wasm, instantiate, 3},
                           [{['$1','_','_'], [], [{message, {element, #module.identity, '$1'}}]}], []),
        1 = trace:process(Session, Jit, true, [call, arity]),
        Output = Run(),
        trace:process(Session, Jit, false, [call]),
        Ref = trace:delivered(Session, Jit),
        receive {trace_delivered, Jit, Ref} -> ok end,
        Tracer ! {finish, Parent},
        receive {Tracer, Modules, Counts, Leaves} ->
            report(Dir, Output, Modules, Counts),
            write_leaves(Dir, Leaves) end,
        Output
    after
        trace:session_destroy(Session),
        unlink(Tracer),
        exit(Tracer, shutdown)
    end.

collect(Vm, Pending, Modules, Counts, Totals) ->
    receive
        {trace, _, call, {wasm, compile, 1}, Bytes} ->
            collect(Vm, Bytes, Modules, Counts, Totals);
        {trace, _, call, {wasm, instantiate, 3}, Id} when is_binary(Pending) ->
            collect(Vm, undefined, Modules#{Id => Pending}, Counts, Totals);
        {finish, Parent} ->
            Parent ! {self(), Modules, Counts, Totals}
    after 9 ->
        Before = resident(),
        {links, Links} = process_info(Vm, links),
        Fields = [{dictionary, uk_vm}, status, current_stacktrace],
        Leaves = [{M, F} || P <- Links, is_pid(P),
                  [{{dictionary, uk_vm}, Owner}, {status, S}, {current_stacktrace, [{M,F,_,_}|_]}]
                    <- [process_info(P, Fields)], Owner =:= Vm,
                  (S =:= running orelse S =:= runnable orelse S =:= garbage_collecting)],
        After = resident(),
        Stable = [Id || {M, _} <- Leaves, {ok, Id} <- [maps:find(M, Before)],
                         is_reference(Id), maps:find(M, After) =:= {ok, Id}],
        Next = lists:foldl(fun(Id, A) -> maps:update_with(Id, fun(N) -> N + 1 end, 1, A) end,
                           Counts, Stable),
        Keys = [case {maps:find(M, Before), maps:find(M, After)} of
                    {{ok, Ref}, {ok, Ref}} when is_reference(Ref) -> guest_code;
                    {{ok, {sha256, H}}, {ok, {sha256, H}}} -> kernel_code;
                    {error, error} -> {M, F};
                    _ -> changing_slot
                end || {M, F} <- Leaves],
        All = lists:foldl(fun(Key, A) -> maps:update_with(Key, fun(N) -> N + 1 end, 1, A) end,
                          Totals, Keys),
        collect(Vm, Pending, Modules, Next, All)
    end.

resident() ->
    maps:from_list([{M, Id} || {M, {Id, _ABI}, _Owners} <- wasm_code_slots:resident()]).

write_leaves(Dir, Counts) ->
    Sorted = lists:reverse(lists:sort([{N, K} || K := N <- Counts])),
    ok = file:write_file(filename:join(Dir, "leaves.tsv"),
                         ["samples\tleaf\n", [io_lib:format("~b\t~w~n", [N,K]) || {N,K} <- Sorted]]).

report(Dir, Output, Modules, Counts) ->
    {match, [L, H, Off]} = re:run(Output, <<"code ([0-9a-f]+)-([0-9a-f]+) r-xp ([0-9a-f]+)">>,
                                  [{capture, all_but_first, binary}]),
    [Lo, Hi, Offset] = [binary_to_integer(B, 16) || B <- [L, H, Off]],
    {ok, File} = file:open(filename:join(Dir, "blocks.tsv"), [write]),
    try
        io:format(File, "samples\tsha256\tlibcrypto_file_offsets_hex~n", []),
        Sorted = lists:reverse(lists:sort([{N, Id} || Id := N <- Counts, is_map_key(Id, Modules)])),
        lists:foreach(fun({N, Id}) ->
            Bytes = maps:get(Id, Modules),
            Hash = binary:encode_hex(crypto:hash(sha256, Bytes), lowercase),
            ok = file:write_file(filename:join(Dir, [binary_to_list(Hash), ".wasm"]), Bytes),
            {ok, M} = wasm_decode:module(Bytes),
            PCs = lists:usort([I - Lo + Offset || #func{body = Body} <- M#module.funcs,
                               I <- constants(Body), I >= Lo, I < Hi, I rem 4 =:= 0]),
            io:format(File, "~b\t~s\t~s~n", [N, Hash, lists:join($,, [integer_to_list(P, 16) || P <- PCs])])
        end, Sorted),
        io:format("~s captured=~b sampled_modules=~b~n", [Dir, map_size(Modules), length(Sorted)])
    after file:close(File) end.

constants({i64_const, I}) -> [I];
constants(T) when is_tuple(T) -> constants(tuple_to_list(T));
constants(L) when is_list(L) -> lists:flatmap(fun constants/1, L);
constants(_) -> [].
