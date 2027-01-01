# T-TOPO: a machine that is not there.  tests/topo_check.py puts these routines in the place of the
# cpuid, xgetbv and syscall instructions of src/zenv.s, t_done in the place of its jump to ver_env,
# and t_begin in that of its jumps to _start.  The machine comes from standard input, all of it before the first answer: the numbers below,
# then the leaves of CPUID (7 x u32: cpu or -1 for all, leaf, subleaf or -1, eax, ebx, ecx, edx),
# then the tensors of a model (6 x u64: type, four dimensions, 1 or 2 for the lookup tables).
# What the description does not have ends the program with status 99, a call of the system that
# zenv.s is not known to make with 98.
.include "defs.inc"
.equ M_AFF, 0                       # what getaffinity returns
.equ M_SYS, 8                       # what sysinfo returns
.equ M_RAM, 16                      # the memory, in units of
.equ M_UNIT, 24                     # so many bytes
.equ M_XCR, 32                      # the state the system keeps (xgetbv)
.equ M_MASK, 40                     # the cpus the process may run on (256 bits)
.equ M_SET, 72                      # and those it can be put on
.equ M_NODE, 104                    # the memory node of each (u32)
.equ M_PIN, 1128                    # threads to bind
.equ M_NT, 1136                     # tensors
.equ M_NL, 1144                     # leaves
.equ M_LEAF, 1152
.globl t_sys, t_cpuid, t_xgetbv, t_done, t_begin
.bss
.balign 16
m:      .skip 1 << 20
m_n:    .skip 8
cur:    .skip 8                     # the cpu the program is on
back:   .skip 8                     # 1: it may run on all its cpus again
bind:   .skip 8                     # 1: env_pin runs
bound:  .skip 8                     # the cpu it asked for + 1
.text
w_cost: .asciz "costs:     "
w_gain: .asciz "gain"
w_env:  .asciz "env"
w_mix:  .asciz "mixed"
w_back: .asciz "\nback:      "
w_test: .asciz "\nlocalize:  "
w_pin:  .asciz "\nbound:     "
w_pol:  .asciz "\nchoice:    "
w_kern: .asciz "\ntable:     "
w_k:    .asciz "none"
w_kx:   .asciz "no table"
w_k0:   .asciz "avx"
w_k1:   .asciz "avx2"
w_k2:   .asciz "vnni"
w_k3:   .asciz "avx512"
w_nl:   .asciz "\n"
w_kept: .asciz "\nkept:      "
w_xor:  .asciz "\nadded:     "
w_args: .asciz "arguments: "
w_envs: .asciz "\nafter:     "

load:                               # keeps every register, but the first time: nobody promises a program zeros
    cmp qword ptr [rip+m_n], 0
    jne 2f
    push rax
    push rcx
    push rdx
    push rsi
    push rdi
    push r11
1:  xor eax, eax
    xor edi, edi
    lea rsi, [rip+m]
    add rsi, [rip+m_n]
    mov edx, 1 << 20
    sub rdx, [rip+m_n]
    syscall
    test rax, rax
    jle 3f
    add [rip+m_n], rax
    jmp 1b
3:  xor ecx, ecx                    # it begins on the first cpu it may run on
4:  bt [rip+m+M_MASK], ecx
    jc 5f
    inc ecx
    cmp ecx, 256
    jb 4b
    xor ecx, ecx
5:  mov [rip+cur], rcx
    pop r11
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rax
    mov r8, 0x5a5a5a5a5a5a5a5a      # (r15 is in use by then)
    mov rbx, r8
    mov rbp, r8
    mov r9, r8
    mov r10, r8
    mov r12, r8
    mov r13, r8
    mov r14, r8
2:  ret

t_xgetbv:
    pushfq
    call load
    test ecx, ecx
    jnz unknown
    mov eax, [rip+m+M_XCR]
    xor edx, edx
    popfq
    ret

unknown:
    mov edi, 99
    jmp quit
other:
    mov edi, 98
quit:
    mov eax, 231
    syscall

t_cpuid:                            # changes what cpuid changes: no flag
    pushfq
    call load
    push rsi
    push rdi
    lea rsi, [rip+m+M_LEAF]
    mov rdi, [rip+m+M_NL]
1:  test rdi, rdi
    jz unknown
    cmp [rsi+4], eax
    jne 3f
    cmp dword ptr [rsi+8], -1
    je 2f
    cmp [rsi+8], ecx
    jne 3f
2:  mov edx, [rsi]
    cmp edx, -1
    je 4f
    cmp edx, [rip+cur]
    je 4f
3:  add rsi, 28
    dec rdi
    jmp 1b
4:  mov eax, [rsi+12]
    mov ebx, [rsi+16]
    mov ecx, [rsi+20]
    mov edx, [rsi+24]
    pop rdi
    pop rsi
    popfq
    ret

