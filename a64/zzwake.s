# AArch64.  Written by tools/a64/port.py from src/zzwake.s: a change belongs there, or
# in tools/a64/hand/ (docs/arm64.md).  The registers have the names of a64/defs.inc.
#
# A model that has left the memory while the server was idle (D111).
#
# On a machine that others use too, the system takes back what an idle server does not
# touch: the expert stacks, which lie in the mapped file, leave the page cache, and the
# private copy of the other weights goes to the swap.  The first request then read all of
# it by page faults, a few pages at a time on every thread.  Here the engine looks, at
# every block of a pass, whether a few of the experts it is about to use are in memory
# (mincore, at most 8 calls a block); if one is not
# - the experts of the pass are asked for, all of them at once (exp_ahead, zenv.s);
# - one thread beside the pool asks for all other experts, in the order of the blocks
# from the next one on, and another one for the private copy.
# Nothing here changes a result, and a call that the system refuses changes nothing.
#
# When everything is asked for: only if the system has that much to give (MemAvailable,
# and the limit of the container), and not again within WAKE_MS.  Where the model does not
# fit into memory at all (env_ahead 1) only the experts of the pass are asked for, and with two
# memory nodes none of this runs: a page lies on the node of the thread that brings it in.
#
# mincore tells the truth about a file to its owner, to root and to who may write it; to
# others it says that every page is there, and then nothing is read ahead.  The macOS
# layer has no mincore: that build asks for the experts of a pass as before.
# Linked last: no code of another file moves.
.include "defs.inc"

.equ PIECE, 128 << 10               // what one call of madvise reads ahead of a file at most
.equ WAKE_STACK, 64 << 10
.equ WAKE_MS, 60000
.equ N_TRUNK, 40                    // blocks with experts

.section zvars,"aw",@nobits
.balign 8
wk_zero:
wk_busy:
    .skip 16                        // per helper (0: the private copy, 1: the expert stacks): 1 at work
wk_last:
    .skip 16                        // per helper: when it was last wanted (ms), 0 = never
wk_il:
    .skip 8                         // the block they were started in
wk_stack:
    .skip 16                        // their stacks
wk_vec:
    .skip 8                         // mincore's answer
wk_buf:
    .skip 2048
    .skip 4096-(.-wk_zero)          // whole pages, as the other z files

.text
.globl wake_ffn, wk_last            // (wk_last for T-WAKE)
.globl wk_have, wk_field, wk_read, wk_num, wk_buf, wk_bytes // zzlock.s

wk_avail:
    .asciz "/proc/meminfo"
wk_cgroup:
    .asciz "/sys/fs/cgroup/memory.max"
wk_key:
    .ascii "MemAvailable:"
.equ wk_key_n, . - wk_key

# From env_ffn, as soon as the experts of a pass are chosen (ex_cnt) in the current block.
# Keeps rbx and r12 .. r15; clobbers the other registers.
.balign 4
wake_ffn:
    PUSH x30
    adrp t1, env_ahead
    ldr t0, [t1, :lo12:env_ahead]
    cmp t0, #1
    b.ne 199f
    POP x30
    b exp_ahead
199:
    PUSH rbx
    PUSH r12
    PUSH r13
    PUSH r14
    PUSH r15
    mov r15d, #0                    // bit 0: the private copy is not there, bit 1: experts
    adrp t1, cur_il
    ldr t0, [t1, :lo12:cur_il]
    cbnz t0, 1f
    bl wk_copy_there                // once a pass
    mov r15d, eax
1:  LA rdx, ex_cnt                  // how many experts, and so every which one to look at
    mov ecx, #0
    mov eax, #0
