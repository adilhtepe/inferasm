# The part of T-FEW in assembly (tests/few_check.py builds it into a program of its own, with
# the objects of the engine): in main.o the call of linear_at from `inferasm test-linear` goes
# to few_test.  Not a part of the engine.
.include "defs.inc"
.section .rodata
n_x:    .asciz "x"
n_gi:   .asciz "router"
n_gis:  .asciz "sgate"
n_ge:   .asciz "gate_exps"
n_ue:   .asciz "up_exps"
n_de:   .asciz "down_exps"
n_gs:   .asciz "gate_sh"
n_us:   .asciz "up_sh"
n_ds:   .asciz "down_sh"
.bss
.lcomm h_il, 8
.macro SLOT name, at                # the tensor of the current block at place \at of its table
    lea rsi, [rip+\name]
    call find_tensor
    mov rdx, [rip+cur_lt]
    mov [rdx+\at*8], rax
.endm
.text
# Writes the id of the weights before and after few_start, then runs ffn as the blocks 0, 39
# and 40 (the draft block) on the FEW_BT rows of the tensor "x" and writes for every block and
# token top_i, top_w, moe, bo and eg (the products of gate and up, a row for each rank), and
# behind the tokens of a block ex_cnt (how many tokens have each expert computed).  Before
# every block the rows of eg are 2, those of eu 3 and those of exs (what the experts give) no
# numbers: a row that ffn does not compute stays so, and one that it sums unread shows in moe.
# Ends the program.
.globl few_test
few_test:
    lea rsi, [rip+gguf_id]
    mov edx, 8
    call write_all
    call few_start
    lea rsi, [rip+gguf_id]
    mov edx, 8
    call write_all
    mov rdi, FEW_BT*WS_SIZE
    call alloc
    mov [rip+ws_base], rax
    mov qword ptr [rip+bt], FEW_BT
    xor r13d, r13d
1:  mov [rip+h_il], r13
    call set_block
    SLOT n_gi, X_FGI
    SLOT n_gis, X_FGIS
    SLOT n_ge, X_FGE
    SLOT n_ue, X_FUE
    SLOT n_de, X_FDE
    SLOT n_gs, X_FGS
    SLOT n_us, X_FUS
    SLOT n_ds, X_FDS
    SLOT n_gi, X_NEXT               # what ffn has fetched for the next block: a tensor that is
                                    # not of floats, so nothing
    mov [rip+g_tab+16], rax
    lea rsi, [rip+n_x]
    call find_tensor
    mov rsi, [rax+T_DATA]
    mov rdi, [rip+ws_base]
    mov r8d, FEW_BT
4:  xor ecx, ecx
5:  mov eax, [rsi+rcx*4]
    mov [rdi+rcx*4+O_xm], eax
    inc rcx
    cmp rcx, 2048
    jb 5b
    add rsi, 2048*4
    add rdi, WS_SIZE
    dec r8d
    jnz 4b
    mov rdi, [rip+ws_base]
    mov r8d, FEW_BT
55: xor ecx, ecx
56: mov dword ptr [rdi+rcx*4+O_eg], 0x40000000
    mov dword ptr [rdi+rcx*4+O_eu], 0x40400000
    inc rcx
    cmp rcx, 8*512
    jb 56b
    xor ecx, ecx
57: mov dword ptr [rdi+rcx*4+O_exs], 0x7fc00000
    inc rcx
    cmp rcx, 8*2048
    jb 57b
    add rdi, WS_SIZE
    dec r8d
    jnz 55b
    call ffn
    mov rbx, [rip+ws_base]
    mov r12d, FEW_BT
6:  lea rsi, [rbx+O_top_i]
    mov edx, 32
    call write_all
    lea rsi, [rbx+O_top_w]
    mov edx, 32
    call write_all
    lea rsi, [rbx+O_moe]
    mov edx, 2048*4
    call write_all
    lea rsi, [rbx+O_bo]
    mov edx, 2048*4
    call write_all
    lea rsi, [rbx+O_eg]
    mov edx, 8*512*4
    call write_all
    add rbx, WS_SIZE
    dec r12d
    jnz 6b
    lea rsi, [rip+ex_cnt]
    mov edx, 256*4
    call write_all
    mov r13, [rip+h_il]
    cmp r13, 40
    je 8f
    test r13, r13
    mov r13d, 40
    jnz 1b
    mov r13d, 39
    jmp 1b
8:  mov eax, SYS_exit
    xor edi, edi
    syscall
