# The tokenizer SPM of llama.cpp ("llama" in tokenizer.ggml.model, D140): that of SentencePiece's files
# of the kind BPE, which Mistral's models before Nemo have, Mixtral, TinyLlama, Yi, and many more.
#
#   tok_init    the tables, from the metadata: here, or by tok_bpe_init (tok.s) for every other file
#   tok_encode  the tokens of a text: here, or by tok_bpe (tok.s)
#   tok_run     the same for the text of a prompt that the special tokens leave (chat.s)
#   tok_on      the same for a text that goes on behind another one
#   tok_behind  the same for what the server puts behind a prompt: with a blank or without, by its last token
#   sp_answer   the token of a letter as the answer to a prompt, for a decision (zzsys.s)
#
# A text is not cut into words by an expression.  Its blanks are the character U+2581, one more stands
# before it (unless tokenizer.ggml.add_space_prefix is false), and its symbols are its characters.  Of all
# pairs of neighbours that are a token together, the one whose token has the highest score is merged, the
# leftmost of those with the same, again and again.  A symbol that is no token in the end is written as
# its bytes, each of which has a token of its own, <0x00> .. <0xFF>.
#
# The tables are those of tok.s, tokens as raw bytes: U+2581 of a token is a blank here, and that of a text
# too, and the tokens of bytes are the bytes.  So all that reads a token (tok_piece) or looks one up (tok_find)
# knows no difference.  Of a character that has a token and is a byte too, the token counts, as there.
#
# Only a token of the kind NORMAL comes out of a merge: a text that has the name of a special token in it is
# text, as with the other tokenizers of this program (SentencePiece has it so; llama.cpp takes a token that
# the user defined wherever its name stands, and one of any kind where merges lead to it).
#
# Linked in the section zcode (docs/agent-engineering.md, Code placement): nothing moves.
.include "defs.inc"
.equ HBITS, 20                      # (as in tok.s, whose tables these are)
.equ HMASK, (1 << HBITS) - 1
.equ SP_KEEP, 1 << 20               # bytes of work memory that stay for the next text
.equ SY_AT, 0                       # a symbol (u32): where it begins; it ends where the next one does,
.equ SY_NEXT, 4                     # which that is,
.equ SY_LAST, 8                     # and which the one before it,
.equ SY_PLACE, 12                   # and the place of what it is with the next one, -1 = nothing
.equ SY_SHIFT, 4
.equ SY_SIZE, 1 << SY_SHIFT

.section zvars,"aw",@nobits
.balign 8
sp_keys:    .skip 8                 # per token (u32): the place of its score, the highest the least; -1 = never merged
sp_types:   .skip 8                 # and its kind, in the file (u32): 1 NORMAL, 6 a byte, the others marks
sp_pre:     .skip 8                 # 1: a blank stands before a text
sp_first:   .skip 8                 # 1: and only before that at the begin of the prompt, when it begins with none
sp_bos:     .skip 8                 # the token before every prompt, -1 = none
sp_inner:   .skip 8                 # 1: a token has a blank behind another character
sp_mem:     .skip 8                 # the work memory, 0 = none,
sp_len:     .skip 8                 # and its bytes
sp_syms:    .skip 8                 # in it: the symbols of a piece, and the end,
sp_heap:    .skip 8                 # and the queue of its merges (u64)
sp_to:      .skip 8                 # where the next token goes
sp_room:    .skip 8                 # for how many there is room

.section zcode,"ax",@progbits
.balign 32
.globl tok_init, tok_encode, tok_run, tok_on, tok_behind, sp_answer, sp_marked

