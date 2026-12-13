-module(uk_vsock_keep_SUITE).
-moduledoc """
Which vsock connections a restored kernel keeps. After a restore the kernel
asks `wasm_driver_vsock_keep` about each connection it holds, once, on a
thread of its own; a connection the host opened just before must be kept,
or the kernel resets it under the host's first command. Each case plays the
guest through `uk_host`'s own imports, with each import called from an
Erlang process of its own as a kernel task's would be, and needs no kernel.
""".

-include_lib("common_test/include/ct.hrl").

-export([all/0, init_per_testcase/2, end_per_testcase/2]).
-export([read_memory/3]).
-export([a_connection_answered_after_the_restore_is_kept/1,
         a_connection_the_guest_opened_after_the_restore_is_kept/1,
         connecting_unknown_and_ended_connections_are_not_kept/1,
         restored_shares_are_kept/1,
         setup_packets_are_handled_before_the_send_returns/1,
         a_machine_booted_afresh_sends_every_packet_on/1]).

-define(OP_REQUEST, 1).
-define(OP_RESPONSE, 2).
-define(OP_RST, 3).
-define(OP_SHUTDOWN, 4).
-define(OP_RW, 5).
-define(OP_CREDIT_UPDATE, 6).
-define(KWTTY, 1022).

all() ->
    [a_connection_answered_after_the_restore_is_kept,
     a_connection_the_guest_opened_after_the_restore_is_kept,
     connecting_unknown_and_ended_connections_are_not_kept,
     restored_shares_are_kept,
     setup_packets_are_handled_before_the_send_returns,
     a_machine_booted_afresh_sends_every_packet_on].

init_per_testcase(_Case, Config) ->
    [{machine, make_ref()} | Config].

end_per_testcase(_Case, Config) ->
    _ = persistent_term:erase({uk_vm, ?config(machine, Config)}),
    ok.

%%% --------------------------------------------------------------- cases ---

