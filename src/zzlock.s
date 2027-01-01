# Option -w: the weights stay in memory (D159).  Off unless asked for; changes no result.
#
# On a machine that others use too, the system takes back the pages of the mapped model file
# whenever another program asks for memory, and a pass reads them from the disk again: on the
# Ryzen 9 7950X a request took ten times as long while the processors waited for the disk
# (docs/machines/ryzen7950x.md).  zzwake.s asks for such pages early; here the system is told
# once, behind the loading, not to take them at all (mlock): the private copy, and the
# matrices that stayed in the mapped files.
#
# Not locked: the two lookup tables in the file, a third of its bytes, of which a token reads
# 17 rows (with -P their copy is), the states of the conversations, and the block offsets of
# Q5_1 rows that zzdnmul.s keeps beside the file.
#
# What is locked is taken from every other program for as long as this one runs, and past the
# limit of a container or a service the system ends the program before mlock returns.  So
# first a look (lk_fits): has the system that much to give, and is there room under the limits.
# It is a look at one moment: conversations that grow later come on top.
# Where there is no room, or the system refuses (the limit of `ulimit -l`), the program says
# so on stderr, gives back what it had locked, and runs as without the option: a server
# that is slower at times is better than none.
.include "defs.inc"

.equ SYS_mlock, 149
.equ SYS_munlockall, 152

.section zvars,"aw",@nobits
.balign 8
lock_on:    .skip 8                 # -w
lk_txt:     .skip 24                # a number as text
lk_path:    .skip 2048+64           # the group of the program, and a file of it
            .skip 4096-(.-lock_on)  # whole pages, as the other z files

.globl lock_on, lock_weights
.globl lk_find, lk_name, lk_up, lk_number, lk_max, lk_high      # zzquota.s

.text
.ifdef MACOS
lk_none:    .asciz "inferasm: -w: not in the build for macOS: the weights can leave the memory\n"
.else
lk_ok:      .asciz "inferasm: -w: weights that stay in memory: "
lk_mib:     .asciz " MiB\n"
lk_room:    .asciz "inferasm: -w: not enough memory, of the machine or for its container or service, to keep the weights there: they can leave it, as without -w\n"
lk_limit:   .asciz "inferasm: -w: the system does not let this program lock its weights in memory (ulimit -l; docker run --ulimit memlock=-1; LimitMEMLOCK=infinity): they can leave it, as without -w\n"
lk_group:   .asciz "/proc/self/cgroup"
lk_root:    .ascii "/sys/fs/cgroup"
.equ lk_root_n, . - lk_root
.equ lk_name_n, 21                      # bytes of each of the names, zeros behind the short ones
lk_max:     .asciz "/memory.max"
            .skip lk_name_n-(.-lk_max)
lk_high:    .asciz "/memory.high"
            .skip lk_name_n-(.-lk_high)
lk_swap:    .asciz "/memory.swap.current"
lk_stat:    .asciz "/memory.stat"
            .skip lk_name_n-(.-lk_stat)
lk_now:     .asciz "/memory.current"
            .skip lk_name_n-(.-lk_now)
lk_drop:    .ascii "\nactive_file \0"       # what of it the system can drop: lines of memory.stat
            .ascii "\ninactive_file \0"
            .ascii "\nslab_reclaimable \0"
            .byte 0
.endif

# Behind the loading of the weights, once: from env_tab_local (zenv.s) for the pass of
# model.s, from the end of dnl_weights (zzdnmul.s) for the other one.
# Clobbers the caller-saved registers.
lock_weights:
    cmp qword ptr [rip+lock_on], 0
    jne 1f
    ret
1:
.ifdef MACOS
    lea rsi, [rip+lk_none]
    jmp err_cstr
.else
    push rbx
    push r12
    push r13
    push r14
    push r15
    xor r13d, r13d                  # first how much, then 1: the locks
    xor r14d, r14d                  # bytes that lie in the files
    xor ebx, ebx                    # bytes of all
2:  xor r12d, r12d                  # tensor
3:  cmp r12, [rip+n_tensors]
    jae 7f
    mov r15, r12
    shl r15, T_SHIFT
    lea rax, [rip+tensors]
    add r15, rax
    cmp r15, [rip+g_tab]            # a lookup table: only the copy of -P, which the pass of
    je 4f                           # model.s alone has (g_tab+40 is 0 in the other one)
    cmp r15, [rip+g_tab+40]
    jne 5f
4:  cmp qword ptr [rip+tab_mem], 0
    je 6f
    cmp qword ptr [rip+g_tab+40], 0
    je 6f
    call wk_bytes
    jmp 51f
5:  call lk_bytes
    lea rcx, [rip+loc_new]
    cmp qword ptr [rcx+r12*8], 0
    jne 51f
    test r13d, r13d
    jnz 50f
    add r14, rax
    jmp 51f
50: push rax                        # asked for as a whole first: mlock alone reads it a piece
    mov rdi, [r15+T_DATA]           # at a time
    lea rsi, [rdi+rax]
    call wk_ask
    pop rax
51: test r13d, r13d
    jnz 52f
    add rbx, rax
    jmp 6f
52: mov rsi, rax
    mov rdi, [r15+T_DATA]           # (the system rounds to whole pages)
    mov eax, SYS_mlock
    syscall
    test rax, rax
    jnz 8f
6:  inc r12
    jmp 3b
