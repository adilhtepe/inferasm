# AArch64.  Written by tools/a64/port.py from src/json.s: a change belongs there, or
# in tools/a64/hand/ (docs/arm64.md).  The registers have the names of a64/defs.inc.
#
# Minimal JSON reading and writing on zero-terminated text.  js_valid checks a whole
# document; the other routines validate nothing beyond what they need, and a malformed
# document ends a walk early (value pointer 0) without reading past its end.
.include "defs.inc"

.text
.globl str_end, js_ws, js_skip, js_get, js_first, js_next, js_obj_first, js_obj_val, js_obj_next
.globl js_unesc, utf8_put
.globl esc_put, js_str, js_num, js_copy, js_esc, js_is_str, js_valid

# rsi -> rsi at the next character that is not white space, al = that character.  Clobbers
# rax.
js_ws:
1:  ldrb t0w, [rsi]
    bfi rax, t0, #0, #8
    uxtb t0w, eax
    cmp t0w, #' '
    b.eq 2f
    uxtb t0w, eax
    cmp t0w, #10
    b.eq 2f
    uxtb t0w, eax
    cmp t0w, #13
    b.eq 2f
    uxtb t0w, eax
    cmp t0w, #9
    b.ne 3f
2:  add rsi, rsi, #1
    b 1b
3:  ret

# End of the string that starts at rsi ('"') -> rax = after the closing quote.
# Clobbers rcx.
str_end:
    add rax, rsi, #1
