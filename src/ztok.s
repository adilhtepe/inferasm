# Tokenizer: what src/tok.s gained after its code had its place.
#
#   tok_none, mrg_none   the messages for an array of tokens or of merges without elements
#   tok_ready            the end of tok_init: every byte must be a token
#   tok_long, tok_short  tables for the symbols of a piece that is longer than the tables
#                        of tok.s (MAX_SYM symbols), so that a piece of any length is
#                        merged as one
#
# The file is linked last, as every z*.s file, so that no code of the files before it
# moves; its strings are in .text and its variables in zvars, behind .bss (src/zenv.s).
# tok.s reaches it through calls and jumps that came out of the padding of its own code.
.include "defs.inc"

.section zvars,"aw",@nobits
.balign 8
.globl sym_off_p, sym_rank_p, sym_new_p
sym_off_p:  .skip 8                 # the tables bpe_piece works in: sym_off, sym_rank and
sym_rank_p: .skip 8                 # sym_new of tok.s, or for a long piece the memory of
sym_new_p:  .skip 8                 # tok_long
sym_map:    .skip 8                 # the memory of tok_long, 0 = none
sym_len:    .skip 8                 # its bytes
.globl tk_kind, tk_types, tk_ntypes
tk_kind:    .skip 8                 # the tokenizer of the file, TK_* (hp_tok, zhparam.s)
tk_types:   .skip 8                 # the kinds of the tokens in the file, i32 (tk_marks, zhparam.s)
tk_ntypes:  .skip 8                 # and their number; 0 with "qwen4" and where the file has none

.text
    NAMED e_tokn0, "inferasm: tokenizer.ggml.tokens of the model file is empty\n"
    NAMED e_mrgn0, "inferasm: tokenizer.ggml.merges of the model file is empty\n"
    NAMED e_tokbyte, "inferasm: the vocabulary of the model file has no token for one of the 256 bytes\n"
    NAMED e_toklong, "inferasm: a piece of text without a break has 4 GiB or more\n"

.balign 16
.globl tok_none, mrg_none, tok_ready, tok_long, tok_short, tk_cls, tk_whole, tk_len

# The kinds of tokenizers (llama.cpp names them).  "qwen2", of the Qwen2 and Qwen3 files,
# differs from "qwen4" in two things.  Its expression has no marks beside the letters: a
# combining character is what a punctuation mark is.  And a piece that is a token is not
# taken whole: it is merged like any other piece.  "llama-bpe", of the Llama 3 files, has
# no marks beside the letters either; it takes a whole piece as "qwen4" does; and up to
# three digits (characters of the class of numbers) are one piece, not each its own.
# "smaug-bpe", of the SmolLM3 files, splits as "llama-bpe" does and merges a piece that is
# a token as "qwen2" does.  "refact", of the Granite files, does that too and has another
# expression (tk_gpt2).  "granite-docling", of the files of Granite 4.2, is "refact" without
# its cuts at every digit.
# "qwen35" has the expression of "qwen4" and merges every piece, as "qwen2" does.
# "tekken", of Mistral's files since Nemo, takes a whole piece as "qwen4" does and has an
# expression of its own, in which a capital letter behind a small one begins a piece (tk_tek).
# "minicpm5", of the MiniCPM5 files, is "llama-bpe" with the text cut before and behind every
# three digits first: whitespace before a digit is whitespace at an end.
# "seed-coder" is "qwen2", but a line feed behind other characters is no part of their piece.
# "falcon3" is "llama-bpe", but a tab is a piece by itself: the file has it as an added token.
#
# In pretok_len (tok.s), in the place of its calls of cls_at, with its input and output.
tk_cls:
    call cls_at
    cmp qword ptr [rip+tk_kind], TK_QWEN4
    je 1f
    cmp qword ptr [rip+tk_kind], TK_QWEN35
    je 1f
    and edx, ~2                     # CL_M of tok.s
1:  ret

# In bpe_piece (tok.s), in the place of its first call of tok_find (is the whole piece a
# token?), with its input and output: -> rax = -1 where such a piece is merged too.  A mark
# (a control token, or one that the makers of the file added) is none: MiniCPM5's "<function"
# is one piece, and in a text it stands for its letters.
tk_whole:
    test qword ptr [rip+tk_kind], ~TK_LLAMA     # ("qwen4" is 0)
    jz 1f
    cmp qword ptr [rip+tk_kind], TK_TEKKEN
    je 1f
    cmp qword ptr [rip+tk_kind], TK_FALCON
    je 1f
    cmp qword ptr [rip+tk_kind], TK_MINI
    jne 3f