7:  test r13d, r13d
    jnz 9f
    mov rdi, r14
    call lk_fits
    lea rsi, [rip+lk_room]
    test eax, eax
    jz 10f
    inc r13d
    jmp 2b
8:  mov eax, SYS_munlockall
    syscall
    lea rsi, [rip+lk_limit]
    jmp 10f
9:  lea rsi, [rip+lk_ok]
    call err_cstr
    mov rax, rbx
    shr rax, 20
    lea rdi, [rip+lk_txt]
    call fmt_u64
    mov byte ptr [rdi], 0
    lea rsi, [rip+lk_txt]
    call err_cstr
    lea rsi, [rip+lk_mib]
10: call err_cstr
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

# Can rdi bytes of the mapped files stay in memory beside what is there?  -> eax = 1 yes.
# The system must have them to give (wk_have), and every limit (memory.max and memory.high) of
# the control group of the program and of the groups around it must hold them, 1 GiB more and
# what the group has by now and the system cannot drop: the copies this program has made, and
# what all others in the group have or have locked.  In a container the group is the root of what it sees.
# Clobbers the caller-saved registers.
lk_fits:
    push rbx
    push r12
    push r13
    push r14
    mov rbx, rdi
    call wk_have
    test eax, eax
    jz 9f
    add rbx, 1 << 30
    call lk_find
    jc 8f
6:  lea rsi, [rip+lk_now]
    call lk_number
    mov r14, rax
    lea rsi, [rip+lk_stat]
    call lk_name
    lea r8, [rip+lk_drop]
62: mov rsi, r8                     # its word, to the 0 behind it
63: inc r8
    cmp byte ptr [r8], 0
    jne 63b
    mov edx, r8d
    sub edx, esi
    inc r8
    push r8
    lea rdi, [rip+lk_path]
    call wk_field
    pop r8
    shr rax, 10                     # (bytes there, and wk_field takes them for kB)
    sub r14, rax
    cmp byte ptr [r8], 0
    jne 62b
    xor eax, eax
    test r14, r14                   # (the two files are not of one moment)
    cmovs r14, rax
    lea rsi, [rip+lk_swap]          # (what is there of the copies comes back)
    call lk_number
    add r14, rax
    add r14, rbx                    # r14 = what a limit of this group has to hold
    lea rsi, [rip+lk_max]
    call lk_limited
    jc 7f
    lea rsi, [rip+lk_high]
    call lk_limited
    jc 7f
    call lk_up
    jnc 6b
    jmp 8f
7:  xor eax, eax
    jmp 9f
8:  mov eax, 1
9:  pop r14
    pop r13
    pop r12
    pop rbx
    ret

# The control group of the program, for lk_name: its path, at lk_path -> r13 = its end, r12 = the end
# of the root's; CF = 1: no group of version 2 is told.  Clobbers the caller-saved registers.
lk_find:
    lea rdi, [rip+lk_group]
    call wk_read
    lea rsi, [rip+wk_buf]           # the line "0::<path>"; without one (no version 2 of the
1:  cmp byte ptr [rsi], 0           # control groups) no limit is known
    je 9f
    cmp word ptr [rsi], 0x3a30
    jne 2f
    cmp byte ptr [rsi+2], ':'
    je 3f
2:  mov al, [rsi]
    inc rsi
    cmp al, 0
    je 9f
    cmp al, 10
    jne 2b
    jmp 1b
3:  lea r8, [rsi+3]
    lea rdi, [rip+lk_path]
    lea rsi, [rip+lk_root]
    mov ecx, lk_root_n
    rep movsb
    mov r12, rdi                    # the end of the root
4:  mov al, [r8]
    cmp al, 10
    je 5f
    cmp al, 0
    je 5f
    mov [rdi], al
    inc rdi
    inc r8
    jmp 4b
5:  mov r13, rdi                    # the end of the group's path
    lea rax, [r12+1]
    cmp r13, rax                    # ("/" is the root itself)
    cmove r13, r12
    clc
    ret
9:  stc
    ret

# The group around the one whose path ends at r13 -> r13 = its end; CF = 1: that one was the root.
# Clobbers nothing else.
lk_up:
    cmp r13, r12
    je 2f
1:  dec r13
    cmp byte ptr [r13], '/'
    jne 1b
    clc
    ret
2:  stc
    ret

# The name of the file rsi of the group whose path ends at r13 -> rdi.  Clobbers rcx, rsi.
lk_name:
    mov rdi, r13
    mov ecx, lk_name_n
    rep movsb
    lea rdi, [rip+lk_path]
    ret

# The number in that file -> rax; "max", or no such file: 0.  Clobbers the caller-saved registers.
lk_number:
    call lk_name
    call wk_read
    lea rdi, [rip+wk_buf]
    jmp wk_num

# The limit in that file: CF = 1: it does not hold r14 bytes.  Clobbers the caller-saved registers.
lk_limited:
    call lk_number
    test rax, rax
    jz 1f
    cmp rax, r14
    ret
1:  clc
    ret

# Bytes of the tensor r15 (index r12) where its data lies -> rax.  Q5 rows that stay in the
# file have there another length than their entry says (dnl_stays, zzdnmul.s).
# Clobbers rcx, rdx, rsi, rdi.
lk_bytes:
    lea rcx, [rip+dnl_fb]
    mov rax, [rcx+r12*8]
    test rax, rax
    jz wk_bytes
    imul rax, [r15+T_DIMS+8]
    imul rax, [r15+T_DIMS+16]
    ret
.endif