2:  ldr t0w, [rdx, rcx, lsl #2]
    cmp t0w, #1
    cinc eax, eax, hs
    add ecx, ecx, #1
    cmp ecx, #256
    b.lo 2b
    add r13d, eax, #7
    lsr r13d, r13d, #3
    adrp t0, cur_lt
    ldr rbx, [t0, :lo12:cur_lt]
    mov eax, #8
    ldr rbx, [rbx, rax, lsl #3]
    ldr edi, [rbx, #T_TYPE]
    ldr rsi, [rbx, #T_DIMS]
    bl type_row_bytes
    ldr t0, [rbx, #(T_DIMS+8)]
    mul rax, rax, t0
    mov r14, rax                    // bytes of one expert
    ldr rbx, [rbx, #T_DATA]
    mov r12d, #0
    mov r8d, #1                     // experts until the next look
3:  LA rdx, ex_cnt
    ldr t0w, [rdx, r12, lsl #2]
    cbz t0w, 4f
    subs r8d, r8d, #1
    b.ne 4f
    mov r8d, r13d
    mov rdi, r14                    // the page in the middle of its gate matrix
    mul rdi, rdi, r12
    add rdi, rdi, rbx
    mov rax, r14
    lsr rax, rax, #1
    add rdi, rdi, rax
    bl wk_there
    b.eq 5f
4:  add r12d, r12d, #1
    cmp r12d, #256
    b.lo 3b
    b 6f
5:  orr r15d, r15d, #2
    bl exp_ahead
6:  cbz r15d, 7f
    mov edi, r15d
    bl wake_start
7:  POP r15
    POP r14
    POP r13
    POP r12
    POP rbx
    POP x30
    ret

# Is the page of the address rdi in memory?  -> ZF = 1: no.  A refusal counts as yes.
# Clobbers rax, rcx, rdx, rsi, rdi, r11.
wk_there:
    and rdi, rdi, #0xfffffffffffff000
    mov esi, #4096
    LA rdx, wk_vec
    SYS_MINCORE
    cbnz rax, 1f
    adrp t1, wk_vec
    ldrb t0w, [t1, :lo12:wk_vec]
    tst t0w, #1
    ret
1:  orr eax, eax, #1
    cmp eax, #0
    ret

# Is the private copy in memory, by the first page of 16 of its tensors?  -> eax = 0 yes,
# 1 no.  Clobbers the caller-saved registers, r12.
wk_copy_there:
    PUSH x30
    mov r12d, #0
1:  LA t0, n_tensors
    ldr rax, [t0]
    mul rax, rax, r12
    lsr rax, rax, #4
    LA rcx, loc_new
    ldr rdi, [rcx, rax, lsl #3]
    cbz rdi, 2f                     // not copied
    bl wk_there
    b.eq 3f
2:  add r12d, r12d, #1
    cmp r12d, #16
    b.lo 1b
    mov eax, #0
    POP x30
    ret
3:  mov eax, #1
    POP x30
    ret

# Starts the helpers.  edi = 1: the private copy, 2: the expert stacks, 3: both.  Each has
# its own time and its own look at the memory: one that is refused or at work does not keep
# the other from its part.  Clobbers the caller-saved registers, rbx, r12, r13.
wake_start:
    PUSH x30
    mov r12d, edi
    mov ebx, #0
1:  lsr t0w, r12d, ebx
    tbz t0w, #0, 5f
    LA rcx, wk_busy
    add t0, rcx, rbx, lsl #3
    ldar t0, [t0]
    cbnz t0, 5f
    bl now_ms
    LA rdx, wk_last
    ldr rcx, [rdx, rbx, lsl #3]
    cbz rcx, 2f
    mov rsi, rax
    sub rsi, rsi, rcx
    mov t0, #WAKE_MS
    cmp rsi, t0
    b.lo 5f
2:  str rax, [rdx, rbx, lsl #3]     // (a refusal too holds for that long)
    adrp t0, env_sexp
    ldr rdi, [t0, :lo12:env_sexp]
    cbnz ebx, 3f
    adrp t0, env_sall
    ldr rdi, [t0, :lo12:env_sall]
    adrp t1, env_sexp
    ldr t0, [t1, :lo12:env_sexp]
    sub rdi, rdi, t0
3:  bl wk_room
    cbz eax, 5f
    adrp t0, cur_il
    ldr rax, [t0, :lo12:cur_il]
    adrp t0, wk_il
    str rax, [t0, :lo12:wk_il]
    LA r13, wk_stack
    ldr rax, [r13, rbx, lsl #3]
    cbnz rax, 4f
    mov edi, #0
    mov esi, #WAKE_STACK
    mov edx, #3
    mov r10d, #0x22
    mov r8, #-1
    mov r9d, #0
    SYSCALL SYS_mmap
    cmn rax, #4096
    b.hi 5f
    str rax, [r13, rbx, lsl #3]
4:  add rsi, rax, #61440
    add rsi, rsi, #4080
    str rbx, [rsi]                  // the helper finds its work on its stack
    LA r13, wk_busy
    mov t0, #1
    str t0, [r13, rbx, lsl #3]
    movz edi, #0xf00                // VM | FS | FILES | SIGHAND | THREAD | SYSVSEM, as thread.s
    movk edi, #0x5, lsl #16
    mov edx, #0
    mov r10d, #0
    mov r8d, #0
    SYSCALL SYS_clone
    cmp rax, #0
    b.eq wake_main
    b.pl 5f
    str xzr, [r13, rbx, lsl #3]     // no thread: the page faults do it, as before
5:  add ebx, ebx, #1
    cmp ebx, #2
    b.lo 1b
    POP x30
    ret

# Can the system give rdi bytes more?  -> eax = 1 yes.  By MemAvailable, with 1 GiB to spare,
# and by the limit of the container, which has to hold all weights and 4 GiB.
# Clobbers the caller-saved registers.
wk_room:
    PUSH x30
    bl wk_have
    cbz eax, 9f
    LA rdi, wk_cgroup               // ("max", or no such file: no limit)
    bl wk_read
    LA rdi, wk_buf
    bl wk_num
    cbz rax, 7f
    adrp t0, env_sall
    ldr rcx, [t0, :lo12:env_sall]
    mov rdx, #(4 << 30)
    add rcx, rcx, rdx
    cmp rax, rcx
    b.lo 8f
7:  mov eax, #1
    b 9f
8:  mov eax, #0
9:  POP x30
    ret

# Has the system rdi bytes more to give, by MemAvailable, with 1 GiB to spare?  -> eax = 1 yes.
# Clobbers the caller-saved registers.
wk_have:
    PUSH x30
    PUSH rdi
    LA rdi, wk_avail
    LA rsi, wk_key
    mov edx, #wk_key_n
    bl wk_field
    POP rdi
    mov t0, #(1 << 30)
    add rdi, rdi, t0
    cmp rax, rdi                    // (no such line: no)
    cset eax, hs
    POP x30
    ret

# The number behind the word rsi (edx bytes) in the first bytes of the file rdi, which gives it
# in kB -> rax = bytes, 0 if the word is not there.  Clobbers the caller-saved registers.
wk_field:
    PUSH x30
    PUSH rbx
    PUSH r12
    PUSH r13
    mov r12, rsi
    mov r13d, edx
    bl wk_read
    LA rdi, wk_buf
    add rbx, rdi, rax               // the end of what was read
1:  add rax, rdi, r13
    cmp rax, rbx
    b.hs 8f
    mov rsi, r12
    mov ecx, r13d
    PUSH rdi
    REPE_CMPSB
    POP rdi
    b.eq 2f
    add rdi, rdi, #1
    b 1b
2:  add rdi, rdi, r13
3:  ldrb eax, [rdi]
    cmp eax, #' '
    b.ne 5f
    add rdi, rdi, #1
    b 3b
5:  bl wk_num
    lsl rax, rax, #10
    b 9f
8:  mov eax, #0
9:  POP r13
    POP r12
    POP rbx
    POP x30
    ret

# The number at rdi -> rax, 0 if there is none, and rdi = behind it.  Clobbers rcx.
wk_num:
    mov eax, #0
1:  ldrb ecx, [rdi]
    sub ecx, ecx, #'0'
    cmp ecx, #9
    b.hi 2f
    mov t0, #10
    mul rax, rax, t0
    add rax, rax, rcx
    add rdi, rdi, #1
    b 1b
2:  ret

# The first bytes of the file rdi to wk_buf, a 0 behind them -> rax = how many (0: none).
# Clobbers the caller-saved registers.
wk_read:
    adrp t0, wk_buf
    strb wzr, [t0, :lo12:wk_buf]
    mov esi, #0
    mov edx, #0
    SYS_OPEN
    tbnz rax, #63, 2f
    mov edi, eax
    mov eax, #0                     // read
    LA rsi, wk_buf
    mov edx, #2047
    SYSCALL SYS_read
    PUSH rax
    SYSCALL SYS_close
    POP rax
    tbnz rax, #63, 2f
    LA rsi, wk_buf
    strb wzr, [rsi, rax]
    ret
2:  mov eax, #0
    ret

# A helper: a thread of its own beside the pool.  Asks for its part and ends.  It comes from
# the main thread, which is bound to its cpu: this one may run wherever the system has room.
wake_main:
    ldr rbx, [sp]
    sub sp, sp, #128
    mov rdi, sp
    mov ecx, #16
    mov rax, #-1
    REP_STOSQ
    mov edi, #0
    mov esi, #128
    mov rdx, sp
    SYSCALL SYS_setaffinity
    add sp, sp, #128
    cbnz ebx, 5f
    mov r12d, #0                    // the private copy, tensor by tensor
1:  LA t1, n_tensors
    ldr t0, [t1]
    cmp r12, t0
    b.hs 9f
    LA rax, loc_new
    ldr r14, [rax, r12, lsl #3]
    cbz r14, 2f
    mov r15, r12
    lsl r15, r15, #T_SHIFT
    LA rax, tensors
    add r15, r15, rax
    bl wk_bytes
    add rsi, r14, rax
    mov rdi, r14
    and rdi, rdi, #0xfffffffffffff000
    sub rsi, rsi, rdi
    mov edx, #3                     // MADV_WILLNEED: of private memory all that is in the
    SYS_MADVISE
2:  add r12, r12, #1
    b 1b
5:  mov r12d, #0                    // the expert stacks, from the next block on
6:  adrp t0, wk_il
    ldr eax, [t0, :lo12:wk_il]
    add eax, eax, r12d
    add eax, eax, #1
    mov edx, #0
    mov ecx, #N_TRUNK
    udiv t0w, eax, ecx
    msub edx, t0w, ecx, eax
    mov ecx, #9
    lsl rdx, rdx, rcx
    LA r13, ltab
    add r13, r13, rdx
    mov ebx, #8                     // gate, up, down
7:  ldr r15, [r13, rbx, lsl #3]
    cbz r15, 8f
    bl wk_bytes
    ldr rdi, [r15, #T_DATA]
    add rsi, rdi, rax
    bl wk_ask
8:  add ebx, ebx, #1
    cmp ebx, #10
    b.ls 7b
    add r12d, r12d, #1
    cmp r12d, #N_TRUNK
    b.lo 6b
9:  ldr rbx, [sp]
    LA rax, wk_busy
    add t0, rax, rbx, lsl #3
    stlr xzr, [t0]                  // (the stack is not used behind this)
    mov edi, #0
    SYSCALL SYS_exit_thread

# Bytes of the tensor r15 -> rax.  Clobbers rcx, rdx, rsi, rdi.
wk_bytes:
    PUSH x30
    ldr edi, [r15, #T_TYPE]
    ldr rsi, [r15, #T_DIMS]
    bl type_row_bytes
    ldr t0, [r15, #(T_DIMS+8)]
    mul rax, rax, t0
    ldr t0, [r15, #(T_DIMS+16)]
    mul rax, rax, t0
    ldr t0, [r15, #(T_DIMS+24)]
    mul rax, rax, t0
    POP x30
    ret

# Asks for the bytes rdi .. rsi - 1 of the mapped file.  Linux reads for one call no more than
# the read-ahead of the disk (128 KiB unless it is set otherwise) and says nothing of the
# rest, so: a call for every piece of that.  A piece that is in memory costs a look.
# Clobbers rax, rcx, rdx, rsi, rdi, r8, r11.
.globl wk_ask
wk_ask:
    mov r8, rsi
    and rdi, rdi, #0xfffffffffffff000
1:  mov rsi, r8
    subs rsi, rsi, rdi
    b.ls 2f
    mov eax, #PIECE
    cmp rsi, rax
    csel rsi, rax, rsi, hi
    mov edx, #3                     // MADV_WILLNEED
    SYS_MADVISE
    add rdi, rdi, #131072
    b 1b
2:  ret
