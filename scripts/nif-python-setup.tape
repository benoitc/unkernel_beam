# From the repository root, with VHS 2 and FFmpeg:
#   make all alpine nif
#   vhs scripts/nif-python-setup.tape
# The guest needs access to Alpine's package mirrors. Its writable overlay
# starts empty on each boot and is discarded when the guest stops.

Output "_build/unkernel-nif-python-setup.mp4"
Require make
Require erl
Require ffmpeg

Set Shell "bash"
Set Width 1360
Set Height 680
Set FontSize 24
Set Padding 32
Set Theme "Builtin Dark"
Set Framerate 24
Set TypingSpeed 28ms

Hide
Type@1ms 'PS1="host $ "'
Enter
Type@1ms 'printf "\033[2J\033[H\033[1;36munkernel + compiled kernel (nif)\033[0m\nSet up Python 3 on a fresh Alpine guest\n\n"'
Enter
Wait+Line@5s /host \$\s*$/
Show
Sleep 1s
Type 'make -s run BACKEND=nif DISTRO=alpine NET=1'
Sleep 800ms
Enter
Hide
Wait+Line@60s /~ \S+\s*$/
Type@1ms 'export PS1="alpine $ "'
Enter
Wait+Line@5s /alpine \$\s*$/
Type@1ms 'printf "\033[2J\033[H\033[1;36mAlpine guest with networking\033[0m\n\n"'
Enter
Wait+Line@5s /alpine \$\s*$/
Show
Type 'ip -4 route show default'
Enter
Wait+Line@10s /alpine \$\s*$/
Sleep 800ms
Type 'sudo apk add python3'
Sleep 500ms
Enter
Sleep 1s
Hide
Wait+Line@5m /alpine \$\s*$/
Wait+Line@10s /alpine \$\s*$/
Show
Sleep 2s
Hide
Type@1ms 'printf "\033[2J\033[H\033[1;36mRun Python in the Alpine guest\033[0m\n\n"'
Enter
Wait+Line@5s /alpine \$\s*$/
Show
Type 'python3 --version'
Enter
Wait+Line@5s /alpine \$\s*$/
Sleep 700ms
Type `time -f '%e s wall time' python3 -c 'print(sum(n*n for n in range(10**5)))'`
Enter
Wait+Line@15s /alpine \$\s*$/
Sleep 4s
Hide
Ctrl+]
Wait+Line@10s /host \$\s*$/
