# AArch64.  Written by tools/a64/port.py from src/zzspm.s: a change belongs there, or
# in tools/a64/hand/ (docs/arm64.md).  The registers have the names of a64/defs.inc.
#
# The tokenizer SPM of llama.cpp ("llama" in tokenizer.ggml.model, D140): that of SentencePiece's files
# of the kind BPE, which Mistral's models before Nemo have, Mixtral, TinyLlama, Yi, and many more.
#
# tok_init    the tables, from the metadata: here, or by tok_bpe_init (tok.s) for every other file
# tok_encode  the tokens of a text: here, or by tok_bpe (tok.s)
# tok_run     the same for the text of a prompt that the special tokens leave (chat.s)
# tok_on      the same for a text that goes on behind another one
# tok_behind  the same for what the server puts behind a prompt: with a blank or without, by its last token
# sp_answer   the token of a letter as the answer to a prompt, for a decision (zzsys.s)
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
.equ HBITS, 20                      // (as in tok.s, whose tables these are)
.equ HMASK, (1 << HBITS) - 1
.equ SP_KEEP, 1 << 20               // bytes of work memory that stay for the next text
.equ SY_AT, 0                       // a symbol (u32): where it begins; it ends where the next one does,
.equ SY_NEXT, 4                     // which that is,
.equ SY_LAST, 8                     // and which the one before it,
.equ SY_PLACE, 12                   // and the place of what it is with the next one, -1 = nothing
.equ SY_SHIFT, 4
.equ SY_SIZE, 1 << SY_SHIFT

.section zvars,"aw",@nobits
.balign 8
sp_keys:
    .skip 8                         // per token (u32): the place of its score, the highest the least; -1 = never merged
sp_types:
    .skip 8                         // and its kind, in the file (u32): 1 NORMAL, 6 a byte, the others marks
sp_pre:
    .skip 8                         // 1: a blank stands before a text
sp_first:
    .skip 8                         // 1: and only before that at the begin of the prompt, when it begins with none
sp_bos:
    .skip 8                         // the token before every prompt, -1 = none
sp_inner:
    .skip 8                         // 1: a token has a blank behind another character
sp_mem:
    .skip 8                         // the work memory, 0 = none,
sp_len:
    .skip 8                         // and its bytes
sp_syms:
    .skip 8                         // in it: the symbols of a piece, and the end,
sp_heap:
    .skip 8                         // and the queue of its merges (u64)
sp_to:
    .skip 8                         // where the next token goes
sp_room:
    .skip 8                         // for how many there is room

.section zcode,"ax",@progbits
.globl tok_init, tok_encode, tok_run, tok_on, tok_behind, sp_answer, sp_marked

sp_karch:
    .asciz "general.architecture"
sp_kmodel:
    .asciz "tokenizer.ggml.model"
sp_ktokens:
    .asciz "tokenizer.ggml.tokens"
sp_kscores:
    .asciz "tokenizer.ggml.scores"
sp_ktypes:
    .asciz "tokenizer.ggml.token_type"
sp_kpre:
    .asciz "tokenizer.ggml.add_space_prefix"
sp_kscheme:
    .asciz "tokenizer.ggml.metaspace.prepend_scheme"
sp_kbos:
    .asciz "tokenizer.ggml.bos_token_id"
sp_llama:
    .asciz "llama"
sp_big:
    .asciz "qwen4exp"
sp_sfirst:
    .asciz "first"
sp_snever:
    .asciz "never"
sp_salways:
    .asciz "always"
sp_blank:
    .byte ' '
sp_e_arr:
    .asciz "inferasm: the tokenizer \"llama\" of the model file needs tokenizer.ggml.tokens, .scores and .token_type, one value for each token\n"
sp_e_lim:
    .asciz "inferasm: the tokenizer of the model file is larger than the tables of this engine\n"
sp_e_sch:
    .asciz "inferasm: tokenizer.ggml.metaspace.prepend_scheme of the model file is none of \"first\", \"never\" and \"always\"\n"
sp_e_blank:
    .asciz "inferasm: the tokenizer \"llama\" of the model file has no token for a blank, U+2581\n"
sp_e_long:
    .asciz "inferasm: a text has 4 GiB or more\n"