1:  call tok_find
    cmp rax, [rip+tk_ntypes]
    jae 2f                          # (-1 too)
    mov rcx, [rip+tk_types]
    mov ecx, [rcx+rax*4]
    sub ecx, 3                      # 3 control, 4 added
    cmp ecx, 1
    jbe 3f
2:  ret
3:  mov rax, -1
    ret

# In tok_encode (tok.s), in the place of its call of pretok_len, with its input and output:
# with "llama-bpe", "smaug-bpe", "minicpm5" and "falcon3" a piece that begins with a digit gets up to two more.
# (No other piece has a digit in it, so only the first character has to be looked at.)
tk_len:
    cmp qword ptr [rip+tk_kind], TK_REFACT
    je tk_gpt2
    cmp qword ptr [rip+tk_kind], TK_GPT2
    je tk_gpt2
    cmp qword ptr [rip+tk_kind], TK_TEKKEN
    je tk_tek
    cmp qword ptr [rip+tk_kind], TK_MINI
    je 5f
    cmp qword ptr [rip+tk_kind], TK_SEED
    je 9f
    cmp qword ptr [rip+tk_kind], TK_FALCON
    je 15f
    call pretok_len
    cmp qword ptr [rip+tk_kind], TK_LLAMA
    jb 3f
    cmp qword ptr [rip+tk_kind], TK_SMAUG
    ja 3f
4:  push rbx
    push rax
    mov r8, r12
    call cls_at
    pop rax
    test dl, 4                      # CL_N of tok.s
    jz 2f
    add r8, rax                     # (pretok_len gave the one digit)
    mov ebx, 2
1:  call cls_at                     # (at the end of the text: another class)
    test dl, 4
    jz 11f
    add r8, rcx
    dec ebx
    jnz 1b
11: mov rax, r8
    sub rax, r12
2:  pop rbx
3:  ret
5:  mov r8, r12                     # whitespace, without a line feed, before a digit: all of it
6:  call tk_cls
    test dl, 16                     # CL_NL
    jnz 8f
    test dl, 8                      # CL_SP
    jz 7f
    add r8, rcx
    jmp 6b
7:  test dl, 4
    jz 8f
    mov rax, r8
    sub rax, r12
    jnz 3b
8:  call pretok_len
    jmp 4b
9:  call pretok_len
    push rax
    mov r8, r12
    cmp byte ptr [r8], ' '
    jne 10f
    inc r8
10: call tk_cls
    pop rax
    test dl, 8                      # CL_SP: whitespace alone: with its line feeds
    jnz 3b
13: mov cl, [r12+rax-1]             # (the first character is none)
    cmp cl, 10
    je 14f
    cmp cl, 13
    jne 3b
14: dec rax
    jmp 13b
15: cmp byte ptr [r12], 9
    jne 8b
    mov eax, 1
    ret

# The length of a piece for "granite-docling" and "refact", with the input and output of
# pretok_len: the expression of GPT-2,
#   's | 't | 're | 've | 'm | 'll | 'd | " "? L+ | " "? N+ | " "? [^ \s L N]+ | \s+ (?!\S) | \s+
# (small letters alone; CR and LF are whitespace as any other).  With "refact" the text is
# first cut before and behind every digit: a digit is a piece, and whitespace before one is
# whitespace at an end.
tk_gpt2:
    mov r8, r12
    call tk_cls
    test dl, 4                      # CL_N of tok.s
    jz 1f
    cmp qword ptr [rip+tk_kind], TK_REFACT
    je 8f
1:  cmp eax, 39
    jne 3f
    lea r9, [r12+1]
    cmp r9, r13
    jae 3f
    mov al, [r9]
    .irp c, 's', 't', 'm', 'd'
    cmp al, \c
    je 6f
    .endr
    inc r9
    cmp r9, r13
    jae 3f
    mov ax, [r12+1]                 # two characters
    cmp ax, 'r' | 'e' << 8
    je 7f
    cmp ax, 'v' | 'e' << 8
    je 7f
    cmp ax, 'l' | 'l' << 8
    je 7f