1:  ldrb t0w, [rax]
    bfi rcx, t0, #0, #8
    uxtb t0w, ecx
    cbz t0w, 3f
    uxtb t0w, ecx
    cmp t0w, #'"'
    b.eq 2f
    uxtb t0w, ecx
    cmp t0w, #'\\'
    b.ne 4f
    ldrb t0w, [rax, #1]
    cbz t0w, 3f
    add rax, rax, #1
4:  add rax, rax, #1
    b 1b
2:  add rax, rax, #1
3:  ret

# rsi = start of a value -> rax = first character after it.  Clobbers rcx, rdx, rsi.
js_skip:
    PUSH x30
    bl js_ws
    ldrb eax, [rsi]
    cmp eax, #'"'
    b.ne 199f
    POP x30
    b str_end
199:
    cmp eax, #'{'
    b.eq 1f
    cmp eax, #'['
    b.eq 1f
2:  ldrb eax, [rsi]                 // number or literal
    cbz eax, 3f
    cmp eax, #','
    b.eq 3f
    cmp eax, #'}'
    b.eq 3f
    cmp eax, #']'
    b.eq 3f
    cmp eax, #' '
    b.ls 3f
    add rsi, rsi, #1
    b 2b
3:  mov rax, rsi
    POP x30
    ret
1:  mov edx, #0                     // nesting depth
4:  ldrb eax, [rsi]
    cbz eax, 3b
    cmp eax, #'"'
    b.ne 5f
    bl str_end
    mov rsi, rax
    b 4b
5:  cmp eax, #'{'
    b.eq 6f
    cmp eax, #'['
    b.eq 6f
    cmp eax, #'}'
    b.eq 7f
    cmp eax, #']'
    b.eq 7f
    add rsi, rsi, #1
    b 4b
6:  add edx, edx, #1
    add rsi, rsi, #1
    b 4b
7:  add rsi, rsi, #1
    subs edx, edx, #1
    b.ne 4b
    mov rax, rsi
    POP x30
    ret

# First member of the object at rsi ('{') -> rax = its key ('"'), or 0.  Clobbers rsi.
js_obj_first:
    PUSH x30
    add rsi, rsi, #1
    bl js_ws
    mov eax, #0
    ldrb t0w, [rsi]
    cmp t0w, #'"'
    b.ne 1f
    mov rax, rsi
1:  POP x30
    ret

# rsi = key ('"') -> rax = its value.  Clobbers rcx, rsi.
js_obj_val:
    PUSH x30
.Ljs_obj_val_in:
    bl str_end
    mov rsi, rax
    bl js_ws
    ldrb t0w, [rsi]
    cmp t0w, #':'
    b.ne 1f
    add rsi, rsi, #1
1:  bl js_ws
    mov rax, rsi
    POP x30
    ret

# rsi = a member's value -> rax = the next key, or 0.  Clobbers rcx, rdx, rsi.
js_obj_next:
    PUSH x30
    bl js_skip
    mov rsi, rax
    bl js_ws
    uxtb t0w, eax
    cmp t0w, #','
    b.ne 1f
    add rsi, rsi, #1
    bl js_ws
    uxtb t0w, eax
    cmp t0w, #'"'
    b.ne 1f
    mov rax, rsi
    POP x30
    ret
1:  mov eax, #0                     // (the character of js_ws is no pointer)
    POP x30
    ret

# Value of a key of the object at rsi ('{'; anything else gives 0).
# rdi = zero-terminated key -> rax = value, or 0.  Clobbers rcx, rdx, rsi, r8, r9.
js_get:
    PUSH x30
    mov eax, #0
    cbz rsi, 9f
    ldrb t0w, [rsi]
    cmp t0w, #'{'
    b.ne 9f
    bl js_obj_first
1:  cbz rax, 9f
    mov r8, rax
    mov ecx, #0                     // compare the key
2:  ldrb t0w, [rdi, rcx]
    bfi rdx, t0, #0, #8
    add t1, r8, rcx
    ldrb t0w, [t1, #1]
    bfi r9, t0, #0, #8
    uxtb t0w, edx
    cbz t0w, 3f
    uxtb t0w, edx
    uxtb t1w, r9d
    cmp t0w, t1w
    b.ne 4f
    add rcx, rcx, #1
    b 2b
3:  uxtb t0w, r9d
    cmp t0w, #'"'
    b.ne 4f
    mov rsi, r8
    b .Ljs_obj_val_in
4:  mov rsi, r8
    bl js_obj_val
    mov rsi, rax
    bl js_obj_next
    b 1b
9:  POP x30
    ret

# First element of the array at rsi ('['; anything else gives 0) -> rax, or 0.
# Clobbers rsi.
js_first:
    PUSH x30
    mov eax, #0
    cbz rsi, 1f
    ldrb t0w, [rsi]
    cmp t0w, #'['
    b.ne 1f
    add rsi, rsi, #1
    bl js_ws
    mov eax, #0                     // (js_ws leaves a character in al)
    ldrb t0w, [rsi]
    cmp t0w, #']'
    b.eq 1f
    ldrb t0w, [rsi]
    cbz t0w, 1f
    mov rax, rsi
1:  POP x30
    ret

# rsi = an element -> rax = the next element, or 0.  Clobbers rcx, rdx, rsi.
js_next:
    PUSH x30
    bl js_skip
    mov rsi, rax
    bl js_ws
    mov eax, #0
    ldrb t0w, [rsi]
    cmp t0w, #','
    b.ne 1f
    add rsi, rsi, #1
    bl js_ws
    mov rax, rsi
1:  POP x30
    ret

# ZF set when the value at rsi is the string in rdi (zero-terminated, compared without
# unescaping).  Clobbers rax, rcx.
js_is_str:
    ldrb t0w, [rsi]
    cmp t0w, #'"'
    b.ne 3f
    mov ecx, #0
1:  ldrb t0w, [rdi, rcx]
    bfi rax, t0, #0, #8
    uxtb t0w, eax
    cbz t0w, 2f
    uxtb t0w, eax
    add t2, rsi, rcx
    ldrb t1w, [t2, #1]
    cmp t0w, t1w
    b.ne 3f
    add rcx, rcx, #1
    b 1b
2:  add t1, rsi, rcx
    ldrb t0w, [t1, #1]
    cmp t0w, #'"'
3:  ret

# Up to four hex digits at rsi -> eax; stops in front of a character that is not a hex
# digit (the zero at the end of the text is one).  rsi advances.  Clobbers rcx, rdx, r8.
hex4:
    mov eax, #0
    mov ecx, #4
1:  ldrb edx, [rsi]
    sub r8d, edx, #48
    cmp r8d, #9
    b.ls 2f
    orr edx, edx, #0x20
    sub r8d, edx, #97
    cmp r8d, #5
    b.hi 3f
    add r8d, r8d, #10
2:  lsl eax, eax, #4
    orr eax, eax, r8d
    add rsi, rsi, #1
    subs ecx, ecx, #1
    b.ne 1b
3:  ret

# The escape whose backslash was just read: rsi = the character after it -> eax = the code
# point it stands for, or -1 for nothing (end of the text, or a byte that is not ASCII:
# that byte is left for the caller to read).  rsi advances.  Clobbers rcx, rdx, r8.
js_unesc:
    PUSH x30
    ldrb eax, [rsi]
    cbz eax, 8f
    cmp eax, #0x80
    b.hs 8f
    add rsi, rsi, #1
    cmp eax, #'n'
    b.ne 1f
    mov eax, #10
    POP x30
    ret
1:  cmp eax, #'t'
    b.ne 2f
    mov eax, #9
    POP x30
    ret
2:  cmp eax, #'r'
    b.ne 3f
    mov eax, #13
    POP x30
    ret
3:  cmp eax, #'b'
    b.ne 4f
    mov eax, #8
    POP x30
    ret
4:  cmp eax, #'f'
    b.ne 5f
    mov eax, #12
    POP x30
    ret
5:  cmp eax, #'u'
    b.ne 9f                         // \" \\ \/ and anything else: the character itself
    bl hex4
    mov edx, eax
    and edx, edx, #0xfc00
    mov t0w, #0xd800
    cmp edx, t0w
    b.ne 6f
    ldrb t0w, [rsi]                 // a low surrogate must follow
    cmp t0w, #'\\'
    b.ne 7f
    ldrb t0w, [rsi, #1]
    cmp t0w, #'u'
    b.ne 7f
    PUSH rax
    PUSH rsi
    add rsi, rsi, #2
    bl hex4
    POP r8                          // where the second escape began
    POP rdx
    mov ecx, eax
    and ecx, ecx, #0xfc00
    mov t0w, #0xdc00
    cmp ecx, t0w
    b.eq 51f
    mov rsi, r8                     // not a low surrogate: it is read again as itself
    b 7f
51: sub edx, edx, #53248
    sub edx, edx, #2048
    lsl edx, edx, #10
    and eax, eax, #0x3ff
    add eax, eax, edx
    add eax, eax, #65536
    POP x30
    ret
6:  mov t0w, #0xdc00                // a low surrogate alone
    cmp edx, t0w
    b.ne 9f
7:  mov eax, #0xfffd                // half a pair: the replacement character
    POP x30
    ret
8:  mov eax, #-1
9:  POP x30
    ret

# Code point eax as UTF-8 at rdi (rdi advances).  Clobbers eax, edx.
utf8_put:
    cmp eax, #0x80
    b.hs 1f
    strb eax, [rdi]
    add rdi, rdi, #1
    ret
1:  cmp eax, #0x800
    b.hs 2f
    mov edx, eax
    lsr edx, edx, #6
    orr t0w, edx, #0xc0
    bfi rdx, t0, #0, #8
    strb edx, [rdi]
    and t0w, eax, #0x3f
    bfi rax, t0, #0, #8
    orr t0w, eax, #0x80
    bfi rax, t0, #0, #8
    strb eax, [rdi, #1]
    add rdi, rdi, #2
    ret
2:  cmp eax, #65536
    b.hs 3f
    mov edx, eax
    lsr edx, edx, #12
    orr edx, edx, #0xe0
    strb edx, [rdi]
    mov edx, eax
    lsr edx, edx, #6
    and t0w, edx, #0x3f
    bfi rdx, t0, #0, #8
    orr t0w, edx, #0x80
    bfi rdx, t0, #0, #8
    strb edx, [rdi, #1]
    and t0w, eax, #0x3f
    bfi rax, t0, #0, #8
    orr t0w, eax, #0x80
    bfi rax, t0, #0, #8
    strb eax, [rdi, #2]
    add rdi, rdi, #3
    ret
3:  mov edx, eax
    lsr edx, edx, #18
    orr edx, edx, #0xf0
    strb edx, [rdi]
    mov edx, eax
    lsr edx, edx, #12
    and edx, edx, #0x3f
    orr edx, edx, #0x80
    strb edx, [rdi, #1]
    mov edx, eax
    lsr edx, edx, #6
    and t0w, edx, #0x3f
    bfi rdx, t0, #0, #8
    orr t0w, edx, #0x80
    bfi rdx, t0, #0, #8
    strb edx, [rdi, #2]
    and t0w, eax, #0x3f
    bfi rax, t0, #0, #8
    orr t0w, eax, #0x80
    bfi rax, t0, #0, #8
    strb eax, [rdi, #3]
    add rdi, rdi, #4
    ret

# Decode the string at rsi ('"') to UTF-8 at rdi.  The output is never longer than the
# input.  Bytes 0xff, which no UTF-8 text holds and which mark special tokens in the
# rendered prompt, are dropped.
# Returns rdi = end of the output, rax = after the closing quote.
# Clobbers rcx, rdx, rsi, r8.
js_str:
    PUSH x30
    add rsi, rsi, #1
1:  ldrb eax, [rsi]
    cbz eax, 9f
    add rsi, rsi, #1
    cmp eax, #'"'
    b.eq 9f
    cmp eax, #'\\'
    b.eq 2f
    cmp eax, #0xff
    b.eq 1b
    strb eax, [rdi]
    add rdi, rdi, #1
    b 1b
2:  bl js_unesc
    tbnz eax, #31, 1b
    bl utf8_put
    b 1b
9:  mov rax, rsi
    POP x30
    ret

# Number at rsi -> xmm0 (double); 0 when there are no digits.  Clobbers rax, rcx, rdx, rsi,
# r8, xmm1, xmm2, xmm3.
js_num:
    movi v0.4s, #0
    mov edx, #0                     // negative
    ldrb t0w, [rsi]
    cmp t0w, #'-'
    b.ne 1f
    mov edx, #1
    add rsi, rsi, #1
1:  mov rax, #10
    scvtf d2, rax
2:  ldrb eax, [rsi]
    sub eax, eax, #'0'
    cmp eax, #9
    b.hi 3f
    fmul d0, d0, d2
    scvtf d1, eax
    fadd d0, d0, d1
    add rsi, rsi, #1
    b 2b
3:  ldrb t0w, [rsi]
    cmp t0w, #'.'
    b.ne 6f
    add rsi, rsi, #1
    mov eax, #1
    scvtf d1, eax                   // place value
4:  ldrb eax, [rsi]
    sub eax, eax, #'0'
    cmp eax, #9
    b.hi 6f
    fdiv d1, d1, d2
    scvtf d3, eax
    fmul d3, d3, d1
    fadd d0, d0, d3
    add rsi, rsi, #1
    b 4b
6:  ldrb eax, [rsi]
    orr eax, eax, #0x20
    uxtb t0w, eax
    cmp t0w, #'e'
    b.ne 9f
    add rsi, rsi, #1
    mov ecx, #0                     // negative exponent
    ldrb t0w, [rsi]
    cmp t0w, #'+'
    b.eq 7f
    ldrb t0w, [rsi]
    cmp t0w, #'-'
    b.ne 8f
    mov ecx, #1
7:  add rsi, rsi, #1
8:  mov r8d, #0                     // the exponent, at most 400
81: ldrb eax, [rsi]
    sub eax, eax, #'0'
    cmp eax, #9
    b.hi 82f
    add rsi, rsi, #1
    mov t0w, #10
    mul r8d, r8d, t0w
    add r8d, r8d, eax
    cmp r8d, #400
    b.ls 81b
    mov r8d, #400
    b 81b
82: cbz r8d, 9f
    cbnz ecx, 83f
    fmul d0, d0, d2
    sub r8d, r8d, #1
    b 82b
83: fdiv d0, d0, d2
    sub r8d, r8d, #1
    b 82b
9:  cbz edx, 13f
    movi v1.4s, #0
    fsub d0, d1, d0
13: ret

# Copy the value at rsi to rdi the way llama.cpp's template engine writes JSON (its
# tojson): no white space except one blank after ',' and ':'; every string decoded and
# written again with the escapes of esc_put, other characters as UTF-8.  Numbers and
# literals are copied as they are.  The output is at most six times the input.
# Returns rdi = end of the copy.  Clobbers rax, rcx, rdx, rsi, r8, r9.
js_copy:
    PUSH x30
    bl js_ws
    PUSH rsi
    bl js_skip
    POP rsi
    mov r9, rax                     // end of the value
1:  cmp rsi, r9
    b.hs 9f
    ldrb eax, [rsi]
    add rsi, rsi, #1
    cmp eax, #'"'
    b.eq 5f
    cmp eax, #' '
    b.ls 1b
    strb eax, [rdi]
    add rdi, rdi, #1
    cmp eax, #','
    b.eq 4f
    cmp eax, #':'
    b.ne 1b
4:  mov t0w, #' '
    strb t0w, [rdi]
    add rdi, rdi, #1
    b 1b
5:  mov t0w, #'"'
    strb t0w, [rdi]
    add rdi, rdi, #1
6:  cmp rsi, r9
    b.hs 8f
    ldrb eax, [rsi]
    add rsi, rsi, #1
    cmp eax, #'"'
    b.eq 8f
    cmp eax, #'\\'
    b.ne 7f
    bl js_unesc
    tbnz eax, #31, 6b
    cmp eax, #0x80
    b.lo 71f
    bl utf8_put
    b 6b
7:  cmp eax, #0xff                  // see js_str
    b.eq 6b
71: bl esc_put
    b 6b
8:  mov t0w, #'"'
    strb t0w, [rdi]
    add rdi, rdi, #1
    b 1b
9:  POP x30
    ret

.section .rodata
hexdig:
    .ascii "0123456789abcdef"
.text

# The byte al as part of the inside of a JSON string at rdi (rdi advances): \" \\ \b \f
# \n \r \t, other control characters as \u00xx, everything else as it is.
# Clobbers rax, rcx, r8.
esc_put:
    uxtb t0w, eax
    cmp t0w, #'"'
    b.eq 2f
    uxtb t0w, eax
    cmp t0w, #'\\'
    b.eq 2f
    uxtb t0w, eax
    cmp t0w, #0x20
    b.lo 3f
    strb eax, [rdi]
    add rdi, rdi, #1
    ret
2:  mov t0w, #'\\'
    strb t0w, [rdi]
    strb eax, [rdi, #1]
    add rdi, rdi, #2
    ret
3:  mov t0w, #'n'
    bfi rcx, t0, #0, #8
    uxtb t0w, eax
    cmp t0w, #10
    b.eq 4f
    mov t0w, #'t'
    bfi rcx, t0, #0, #8
    uxtb t0w, eax
    cmp t0w, #9
    b.eq 4f
    mov t0w, #'r'
    bfi rcx, t0, #0, #8
    uxtb t0w, eax
    cmp t0w, #13
    b.eq 4f
    mov t0w, #'b'
    bfi rcx, t0, #0, #8
    uxtb t0w, eax
    cmp t0w, #8
    b.eq 4f
    mov t0w, #'f'
    bfi rcx, t0, #0, #8
    uxtb t0w, eax
    cmp t0w, #12
    b.eq 4f
    uxtb eax, eax
    movz t0w, #0x755c               // "\u00"
    movk t0w, #0x3030, lsl #16
    str t0w, [rdi]
    LA rcx, hexdig
    mov r8d, eax
    lsr r8d, r8d, #4
    ldrb t0w, [rcx, r8]
    bfi r8, t0, #0, #8
    strb r8d, [rdi, #4]
    and eax, eax, #15
    ldrb t0w, [rcx, rax]
    bfi rax, t0, #0, #8
    strb eax, [rdi, #5]
    add rdi, rdi, #6
    ret
4:  mov t0w, #'\\'
    strb t0w, [rdi]
    strb ecx, [rdi, #1]
    add rdi, rdi, #2
    ret

# Write rdx bytes at rsi to rdi as the inside of a JSON string (at most six times as
# long).  A byte that is not part of a UTF-8 character becomes U+FFFD: the model can
# produce such bytes (a token that is the first half of a character, then one that does
# not complete it), and what the server sends must be JSON.  Returns rdi = end.
# Clobbers rax, rcx, rdx, rsi, r8.
js_esc:
    PUSH x30
    add rdx, rdx, rsi
1:  cmp rsi, rdx
    b.hs 9f
    ldrb eax, [rsi]
    cmp eax, #0x80
    b.hs 2f
    add rsi, rsi, #1
    bl esc_put
    b 1b
2:  mov ecx, #1                     // bytes that must follow, and what the first of them may be
    mov r8d, #0xbf80                // (low byte: least, next byte: most)
    cmp eax, #0xc2
    b.lo 7f
    cmp eax, #0xe0
    b.lo 3f
    mov ecx, #2
    b.ne 21f
    mov r8d, #0xbfa0
21: cmp eax, #0xed
    b.ne 22f
    mov r8d, #0x9f80
22: cmp eax, #0xf0
    b.lo 3f
    mov ecx, #3
    b.ne 23f
    mov r8d, #0xbf90
23: cmp eax, #0xf4
    b.hi 7f
    b.ne 3f
    mov r8d, #0x8f80
3:  add rax, rsi, rcx
    cmp rax, rdx
    b.hs 7f
    ldrb t0w, [rsi, #1]
    bfi rax, t0, #0, #8
    uxtb t0w, eax
    uxtb t1w, r8d
    cmp t0w, t1w
    b.lo 7f
    lsr r8d, r8d, #8
    uxtb t0w, eax
    cmp t0w, r8d
    b.hi 7f
    cmp ecx, #2
    b.lo 5f
    ldrb t0w, [rsi, #2]
    bfi rax, t0, #0, #8
    and t0w, eax, #0xc0
    bfi rax, t0, #0, #8
    uxtb t0w, eax
    cmp t0w, #0x80
    b.ne 7f
    cmp ecx, #3
    b.lo 5f
    ldrb t0w, [rsi, #3]
    bfi rax, t0, #0, #8
    and t0w, eax, #0xc0
    bfi rax, t0, #0, #8
    uxtb t0w, eax
    cmp t0w, #0x80
    b.ne 7f
5:  add ecx, ecx, #1
6:  ldrb t0w, [rsi]
    bfi rax, t0, #0, #8
    strb eax, [rdi]
    add rsi, rsi, #1
    add rdi, rdi, #1
    subs ecx, ecx, #1
    b.ne 6b
    b 1b
7:  mov t0w, #0xbfef                // not UTF-8: U+FFFD in its place
    strh t0w, [rdi]
    mov t0w, #0xbd
    strb t0w, [rdi, #2]
    add rdi, rdi, #3
    add rsi, rsi, #1
    b 1b
9:  POP x30
    ret

# Is the zero-terminated text at rsi exactly one JSON value (white space around it
# allowed)?  -> eax = 0 no, 1 object, 2 array, 3 number, 4 true or false, 5 null,
# 6 string.  At most 64 levels of nesting.  Clobbers rcx, rdx, rsi, r8.
js_valid:
    PUSH x30
    PUSH rbx
    PUSH r12
    sub sp, sp, #80                 // the open containers: '{' or '['
    mov ebx, #0
    bl js_ws
    ldrb r12d, [rsi]
.Lv_value:
    bl js_ws
    ldrb t0w, [rsi]
    bfi rax, t0, #0, #8
    uxtb t0w, eax
    cmp t0w, #'{'
    b.ne 1f
    cmp ebx, #64
    b.hs .Lv_no
    strb eax, [sp, rbx]
    add ebx, ebx, #1
    add rsi, rsi, #1
    bl js_ws
    ldrb t0w, [rsi]
    cmp t0w, #'}'
    b.ne .Lv_key
    b .Lv_close
1:  uxtb t0w, eax
    cmp t0w, #'['
    b.ne 2f
    cmp ebx, #64
    b.hs .Lv_no
    strb eax, [sp, rbx]
    add ebx, ebx, #1
    add rsi, rsi, #1
    bl js_ws
    ldrb t0w, [rsi]
    cmp t0w, #']'
    b.ne .Lv_value
    b .Lv_close
2:  uxtb t0w, eax
    cmp t0w, #'"'
    b.ne 3f
    bl .Lv_str
    b.lo .Lv_no
    b .Lv_after
3:  uxtb t0w, eax
    cmp t0w, #'-'
    b.eq 4f
    sub ecx, eax, #48
    uxtb t0w, ecx
    cmp t0w, #9
    b.hi 5f
4:  bl .Lv_num
    b.lo .Lv_no
    b .Lv_after
5:  LA rdx, v_true
    uxtb t0w, eax
    cmp t0w, #'t'
    b.eq 6f
    LA rdx, v_false
    uxtb t0w, eax
    cmp t0w, #'f'
    b.eq 6f
    LA rdx, v_null
    uxtb t0w, eax
    cmp t0w, #'n'
    b.ne .Lv_no
6:  ldrb t0w, [rdx]                 // a literal, letter by letter
    bfi rcx, t0, #0, #8
    uxtb t0w, ecx
    cbz t0w, .Lv_after
    uxtb t0w, ecx
    ldrb t1w, [rsi]
    cmp t0w, t1w
    b.ne .Lv_no
    add rdx, rdx, #1
    add rsi, rsi, #1
    b 6b
.Lv_key:
    bl js_ws
    ldrb t0w, [rsi]
    cmp t0w, #'"'
    b.ne .Lv_no
    bl .Lv_str
    b.lo .Lv_no
    bl js_ws
    ldrb t0w, [rsi]
    cmp t0w, #':'
    b.ne .Lv_no
    add rsi, rsi, #1
    b .Lv_value
.Lv_close:
    add rsi, rsi, #1
    sub ebx, ebx, #1
.Lv_after:
    cbz ebx, .Lv_end
    bl js_ws
    ldrb t0w, [rsi]
    bfi rax, t0, #0, #8
    add t1, sp, rbx
    ldrb t0w, [t1, #-1]
    bfi rcx, t0, #0, #8
    uxtb t0w, eax
    cmp t0w, #','
    b.ne 7f
    add rsi, rsi, #1
    uxtb t0w, ecx
    cmp t0w, #'{'
    b.eq .Lv_key
    b .Lv_value
7:  add t0w, ecx, #2                // '{' + 2 = '}', '[' + 2 = ']'
    bfi rcx, t0, #0, #8
    uxtb t0w, eax
    uxtb t1w, ecx
    cmp t0w, t1w
    b.eq .Lv_close
.Lv_no:
    mov eax, #0
    b 9f
.Lv_end:
    bl js_ws
    ldrb t0w, [rsi]
    cbnz t0w, .Lv_no
    mov eax, #1
    uxtb t0w, r12d
    cmp t0w, #'{'
    b.eq 9f
    mov eax, #2
    uxtb t0w, r12d
    cmp t0w, #'['
    b.eq 9f
    mov eax, #6
    uxtb t0w, r12d
    cmp t0w, #'"'
    b.eq 9f
    mov eax, #4
    uxtb t0w, r12d
    cmp t0w, #'t'
    b.eq 9f
    uxtb t0w, r12d
    cmp t0w, #'f'
    b.eq 9f
    mov eax, #5
    uxtb t0w, r12d
    cmp t0w, #'n'
    b.eq 9f
    mov eax, #3
9:  add sp, sp, #80
    POP r12
    POP rbx
    POP x30
    ret
# A string at rsi ('"'): rsi -> after it, CF set when it is not a JSON string.
.Lv_str:
    add rsi, rsi, #1
1:  ldrb eax, [rsi]
    cmp eax, #0x20
    b.lo 8f                         // a control character or the end of the text
    add rsi, rsi, #1
    cmp eax, #'"'
    b.eq 7f
    cmp eax, #'\\'
    b.ne 1b
    ldrb eax, [rsi]
    add rsi, rsi, #1
    cmp eax, #'u'
    b.eq 3f
    LA rdx, v_esc
2:  ldrb t0w, [rdx]
    bfi rcx, t0, #0, #8
    uxtb t0w, ecx
    cbz t0w, 8f
    add rdx, rdx, #1
    uxtb t0w, ecx
    cmp t0w, eax
    b.ne 2b
    b 1b
3:  mov ecx, #4
4:  ldrb eax, [rsi]
    sub edx, eax, #48
    cmp edx, #9
    b.ls 5f
    orr eax, eax, #0x20
    sub edx, eax, #97
    cmp edx, #5
    b.hi 8f
5:  add rsi, rsi, #1
    subs ecx, ecx, #1
    b.ne 4b
    b 1b
7:  cmp xzr, xzr
    ret
8:  cmn xzr, xzr
    ret
# A number at rsi: rsi -> after it, CF set when it is not a JSON number.
.Lv_num:
    ldrb t0w, [rsi]
    cmp t0w, #'-'
    b.ne 1f
    add rsi, rsi, #1
1:  ldrb eax, [rsi]
    cmp eax, #'0'
    b.ne 2f
    add rsi, rsi, #1
    b 4f
2:  sub eax, eax, #'1'
    cmp eax, #8
    b.hi 8f
3:  add rsi, rsi, #1                // digits
    ldrb eax, [rsi]
    sub eax, eax, #'0'
    cmp eax, #9
    b.ls 3b
4:  ldrb t0w, [rsi]
    cmp t0w, #'.'
    b.ne 6f
    add rsi, rsi, #1
    ldrb eax, [rsi]
    sub eax, eax, #'0'
    cmp eax, #9
    b.hi 8f
5:  add rsi, rsi, #1
    ldrb eax, [rsi]
    sub eax, eax, #'0'
    cmp eax, #9
    b.ls 5b
6:  ldrb t0w, [rsi]
    bfi rax, t0, #0, #8
    orr t0w, eax, #0x20
    bfi rax, t0, #0, #8
    uxtb t0w, eax
    cmp t0w, #'e'
    b.ne 7f
    add rsi, rsi, #1
    ldrb eax, [rsi]
    cmp eax, #'+'
    b.eq 61f
    cmp eax, #'-'
    b.ne 62f
61: add rsi, rsi, #1
62: ldrb eax, [rsi]
    sub eax, eax, #'0'
    cmp eax, #9
    b.hi 8f
63: add rsi, rsi, #1
    ldrb eax, [rsi]
    sub eax, eax, #'0'
    cmp eax, #9
    b.ls 63b
7:  cmp xzr, xzr
    ret
8:  cmn xzr, xzr
    ret

.section .rodata
v_true:
    .asciz "true"
v_false:
    .asciz "false"
v_null:
    .asciz "null"
v_esc:
    .asciz "\"\\/bfnrt"
