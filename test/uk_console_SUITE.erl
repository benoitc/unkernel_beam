-module(uk_console_SUITE).
-export([all/0, a_terminal_gets_the_guests_bytes_as_they_are/1,
         a_log_survives_bytes_that_are_not_utf8/1]).

all() -> [a_terminal_gets_the_guests_bytes_as_they_are,
          a_log_survives_bytes_that_are_not_utf8].

%% A page in ISO-8859-1, then a prompt in UTF-8: neither is the console's to
%% read. The first used to end the console, the second came out as
%% `\x{21D2}'.
bytes() -> <<"caf", 16#E9, " ", 16#E2, 16#87, 16#92, "\n">>.

%% In a node of its own, since the console takes over standard output.
a_terminal_gets_the_guests_bytes_as_they_are(_) ->
    Expected = bytes(),
    Expected = node_output(stdio),
    ok.

%% A log is not a terminal: what is not UTF-8 is written as ISO-8859-1, and
%% the console lives.
a_log_survives_bytes_that_are_not_utf8(_) ->
    Out = node_output(log),
    {_, _} = binary:match(Out, <<"caf">>),
    {_, _} = binary:match(Out, <<"still here">>),
    ok.

node_output(Mode) ->
    Eval = lists:flatten(io_lib:format(
        "{ok, C} = uk_console:start_link(~p, #{vm => self()}),"
        "M = monitor(process, C),"
        "ok = uk_console:write(C, ~w),"
        "receive {'DOWN', M, _, _, Why} -> io:format(standard_error, \"console died: ~~p~~n\", [Why]), halt(1)"
        " after 200 -> ok end,"
        "~s"
        "halt(0).",
        [Mode, bytes(),
         case Mode of
             log -> "ok = uk_console:write(C, <<\"still here\\n\">>),";
             stdio -> ""
         end])),
    Port = open_port({spawn_executable, os:find_executable("erl")},
                     [{args, ["-noshell", "-pa", filename:dirname(code:which(uk_console)),
                              "-eval", Eval]},
                      binary, exit_status, stream]),
    collect(Port, <<>>).

collect(Port, Acc) ->
    receive
        {Port, {data, D}} -> collect(Port, <<Acc/binary, D/binary>>);
        {Port, {exit_status, 0}} -> Acc;
        {Port, {exit_status, N}} -> error({exit_status, N, Acc})
    after 60000 -> error({timeout, Acc})
    end.