sp_karch:   .asciz "general.architecture"
sp_kmodel:  .asciz "tokenizer.ggml.model"
sp_ktokens: .asciz "tokenizer.ggml.tokens"
sp_kscores: .asciz "tokenizer.ggml.scores"
sp_ktypes:  .asciz "tokenizer.ggml.token_type"
sp_kpre:    .asciz "tokenizer.ggml.add_space_prefix"
sp_kscheme: .asciz "tokenizer.ggml.metaspace.prepend_scheme"
sp_kbos:    .asciz "tokenizer.ggml.bos_token_id"
sp_llama:   .asciz "llama"
sp_big:     .asciz "qwen4exp"
sp_sfirst:  .asciz "first"
sp_snever:  .asciz "never"
sp_salways: .asciz "always"
sp_blank:   .byte ' '
sp_e_arr:   .asciz "inferasm: the tokenizer \"llama\" of the model file needs tokenizer.ggml.tokens, .scores and .token_type, one value for each token\n"
sp_e_lim:   .asciz "inferasm: the tokenizer of the model file is larger than the tables of this engine\n"
sp_e_sch:   .asciz "inferasm: tokenizer.ggml.metaspace.prepend_scheme of the model file is none of \"first\", \"never\" and \"always\"\n"
sp_e_blank: .asciz "inferasm: the tokenizer \"llama\" of the model file has no token for a blank, U+2581\n"
sp_e_long:  .asciz "inferasm: a text has 4 GiB or more\n"
.balign 16

# Is the value of the metadata entry rax the text at rsi?  -> ZF set: yes.  rax = 0 is no entry.
# Clobbers rcx, rdx, rdi, r8.
sp_is:
    test rax, rax
    jz 8f
    cmp dword ptr [rax+K_TYPE], 8
    jne 9f
    mov rdi, [rax+K_VAL]            # length (u64), bytes
    mov rdx, [rdi]
    add rdi, 8
    xor ecx, ecx
1:  movzx r8d, byte ptr [rsi+rcx]
    test r8d, r8d
    jz 2f
    cmp rcx, rdx
    jae 8f
    cmp r8b, [rdi+rcx]
    jne 9f
    inc rcx
    jmp 1b
2:  cmp rcx, rdx
    ret
8:  or ecx, 1                       # ZF clear
9:  ret

# The array of the metadata with the key rsi -> rax = its elements, rdx = how many, ecx = their type.
# Stops the program without one.  Clobbers rsi, rdi, r8, r9.
sp_array:
    call find_kv
    test rax, rax
    jz 1f
    cmp dword ptr [rax+K_TYPE], 9
    jne 1f
    mov rax, [rax+K_VAL]            # element type (u32), count (u64), elements
    mov ecx, [rax]
    mov rdx, [rax+4]
    add rax, 12
    ret
1:  lea rsi, [rip+sp_e_arr]
    jmp die

# Build the tables from the metadata of the loaded model.  Call once.  Stops the program when the
# file has no usable tokenizer.  Clobbers all caller-saved registers.
tok_init:
    lea rsi, [rip+sp_kmodel]
    call find_kv
    lea rsi, [rip+sp_llama]
    call sp_is
    jne tok_bpe_init
    lea rsi, [rip+sp_karch]         # (the big model has one tokenizer: hp_tok says so)
    call find_kv
    lea rsi, [rip+sp_big]
    call sp_is
    je tok_bpe_init
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, 24                     # [rsp] = the kinds, [rsp+8] = the scores, [rsp+16] = the strings
    mov qword ptr [rip+tk_kind], TK_SPM
    lea rsi, [rip+sp_ktokens]
    call sp_array
    cmp ecx, 8
    jne .Lsp_arr
    test rdx, rdx
    jz .Lsp_arr
    cmp rdx, 1 << (HBITS - 1)       # the hash table stays at most half full
    ja .Lsp_lim
    mov [rsp+16], rax
    mov r13, rdx
    mov [rip+tok_n], rdx
    lea rsi, [rip+sp_kscores]
    call sp_array
    cmp ecx, 6
    jne .Lsp_arr
    cmp rdx, r13
    jne .Lsp_arr
    mov [rsp+8], rax
    lea rsi, [rip+sp_ktypes]
    call sp_array
    sub ecx, 4                      # u32 or i32
    cmp ecx, 1
    ja .Lsp_arr
    cmp rdx, r13
    jne .Lsp_arr
    mov [rsp], rax
    mov [rip+sp_types], rax

    mov rdi, r13
    shl rdi, 4
    call alloc
    mov [rip+tok_tab], rax
    lea rdi, [r13*4]
    call alloc
    mov [rip+sp_keys], rax
    mov edi, 4 << HBITS
    call alloc
    mov [rip+voc_map], rax
    mov rax, [rsp+16]               # the bytes of all tokens: none is longer once it is raw
    xor edi, edi
    mov rcx, r13
