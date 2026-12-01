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
-export([boots_freebsd/1, root_is_the_image/1, no_snapshot_and_no_shares/1,
         data_disk_keeps_changes/1, net_is_configured_by_dhcp/1]).

suite() -> [{timetrap, {minutes, 60}}].

all() ->
    [boots_freebsd, root_is_the_image, no_snapshot_and_no_shares,
     data_disk_keeps_changes, net_is_configured_by_dhcp].

init_per_suite(Config) ->
    Priv = code:priv_dir(unkernel_beam),
    Need = [filename:join(Priv, F) || F <- ["freebsd.wasm", "freebsd-minimal.uzip"]],
    case {os:getenv("UNKERNEL_FREEBSD"), lists:all(fun filelib:is_regular/1, Need)} of
        {"1", true} ->
            Data = filename:join(?config(priv_dir, Config), "data.img"),
            Vm = boot(Config, #{data => Data}, "console-1.log"),
            [{data, Data}, {vm, Vm} | Config];
        {"1", false} ->
            {fail, "UNKERNEL_FREEBSD=1 but no priv/freebsd.wasm or priv/freebsd-minimal.uzip: "
                   "run make freebsd"};
        _ ->
            {skip, "set UNKERNEL_FREEBSD=1 to boot FreeBSD (minutes, with make unit)"}
    end.

end_per_suite(Config) ->
    unkernel_beam:stop(?config(vm, Config)).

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

%% FreeBSD has no parking yet, and no 9p client over vsock.
no_snapshot_and_no_shares(Config) ->
    Vm = ?config(vm, Config),
    File = filename:join(?config(priv_dir, Config), "no.snap"),
    {error, kernel_cannot_resume} = unkernel_beam:snapshot(Vm, File),
    {error, enotsup} = unkernel_beam:mount(Vm, "/mnt/host", ?config(priv_dir, Config)).

%% A file written in one boot is there in the next, on the same data disk.
data_disk_keeps_changes(Config) ->
    {ok, #{exit_code := 0}} =
        unkernel_beam:exec(?config(vm, Config), "sh", ["-c", "echo kept > /root/kept.txt && sync"],
                           #{user => 0}),
    ok = unkernel_beam:stop(?config(vm, Config)),
    Vm = boot(Config, #{data => ?config(data, Config), net => #{host_loopback => true}},
              "console-2.log"),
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

boot(Config, Opts, LogName) ->
    Log = filename:join(?config(priv_dir, Config), LogName),
    Writer = spawn(fun() -> {ok, F} = file:open(Log, [write, raw, binary]),
                            console_log(F) end),
    {ok, Vm} = unkernel_beam:boot(Opts#{kernel => freebsd, output => Writer}),
    unlink(Vm),
    ct:pal("console: ~s", [Log]),
    %% The first program waits for rc to start kwtty.
    {Us, {ok, #{exit_code := 0}}} =
        timer:tc(fun() -> unkernel_beam:exec(Vm, "true", [], #{timeout => timer:minutes(50)}) end),
    ct:pal("booted: the first program answered ~.1f s after boot/1", [Us / 1.0e6]),
    Vm.

console_log(F) ->
    receive {unkernel_output, _, B} -> ok = file:write(F, B), console_log(F) end.
