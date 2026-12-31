# The part of T-SCHEMA in assembly (tests/schema_check.py builds it into a program of its own):
# src/zzzschema.s with the reader of JSON of gen.o, and nothing of a model.  Not a part of the
# engine.
#
# It reads all of its standard input, lines of these forms, and answers each with a line:
#   S<schema>          the schema for the lines behind it.  "ok", or "no " and what is wrong
#   A<schema>          the same for the lines behind it, but what is asked about there are the arguments of a call of a
#                      tool with this schema, through the reader of calls (src/zzcall.s): jt_byte in the place of
#                      sb_byte, jt_tok of sb_tok and so on.  "ok", or "no": they would be held to the types only
#   B<schema>          as A, but the tool is the third of four: behind one that has a schema and one whose schema cannot be
#                      kept to, and before another of those
#   T<bytes in hex>    is this text an answer?  the number of bytes that may come, and 1 when the
#                      answer may end behind the last of them, else 0
#   P<seed> <bytes in hex>   the same, in tokens of 1 to 8 bytes, through sb_tok and sb_take
#   V<how> <bytes in hex>    behind this text the tokens of a vocabulary are asked about, one after the other as
#                      the sampler does: all of one byte (behind the others when how has 1), all of two, and
#                      each of those with one of four bytes behind it; with 4 in how there are none of one byte.  Six numbers: the tokens of one byte that
#                      may come, the bytes that may come, the longer tokens that may come, those that may when each
#                      is asked about as if it were the first (all of them only when how has 2), the ones taken
#                      that are none of these, and the steps made
#   R<seed> <most>     an answer drawn at random from the bytes that may come: "end", "long" (more
#                      than <most> bytes) or "stuck" (no byte may come), a blank, the text in hex
.include "defs.inc"
.equ IN_MAX, 64 << 20
.equ OUT_MAX, 1 << 20
.equ R_VOC, 256 + 5*65536

.bss
.lcomm r_in, 8
.lcomm r_n, 8
.lcomm r_out, OUT_MAX
.lcomm r_text, OUT_MAX/4
.lcomm r_seed, 8
.lcomm r_piece, 8                   # the token 1 of P: its bytes,
.lcomm r_len, 8                     # and how many
.lcomm r_how, 8                     # V, or 0: r_piece and r_len are the token,
.lcomm r_tok, 8                     # its bytes,
.lcomm r_sum, 48                    # the numbers
.lcomm r_may, R_VOC                 # and what was said of each
.balign 8
n_vocab:    .skip 8                 # R_VOC, or 0
dnc_types:  .skip 8                 # 0: each token is text
dh_form:    .skip 8                 # A: 1, the calls of Qwen3 (what else src/zzcall.s asks of the server is 0, too)
hy_on:      .skip 8
id_tc:      .skip 4
id_etc:     .skip 4
r_tab:      .skip TG_NOFF + 64      # A, B: the table with its tools
.lcomm r_args, 8                    # the last schema was that of a tool
.lcomm r_bad, 8                     # the last schema was refused: there are no answers

.section .rodata
r_ok:       .asciz "ok"
r_call:     .ascii "{\"name\": \"f\", \"arguments\": "
.equ R_CALL, . - r_call
r_no:       .asciz "no "
r_odd:      .asciz "another tool of the list is held, or not"
r_good:     .asciz "{\"type\": \"object\", \"properties\": {\"q\": {\"enum\": [\"x\", 1]}, \"r\": {\"$ref\": \"#/properties/q\"}}}"
r_broken:   .asciz "{\"type\": \"object\", \"properties\": {\"q\": {\"enum\": [\"y\", 2]}, \"r\": {\"$ref\": \"#/no\"}}}"
r_end:      .asciz "end "
r_long:     .asciz "long "
r_stuck:    .asciz "stuck "
r_often:    .asciz "\"}],:"             # what ends something is drawn as often as all other bytes
r_hex:      .ascii "0123456789abcdef"

.text
.globl _start
_start:
    mov edi, IN_MAX+16
    call alloc
    mov [rip+r_in], rax
    xor ebx, ebx
1:  mov rsi, [rip+r_in]
    add rsi, rbx
    mov rdx, IN_MAX
    sub rdx, rbx
    xor edi, edi
    mov eax, 0                      # read
    syscall
    test rax, rax
    jle 2f
    add rbx, rax
    jmp 1b
2:  add rbx, [rip+r_in]
    mov [rip+r_n], rbx              # the end
    mov rax, [rip+r_in]
    mov [rip+tok_fb], rax           # (sb_first makes no table of a vocabulary)
    mov r12, rax                    # r12 = the line
