# A model that has left the memory while the server was idle (D111).
#
# On a machine that others use too, the system takes back what an idle server does not
# touch: the expert stacks, which lie in the mapped file, leave the page cache, and the
# private copy of the other weights goes to the swap.  The first request then read all of
# it by page faults, a few pages at a time on every thread.  Here the engine looks, at
# every block of a pass, whether a few of the experts it is about to use are in memory
# (mincore, at most 8 calls a block); if one is not
#   - the experts of the pass are asked for, all of them at once (exp_ahead, zenv.s);
#   - one thread beside the pool asks for all other experts, in the order of the blocks
#     from the next one on, and another one for the private copy.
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

.equ SYS_mincore, 27
.equ SYS_madvise, 28
.equ SYS_clone, 56
.equ SYS_exit_thread, 60
.equ SYS_setaffinity, 203
.equ PIECE, 128 << 10               # what one call of madvise reads ahead of a file at most
.equ WAKE_STACK, 64 << 10
.equ WAKE_MS, 60000
.equ N_TRUNK, 40                    # blocks with experts

.section zvars,"aw",@nobits
.balign 8
wk_zero:
wk_busy:    .skip 16                # per helper (0: the private copy, 1: the expert stacks): 1 at work
wk_last:    .skip 16                # per helper: when it was last wanted (ms), 0 = never
wk_il:      .skip 8                 # the block they were started in
wk_stack:   .skip 16                # their stacks
wk_vec:     .skip 8                 # mincore's answer
wk_buf:     .skip 2048
            .skip 4096-(.-wk_zero)  # whole pages, as the other z files

.text
.globl wake_ffn, wk_last            # (wk_last for T-WAKE)
.ifndef MACOS
.globl wk_have, wk_field, wk_read, wk_num, wk_buf, wk_bytes   # zzlock.s
.endif

wk_avail:   .asciz "/proc/meminfo"
wk_cgroup:  .asciz "/sys/fs/cgroup/memory.max"
wk_key:     .ascii "MemAvailable:"
.equ wk_key_n, . - wk_key

# From env_ffn, as soon as the experts of a pass are chosen (ex_cnt) in the current block.
# Keeps rbx and r12 .. r15; clobbers the other registers.
wake_ffn:
.ifdef MACOS
    jmp exp_ahead
.else
    cmp qword ptr [rip+env_ahead], 1
    je exp_ahead
    push rbx
    push r12
    push r13
    push r14
    push r15
    xor r15d, r15d                  # bit 0: the private copy is not there, bit 1: experts
    cmp qword ptr [rip+cur_il], 0
    jne 1f
    call wk_copy_there              # once a pass
    mov r15d, eax
1:  lea rdx, [rip+ex_cnt]           # how many experts, and so every which one to look at
    xor ecx, ecx
    xor eax, eax
2:  cmp dword ptr [rdx+rcx*4], 1
    sbb eax, -1
    inc ecx
    cmp ecx, 256
    jb 2b
    lea r13d, [rax+7]
    shr r13d, 3
    mov rbx, [rip+cur_lt]
    mov eax, offset X_FGE
    mov rbx, [rbx+rax*8]
    mov edi, [rbx+T_TYPE]
    mov rsi, [rbx+T_DIMS]
    call type_row_bytes
    imul rax, [rbx+T_DIMS+8]
    mov r14, rax                    # bytes of one expert
    mov rbx, [rbx+T_DATA]
    xor r12d, r12d
    mov r8d, 1                      # experts until the next look
3:  lea rdx, [rip+ex_cnt]
    cmp dword ptr [rdx+r12*4], 0
    je 4f
    dec r8d
    jnz 4f
    mov r8d, r13d
    mov rdi, r14                    # the page in the middle of its gate matrix
    imul rdi, r12
    add rdi, rbx
    mov rax, r14
    shr rax, 1
    add rdi, rax
    call wk_there
    jz 5f
4:  inc r12d
    cmp r12d, 256
    jb 3b
    jmp 6f
5:  or r15d, 2
    call exp_ahead
6:  test r15d, r15d
    jz 7f
    mov edi, r15d
    call wake_start
7:  pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

# Is the page of the address rdi in memory?  -> ZF = 1: no.  A refusal counts as yes.
# Clobbers rax, rcx, rdx, rsi, rdi, r11.
wk_there:
    and rdi, -4096
    mov esi, 4096
    lea rdx, [rip+wk_vec]
    mov eax, SYS_mincore
    syscall
    test rax, rax
    jnz 1f
    test byte ptr [rip+wk_vec], 1
    ret
1:  or eax, 1
    ret

# Is the private copy in memory, by the first page of 16 of its tensors?  -> eax = 0 yes,
# 1 no.  Clobbers the caller-saved registers, r12.
wk_copy_there:
    xor r12d, r12d
