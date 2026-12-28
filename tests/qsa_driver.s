# The part of T-QSA in assembly (tests/qsa_check.py builds it into a program of its own, with
# the objects of the engine): in main.o the call of linear_at from `inferasm test-linear` goes
# to qsa_test.  Not a part of the engine.
#
# The model file has the tensors full_attn reads for one block (QB) and two of the test's
# own: qsa.rows, raw indexer keys of 128 floats, and qsa.which, for every position the
# number of its row there (u32).  qsa_test reads orders from stdin, in 8-byte words:
#   1 p end              qsa_pool for the tokens p .. end - 1, one after the other
#   2                    writes how many pooled keys (u64) have changed since the last such
#                        order, and their numbers (u64)
#   3                    writes all pooled keys
#   4 n p q..            full_attn for a batch of n tokens at the positions p .., with the
#                        indexer queries q (512 floats a token); writes for every token nsel
#                        (u64), sel, the cos and sin of its angles, its query as it was used
#                        and the scores of all MAX_CTX / 4 pools (all bits set where none
#                        was written)
.include "defs.inc"
.equ QB, 3                          # the block
.equ POOLS, MAX_CTX/4
.macro TENSOR slot, name
.section .rodata
77: .asciz "\name"
.text
    lea rsi, [rip+77b]
    call find_tensor
    lea rcx, [rip+q_lt]
    mov [rcx+\slot*8], rax
.endm
.bss
.balign 64
.lcomm q_lt, 64*8                   # the block's row of the tensor table
.lcomm q_rows, 8
.lcomm q_which, 8
.lcomm q_in, 8
.lcomm q_end, 8
.lcomm q_old, 8                     # the pooled keys as they were at the last order 2
.lcomm q_list, 8
.text
.globl qsa_test
qsa_test:
    TENSOR X_AQ, blk.3.attn_q.weight
    TENSOR X_AK, blk.3.attn_k.weight
    TENSOR X_AV, blk.3.attn_v.weight
    TENSOR X_AO, blk.3.attn_output.weight
    TENSOR X_AQN, blk.3.attn_q_norm.weight
    TENSOR X_AKN, blk.3.attn_k_norm.weight
    TENSOR X_HFN, blk.3.attn_k_norm.weight      # (full_attn only reads ahead there)
    TENSOR X_IQP, blk.3.indexer.q_proj.weight
    TENSOR X_IKP, blk.3.indexer.k_proj.weight
    TENSOR X_IQN, blk.3.indexer.q_norm.weight
    TENSOR X_IKN, blk.3.indexer.k_norm.weight
    TENSOR 62, qsa.rows
    mov rax, [rax+T_DATA]
    mov [rip+q_rows], rax
    TENSOR 63, qsa.which
    mov rax, [rax+T_DATA]
    mov [rip+q_which], rax
    lea rax, [rip+q_lt]
    mov [rip+cur_lt], rax
    mov qword ptr [rip+cur_il], QB
    mov qword ptr [rip+cur_co], QB*8
    mov edi, MAX_CTX*1024           # the caches of the block, as model_init allocates them
    call alloc
    mov [rip+st_a+QB*8], rax
    mov edi, MAX_CTX*1024
    call alloc
    mov [rip+st_b+QB*8], rax
    mov edi, 32*128*4
    call alloc
    mov [rip+st_r+QB*8], rax
    mov edi, POOLS*512
    call alloc
    mov [rip+st_p+QB*8], rax
    mov edi, 2*TMAX*POOLS*4+TMAX*2048
    call alloc
    mov [rip+q_scores], rax
    mov rdi, TMAX*WS_SIZE
    call alloc
    mov [rip+ws_base], rax
    mov edi, POOLS*512
    call alloc
    mov [rip+q_old], rax
    mov edi, POOLS*8+8
    call alloc
    mov [rip+q_list], rax
    xor ecx, ecx                    # every token belongs to the first sequence
    lea rax, [rip+mcx]
    lea rdx, [rip+tk_cx]
1:  mov [rdx+rcx*8], rax
    inc ecx
    cmp ecx, TMAX
    jb 1b
    mov edi, 1 << 24
    call alloc
    mov [rip+q_in], rax
    mov rbx, rax
2:  xor eax, eax                    # all of stdin
    xor edi, edi
    mov rsi, rbx
    mov edx, 1 << 20
    syscall
    test rax, rax
    js bad
    jz 3f
    add rbx, rax
    jmp 2b
3:  mov [rip+q_end], rbx
    mov rbx, [rip+q_in]             # rbx = the next word
