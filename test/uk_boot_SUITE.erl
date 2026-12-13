-module(uk_boot_SUITE).
-moduledoc """
The whole machine: boot the kernel once and drive it through the public
API, as a user would. The machine has a network whose gateway is the
host's loopback, which the network cases reach without leaving the host.

A boot takes about 40 seconds on the interpreter, so this suite runs
only when `UNKERNEL_BOOT=1` is set and `priv/unkernel.wasm` is there
(`make fetch`); it skips otherwise. CI sets it.
""".

-include_lib("common_test/include/ct.hrl").

-export([all/0, suite/0, init_per_suite/1, end_per_suite/1]).
-export([exec_runs_a_program/1, exec_feeds_input/1, exec_reports_exit_and_stderr/1,
         spawn_a_shell_on_a_pty/1, guest_connects_to_a_vsock_listener/1,
         connect_reaches_a_guest_tcp_port/1, mount_shares_a_directory/1,
         read_only_mount_refuses_writes/1, console_round_trip/1,
         net_is_configured_by_dhcp/1, net_reaches_a_host_server/1,
         net_resolves_names/1, park_cycles_keep_one_process_a_task/1,
         two_machines_run_side_by_side/1, machines_share_the_kernel/1,
         jit_compiles_blocks_of_its_own_machine/1, prewarm_lifetime/1,
         interpreted_boot_reports_its_tier/1,
         a_native_guest_memory_boots_and_runs/1,
         an_unknown_kind_of_memory_is_refused/1]).

suite() -> [{timetrap, {minutes, 30}}].

all() ->
    [exec_runs_a_program, exec_feeds_input, exec_reports_exit_and_stderr,
     spawn_a_shell_on_a_pty, guest_connects_to_a_vsock_listener,
     connect_reaches_a_guest_tcp_port, mount_shares_a_directory,
     read_only_mount_refuses_writes, console_round_trip,
     net_is_configured_by_dhcp, net_reaches_a_host_server, net_resolves_names,
     park_cycles_keep_one_process_a_task, two_machines_run_side_by_side,
     machines_share_the_kernel, jit_compiles_blocks_of_its_own_machine,
     prewarm_lifetime, interpreted_boot_reports_its_tier,
     a_native_guest_memory_boots_and_runs, an_unknown_kind_of_memory_is_refused].

