# The part of T-LONG in assembly (tests/long_check.py links it with the tokenizer's objects of a build into a
# program of its own).  Not a part of the engine.
#
#   long_driver <vocabulary.gguf> <file>        the file holds pieces, each its length (u32) and its bytes, and a
#       length 0 at the end: every piece is merged by bpe_piece (tok.s, through tok_bpe) and by bpe_long
#       (zzlong.s).  Status 0 when all have the same ids and bpe_long keeps its contract; else the number of the
#       first piece that has not on standard output, what is wrong, and status 1.
#   long_driver <vocabulary.gguf> <file> <any>  the file is a text: its ids, as u32, on standard output
.intel_syntax noprefix
.include "defs.inc"
.equ ROOM, 1 << 20                  # ids of a piece
.globl _start, hp_tok

.section .rodata
s_nl:   .asciz "\n"
s_ids:  .asciz " other ids\n"
s_n:    .asciz " another number of ids\n"
s_regs: .asciz " a register or the room\n"
s_more: .asciz " ids behind the end of the room\n"

.bss
.balign 8
d_at:   .skip 8                     # the piece at hand
d_num:  .skip 8                     # and its number
d_n:    .skip 8                     # ids of bpe_piece
d_len:  .skip 8                     # bytes of the file
d_room: .skip 8                     # the room bpe_long gets
d_one:  .skip ROOM*4 + 64
d_two:  .skip ROOM*4 + 64

.text
# The stand-in for hp_tok (zhparam.s), which reads the name of the tokenizer and goes on as find_kv.
hp_tok:
    jmp find_kv

_start:
    mov rbx, [rsp]                  # argc
    lea rbp, [rsp+8]
    mov rdi, [rbp+8]
    call gguf_load
    call tok_init
    mov qword ptr [rip+tk_kind], TK_QWEN2   # no piece is taken whole
    mov rdi, [rbp+16]
    call map_file
    mov [rip+d_at], rax
    mov [rip+d_len], rdx
    cmp rbx, 3
    ja .Ltext
.Lpiece:
    mov rsi, [rip+d_at]
    mov edx, [rsi]
    test edx, edx
    jz exit_ok
    add rsi, 4
    lea rdi, [rip+d_one]
    mov ecx, ROOM
    call tok_bpe
    mov [rip+d_n], rax
    mov rcx, [rip+d_num]            # every fourth piece gets less room than it needs
    test ecx, 3
    mov ecx, ROOM
    jnz 1f
    mov rcx, rax
    shr rcx, 1
    inc rcx
1:  mov [rip+d_room], rcx
    mov r15, rcx
    lea r14, [rip+d_two]
    mov dword ptr [r14+rcx*4], 0x5a5a5a5a
    mov r12, [rip+d_at]
    mov r13d, [r12]
    add r12, 4
    mov ebx, 0x1234567
    mov ebp, 0x2345678
    call bpe_long
    lea rsi, [rip+s_regs]
    cmp ebx, 0x1234567
    jne .Lbad
    cmp ebp, 0x2345678
    jne .Lbad
    mov rax, [rip+d_at]
    mov ecx, [rax]
    cmp r13, rcx
    jne .Lbad
    add rax, 4
    cmp r12, rax
    jne .Lbad
    lea rax, [rip+d_two]
    mov rcx, r14
    sub rcx, rax
    shr rcx, 2                      # the ids
    lea rdx, [rcx+r15]
    cmp rdx, [rip+d_room]
    jne .Lbad
    lea rsi, [rip+s_more]
    mov rdx, [rip+d_room]
    cmp dword ptr [rax+rdx*4], 0x5a5a5a5a
    jne .Lbad
    lea rsi, [rip+s_n]
    mov r8, [rip+d_n]
    cmp r8, rdx
    cmova r8, rdx
    cmp r8, rcx
    jne .Lbad
    lea rsi, [rip+s_ids]
    lea rdx, [rip+d_one]
    xor edi, edi
2:  cmp rdi, rcx
    jae 3f
    mov r8d, [rax+rdi*4]
    cmp r8d, [rdx+rdi*4]
    jne .Lbad
    inc rdi
    jmp 2b
3:  mov rax, [rip+d_at]
    mov ecx, [rax]
    lea rax, [rax+rcx+4]
    mov [rip+d_at], rax
    inc qword ptr [rip+d_num]
    jmp .Lpiece
.Lbad:
    mov rbx, rsi
    mov rax, [rip+d_num]
    call out_u64
    mov rsi, rbx
    call out_cstr
    lea rsi, [rip+s_nl]
    jmp die

.Ltext:
    mov rdi, [rip+d_len]
    lea rdi, [rdi*4+64]
    call alloc
    mov rbx, rax
    mov rdi, rax
    mov rsi, [rip+d_at]
    mov rdx, [rip+d_len]
    mov rcx, rdx
    call tok_bpe
    mov rsi, rbx
    lea rdx, [rax*4]
    call write_all
    jmp exit_ok