next:
    cmp rbx, [rip+q_end]
    jae 9f
    mov rax, [rbx]
    add rbx, 8
    cmp rax, 1
    je pools
    cmp rax, 2
    je changed
    cmp rax, 3
    je keys
    cmp rax, 4
    je pass
bad:
    mov edi, 3
    mov eax, SYS_exit
    syscall
9:  call out_flush
    jmp exit_ok

# The raw key of position rax -> rdi (128 floats).  Clobbers rax, rcx, rsi, rdi.
raw_key:
    mov rcx, [rip+q_which]
    mov esi, [rcx+rax*4]
    shl rsi, 9
    add rsi, [rip+q_rows]
    mov ecx, 64
    rep movsq
    ret

pools:
    mov r14, [rbx]
    mov r15, [rbx+8]
    add rbx, 16
    mov qword ptr [rip+bt], 1
1:  cmp r14, r15
    jae next
    mov rbp, [rip+ws_base]
    mov [rip+tk_pos], r14
    mov rax, r14
    lea rdi, [rbp+O_kr]
    call raw_key
    xor r12d, r12d
    push r14
    push r15
    call qsa_pool
    pop r15
    pop r14
    inc r14
    jmp 1b

changed:
    mov rsi, [rip+st_p+QB*8]
    mov rdi, [rip+q_old]
    mov rdx, [rip+q_list]
    xor r8d, r8d                    # pool
    xor r9d, r9d                    # changed
1:  vxorps ymm0, ymm0, ymm0
    xor ecx, ecx
2:  vmovups ymm1, [rsi+rcx]
    vxorps ymm2, ymm1, [rdi+rcx]
    vorps ymm0, ymm0, ymm2
    vmovups [rdi+rcx], ymm1
    add ecx, 32
    cmp ecx, 512
    jb 2b
    vptest ymm0, ymm0
    jz 3f
    inc r9
    mov [rdx+r9*8], r8
3:  add rsi, 512
    add rdi, 512
    inc r8
    cmp r8, POOLS
    jb 1b
    vzeroupper
    mov [rdx], r9
    mov rsi, rdx
    lea rdx, [r9*8+8]
    call write_all
    jmp next

keys:
    mov rsi, [rip+st_p+QB*8]
    mov edx, POOLS*512
    call write_all
    jmp next

pass:
    mov r13, [rbx]                  # tokens
    mov r14, [rbx+8]                # position of the first
    add rbx, 16
    mov [rip+bt], r13
    lea r15, [r14-32]               # the raw keys of the 32 positions before, as qsa_pool
1:  inc r15                         # has left them in their ring
    cmp r15, r14
    jge 2f
    test r15, r15
    js 1b
    mov rdi, r15
    and edi, 31
    shl edi, 9
    add rdi, [rip+st_r+QB*8]
    mov rax, r15
    push rdi
    call raw_key
    pop rsi
    mov ecx, 128
    call f16_round
    jmp 1b
2:  mov rbp, [rip+ws_base]
    xor r12d, r12d
3:  lea rax, [r14+r12]
    lea rdx, [rip+tk_pos]
    mov [rdx+r12*8], rax
    lea rdi, [rbp+O_xm]             # x = the raw key, the query, 0
    call raw_key
    mov rsi, rbx
    mov ecx, 256
    rep movsq
    mov rbx, rsi
    mov ecx, (2048-640)/2
    xor eax, eax
    rep stosq
    lea rdi, [rbp+O_sel]            # nothing of the pass before stays
    mov ecx, SEL_MAX
    mov eax, -1
    rep stosd
    mov qword ptr [rbp+O_nsel], -1
    add rbp, WS_SIZE
    inc r12
    cmp r12, r13
    jb 3b
    mov rdi, [rip+q_scores]
    imul rcx, r13, POOLS
    mov eax, -1
    rep stosd
    push rbx
    push r13
    call full_attn
    pop r13
    pop rbx
    vzeroupper
    mov rbp, [rip+ws_base]
    xor r12d, r12d
4:  lea rsi, [rbp+O_nsel]
    mov edx, 8
    call write_all
    lea rsi, [rbp+O_sel]
    mov edx, SEL_MAX*4
    call write_all
    lea rsi, [rbp+O_rope_cs]
    mov edx, 64*4
    call write_all
    lea rsi, [rbp+O_iq]
    mov edx, 512*4
    call write_all
    imul rsi, r12, POOLS*4
    add rsi, [rip+q_scores]
    mov edx, POOLS*4
    call write_all
    add rbp, WS_SIZE
    inc r12
    cmp r12, r13
    jb 4b
    jmp next