3:  cmp byte ptr [r12], ' '         # a blank goes with what follows
    jne 4f
    inc r8
4:  call tk_cls
    test dl, 8 | 128                # CL_SP, CL_END: whitespace is left
    jnz 10f
    mov r9d, edx
    and r9d, 1 | 4                  # CL_L letters, CL_N digits, 0 what is none of the four
    cmp r9d, 4
    jne 5f
    cmp qword ptr [rip+tk_kind], TK_REFACT
    je 10f
5:  add r8, rcx                     # the run of its kind
    call tk_cls
    test dl, 8 | 128
    jnz 9f
    and edx, 1 | 4
    cmp edx, r9d
    je 5b
9:  mov rax, r8
    sub rax, r12
    ret
6:  mov eax, 2
    ret
7:  mov eax, 3
    ret
8:  mov eax, ecx
    ret
10: mov r8, r12
11: call tk_cls
    test dl, 8
    jz 12f
    mov r9, r8                      # the last character of the run
    add r8, rcx
    jmp 11b
12: test dl, 128                    # at an end: all of it
    jnz 9b
    test dl, 4
    jz 13f
    cmp qword ptr [rip+tk_kind], TK_REFACT
    je 9b
13: cmp r9, r12                     # else all but the last, unless there is no other
    je 9b
    mov rax, r9
    sub rax, r12
    ret

# The length of a piece for "tekken", with the input and output of pretok_len.  With C = a letter
# or a mark that is none of a to z, and S = one that is none of A to Z:
#   [^\r\n L N]? C* S+ | [^\r\n L N]? C+ S* | N | " "? [^ \s L N]+ [\r\n/]* | \s* [\r\n]+ |
#   \s+ (?!\S) | \s+
# That is llama.cpp's; the tokenizer of the model has the capital and the small letters of all
# alphabets in the place of A to Z and a to z.  The tokens differ only where a small letter meets a
# capital one inside a word and the vocabulary joins the first with a part of the second, as with
# some pairs of Cyrillic, Armenian and Vietnamese letters (D136).
tk_tek:
    mov r8, r12
    call cls_at
    test dl, 4                      # CL_N
    jnz 8f
    test dl, 1                      # CL_L: no character before the letters
    jnz 3f
    cmp eax, 10
    je pretok_len
    cmp eax, 13
    je pretok_len
    push rdx
    add r8, rcx                     # one character, and letters behind it
    call .Ltk_case
    pop rdx
    test r9, r9
    jnz 7f
    test dl, 2                      # CL_M: a mark, by itself
    jnz 3f
    cmp r8, rsi
    jne 6f
    mov r8, r12                     # neither: a blank, and what is no letter, number or white space
    cmp byte ptr [r12], ' '
    jne 1f
    inc r8
1:  call cls_at
    test dl, 1 | 4 | 8 | 128        # CL_SP, CL_END
    jnz pretok_len                  # (white space at r12)
2:  add r8, rcx
    call cls_at
    test dl, 1 | 4 | 8 | 128
    jz 2b
21: cmp r8, r13
    jae 6f
    mov al, [r8]
    cmp al, 10
    je 22f
    cmp al, 13
    je 22f
    cmp al, '/'
    jne 6f
22: inc r8
    jmp 21b
3:  mov r8, r12
    call .Ltk_case
    test r9, r9
    jnz 7f
6:  mov rax, r8
    sub rax, r12
    ret
7:  mov rax, r9
    sub rax, r12
    ret
8:  mov eax, ecx
    ret

# r8 = where letters may begin -> rsi = the same; r9 = the end of C* S+ from there, or 0 when it does
# not fit; r8 = without it the end of C+, rsi when there is none.  Clobbers rax, rcx, rdx, r10, r11.
.Ltk_case:
    mov rsi, r8
    xor r9d, r9d                    # (the end of the last one that is both C and S)
1:  call cls_at
    test dl, 1 | 2
    jz 4f
    cmp eax, 'a'
    jb 2f
    cmp eax, 'z'
    jbe 3f
2:  add r8, rcx
    cmp eax, 0x80
    cmovae r9, r8
    jmp 1b
3:  add r8, rcx                     # a small letter: S as far as it goes
    call cls_at
    test dl, 1 | 2
    jz 31f
    cmp eax, 'A'
    jb 3b
    cmp eax, 'Z'
    ja 3b
