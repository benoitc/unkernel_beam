-module(uk_kernel).
-moduledoc """
Keep a kernel resident between machines. The holder owns erlang_wasm's
claims on the parsed module and its compiled unit. Each boot still obtains
its own claims, so releasing the holder leaves running guests independent.
""".
-behaviour(gen_server).

-export([prewarm/1, path/1, load/1, preload/1]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2]).

-define(PRELOAD_RETRY, 100).
-define(PRELOAD_WAIT, 30000).

prewarm(Os) when Os =:= linux; Os =:= freebsd ->
    gen_server:start(?MODULE, {self(), path(Os)}, [{timeout, infinity}]);
prewarm(Other) ->
    {error, {kernel, Other}}.

path(linux) -> filename:join(code:priv_dir(unkernel_beam), "unkernel.wasm");
path(freebsd) -> filename:join(code:priv_dir(unkernel_beam), "freebsd.wasm").

load(Path) ->
    maybe
        {ok, Bin} ?= file:read_file(Path),
        {ok, Handle} ?= wasm:load(Bin),
        {ok, Bin, Handle}
    end.

init({Owner, Path}) ->
    Ref = monitor(process, Owner),
    case load(Path) of
        {ok, _, _} ->
            _ = preload(Path ++ ".unit"),
            %% The holder can idle indefinitely after parsing the kernel.
            %% Release temporary loader allocations before acknowledging it.
            erlang:garbage_collect(),
            {ok, Ref};
        {error, Why} ->
            {stop, {kernel, Path, Why}}
    end.

handle_call(_, _From, Ref) -> {reply, {error, bad_request}, Ref}.
handle_cast(_, Ref) -> {noreply, Ref}.
handle_info({'DOWN', Ref, process, _, _}, Ref) -> {stop, normal, Ref};
handle_info(_, Ref) -> {noreply, Ref}.

%% A machine booting while another one loads the same unit waits for that
%% load, about 3 s, and then holds the unit too, rather than boot
%% interpreted. The tier compiling the kernel is also `loading', for much
%% longer: after 30 s the machine boots interpreted.
preload(File) ->
    preload(File, erlang:monotonic_time(millisecond) + ?PRELOAD_WAIT).

preload(File, Deadline) ->
    case wasm:preload(File) of
        {miss, loading} = Miss ->
            case erlang:monotonic_time(millisecond) < Deadline of
                true -> timer:sleep(?PRELOAD_RETRY), preload(File, Deadline);
                false -> Miss
            end;
        Unit ->
            Unit
    end.