1:  mov rdx, [rax]
    add rdi, rdx
    lea rax, [rax+rdx+8]
    dec rcx
    jnz 1b
    inc rdi
    call alloc
    mov r14, rax                    # r14 = where the next goes

    mov r12, [rsp+16]
    xor ebx, ebx
.Lsp_token:                         # token rbx, its string at r12
    mov rdx, [r12]
    lea rsi, [r12+8]
    lea r12, [rsi+rdx]
    mov rax, rbx
    shl rax, 4
    add rax, [rip+tok_tab]
    mov [rax], r14
    mov r15, rax                    # r15 = its entry
    mov ebp, -1                     # ebp = its place
    mov rax, [rsp]
    mov eax, [rax+rbx*4]
    cmp eax, 6                      # a byte: <0x41>
    jne 2f
    call sp_byte
    jc 6f
    mov [r14], al
    inc r14
    jmp 7f
2:  cmp eax, 1                      # NORMAL
    jne 6f
    mov rax, [rsp+8]                # the higher a float, the less this number; -0 is 0
    mov eax, [rax+rbx*4]
    cmp eax, 0x80000000
    jne 3f
    xor eax, eax
3:  test eax, eax
    js 4f
    neg eax
    add eax, 0x7fffffff
4:  mov ebp, eax
    xor edi, edi                    # edi = 1: a character that is no blank stood before
5:  test rdx, rdx
    jz 7f
    movzx eax, byte ptr [rsi]
    cmp eax, ' '                    # (a blank of its own is in no text: nothing finds this token)
    jne 51f
    mov ebp, -1
51: cmp eax, 0xe2                   # U+2581
    jne 52f
    cmp rdx, 3
    jb 52f
    cmp word ptr [rsi+1], 0x8196
    jne 52f
    mov eax, ' '
    or [rip+sp_inner], rdi
    add rsi, 3
    sub rdx, 3
    jmp 53f
52: mov edi, 1
    inc rsi
    dec rdx
53: mov [r14], al
    inc r14
    jmp 5b
6:  mov rcx, rdx                    # any other token: as it stands
    mov rdi, r14
    rep movsb
    mov r14, rdi
7:  mov rax, r14
    sub rax, [r15]
    mov [r15+8], rax
    mov rax, [rip+sp_keys]
    mov [rax+rbx*4], ebp
    inc rbx
    cmp rbx, r13
    jb .Lsp_token

    xor ebp, ebp                    # into the hash: first those of merges, then the others, then the bytes
.Lsp_turn:
    xor ebx, ebx
1:  mov rax, [rip+sp_keys]
    xor ecx, ecx
    cmp dword ptr [rax+rbx*4], -1
    jne 2f
    inc ecx
    mov rax, [rsp]
    cmp dword ptr [rax+rbx*4], 6
    jne 2f
    inc ecx
2:  cmp ecx, ebp
    jne 3f
    call sp_enter
3:  inc rbx
    cmp rbx, r13
    jb 1b
    inc ebp
    cmp ebp, 3
    jb .Lsp_turn
    call tok_ready                  # every byte that a text can have is a token (ztok.s)
    lea rsi, [rip+sp_blank]         # and so is a blank by itself, U+2581 of the kind NORMAL or a token that is " ": without one it
    mov edx, 1                      # were the three bytes of U+2581, and a text had more tokens than bytes
    call tok_find
    cmp rax, -1
    je 1f
    mov rcx, [rip+sp_types]
    cmp dword ptr [rcx+rax*4], 6
    jne 2f
1:  lea rsi, [rip+sp_e_blank]
    jmp die
2:

    mov qword ptr [rip+sp_pre], 1   # (as llama.cpp has it for a file that does not say)
    lea rsi, [rip+sp_kpre]
    call find_kv
    test rax, rax
    jz 1f
    cmp dword ptr [rax+K_TYPE], 7   # a bool
    jne 1f
    mov rax, [rax+K_VAL]
    movzx eax, byte ptr [rax]
    mov [rip+sp_pre], rax
1:  lea rsi, [rip+sp_kscheme]
    call find_kv
    mov rbx, rax
    test rax, rax
    jz 3f
    lea rsi, [rip+sp_snever]
    call sp_is
    je 3f
    mov rax, rbx
    lea rsi, [rip+sp_salways]       # (it says something of another tokenizer only)
    call sp_is
    je 3f
    mov rax, rbx
    lea rsi, [rip+sp_sfirst]
    call sp_is
    je 2f
    lea rsi, [rip+sp_e_sch]
    jmp die