init_per_suite(Config) ->
    Kernel = filename:join(code:priv_dir(unkernel_beam), "unkernel.wasm"),
    case {os:getenv("UNKERNEL_BOOT"), filelib:is_regular(Kernel)} of
        {"1", true} ->
            Log = filename:join(?config(priv_dir, Config), "console.log"),
            Writer = spawn(fun() -> {ok, F} = file:open(Log, [write, raw, binary]),
                                    console_log(F) end),
            T0 = erlang:monotonic_time(microsecond),
            {ok, Vm} = unkernel_beam:boot(#{output => Writer,
                                            net => #{host_loopback => true}}),
            BootUs = erlang:monotonic_time(microsecond) - T0,
            unlink(Vm),
            ct:pal("console: ~s", [Log]),
            %% The first program waits for the base system to boot.
            Wait = #{timeout => timer:minutes(20)},
            {ok, #{exit_code := 0}} = unkernel_beam:exec(Vm, "true", [], Wait),
            TotalUs = erlang:monotonic_time(microsecond) - T0,
            ct:pal("boot/1 returned in ~.2f s; first command completed in ~.2f s total",
                   [BootUs / 1.0e6, TotalUs / 1.0e6]),
            [{vm, Vm} | Config];
        {"1", false} ->
            {fail, "UNKERNEL_BOOT=1 but no priv/unkernel.wasm: run make fetch"};
        _ ->
            {skip, "set UNKERNEL_BOOT=1 to boot the kernel (about 40 seconds)"}
    end.

end_per_suite(Config) ->
    unkernel_beam:stop(?config(vm, Config)).

console_log(F) ->
    receive {unkernel_output, _, B} -> ok = file:write(F, B), console_log(F) end.

%%% --------------------------------------------------------------- cases ---

exec_runs_a_program(Config) ->
    {ok, #{stdout := <<"Linux", _/binary>>, exit_code := 0}} =
        unkernel_beam:exec(vm(Config), "uname", ["-s"]).

exec_feeds_input(Config) ->
    {ok, #{stdout := <<"2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824  -\n">>}} =
        unkernel_beam:exec(vm(Config), "sha256sum", [], #{input => <<"hello">>}).

exec_reports_exit_and_stderr(Config) ->
    {ok, #{stdout := <<"out\n">>, stderr := <<"err\n">>, exit_code := 7}} =
        unkernel_beam:exec(vm(Config), "sh", ["-c", "echo out; echo err >&2; exit 7"]).

spawn_a_shell_on_a_pty(Config) ->
    {ok, Sh} = unkernel_beam:spawn(vm(Config)),
    ok = uk_tty:write(Sh, <<"echo pty-$((6*7)); exit 3\n">>),
    {{exit, 3}, Out} = pty_output(Sh, <<>>),
    {match, _} = re:run(Out, <<"pty-42\r\n">>).

guest_connects_to_a_vsock_listener(Config) ->
    Vm = vm(Config),
    {ok, L} = unkernel_beam:vsock_listen(Vm, 5000),
    Self = self(),
    spawn_link(fun() ->
        Self ! {ran, unkernel_beam:exec(Vm, "sh", ["-c", "echo hello | kwbox vsock connect 5000"])}
    end),
    C = receive {vsock_connection, L, Conn} -> Conn after 120000 -> ct:fail(no_connection) end,
    <<"hello\n">> = read_all(C, <<>>),
    ok = uk_vsock:close(C),
    {ok, #{exit_code := 0}} = receive {ran, R} -> R after 120000 -> ct:fail(no_exit) end.

connect_reaches_a_guest_tcp_port(Config) ->
    Vm = vm(Config),
    {ok, Srv} = unkernel_beam:spawn(Vm, "sh", ["-c", "echo hello-tcp | nc -l -p 8000"],
                                    #{pty => false}),
    C = connect_retry(Vm, 30),
    ok = uk_vsock:send(C, <<"from-erlang\n">>),
    <<"hello-tcp\n">> = receive {vsock, C, D} -> D after 60000 -> ct:fail(no_data) end,
    ok = uk_vsock:close(C),
    {{exit, 0}, <<"from-erlang\n">>} = pipe_output(Srv, <<>>).

net_is_configured_by_dhcp(Config) ->
    {ok, #{stdout := Out, exit_code := 0}} =
        unkernel_beam:exec(vm(Config), "sh", ["-c", "ip -4 addr show eth0; ip route; cat /etc/resolv.conf"]),
    [{match, _} = re:run(Out, P) || P <- [<<"inet 10\\.0\\.2\\.15/24">>,
                                         <<"default via 10\\.0\\.2\\.2">>,
                                         <<"nameserver 10\\.0\\.2\\.3">>]].

%% The gateway is the host's loopback: a server the test runs there answers
%% wget in the guest, with 128 KiB, more than the guest's first window.
net_reaches_a_host_server(Config) ->
    {ok, L} = gen_tcp:listen(0, [binary, {active, false}, {ip, loopback}]),
    {ok, Port} = inet:port(L),
    Body = binary:copy(<<"0123456789abcdef">>, 8192),
    Server = spawn_link(fun() ->
        {ok, S} = gen_tcp:accept(L),
        {ok, _Request} = gen_tcp:recv(S, 0, 60000),
        ok = gen_tcp:send(S, [<<"HTTP/1.0 200 OK\r\nContent-Length: ">>,
                              integer_to_list(byte_size(Body)), <<"\r\n\r\n">>, Body]),
        ok = gen_tcp:close(S)
    end),
    Url = "http://10.0.2.2:" ++ integer_to_list(Port) ++ "/",
    {ok, #{stdout := Sum, exit_code := 0}} =
        unkernel_beam:exec(vm(Config), "sh", ["-c", "wget -q -O /tmp/body " ++ Url ++
                                                    " && md5sum /tmp/body"]),
    Want = binary:encode_hex(erlang:md5(Body), lowercase),
    {match, _} = re:run(Sum, Want),
    unlink(Server).

%% Names resolve through the host's resolver.
net_resolves_names(Config) ->
    {ok, #{stdout := Out, exit_code := 0}} =
        unkernel_beam:exec(vm(Config), "nslookup", ["localhost"]),
    {match, _} = re:run(Out, <<"127\\.0\\.0\\.1">>).

mount_shares_a_directory(Config) ->
    Vm = vm(Config),
    Dir = share_dir(Config, "share"),
    ok = file:write_file(filename:join(Dir, "from-host.txt"), <<"hello from the host\n">>),
    {Us, ok} = timer:tc(fun() -> unkernel_beam:mount(Vm, "/mnt/host", Dir) end),
    ct:pal("mount took ~b ms", [Us div 1000]),
    {ok, #{stdout := <<"hello from the host\n">>}} =
        unkernel_beam:exec(Vm, "cat", ["/mnt/host/from-host.txt"]),
    {ok, #{exit_code := 0}} =
        unkernel_beam:exec(Vm, "sh", ["-c", "echo from-guest > /mnt/host/from-guest.txt"]),
    {ok, <<"from-guest\n">>} = file:read_file(filename:join(Dir, "from-guest.txt")),
    {ok, #{stdout := <<"from-guest.txt\nfrom-host.txt\n">>}} =
        unkernel_beam:exec(Vm, "ls", ["/mnt/host"]),
    ok = unkernel_beam:unmount(Vm, "/mnt/host"),
    {ok, #{stdout := <<>>}} = unkernel_beam:exec(Vm, "ls", ["/mnt/host"]).

read_only_mount_refuses_writes(Config) ->
    Vm = vm(Config),
    Dir = share_dir(Config, "ro"),
    ok = file:write_file(filename:join(Dir, "keep.txt"), <<"keep\n">>),
    ok = unkernel_beam:mount(Vm, "/mnt/ro", Dir, #{read_only => true}),
    {ok, #{stdout := <<"keep\n">>}} = unkernel_beam:exec(Vm, "cat", ["/mnt/ro/keep.txt"]),
    {ok, #{exit_code := Code}} =
        unkernel_beam:exec(Vm, "sh", ["-c", "echo no > /mnt/ro/new.txt"]),
    true = Code =/= 0,
    {ok, ["keep.txt"]} = file:list_dir(Dir),
    ok = unkernel_beam:unmount(Vm, "/mnt/ro").

console_round_trip(Config) ->
    Vm = vm(Config),
    ok = unkernel_beam:subscribe(Vm),
    ok = unkernel_beam:write(Vm, <<"echo console-$((40+2))\n">>),
    ok = wait_for(<<"console-42\r\n">>, <<>>),
    ok = unkernel_beam:unsubscribe(Vm).

%% A park cycle resumes every task on a fresh stack: each one's old
%% process must go, or every cycle leaves the machine's tasks behind.
park_cycles_keep_one_process_a_task(Config) ->
    Vm = vm(Config),
    #{tasks := Before} = uk_vm:info(Vm),
    Cycle = "echo 1 > /proc/kwpark; sleep 1; cat /proc/kwpark",
    [begin
         {ok, #{stdout := Out, exit_code := 0}} =
             unkernel_beam:exec(Vm, "sh", ["-c", Cycle], #{user => 0}),
         {match, _} = re:run(Out, <<"result 0 ">>)
     end || _ <- [1, 2, 3]],
    #{tasks := After} = uk_vm:info(Vm),
    ct:log("tasks before ~b, after three cycles ~b", [Before, After]),
    true = After =< Before + 3,
    {ok, #{exit_code := 0}} = unkernel_beam:exec(Vm, "true", []).

%% A second machine boots beside the first and is a machine of its own: its
%% own files and its own console, both run at once, and killing it leaves
%% the first running and takes its instance away.
two_machines_run_side_by_side(Config) ->
    Vm = vm(Config),
    Port = free_port(),
    {ok, Vm2} = unkernel_beam:boot(#{console => {tcp, Port}}),
    Wait = #{timeout => timer:minutes(20)},
    {ok, #{exit_code := 0}} =
        unkernel_beam:exec(Vm2, "sh", ["-c", "echo two > /tmp/which"], Wait),
    {ok, #{exit_code := 0}} = unkernel_beam:exec(Vm, "sh", ["-c", "echo one > /tmp/which"]),
    {ok, #{stdout := <<"two\n">>}} = unkernel_beam:exec(Vm2, "cat", ["/tmp/which"]),
    {ok, #{stdout := <<"one\n">>}} = unkernel_beam:exec(Vm, "cat", ["/tmp/which"]),
    Self = self(),
    _ = [spawn_link(fun() ->
                            Self ! {done, V, unkernel_beam:exec(V, "sh", ["-c", "seq 3000 | tail -n 1"])}
                    end) || V <- [Vm, Vm2]],
    _ = [receive {done, V, {ok, #{stdout := <<"3000\n">>}}} -> ok
         after 300000 -> ct:fail({no_answer, V})
         end || V <- [Vm, Vm2]],
    {ok, S} = gen_tcp:connect({127, 0, 0, 1}, Port, [binary, {active, false}]),
    ok = gen_tcp:send(S, <<"echo console-$((40+3))\n">>),
    ok = recv_until(S, <<"console-43\r\n">>, <<>>),
    ok = gen_tcp:close(S),
    unlink(Vm2),
    exit(Vm2, kill),
    ok = forgotten(Vm2, 50),
    {ok, #{stdout := <<"one\n">>}} = unkernel_beam:exec(Vm, "cat", ["/tmp/which"]).

%% Four machines booted at once beside the suite's share the kernel's code
%% with it: each adds little to the node's persistent terms. A copy of the
%% code each, about 200 MB, filled the area they are kept in and aborted the
%% node at its fifth machine.
machines_share_the_kernel(Config) ->
    Vm = vm(Config),
    Before = persistent_bytes(),
    Self = self(),
    _ = [spawn_link(fun() ->
                            {ok, V} = unkernel_beam:boot(#{}),
                            unlink(V),
                            Self ! {booted, V, unkernel_beam:exec(V, "true", [],
                                                                  #{timeout => timer:minutes(20)})}
                    end) || _ <- lists:seq(1, 4)],
    Vms = [receive {booted, V, {ok, #{exit_code := 0}}} -> V
           after timer:minutes(25) -> ct:fail(no_boot)
           end || _ <- lists:seq(1, 4)],
    try
        Grown = persistent_bytes() - Before,
        ct:log("persistent terms: ~b MiB more for four machines", [Grown bsr 20]),
        true = Grown < 4 * (16 bsl 20),
        _ = [{ok, #{stdout := <<"Linux\n">>}} = unkernel_beam:exec(V, "uname", ["-s"])
             || V <- [Vm | Vms]]
    after
        _ = [unkernel_beam:stop(V) || V <- Vms]
    end.

%% A machine with the JIT on, beside one without: its programs run as
%% they do without it, it compiles blocks of its own, and the other
%% machine's JIT stays off.
jit_compiles_blocks_of_its_own_machine(Config) ->
    case uk_backend:default() of
        wasmtime ->
            process_flag(trap_exit, true),
            {error, {jit, unsupported_on_wasmtime}} = unkernel_beam:boot(#{jit => true}),
            ok;
        nif ->
            process_flag(trap_exit, true),
            {error, {jit, unsupported_on_nif}} = unkernel_beam:boot(#{jit => true}),
            ok;
        wasm ->
            Vm = vm(Config),
            {ok, Jit} = unkernel_beam:boot(#{jit => true}),
            try
                Cmd = "head -c 65536 /dev/zero | sha256sum",
                {ok, #{stdout := Out, exit_code := 0}} =
                    unkernel_beam:exec(Jit, "sh", ["-c", Cmd], #{timeout => timer:minutes(20)}),
                {ok, #{stdout := Out}} = unkernel_beam:exec(Vm, "sh", ["-c", Cmd]),
                {ok, #{stdout := Out}} = unkernel_beam:exec(Jit, "sh", ["-c", Cmd]),
                #{compiled := Compiled, freed := Freed, live := Live, failed := 0} =
                    Stats = uk_jit:stats(Jit),
                true = Freed > 0,
                Live = length([Id || {{uk_jit, V, Id}, _} <- persistent_term:get(), V =:= Jit]),
                ct:log("JIT: ~p", [Stats]),
                true = Compiled > 0,
                0 = map_size(uk_jit:stats(Vm))
            after
                unkernel_beam:stop(Jit)
            end
    end.

prewarm_lifetime(Config) ->
    Backend = uk_backend:default(),
    {ok, Holder} = unkernel_beam:prewarm(linux),
    1 = uk_backend:claims(Backend, Holder),
    ok = unkernel_beam:release_kernel(Holder),
    false = is_process_alive(Holder),
    Parent = self(),
    _ = spawn_link(fun() ->
                           {ok, H} = unkernel_beam:prewarm(linux),
                           Parent ! {holder, H}
                   end),
    receive
        {holder, H} ->
            Ref = monitor(process, H),
            receive {'DOWN', Ref, process, H, _} -> ok end
    end,
    {ok, #{exit_code := 0}} = unkernel_beam:exec(vm(Config), "true", []).

%% A machine whose memory erlang_wasm's memory library holds boots beside the
%% suite's ordinary one, says so on its console, runs programs that read and
%% write files, and leaves the first machine as it was. The kernel's unit for
%% that kind is loaded by `prewarm/2` when `make native-unit` has built it;
%% without it the machine runs interpreted and is as right, only slower.
a_native_guest_memory_boots_and_runs(Config) ->
    case native_unit() of
        no_library ->
            {skip, "erlang_wasm's memory library is not built"};
        no_unit ->
            {skip, "no unit for a native memory: run make native-unit"};
        ok ->
            {ok, Holder} = unkernel_beam:prewarm(linux, native),
            {ok, Vm} = unkernel_beam:boot(#{backend => wasm, memory => native, output => self()}),
            try
                receive
                    {unkernel_output, Vm, Banner} ->
                        {_, _} = binary:match(Banner, <<"in a native memory">>)
                after 5000 -> ct:fail(no_banner)
                end,
                Wait = #{timeout => timer:minutes(20)},
                {ok, #{exit_code := 0, stdout := <<"3000\n">>}} =
                    unkernel_beam:exec(Vm, "sh", ["-c", "seq 3000 | tail -n 1"], Wait),
                {ok, #{exit_code := 0}} =
                    unkernel_beam:exec(Vm, "sh", ["-c", "seq 20000 > /tmp/n && "
                                                        "sha256sum /tmp/n > /tmp/sum"]),
                {ok, #{stdout := Sum}} = unkernel_beam:exec(Vm, "cat", ["/tmp/sum"]),
                {ok, #{exit_code := 0}} =
                    unkernel_beam:exec(vm(Config), "sh", ["-c", "seq 20000 > /tmp/n && "
                                                                "sha256sum /tmp/n > /tmp/sum"]),
                {ok, #{stdout := Sum}} = unkernel_beam:exec(vm(Config), "cat", ["/tmp/sum"])
            after
                unkernel_beam:stop(Vm),
                unkernel_beam:release_kernel(Holder)
            end
    end.

an_unknown_kind_of_memory_is_refused(_) ->
    process_flag(trap_exit, true),
    {error, {memory, floppy}} = unkernel_beam:boot(#{memory => floppy}),
    %% Where erlang_wasm's memory library is not built, or a node is told so.
    Available = wasm_mem_nif:available(),
    try
        persistent_term:put({wasm_mem_nif, available}, false),
        {error, {memory, native, unavailable}} =
            unkernel_beam:boot(#{backend => wasm, memory => native})
    after
        persistent_term:put({wasm_mem_nif, available}, Available)
    end,
    {error, {memory, floppy}} = unkernel_beam:prewarm(linux, floppy),
    {error, {kernel, plan9}} = unkernel_beam:prewarm(plan9, native).

interpreted_boot_reports_its_tier(_) ->
    Want = case uk_backend:default() of
               wasm -> <<"erlang_wasm, interpreted">>;
               wasmtime -> <<"erlang_wasmtime, cranelift">>;
               nif -> <<"wasm2nif, native C">>
           end,
    {ok, Vm} = unkernel_beam:boot(#{compile => false, output => self()}),
    try
        receive
            {unkernel_output, Vm, Banner} ->
                {_, _} = binary:match(Banner, Want)
        after 5000 -> ct:fail(no_banner)
        end
    after
        ok = unkernel_beam:stop(Vm)
    end.

%%% ------------------------------------------------------------- helpers ---

vm(Config) -> ?config(vm, Config).

share_dir(Config, Name) ->
    Dir = filename:join(?config(priv_dir, Config), Name),
    ok = filelib:ensure_dir(filename:join(Dir, "x")),
    Dir.

pty_output(S, Acc) ->
    receive
        {unkernel_tty, S, {output, B}} -> pty_output(S, <<Acc/binary, B/binary>>);
        {unkernel_tty, S, End} -> {End, Acc}
    after 120000 -> ct:fail({timeout, Acc})
    end.

pipe_output(S, Acc) ->
    receive
        {unkernel_tty, S, {stdout, B}} -> pipe_output(S, <<Acc/binary, B/binary>>);
        {unkernel_tty, S, {stderr, _}} -> pipe_output(S, Acc);
        {unkernel_tty, S, End} -> {End, Acc}
    after 120000 -> ct:fail({timeout, Acc})
    end.

read_all(C, Acc) ->
    receive
        {vsock, C, D} -> read_all(C, <<Acc/binary, D/binary>>);
        {vsock_closed, C} -> Acc
    after 120000 -> ct:fail({timeout, Acc})
    end.

connect_retry(Vm, 0) -> ct:fail({no_tcp, unkernel_beam:connect(Vm, 8000)});
connect_retry(Vm, N) ->
    case unkernel_beam:connect(Vm, 8000) of
        {ok, C} -> C;
        {error, econnrefused} -> timer:sleep(2000), connect_retry(Vm, N - 1)
    end.

persistent_bytes() -> maps:get(memory, persistent_term:info()).

forgotten(Vm, 0) -> ct:fail({kept, Vm});
forgotten(Vm, N) ->
    case persistent_term:get({uk_vm, Vm}, undefined) of
        undefined -> ok;
        _ -> timer:sleep(100), forgotten(Vm, N - 1)
    end.

free_port() ->
    {ok, L} = gen_tcp:listen(0, [{ip, loopback}]),
    {ok, Port} = inet:port(L),
    ok = gen_tcp:close(L),
    Port.

recv_until(S, Needle, Acc) ->
    case gen_tcp:recv(S, 0, 120000) of
        {ok, B} ->
            All = <<Acc/binary, B/binary>>,
            case binary:match(All, Needle) of
                nomatch -> recv_until(S, Needle, All);
                _ -> ok
            end;
        {error, Why} ->
            ct:fail({console, Why, Acc})
    end.

wait_for(Needle, Acc) ->
    receive
        {unkernel_output, _, B} ->
            All = <<Acc/binary, B/binary>>,
            case binary:match(All, Needle) of
                nomatch -> wait_for(Needle, All);
                _ -> ok
            end
    after 120000 -> ct:fail({timeout, Acc})
    end.

%% Whether a machine on a native memory can run compiled here. Interpreted it
%% is as right and takes the better part of an hour to boot.
native_unit() ->
    Unit = wasm_unit_file:name(uk_kernel:path(linux), native),
    case {wasm_mem_nif:available(), filelib:is_regular(Unit)} of
        {false, _} -> no_library;
        {true, false} -> no_unit;
        {true, true} -> ok
    end.
