The passage of src/zzzturn.s that tools/a64/port.py does not translate as it stands: the frame
that fb_switch takes off the stack of a fiber the first time.  Every register has 16 bytes
there, and behind the six is the one with the return address.

@x86
    lea rax, [rax+FB_STACK-64]
    lea rcx, [rip+f1_main]
    mov [rax+48], rcx
@=
    lea rax, [rax+FB_STACK-128]     # the frame fb_switch pops: six registers, then f1_main
    lea rcx, [rip+f1_main]
    mov [rax+96], rcx
