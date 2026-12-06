-module(uk_kernel).
-moduledoc """
Keep a kernel resident between machines. The holder owns erlang_wasm's
claims on the parsed module and its compiled unit. Each boot still obtains
its own claims, so releasing the holder leaves running guests independent.
""".
-behaviour(gen_server).

-export([prewarm/1, prewarm/2, path/1, load/1, preload/1]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2]).

-define(PRELOAD_RETRY, 100).
-define(PRELOAD_WAIT, 30000).

prewarm(Os) -> prewarm(Os, words64).

%% The unit is built for one kind of guest memory: a machine booted with
%% `memory => native' finds the kernel's code resident only if its unit was
%% the one loaded here.
prewarm(Os, Kind) when (Os =:= linux orelse Os =:= freebsd),
                       (Kind =:= words64 orelse Kind =:= native) ->
    gen_server:start(?MODULE, {self(), path(Os), Kind}, [{timeout, infinity}]);
prewarm(Os, _Kind) when Os =/= linux, Os =/= freebsd ->
    {error, {kernel, Os}};
prewarm(_Os, Kind) ->
    {error, {memory, Kind}}.

path(linux) -> filename:join(code:priv_dir(unkernel_beam), "unkernel.wasm");
path(freebsd) -> filename:join(code:priv_dir(unkernel_beam), "freebsd.wasm").

load(Path) ->
    maybe
        {ok, Bin} ?= file:read_file(Path),
        wasm:load(Bin)
    end.

init({Owner, Path, Kind}) ->
    Ref = monitor(process, Owner),
    case load(Path) of
        {ok, _} ->
            _ = preload(wasm_unit_file:name(Path, Kind)),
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