3:  cmp r12, [rip+r_n]
    jae 9f
    mov r13, r12                    # r13 = its end
4:  cmp byte ptr [r13], 10
    je 5f
    inc r13
    jmp 4b
5:  mov byte ptr [r13], 0
    lea rdi, [rip+r_out]
    mov al, [r12]
    inc r12
    cmp al, 'S'
    je r_schema
    mov ecx, 1
    cmp al, 'A'
    je r_tool
    mov ecx, 4
    cmp al, 'B'
    je r_tool
    lea rsi, [rip+r_no]
    cmp qword ptr [rip+r_bad], 0
    je 6f
    call r_str
    jmp r_next
6:  cmp al, 'T'
    je r_try
    cmp al, 'P'
    je r_pieces
    cmp al, 'R'
    je r_draw
    cmp al, 'V'
    je r_vocab
r_next:                             # rdi = the end of the answer
    mov byte ptr [rdi], 10
    lea rsi, [rip+r_out]
    lea rdx, [rdi+1]
    sub rdx, rsi
    call r_write
    lea r12, [r13+1]
    jmp 3b
9:  xor edi, edi
    mov eax, SYS_exit
    syscall

r_write:
1:  mov edi, 1
    mov eax, SYS_write
    syscall
    test rax, rax
    jle 2f
    add rsi, rax
    sub rdx, rax
    jnz 1b
2:  ret

r_str:                              # the text rsi to rdi
1:  mov al, [rsi]
    test al, al
    jz 2f
    mov [rdi], al
    inc rsi
    inc rdi
    jmp 1b
2:  ret

r_schema:
    mov qword ptr [rip+r_args], 0
    push rdi
    mov rsi, r12
    call sb_open
    pop rdi
    mov [rip+r_bad], rax
    lea rsi, [rip+r_ok]
    test rax, rax
    jz 1f
    push rax
    lea rsi, [rip+r_no]
    call r_str
    pop rsi
1:  call r_str
    jmp r_next

r_tool:                             # rcx = how many tools
    push rdi
    push rbx
    push r14
    mov r14, rcx
    mov qword ptr [rip+r_args], 1
    mov qword ptr [rip+sb_on], 0
    mov qword ptr [rip+dh_form], 1
    mov qword ptr [rip+tg_on], 1
    lea rax, [rip+r_tab]
    mov [rip+tg_tab], rax
    mov [rip+tg_nt], r14
    mov dword ptr [rax+TG_NOFF], 0x67666564     # "defg"
    xor ebx, ebx                    # rbx = the place of f
    mov ecx, 2
    cmp r14, 1
    je 2f
    mov ebx, 2
    xor ecx, ecx
    mov dword ptr [rax+64], 2
    mov dword ptr [rax+64+4], 1
    mov dword ptr [rax+32], 1
    mov dword ptr [rax+32+4], 1
    mov dword ptr [rax+96], 3
    mov dword ptr [rax+96+4], 1
2:  mov [rax], ecx                  # where its name lies
    mov dword ptr [rax+4], 1
    mov rdi, r14
    call sa_begin
    cmp r14, 1
    je 3f
    lea rsi, [rip+r_good]
    xor edi, edi
    call sa_tool
    lea rsi, [rip+r_broken]
    mov edi, 1
    call sa_tool
3:  mov rsi, r12
    mov rdi, rbx
    call sa_tool
    cmp r14, 1
    je 4f
    lea rsi, [rip+r_broken]
    mov edi, 3
    call sa_tool
    lea rsi, [rip+r_odd]            # is each of the others what it is?
    mov rax, [rip+sa_tops]
    cmp qword ptr [rax], 0
    je 5f
    cmp qword ptr [rax+8], 0
    jne 5f
    cmp qword ptr [rax+24], 0
    jne 5f
4:  mov rax, [rip+sa_tops]
    lea rax, [rax+rbx*8]
    pop r14
    pop rbx
    pop rdi
    xor ecx, ecx
    cmp qword ptr [rax], 0
    sete cl
    mov [rip+r_bad], rcx
    lea rsi, [rip+r_ok]
    lea rax, [rip+r_no]
    cmovz rsi, rax
    call r_str
    jmp r_next

5:  pop r14
    pop rbx
    pop rdi
    mov qword ptr [rip+r_bad], 1
    call r_str
    jmp r_next

r_begin:                            # an answer begins
    cmp qword ptr [rip+r_args], 0
    jne 1f
    mov qword ptr [rip+jc_st], JM_TOP
    jmp sb_ready