2:  mov qword ptr [rip+sp_first], 1
3:  call dn_adds_bos                # the token that the file puts before every prompt; one that only its template writes is a mark as any
    test eax, eax
    mov rax, -1
    jz 4f
    lea rsi, [rip+sp_kbos]
    call dn_tokid
4:  mov [rip+sp_bos], rax
    add rsp, 24
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret
.Lsp_arr:
    lea rsi, [rip+sp_e_arr]
    jmp die
.Lsp_lim:
    lea rsi, [rip+sp_e_lim]
    jmp die

# rdx bytes at rsi: the name of a byte, <0x41>?  -> CF clear, al = the byte; or CF set.  Keeps rdx, rsi.
# Clobbers rax, rcx, r8.
sp_byte:
    cmp rdx, 6
    jne 9f
    cmp byte ptr [rsi], '<'
    jne 9f
    cmp word ptr [rsi+1], 0x7830    # "0x"
    jne 9f
    cmp byte ptr [rsi+5], '>'
    jne 9f
    xor r8d, r8d
    mov ecx, 3
1:  movzx eax, byte ptr [rsi+rcx]
    sub eax, '0'
    cmp eax, 9
    jbe 2f
    sub eax, 'A' - '0'
    cmp eax, 5
    ja 9f
    add eax, 10
2:  shl r8d, 4
    or r8d, eax
    inc ecx
    cmp ecx, 5
    jb 1b
    mov eax, r8d
    clc
    ret
9:  stc
    ret

# Token rbx into the hash of the vocabulary, unless one with the same bytes is there.
# Clobbers all caller-saved registers.
sp_enter:
    mov rax, rbx
    shl rax, 4
    add rax, [rip+tok_tab]
    mov rsi, [rax]
    mov rdx, [rax+8]
    call tok_find                   # (keeps rsi and rdx)
    cmp rax, -1
    jne 9f
    mov rax, 14695981039346656037   # FNV-1a, as fnv of tok.s
    mov r9, 1099511628211
    xor ecx, ecx
1:  cmp rcx, rdx
    jae 2f
    movzx r8d, byte ptr [rsi+rcx]
    xor rax, r8
    imul rax, r9
    inc rcx
    jmp 1b
2:  and eax, HMASK
    mov rcx, [rip+voc_map]
3:  cmp dword ptr [rcx+rax*4], 0
    je 4f
    inc eax
    and eax, HMASK
    jmp 3b
4:  lea edx, [rbx+1]
    mov [rcx+rax*4], edx
9:  ret

# ---- the tokens of a text ----

# From prompt_tokens (chat.s), for the text up to the next special token, with the registers of tok_encode -> rax.
# With the scheme "first" a blank stands before that at the begin of the prompt only.
# Clobbers all caller-saved registers.
tok_run:
    cmp qword ptr [rip+sp_first], 0
    je tok_encode
    mov rax, [rip+ids]
    cmp rdi, rax
    je tok_encode
    mov r8d, [rax]
    add rax, 4
    cmp rdi, rax                    # (what the file puts before every prompt is not of it)
    jne tok_on
    cmp r8, [rip+sp_bos]
    je tok_encode

# For a text that goes behind the tokens before rdi, which are those of a prompt: the marks among them have what
# comes next begin as every text does.  Registers as tok_encode -> rax.  Clobbers all caller-saved registers.
tok_behind:
    call sp_marked
    je tok_encode

# As tok_encode, for a text that goes on behind another one or behind a token: no blank is put before it -> rax.
# Clobbers all caller-saved registers.
tok_on:
    cmp qword ptr [rip+tk_kind], TK_SPM
    jne tok_bpe
    xor r8d, r8d
    jmp sp_encode

# Does a blank go before a text behind the tokens before rdi?  -> ZF set: yes.  Clobbers rax, r8.
sp_marked:
    cmp qword ptr [rip+tk_kind], TK_SPM
    jne 9f
    cmp qword ptr [rip+sp_first], 0
    jne 9f
    cmp qword ptr [rip+sp_pre], 1
    jne 9f
    cmp rdi, [rip+ids]
    je 9f
    mov eax, [rdi-4]
    mov r8, [rip+sp_types]
    mov eax, [r8+rax*4]
    cmp eax, 1
    je 8f
    cmp eax, 6
    je 8f
    cmp eax, eax
    ret
