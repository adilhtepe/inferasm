# The part of T-SAMPLE in assembly (tests/sample_check.py links it with build/gen.o and build/math.o into a program of its
# own): it sets what the sampler of src/gen.s reads, calls `sample`, and writes what it gives.  Not a part of the engine.
#
# Standard input, a case after the other, all of 32 bits but the state:
#   n, draws, temperature, top_p, min_p, top_k, plain (-G), ban, mode, spec, the random state (64 bits)
#   n logits
#   with mode 1 or 2, n words, 1 = the token may come: mode 1 asks as an answer in JSON does (jc_on), mode 2 as a tool call does
#   with mode 2 also the first byte of each token, n bytes and filling up to 32 bits, and the set of the bytes that may come, 32 bytes
# and n = 0 at the end.  Standard output: for each draw the token (32 bits) and how often the grammar was asked for it (32 bits),
# and behind the draws of a case the random state (64 bits).  Status 1: a register that `sample` has to keep has changed, or the
# token that was chosen was not given to the reader.
.intel_syntax noprefix
.include "defs.inc"
.equ IN_MAX, 256 << 20
.equ OUT_MAX, 64 << 20
.globl _start, n_vocab, dnc_tok, dnc_tgt, dnc_first, dnc_take, tok_piece

.bss
.balign 32
n_vocab: .skip 8
d_out:   .skip 8
d_left:  .skip 8                    # draws of the case
d_may:   .skip 8                    # the tokens that may come
d_set:   .skip 8                    # the first bytes that may come
d_asked: .skip 8
d_took:  .skip 8
in_buf:  .skip IN_MAX
out_buf: .skip OUT_MAX

.text
# What src/zzchat.s has: may token edi come?  They may change what jc_ok and tg_first keep for them.
dnc_tok:
dnc_tgt:
    inc qword ptr [rip+d_asked]
    mov rcx, [rip+d_may]
    mov edi, edi
    mov eax, [rcx+rdi*4]
    mov rcx, -1
    mov rdx, -1
    mov rsi, -1
    mov rdi, -1
    mov r8, -1
    mov r9, -1
    ret
dnc_first:
    mov rsi, [rip+d_set]
    lea rdi, [rip+tg_fs]
    mov ecx, 4
    rep movsq
    ret
dnc_take:                           # the reader of tool calls takes the token,
tok_piece:                          # and that of JSON asks for its bytes: it has none here
    mov edi, edi
    mov [rip+d_took], rdi
    xor edx, edx
    ret

_start:
    lea rbx, [rip+in_buf]
1:  xor edi, edi
    xor eax, eax
    mov rsi, rbx
    mov edx, 1 << 20
    syscall
    test rax, rax
    js fails
    add rbx, rax
    test rax, rax
    jnz 1b
    lea rbx, [rip+in_buf]
    lea rax, [rip+out_buf]
    mov [rip+d_out], rax
.Lcase:
    mov eax, [rbx]
    test eax, eax
    jz .Lend
    mov [rip+n_vocab], rax
    mov rbp, rax
    mov eax, [rbx+4]
    mov [rip+d_left], rax
    mov eax, [rbx+8]
    mov [rip+smp_temp], eax
    mov eax, [rbx+12]
    mov [rip+smp_top_p], eax
    mov eax, [rbx+16]
    mov [rip+smp_min_p], eax
    mov eax, [rbx+20]
    mov [rip+smp_top_k], eax
    mov eax, [rbx+24]
    mov [rip+smp_plain], rax
    movsxd rax, dword ptr [rbx+28]
    mov [rip+ban_id], rax
    mov eax, [rbx+36]
    mov [rip+jc_spec], rax
    mov rax, [rbx+40]
    mov [rip+rng], rax
    mov ecx, [rbx+32]               # the mode
    add rbx, 48
    mov [rip+cur_logits], rbx
    lea rbx, [rbx+rbp*4]
    mov qword ptr [rip+jc_on], 0
    mov qword ptr [rip+tg_on], 0
    test ecx, ecx
    jz 3f
    mov [rip+d_may], rbx
    lea rbx, [rbx+rbp*4]
    mov qword ptr [rip+jc_on], 1
    cmp ecx, 1
    je 3f
    mov qword ptr [rip+jc_on], 0
    mov qword ptr [rip+tg_on], 1
    mov qword ptr [rip+tg_st+TS_ST], 1      # inside a call
    mov [rip+tok_fb], rbx
    lea rbx, [rbx+rbp+3]
    and rbx, -4
    mov [rip+d_set], rbx
    add rbx, 32
3:  cmp qword ptr [rip+d_left], 0
    je .Lstate
    dec qword ptr [rip+d_left]
    mov qword ptr [rip+d_asked], 0
    mov qword ptr [rip+d_took], -1
    push rbx
    mov rbp, 0x1111
    mov r12, 0x2222
    mov r13, 0x3333
    mov r14, 0x4444
    mov r15, 0x5555
    mov rbx, 0x6666
    call sample
    cmp rbx, 0x6666
    jne fails
    cmp rbp, 0x1111
    jne fails
    cmp r12, 0x2222
    jne fails
    cmp r13, 0x3333
    jne fails
    cmp r14, 0x4444
    jne fails
    cmp r15, 0x5555
    jne fails
    pop rbx
    mov rcx, [rip+jc_on]
    or rcx, [rip+tg_on]
    jz 4f
    mov eax, eax
    cmp rax, [rip+d_took]
    jne fails
4:  mov rdi, [rip+d_out]
    mov [rdi], eax
    mov rax, [rip+d_asked]
    mov [rdi+4], eax
    add rdi, 8
    mov [rip+d_out], rdi
    jmp 3b
.Lstate:
    mov rdi, [rip+d_out]
    mov rax, [rip+rng]
    mov [rdi], rax
    add rdi, 8
    mov [rip+d_out], rdi
    jmp .Lcase
.Lend:
    lea rsi, [rip+out_buf]
    mov rbx, [rip+d_out]
5:  mov rdx, rbx
    sub rdx, rsi
    jz 6f
    mov edi, 1
    mov eax, 1
    push rsi
    syscall
    pop rsi
    test rax, rax
    jle fails
    add rsi, rax
    jmp 5b
6:  xor edi, edi
    mov eax, 60
    syscall
fails:
    mov edi, 1
    mov eax, 60
    syscall