1:  lea rdi, [rip+tg_st]            # or a call, as far as its arguments
    xor eax, eax
    mov ecx, TS_SIZE/8
    rep stosq
    call sa_fresh
    mov qword ptr [rip+jc_st], JM_VALUE
    call jt_open
    lea rsi, [rip+r_call]
    lea rdi, [rip+r_call+R_CALL]
    jmp jt_given

x_tok:
    cmp qword ptr [rip+r_args], 0
    je sb_tok
    cmp edi, [rip+jc_end1]
    je x_full
    jmp jt_tok

x_take:
    cmp qword ptr [rip+r_args], 0
    je sb_take
    jmp jt_take

x_first:
    cmp qword ptr [rip+r_args], 0
    je sb_first
    jmp jt_first

x_full:                             # is the answer complete, or are the arguments?  -> eax
    cmp qword ptr [rip+r_args], 0
    je sb_full
    xor eax, eax
    cmp qword ptr [rip+tg_st+TS_ST], JT_IN
    jne 1f
    cmp qword ptr [rip+tg_st+TS_VPOS], 2
    jne 1f
    cmp qword ptr [rip+tg_st+TS_JS+16], 1
    jne 1f
    mov qword ptr [rip+jc_st], JM_DONE
    inc eax
1:  ret

x_byte:                             # the byte al is taken -> eax = 1, or 0: it cannot come
    cmp qword ptr [rip+r_args], 0
    jne 1f
    mov rdi, [rip+sb_cur]
    mov rsi, [rip+sb_t1]
    call sb_byte
    test eax, eax
    jnz r_swap
    ret
1:  lea r8, [rip+tg_st]
    call jt_byte
    setnc al
    movzx eax, al
    ret

x_anew:                             # the next token is asked about as if it were the first
    mov qword ptr [rip+sb_steps], 0
    cmp qword ptr [rip+r_args], 0
    jne 1f
    mov qword ptr [rip+sb_asks], 0
1:  ret

r_digit:                            # the digit al -> eax
    movzx eax, al
    sub eax, '0'
    cmp eax, 9
    jbe 1f
    sub eax, 'a'-'0'-10
1:  ret

r_try:
    call r_begin
    call r_along
    call x_full
    push rax
    lea rdi, [rip+r_out]
    mov rax, rbx
    call r_dec
    mov byte ptr [rdi], ' '
    inc rdi
    pop rax
    add eax, '0'
    mov [rdi], al
    inc rdi
    jmp r_next

.globl tok_piece, n_vocab, dnc_types, dh_form, hy_on, id_tc, id_etc
tok_piece:                          # of the token edi -> rax, rdx
    cmp qword ptr [rip+r_how], 0
    jne 1f
    mov rax, [rip+r_piece]
    mov rdx, [rip+r_len]
    ret
1:  mov eax, edi
    test qword ptr [rip+r_how], 1
    jz 2f
    mov eax, R_VOC-1
    sub eax, edi
2:  mov edx, 1
    cmp eax, 256
    jae 22f
    test qword ptr [rip+r_how], 4
    jz 3f
    xor edx, edx
    jmp 3f
22:
    sub eax, 256
    inc edx
    cmp eax, 65536
    jb 3f
    sub eax, 65536
    inc edx
    mov ecx, eax                    # the third: a blank, 0, a quotation mark or a letter
    shr ecx, 16
    shl ecx, 3
    push rcx
    mov ecx, 0x61223020
    xchg rcx, [rsp]
    shr qword ptr [rsp], cl
    pop rcx
    and eax, 0xffff
    shl ecx, 16
    or eax, ecx
    and eax, 0xffffff
3:  mov [rip+r_tok], rax
    lea rax, [rip+r_tok]
    ret

r_vocab:
    movzx eax, byte ptr [r12]
    sub eax, '0'
    or eax, 8
    mov [rip+r_how], rax
    mov qword ptr [rip+n_vocab], R_VOC
    mov qword ptr [rip+sb_known], 0
    add r12, 2
    lea rdi, [rip+r_sum]
    xor eax, eax
    mov ecx, 6
    rep stosq
    call r_begin
    call r_along
    mov ecx, 0x7fffffff
    mov [rip+jc_end1], rcx
    mov [rip+jc_end2], rcx
    mov [rip+jc_spec], rcx
    call x_first
    xor ebx, ebx