8:  or eax, 1                       # ZF clear
9:  ret

# eax = the token of an answer symbol, a letter or a digit -> eax = what it is as the first token behind the prompt
# in ids: with a blank before it, where one goes there and the two are a token.  Clobbers rcx, rdx, rsi, rdi, r8-r11.
sp_answer:
    mov ecx, eax
    call pl_answer                  # (the template has one there: zzplain.s)
    je 1f
    mov rdi, [rip+n_ids]
    shl rdi, 2
    add rdi, [rip+ids]
    call sp_marked
    mov eax, ecx
    jne 9f
1:  push rcx
    shl rcx, 4
    add rcx, [rip+tok_tab]
    mov rcx, [rcx]
    movzx eax, byte ptr [rcx]
    shl eax, 8
    or eax, ' '
    push rax
    mov rsi, rsp
    mov edx, 2
    call tok_find
    pop rcx
    pop rcx
    cmp rax, -1
    cmove eax, ecx
9:  ret

# Encode plain text (no special tokens are recognized in it).
# rsi = text, rdx = length, rdi = destination (u32 ids), rcx = room (ids).
# Returns rax = number of ids written.  Clobbers all caller-saved registers.
tok_encode:
    cmp qword ptr [rip+tk_kind], TK_SPM
    jne tok_bpe
    mov r8, [rip+sp_pre]

# The same, r8 = 1: with a blank before the text.
sp_encode:
    test rdx, rdx
    jnz 1f
    xor eax, eax
    ret
1:  push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    mov r12, rsi                    # r12 .. r13 = the text
    lea r13, [rsi+rdx]
    mov r14, rdi
    mov r15, r8
    mov [rip+sp_to], rdi
    mov [rip+sp_room], rcx
    lea rax, [rdx+2]                # (with a blank and an end)
    shr rax, 32
    lea rsi, [rip+sp_e_long]
    jnz die
    lea rbp, [rdx+8]                # the text and a blank,
    and rbp, -8
    lea rdi, [rdx+2]                # and for each of its bytes, that blank and the end a symbol and two entries of the
    shl rdi, 5                      # queue: a merge takes one out and brings two at the most
    add rdi, rbp
    cmp rdi, [rip+sp_len]
    jbe 2f
    push rdi
    call sp_free
    mov rdi, [rsp]
    call alloc
    mov [rip+sp_mem], rax
    pop rax
    mov [rip+sp_len], rax
2:  mov rbx, [rip+sp_mem]           # rbx = the text with its blanks
    lea rax, [rbx+rbp]
    mov [rip+sp_syms], rax
    mov rcx, r13
    sub rcx, r12
    add rcx, 2
    shl rcx, SY_SHIFT
    add rax, rcx
    mov [rip+sp_heap], rax
    mov rdi, rbx
    test r15, r15
    jz 3f
    mov byte ptr [rdi], ' '
    inc rdi
3:  mov rax, r13                    # U+2581 is a blank
    sub rax, r12
    jz 5f
    movzx ecx, byte ptr [r12]
    cmp ecx, 0xe2
    jne 4f
    cmp rax, 3
    jb 4f
    cmp word ptr [r12+1], 0x8196
    jne 4f
    mov ecx, ' '
    add r12, 2
4:  inc r12
    mov [rdi], cl
    inc rdi
    jmp 3b
5:  mov r12, rdi                    # rbx .. r12
    test r15, r15                   # with the scheme "first" one blank is enough
    jz 6f
    cmp qword ptr [rip+sp_first], 0
    je 6f
    cmp byte ptr [rbx+1], ' '
    jne 6f
    inc rbx
# A piece is the text up to a blank behind another character.  No token goes over that place (or sp_inner says
# that one does, and all is one piece), so no merge does, and what one piece merges is nothing to the next.
6:  cmp rbx, r12
    jae 9f
    cmp qword ptr [rip+sp_room], 0  # no room left: the caller sees a full buffer
    je 9f
    lea rdx, [r12]
    cmp qword ptr [rip+sp_inner], 0
    jne 8f
    mov rdx, rbx