1:  mov rax, [rip+n_tensors]
    mul r12
    shr rax, 4
    lea rcx, [rip+loc_new]
    mov rdi, [rcx+rax*8]
    test rdi, rdi
    jz 2f                           # not copied
    call wk_there
    jz 3f
2:  inc r12d
    cmp r12d, 16
    jb 1b
    xor eax, eax
    ret
3:  mov eax, 1
    ret

# Starts the helpers.  edi = 1: the private copy, 2: the expert stacks, 3: both.  Each has
# its own time and its own look at the memory: one that is refused or at work does not keep
# the other from its part.  Clobbers the caller-saved registers, rbx, r12, r13.
wake_start:
    mov r12d, edi
    xor ebx, ebx
1:  bt r12d, ebx
    jnc 5f
    lea rcx, [rip+wk_busy]
    cmp qword ptr [rcx+rbx*8], 0
    jne 5f
    call now_ms
    lea rdx, [rip+wk_last]
    mov rcx, [rdx+rbx*8]
    test rcx, rcx
    jz 2f
    mov rsi, rax
    sub rsi, rcx
    cmp rsi, WAKE_MS
    jb 5f
2:  mov [rdx+rbx*8], rax            # (a refusal too holds for that long)
    mov rdi, [rip+env_sexp]
    test ebx, ebx
    jnz 3f
    mov rdi, [rip+env_sall]
    sub rdi, [rip+env_sexp]
3:  call wk_room
    test eax, eax
    jz 5f
    mov rax, [rip+cur_il]
    mov [rip+wk_il], rax
    lea r13, [rip+wk_stack]
    mov rax, [r13+rbx*8]
    test rax, rax
    jnz 4f
    mov eax, SYS_mmap               # (not alloc, which ends the program)
    xor edi, edi
    mov esi, WAKE_STACK
    mov edx, 3
    mov r10d, 0x22
    mov r8, -1
    xor r9d, r9d
    syscall
    cmp rax, -4096
    ja 5f
    mov [r13+rbx*8], rax
4:  lea rsi, [rax+WAKE_STACK-16]
    mov [rsi], rbx                  # the helper finds its work on its stack
    lea r13, [rip+wk_busy]
    mov qword ptr [r13+rbx*8], 1
    mov eax, SYS_clone
    mov edi, 0x50f00                # VM | FS | FILES | SIGHAND | THREAD | SYSVSEM, as thread.s
    xor edx, edx
    xor r10d, r10d
    xor r8d, r8d
    syscall
    test rax, rax
    jz wake_main
    jns 5f
    mov qword ptr [r13+rbx*8], 0    # no thread: the page faults do it, as before
5:  inc ebx
    cmp ebx, 2
    jb 1b
    ret

# Can the system give rdi bytes more?  -> eax = 1 yes.  By MemAvailable, with 1 GiB to spare,
# and by the limit of the container, which has to hold all weights and 4 GiB.
# Clobbers the caller-saved registers.
wk_room:
    call wk_have
    test eax, eax
    jz 9f
    lea rdi, [rip+wk_cgroup]        # ("max", or no such file: no limit)
    call wk_read
    lea rdi, [rip+wk_buf]
    call wk_num
    test rax, rax
    jz 7f
    mov rcx, [rip+env_sall]
    mov rdx, 4 << 30
    add rcx, rdx
    cmp rax, rcx
    jb 8f
7:  mov eax, 1
    jmp 9f
8:  xor eax, eax
9:  ret

# Has the system rdi bytes more to give, by MemAvailable, with 1 GiB to spare?  -> eax = 1 yes.
# Clobbers the caller-saved registers.
wk_have:
    push rdi
    lea rdi, [rip+wk_avail]
    lea rsi, [rip+wk_key]
    mov edx, wk_key_n
    call wk_field
    pop rdi
    add rdi, 1 << 30
    cmp rax, rdi                    # (no such line: no)
    setae al
    movzx eax, al
    ret

# The number behind the word rsi (edx bytes) in the first bytes of the file rdi, which gives it
# in kB -> rax = bytes, 0 if the word is not there.  Clobbers the caller-saved registers.
wk_field:
    push rbx
    push r12
    push r13
    mov r12, rsi
    mov r13d, edx
    call wk_read
    lea rdi, [rip+wk_buf]
    lea rbx, [rdi+rax]              # the end of what was read
1:  lea rax, [rdi+r13]
    cmp rax, rbx
    jae 8f
    mov rsi, r12
    mov ecx, r13d
    push rdi
    repe cmpsb
    pop rdi
    je 2f
    inc rdi
    jmp 1b
2:  add rdi, r13
3:  movzx eax, byte ptr [rdi]
    cmp eax, ' '
    jne 5f
    inc rdi
    jmp 3b