1:  mov edi, ebx                    # as they come
    call tok_piece
    mov r14, rdx
    movzx ecx, byte ptr [rax]
    bt dword ptr [rip+tg_fs], ecx
    mov eax, 0
    jnc 2f
    mov edi, ebx
    call x_tok
    xor ecx, ecx
    cmp r14, 1
    setne cl
    lea rdx, [rip+r_sum]
    add [rdx+rcx*8], rax            # (+0 or +8)
2:  lea rcx, [rip+r_may]
    mov [rcx+rbx], al
    inc ebx
    cmp ebx, R_VOC
    jb 1b
    lea rdx, [rip+r_sum]
    mov rax, [rip+sb_steps]
    mov [rdx+40], rax
    mov rax, [rdx+8]
    mov [rdx+16], rax
    xor ecx, ecx                    # the bytes that may come
    xor eax, eax
3:  bt dword ptr [rip+tg_fs], ecx
    adc eax, 0
    inc ecx
    cmp ecx, 256
    jb 3b
    mov [rdx+8], rax
    xor ebx, ebx
4:  lea rcx, [rip+r_may]            # each by itself
    movzx r14d, byte ptr [rcx+rbx]
    test qword ptr [rip+r_how], 2
    jnz 5f
    test r14d, r14d
    jz 7f
5:  call x_anew
    mov edi, ebx
    call x_tok
    push rax
    mov edi, ebx
    call tok_piece
    pop rax
    lea rcx, [rip+r_sum]
    cmp rdx, 1
    je 6f
    add [rcx+24], rax
6:  test eax, eax
    jnz 7f
    add [rcx+32], r14
7:  inc ebx
    cmp ebx, R_VOC
    jb 4b
    mov qword ptr [rip+r_how], 0
    mov qword ptr [rip+n_vocab], 0
    lea rdi, [rip+r_out]
    xor ebx, ebx
8:  lea rcx, [rip+r_sum]
    mov rax, [rcx+rbx*8]
    call r_dec
    mov byte ptr [rdi], ' '
    inc rdi
    inc ebx
    cmp ebx, 6
    jb 8b
    dec rdi
    jmp r_next

r_along:                            # the text from r12 to r13, as far as it goes -> rbx = its bytes
    xor ebx, ebx
1:  cmp r12, r13
    jae 2f
    mov al, [r12]
    call r_digit
    mov ecx, eax
    shl ecx, 4
    mov al, [r12+1]
    call r_digit
    or eax, ecx
    call x_byte
    test eax, eax
    jz 2f
    add r12, 2
    inc rbx
    jmp 1b
2:  ret

r_pieces:
    mov rsi, r12
    call parse_u64
    mov [rip+r_seed], rax
1:  inc r12
    cmp byte ptr [r12-1], ' '
    jne 1b
    lea rdi, [rip+r_text]           # the bytes themselves
2:  cmp r12, r13
    jae 3f
    mov al, [r12]
    call r_digit
    mov ecx, eax
    shl ecx, 4
    mov al, [r12+1]
    call r_digit
    or eax, ecx
    mov [rdi], al
    inc rdi
    add r12, 2
    jmp 2b
3:  mov r15, rdi                    # r15 = their end
    mov qword ptr [rip+jc_st], JM_TOP
    cmp qword ptr [rip+r_args], 0
    je 31f
    call r_begin
31:
    mov qword ptr [rip+jc_end1], 2
    mov qword ptr [rip+jc_end2], 2
    mov qword ptr [rip+jc_spec], 2
    lea rbx, [rip+r_text]
4:  cmp rbx, r15
    jae 5f
    call r_rand
    and eax, 7
    inc eax
    mov rcx, r15
    sub rcx, rbx
    cmp rax, rcx
    cmova rax, rcx
    mov [rip+r_len], rax
    mov [rip+r_piece], rbx
    mov edi, 1
    call x_tok
    mov r14d, eax
    mov r12d, 12                    # asked often enough it looks at the bytes that may come first: the same answer
41: mov edi, 1
    call x_tok
    cmp eax, r14d
    jne 6f
    dec r12d
    jnz 41b
    cmp qword ptr [rip+r_args], 0
    jne 42f
    cmp qword ptr [rip+sb_asks], 9  # (SB_ASKS + 1: they were looked at, before the first token of an answer too)
    je 42f
    cmp qword ptr [rip+jc_st], JM_DONE
    jne 6f
42:
    test eax, eax
    jz 5f
    mov edi, 1
    call x_take
    add rbx, [rip+r_len]
    jmp 4b
