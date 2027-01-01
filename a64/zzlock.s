# AArch64.  Written by tools/a64/port.py from src/zzlock.s: a change belongs there, or
# in tools/a64/hand/ (docs/arm64.md).  The registers have the names of a64/defs.inc.
#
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


.section zvars,"aw",@nobits
.balign 8
lock_on:
    .skip 8                         // -w
lk_txt:
    .skip 24                        // a number as text
lk_path:
    .skip 2048+64                   // the group of the program, and a file of it
    .skip 4096-(.-lock_on)          // whole pages, as the other z files

.globl lock_on, lock_weights
.globl lk_find, lk_name, lk_up, lk_number, lk_max, lk_high // zzquota.s

.text
lk_ok:
    .asciz "inferasm: -w: weights that stay in memory: "
lk_mib:
    .asciz " MiB\n"
lk_room:
    .asciz "inferasm: -w: not enough memory, of the machine or for its container or service, to keep the weights there: they can leave it, as without -w\n"
lk_limit:
    .asciz "inferasm: -w: the system does not let this program lock its weights in memory (ulimit -l; docker run --ulimit memlock=-1; LimitMEMLOCK=infinity): they can leave it, as without -w\n"
lk_group:
    .asciz "/proc/self/cgroup"
lk_root:
    .ascii "/sys/fs/cgroup"
.equ lk_root_n, . - lk_root
.equ lk_name_n, 21                  // bytes of each of the names, zeros behind the short ones
lk_max:
    .asciz "/memory.max"
    .skip lk_name_n-(.-lk_max)
lk_high:
    .asciz "/memory.high"
    .skip lk_name_n-(.-lk_high)
lk_swap:
    .asciz "/memory.swap.current"
lk_stat:
    .asciz "/memory.stat"
    .skip lk_name_n-(.-lk_stat)
lk_now:
    .asciz "/memory.current"
    .skip lk_name_n-(.-lk_now)
lk_drop:
    .ascii "\nactive_file \0"       // what of it the system can drop: lines of memory.stat
    .ascii "\ninactive_file \0"
    .ascii "\nslab_reclaimable \0"
    .byte 0

# Behind the loading of the weights, once: from env_tab_local (zenv.s) for the pass of
# model.s, from the end of dnl_weights (zzdnmul.s) for the other one.
# Clobbers the caller-saved registers.
.balign 4
lock_weights:
    PUSH x30
    adrp t1, lock_on
    ldr t0, [t1, :lo12:lock_on]
    cbnz t0, 1f
    POP x30
    ret
1:  PUSH rbx
    PUSH r12
    PUSH r13
    PUSH r14
    PUSH r15
    mov r13d, #0                    // first how much, then 1: the locks
    mov r14d, #0                    // bytes that lie in the files
    mov ebx, #0                     // bytes of all
2:  mov r12d, #0                    // tensor
3:  LA t1, n_tensors
    ldr t0, [t1]
    cmp r12, t0
    b.hs 7f
    mov r15, r12
    lsl r15, r15, #T_SHIFT
    LA rax, tensors
    add r15, r15, rax
    adrp t1, g_tab                  // a lookup table: only the copy of -P, which the pass of
    ldr t0, [t1, :lo12:g_tab]
    cmp r15, t0
    b.eq 4f                         // model.s alone has (g_tab+40 is 0 in the other one)
    adrp t1, g_tab+40
    ldr t0, [t1, :lo12:g_tab+40]
    cmp r15, t0
    b.ne 5f
4:  LA t1, tab_mem
    ldr t0, [t1]
    cbz t0, 6f
    adrp t1, g_tab+40
    ldr t0, [t1, :lo12:g_tab+40]
    cbz t0, 6f
    bl wk_bytes
    b 51f