# Is the value of the metadata entry rax the text at rsi?  -> ZF set: yes.  rax = 0 is no entry.
# Clobbers rcx, rdx, rdi, r8.
.balign 4
sp_is:
    cbz rax, 8f
    ldr t0w, [rax, #K_TYPE]
    cmp t0w, #8
    b.ne 9f
    ldr rdi, [rax, #K_VAL]          // length (u64), bytes
    ldr rdx, [rdi]
    add rdi, rdi, #8
    mov ecx, #0
1:  ldrb r8d, [rsi, rcx]
    cbz r8d, 2f
    cmp rcx, rdx
    b.hs 8f
    ldrb t0w, [rdi, rcx]
    cmp r8d, t0w
    b.ne 9f
    add rcx, rcx, #1
    b 1b
2:  cmp rcx, rdx
    ret
8:  orr ecx, ecx, #1                // ZF clear
    cmp ecx, #0
9:  ret

# The array of the metadata with the key rsi -> rax = its elements, rdx = how many, ecx = their type.
# Stops the program without one.  Clobbers rsi, rdi, r8, r9.
sp_array:
    PUSH x30
    bl find_kv
    cbz rax, 1f
    ldr t0w, [rax, #K_TYPE]
    cmp t0w, #9
    b.ne 1f
    ldr rax, [rax, #K_VAL]          // element type (u32), count (u64), elements
    ldr ecx, [rax]
    ldr rdx, [rax, #4]
    add rax, rax, #12
    POP x30
    ret
1:  LA rsi, sp_e_arr
    POP x30
    b die

# Build the tables from the metadata of the loaded model.  Call once.  Stops the program when the
# file has no usable tokenizer.  Clobbers all caller-saved registers.
tok_init:
    PUSH x30
    LA rsi, sp_kmodel
    bl find_kv
    LA rsi, sp_llama
    bl sp_is
    b.eq 199f
    POP x30
    b tok_bpe_init
199:
    LA rsi, sp_karch                // (the big model has one tokenizer: hp_tok says so)
    bl find_kv
    LA rsi, sp_big
    bl sp_is
    b.ne 199f
    POP x30
    b tok_bpe_init
199:
    PUSH rbx
    PUSH rbp
    PUSH r12
    PUSH r13
    PUSH r14
    PUSH r15
    sub sp, sp, #32                 // [rsp] = the kinds, [rsp+8] = the scores, [rsp+16] = the strings
    mov t0, #TK_SPM
    LA t1, tk_kind
    str t0, [t1]
    LA rsi, sp_ktokens
    bl sp_array
    cmp ecx, #8
    b.ne .Lsp_arr
    cbz rdx, .Lsp_arr
    cmp rdx, #524288                // the hash table stays at most half full
    b.hi .Lsp_lim
    str rax, [sp, #16]
    mov r13, rdx
    LA t0, tok_n
    str rdx, [t0]
    LA rsi, sp_kscores
    bl sp_array
    cmp ecx, #6
    b.ne .Lsp_arr
    cmp rdx, r13
    b.ne .Lsp_arr
    str rax, [sp, #8]
    LA rsi, sp_ktypes
    bl sp_array
    sub ecx, ecx, #4                // u32 or i32
    cmp ecx, #1
    b.hi .Lsp_arr
    cmp rdx, r13
    b.ne .Lsp_arr
    str rax, [sp]
    adrp t0, sp_types
    str rax, [t0, :lo12:sp_types]

    mov rdi, r13
    lsl rdi, rdi, #4
    bl alloc
    LA t0, tok_tab
    str rax, [t0]
    lsl rdi, r13, #2
    bl alloc
    adrp t0, sp_keys
    str rax, [t0, :lo12:sp_keys]
    mov edi, #(4 << HBITS)
    bl alloc
    LA t0, voc_map
    str rax, [t0]
    ldr rax, [sp, #16]              // the bytes of all tokens: none is longer once it is raw
    mov edi, #0
    mov rcx, r13
1:  ldr rdx, [rax]
    add rdi, rdi, rdx
    add rax, rax, rdx
    add rax, rax, #8
    subs rcx, rcx, #1
    b.ne 1b
    add rdi, rdi, #1
    bl alloc
    mov r14, rax                    // r14 = where the next goes

    ldr r12, [sp, #16]
    mov ebx, #0
.Lsp_token:
                                    // token rbx, its string at r12
    ldr rdx, [r12]
    add rsi, r12, #8
    add r12, rsi, rdx
    mov rax, rbx
    lsl rax, rax, #4
    LA t1, tok_tab
    ldr t0, [t1]
    add rax, rax, t0
    str r14, [rax]
    mov r15, rax                    // r15 = its entry
    mov ebp, #-1                    // ebp = its place
    ldr rax, [sp]
    ldr eax, [rax, rbx, lsl #2]
    cmp eax, #6                     // a byte: <0x41>
    b.ne 2f
    bl sp_byte
    b.lo 6f
    strb eax, [r14]
    add r14, r14, #1
    b 7f
2:  cmp eax, #1                     // NORMAL
    b.ne 6f
    ldr rax, [sp, #8]               // the higher a float, the less this number; -0 is 0
    ldr eax, [rax, rbx, lsl #2]
    mov t0w, #0x80000000
    cmp eax, t0w
    b.ne 3f
    mov eax, #0
3:  tbnz eax, #31, 4f
    neg eax, eax
    mov t0w, #0x7fffffff
    add eax, eax, t0w
4:  mov ebp, eax
    mov edi, #0                     // edi = 1: a character that is no blank stood before
5:  cbz rdx, 7f
    ldrb eax, [rsi]
    cmp eax, #' '                   // (a blank of its own is in no text: nothing finds this token)
    b.ne 51f
    mov ebp, #-1
51: cmp eax, #0xe2                  // U+2581
    b.ne 52f
    cmp rdx, #3
    b.lo 52f
    ldrh t0w, [rsi, #1]
    mov t1w, #0x8196
    cmp t0w, t1w
    b.ne 52f
    mov eax, #' '
    adrp t1, sp_inner
    ldr t0, [t1, :lo12:sp_inner]
    orr t0, t0, rdi
    adrp t2, sp_inner
    str t0, [t2, :lo12:sp_inner]
    add rsi, rsi, #3
    sub rdx, rdx, #3
    b 53f
52: mov edi, #1
    add rsi, rsi, #1
    sub rdx, rdx, #1
53: strb eax, [r14]
    add r14, r14, #1
    b 5b
6:  mov rcx, rdx                    // any other token: as it stands
    mov rdi, r14
    REP_MOVSB
    mov r14, rdi
7:  mov rax, r14
    ldr t0, [r15]
    sub rax, rax, t0
    str rax, [r15, #8]
    adrp t0, sp_keys
    ldr rax, [t0, :lo12:sp_keys]
    str ebp, [rax, rbx, lsl #2]
    add rbx, rbx, #1
    cmp rbx, r13
    b.lo .Lsp_token

    mov ebp, #0                     // into the hash: first those of merges, then the others, then the bytes
.Lsp_turn:
    mov ebx, #0
1:  adrp t0, sp_keys
    ldr rax, [t0, :lo12:sp_keys]
    mov ecx, #0
    ldr t0w, [rax, rbx, lsl #2]
    cmn t0w, #1
    b.ne 2f
    add ecx, ecx, #1
    ldr rax, [sp]
    ldr t0w, [rax, rbx, lsl #2]
    cmp t0w, #6
    b.ne 2f
    add ecx, ecx, #1
2:  cmp ecx, ebp
    b.ne 3f
    bl sp_enter
3:  add rbx, rbx, #1
    cmp rbx, r13
    b.lo 1b
    add ebp, ebp, #1
    cmp ebp, #3
    b.lo .Lsp_turn
    bl tok_ready                    // every byte that a text can have is a token (ztok.s)
    LA rsi, sp_blank                // and so is a blank by itself, U+2581 of the kind NORMAL or a token that is " ": without one it
    mov edx, #1                     // were the three bytes of U+2581, and a text had more tokens than bytes
    bl tok_find
    cmn rax, #1
    b.eq 1f
    adrp t0, sp_types
    ldr rcx, [t0, :lo12:sp_types]
    ldr t0w, [rcx, rax, lsl #2]
    cmp t0w, #6
    b.ne 2f
1:  LA rsi, sp_e_blank
    POP x30
    b die
2:

    mov t0, #1                      // (as llama.cpp has it for a file that does not say)
    adrp t1, sp_pre
    str t0, [t1, :lo12:sp_pre]
    LA rsi, sp_kpre
    bl find_kv
    cbz rax, 1f
    ldr t0w, [rax, #K_TYPE]         // a bool
    cmp t0w, #7
    b.ne 1f
    ldr rax, [rax, #K_VAL]
    ldrb eax, [rax]
    adrp t0, sp_pre
    str rax, [t0, :lo12:sp_pre]
1:  LA rsi, sp_kscheme
    bl find_kv
    mov rbx, rax
    cbz rax, 3f
    LA rsi, sp_snever
    bl sp_is
    b.eq 3f
    mov rax, rbx
    LA rsi, sp_salways              // (it says something of another tokenizer only)
    bl sp_is
    b.eq 3f
    mov rax, rbx
    LA rsi, sp_sfirst
    bl sp_is
    b.eq 2f
    LA rsi, sp_e_sch
    POP x30
    b die
2:  mov t0, #1
    adrp t1, sp_first
    str t0, [t1, :lo12:sp_first]
3:  bl dn_adds_bos                  // the token that the file puts before every prompt; one that only its template writes is a mark as any
    cmp eax, #0
    mov rax, #-1
    b.eq 4f
    LA rsi, sp_kbos
    bl dn_tokid
4:  adrp t0, sp_bos
    str rax, [t0, :lo12:sp_bos]
    add sp, sp, #32
    POP r15
    POP r14
    POP r13
    POP r12
    POP rbp
    POP rbx
    POP x30
    ret
.Lsp_arr:
    LA rsi, sp_e_arr
    POP x30
    b die
.Lsp_lim:
    LA rsi, sp_e_lim
    POP x30
    b die

# rdx bytes at rsi: the name of a byte, <0x41>?  -> CF clear, al = the byte; or CF set.  Keeps rdx, rsi.
# Clobbers rax, rcx, r8.
sp_byte:
    cmp rdx, #6
    b.ne 9f
    ldrb t0w, [rsi]
    cmp t0w, #'<'
    b.ne 9f
    ldrh t0w, [rsi, #1]             // "0x"
    mov t1w, #0x7830
    cmp t0w, t1w
    b.ne 9f
    ldrb t0w, [rsi, #5]
    cmp t0w, #'>'
    b.ne 9f
    mov r8d, #0
    mov ecx, #3
1:  ldrb eax, [rsi, rcx]
    sub eax, eax, #'0'
    cmp eax, #9
    b.ls 2f
    sub eax, eax, #('A' - '0')
    cmp eax, #5
    b.hi 9f
    add eax, eax, #10
2:  lsl r8d, r8d, #4
    orr r8d, r8d, eax
    add ecx, ecx, #1
    cmp ecx, #5
    b.lo 1b
    mov eax, r8d
    cmp xzr, xzr
    ret
9:  cmn xzr, xzr
    ret

# Token rbx into the hash of the vocabulary, unless one with the same bytes is there.
# Clobbers all caller-saved registers.
sp_enter:
    PUSH x30
    mov rax, rbx
    lsl rax, rax, #4
    LA t1, tok_tab
    ldr t0, [t1]
    add rax, rax, t0
    ldr rsi, [rax]
    ldr rdx, [rax, #8]
    bl tok_find                     // (keeps rsi and rdx)
    cmn rax, #1
    b.ne 9f
    movz rax, #0x2325               // FNV-1a, as fnv of tok.s
    movk rax, #0x8422, lsl #16
    movk rax, #0x9ce4, lsl #32
    movk rax, #0xcbf2, lsl #48
    movz r9, #0x1b3
    movk r9, #0x100, lsl #32
    mov ecx, #0
1:  cmp rcx, rdx
    b.hs 2f
    ldrb r8d, [rsi, rcx]
    eor rax, rax, r8
    mul rax, rax, r9
    add rcx, rcx, #1
    b 1b
2:  and eax, eax, #HMASK
    LA t0, voc_map
    ldr rcx, [t0]
3:  ldr t0w, [rcx, rax, lsl #2]
    cbz t0w, 4f
    add eax, eax, #1
    and eax, eax, #HMASK
    b 3b
4:  add edx, ebx, #1
    str edx, [rcx, rax, lsl #2]
9:  POP x30
    ret

# ---- the tokens of a text ----

# From prompt_tokens (chat.s), for the text up to the next special token, with the registers of tok_encode -> rax.
# With the scheme "first" a blank stands before that at the begin of the prompt only.
# Clobbers all caller-saved registers.
tok_run:
    adrp t1, sp_first
    ldr t0, [t1, :lo12:sp_first]
    cbz t0, tok_encode
    adrp t0, ids
    ldr rax, [t0, :lo12:ids]
    cmp rdi, rax
    b.eq tok_encode
    ldr r8d, [rax]
    add rax, rax, #4
    cmp rdi, rax                    // (what the file puts before every prompt is not of it)
    b.ne tok_on
    adrp t1, sp_bos
    ldr t0, [t1, :lo12:sp_bos]
    cmp r8, t0
    b.eq tok_encode

# For a text that goes behind the tokens before rdi, which are those of a prompt: the marks among them have what
# comes next begin as every text does.  Registers as tok_encode -> rax.  Clobbers all caller-saved registers.
tok_behind:
    PUSH x30
    bl sp_marked
    b.eq .Ltok_encode_in

# As tok_encode, for a text that goes on behind another one or behind a token: no blank is put before it -> rax.
# Clobbers all caller-saved registers.
    b .Ltok_on_in
tok_on:
    PUSH x30
.Ltok_on_in:
    LA t1, tk_kind
    ldr t0, [t1]
    cmp t0, #TK_SPM
    b.eq 199f
    POP x30
    b tok_bpe
199:
    mov r8d, #0
    b sp_encode

# Does a blank go before a text behind the tokens before rdi?  -> ZF set: yes.  Clobbers rax, r8.
sp_marked:
    LA t1, tk_kind
    ldr t0, [t1]
    cmp t0, #TK_SPM
    b.ne 9f
    adrp t1, sp_first
    ldr t0, [t1, :lo12:sp_first]
    cmp t0, #0
    b.ne 9f
    adrp t1, sp_pre
    ldr t0, [t1, :lo12:sp_pre]
    cmp t0, #1
    b.ne 9f
    adrp t1, ids
    ldr t0, [t1, :lo12:ids]
    cmp rdi, t0
    b.eq 9f
    ldr eax, [rdi, #-4]
    adrp t0, sp_types
    ldr r8, [t0, :lo12:sp_types]
    ldr eax, [r8, rax, lsl #2]
    cmp eax, #1
    b.eq 8f
    cmp eax, #6
    b.eq 8f
    cmp eax, eax
    ret
8:  orr eax, eax, #1                // ZF clear
    cmp eax, #0
9:  ret

# eax = the token of an answer symbol, a letter or a digit -> eax = what it is as the first token behind the prompt
# in ids: with a blank before it, where one goes there and the two are a token.  Clobbers rcx, rdx, rsi, rdi, r8-r11.
sp_answer:
    PUSH x30
    mov ecx, eax
    bl pl_answer                    // (the template has one there: zzplain.s)
    b.eq 1f
    adrp t0, n_ids
    ldr rdi, [t0, :lo12:n_ids]
    lsl rdi, rdi, #2
    adrp t1, ids
    ldr t0, [t1, :lo12:ids]
    add rdi, rdi, t0
    bl sp_marked
    mov eax, ecx
    b.ne 9f
1:  PUSH rcx
    lsl rcx, rcx, #4
    LA t1, tok_tab
    ldr t0, [t1]
    add rcx, rcx, t0
    ldr rcx, [rcx]
    ldrb eax, [rcx]
    lsl eax, eax, #8
    orr eax, eax, #' '
    PUSH rax
    mov rsi, sp
    mov edx, #2
    bl tok_find
    POP rcx
    POP rcx
    cmn rax, #1
    csel eax, ecx, eax, eq
9:  POP x30
    ret

# Encode plain text (no special tokens are recognized in it).
# rsi = text, rdx = length, rdi = destination (u32 ids), rcx = room (ids).
# Returns rax = number of ids written.  Clobbers all caller-saved registers.
tok_encode:
    PUSH x30
.Ltok_encode_in:
    LA t1, tk_kind
    ldr t0, [t1]
    cmp t0, #TK_SPM
    b.eq 199f
    POP x30
    b tok_bpe
199:
    adrp t0, sp_pre
    ldr r8, [t0, :lo12:sp_pre]

# The same, r8 = 1: with a blank before the text.
sp_encode:
    cbnz rdx, 1f
    mov eax, #0
    POP x30
    ret
1:  PUSH rbx
    PUSH rbp
    PUSH r12
    PUSH r13
    PUSH r14
    PUSH r15
    mov r12, rsi                    // r12 .. r13 = the text
    add r13, rsi, rdx
    mov r14, rdi
    mov r15, r8
    adrp t0, sp_to
    str rdi, [t0, :lo12:sp_to]
    adrp t0, sp_room
    str rcx, [t0, :lo12:sp_room]
    add rax, rdx, #2                // (with a blank and an end)
    lsr rax, rax, #32
    cmp rax, #0
    LA rsi, sp_e_long
    b.eq 199f
    POP x30
    b die
199:
    add rbp, rdx, #8                // the text and a blank,
    and rbp, rbp, #0xfffffffffffffff8
    add rdi, rdx, #2                // and for each of its bytes, that blank and the end a symbol and two entries of the
    lsl rdi, rdi, #5                // queue: a merge takes one out and brings two at the most
    add rdi, rdi, rbp
    adrp t1, sp_len
    ldr t0, [t1, :lo12:sp_len]
    cmp rdi, t0
    b.ls 2f
    PUSH rdi
    bl sp_free
    ldr rdi, [sp]
    bl alloc
    adrp t0, sp_mem
    str rax, [t0, :lo12:sp_mem]
    POP rax
    adrp t0, sp_len
    str rax, [t0, :lo12:sp_len]
2:  adrp t0, sp_mem                 // rbx = the text with its blanks
    ldr rbx, [t0, :lo12:sp_mem]
    add rax, rbx, rbp
    adrp t0, sp_syms
    str rax, [t0, :lo12:sp_syms]
    mov rcx, r13
    sub rcx, rcx, r12
    add rcx, rcx, #2
    lsl rcx, rcx, #SY_SHIFT
    add rax, rax, rcx
    adrp t0, sp_heap
    str rax, [t0, :lo12:sp_heap]
    mov rdi, rbx
    cbz r15, 3f
    mov t0w, #' '
    strb t0w, [rdi]
    add rdi, rdi, #1
3:  mov rax, r13                    // U+2581 is a blank
    subs rax, rax, r12
    b.eq 5f
    ldrb ecx, [r12]
    cmp ecx, #0xe2
    b.ne 4f
    cmp rax, #3
    b.lo 4f
    ldrh t0w, [r12, #1]
    mov t1w, #0x8196
    cmp t0w, t1w
    b.ne 4f
    mov ecx, #' '
    add r12, r12, #2
4:  add r12, r12, #1
    strb ecx, [rdi]
    add rdi, rdi, #1
    b 3b
5:  mov r12, rdi                    // rbx .. r12
                                    // with the scheme "first" one blank is enough
    cbz r15, 6f
    adrp t1, sp_first
    ldr t0, [t1, :lo12:sp_first]
    cbz t0, 6f
    ldrb t0w, [rbx, #1]
    cmp t0w, #' '
    b.ne 6f
    add rbx, rbx, #1
# A piece is the text up to a blank behind another character.  No token goes over that place (or sp_inner says
# that one does, and all is one piece), so no merge does, and what one piece merges is nothing to the next.
6:  cmp rbx, r12
    b.hs 9f
    adrp t1, sp_room                // no room left: the caller sees a full buffer
    ldr t0, [t1, :lo12:sp_room]
    cbz t0, 9f
    mov rdx, r12
    adrp t1, sp_inner
    ldr t0, [t1, :lo12:sp_inner]
    cbnz t0, 8f
    mov rdx, rbx
7:  add rdx, rdx, #1
    cmp rdx, r12
    b.hs 8f
    ldrb t0w, [rdx]
    cmp t0w, #' '
    b.ne 7b
    ldrb t0w, [rdx, #-1]
    cmp t0w, #' '
    b.eq 7b
8:  mov r13, rdx
    sub rdx, rdx, rbx
    bl sp_piece
    mov rbx, r13
    b 6b
9:  adrp t1, sp_len
    ldr t0, [t1, :lo12:sp_len]
    cmp t0, #1048576
    b.ls 10f
    bl sp_free
10: adrp t0, sp_to
    ldr rax, [t0, :lo12:sp_to]
    sub rax, rax, r14
    lsr rax, rax, #2
    POP r15
    POP r14
    POP r13
    POP r12
    POP rbp
    POP rbx
    POP x30
    ret

# The work memory back to the system.  Clobbers rax, rcx, rsi, rdi, r11.
sp_free:
    adrp t0, sp_mem
    ldr rdi, [t0, :lo12:sp_mem]
    cbz rdi, 1f
    adrp t0, sp_len
    ldr rsi, [t0, :lo12:sp_len]
    SYSCALL SYS_munmap
    adrp t0, sp_mem
    str xzr, [t0, :lo12:sp_mem]
    adrp t0, sp_len
    str xzr, [t0, :lo12:sp_len]
1:  ret

# The place of the token that the bytes edi .. esi of the piece rbx are -> eax, -1 = none, or none of a merge.
# Clobbers rcx, rdx, rsi, rdi, r8-r11.
sp_look:
    PUSH x30
    mov edx, esi
    sub edx, edx, edi
    add rsi, rbx, rdi
    bl tok_find
    cmn rax, #1
    b.eq 1f
    adrp t0, sp_keys
    ldr rcx, [t0, :lo12:sp_keys]
    ldr eax, [rcx, rax, lsl #2]
1:  POP x30
    ret

# The tokens of the piece of rdx bytes at rbx, rdx > 0, to sp_to.  Clobbers all caller-saved registers.
#
# The symbols are linked, in the order of the text.  Every symbol that is a token together with the next one has an
# entry in the queue, a heap with the least in front: the place of that token in the upper half, the symbol in the
# lower, so the least is the highest score and of equal ones the leftmost.  A merge leaves entries behind that are no
# longer true; one is told by the place that its symbol has now.
sp_piece:
    PUSH x30
    PUSH rbp
    PUSH r12
    PUSH r13
    PUSH r14
    PUSH r15
    adrp t0, sp_syms                // r14 = the symbols
    ldr r14, [t0, :lo12:sp_syms]
    adrp t0, sp_heap                // r12 = the queue, r13 = the entries in it
    ldr r12, [t0, :lo12:sp_heap]
    mov r13d, #0
    mov r8, r14
    mov ecx, #0
    mov ebp, #0                     // rbp = the symbols: its characters
1:  str ecx, [r8]
    sub eax, ebp, #1
    str eax, [r8, #SY_LAST]
    add rbp, rbp, #1
    str ebp, [r8, #SY_NEXT]
    add r8, r8, #SY_SIZE
    ldrb eax, [rbx, rcx]
    add rcx, rcx, #1
    mov edi, #0                     // how many bytes follow the first
    cmp eax, #0xc0
    b.lo 2f
    add edi, edi, #1
    cmp eax, #0xe0
    b.lo 21f
    add edi, edi, #1
    cmp eax, #0xf0
    b.lo 21f
    add edi, edi, #1
21: add rsi, rcx, rdi               // a character that is cut short is one byte
    cmp rsi, rdx
    b.hi 2f
    mov r9, rcx
22: ldrb eax, [rbx, r9]
    and eax, eax, #0xc0
    cmp eax, #0x80
    b.ne 2f
    add r9, r9, #1
    cmp r9, rsi
    b.lo 22b
    mov rcx, rsi
2:  cmp rcx, rdx
    b.lo 1b
    str edx, [r8]                   // behind the last one: the end
    mov r15, r14
3:  bl sp_pair
    cmn eax, #1
    b.eq 4f
    str rdx, [r12, r13, lsl #3]
    add r13, r13, #1
4:  add r15, r15, #SY_SIZE
    mov rax, r15
    sub rax, rax, r14
    lsr rax, rax, #SY_SHIFT
    cmp rax, rbp
    b.lo 3b
    mov r15, r13                    // the queue in order, from its last parent to the first
    lsr r15, r15, #1
5:  subs r15, r15, #1
    b.lo .Lsp_merge
    mov rcx, r15
    ldr rdx, [r12, rcx, lsl #3]
    bl sp_sink
    b 5b

.Lsp_merge:
    cbz r13, .Lsp_ids
    ldr r15, [r12]                  // the least; the last entry goes to its place
    sub r13, r13, #1
    ldr rdx, [r12, r13, lsl #3]
    mov ecx, #0
    bl sp_sink
    mov rax, r15
    lsr rax, rax, #32
    mov r15d, r15d
    lsl r15, r15, #SY_SHIFT
    add r15, r15, r14
    ldr t0w, [r15, #SY_PLACE]
    cmp t0w, eax
    b.ne .Lsp_merge
    ldr ecx, [r15, #SY_NEXT]        // it takes in the next one
    lsl rcx, rcx, #SY_SHIFT
    mov t0w, #-1
    add t1, r14, rcx
    str t0w, [t1, #SY_PLACE]
    add t0, r14, rcx
    ldr eax, [t0, #SY_NEXT]
    str eax, [r15, #SY_NEXT]
    lsl rax, rax, #SY_SHIFT
    mov rcx, r15
    sub rcx, rcx, r14
    lsr rcx, rcx, #SY_SHIFT
    add t0, r14, rax
    str ecx, [t0, #SY_LAST]
    bl sp_pair                      // what it is with the one behind that,
    bl sp_push
    cmp r15, r14
    b.eq .Lsp_merge
    ldr r15d, [r15, #SY_LAST]       // and the one before it with it
    lsl r15, r15, #SY_SHIFT
    add r15, r15, r14
    bl sp_pair
    bl sp_push
    b .Lsp_merge

.Lsp_ids:
    mov r15, r14                    // r15 = a symbol: the bytes r14d .. r13d
1:  ldr r14d, [r15]
    ldr eax, [r15, #SY_NEXT]
    lsl rax, rax, #SY_SHIFT
    adrp t1, sp_syms
    ldr t0, [t1, :lo12:sp_syms]
    add rax, rax, t0
    ldr r13d, [rax]
    mov r15, rax
    add rsi, rbx, r14
    mov edx, r13d
    sub edx, edx, r14d
    bl tok_find
    cmn rax, #1
    b.eq 2f
    adrp t0, sp_keys
    ldr rcx, [t0, :lo12:sp_keys]
    ldr t0w, [rcx, rax, lsl #2]
    cmn t0w, #1
    b.ne 3f
2:  add rsi, rbx, r14               // none that a merge gives: its bytes one by one, each a token of any kind
    mov edx, #1
    bl tok_find
    bl sp_put
    add r14d, r14d, #1
    cmp r14d, r13d
    b.lo 2b
    b 4f
3:  bl sp_put
4:  mov rax, r15
    adrp t1, sp_syms
    ldr t0, [t1, :lo12:sp_syms]
    sub rax, rax, t0
    lsr rax, rax, #SY_SHIFT
    cmp rax, rbp
    b.lo 1b
    POP r15
    POP r14
    POP r13
    POP r12
    POP rbp
    POP x30
    ret

# What the symbol r15 is with the next one -> eax = its place, and rdx = its entry; or eax = -1.
# Clobbers rcx, rsi, rdi, r8-r11.
sp_pair:
    PUSH x30
    mov eax, #-1
    ldr ecx, [r15, #SY_NEXT]
    cmp rcx, rbp
    b.hs 1f
    lsl rcx, rcx, #SY_SHIFT
    add t0, r14, rcx
    ldr ecx, [t0, #SY_NEXT]
    lsl rcx, rcx, #SY_SHIFT
    ldr esi, [r14, rcx]
    ldr edi, [r15]
    bl sp_look
1:  str eax, [r15, #SY_PLACE]
    mov rdx, r15
    sub rdx, rdx, r14
    lsr rdx, rdx, #SY_SHIFT
    mov ecx, eax
    lsl rcx, rcx, #32
    orr rdx, rdx, rcx
    POP x30
    ret

# The entry rdx into the queue, unless eax = -1 -> r13 = their number.  Clobbers rax, rcx, rsi.
sp_push:
    cmn eax, #1
    b.eq 3f
    mov rcx, r13
    add r13, r13, #1
1:
                                    // up, while the parent is greater
    cbz rcx, 2f
    sub rax, rcx, #1
    lsr rax, rax, #1
    ldr rsi, [r12, rax, lsl #3]
    cmp rsi, rdx
    b.ls 2f
    str rsi, [r12, rcx, lsl #3]
    mov rcx, rax
    b 1b
2:  str rdx, [r12, rcx, lsl #3]
3:  ret

# The entry rdx to the place rcx of the queue, or down from there, while a child is less.  Clobbers rax, rcx, rsi, rdi.
sp_sink:
1:  add rax, rcx, rcx
    add rax, rax, #1
    cmp rax, r13
    b.hs 3f
    ldr rsi, [r12, rax, lsl #3]
    add rdi, rax, #1
    cmp rdi, r13
    b.hs 2f
    ldr t0, [r12, rdi, lsl #3]
    cmp t0, rsi
    b.hs 2f
    ldr rsi, [r12, rdi, lsl #3]
    mov rax, rdi
2:  cmp rdx, rsi
    b.ls 3f
    str rsi, [r12, rcx, lsl #3]
    mov rcx, rax
    b 1b
3:  str rdx, [r12, rcx, lsl #3]
    ret

# Token rax to sp_to, when there is one (tok_ready has seen to it) and room.  Clobbers rcx.
sp_put:
    cmn rax, #1
    b.eq 1f
    adrp t1, sp_room
    ldr t0, [t1, :lo12:sp_room]
    cbz t0, 1f
    adrp t0, sp_to
    ldr rcx, [t0, :lo12:sp_to]
    str eax, [rcx]
    adrp t1, sp_to
    ldr t0, [t1, :lo12:sp_to]
    add t0, t0, #4
    adrp t2, sp_to
    str t0, [t2, :lo12:sp_to]
    adrp t1, sp_room
    ldr t0, [t1, :lo12:sp_room]
    sub t0, t0, #1
    adrp t2, sp_room
    str t0, [t2, :lo12:sp_room]
1:  ret