5:  call wk_num
    shl rax, 10
    jmp 9f
8:  xor eax, eax
9:  pop r13
    pop r12
    pop rbx
    ret

# The number at rdi -> rax, 0 if there is none, and rdi = behind it.  Clobbers rcx.
wk_num:
    xor eax, eax
1:  movzx ecx, byte ptr [rdi]
    sub ecx, '0'
    cmp ecx, 9
    ja 2f
    imul rax, rax, 10
    add rax, rcx
    inc rdi
    jmp 1b
2:  ret

# The first bytes of the file rdi to wk_buf, a 0 behind them -> rax = how many (0: none).
# Clobbers the caller-saved registers.
wk_read:
    mov byte ptr [rip+wk_buf], 0
    mov eax, SYS_open
    xor esi, esi
    xor edx, edx
    syscall
    test rax, rax
    js 2f
    mov edi, eax
    xor eax, eax                    # read
    lea rsi, [rip+wk_buf]
    mov edx, 2047
    syscall
    push rax
    mov eax, 3                      # close
    syscall
    pop rax
    test rax, rax
    js 2f
    lea rsi, [rip+wk_buf]
    mov byte ptr [rsi+rax], 0
    ret
2:  xor eax, eax
    ret

# A helper: a thread of its own beside the pool.  Asks for its part and ends.  It comes from
# the main thread, which is bound to its cpu: this one may run wherever the system has room.
wake_main:
    mov rbx, [rsp]
    sub rsp, 128
    mov rdi, rsp
    mov ecx, 16
    mov rax, -1
    rep stosq
    mov eax, SYS_setaffinity
    xor edi, edi
    mov esi, 128
    mov rdx, rsp
    syscall
    add rsp, 128
    test ebx, ebx
    jnz 5f
    xor r12d, r12d                  # the private copy, tensor by tensor
1:  cmp r12, [rip+n_tensors]
    jae 9f
    lea rax, [rip+loc_new]
    mov r14, [rax+r12*8]
    test r14, r14
    jz 2f
    mov r15, r12
    shl r15, T_SHIFT
    lea rax, [rip+tensors]
    add r15, rax
    call wk_bytes
    lea rsi, [r14+rax]
    mov rdi, r14
    and rdi, -4096
    sub rsi, rdi
    mov edx, 3                      # MADV_WILLNEED: of private memory all that is in the
    mov eax, SYS_madvise            # swap, in one call
    syscall
2:  inc r12
    jmp 1b
5:  xor r12d, r12d                  # the expert stacks, from the next block on
6:  mov eax, [rip+wk_il]
    lea eax, [rax+r12+1]
    xor edx, edx
    mov ecx, N_TRUNK
    div ecx
    mov ecx, offset LT_SHIFT
    shl rdx, cl
    lea r13, [rip+ltab]
    add r13, rdx
    mov ebx, offset X_FGE           # gate, up, down
7:  mov r15, [r13+rbx*8]
    test r15, r15
    jz 8f
    call wk_bytes
    mov rdi, [r15+T_DATA]
    lea rsi, [rdi+rax]
    call wk_ask
8:  inc ebx
    cmp ebx, offset X_FDE
    jbe 7b
    inc r12d
    cmp r12d, N_TRUNK
    jb 6b
9:  mov rbx, [rsp]
    lea rax, [rip+wk_busy]
    mov qword ptr [rax+rbx*8], 0    # (the stack is not used behind this)
    mov eax, SYS_exit_thread
    xor edi, edi
    syscall

# Bytes of the tensor r15 -> rax.  Clobbers rcx, rdx, rsi, rdi.
wk_bytes:
    mov edi, [r15+T_TYPE]
    mov rsi, [r15+T_DIMS]
    call type_row_bytes
    imul rax, [r15+T_DIMS+8]
    imul rax, [r15+T_DIMS+16]
    imul rax, [r15+T_DIMS+24]
    ret
.endif

# Asks for the bytes rdi .. rsi - 1 of the mapped file.  Linux reads for one call no more than
# the read-ahead of the disk (128 KiB unless it is set otherwise) and says nothing of the
# rest, so: a call for every piece of that.  A piece that is in memory costs a look.
# Clobbers rax, rcx, rdx, rsi, rdi, r8, r11.
.globl wk_ask
wk_ask:
    mov r8, rsi
    and rdi, -4096
1:  mov rsi, r8
    sub rsi, rdi
    jbe 2f
    mov eax, PIECE
    cmp rsi, rax
    cmova rsi, rax
    mov edx, 3                      # MADV_WILLNEED
    mov eax, SYS_madvise            # a refusal changes nothing
    syscall
    add rdi, PIECE
    jmp 1b
2:  ret