31: mov r9, r8
4:  ret
.text

# Reached by a jump from tok_init when the array of tokens (tok_none) or of merges
# (mrg_none) has no element: stops the program with the message.  No return.
tok_none:
    lea rsi, [rip+e_tokn0]
    jmp die
mrg_none:
    lea rsi, [rip+e_mrgn0]
    jmp die

# The end of tok_init.  Each byte that a character of Unicode has must be a token: bpe_piece
# writes a symbol that is no token as its bytes, and a byte without a token would be lost
# without a word.  C0, C1 and F5 to FF are in no UTF-8 text, and F1 and F2 begin characters of the
# planes 4 to 11, where there are none: the files of Granite have no tokens for the first and F1,
# that of SmolLM2 none for F2 either, and a text with such a byte loses it (where the text is no
# UTF-8, llama.cpp puts U+FFFD in its place).  The files of SmolLM2 and Falcon 3 lack some control
# characters below the blank, too: a text loses them, as in llama.cpp.  Tab, line feed and carriage
# return are not among those.  With the tokenizer SPM llama.cpp ends at a byte without a token, so
# there the file is refused for F2 and the control characters.
# Then the tables of bpe_piece are those of tok.s.  No input, no output; stops the
# program when a byte has no token.  Clobbers rax, rcx, rdx, rsi, rdi, r8-r11.
tok_ready:
    push rbx
    xor ebx, ebx
1:  push rbx                        # the byte as a text of length 1
    mov rsi, rsp
    mov edx, 1
    call tok_find
    pop rbx
    cmp rax, -1
    jne 3f
    cmp ebx, 0xf5
    jae 3f
    cmp ebx, 0xf1
    je 3f
    cmp qword ptr [rip+tk_kind], TK_SPM
    je 4f
    cmp ebx, 0xf2
    je 3f
    cmp ebx, ' '
    jae 4f
    mov eax, 1 << 9 | 1 << 10 | 1 << 13
    bt eax, ebx
    jnc 3f
4:  mov eax, ebx
    and eax, -2
    cmp eax, 0xc0
    jne 2f
3:  inc ebx
    cmp ebx, 256
    jb 1b
    pop rbx
    jmp .Lown
2:  lea rsi, [rip+e_tokbyte]
    jmp die

# bpe_piece calls this for a piece of more than MAX_SYM bytes: memory for the offsets
# (u32, one more than symbols), the ranks (u32) and the marks (a byte each) of its
# symbols, which are its bytes at first.  r13 = bytes of the piece.  Sets sym_off_p,
# sym_rank_p and sym_new_p; tok_short gives the memory back.  Stops the program when the
# piece has 2^32 bytes or more (the offsets would not hold them) or the kernel refuses
# the memory.  Clobbers rax, rcx, rdx, rsi, rdi, r8-r11.
tok_long:
    mov rax, r13
    shr rax, 32
    jnz 1f
    lea rdi, [r13+r13*8+16]         # 4 (n + 1) + 4 n + n + 1 = 9 n + 5 bytes, and room
    mov [rip+sym_len], rdi
    call alloc
    mov [rip+sym_map], rax
    mov [rip+sym_off_p], rax
    lea rax, [rax+r13*4+4]
    mov [rip+sym_rank_p], rax
    lea rax, [rax+r13*4]
    mov [rip+sym_new_p], rax
    ret
1:  lea rsi, [rip+e_toklong]
    jmp die

# bpe_piece calls this when the symbols of a piece have become ids: after a long piece
# the memory of tok_long goes back to the system and the tables are those of tok.s
# again; after any other piece nothing happens.  Clobbers rax, rcx, rsi, rdi, r11.
tok_short:
    mov rdi, [rip+sym_map]
    test rdi, rdi
    jz 1f
    mov rsi, [rip+sym_len]
    mov eax, SYS_munmap
    syscall
    mov qword ptr [rip+sym_map], 0
    jmp .Lown
1:  ret

# The tables of tok.s are the tables of bpe_piece.  Clobbers rax.
.Lown:
    lea rax, [rip+sym_off]
    mov [rip+sym_off_p], rax
    lea rax, [rip+sym_rank]
    mov [rip+sym_rank_p], rax
    lea rax, [rip+sym_new]
    mov [rip+sym_new_p], rax
    ret