7:  inc rdx
    cmp rdx, r12
    jae 8f
    cmp byte ptr [rdx], ' '
    jne 7b
    cmp byte ptr [rdx-1], ' '
    je 7b
8:  mov r13, rdx
    sub rdx, rbx
    call sp_piece
    mov rbx, r13
    jmp 6b
9:  cmp qword ptr [rip+sp_len], SP_KEEP
    jbe 10f
    call sp_free
10: mov rax, [rip+sp_to]
    sub rax, r14
    shr rax, 2
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

# The work memory back to the system.  Clobbers rax, rcx, rsi, rdi, r11.
sp_free:
    mov rdi, [rip+sp_mem]
    test rdi, rdi
    jz 1f
    mov rsi, [rip+sp_len]
    mov eax, SYS_munmap
    syscall
    mov qword ptr [rip+sp_mem], 0
    mov qword ptr [rip+sp_len], 0
1:  ret

# The place of the token that the bytes edi .. esi of the piece rbx are -> eax, -1 = none, or none of a merge.
# Clobbers rcx, rdx, rsi, rdi, r8-r11.
sp_look:
    mov edx, esi
    sub edx, edi
    lea rsi, [rbx+rdi]
    call tok_find
    cmp rax, -1
    je 1f
    mov rcx, [rip+sp_keys]
    mov eax, [rcx+rax*4]
1:  ret

# The tokens of the piece of rdx bytes at rbx, rdx > 0, to sp_to.  Clobbers all caller-saved registers.
#
# The symbols are linked, in the order of the text.  Every symbol that is a token together with the next one has an
# entry in the queue, a heap with the least in front: the place of that token in the upper half, the symbol in the
# lower, so the least is the highest score and of equal ones the leftmost.  A merge leaves entries behind that are no
# longer true; one is told by the place that its symbol has now.
sp_piece:
    push rbp
    push r12
    push r13
    push r14
    push r15
    mov r14, [rip+sp_syms]          # r14 = the symbols
    mov r12, [rip+sp_heap]          # r12 = the queue, r13 = the entries in it
    xor r13d, r13d
    mov r8, r14
    xor ecx, ecx
    xor ebp, ebp                    # rbp = the symbols: its characters
1:  mov [r8+SY_AT], ecx
    lea eax, [rbp-1]
    mov [r8+SY_LAST], eax
    inc rbp
    mov [r8+SY_NEXT], ebp
    add r8, SY_SIZE
    movzx eax, byte ptr [rbx+rcx]
    inc rcx
    xor edi, edi                    # how many bytes follow the first
    cmp eax, 0xc0
    jb 2f
    inc edi
    cmp eax, 0xe0
    jb 21f
    inc edi
    cmp eax, 0xf0
    jb 21f
    inc edi
21: lea rsi, [rcx+rdi]              # a character that is cut short is one byte
    cmp rsi, rdx
    ja 2f
    mov r9, rcx
22: movzx eax, byte ptr [rbx+r9]
    and eax, 0xc0
    cmp eax, 0x80
    jne 2f
    inc r9
    cmp r9, rsi
    jb 22b
    mov rcx, rsi
2:  cmp rcx, rdx
    jb 1b
    mov [r8+SY_AT], edx             # behind the last one: the end
    mov r15, r14
3:  call sp_pair
    cmp eax, -1
    je 4f
    mov [r12+r13*8], rdx
    inc r13
4:  add r15, SY_SIZE
    mov rax, r15
    sub rax, r14
    shr rax, SY_SHIFT
    cmp rax, rbp
    jb 3b
    mov r15, r13                    # the queue in order, from its last parent to the first
    shr r15, 1
5:  sub r15, 1
    jb .Lsp_merge
    mov rcx, r15
    mov rdx, [r12+rcx*8]
    call sp_sink
    jmp 5b

