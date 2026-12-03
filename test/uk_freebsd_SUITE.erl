-module(uk_freebsd_SUITE).
-moduledoc """
The FreeBSD kernel of stass/freebsd-unkernel: boot it on its minimal image
with a data disk, drive it through the public API, then boot it again on
the same disk with the network.

Each boot runs FreeBSD's rc, so this suite runs only when
`UNKERNEL_FREEBSD=1` is set and `priv/freebsd.wasm` and
`priv/freebsd-minimal.uzip` are there (`make freebsd`); it skips otherwise.
It wants the kernel's compiled unit (`make unit`): interpreted, rc takes
the better part of an hour. CI sets it.
""".

-include_lib("common_test/include/ct.hrl").

-export([all/0, suite/0, init_per_suite/1, end_per_suite/1]).
-export([boots_freebsd/1, root_is_the_image/1, no_shares/1,
         snapshot_takes_up_where_it_was/1, data_disk_keeps_changes/1,
         net_is_configured_by_dhcp/1]).

suite() -> [{timetrap, {minutes, 60}}].

all() ->
    [boots_freebsd, root_is_the_image, no_shares, snapshot_takes_up_where_it_was,
     data_disk_keeps_changes, net_is_configured_by_dhcp].

init_per_suite(Config) ->
    Priv = code:priv_dir(unkernel_beam),
    Need = [filename:join(Priv, F) || F <- ["freebsd.wasm", "freebsd-minimal.uzip"]],
    case {os:getenv("UNKERNEL_FREEBSD"), lists:all(fun filelib:is_regular/1, Need)} of
        {"1", true} ->
            Data = filename:join(?config(priv_dir, Config), "freebsd-data.img"),
            Vm = boot(Config, #{data => Data}, "freebsd-console-1.log"),
            [{data, Data}, {vm, Vm} | Config];
        {"1", false} ->
            {fail, "UNKERNEL_FREEBSD=1 but no priv/freebsd.wasm or priv/freebsd-minimal.uzip: "
                   "run make freebsd"};
        _ ->
            {skip, "set UNKERNEL_FREEBSD=1 to boot FreeBSD (minutes, with make unit)"}
    end.

end_per_suite(Config) ->
    unkernel_beam:stop(vm(Config)).

%%% --------------------------------------------------------------- cases ---

boots_freebsd(Config) ->
    Vm = ?config(vm, Config),
    {ok, #{stdout := <<"FreeBSD\n">>, exit_code := 0}} = unkernel_beam:exec(Vm, "uname", ["-s"]),
    {ok, #{stdout := Version, exit_code := 0}} = unkernel_beam:exec(Vm, "freebsd-version", []),
    {match, _} = re:run(Version, <<"^[0-9]+\\.[0-9]+-">>),
    freebsd = uk_vm:kernel(Vm).

%% The minimal image, under geom_uzip, is the read-only root; the data disk
%% holds the writable layer.
root_is_the_image(Config) ->
    {ok, #{stdout := Mounts, exit_code := 0}} =
        unkernel_beam:exec(?config(vm, Config), "mount", []),
    {match, _} = re:run(Mounts, <<"^/dev/kwblk0\\.uzip on / \\(ufs.*read-only">>, [multiline]),
    {match, _} = re:run(Mounts, <<"on /data \\(ufs">>, [multiline]).

%% FreeBSD has no 9p client over vsock yet.
no_shares(Config) ->
    {error, enotsup} = unkernel_beam:mount(vm(Config), "/mnt/host", ?config(priv_dir, Config)).

%% Saved with `stop' and restored from the file alone, which says which
%% kernel it ran: the same machine, with what it wrote on its data disk.
%% Its boot time stays the first boot's, give or take the time the
%% restored kernel takes back from the host's clock: a machine booted
%% again would date from minutes later.
snapshot_takes_up_where_it_was(Config) ->
    Vm = vm(Config),
    {ok, #{exit_code := 0}} =
        unkernel_beam:exec(Vm, "sh", ["-c", "echo before > /root/before.txt && sync"],
                           #{user => 0}),
    Booted = boottime(Vm),
    File = filename:join(?config(priv_dir, Config), "freebsd.snap"),
    {Us, ok} = timer:tc(fun() -> unkernel_beam:snapshot(Vm, File, #{stop => true}) end),
    ct:pal("saved in ~.1f s, ~b KiB", [Us / 1.0e6, filelib:file_size(File) div 1024]),
    Vm2 = boot(Config, #{restore => File}, "freebsd-console-restored.log"),
    persistent_term:put({?MODULE, vm}, Vm2),
    freebsd = uk_vm:kernel(Vm2),
    Restored = boottime(Vm2),
    ct:log("boot time ~b, after the restore ~b", [Booted, Restored]),
    true = abs(Restored - Booted) < 60,
    {ok, #{stdout := <<"before\n">>}} =
        unkernel_beam:exec(Vm2, "cat", ["/root/before.txt"], #{user => 0}).

%% A file written in one boot is there in the next, on the same data disk.
data_disk_keeps_changes(Config) ->
    {ok, #{exit_code := 0}} =
        unkernel_beam:exec(vm(Config), "sh", ["-c", "echo kept > /root/kept.txt && sync"],
                           #{user => 0}),
    ok = unkernel_beam:stop(vm(Config)),
    Vm = boot(Config, #{data => ?config(data, Config), net => #{host_loopback => true}},
              "freebsd-console-2.log"),
    persistent_term:put({?MODULE, vm}, Vm),
    {ok, #{stdout := <<"kept\n">>, exit_code := 0}} =
        unkernel_beam:exec(Vm, "cat", ["/root/kept.txt"], #{user => 0}).

%% The second boot has the network: DHCP gave kwnet0 the guest's address and
%% the gateway.
net_is_configured_by_dhcp(_Config) ->
    Vm = persistent_term:get({?MODULE, vm}),
    try
        {ok, #{stdout := Out, exit_code := 0}} =
            unkernel_beam:exec(Vm, "sh", ["-c", "ifconfig kwnet0; netstat -rn -f inet"]),
        [{match, _} = re:run(Out, P) || P <- [<<"inet 10\\.0\\.2\\.15 ">>,
                                             <<"default +10\\.0\\.2\\.2 ">>]]
    after
        unkernel_beam:stop(Vm),
        persistent_term:erase({?MODULE, vm})
    end.

%%% ------------------------------------------------------------- helpers ---

%% `kern.boottime' in seconds: "{ sec = N, usec = M } ...".
boottime(Vm) ->
    {ok, #{stdout := Out, exit_code := 0}} = unkernel_beam:exec(Vm, "sysctl", ["-n", "kern.boottime"]),
    {match, [Sec]} = re:run(Out, <<"sec = ([0-9]+)">>, [{capture, all_but_first, binary}]),
    binary_to_integer(Sec).

%% The machine the cases run on: the first boot's, until a case starts
%% another.
vm(Config) -> persistent_term:get({?MODULE, vm}, ?config(vm, Config)).

%% A restore is given no kernel: the snapshot says which.
boot(Config, Opts, LogName) ->
    Log = filename:join(?config(priv_dir, Config), LogName),
    Writer = spawn(fun() -> {ok, F} = file:open(Log, [write, raw, binary]),
                            console_log(F) end),
    Kernel = case maps:is_key(restore, Opts) of
                 true -> #{};
                 false -> #{kernel => freebsd}
             end,
    {ok, Vm} = unkernel_beam:boot(maps:merge(Opts#{output => Writer}, Kernel)),
    unlink(Vm),
    ct:pal("console: ~s", [Log]),
    %% The first program waits for rc to start kwtty.
    {Us, {ok, #{exit_code := 0}}} =
        timer:tc(fun() -> unkernel_beam:exec(Vm, "true", [], #{timeout => timer:minutes(50)}) end),
    ct:pal("booted: the first program answered ~.1f s after boot/1", [Us / 1.0e6]),
    Vm.

console_log(F) ->
    receive {unkernel_output, _, B} -> ok = file:write(F, B), console_log(F) end.