t_sys:                              # rax, rcx and r11 do not survive, as with the instruction; the flags do
    pushfq
    call load
    push rsi
    push rdi
    cmp eax, 204
    je s_get
    cmp eax, 203
    je s_set
    cmp eax, 309
    je s_cpu
    cmp eax, 99
    jne other
    mov rdx, rdi                    # sysinfo: 112 bytes
    mov ecx, 14
    mov rax, 0x5a5a5a5a5a5a5a5a
    rep stosq
    mov rdi, rdx
    mov rcx, [rip+m+M_RAM]
    mov [rdi+32], rcx
    mov ecx, [rip+m+M_UNIT]
    mov [rdi+104], ecx
    lea rdi, [rsp-2048]             # what lies below the stack is no zero
    mov ecx, 256
    mov rax, 0x5a5a5a5a5a5a5a5a
    rep stosq
    mov rax, [rip+m+M_SYS]
s_end:
    mov rcx, 0x5a5a5a5a5a5a5a5a
    mov r11, rcx
    pop rdi
    pop rsi
    popfq
    ret
s_get:
    or rdi, rdi
    jnz other
    cmp rsi, 32
    jne other
    mov rax, [rip+m+M_AFF]
    test rax, rax
    jle s_end
    mov rdi, rdx
    lea rsi, [rip+m+M_MASK]
    mov rcx, rax
    rep movsb
    jmp s_end
s_set:
    or rdi, rdi
    jnz other
    cmp rsi, 32
    jne other
    xor ecx, ecx                    # the lowest cpu of the mask, and whether it is the only one
    or rdi, -1
    xor esi, esi
1:  bt [rdx], ecx
    jnc 2f
    inc esi
    test rdi, rdi
    jns 2f
    mov edi, ecx
2:  inc ecx
    cmp ecx, 256
    jb 1b
    test esi, esi
    jz other
    cmp qword ptr [rip+bind], 0
    jne 5f
    mov qword ptr [rip+back], 1     # all of them?
    xor ecx, ecx
3:  mov rax, [rdx+rcx*8]
    lea r11, [rip+m+M_MASK]
    cmp rax, [r11+rcx*8]
    je 4f
    mov qword ptr [rip+back], 0
4:  inc ecx
    cmp ecx, 4
    jb 3b
    cmp esi, 1
    je 6f
    xor eax, eax
    cmp qword ptr [rip+back], 1
    je s_end
    jmp other
5:  cmp esi, 1
    jne other
    inc rdi
    mov [rip+bound], rdi
    xor eax, eax
    jmp s_end
6:  mov rax, -22                    # EINVAL: a cpu that is not at work
    bt [rip+m+M_SET], edi
    jnc s_end
    mov [rip+cur], rdi
    xor eax, eax
    jmp s_end
s_cpu:
    mov rcx, [rip+cur]
    mov [rdi], ecx
    lea rax, [rip+m+M_NODE]
    mov ecx, [rax+rcx*4]
    mov [rsi], ecx
    xor eax, eax
    jmp s_end

number:                             # rax and a blank
    call out_u64
    mov al, ' '
    jmp out_char

# What `inferasm env` does not say: the costs -s gain counts with, whether the process has its
# cpus back, the cpu of every thread, and what follows for the model (env_policy).
t_done:
    lea rsi, [rip+w_cost]
    call out_cstr
    lea rsi, [rip+w_mix]
    mov rax, [rip+gn_taup]
    mov rcx, [rip+gn_sigp]
    lea rdx, [rip+gn_tau]
    cmp rax, rdx
    jne 1f
    lea rdx, [rip+gn_sig]
    cmp rcx, rdx
    jne 2f
    lea rsi, [rip+w_gain]
    jmp 2f
1:  lea rdx, [rip+env_tau]
    cmp rax, rdx
    jne 2f
    lea rdx, [rip+env_sig]
    cmp rcx, rdx
    jne 2f
    lea rsi, [rip+w_env]
2:  call out_cstr
    lea rsi, [rip+w_back]
    call out_cstr
    mov rax, [rip+back]
    call out_u64
    lea rsi, [rip+w_test]
    call out_cstr
    mov rax, [rip+env_test]
    call out_u64
    lea rsi, [rip+w_pin]
    call out_cstr
    mov qword ptr [rip+bind], 1
    mov rax, [rip+m+M_PIN]
    mov [rip+pool_n], rax
    xor ebx, ebx
3:  cmp rbx, [rip+m+M_PIN]
    jae 4f
    mov qword ptr [rip+bound], 0
    mov rdi, rbx
    call env_pin
    mov rax, [rip+bound]
    call number
    inc rbx
    jmp 3b
