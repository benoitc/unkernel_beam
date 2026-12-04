#!/usr/bin/env escript
%% Write a kernel's hot list: the functions a boot to the console prompt
%% spends its time in, one function index per line, which `make unit'
%% compiles ahead of time. The indexes are those of one kernel build, so run
%% this again whenever the kernel changes, then `make unit'.
%%
%%     escript scripts/hot-functions.escript [KERNEL [BOOTS]]
%%
%% KERNEL is `linux' (the default: `priv/unkernel.wasm', written to
%% `priv/unkernel.hot') or `freebsd' (`priv/freebsd.wasm', written to
%% `priv/freebsd.hot'). From the repository, after `make fetch' (and
%% `make freebsd') and `rebar3 compile'.
%%
%% A first boot records every function the kernel's tasks run on the way to
%% the prompt. Those are compiled at baseline quality into a unit that only
%% this script loads, and BOOTS compiled boots (20 unless given) then sample
%% each task's current function every millisecond. The functions sampled at
%% least once are the list; the rest of the kernel stays interpreted. A
%% function with little time can go unsampled in a few boots: 5 boots found
%% 157 functions where 20 found 329. About seven minutes for Linux on an
%% Apple M4 Pro.
%%
%% The first boot runs interpreted, but for FreeBSD, whose rc did not reach
%% its prompt in 25 minutes that way: it starts from a seed, every function
%% of the aarch64 emulator the kernel links (by name: `.La64...' and
%% `kw_...'), compiled, which brings its prompt to about four minutes, and
%% the list keeps them.
-mode(compile).

%% Resolve a maintained workload profile against this kernel's name section.
%% Function indices are local to a binary and can move after a config change.
main(["--from-names", Kernel, NameFile]) ->
    #{file := File, out := Out} = kernel(Kernel),
    {ok, Bin} = file:read_file(NameFile),
    Wanted = maps:from_keys(binary:split(Bin, <<"\n">>, [global,trim_all]), true),
    Matched = maps:filter(fun(_, N) -> maps:is_key(N, Wanted) end, names(File)),
    Missing = maps:keys(maps:without(maps:values(Matched), Wanted)),
    case {map_size(Matched), Missing} of
        {0, _} -> say("no profile functions matched ~ts", [File]), halt(1);
        {_, []} ->
            Fs = lists:sort(maps:keys(Matched)),
            ok = file:write_file(Out, [[integer_to_list(F), $\n] || F <- Fs]),
            say("~ts: ~b functions matched by name", [Out,length(Fs)]);
        _ -> say("profile names missing from ~ts: ~p", [File,Missing]), halt(1)
    end;
main(Args) ->
    {Kernel, Boots} = case Args of
                          [] -> {"linux", 20};
                          [K] -> {K, 20};
                          [K, N] -> {K, list_to_integer(N)}
                      end,
    #{file := File, out := Out, opts := Opts} = kernel(Kernel),
    _ = [code:add_patha(E) || E <- filelib:wildcard("_build/default/lib/*/ebin")],
    {ok, _} = application:ensure_all_started(unkernel_beam),
    {ok, Bin} = file:read_file(File),
    {ok, Mod} = wasm:load(Bin),
    Seed = seed(Kernel, File),
    Held = case Seed of
               [] -> none;
               _ ->
                   say("~b functions in the seed", [length(Seed)]),
                   hold(unit(Mod, Seed, full, "seed.unit"))
           end,
    Ran = boot(File, Opts, fun ran/3, maps:from_list([{F, true} || F <- Seed])),
    release(Held),
    say("~b functions ran in the first boot", [map_size(Ran)]),
    Functions = lists:sort(maps:keys(Ran)),
    _ = hold(unit(Mod, Functions, baseline, "profile.unit")),
    say("compiled ~b functions for the profile", [length(Functions)]),
    Samples = lists:foldl(fun(I, Acc) ->
                                  S = boot(File, Opts, fun sampled/3, Acc),
                                  say("boot ~b of ~b: ~b samples", [I, Boots, total(S)]),
                                  S
                          end, #{}, lists:seq(1, Boots)),
    Hot = lists:usort(maps:keys(Samples) ++ Seed),
    ok = file:write_file(Out, [[integer_to_list(I), $\n] || I <- Hot]),
    say("~ts: ~b functions, from ~b samples", [Out, length(Hot), total(Samples)]),
    halt(0).

kernel("linux") ->
    #{file => "priv/unkernel.wasm", out => "priv/unkernel.hot", opts => #{}};
kernel("freebsd") ->
    #{file => "priv/freebsd.wasm", out => "priv/freebsd.hot", opts => #{kernel => freebsd}};
kernel(Other) ->
    say("no kernel ~s: linux or freebsd", [Other]),
    halt(2).

%% The emulator's functions in `File', by name.
seed("linux", _File) ->
    [];
seed(_, File) ->
    %% The name section names the imports too, which nothing compiles. An
    %% escript cannot include wasm.hrl: element 5 of the module record is its
    %% import list.
    {ok, Bin} = file:read_file(File),
    {ok, M} = wasm:compile(Bin),
    Imported = length([x || Im <- element(5, M), element(1, element(4, Im)) =:= func]),
    lists:usort([I || I := N <- names(File), I >= Imported,
                      binary:match(N, [<<".La64">>, <<"kw_">>]) =/= nomatch]).

unit(Mod, Functions, Quality, Name) ->
    {ok, Unit, _} = wasm:precompile(Mod, #{functions => Functions, quality => Quality}),
    File = filename:join(filename:basedir(user_cache, "unkernel_beam"), Name),
    ok = filelib:ensure_dir(File),
    ok = file:write_file(File, Unit),
    File.

%% One boot to the prompt, calling `Look(Vm, Tasks, Acc)' every millisecond
%% meanwhile. The kernel is given by path, so the machine loads no unit of
%% its own: only what this script holds.
boot(File, Opts, Look, Acc0) ->
    Self = self(),
    Log = spawn_link(fun() -> watch(Self, <<>>) end),
    {ok, Vm} = unkernel_beam:boot(Opts#{module => File, output => Log}),
    Acc = poll(Vm, Look, Acc0),
    ok = unkernel_beam:stop(Vm),
    unlink(Log),
    exit(Log, kill),
    Acc.

poll(Vm, Look, Acc) ->
    receive
        prompt -> Acc
    after 1 ->
        Tasks = [P || P <- element(2, process_info(Vm, links)), is_pid(P)],
        poll(Vm, Look, Look(Vm, Tasks, Acc))
    end.

%% The functions each task has run, which it keeps in its dictionary.
ran(Vm, Tasks, Acc) ->
    #{inst_id := Id} = uk_vm:context(Vm),
    Key = {wasm_ir_keys, Id},
    lists:foldl(fun(P, A) ->
                        case process_info(P, {dictionary, Key}) of
                            {{dictionary, Key}, Fs} when is_list(Fs) ->
                                lists:foldl(fun(F, A1) -> A1#{F => true} end, A, Fs);
                            _ ->
                                A
                        end
                end, Acc, Tasks).

%% A task running compiled code is in a function named after its position
%% in its unit's function list: `wasm_f_K', or a closure of it.
sampled(_Vm, Tasks, Acc) ->
    lists:foldl(fun(P, A) ->
                        case process_info(P, current_function) of
                            {current_function, {M, F, _}} -> count(M, F, A);
                            _ -> A
                        end
                end, Acc, Tasks).

count(M, F, Acc) ->
    case re:run(atom_to_list(F), "wasm_f_([0-9]+)", [{capture, all_but_first, list}]) of
        {match, [K]} ->
            case wasm_code_slots:functions(M) of
                {ok, Fs} ->
                    I = lists:nth(list_to_integer(K) + 1, Fs),
                    maps:update_with(I, fun(N) -> N + 1 end, 1, Acc);
                _ ->
                    Acc
            end;
        nomatch ->
            Acc
    end.

total(Samples) -> lists:sum(maps:values(Samples)).

%% The process that loads a unit holds it for as long as it lives.
hold(File) ->
    Self = self(),
    Pid = spawn(fun() ->
                        Self ! {held, wasm:preload(File)},
                        receive stop -> ok end
                end),
    receive {held, ok} -> Pid end.

release(none) -> ok;
release(Pid) ->
    Ref = monitor(process, Pid),
    Pid ! stop,
    receive {'DOWN', Ref, process, Pid, _} -> ok end.

%% The console prompt: Linux's base shell and FreeBSD's root login both end
%% it with `~ # '.
watch(Main, Buf) ->
    receive
        {unkernel_output, _, Bytes} ->
            All = <<Buf/binary, Bytes/binary>>,
            case binary:match(All, <<"~ # ">>) of
                nomatch ->
                    Keep = min(64, byte_size(All)),
                    watch(Main, binary:part(All, byte_size(All) - Keep, Keep));
                _ ->
                    Main ! prompt,
                    watch(Main, <<>>)
            end;
        _ ->
            watch(Main, Buf)
    end.

%% Function index => name, from the module's name section, read from the
%% file's sections as they are.
names(Path) ->
    {ok, <<"\0asm", _Version:32, Sections/binary>>} = file:read_file(Path),
    name_section(Sections).

name_section(<<>>) ->
    #{};
name_section(<<Id, B/binary>>) ->
    {Len, B1} = leb(B),
    <<Body:Len/binary, Rest/binary>> = B1,
    case Id of
        0 ->
            {NLen, B2} = leb(Body),
            case B2 of
                <<Name:NLen/binary, Payload/binary>> when Name =:= <<"name">> -> name_sub(Payload);
                _ -> name_section(Rest)
            end;
        _ ->
            name_section(Rest)
    end.

name_sub(<<>>) -> #{};
name_sub(<<Id, B1/binary>>) ->
    {Len, B2} = leb(B1),
    <<Body:Len/binary, Rest/binary>> = B2,
    case Id of
        1 -> {N, B3} = leb(Body), fnames(N, B3, #{});
        _ -> name_sub(Rest)
    end.

fnames(0, _, Acc) -> Acc;
fnames(N, B, Acc) ->
    {Idx, B1} = leb(B),
    {L, B2} = leb(B1),
    <<Name:L/binary, B3/binary>> = B2,
    fnames(N - 1, B3, Acc#{Idx => Name}).

leb(B) -> leb(B, 0, 0).
leb(<<0:1, V:7, R/binary>>, Acc, Sh) -> {Acc bor (V bsl Sh), R};
leb(<<1:1, V:7, R/binary>>, Acc, Sh) -> leb(R, Acc bor (V bsl Sh), Sh + 7).

say(Fmt, Args) ->
    io:format("hot-functions: " ++ Fmt ++ "~n", Args).
