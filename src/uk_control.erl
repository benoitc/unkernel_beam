-module(uk_control).
-moduledoc """
Local machine management over a Unix-domain stream socket. Each connection
carries one newline-terminated JSON request and response. See the embedded
Linux worker guide for the wire format.
""".
-behaviour(gen_server).

-include_lib("kernel/include/file.hrl").
-export([start_link/1, stop/1]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2, terminate/2]).

-record(st, {path, inode, listener, acceptor, clients = #{}, machines = #{}}).

-doc "Start a controller in an existing private directory owned by the operator.".
-spec start_link(file:filename()) -> {ok, pid()} | {error, term()}.
start_link(Path) -> gen_server:start_link(?MODULE, filename:absname(Path), []).

-doc "Close the socket and stop the machines owned by this controller.".
-spec stop(pid()) -> ok.
stop(Server) -> gen_server:stop(Server).

init(Path) ->
    process_flag(trap_exit, true),
    case file:read_link_info(filename:dirname(Path)) of
        {ok, #file_info{type = directory, mode = Mode}} when Mode band 8#077 =:= 0 ->
            listen(Path);
        {ok, _} -> {stop, private_directory_required};
        {error, Why} -> {stop, Why}
    end.

listen(Path) ->
    Opts = [binary, {active, false}, {ifaddr, {local, Path}}, {packet, line},
            {packet_size, 65536}, {send_timeout, 5000}, {send_timeout_close, true}],
    case gen_tcp:listen(0, Opts) of
        {ok, Listen} ->
            {ok, #file_info{inode = Inode}} = file:read_link_info(Path),
            {ok, #st{path = Path, inode = Inode, listener = Listen,
                     acceptor = acceptor(Listen)}};
        {error, Why} -> {stop, Why}
    end.

%% Each acceptor takes ownership of one connection. Arm the next acceptor
%% before running the request so another client can stop a busy guest.
acceptor(Listen) ->
    Server = self(),
    spawn_link(fun() ->
        case gen_tcp:accept(Listen) of
            {ok, Socket} ->
                Server ! {accepted, self()},
                try serve(Server, Socket) after gen_tcp:close(Socket) end;
            {error, Why} -> exit({accept, Why})
        end
    end).

handle_info({accepted, Pid}, St = #st{acceptor = Pid, listener = L, clients = Cs}) ->
    {noreply, St#st{acceptor = acceptor(L), clients = Cs#{Pid => true}}};
handle_info({'EXIT', Pid, Why}, St = #st{acceptor = Pid}) ->
    {stop, Why, St};
handle_info({'EXIT', Pid, _}, St = #st{clients = Cs}) when is_map_key(Pid, Cs) ->
    {noreply, St#st{clients = maps:remove(Pid, Cs)}};
handle_info({'EXIT', Pid, _}, St = #st{machines = Ms}) ->
    {noreply, St#st{machines = maps:filter(fun(_, Vm) -> Vm =/= Pid end, Ms)}};
handle_info(_, St) -> {noreply, St}.

handle_call(list, _, St = #st{machines = Ms}) ->
    {reply, #{machines => lists:sort(maps:keys(Ms))}, St};
handle_call({boot, Id, Opts}, _, St = #st{machines = Ms}) ->
    case maps:is_key(Id, Ms) of
        true -> {reply, failure(already_exists), St};
        false ->
            case unkernel_beam:boot(Opts) of
                {ok, Vm} -> {reply, #{id => Id}, St#st{machines = Ms#{Id => Vm}}};
                {error, _} -> {reply, failure(boot_failed), St}
            end
    end;
handle_call({lookup, Id}, _, St = #st{machines = Ms}) ->
    {reply, maps:find(Id, Ms), St};
handle_call({stop, Id}, _, St = #st{machines = Ms}) ->
    case maps:take(Id, Ms) of
        {Vm, Rest} ->
            ok = unkernel_beam:stop(Vm),
            {reply, #{id => Id}, St#st{machines = Rest}};
        error -> {reply, failure(not_found), St}
    end.

handle_cast(_, St) -> {noreply, St}.

terminate(_, #st{listener = L, path = Path, inode = Inode, acceptor = A,
                 clients = Cs, machines = Ms}) ->
    case file:read_link_info(Path) of
        {ok, #file_info{inode = Inode, type = other}} -> file:delete(Path);
        _ -> ok
    end,
    gen_tcp:close(L),
    exit(A, shutdown),
    maps:foreach(fun(P, _) -> exit(P, shutdown) end, Cs),
    maps:foreach(fun(_, Vm) -> unkernel_beam:stop(Vm) end, Ms).

serve(Server, Socket) ->
    case gen_tcp:recv(Socket, 0, 10000) of
        {ok, Line} ->
            Reply = try json:decode(Line) of
                        Request -> request(Server, Request)
                    catch error:_ -> failure(invalid_json)
                    end,
            gen_tcp:send(Socket, [json:encode(Reply), $\n]);
        {error, _} -> ok
    end.

request(Server, #{<<"op">> := <<"list">>} = R) when map_size(R) =:= 1 ->
    gen_server:call(Server, list, infinity);
request(Server, #{<<"op">> := Op, <<"id">> := Id} = R)
  when is_binary(Id), byte_size(Id) > 0, byte_size(Id) =< 128 ->
    dispatch(Op, Id, maps:without([<<"op">>, <<"id">>], R), Server);
request(_, _) -> failure(invalid_request).

dispatch(<<"boot">>, Id, Fields, Server) ->
    MiB = maps:get(<<"memory_mib">>, Fields, 64),
    case map_size(maps:without([<<"memory_mib">>], Fields)) =:= 0 andalso
         is_integer(MiB) andalso MiB >= 32 andalso MiB =< 2048 of
        true -> gen_server:call(Server, {boot, Id, #{memory_mib => MiB}}, infinity);
        false -> failure(invalid_request)
    end;
dispatch(<<"stop">>, Id, Fields, Server) when map_size(Fields) =:= 0 ->
    gen_server:call(Server, {stop, Id}, infinity);
dispatch(<<"exec">>, Id, #{<<"file">> := File} = Fields, Server)
  when is_binary(File), byte_size(File) > 0 ->
    Args = maps:get(<<"args">>, Fields, []),
    Input = maps:get(<<"input">>, Fields, <<>>),
    case map_size(maps:without([<<"file">>, <<"args">>, <<"input">>], Fields)) =:= 0
         andalso is_binary(Input) andalso is_list(Args)
         andalso lists:all(fun is_binary/1, Args) of
        true ->
            case gen_server:call(Server, {lookup, Id}, infinity) of
                {ok, Vm} -> exec(Vm, File, Args, Input);
                error -> failure(not_found)
            end;
        false -> failure(invalid_request)
    end;
dispatch(_, _, _, _) -> failure(invalid_request).

exec(Vm, File, Args, Input) ->
    %% A VM stop tears down vsock even while exec is collecting output.
    %% Wake the client independently of what the guest terminal can send.
    Mon = monitor(process, Vm),
    Caller = self(),
    Worker = spawn_link(fun() -> Caller ! {self(), run(Vm, File, Args, Input)} end),
    receive
        {Worker, Reply} ->
            demonitor(Mon, [flush]),
            Reply;
        {'DOWN', Mon, process, Vm, _} ->
            unlink(Worker),
            exit(Worker, shutdown),
            failure(machine_stopped)
    end.

run(Vm, File, Args, Input) ->
    try unkernel_beam:exec(Vm, File, Args, #{input => Input, max_buffer => 1048576}) of
        {ok, #{stdout := Out, stderr := Err, exit_code := Code, signal := Signal}} ->
            #{stdout_b64 => base64:encode(Out), stderr_b64 => base64:encode(Err),
              exit_code => nullable(Code), signal => nullable(Signal)};
        {error, enobufs} -> failure(output_limit);
        {error, _} -> failure(exec_failed)
    catch exit:_ -> failure(machine_stopped)
    end.

nullable(undefined) -> null;
nullable(Value) -> Value.

failure(Reason) -> #{error => Reason}.