4:  mov rax, [rip+m+M_NT]           # the tensors of the model
    mov [rip+n_tensors], rax
    imul rsi, [rip+m+M_NL], 28
    lea rdx, [rip+m+M_LEAF]
    add rsi, rdx
    lea rdi, [rip+tensors]
    xor ecx, ecx
5:  cmp rcx, [rip+m+M_NT]
    jae 8f
    mov rax, [rsi]
    mov [rdi+T_TYPE], eax
    mov rax, [rsi+8]
    mov [rdi+T_DIMS], rax
    mov rax, [rsi+16]
    mov [rdi+T_DIMS+8], rax
    mov rax, [rsi+24]
    mov [rdi+T_DIMS+16], rax
    mov rax, [rsi+32]
    mov [rdi+T_DIMS+24], rax
    cmp qword ptr [rsi+40], 1
    jb 7f
    ja 6f
    mov [rip+g_tab], rdi
    jmp 7f
6:  mov [rip+g_tab+40], rdi
7:  add rsi, 48
    add rdi, 1 << T_SHIFT
    inc rcx
    jmp 5b
8:  mov r8, 0x5a5a5a5a5a5a5a5a      # env_policy keeps every register
    mov rax, r8
    mov rbx, r8
    mov rcx, r8
    mov rdx, r8
    mov rsi, r8
    mov rdi, r8
    mov rbp, r8
    mov r9, r8
    mov r10, r8
    mov r11, r8
    mov r12, r8
    mov r13, r8
    mov r14, r8
    mov r15, r8
    call env_policy
    push rax
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    push rbp
    push r8
    push r9
    push r10
    push r11
    push r12
    push r13
    push r14
    push r15
    xor ebx, ebx                    # those that are as they were
    mov ecx, 15
    mov rdx, 0x5a5a5a5a5a5a5a5a
81: pop rax
    cmp rax, rdx
    jne 82f
    inc ebx
82: dec ecx
    jnz 81b
    lea rsi, [rip+w_kept]
    call out_cstr
    mov rax, rbx
    call number
    mov rax, [rip+env_done]
    call number
    lea rsi, [rip+w_xor]
    call out_cstr
    movzx eax, byte ptr [rip+env_xmask]
    call number
    mov rax, [rip+env_xmask]
    cmp rax, [rip+env_xmask+8]
    sete al
    movzx eax, al
    call number
    lea rsi, [rip+w_pol]
    call out_cstr
    mov rax, [rip+env_sall]
    call number
    mov rax, [rip+env_sexp]
    call number
    mov rax, [rip+env_expcopy]
    call number
    mov rax, [rip+env_kp]
    call number
    mov rax, [rip+env_q8p]
    call number
    mov rax, [rip+env_ahead]
    call number
    lea rsi, [rip+w_kern]
    call out_cstr
    mov rax, [rip+env_kf]
    lea rsi, [rip+w_kx]
    lea rcx, [rip+w_k]
    test rax, rax
    cmovz rsi, rcx
    lea rcx, [rip+w_k0]
    lea rdx, [rip+kf_tab_avx]
    cmp rax, rdx
    cmove rsi, rcx
    lea rcx, [rip+w_k1]
    lea rdx, [rip+kf_tab_avx2]
    cmp rax, rdx
    cmove rsi, rcx
    lea rcx, [rip+w_k2]
    lea rdx, [rip+kf_tab_vnni]
    cmp rax, rdx
    cmove rsi, rcx
    lea rcx, [rip+w_k3]
    lea rdx, [rip+kf_tab_avx512]
    cmp rax, rdx
    cmove rsi, rcx
    call out_cstr
    lea rsi, [rip+w_nl]
    call out_cstr
    jmp ver_env

# In the place of _start: the stack env_start made, each word of it where the system puts it: the
# arguments, whether a 0 is behind them, how many variables follow, whether the two words behind
# their 0 are 0, and the distance of the stack pointer from a border of 16 bytes.
t_begin:
    mov r12, rsp
    lea rsi, [rip+w_args]
    call out_cstr
    mov r13, [r12]
    lea r14, [r12+8]
    mov rax, r13
    call number
1:  test r13, r13
    jz 2f
    mov rsi, [r14]
    call out_cstr
    mov al, ' '
    call out_char
    add r14, 8
    dec r13
    jmp 1b
2:  lea rsi, [rip+w_envs]
    call out_cstr
    mov rax, [r14]
    call number
    xor ebx, ebx
3:  add r14, 8
    mov rsi, [r14]
    test rsi, rsi
    jz 4f
    inc ebx
    jmp 3b
4:  mov rax, rbx
    call number
    mov rax, [r14+8]
    call number
    mov rax, [r14+16]
    call number
    mov eax, r12d
    and eax, 15
    call number
    lea rsi, [rip+w_nl]
    call out_cstr
    jmp exit_ok
