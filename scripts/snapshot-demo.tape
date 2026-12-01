# Records docs/assets/snapshots.gif with VHS (https://github.com/charmbracelet/vhs):
#
#     vhs scripts/snapshot-demo.tape
#
# from the repository root, after `make' and `make unit'. It runs the demo
# script, then opens the console of the machine restored from its file.

Output docs/assets/snapshots.gif

Require escript
Require make

Set Shell "bash"
Set FontSize 15
Set Width 1180
Set Height 760
Set Padding 18
Set TypingSpeed 30ms
Set Theme "Builtin Dark"

Hide
Type "make -s all >/dev/null 2>&1; rm -rf /tmp/unkernel-demo; clear" Enter
Wait@120s
Show

Type "escript scripts/snapshot-demo.escript" Enter
Wait+Screen@120s /Its console/
Sleep 3s

Type "make -s run RESTORE=/tmp/unkernel-demo/demo.snap" Enter
Wait+Screen@60s /restored from/
Sleep 2500ms
Enter
Sleep 1500ms
Type "cat /tmp/note" Enter
Sleep 1500ms
Type "cat /tmp/clock; sleep 2; cat /tmp/clock" Enter
Sleep 3500ms
Type "cat /mnt/host/hello.txt" Enter
Sleep 1500ms
Type "uname -sm" Enter
Sleep 3s
