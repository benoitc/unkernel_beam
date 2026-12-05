#!/usr/bin/env escript
%% Where the emulator's schedulers spend their time, from a macOS `sample' of the
%% node taken while a lookup runs. See README.md beside this file.
-mode(compile).

main([File]) ->
    {ok, Bin} = file:read_file(File),
    Lines = binary:split(Bin, <<"\n">>, [global]),
    Graph = lists:takewhile(fun(L) -> not prefix(L, <<"Total number in stack">>) end,
                            tl(lists:dropwhile(fun(L) -> not prefix(L, <<"Call graph:">>) end,
                                               Lines))),
    Nodes = [N || L <- Graph, {ok, N} <- [graph_line(L)]],
    Self = self_counts(Nodes),
    ByCat = lists:foldl(fun({Name, N}, Acc) ->
                                Cat = category(Name),
                                maps:update_with(Cat, fun({T, Ns}) -> {T + N, [{N, Name} | Ns]} end,
                                                 {N, [{N, Name}]}, Acc)
                        end, #{}, Self),
    Active = lists:sum([T || C := {T, _} <- ByCat, C =/= idle]),
    io:format("active_self_samples=~b~n", [Active]),
    [begin
         io:format("~6b ~5.1f% ~s~n", [T, T * 100 / max(1, Active), label(C)]),
         C =:= generated orelse
             [io:format("         ~6b ~s~n", [N, Name])
              || {N, Name} <- lists:sublist(lists:reverse(lists:sort(merge(Ns))), 10)]
     end || {T, C, Ns} <- lists:reverse(lists:sort([{T, C, Ns} || C := {T, Ns} <- ByCat])),
            C =/= idle],
    ok;
main(_) ->
    io:format(standard_error, "usage: escript bench/apk-search/shares.escript SAMPLE_FILE~n", []),
    halt(2).

prefix(Line, P) -> binary:longest_common_prefix([Line, P]) =:= byte_size(P).

%% A call graph line: a tree prefix of spaces and `+ ! : |', a count, a symbol.
graph_line(Line) ->
    case re:run(Line, "^([ +!:|]*?)([0-9]+) +(.*)$", [{capture, all_but_first, binary}]) of
        {match, [Pre, Count, Rest]} ->
            Name = case re:run(Rest, "^(.+?) +\\(in ", [{capture, all_but_first, binary}]) of
                       {match, [N]} -> N;
                       nomatch -> Rest
                   end,
            {ok, {byte_size(Pre), binary_to_integer(Count), Name}};
        nomatch ->
            none
    end.

%% A node's own samples are its count less its children's: the lines that follow
%% it one level deeper.
self_counts(Nodes) -> self_counts(Nodes, [], []).

self_counts([], Stack, Acc) ->
    close(Stack, -1, Acc);
self_counts([{Depth, Count, Name} | Rest], Stack, Acc) ->
    {Stack1, Acc1} = pop(Stack, Depth, Acc),
    Stack2 = case Stack1 of
                 [{D, C, N, Kids} | T] -> [{D, C, N, Kids + Count} | T];
                 [] -> []
             end,
    self_counts(Rest, [{Depth, Count, Name, 0} | Stack2], Acc1).

pop([{D, C, N, Kids} | T], Depth, Acc) when D >= Depth ->
    pop(T, Depth, [{N, C - Kids} | Acc]);
pop(Stack, _Depth, Acc) ->
    {Stack, Acc}.

close(Stack, Depth, Acc) ->
    {[], Acc1} = pop(Stack, Depth, Acc),
    [{N, S} || {N, S} <- Acc1, S > 0, binary:match(N, <<"Thread_">>) =:= nomatch].

merge(Ns) ->
    [{N, Name} || Name := N <- lists:foldl(fun({N, Name}, A) ->
                                                   maps:update_with(Name, fun(X) -> X + N end, N, A)
                                           end, #{}, Ns)].

label(generated) -> "generated BEAM code";
label(integers) -> "big-integer helpers";
label(atomics) -> "atomics get and put";
label(memory) -> "heap allocation and collection";
label(nif) -> "memory NIF";
label(other) -> "other runtime".

%% An address with no symbol is code the BEAM's JIT emitted. The integer helpers
%% only run when an operand or a result is not a small integer.
category(Name) ->
    Idle = [<<"__psynch_cvwait">>, <<"__select">>, <<"kevent">>, <<"read">>, <<"swtch_pri">>,
            <<"mach_msg2_trap">>, <<"__workq_kernreturn">>, <<"semaphore_wait_trap">>,
            <<"poll">>, <<"__semwait_signal">>, <<"sched_spin_wait">>, <<"erts_schedule">>,
            <<"thr_yield">>, <<"sched_yield">>],
    Tests = [{generated, "^\\?\\?\\?"},
             {integers, "^(big_|I_|B_|D_|Z_|small_to_big|erts_band|erts_bor|erts_bxor|erts_bnot|"
                        "erts_shift|erts_mixed_|erts_int_|erts_cmp_compound|term_to_Uint|"
                        "term_to_Sint|erts_make_integer|uint_to_big|erts_big|erts_uint64|"
                        "erts_sint64|erts_bld_u|erts_gc_mixed|erts_cmp$)"},
             {atomics, "^atomics_"},
             {nif, "wasm_mem_nif|^mem_|^n_ld|^n_st"},
             {memory, "sweep|garbage|erts_heap_alloc|memmove|offset_heap|minor_collection|"
                      "major_collection|do_minor|any_heap|alcu|aoff|mbc_|malloc|dealloc|bzero|"
                      "memset|erts_alloc|rbt_"}],
    case lists:member(Name, Idle) of
        true -> idle;
        false -> first(Name, Tests)
    end.

first(_Name, []) -> other;
first(Name, [{Cat, Re} | Rest]) ->
    case re:run(Name, Re, [{capture, none}]) of
        match -> Cat;
        nomatch -> first(Name, Rest)
    end.