%% The race the FreeBSD restores hit: the host's first command connects,
%% the guest accepts and answers in one task, and the kernel's sweep asks
%% about that connection from another.
a_connection_answered_after_the_restore_is_kept(Config) ->
    V = start(),
    machine(Config, V, #{restored => true}),
    Caller = async(fun() -> uk_vsock:connect(V, ?KWTTY, #{}) end),
    #{op := ?OP_REQUEST, src_port := L, dst_port := ?KWTTY} = next(),
    ok = as_task(Config, fun() -> send(?KWTTY, L, ?OP_RESPONSE, <<>>) end),
    1 = as_task(Config, fun() -> keep(?KWTTY, L) end),
    {ok, _Conn} = await(Caller).

%% The guest connects to a host listener after the restore: kept, as soon
%% as its REQUEST is sent. With no listener the host refuses it, and does
%% not keep it.
a_connection_the_guest_opened_after_the_restore_is_kept(Config) ->
    V = start(),
    machine(Config, V, #{restored => true}),
    {ok, _Listener} = uk_vsock:listen(V, 5000),
    ok = as_task(Config, fun() -> send(1234, 5000, ?OP_REQUEST, <<>>) end),
    1 = as_task(Config, fun() -> keep(1234, 5000) end),
    #{op := ?OP_RESPONSE, dst_port := 1234} = next(),
    ok = as_task(Config, fun() -> send(1235, 5001, ?OP_REQUEST, <<>>) end),
    0 = as_task(Config, fun() -> keep(1235, 5001) end),
    #{op := ?OP_RST, dst_port := 1235} = next().

%% A connection the guest has not answered yet, a pair the host never saw
%% (a connection of the old host's), and a connection that has ended are
%% not this host's to keep.
connecting_unknown_and_ended_connections_are_not_kept(Config) ->
    V = start(),
    machine(Config, V, #{restored => true}),
    Caller = async(fun() -> uk_vsock:connect(V, ?KWTTY, #{}) end),
    #{op := ?OP_REQUEST, src_port := L} = next(),
    0 = as_task(Config, fun() -> keep(?KWTTY, L) end),
    0 = as_task(Config, fun() -> keep(?KWTTY, L + 1) end),
    ok = as_task(Config, fun() -> send(?KWTTY, L, ?OP_RESPONSE, <<>>) end),
    {ok, Conn} = await(Caller),
    ok = uk_vsock:close(Conn),
    #{op := ?OP_SHUTDOWN, flags := 3} = next(),
    %% The guest's RST is an ordinary cast: asked from the task that sent it.
    0 = as_task(Config, fun() -> send(?KWTTY, L, ?OP_RST, <<>>), keep(?KWTTY, L) end).

%% The shares' sessions a restore serves again stay, as before, whether or
%% not the host's end holds their connection yet.
restored_shares_are_kept(Config) ->
    V = start(),
    machine(Config, V, #{restored => true, vsock_keep => [{564, 49999}]}),
    1 = as_task(Config, fun() -> keep(49999, 564) end),
    {ok, _} = uk_vsock:adopt(V, #{local_port => 565, peer_port => 50000, rx_cnt => 0,
                                  fwd_cnt => 0, sent_fwd => 0, peer_buf => 4096,
                                  peer_fwd => 0, tx_cnt => 0}, self()),
    1 = as_task(Config, fun() -> keep(50000, 565) end).

%% What makes the answer certain whichever process asks: on a restored
%% machine a REQUEST or a RESPONSE reaches the host's end as a call, which
%% returns once it is handled; data and the rest stay casts.
setup_packets_are_handled_before_the_send_returns(Config) ->
    machine(Config, recorder(), #{restored => true}),
    [call, call, cast, cast, cast, cast] =
        [as_task(Config, fun() -> send(?KWTTY, 49152, Op, <<"x">>), recorded() end)
         || Op <- [?OP_REQUEST, ?OP_RESPONSE, ?OP_RW, ?OP_SHUTDOWN, ?OP_RST,
                   ?OP_CREDIT_UPDATE]].

%% A machine that was not restored is never asked, and its packets all go
%% as before.
a_machine_booted_afresh_sends_every_packet_on(Config) ->
    machine(Config, recorder(), #{restored => false}),
    [cast, cast, cast] =
        [as_task(Config, fun() -> send(?KWTTY, 49152, Op, <<>>), recorded() end)
         || Op <- [?OP_REQUEST, ?OP_RESPONSE, ?OP_RW]].

%%% ------------------------------------------------------------- helpers ---

start() ->
    Self = self(),
    {ok, V} = uk_vsock:start_link(fun(P) -> Self ! {to_guest, decode(P)} end),
    V.

%% The machine's context, as `uk_vm' publishes it for its tasks.
machine(Config, Vsock, Ctx) ->
    persistent_term:put({uk_vm, ?config(machine, Config)},
                        maps:merge(#{vsock => Vsock, vsock_keep => []}, Ctx)).

%% Run Fun in a process of its own that looks like one of the machine's
%% tasks to `uk_host': its machine, and this module as the backend that
%% reads guest memory.
as_task(Config, Fun) ->
    Machine = ?config(machine, Config),
    Parent = self(),
    await(async(fun() ->
                        put(uk_vm, Machine),
                        put(uk_backend, ?MODULE),
                        put(uk_parent, Parent),
                        Fun()
                end)).

%% The guest sends a packet: its header at address 0, its payload at 64.
send(Src, Dst, Op, Payload) ->
    Hdr = <<3:64/little, 2:64/little, Src:32/little, Dst:32/little,
            (byte_size(Payload)):32/little, 1:16/little, Op:16/little,
            0:32/little, 4096:32/little, 0:32/little>>,
    {ok, [0]} = (import(<<"wasm_driver_vsock_send">>))(#{0 => Hdr, 64 => Payload},
                                                        [0, 64, byte_size(Payload)]),
    ok.

keep(GuestPort, HostPort) ->
    {ok, [Answer]} = (import(<<"wasm_driver_vsock_keep">>))(#{}, [GuestPort, HostPort]),
    Answer.

import(Name) ->
    maps:get({<<"unkernel">>, Name},
             uk_host:imports([{<<"unkernel">>, Name, 1}], #{args => []})).

-doc false.
read_memory(Mem, Addr, Len) -> {ok, binary:part(maps:get(Addr, Mem), 0, Len)}.

%% Stands in for the host's end of vsock: says whether each packet came as
%% a call or a cast, to the process the packet was sent from.
recorder() ->
    spawn_link(fun Loop() ->
                       receive
                           %% Told before the reply, so it is there when
                           %% the call returns.
                           {'$gen_call', From, {from_guest, _}} ->
                               element(1, From) ! {recorded, call},
                               gen_server:reply(From, ok);
                           {'$gen_cast', {from_guest, _}} ->
                               ok
                       end,
                       Loop()
               end).

%% A cast leaves no trace in the sender: nothing came back means a cast.
recorded() ->
    receive {recorded, How} -> How after 0 -> cast end.

async(Fun) ->
    spawn_monitor(fun() -> exit({done, Fun()}) end).

await({_Pid, Ref}) ->
    receive {'DOWN', Ref, process, _, {done, R}} -> R;
            {'DOWN', Ref, process, _, Why} -> error(Why)
    after 5000 -> error(timeout)
    end.

next() ->
    receive {to_guest, P} -> P after 1000 -> error(no_packet) end.

decode(<<_:64, _:64, Src:32/little, Dst:32/little, _Len:32/little, _T:16/little,
         Op:16/little, Flags:32/little, _BufAlloc:32/little, _FwdCnt:32/little,
         _Payload/binary>>) ->
    #{src_port => Src, dst_port => Dst, op => Op, flags => Flags}.
