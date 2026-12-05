#!/usr/bin/env escript
%% Which functions of a kernel are in its compiled unit, by name and size.
%% See README.md beside this file.
-mode(compile).

main([Wasm, UnitFile]) ->
    ok = code:add_pathsa(filelib:wildcard("_build/default/lib/*/ebin") ++
                         filelib:wildcard("_build/default/checkouts/*/ebin")),
    {ok, UnitBin} = file:read_file(UnitFile),
    {ok, #{functions := Fs} = U} = wasm_unit_file:decode(UnitBin),
    In = maps:from_keys(Fs, true),
    io:format("unit quality=~w abi=~b erlang_wasm=~s otp=~s functions=~b beam_bytes=~b~n",
              [maps:get(quality, U), maps:get(abi, U), maps:get(version, U), maps:get(otp, U),
               map_size(In), byte_size(maps:get(beam, U))]),
    {ok, <<"\0asm", _:32, Sections/binary>>} = file:read_file(Wasm),
    S = sections(Sections, #{}),
    Imported = imports(maps:get(2, S)),
    Names = name_sub(maps:get(name, S)),
    Rows = [{Size, Imported + I, maps:get(Imported + I, Names, <<"?">>)}
            || {I, Size} <- lists:enumerate(0, bodies(maps:get(10, S)))],
    Emu = [R || {_, _, N} = R <- Rows, is_emulator(N)],
    summary("module", Rows, In),
    summary("emulator", Emu, In),
    io:format("~nlargest functions: bytes index in_unit name~n"),
    [io:format("~8b ~6b ~-5w ~s~n", [Size, Idx, is_map_key(Idx, In), N])
     || {Size, Idx, N} <- top(Rows, 30)],
    io:format("~nemulator functions outside the unit: bytes index name~n"),
    [io:format("~8b ~6b ~s~n", [Size, Idx, N])
     || {Size, Idx, N} <- top([R || {_, Idx, _} = R <- Emu, not is_map_key(Idx, In)], 60)],
    ok;
main(_) ->
    io:format(standard_error, "usage: escript bench/apk-search/unit.escript KERNEL.wasm KERNEL.wasm.unit~n", []),
    halt(2).

summary(Label, Rows, In) ->
    Inside = [R || {_, Idx, _} = R <- Rows, is_map_key(Idx, In)],
    io:format("~s functions=~b code_bytes=~b in_unit=~b in_unit_bytes=~b~n",
              [Label, length(Rows), bytes(Rows), length(Inside), bytes(Inside)]).

bytes(Rows) -> lists:sum([Size || {Size, _, _} <- Rows]).

top(Rows, N) -> lists:sublist(lists:reverse(lists:sort(Rows)), N).

is_emulator(Name) -> binary:match(Name, [<<"a64.">>, <<"emu.">>, <<"kw_">>]) =/= nomatch.

sections(<<>>, Acc) -> Acc;
sections(<<Id, B/binary>>, Acc) ->
    {Len, B1} = leb(B),
    <<Body:Len/binary, Rest/binary>> = B1,
    sections(Rest, case Id of
                       0 ->
                           {NLen, B2} = leb(Body),
                           case B2 of
                               <<"name", Payload/binary>> when NLen =:= 4 -> Acc#{name => Payload};
                               _ -> Acc
                           end;
                       _ ->
                           Acc#{Id => Body}
                   end).

%% The imported functions come first in the index space.
imports(B) -> {N, B1} = leb(B), import(N, B1, 0).

import(0, _, Funcs) -> Funcs;
import(N, B, Funcs) ->
    {L1, B1} = leb(B), <<_:L1/binary, B2/binary>> = B1,
    {L2, B3} = leb(B2), <<_:L2/binary, Kind, B4/binary>> = B3,
    case Kind of
        0 -> {_, B5} = leb(B4), import(N - 1, B5, Funcs + 1);
        1 -> <<_Ref, B5/binary>> = B4, import(N - 1, limits(B5), Funcs);
        2 -> import(N - 1, limits(B4), Funcs);
        3 -> <<_Type, _Mut, B5/binary>> = B4, import(N - 1, B5, Funcs);
        4 -> <<_Attr, B5/binary>> = B4, {_, B6} = leb(B5), import(N - 1, B6, Funcs)
    end.

limits(<<Flag, B/binary>>) ->
    {_, B1} = leb(B),
    case Flag band 1 of
        1 -> {_, B2} = leb(B1), B2;
        0 -> B1
    end.

bodies(B) -> {N, B1} = leb(B), body(N, B1, []).

body(0, _, Acc) -> lists:reverse(Acc);
body(N, B, Acc) ->
    {L, B1} = leb(B),
    <<_:L/binary, Rest/binary>> = B1,
    body(N - 1, Rest, [L | Acc]).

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