5:  mov edi, 2
    call x_tok
    push rax
    lea rax, [rip+r_text]
    sub rbx, rax
    lea rdi, [rip+r_out]
    mov rax, rbx
    call r_dec
    mov byte ptr [rdi], ' '
    inc rdi
    pop rax
    add eax, '0'
    mov [rdi], al
    inc rdi
    jmp r_next
6:  lea rdi, [rip+r_out]            # (no such answer is expected)
    mov byte ptr [rdi], '?'
    inc rdi
    jmp r_next

r_swap:                             # what sb_take does, for one byte
    mov rax, [rip+sb_cur]
    mov rcx, [rip+sb_t1]
    mov [rip+sb_cur], rcx
    mov [rip+sb_t1], rax
    mov qword ptr [rip+sb_asks], 0
    mov qword ptr [rip+sb_made], 0
    mov rax, [rcx]
    mov [rip+jc_st], rax
    mov eax, 1
    ret

r_rand:                             # -> rax.  Clobbers rcx
    mov rax, [rip+r_seed]
    mov rcx, rax
    shl rcx, 13
    xor rax, rcx
    mov rcx, rax
    shr rcx, 7
    xor rax, rcx
    mov rcx, rax
    shl rcx, 17
    xor rax, rcx
    mov [rip+r_seed], rax
    shr rax, 11
    ret

r_dec:                              # rax in decimal to rdi
    mov r8d, 10
    mov r9, rsp
1:  xor edx, edx
    div r8
    add edx, '0'
    push rdx
    test rax, rax
    jnz 1b
2:  pop rax
    mov [rdi], al
    inc rdi
    cmp rsp, r9
    jb 2b
    ret

r_draw:
    mov rsi, r12
    call parse_u64
    mov [rip+r_seed], rax
1:  inc r12
    cmp byte ptr [r12-1], ' '
    jne 1b
    mov rsi, r12
    call parse_u64
    mov r15, rax                    # r15 = the most bytes,
    xor r14d, r14d                  # r14 = those there are
    call r_begin
2:  call x_full
    test eax, eax
    jz 3f
    mov rax, [rip+jc_st]            # a number may also go on
    cmp rax, JM_DONE
    je 8f
    call r_rand
    test al, 1
    jz 8f
3:  lea rsi, [rip+r_long]
    cmp r14, r15
    jae 81f
    call x_first
    call r_rand
    test al, 1
    jnz 5f
    lea rsi, [rip+r_often]          # one of those that end something
    xor r8d, r8d
    xor ebx, ebx
4:  movzx edx, byte ptr [rsi]
    test edx, edx
    jz 41f
    inc rsi
    bt dword ptr [rip+tg_fs], edx
    jnc 4b
    inc r8d                         # (the last of them, or an earlier one)
    mov ebx, edx
    call r_rand
    test al, 1
    jz 4b
41: test r8d, r8d
    jnz 7f
5:  mov r8d, 1024                   # any of those that may come; white space seldom
6:  call r_rand
    movzx ebx, al
    dec r8d
    jz 61f
    bt dword ptr [rip+tg_fs], ebx
    jnc 6b
    mov ecx, ebx                    # (jc_step takes these with bytes that make no character)
    and ecx, 0xef
    cmp ecx, 0xe0
    je 6b
    cmp ebx, 0xed
    je 6b
    cmp ebx, 0xf4
    je 6b
    cmp ebx, ' '
    ja 7f
    test eax, 0x700
    jnz 6b
    jmp 7f
61: xor ebx, ebx                    # the first there is
62: bt dword ptr [rip+tg_fs], ebx
    jc 7f
    inc ebx
    cmp ebx, 256
    jb 62b
    call x_full
    test eax, eax                   # (a number that is whole)
    jnz 8f
    lea rsi, [rip+r_stuck]
    jmp 81f
7:  lea rax, [rip+r_text]
    mov [rax+r14], bl
    inc r14
    mov al, bl
    call x_byte
    lea rsi, [rip+r_stuck]
    test eax, eax
    jz 81f
    jmp 2b
8:  lea rsi, [rip+r_end]
81: lea rdi, [rip+r_out]
    call r_str
    lea rsi, [rip+r_text]
    lea r8, [rip+r_hex]
    xor ecx, ecx
82: cmp rcx, r14
    jae r_next
    movzx eax, byte ptr [rsi+rcx]
    mov edx, eax
    shr eax, 4
    mov al, [r8+rax]
    mov [rdi], al
    and edx, 15
    mov dl, [r8+rdx]
    mov [rdi+1], dl
    add rdi, 2
    inc rcx
    jmp 82b
