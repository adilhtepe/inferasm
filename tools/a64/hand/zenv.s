src/zenv.s asks an x86 processor what it is (cpuid, xgetbv).  Here the system tells it: in the
vector behind the environment.  The port has one level of kernels, "neon": those of a64/qdot.s
on the private forms, or of a64/qdotf.s on K blocks as the file holds them.

The pool of the port (a64/thread.s) is written by hand and binds its threads for good: the threads
that leave a crowded cpu (src/zzroam.s) are not in it, nor is INFERASM_CPUS.

@x86
s_avx: .asciz "avx"
s_avx2: .asciz "avx2"
s_vnni: .asciz "vnni"
s_avx512: .asciz "avx512"
@=
s_neon:     .asciz "neon"
@x86
    NAMED e_cpu, "inferasm: this processor or system has no AVX with F16C\n"
    NAMED e_isa, "inferasm: INFERASM_ISA must be avx, avx2, vnni or avx512\n", 2
    NAMED e_isahw, "inferasm: INFERASM_ISA asks for instructions this processor does not have\n", 2
@=
    NAMED e_cpu, "inferasm: this processor or system has no ARMv8.2 with atomics, half floats and the dot product\n"
    NAMED e_isa, "inferasm: INFERASM_ISA must be neon\n", 2
@x86
r_p0: .asciz "AVX"
...
r_p4: .asciz "AVX2, AVX-VNNI and AVX-512 with VNNI"
@=
r_p0:       .asciz "ARMv8.2 with the dot product"
@x86
r_k0: .asciz "avx (qdot.s; kfile.inc for the K blocks if the experts stay in the file)"
...
r_k3: .asciz "avx512 (zk_zen4.s, kfile.inc)"
@=
r_k0:       .asciz "neon (qdot.s; qdotf.s for the K blocks if the experts stay in the file)"
@x86
env_start:
    mov r15, rsp
...
1: mov [rip+env_hw], r13
    mov rbx, [r15]
    lea r12, [r15+rbx*8+16]
@=
.equ HW_NEED, 1<<8|1<<10|1<<20      # atomics, half floats in vectors, the dot product
env_start:
    mov r15, rsp
    call init_signals               # (zzinit.s: a container can stop it) before anything that takes time
    mov rbx, [r15]                  # argc
    lea r12, [r15+rbx*8+16]         # the environment
    mov rsi, r12
    xor r13d, r13d
1:  add rsi, 8                      # what the system tells of the machine lies behind it
    cmp qword ptr [rsi-8], 0
    jne 1b
11: mov rax, [rsi]
    add rsi, 16
    cmp rax, 6                      # AT_PAGESZ: 4096, 16384 or 65536
    jne 12f
    mov rcx, [rsi-8]
    mov [rip+page_size], rcx
12: cmp rax, 16                     # AT_HWCAP
    jne 13f
    mov r13, [rsi-8]
13: test rax, rax
    jnz 11b
    and r13d, HW_NEED
    cmp r13d, HW_NEED
    jne .Lnocpu
@x86
    lea rdi, [rip+s_avx]
    call env_eq
    je 21f
...
    lea rsi, [rip+e_isa]
    jmp die
@=
    lea rdi, [rip+s_neon]
    call env_eq
    je 21f
    lea rsi, [rip+e_isa]
    jmp die
@x86
5: mov rax, [rip+env_fisa]
...
7: sub rsp, 128
@=
5:  sub rsp, 128                    # memory: sysinfo, totalram at 32 in units of the dword at 104
@x86
    xor r15d, r15d
    cmp dword ptr [rip+env_maxleaf], 0xb
...
1: xor r12d, r12d
@=
    xor r12d, r12d                  # cpu
@x86
    bts eax, 31
    mov [rbp+R_KEY], eax
    mov word ptr [rbp+R_CLASS], 0
...
4: call env_l3
@=
    mov [rbp+R_KEY], eax            # every cpu counts as a core of its own, and as a full one
    mov word ptr [rbp+R_CLASS], 0
@x86
    jb 1b
    call env_ccd
@=
    jb 1b
@x86
    sub ecx, [rsp+40]
@=
@x86
    mov r14d, 4
    cmp dword ptr [rip+env_maxleaf], 0xb
...
.Lt_thr:
...
1: mov [rip+gn_taup], rax
@=
    mov r14d, 4                     # (not known: four)
.Lt_thr:
    lea rax, [rip+gn_tau]
    lea rdx, [rip+gn_sig]
    mov [rip+gn_taup], rax
@x86
env_l3:
...
.balign 4
env_tau: .float 0.286, 0.252, 0.223, 0.229, 0.229, 0.205, 0.205, 0.205
    .float 0.205, 0.205, 0.205, 0.205, 0.205, 0.205, 0.205
env_sig: .float 0.400, 0.361, 0.368, 0.368, 0.337, 0.337, 0.337
@=
@x86
    lea rsi, [rip+r_p0]
    mov rax, [rip+env_hw]
...
    call out_cstr
@=
    lea rsi, [rip+r_p0]
    call out_cstr
@x86
    lea rsi, [rip+r_k0]
    mov rax, [rip+env_isa]
...
    call out_cstr
@=
    lea rsi, [rip+r_k0]
    call out_cstr
@x86
    cmp qword ptr [rip+env_isa], 0
    je 31f
    cmp qword ptr [rip+env_nnode], 2
    jb 4f
31: mov eax, 1
@=
    mov eax, 1                      # (the private forms of the K blocks)
@x86
    mov rdx, [rip+env_isa]
    test rdx, rdx
    jnz 5f
    lea rsi, [rip+kf_tab_avx]
...
6: mov [rip+env_kf], rcx
@=
    lea rsi, [rip+kf_tab_neon]      # qdot.s on the private forms when the experts are copied,
    test rax, rax                   # else its Q8_0 kernels and the K kernels of qdotf.s
    cmovz rcx, rsi
    mov [rip+env_kp], rax
    mov [rip+env_kf], rcx
@x86
    cmp qword ptr [rip+env_q8p], 0
    je loc_q8_main
...
    jmp loc_next
@=
    jmp loc_q8_main
@x86
    cmp rax, [r9]
    je 1f
@=
@x86
1: cmp qword ptr [rip+env_isa], 3
    jne act_q8
...
    jmp zk_tr8
@=

@x86
    call roam_env                   # INFERASM_CPUS (zzroam.s), then env_var as above
@=
    call env_var