5:  bl lk_bytes
    LA rcx, loc_new
    ldr t0, [rcx, r12, lsl #3]
    cbnz t0, 51f
    cbnz r13d, 50f
    add r14, r14, rax
    b 51f
50: PUSH rax                        // asked for as a whole first: mlock alone reads it a piece
    ldr rdi, [r15, #T_DATA]         // at a time
    add rsi, rdi, rax
    bl wk_ask
    POP rax
51: cbnz r13d, 52f
    add rbx, rbx, rax
    b 6f
52: mov rsi, rax
    ldr rdi, [r15, #T_DATA]         // (the system rounds to whole pages)
    SYSCALL SYS_mlock
    cbnz rax, 8f
6:  add r12, r12, #1
    b 3b
7:  cbnz r13d, 9f
    mov rdi, r14
    bl lk_fits
    LA rsi, lk_room
    cbz eax, 10f
    add r13d, r13d, #1
    b 2b
8:  mov eax, #SYS_munlockall
    SYSCALL SYS_munlockall
    LA rsi, lk_limit
    b 10f
9:  LA rsi, lk_ok
    bl err_cstr
    mov rax, rbx
    lsr rax, rax, #20
    LA rdi, lk_txt
    bl fmt_u64
    strb wzr, [rdi]
    LA rsi, lk_txt
    bl err_cstr
    LA rsi, lk_mib
10: bl err_cstr
    POP r15
    POP r14
    POP r13
    POP r12
    POP rbx
    POP x30
    ret

# Can rdi bytes of the mapped files stay in memory beside what is there?  -> eax = 1 yes.
# The system must have them to give (wk_have), and every limit (memory.max and memory.high) of
# the control group of the program and of the groups around it must hold them, 1 GiB more and
# what the group has by now and the system cannot drop: the copies this program has made, and
# what all others in the group have or have locked.  In a container the group is the root of what it sees.
# Clobbers the caller-saved registers.
lk_fits:
    PUSH x30
    PUSH rbx
    PUSH r12
    PUSH r13
    PUSH r14
    mov rbx, rdi
    bl wk_have
    cbz eax, 9f
    mov t0, #(1 << 30)
    add rbx, rbx, t0
    bl lk_find
    b.lo 8f
6:  LA rsi, lk_now
    bl lk_number
    mov r14, rax
    LA rsi, lk_stat
    bl lk_name
    LA r8, lk_drop
62: mov rsi, r8                     // its word, to the 0 behind it
63: add r8, r8, #1
    ldrb t0w, [r8]
    cbnz t0w, 63b
    mov edx, r8d
    sub edx, edx, esi
    add r8, r8, #1
    PUSH r8
    LA rdi, lk_path
    bl wk_field
    POP r8
    lsr rax, rax, #10               // (bytes there, and wk_field takes them for kB)
    sub r14, r14, rax
    ldrb t0w, [r8]
    cbnz t0w, 62b
    mov eax, #0
    cmp r14, #0                     // (the two files are not of one moment)
    csel r14, rax, r14, mi
    LA rsi, lk_swap                 // (what is there of the copies comes back)
    bl lk_number
    add r14, r14, rax
    add r14, r14, rbx               // r14 = what a limit of this group has to hold
    LA rsi, lk_max
    bl lk_limited
    b.lo 7f
    LA rsi, lk_high
    bl lk_limited
    b.lo 7f
    bl lk_up
    b.hs 6b
    b 8f
7:  mov eax, #0
    b 9f
8:  mov eax, #1
9:  POP r14
    POP r13
    POP r12
    POP rbx
    POP x30
    ret

# The control group of the program, for lk_name: its path, at lk_path -> r13 = its end, r12 = the end
# of the root's; CF = 1: no group of version 2 is told.  Clobbers the caller-saved registers.
lk_find:
    PUSH x30
    LA rdi, lk_group
    bl wk_read
    LA rsi, wk_buf                  // the line "0::<path>"; without one (no version 2 of the
1:  ldrb t0w, [rsi]                 // control groups) no limit is known
    cbz t0w, 9f
    ldrh t0w, [rsi]
    mov t1w, #0x3a30
    cmp t0w, t1w
    b.ne 2f
    ldrb t0w, [rsi, #2]
    cmp t0w, #':'
    b.eq 3f
2:  ldrb eax, [rsi]
    add rsi, rsi, #1
    cbz eax, 9f
    cmp eax, #10
    b.ne 2b
    b 1b
3:  add r8, rsi, #3
    LA rdi, lk_path
    LA rsi, lk_root
    mov ecx, #lk_root_n
    REP_MOVSB
    mov r12, rdi                    // the end of the root
4:  ldrb eax, [r8]
    cmp eax, #10
    b.eq 5f
    cbz eax, 5f
    strb eax, [rdi]
    add rdi, rdi, #1
    add r8, r8, #1
    b 4b
5:  mov r13, rdi                    // the end of the group's path
    add rax, r12, #1
    cmp r13, rax                    // ("/" is the root itself)
    csel r13, r12, r13, eq
    cmp xzr, xzr
    POP x30
    ret
9:  cmn xzr, xzr
    POP x30
    ret

# The group around the one whose path ends at r13 -> r13 = its end; CF = 1: that one was the root.
# Clobbers nothing else.
lk_up:
    cmp r13, r12
    b.eq 2f
1:  sub r13, r13, #1
    ldrb t0w, [r13]
    cmp t0w, #'/'
    b.ne 1b
    cmp xzr, xzr
    ret
2:  cmn xzr, xzr
    ret

# The name of the file rsi of the group whose path ends at r13 -> rdi.  Clobbers rcx, rsi.
lk_name:
    mov rdi, r13
    mov ecx, #lk_name_n
    REP_MOVSB
    LA rdi, lk_path
    ret

# The number in that file -> rax; "max", or no such file: 0.  Clobbers the caller-saved registers.
lk_number:
    PUSH x30
    bl lk_name
    bl wk_read
    LA rdi, wk_buf
    POP x30
    b wk_num

# The limit in that file: CF = 1: it does not hold r14 bytes.  Clobbers the caller-saved registers.
lk_limited:
    PUSH x30
    bl lk_number
    cbz rax, 1f
    cmp rax, r14
    POP x30
    ret
1:  cmp xzr, xzr
    POP x30
    ret

# Bytes of the tensor r15 (index r12) where its data lies -> rax.  Q5 rows that stay in the
# file have there another length than their entry says (dnl_stays, zzdnmul.s).
# Clobbers rcx, rdx, rsi, rdi.
lk_bytes:
    LA rcx, dnl_fb
    ldr rax, [rcx, r12, lsl #3]
    cbz rax, wk_bytes
    ldr t0, [r15, #(T_DIMS+8)]
    mul rax, rax, t0
    ldr t0, [r15, #(T_DIMS+16)]
    mul rax, rax, t0
    ret