.Lsp_merge:
    test r13, r13
    jz .Lsp_ids
    mov r15, [r12]                  # the least; the last entry goes to its place
    dec r13
    mov rdx, [r12+r13*8]
    xor ecx, ecx
    call sp_sink
    mov rax, r15
    shr rax, 32
    mov r15d, r15d
    shl r15, SY_SHIFT
    add r15, r14
    cmp [r15+SY_PLACE], eax
    jne .Lsp_merge
    mov ecx, [r15+SY_NEXT]          # it takes in the next one
    shl rcx, SY_SHIFT
    mov dword ptr [r14+rcx+SY_PLACE], -1
    mov eax, [r14+rcx+SY_NEXT]
    mov [r15+SY_NEXT], eax
    shl rax, SY_SHIFT
    mov rcx, r15
    sub rcx, r14
    shr rcx, SY_SHIFT
    mov [r14+rax+SY_LAST], ecx
    call sp_pair                    # what it is with the one behind that,
    call sp_push
    cmp r15, r14
    je .Lsp_merge
    mov r15d, [r15+SY_LAST]         # and the one before it with it
    shl r15, SY_SHIFT
    add r15, r14
    call sp_pair
    call sp_push
    jmp .Lsp_merge

.Lsp_ids:
    mov r15, r14                    # r15 = a symbol: the bytes r14d .. r13d
1:  mov r14d, [r15+SY_AT]
    mov eax, [r15+SY_NEXT]
    shl rax, SY_SHIFT
    add rax, [rip+sp_syms]
    mov r13d, [rax+SY_AT]
    mov r15, rax
    lea rsi, [rbx+r14]
    mov edx, r13d
    sub edx, r14d
    call tok_find
    cmp rax, -1
    je 2f
    mov rcx, [rip+sp_keys]
    cmp dword ptr [rcx+rax*4], -1
    jne 3f
2:  lea rsi, [rbx+r14]              # none that a merge gives: its bytes one by one, each a token of any kind
    mov edx, 1
    call tok_find
    call sp_put
    inc r14d
    cmp r14d, r13d
    jb 2b
    jmp 4f
3:  call sp_put
4:  mov rax, r15
    sub rax, [rip+sp_syms]
    shr rax, SY_SHIFT
    cmp rax, rbp
    jb 1b
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    ret

# What the symbol r15 is with the next one -> eax = its place, and rdx = its entry; or eax = -1.
# Clobbers rcx, rsi, rdi, r8-r11.
sp_pair:
    mov eax, -1
    mov ecx, [r15+SY_NEXT]
    cmp rcx, rbp
    jae 1f
    shl rcx, SY_SHIFT
    mov ecx, [r14+rcx+SY_NEXT]
    shl rcx, SY_SHIFT
    mov esi, [r14+rcx+SY_AT]
    mov edi, [r15+SY_AT]
    call sp_look
1:  mov [r15+SY_PLACE], eax
    mov rdx, r15
    sub rdx, r14
    shr rdx, SY_SHIFT
    mov ecx, eax
    shl rcx, 32
    or rdx, rcx
    ret

# The entry rdx into the queue, unless eax = -1 -> r13 = their number.  Clobbers rax, rcx, rsi.
sp_push:
    cmp eax, -1
    je 3f
    mov rcx, r13
    inc r13
1:  test rcx, rcx                   # up, while the parent is greater
    jz 2f
    lea rax, [rcx-1]
    shr rax, 1
    mov rsi, [r12+rax*8]
    cmp rsi, rdx
    jbe 2f
    mov [r12+rcx*8], rsi
    mov rcx, rax
    jmp 1b
2:  mov [r12+rcx*8], rdx
3:  ret

# The entry rdx to the place rcx of the queue, or down from there, while a child is less.  Clobbers rax, rcx, rsi, rdi.
sp_sink:
1:  lea rax, [rcx+rcx+1]
    cmp rax, r13
    jae 3f
    mov rsi, [r12+rax*8]
    lea rdi, [rax+1]
    cmp rdi, r13
    jae 2f
    cmp [r12+rdi*8], rsi
    jae 2f
    mov rsi, [r12+rdi*8]
    mov rax, rdi
2:  cmp rdx, rsi
    jbe 3f
    mov [r12+rcx*8], rsi
    mov rcx, rax
    jmp 1b
3:  mov [r12+rcx*8], rdx
    ret

# Token rax to sp_to, when there is one (tok_ready has seen to it) and room.  Clobbers rcx.
sp_put:
    cmp rax, -1
    je 1f
    cmp qword ptr [rip+sp_room], 0
    je 1f
    mov rcx, [rip+sp_to]
    mov [rcx], eax
    add qword ptr [rip+sp_to], 4
    dec qword ptr [rip+sp_room]
1:  ret
