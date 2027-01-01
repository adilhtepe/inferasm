# The walker of chat templates (D154): the nodes of zzzjread.s and a request -> the text of the prompt.
#
# A value is a tag in rax and a payload in rdx (zzzjinja.inc).  Texts are never changed once made.  They lie where they came from
# (the template) or in the area JT, and for a byte of JT the byte JT_SIZE further says who wrote it: 0 the template, 1 the
# client.  Every copy takes both along, and what an operation writes for a character (an escape, the other case) has the
# origin of that character.  So the prompt comes with a map, by which a mark that a client typed is told from one of the template.
#
# Two areas are filled from the front and emptied before each prompt, nothing is given back within one: JT, whose first part
# holds texts and whose second the output (a macro, a block and a filter write there, too, and take their text off again:
# jj_take), and JV for values, from whose end the lists of a JSON text being read grow down.
#
# A template is a program out of a file somebody else made: jj_left counts its steps, and what it copies, down; jj_deep how far it
# is inside itself.  Everything that goes wrong ends in jj_fail, which leaves jj_run with a message.
#
#   jj_begin    reads a template; once
#   jj_run      a request -> the prompt
#   jj_with     the same with variables that the caller sets
#   jj_command  the command `template`
#
# A routine jj_* keeps rbx, rbp and r12 to r15 and no other register, unless it says so.
#
# Linked in the section zcode (docs/agent-engineering.md, Code placement): nothing moves.
.include "defs.inc"
.include "zzzjinja.inc"

.equ JV_SIZE, 128 << 20
.equ JJ_STEPS, 64 << 20             # steps and 16-byte pieces copied for one prompt
.equ JJ_DEEP, 1000

.section zvars,"aw",@nobits
.balign 64
jj_t:       .skip 8                 # JT
jw_no:      .skip 24                # a number as text, and a zero behind it
jj_v:       .skip 8                 # JV
jj_tp:      .skip 8                 # the next free byte of the texts,
jj_op:      .skip 8                 # of the output,
jj_vp:      .skip 8                 # of the values,
jj_ve:      .skip 8                 # and where the lists of a JSON text begin that grow down
jj_left:    .skip 8
jj_deep:    .skip 8
jj_at:      .skip 8                 # where in the template the statement at hand stands
jj_fr:      .skip 8                 # the innermost frame: {the one around it, its variables {next, name, tag, payload}}
jj_root:    .skip 8                 # the template's statements
jj_loop:    .skip 8                 # the name `loop`
jj_bos:     .skip 8
jj_eos:     .skip 8
jj_fns:     .skip FN_N*8            # the names of the functions
jj_rest:    .skip 16                # and `varargs` and `kwargs`, 0 when the template has no such name
jj_cap:     .skip 16                # the text of the block a filter stands at
jj_sp:      .skip 8
jj_em:      .skip 8                 # the message of jj_fail, its length
jj_en:      .skip 8
jj_now:     .skip 8                 # the time for strftime_now, in seconds
jd_ind:     .skip 8                 # tojson: blanks a level, -1 = all on one line
jd_asc:     .skip 8                 # 1: escapes for what is not ASCII
jd_sort:    .skip 8
jd_item:    .skip 16                # what stands between items and behind a key: length and address
jd_key:     .skip 16

.section zcode,"ax",@progbits
.balign 32
.globl jj_begin, jj_run, jj_command, jj_now, jj_at, jj_point, jj_space
.globl jx_room, jx_steps, jj_t, jj_with, jj_unread, jj_client, jj_json, jj_dumped, jj_set, jj_alloc, jj_out, jj_outv, jj_op, jj_take     # zzzjserve.s
.weak err_cstr                          # (as in zzsys.s)

.macro FAIL what
    lea rsi, [rip+jx_\what]
    jmp jj_fail
.endm
.macro FX name, text
jx_\name:   .asciz "\text"
.endm
    FX steps, "the chat template takes too many steps for this request"
    FX deep, "the chat template calls itself too often"
    FX room, "the texts the chat template makes are too long"
    FX vroom, "the lists the chat template makes are too long"
    FX undef, "the chat template asks for a part of something that is not there"
    FX iter, "the chat template goes through something that is no list"
    FX type, "the chat template computes with values that do not go together"
    FX order, "the chat template compares values that have no order"
    FX zero, "the chat template divides by zero"
    FX range, "the chat template computes with whole numbers that are too large"
    FX digits, "the request has a number of more than 100 characters"
    FX form, "the chat template makes a number of a text in a form that is not known"
    FX call, "the chat template calls something that is no function"
    FX margs, "the chat template calls something with arguments it does not take"
    FX unpack, "the chat template takes a list apart that has another length"
    FX ns, "the chat template sets a member of something that is no namespace"
    FX str, "the chat template writes something that has no text"
    FX json, "the chat template writes something as JSON that is none"
    FX value, "the chat template looks for something that is not in the list"
    FX date, "the chat template asks for a date in a form that is not known"
    FX object, "the request is not an object"

# rsi = a message: leaves jj_run.
jj_fail:
    xor edx, edx
1:  cmp byte ptr [rsi+rdx], 0
    je jj_failn
    inc rdx
    jmp 1b
jj_failn:                           # rdx = its length
    mov [rip+jj_em], rsi
    mov [rip+jj_en], rdx
    mov rsp, [rip+jj_sp]
    mov eax, 1
    jmp jj_leave

# rcx = bytes about to be copied or looked at: their share of the steps.  Keeps the registers but rcx.
jj_cost:
    shr rcx, 4
    sub [rip+jj_left], rcx
    js 1f
    ret
1:  FAIL steps

# rdi = bytes -> rax = as many, rounded up to 16, among the values.  Clobbers rcx, rdi.
jj_alloc:
    add rdi, 15
    and rdi, -16
    mov rcx, rdi
    call jj_cost
    mov rax, [rip+jj_vp]
    add rdi, rax
    cmp rdi, [rip+jj_ve]
    ja 1f
    mov [rip+jj_vp], rdi
    ret
1:  FAIL vroom

# ---- output and texts -------------------------------------------------------------------------------------------------------

# Appends the rdx bytes at rsi to the output, with where they come from.  Clobbers rax, rcx, rsi, rdi.
jj_out:
    test rdx, rdx
    jz 9f
    lea rcx, [rdx+16]
    call jj_cost
    mov rdi, [rip+jj_op]
    mov rax, [rip+jj_t]
    lea rcx, [rax+JT_SIZE]
    sub rcx, rdi
    cmp rdx, rcx
    ja jj_full
    mov rcx, rdx
    sub rax, rsi
    neg rax                         # where the source lies in JT, if it does
    cmp rdx, 16
    jb 3f
    push rsi
    push rdi
    rep movsb
    mov [rip+jj_op], rdi
    pop rdi
    pop rsi
    add rdi, JT_SIZE
    mov rcx, rdx
    cmp rax, JT_SIZE
    jae 2f
    add rsi, JT_SIZE
    rep movsb
    ret
2:  xor eax, eax
    rep stosb
    ret
3:  add [rip+jj_op], rcx            # a few bytes, one by one
    cmp rax, JT_SIZE
    jae 5f
4:  mov al, [rsi]
    mov [rdi], al
    mov al, [rsi+JT_SIZE]
    mov [rdi+JT_SIZE], al
    inc rsi
    inc rdi
    dec rcx
    jnz 4b
    ret
5:  mov al, [rsi]
    mov [rdi], al
    mov byte ptr [rdi+JT_SIZE], 0
    inc rsi
    inc rdi
    dec rcx
    jnz 5b
9:  ret
jj_full:
    FAIL room

# The same with r8b as the origin of all of them.
jj_outo:
    push rdx
    call jj_out
    pop rdx
    mov rdi, [rip+jj_op]
    add rdi, JT_SIZE
    mov rcx, rdx
1:  test rcx, rcx
    jz 2f
    dec rdi
    mov [rdi], r8b
    dec rcx
    jmp 1b
2:  ret

# Where the byte at rsi comes from -> r8d.  Clobbers rax.
jj_origin:
    mov rax, rsi
    sub rax, [rip+jj_t]
    xor r8d, r8d
    cmp rax, JT_SIZE
    jae 1f
    movzx r8d, byte ptr [rsi+JT_SIZE]
1:  ret

# A zero-terminated text of the program's.  Clobbers rax, rcx, rdx, rsi, rdi.
jj_outc:
    xor edx, edx
1:  cmp byte ptr [rsi+rdx], 0
    je jj_out
    inc rdx
    jmp 1b

# al = a character of the template's.  Clobbers rcx, rdx, rsi, rdi.
jj_outb:
    push rax
    mov rsi, rsp
    mov edx, 1
    call jj_out
    pop rax
    ret

# The output from rdi on becomes a text of its own -> rax, rdx.  Clobbers rcx, rsi, rdi.
jj_take:
    mov rsi, rdi
    mov rdx, [rip+jj_op]
    sub rdx, rdi
    mov [rip+jj_op], rdi
    mov rdi, [rip+jj_tp]
    mov rax, [rip+jj_t]
    add rax, JT_TEXT
    sub rax, rdi
    cmp rdx, rax
    ja jj_full
    mov rcx, rdx
    call jj_cost
    push rdi
    push rsi
    mov rcx, rdx
    rep movsb
    mov [rip+jj_tp], rdi
    pop rsi
    pop rdi
    push rdi
    add rsi, JT_SIZE
    add rdi, JT_SIZE
    mov rcx, rdx
    rep movsb
    mov rax, rdx
    pop rdx
    shl rax, 8
    or rax, V_STR
    ret

# rdx = a number with a sign, rax its tag.
jj_outi:
    sub rsp, 40
    mov r9, rdx
    shr eax, 8                      # V_CLI
    mov r8d, eax
    mov rax, rdx
    test rax, rax
    jns 1f
    neg rax
1:  lea rsi, [rsp+32]
    mov ecx, 10
2:  xor edx, edx
    div rcx
    add dl, '0'
    dec rsi
    mov [rsi], dl
    test rax, rax
    jnz 2b
    test r9, r9
    jns 3f
    dec rsi
    mov byte ptr [rsi], '-'
3:  lea rdx, [rsp+32]
    sub rdx, rsi
    call jj_outo
    add rsp, 40
    ret

# Python's str() of rax, rdx into the output.  Clobbers rax, rcx, rdx, rsi, rdi, r8, r9.
jj_outv:
    movzx ecx, al
    cmp ecx, V_STR
    jne 1f
0:  mov rsi, rdx
    shr rax, 8
    mov rdx, rax
    jmp jj_out
1:  cmp ecx, V_NUM
    je 0b
    cmp ecx, V_INT
    je jj_outi
2:  cmp ecx, V_UNDEF
    je 9f
    lea rsi, [rip+jw_None]
    cmp ecx, V_NONE
    je jj_outc
    cmp ecx, V_BOOL
    jne 3f
    lea rsi, [rip+jw_False]
    test rdx, rdx
    jz jj_outc
    lea rsi, [rip+jw_True]
    jmp jj_outc
3:  cmp ecx, V_MAP
    jbe jj_repr
jj_notext:
    FAIL str
9:  ret
jw_None:    .asciz "None"
jw_Undef:   .asciz "Undefined"
jw_False:   .asciz "False"
jw_True:    .asciz "True"

# Python's repr() of rax, rdx into the output.
jj_repr:
    movzx ecx, al
    lea rsi, [rip+jw_Undef]
    cmp ecx, V_UNDEF
    je jj_outc
    cmp ecx, V_STR
    je .Lr_str
    cmp ecx, V_LIST
    jb jj_outv
    cmp ecx, V_MAP
    ja jj_notext
    push rbx
    push r12
    push r13
    push r14
    mov r12, rax
    mov r13, rdx
    shr r12, 8                      # the count
    mov ebx, ecx
    xor r14d, r14d
    call jj_in
    mov al, '['
    cmp ebx, V_LIST
    je 1f
    mov al, '('
    cmp ebx, V_TUPLE
    je 1f
    mov al, '{'
1:  call jj_outb
2:  cmp r14, r12
    jae 5f
    test r14, r14
    jz 3f
    lea rsi, [rip+jw_comma]
    call jj_outc
3:  mov rax, [r13]
    mov rdx, [r13+8]
    call jj_repr
    add r13, 16
    cmp ebx, V_MAP
    jne 4f
    lea rsi, [rip+jw_colon]
    call jj_outc
    mov rax, [r13]
    mov rdx, [r13+8]
    call jj_repr
    add r13, 16
4:  inc r14
    jmp 2b
5:  mov al, ']'
    cmp ebx, V_LIST
    je 7f
    mov al, '}'
    cmp ebx, V_MAP
    je 7f
    cmp r12, 1
    jne 6f
    mov al, ','
    call jj_outb
6:  mov al, ')'
7:  call jj_outb
    dec qword ptr [rip+jj_deep]
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
jw_comma:   .asciz ", "
jw_colon:   .asciz ": "

.Lr_str:                            # in ' unless it has ' and no "
    push rbx
    push r12
    push r13
    push r14
    mov r12, rdx
    shr rax, 8
    lea r13, [rdx+rax]
    mov ebx, 0x27
    xor ecx, ecx
    mov rsi, r12
1:  cmp rsi, r13
    jae 2f
    mov al, [rsi]
    inc rsi
    cmp al, '"'
    je 3f
    cmp al, 0x27
    jne 1b
    mov ecx, 1
    jmp 1b
2:  test ecx, ecx
    jz 3f
    mov ebx, '"'
3:  mov eax, ebx
    call jj_outb
4:  cmp r12, r13
    jae 9f
    mov rsi, r12
    call jj_point                   # eax = the character, edx its bytes
    mov r14, rdx
    mov rsi, r12
    cmp eax, '\\'
    je 5f
    cmp eax, ebx
    je 5f
    cmp eax, 0x20
    jb 6f
    cmp eax, 0x7f
    jb 45f
    call jj_print
    jne 6f
45: mov rdx, r14
    call jj_out
    jmp 8f
5:  call jj_origin
    lea rsi, [rip+jw_back]
    mov edx, 1
    call jj_outo
    mov rsi, r12
    jmp 45b
6:  mov r9d, eax                    # \n \r \t \xHH \uHHHH
    mov rsi, r12
    call jj_origin
    lea rsi, [rip+jw_n]
    mov edx, 2
    cmp r9d, 10
    je 7f
    lea rsi, [rip+jw_r]
    cmp r9d, 13
    je 7f
    lea rsi, [rip+jw_t]
    cmp r9d, 9
    je 7f
    mov ecx, 'x'
    mov edx, 2
    cmp r9d, 0x100
    jb 65f
    mov ecx, 'u'
    mov edx, 4
    cmp r9d, 0x10000
    jb 65f
    mov ecx, 'U'
    mov edx, 8
65: mov eax, r9d
    call jj_hex
    jmp 8f
7:  call jj_outo
8:  add r12, r14
    jmp 4b
9:  mov eax, ebx
    call jj_outb
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
jw_back:    .ascii "\\"
jw_n:       .ascii "\\n"
jw_r:       .ascii "\\r"
jw_t:       .ascii "\\t"

# The character eax as \, the letter cl and edx hexadecimal digits, of the origin r8b.
jj_hex:
    sub rsp, 24
    mov byte ptr [rsp], '\\'
    mov [rsp+1], cl
    lea rdi, [rsp+rdx+1]
    lea r9, [rdx+2]
1:  mov ecx, eax
    and ecx, 15
    shr eax, 4
    add cl, '0'
    cmp cl, '9'
    jbe 2f
    add cl, 'a'-'9'-1
2:  mov [rdi], cl
    dec rdi
    dec edx
    jnz 1b
    mov rsi, rsp
    mov rdx, r9
    call jj_outo
    add rsp, 24
    ret

# Does Python write the character eax (above 0x7e) as it is? -> the flag Z.  Keeps every register.
jj_print:
    push rsi
    lea rsi, [rip+jw_hidden]
1:  cmp eax, [rsi]
    jb 7f
    cmp eax, [rsi+4]
    jbe 8f
    add rsi, 8
    jmp 1b
7:  cmp eax, eax
    pop rsi
    ret
8:  test rsp, rsp
    pop rsi
    ret
.balign 4
# Controls, blanks, marks of format and direction, what is for private use; not what no character has yet.
jw_hidden:
    .long 0x7f, 0xa0, 0xad, 0xad, 0x600, 0x605, 0x61c, 0x61c, 0x6dd, 0x6dd, 0x70f, 0x70f, 0x890, 0x891, 0x8e2, 0x8e2, 0x1680, 0x1680
    .long 0x180e, 0x180e, 0x2000, 0x200f, 0x2028, 0x202f, 0x205f, 0x206f, 0x3000, 0x3000, 0xd800, 0xf8ff, 0xfeff, 0xfeff
    .long 0xfff0, 0xfffb, 0xfffe, 0xffff, 0x110bd, 0x110bd, 0x110cd, 0x110cd, 0x13430, 0x1343f, 0x1bca0, 0x1bca3, 0x1d173, 0x1d17a
    .long 0xe0000, 0xe00ff, 0xe01f0, 0x10ffff, -1

jj_in:                              # one level deeper; keeps every register
    inc qword ptr [rip+jj_deep]
    cmp qword ptr [rip+jj_deep], JJ_DEEP
    ja 1f
    ret
1:  FAIL deep

# ---- characters -------------------------------------------------------------------------------------------------------------

# The character at rsi -> eax, edx = its bytes; for a byte that begins none itself and 1.  The text has at least 3 bytes
# behind it.
# Clobbers rcx.
jj_point:
    movzx eax, byte ptr [rsi]
    mov edx, 1
    cmp eax, 0xc2
    jb 9f
    movzx ecx, byte ptr [rsi+1]
    xor ecx, 0x80
    cmp ecx, 0x3f
    ja 9f
    cmp eax, 0xe0
    jae 1f
    and eax, 0x1f
    shl eax, 6
    or eax, ecx
    mov edx, 2
    ret
1:  push rbx
    movzx ebx, byte ptr [rsi+2]
    xor ebx, 0x80
    cmp ebx, 0x3f
    ja 8f
    shl ecx, 6
    or ecx, ebx
    cmp eax, 0xf0
    jae 2f
    and eax, 0x0f
    shl eax, 12
    or eax, ecx
    pop rbx
    cmp eax, 0x800
    jb 7f
    mov ecx, eax
    and ecx, 0xf800
    cmp ecx, 0xd800
    je 7f
    mov edx, 3
    ret
2:  movzx ebx, byte ptr [rsi+3]
    xor ebx, 0x80
    cmp ebx, 0x3f
    ja 8f
    shl ecx, 6
    or ecx, ebx
    and eax, 0x0f
    shl eax, 18
    or eax, ecx
    pop rbx
    cmp eax, 0x10000
    jb 7f
    cmp eax, 0x10ffff
    ja 7f
    mov edx, 4
    ret
7:  movzx eax, byte ptr [rsi]
    ret
8:  pop rbx
9:  ret

# Is the character eax white space for Python's str? -> the flag Z.  Keeps every register.
jj_space:
    cmp eax, ' '
    je 9f
    ja 1f
    cmp eax, 9
    jb 9f
    cmp eax, 13
    jbe 8f
    cmp eax, 0x1c
    jb 7f
    jmp 8f
1:  cmp eax, 0x85
    jb 9f
    je 9f
    cmp eax, 0xa0
    je 9f
    cmp eax, 0x1680
    jb 9f
    je 9f
    cmp eax, 0x2000
    jb 9f
    cmp eax, 0x200a
    jbe 8f
    cmp eax, 0x2028
    je 9f
    cmp eax, 0x2029
    je 9f
    cmp eax, 0x202f
    je 9f
    cmp eax, 0x205f
    je 9f
    cmp eax, 0x3000
    ret
7:  test rsp, rsp
    ret
8:  cmp eax, eax
9:  ret

# The characters of the rcx bytes at rsi -> rax.  Clobbers rcx, rdx, rsi, rdi.
jj_chars:
    mov rdx, rcx
    shl rcx, 2                      # (byte by byte)
    call jj_cost
    xor eax, eax
    lea rdi, [rsi+rdx]
1:  cmp rsi, rdi
    jae 3f
    mov cl, [rsi]
    inc rsi
    and cl, 0xc0
    cmp cl, 0x80
    je 1b
    inc rax
    jmp 1b
3:  ret

# rax characters into the text rsi .. rdi -> rsi (at most rdi).  Clobbers rax, rcx.
jj_skip:
    test rax, rax
    jle 4f
    push rsi
1:  cmp rsi, rdi
    jae 35f
2:  inc rsi
    cmp rsi, rdi
    jae 3f
    mov cl, [rsi]
    and cl, 0xc0
    cmp cl, 0x80
    je 2b
3:  dec rax
    jnz 1b
35: pop rax
    mov rcx, rsi
    sub rcx, rax
    shl rcx, 2
    jmp jj_cost
4:  ret

# The rdx bytes at rdi in the text rsi .. rcx -> rax = where, 0 = nowhere.  Clobbers r8, r9, r10; keeps the others.
jj_find:
    mov r9, rcx
    sub r9, rdx                     # the last place
    mov rax, rsi
    push rcx
    cmp r9, rsi
    jb 85f
    test rdx, rdx
    jz 9f
    mov r8b, [rdi]
1:  cmp rax, r9
    ja 8f
    cmp [rax], r8b
    je 2f
    inc rax
    jmp 1b
2:  mov ecx, 1
3:  cmp rcx, rdx
    jae 9f
    mov r10b, [rdi+rcx]
    cmp [rax+rcx], r10b
    jne 4f
    inc rcx
    jmp 3b
4:  add rcx, 16
    call jj_cost
    inc rax
    jmp 1b
8:  mov rcx, rax
    sub rcx, rsi
    call jj_cost
85: xor eax, eax
    pop rcx
    ret
9:  mov rcx, rax
    sub rcx, rsi
    add rcx, 16
    call jj_cost
    pop rcx
    ret

# ---- values -----------------------------------------------------------------------------------------------------------------

# Is rax, rdx true? -> the flag Z when it is not.  Keeps rax and rdx.
jj_true:
    movzx ecx, al
    cmp ecx, V_NUM
    je 3f
    ja 2f
    cmp ecx, V_BOOL
    jae 1f
    cmp ecx, ecx                    # undefined, none
    ret
1:  test rdx, rdx
    ret
2:  cmp ecx, V_MAP
    ja 4f
    cmp rax, 0x100                  # texts and lists: not empty
    jb 5f
4:  test rsp, rsp
    ret
5:  cmp ecx, ecx
    ret
3:  vxorpd xmm1, xmm1, xmm1
    vucomisd xmm1, [rdx-8]
    push rdx
    seta cl
    setb dl
    or cl, dl
    pop rdx
    test cl, cl
    ret

# The number rax, rdx (V_BOOL, V_INT, V_NUM) as a double -> xmm0.
jj_float:
    cmp al, V_NUM
    jne 1f
    vmovsd xmm0, [rdx-8]
    ret
1:  vcvtsi2sd xmm0, xmm0, rdx
    ret

# Is rdi, rsi the same value as rax, rdx? -> the flag Z.
jj_eq:
    dec qword ptr [rip+jj_left]
    js jj_nosteps
    movzx ecx, dil
    movzx r8d, al
    cmp ecx, V_BOOL
    jb 2f
    cmp ecx, V_NUM
    ja 2f
    cmp r8d, V_BOOL                 # numbers
    jb 19f
    cmp r8d, V_NUM
    ja 19f
    cmp ecx, V_NUM
    je 1f
    cmp r8d, V_NUM
    je 1f
    cmp rsi, rdx
    ret
1:  sub rsp, 24
    mov [rsp], rdi
    mov [rsp+8], rsi
    call jj_float
    mov rax, [rsp]
    mov rdx, [rsp+8]
    vmovsd [rsp+16], xmm0
    call jj_float
    vmovsd xmm1, [rsp+16]
    add rsp, 24
    vucomisd xmm0, xmm1
    sete cl
    cmp cl, 1
    ret
19: test rsp, rsp
    ret
2:  cmp ecx, r8d
    jne 9f
    cmp ecx, V_NONE
    jbe 8f                          # (one undefined is as the other)
    cmp ecx, V_STR
    je 3f
    cmp ecx, V_MAP
    jbe 4f
    cmp rsi, rdx                    # the same namespace, macro
    ret
3:  cmp rdi, rax                    # texts: the length first
    jne 9f
    cmp rsi, rdx
    je 9f
    mov rcx, rax
    shr rcx, 8
    push rcx
    add rcx, 128                    # (to fetch the two takes longer than to compare them)
    call jj_cost
    pop rcx
    mov rdi, rdx
    test rcx, rcx                   # (none: the same)
    jz 77f
    repe cmpsb
77:
    ret
4:  cmp rdi, rax
    jne 9f
    shr rax, 8
    jz 8f
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov rbx, rax                    # how many are left
    mov r12, rsi
    mov r13, rdx
    mov r14, rdi                    # the tag of both
    call jj_in
5:  dec qword ptr [rip+jj_left]
    js jj_nosteps
    cmp r14b, V_MAP
    je 6f
    mov rdi, [r12]
    mov rsi, [r12+8]
    mov rax, [r13]
    mov rdx, [r13+8]
    add r12, 16
    add r13, 16
    call jj_eq
    jne 7f
    dec rbx
    jnz 5b
    jmp 7f
6:  mov rdi, [r12]                  # maps: in any order
    mov rsi, [r12+8]
    mov rax, r14
    mov rdx, r13
    call jj_mget
    jc 7f
    mov rdi, [r12+16]
    mov rsi, [r12+24]
    add r12, 32
    call jj_eq
    jne 7f
    dec rbx
    jnz 5b
7:  dec qword ptr [rip+jj_deep]
    test rbx, rbx                   # 0: all of them were the same
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
8:  cmp ecx, ecx
9:  ret
jj_nosteps:
    FAIL steps

# The value of the key rdi, rsi in the map rax, rdx -> rax, rdx and the flag C clear; or C set, when it has none.
jj_mget:
    push rbx
    push r12
    push r13
    push r14
    mov r12, rax
    shr r12, 8
    mov rbx, rdx
    mov r13, rdi
    mov r14, rsi
    mov rcx, r12
    call jj_cost
1:  test r12, r12
    jz 8f
    mov rax, [rbx]
    cmp r13b, V_STR
    jne 2f
    cmp rax, r13                    # (most differ in length)
    jne 3f
2:  mov rdi, r13
    mov rsi, r14
    mov rdx, [rbx+8]
    call jj_eq
    je 4f
3:  add rbx, 32
    dec r12
    jmp 1b
4:  mov rax, [rbx+16]
    mov rdx, [rbx+24]
    clc
    jmp 9f
8:  stc
9:  pop r14
    pop r13
    pop r12
    pop rbx
    ret

# Is rdi, rsi before rax, rdx? -> the flags of an unsigned comparison of the two (below, equal, above).  Numbers, or two texts.
jj_order:
    movzx ecx, dil
    movzx r8d, al
    cmp ecx, V_STR
    jne 2f
    cmp r8d, V_STR
    jne 9f
    shr rdi, 8
    shr rax, 8
    mov r8, rdi
    mov r9, rax
    mov rcx, rdi
    cmp rcx, rax
    cmova rcx, rax                  # the bytes both have (the order of UTF-8 is that of the characters)
    push rcx
    call jj_cost
    pop rcx
    mov rdi, rdx
    test rcx, rcx                   # (none: the same)
    jz 77f
    repe cmpsb
77:
    jne 1f
    cmp r8, r9
    ret
1:  movzx eax, byte ptr [rsi-1]
    movzx ecx, byte ptr [rdi-1]
    cmp eax, ecx
    ret
2:  cmp ecx, V_BOOL
    jb 9f
    cmp ecx, V_NUM
    ja 9f
    cmp r8d, V_BOOL
    jb 9f
    cmp r8d, V_NUM
    ja 9f
    cmp ecx, V_NUM
    je 3f
    cmp r8d, V_NUM
    je 3f
    mov rcx, 0x8000000000000000     # signed, as if they were not
    add rsi, rcx
    add rdx, rcx
    cmp rsi, rdx
    ret
3:  sub rsp, 24
    mov [rsp], rax
    mov [rsp+8], rdx
    mov rax, rdi
    mov rdx, rsi
    call jj_float
    mov rax, [rsp]
    mov rdx, [rsp+8]
    vmovsd [rsp+16], xmm0
    call jj_float
    vmovsd xmm1, [rsp+16]
    add rsp, 24
    vucomisd xmm1, xmm0
    seta al
    setb cl
    cmp al, cl
    ret
9:  FAIL order

# Is rdi, rsi in rax, rdx? -> eax = 1 or 0.
jj_isin:
    movzx ecx, al
    cmp ecx, V_STR
    jne 1f
    cmp dil, V_STR
    jne 9f
    shr rdi, 8                      # a text in a text
    shr rax, 8
    lea rcx, [rdx+rax]
    mov rax, rsi
    mov rsi, rdx
    mov rdx, rdi
    mov rdi, rax
    call jj_find
    test rax, rax
    setne al
    movzx eax, al
    ret
1:  cmp ecx, V_MAP
    jne 2f
    call .Lf_hashk
    call jj_mget
    setnc al
    movzx eax, al
    ret
2:  cmp ecx, V_UNDEF
    je 7f
    cmp ecx, V_LIST
    je 3f
    cmp ecx, V_TUPLE
    je 3f
    cmp ecx, V_GEN
    jne 9f
    push rdx                        # what is behind the one that is found is still to come
    push rdi
    push rsi
    call jj_list
    pop rsi
    pop rdi
    shl rax, 8
    call .Lq_in
    pop rdx
    test eax, eax
    jz 35f
    mov [rdx], r8
    mov [rdx+8], r9
35: ret
3:
.Lq_in:                             # -> eax; r8, r9 = how many are behind it, and where
    push rbx
    push r12
    push r13
    push r14
    mov rbx, rdx
    mov r12, rax
    shr r12, 8
    mov r13, rdi
    mov r14, rsi
4:  test r12, r12
    jz 5f
    dec qword ptr [rip+jj_left]
    js jj_nosteps
    mov rdi, r13
    mov rsi, r14
    mov rax, [rbx]
    mov rdx, [rbx+8]
    call jj_eq
    je 45f
    add rbx, 16
    dec r12
    jmp 4b
45: mov eax, 1
    lea r8, [r12-1]
    lea r9, [rbx+16]
    jmp 6f
5:  xor eax, eax
6:  pop r14
    pop r13
    pop r12
    pop rbx
    ret
7:  xor eax, eax
    ret
9:  FAIL type

# rax, rdx as a list to go through -> rax = the count, rdx = the values.  A map gives its keys, a text its characters; a
# generator is empty
# from then on.
jj_list:
    movzx ecx, al
    shr rax, 8
    cmp ecx, V_LIST
    je 9f
    cmp ecx, V_TUPLE
    je 9f
    cmp ecx, V_MAP
    je 1f
    cmp ecx, V_STR
    je 3f
    xor eax, eax
    cmp ecx, V_UNDEF
    je 9f
    cmp ecx, V_GEN
    je 0f
    FAIL iter
0:  mov rax, [rdx]
    mov qword ptr [rdx], 0
    mov rdx, [rdx+8]
    ret
1:  push rbx                        # the keys
    push r12
    mov rbx, rdx
    mov r12, rax
    mov rdi, rax
    shl rdi, 4
    call jj_alloc
    mov rdi, rax
    mov rcx, r12
2:  test rcx, rcx
    jz 5f
    mov rdx, [rbx]
    mov [rdi], rdx
    mov rdx, [rbx+8]
    mov [rdi+8], rdx
    add rbx, 32
    add rdi, 16
    dec rcx
    jmp 2b
3:  push rbx                        # the characters
    push r12
    mov rbx, rdx
    mov rsi, rdx
    mov rcx, rax
    call jj_chars
    mov r12, rax
    mov rdi, rax
    shl rdi, 4
    call jj_alloc
    mov r8, rax
    mov r9, rax
    mov rdi, r12
4:  test rdi, rdi
    jz 45f
    mov rsi, rbx
    call jj_point
    mov [r9+8], rbx
    add rbx, rdx
    shl rdx, 8
    or rdx, V_STR
    mov [r9], rdx
    add r9, 16
    dec rdi
    jmp 4b
45: mov rax, r8
5:  mov rdx, rax
    mov rax, r12
    pop r12
    pop rbx
9:  ret

# ---- variables --------------------------------------------------------------------------------------------------------------

# A frame inside that at hand.  Clobbers rax, rcx, rdi.
jj_push:
    mov edi, 16
    call jj_alloc
    mov rcx, [rip+jj_fr]
    mov [rax], rcx
    mov qword ptr [rax+8], 0
    mov [rip+jj_fr], rax
    ret
jj_pop:
    mov rcx, [rip+jj_fr]
    mov rcx, [rcx]
    mov [rip+jj_fr], rcx
    ret

# The name rdi -> rax, rdx = its value.  Clobbers rcx, rsi.
jj_look:
    mov rcx, [rip+jj_fr]
    xor eax, eax                    # four variables looked at are a step
1:  test rcx, rcx
    jz 4f
    mov rsi, [rcx+8]
    inc rax
2:  test rsi, rsi
    jz 3f
    cmp [rsi+8], rdi
    je 5f
    inc rax
    mov rsi, [rsi]
    jmp 2b
3:  mov rcx, [rcx]
    jmp 1b
4:  shr rax, 2
    sub [rip+jj_left], rax
    js jj_nosteps
    xor eax, eax
    xor edx, edx
    ret
5:  shr rax, 2
    sub [rip+jj_left], rax
    js jj_nosteps
    mov rax, [rsi+16]
    mov rdx, [rsi+24]
    ret

# The name rdi in the frame at hand = rax, rdx.  jj_setin: in the frame r8.  Clobbers rcx, rsi, r8.
jj_set:
    mov r8, [rip+jj_fr]
jj_setin:
    mov rsi, [r8+8]
    mov ecx, 4
1:  test rsi, rsi
    jz 2f
    cmp [rsi+8], rdi
    je 2f
    inc rcx
    mov rsi, [rsi]
    jmp 1b
2:  shr rcx, 2
    sub [rip+jj_left], rcx
    js jj_nosteps
    test rsi, rsi
    jnz 3f
    push rax
    push rdi
    mov edi, 32
    call jj_alloc
    mov rsi, rax
    pop rdi
    pop rax
    mov rcx, [r8+8]
    mov [rsi], rcx
    mov [r8+8], rsi
    mov [rsi+8], rdi
3:  mov [rsi+16], rax
    mov [rsi+24], rdx
    ret

# The member rsi, rcx its length, of the namespace rdx -> rax = its record {next, address, length, -, tag, payload}, 0 = none.
# Clobbers rdi, r8, r9.
jj_nsfind:
    mov rax, [rdx]
1:  test rax, rax
    jz 3f
    dec qword ptr [rip+jj_left]
    js jj_nosteps
    cmp [rax+16], rcx
    jne 2f
    mov rdi, [rax+8]
    mov r8, rsi
    mov r9, rcx
    add rcx, 128
    call jj_cost
    mov rcx, r9
    test rcx, rcx                   # (none: the same)
    jz 77f
    repe cmpsb
77:
    mov rsi, r8
    mov rcx, r9
    je 3f
2:  mov rax, [rax]
    jmp 1b
3:  ret

# That member = r10, r11.  Clobbers all but rbx, rbp, r12 to r15.
jj_nsset:
    call jj_nsfind
    test rax, rax
    jnz 1f
    push rcx
    mov edi, 48
    call jj_alloc
    pop rcx
    mov rdi, [rdx]
    mov [rax], rdi
    mov [rdx], rax
    mov [rax+8], rsi
    mov [rax+16], rcx
1:  mov [rax+32], r10
    mov [rax+40], r11
    ret

# What the node rdi (a name, names, a member) stands for = rax, rdx.
jj_assign:
    mov ecx, [rdi+N_KIND]
    cmp ecx, K_NAME
    jne 1f
    mov rdi, [rdi+N_A]
    jmp jj_set
1:  cmp ecx, K_NSREF
    jne 3f
    push rbx
    push r12
    push r13
    mov rbx, rdi
    mov r12, rax
    mov r13, rdx
    mov rdi, [rbx+N_A]
    call jj_look
    cmp al, V_NS
    je 2f
    FAIL ns
2:  mov rsi, [rbx+N_B]
    mov rcx, [rbx+N_C]
    mov r10, r12
    mov r11, r13
    call jj_nsset
    pop r13
    pop r12
    pop rbx
    ret
3:  push rbx                        # K_TUPLE
    push r12
    push r13
    mov rbx, [rdi+N_A]
    call jj_list
    mov r12, rax
    mov r13, rdx
4:  test rbx, rbx
    jz 5f
    test r12, r12
    jz 6f
    mov rdi, rbx
    mov rax, [r13]
    mov rdx, [r13+8]
    call jj_assign
    mov rbx, [rbx+N_NEXT]
    add r13, 16
    dec r12
    jmp 4b
5:  test r12, r12
    jz 7f
6:  FAIL unpack
7:  pop r13
    pop r12
    pop rbx
    ret

# ---- statements -------------------------------------------------------------------------------------------------------------

# The statements rdi -> eax = 0, or 1 when `break` and 2 when `continue` ended them.
jj_body:
    push rbx
    mov rbx, rdi
    call jj_in
1:  xor eax, eax
    test rbx, rbx
    jz 9f
    dec qword ptr [rip+jj_left]
    js jj_nosteps
    mov rdi, rbx
    mov rbx, [rbx+N_NEXT]
    mov eax, [rdi+N_POS]
    mov [rip+jj_at], rax
    call jj_stmt
    test eax, eax
    jz 1b
9:  dec qword ptr [rip+jj_deep]
    pop rbx
    ret

jj_stmt:
    mov eax, [rdi+N_KIND]
    lea rcx, [rip+jj_stab]
    movsxd rax, dword ptr [rcx+rax*4]
    add rax, rcx
    jmp rax
.balign 4
jj_stab:
    .long .Ls_data - jj_stab, .Ls_out - jj_stab, .Ls_if - jj_stab, .Ls_for - jj_stab
    .long .Ls_set - jj_stab, .Ls_setb - jj_stab, .Ls_macro - jj_stab, .Ls_filb - jj_stab
    .long .Ls_break - jj_stab, .Ls_cont - jj_stab, .Ls_body - jj_stab

.Ls_data:
    mov rax, [rdi+N_T]
    mov rdx, [rdi+N_P]
    call jj_outv
    xor eax, eax
    ret
.Ls_out:
    mov rdi, [rdi+N_A]
    call jj_ev
    call jj_outv
    xor eax, eax
    ret
.Ls_break:
    mov eax, 1
    ret
.Ls_cont:
    mov eax, 2
    ret
.Ls_body:
    mov rdi, [rdi+N_C]
    jmp jj_body

.Ls_if:
    push rdi
    mov rdi, [rdi+N_A]
    call jj_ev
    call jj_true
    pop rdi
    mov rax, [rdi+N_C]
    mov rdi, [rdi+N_B]
    jnz 1f
    mov rdi, rax
1:  jmp jj_body

.Ls_set:
    push rdi
    mov rdi, [rdi+N_B]
    call jj_ev
    pop rdi
    mov rdi, [rdi+N_A]
    call jj_assign
    xor eax, eax
    ret

.Ls_macro:
    push rbx
    mov rbx, rdi
    mov edi, 16
    call jj_alloc
    mov [rax], rbx
    mov rcx, [rip+jj_fr]
    mov [rax+8], rcx
    mov rdx, rax
    mov eax, V_MACRO
    mov rdi, [rbx+N_A]
    call jj_set
    pop rbx
    xor eax, eax
    ret

# The body of a block that stands in a frame of its own and whose output becomes a text -> rax, rdx, and ecx = 0; or ecx as
# jj_body has it
# when `break` or `continue` left it: its text is gone then.  rdi = the statements.
jj_block:
    push rbx
    mov rbx, [rip+jj_op]
    push rdi
    call jj_push
    pop rdi
    call jj_body
    push rax
    call jj_pop
    pop rcx
    mov rdi, rbx
    test ecx, ecx
    jnz 1f
    call jj_take
    xor ecx, ecx
    pop rbx
    ret
1:  mov [rip+jj_op], rdi
    pop rbx
    ret

.Ls_setb:
.Ls_filb:
    push rbx
    mov rbx, rdi
    mov rdi, [rdi+N_C]
    call jj_block
    test ecx, ecx
    jnz 9f
    mov rdi, [rbx+N_B]
    test rdi, rdi
    jz 1f
    mov [rip+jj_cap], rax
    mov [rip+jj_cap+8], rdx
    call jj_ev
1:  cmp dword ptr [rbx+N_KIND], S_FILB
    je 2f
    mov rdi, [rbx+N_A]
    call jj_assign
    jmp 3f
2:  call jj_istext
    call jj_outv
3:  xor ecx, ecx
9:  mov eax, ecx
    pop rbx
    ret

.Ls_for:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov rbx, rdi
    mov rdi, [rbx+N_B]
    call jj_ev
    call jj_list
    mov r12, rax                    # how many,
    mov r13, rdx                    # the values
    cmp qword ptr [rbx+N_T], 0
    je 4f
    mov rdi, r12                    # with a condition: those it holds for
    shl rdi, 4
    call jj_alloc
    push rax
    mov r14, rax
    mov r15, r12
1:  test r15, r15
    jz 3f
    call jj_push
    mov rdi, [rbx+N_A]
    mov rax, [r13]
    mov rdx, [r13+8]
    call jj_assign
    mov rdi, [rbx+N_T]
    call jj_ev
    call jj_true
    jz 2f
    mov rax, [r13]
    mov rdx, [r13+8]
    mov [r14], rax
    mov [r14+8], rdx
    add r14, 16
2:  call jj_pop
    add r13, 16
    dec r15
    jmp 1b
3:  pop r13
    mov r12, r14
    sub r12, r13
    shr r12, 4
4:  test r12, r12
    jnz 5f
45: call jj_push
    mov rdi, [rbx+N_D]
    call jj_body
    mov r12d, eax
    call jj_pop
    mov eax, r12d
    jmp 9f
5:  mov edi, 32
    call jj_alloc
    mov r14, rax
    mov [r14], r13
    mov [r14+8], r12
    xor r15d, r15d
    mov [r14+24], r15               # 1: a round came to its end; if none did, "else" is run (so jinja2, also after "continue" and "break")
6:  mov [r14+16], r15
    call jj_push
    mov rdi, [rbx+N_A]
    mov rax, [r13]
    mov rdx, [r13+8]
    call jj_assign
    mov eax, V_LOOP
    mov rdx, r14
    mov rdi, [rip+jj_loop]
    call jj_set
    mov rdi, [rbx+N_C]
    call jj_body
    push rax
    call jj_pop
    pop rax
    cmp eax, 1
    je 7f
    test eax, eax
    jnz 65f
    mov qword ptr [r14+24], 1
65: add r13, 16
    inc r15
    cmp r15, r12
    jb 6b
7:  cmp qword ptr [r14+24], 0
    je 45b
    xor eax, eax
9:  pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

# ---- expressions ------------------------------------------------------------------------------------------------------------

# The expression rdi -> rax, rdx.
jj_ev:
    dec qword ptr [rip+jj_left]
    js jj_nosteps
    inc qword ptr [rip+jj_deep]
    cmp qword ptr [rip+jj_deep], JJ_DEEP
    ja 1f
    call .Le_go
    dec qword ptr [rip+jj_deep]
    ret
1:  FAIL deep
.Le_go:
    mov eax, [rdi+N_KIND]
    lea rcx, [rip+jj_etab]
    movsxd rax, dword ptr [rcx+rax*4]
    add rax, rcx
    jmp rax
.balign 4
jj_etab:
    .long .Le_const - jj_etab, .Le_name - jj_etab, .Le_attr - jj_etab, .Le_item - jj_etab, .Le_slice - jj_etab
    .long .Le_call - jj_etab, .Le_filt - jj_etab, .Le_test - jj_etab, .Le_not - jj_etab, .Le_neg - jj_etab
    .long .Le_pos - jj_etab, .Le_add - jj_etab, .Le_sub - jj_etab, .Le_mul - jj_etab, .Le_fdiv - jj_etab
    .long .Le_mod - jj_etab, .Le_cmp - jj_etab, .Le_and - jj_etab, .Le_or - jj_etab, .Le_cat - jj_etab
    .long .Le_cond - jj_etab, .Le_list - jj_etab, .Le_tuple - jj_etab, .Le_dict - jj_etab, .Le_capt - jj_etab

.Le_const:
    mov rax, [rdi+N_T]
    mov rdx, [rdi+N_P]
    ret
.Le_name:
    mov rdi, [rdi+N_A]
    jmp jj_look
.Le_capt:
    mov rax, [rip+jj_cap]
    mov rdx, [rip+jj_cap+8]
    ret
.Le_slice:                          # (only inside K_ITEM)
.Le_undef:
    xor eax, eax
    xor edx, edx
    ret
.Le_true:
    mov eax, V_BOOL
    mov edx, 1
    ret
.Le_false:
    mov eax, V_BOOL
    xor edx, edx
    ret

.Le_and:
    push rdi
    mov rdi, [rdi+N_A]
    call jj_ev
    call jj_true
    pop rdi
    jz 1f
    mov rdi, [rdi+N_B]
    jmp jj_ev
1:  ret
.Le_or:
    push rdi
    mov rdi, [rdi+N_A]
    call jj_ev
    call jj_true
    pop rdi
    jnz 1f
    mov rdi, [rdi+N_B]
    jmp jj_ev
1:  ret
.Le_not:
    mov rdi, [rdi+N_A]
    call jj_ev
    call jj_true
    jz .Le_true
    jmp .Le_false
.Le_cond:
    push rdi
    mov rdi, [rdi+N_A]
    call jj_ev
    call jj_true
    pop rdi
    mov rax, [rdi+N_C]
    mov rdi, [rdi+N_B]
    jnz jj_ev
    mov rdi, rax
    test rdi, rdi
    jnz jj_ev
    jmp .Le_undef

.Le_neg:
    mov rdi, [rdi+N_A]
    call jj_ev
    call jj_whole
    neg rdx
    jmp jj_range
.Le_pos:
    mov rdi, [rdi+N_A]
    call jj_ev

# rax, rdx has to be a whole number (or true, false) -> rax = V_INT, with V_CLI as it was, rdx.  Keeps the other registers.
jj_whole:
    cmp al, V_INT
    je 1f
    cmp al, V_BOOL
    jne 2f
    mov eax, V_INT
1:  ret
2:  FAIL type

# The whole number rdx: from -2^62 to 2^62-1, as every one here.  Sums and steps of a slice stay within 64 bits by that.
# Clobbers rcx.
jj_range:
    mov rcx, 1<<62
    add rcx, rdx
    js 1f
    ret
1:  FAIL range

# The two sides of the node rdi -> rdi, rsi = the left one; rax, rdx = the right one.
.Le_two:
    push rbx
    push r12
    push r13
    mov rbx, rdi
    mov rdi, [rbx+N_A]
    call jj_ev
    mov r12, rax
    mov r13, rdx
    mov rdi, [rbx+N_B]
    call jj_ev
    mov rdi, r12
    mov rsi, r13
    pop r13
    pop r12
    pop rbx
    ret
# The same, both whole -> rsi, rdx, and rax = the tag of what comes of them: V_INT, the client's when one of them is.
# .Le_ints: once they
# are there.
.Le_twoi:
    call .Le_two
.Le_ints:
    call jj_whole
    push rax
    mov rax, rdi
    xchg rdx, rsi
    call jj_whole
    xchg rdx, rsi
    pop rcx
    or rax, rcx
    ret

.Le_add:
    call .Le_two
    movzx ecx, al
    cmp dil, V_STR
    je 1f
    cmp dil, V_LIST
    je 2f
    cmp dil, V_TUPLE
    je 2f
    call .Le_ints
    add rdx, rsi
    jmp jj_range
1:  cmp ecx, V_STR
    jne 9f
    push qword ptr [rip+jj_op]
    push rax
    push rdx
    mov rdx, rdi
    shr rdx, 8
    call jj_out
    pop rsi
    pop rdx
    shr rdx, 8
    call jj_out
    pop rdi
    jmp jj_take
2:  cmp cl, dil
    jne 9f
    push rbx
    push r12
    push r13
    push r14
    mov rbx, rdi
    mov r12, rsi
    mov r13, rax
    mov r14, rdx
    shr rdi, 8
    shr rax, 8
    add rdi, rax
    shl rdi, 4
    call jj_alloc
    mov rdx, rax
    mov rdi, rax
    mov rsi, r12
    mov rcx, rbx
    shr rcx, 8
    add rcx, rcx
    rep movsq
    mov rsi, r14
    mov rcx, r13
    shr rcx, 8
    add rcx, rcx
    rep movsq
    mov rax, r13
    xor al, al
    add rax, rbx                    # both counts, one kind
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
9:  FAIL type

.Le_sub:
    call .Le_twoi
    sub rsi, rdx
    mov rdx, rsi
    jmp jj_range
.Le_mul:
    call .Le_two
    cmp al, V_STR
    jne 1f
    xchg rax, rdi
    xchg rdx, rsi
1:  cmp dil, V_STR
    je 2f
    call .Le_ints
    mov rdi, rax
    mov r8, rdx                     # the amount of the one,
    test r8, r8
    jns 11f
    neg r8
11: test r8, r8
    jz 13f
    mov r9, rsi                     # of the other,
    test r9, r9
    jns 12f
    neg r9
12: mov r10, rdx
    xor edx, edx
    mov rax, 1<<62
    div r8                          # and how large that may be
    mov rdx, r10
    cmp r9, rax
    ja 14f
13: imul rdx, rsi
    mov rax, rdi
    jmp jj_range
14: FAIL range
2:  call jj_whole                   # a text so many times
    push rbx
    push r12
    push r13
    mov rbx, rdx
    mov r12, rdi
    shr r12, 8
    mov r13, rsi
    push qword ptr [rip+jj_op]
3:  test rbx, rbx
    jle 4f
    dec qword ptr [rip+jj_left]
    js jj_nosteps
    mov rsi, r13
    mov rdx, r12
    call jj_out
    dec rbx
    jmp 3b
4:  pop rdi
    pop r13
    pop r12
    pop rbx
    jmp jj_take

# The quotient of rsi and rdx, rounded down -> rax, and the rest, with the sign of the divisor -> r8.
.Le_div:
    mov rcx, rdx
    test rcx, rcx
    jnz 1f
    FAIL zero
1:  mov rax, rsi
    mov r9, rsi
    test rax, rax
    jns 2f
    neg rax
2:  mov r8, rcx
    test r8, r8
    jns 3f
    neg r8
3:  xor edx, edx
    div r8                          # of the amounts
    xor r9, rcx
    jns 4f
    neg rax                         # signs differ: towards minus infinity
    test rdx, rdx
    jz 4f
    dec rax
4:  mov r8, rax
    imul r8, rcx
    neg r8
    add r8, rsi
    ret
.Le_fdiv:
    call .Le_twoi
    mov rdi, rax
    call .Le_div
    mov rdx, rax
    mov rax, rdi
    jmp jj_range
.Le_mod:
    call .Le_twoi
    mov rdi, rax
    call .Le_div
    mov rdx, r8
    mov rax, rdi
    ret

.Le_cat:
    push rbx
    push qword ptr [rip+jj_op]
    mov rbx, [rdi+N_A]
1:  mov rdi, rbx
    call jj_ev
    call jj_outv
    mov rbx, [rbx+N_NEXT]
    test rbx, rbx
    jnz 1b
    pop rdi
    pop rbx
    jmp jj_take

.Le_tuple:
    call .Le_list
    inc rax                         # V_TUPLE
    ret
.Le_list:
    push rbx
    push r12
    push r13
    mov rbx, [rdi+N_A]
    call .Le_count
    mov r12, rcx
    mov rdi, rcx
    shl rdi, 4
    call jj_alloc
    push rax
    mov r13, rax
1:  test rbx, rbx
    jz 2f
    mov rdi, rbx
    call jj_ev
    mov [r13], rax
    mov [r13+8], rdx
    add r13, 16
    mov rbx, [rbx+N_NEXT]
    jmp 1b
2:  pop rdx
    mov rax, r12
    shl rax, 8
    or rax, V_LIST
    pop r13
    pop r12
    pop rbx
    ret
.Le_count:                          # the nodes of the list rbx -> rcx
    xor ecx, ecx
    mov rdx, rbx
1:  test rdx, rdx
    jz 2f
    inc rcx
    mov rdx, [rdx+N_NEXT]
    jmp 1b
2:  ret

.Le_dict:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov rbx, [rdi+N_A]
    call .Le_count
    mov rdi, rcx
    shl rdi, 5
    call jj_alloc
    mov r12, rax
    xor r13d, r13d
1:  test rbx, rbx
    jz 2f
    mov rdi, [rbx+N_A]
    call jj_ev
    mov r14, rax
    mov r15, rdx
    mov rdi, [rbx+N_B]
    call jj_ev
    mov rdi, r14
    mov rsi, r15
    mov r8, r12
    mov r9, r13
    call jj_put
    mov r13, r9
    mov rbx, [rbx+N_NEXT]
    jmp 1b
2:  mov rdx, r12
    mov rax, r13
    shl rax, 8
    or rax, V_MAP
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

# The key rdi, rsi with the value rax, rdx into the pairs r8, r9 of them so far (there is room) -> r9 = how many now.  A key
# that is
# there takes the new value and keeps its place.
jj_put:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov rbx, r8
    mov r12, rdi
    mov r13, rsi
    mov r14, rax
    mov r15, rdx
    push r9
    push r9
    call .Lf_hashk
1:  cmp qword ptr [rsp], 0
    je 3f
    mov rax, [rbx]
    cmp r12b, V_STR
    jne 15f
    cmp rax, r12                    # (most differ in length)
    jne 2f
15: mov rdi, r12
    mov rsi, r13
    mov rdx, [rbx+8]
    call jj_eq
    je 4f
2:  add rbx, 32
    dec qword ptr [rsp]
    jmp 1b
3:  inc qword ptr [rsp+8]
    mov [rbx], r12
    mov [rbx+8], r13
4:  mov [rbx+16], r14
    mov [rbx+24], r15
    pop r9
    pop r9
    mov rcx, r9
    call jj_cost
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

.Le_cmp:
    push rbx
    push r12
    push r13
    mov rbx, [rdi+N_B]
    mov rdi, [rdi+N_A]
    call jj_ev
1:  mov r12, rax                    # what stands on the left
    mov r13, rdx
    dec qword ptr [rip+jj_left]
    js jj_nosteps
    mov rdi, [rbx+N_A]
    call jj_ev
    push rax
    push rdx
    mov rdi, r12
    mov rsi, r13
    mov ecx, [rbx+N_D]
    call jj_rel
    pop rdx
    pop rax
    test ecx, ecx
    jz 2f
    mov rbx, [rbx+N_NEXT]
    test rbx, rbx
    jnz 1b
    mov ecx, 1
2:  mov eax, V_BOOL
    mov edx, ecx
    pop r13
    pop r12
    pop rbx
    ret

# rdi, rsi and rax, rdx in the relation ecx (CO_*)? -> ecx = 1 or 0.
jj_rel:
    push rbx
    mov ebx, ecx
    cmp ecx, CO_NE
    ja 1f
    call jj_eq
    sete cl
    jmp 5f
1:  cmp ecx, CO_IN
    jb 2f
    call jj_isin
    mov ecx, eax
    jmp 5f
2:  cmp ecx, CO_LE
    jbe 3f
    xchg rdi, rax                   # a > b is b < a
    xchg rsi, rdx
    sub ebx, CO_GT-CO_LT
3:  call jj_order
    seta cl
    setb dl
    cmp ebx, CO_LT
    jne 4f
    movzx ecx, dl
    pop rbx
    ret
4:  xor cl, 1
    movzx ecx, cl
    pop rbx
    ret
5:  movzx ecx, cl
    test ebx, 1                     # != and not in
    jz 6f
    xor ecx, 1
6:  pop rbx
    ret

# ---- members, indices, calls ------------------------------------------------------------------------------------------------

.Le_attr:
    push rdi
    mov rdi, [rdi+N_A]
    call jj_ev
    pop rdi
    mov rsi, [rdi+N_B]
    mov rcx, [rdi+N_C]

# The member rsi, rcx its length, of rax, rdx -> rax, rdx.
jj_attr:
    movzx edi, al
    cmp edi, V_MAP
    jne 1f
    call jj_ismeth
    jc 0f
    mov eax, V_METH
    ret
0:  mov rdi, rcx
    shl rdi, 8
    or rdi, V_STR
    call jj_mget
    jnc 9f
    jmp .Le_undef
1:  cmp edi, V_NS
    jne 2f
    call jj_nsfind
    test rax, rax
    jz .Le_undef
    mov rdx, [rax+40]
    mov rax, [rax+32]
    ret
2:  cmp edi, V_LOOP
    je 4f
    cmp edi, V_UNDEF
    je 25f
    cmp edi, V_MACRO                # (its name, its arguments: nobody asks for them)
    jne 3f
25: FAIL undef
3:  cmp edi, V_STR
    je 35f
    cmp edi, V_LIST
    je 35f
    jmp .Le_undef
35: call jj_ismeth
    jc .Le_undef
    mov eax, V_METH
9:  ret
4:  mov r8, rdx                     # loop.*
    lea rdi, [rip+jj_loops]
    mov rdx, rcx
    push r8
    call jr_row
    pop r8
    test rax, rax
    jz .Le_undef
    movzx ecx, byte ptr [rax]
    mov rdx, [r8+16]
    mov r9, [r8+8]                  # the count
    mov eax, V_INT
    cmp ecx, 1
    jb 7f                           # 0 index0
    je 6f                           # 1 index
    cmp ecx, 3
    jb 41f                          # 2 first
    je 42f                          # 3 last
    cmp ecx, 5
    jb 43f                          # 4 length
    je 44f                          # 5 revindex
    cmp ecx, 7
    jb 45f                          # 6 revindex0
    je 46f                          # 7 previtem
    cmp ecx, 9
    ja 48f                          # 10 depth0
    je 49f                          # 9 depth
    inc rdx                         # 8 nextitem
    cmp rdx, r9
    jae .Le_undef
    jmp 47f
41: test rdx, rdx
    jz .Le_true
    jmp .Le_false
42: inc rdx
    cmp rdx, r9
    je .Le_true
    jmp .Le_false
43: mov rdx, r9
    ret
44: inc r9
45: sub r9, rdx
    dec r9
    mov rdx, r9
    ret
46: test rdx, rdx
    jz .Le_undef
    dec rdx
47: shl rdx, 4
    add rdx, [r8]
    mov rax, [rdx]
    mov rdx, [rdx+8]
    ret
48: xor edx, edx
    ret
49: mov edx, 1
    ret
6:  inc rdx
7:  ret
.macro LO name, id
    .asciz "\name"
    .byte \id, 0, 0, 0
.endm
jj_loops:
    LO "index0", 0
    LO "index", 1
    LO "first", 2
    LO "last", 3
    LO "length", 4
    LO "revindex", 5
    LO "revindex0", 6
    LO "previtem", 7
    LO "nextitem", 8
    LO "depth", 9                   # (no loop is recursive)
    LO "depth0", 10
    .byte 0

# Has the kind edi (V_MAP, V_STR, V_LIST) a method of the name rsi, rcx its length? -> the flag C clear.  Keeps every other
# register but
# rdi.
jj_ismeth:
    push rax
    push rcx
    push rdx
    push r8
    push r9
    mov rdx, rcx
    lea rax, [rip+jj_ofmap]
    cmp edi, V_MAP
    je 1f
    lea rax, [rip+jj_ofstr]
    cmp edi, V_STR
    je 1f
    lea rax, [rip+jj_oflist]
1:  mov rdi, rax
    call jr_row
    sub qword ptr [rip+jj_left], 32
    cmp rax, 1                      # (0: the flag C)
    pop r9
    pop r8
    pop rdx
    pop rcx
    pop rax
    ret
.macro ME name
    .asciz "\name"
    .byte 0, 0, 0, 0
.endm
jj_ofmap:                           # all that Python's dict has,
    .irp n, clear, copy, fromkeys, get, items, keys, pop, popitem, setdefault, update, values
    ME \n
    .endr
    .byte 0
jj_ofstr:                           # its str,
    .irp n, capitalize, casefold, center, count, encode, endswith, expandtabs, find, format, format_map, index, isalnum, isalpha, isascii
    ME \n
    .endr
    .irp n, isdecimal, isdigit, isidentifier, islower, isnumeric, isprintable, isspace, istitle, isupper, join, ljust, lower, lstrip
    ME \n
    .endr
    .irp n, maketrans, partition, removeprefix, removesuffix, replace, rfind, rindex, rjust, rpartition, rsplit, rstrip, split, splitlines
    ME \n
    .endr
    .irp n, startswith, strip, swapcase, title, translate, upper, zfill
    ME \n
    .endr
    .byte 0
jj_oflist:                          # and its list
    .irp n, append, clear, copy, count, extend, index, insert, pop, remove, reverse, sort
    ME \n
    .endr
    .byte 0
.balign 8

.Le_item:
    push rbx
    push r12
    push r13
    mov rbx, [rdi+N_B]
    mov rdi, [rdi+N_A]
    call jj_ev
    mov r12, rax
    mov r13, rdx
    cmp dword ptr [rbx+N_KIND], K_SLICE
    je .Li_slice
    mov rdi, rbx
    call jj_ev
    mov rdi, rax
    mov rsi, rdx
    mov rax, r12
    mov rdx, r13
    pop r13
    pop r12
    pop rbx

# The item rdi, rsi of rax, rdx -> rax, rdx.
jj_item:
    movzx ecx, al
    cmp ecx, V_UNDEF
    jne 1f
    FAIL undef
1:  cmp ecx, V_MAP
    jne 3f
    push rdi
    push rsi
    push rdx
    push rax
    call jj_mget
    jc 2f
    pop rdi
    pop rdi
    pop rdi
    pop rdi
    ret
2:  pop rax
    pop rdx
    pop rsi
    pop rdi
    jmp 5f
3:  cmp dil, V_INT
    je 4f
    cmp dil, V_BOOL
    jne 5f
4:  cmp ecx, V_LIST
    je 6f
    cmp ecx, V_TUPLE
    je 6f
    cmp ecx, V_STR
    je 8f
    jmp .Le_undef
5:  cmp dil, V_STR                  # a name in brackets is a member, too
    jne .Le_undef
    mov rcx, rdi
    shr rcx, 8
    jmp jj_attr
6:  shr rax, 8
    test rsi, rsi
    jns 7f
    add rsi, rax
    js .Le_undef
7:  cmp rsi, rax
    jae .Le_undef
    shl rsi, 4
    mov rax, [rdx+rsi]
    mov rdx, [rdx+rsi+8]
    ret
8:  push rbx                        # a character of a text
    mov rbx, rsi
    shr rax, 8
    mov rsi, rdx
    mov rcx, rax
    push rdx
    push rax
    call jj_chars
    pop rdi
    pop rsi
    add rdi, rsi
    test rbx, rbx
    jns 85f
    add rbx, rax
    js 9f
85: cmp rbx, rax
    jae 9f
    mov rax, rbx
    call jj_skip
    call jj_point
    mov rax, rdx
    shl rax, 8
    or rax, V_STR
    mov rdx, rsi
    pop rbx
    ret
9:  pop rbx
    jmp .Le_undef

# r12, r13 [ the slice rbx ]
.Li_slice:
    movzx ecx, r12b
    cmp ecx, V_UNDEF
    jne 1f
    FAIL undef
1:  sub rsp, 40                     # start, stop, step, count
    dec qword ptr [rip+jj_left]
    mov rdi, [rbx+N_C]
    mov ecx, 1
    call .Li_part
    mov [rsp+16], rdx
    test rdx, rdx
    jnz 2f
    FAIL zero
2:  mov rcx, r12
    shr rcx, 8
    cmp r12b, V_STR
    jne 3f
    mov rsi, r13
    call jj_chars
    mov rcx, rax
    jmp 4f
3:  cmp r12b, V_LIST
    je 4f
    cmp r12b, V_TUPLE
    je 4f
    FAIL type
4:  mov [rsp+24], rcx
    xor ecx, ecx                    # the bounds, as Python sets them right
    cmp qword ptr [rsp+16], 0
    jg 5f
    mov rcx, [rsp+24]
    dec rcx
5:  mov rdi, [rbx+N_A]
    call .Li_part
    mov r9, [rsp+24]
    mov r10, [rsp+16]
    call .Li_bound
    mov [rsp], rdx
    mov rcx, [rsp+24]
    cmp qword ptr [rsp+16], 0
    jg 6f
    mov rcx, -1
6:  mov rdi, [rbx+N_B]
    call .Li_part
    mov r9, [rsp+24]
    mov r10, [rsp+16]
    call .Li_bound
    mov [rsp+8], rdx
    mov rsi, [rsp]
    mov rcx, [rsp+16]
    cmp r12b, V_STR
    je .Li_str
    cmp rcx, 1
    jne .Li_far
    sub rdx, rsi                    # step 1: the same values, seen from start to stop
    jg 8f
    xor edx, edx
8:  mov rax, rdx
    shl rax, 8
    mov al, r12b
    shl rsi, 4
    lea rdx, [r13+rsi]
.Li_out:
    add rsp, 40
    pop r13
    pop r12
    pop rbx
    ret
.Li_far:                            # another step: a new list
    mov rdi, [rsp+24]
    shl rdi, 4
    call jj_alloc
    mov r8, rax
    mov rdi, rax
    mov rsi, [rsp]
    mov rcx, [rsp+16]
1:  mov rax, [rsp+8]
    call .Li_more
    jnc 2f
    mov rdx, rsi
    shl rdx, 4
    mov rax, [r13+rdx]
    mov [rdi], rax
    mov rax, [r13+rdx+8]
    mov [rdi+8], rax
    add rdi, 16
    add rsi, rcx
    jmp 1b
2:  mov rax, rdi
    sub rax, r8
    shl rax, 4                      # 16 bytes each, and the count from the bit 8 on
    mov al, r12b
    mov rdx, r8
    jmp .Li_out
.Li_more:                           # is rsi before the stop rax, in the direction of rcx? -> the flag C
    test rcx, rcx
    js 1f
    cmp rsi, rax
    jl 2f
    clc
    ret
1:  cmp rax, rsi
    jl 2f
    clc
    ret
2:  stc
    ret
.Li_str:
    cmp rcx, 1
    jne 3f
    sub rdx, rsi
    jg 1f
    xor edx, edx
1:  mov rbx, rdx
    mov rax, rsi
    mov rdi, r12
    shr rdi, 8
    add rdi, r13
    mov rsi, r13
    call jj_skip
    mov rdx, rsi
    mov rax, rbx
    call jj_skip
    mov rax, rsi
    sub rax, rdx
    shl rax, 8
    or rax, V_STR
    jmp .Li_out
3:  mov rax, r12                    # (backwards, or every n-th: by way of the list of its characters)
    mov rdx, r13
    call jj_list
    mov r13, rdx
    push qword ptr [rip+jj_op]
    mov rbx, [rsp+8]
4:  mov rsi, rbx
    mov rcx, [rsp+24]
    mov rax, [rsp+16]
    test rcx, rcx
    js 5f
    cmp rsi, rax
    jge 7f
    jmp 6f
5:  cmp rsi, rax
    jle 7f
6:  shl rsi, 4
    mov rdx, [r13+rsi]
    mov rsi, [r13+rsi+8]
    shr rdx, 8
    call jj_out
    add rbx, [rsp+24]
    jmp 4b
7:  pop rdi
    call jj_take
    jmp .Li_out

# The number the node rdi is, or rcx when it is none or `none` -> rdx; r8d = 1: it is rcx.
.Li_part:
    mov rdx, rcx
    mov r8d, 1
    test rdi, rdi
    jz 1f
    push rcx
    call jj_ev
    pop rcx
    xor r8d, r8d
    cmp al, V_NONE
    jne jj_whole
    mov rdx, rcx
    mov r8d, 1
1:  ret

# The bound rdx of a slice into the list of r9 with the step r10: a negative one counts from the end; at most the count, at
# least 0 (backwards: one less).
.Li_bound:
    test r8d, r8d
    jnz 5f
    mov rcx, r9
    test rdx, rdx
    jns 1f
    add rdx, rcx
1:  xor eax, eax                    # the lowest
    test r10, r10
    jg 2f
    dec rax
    dec rcx
2:  cmp rdx, rax
    cmovl rdx, rax
    cmp rdx, rcx
    jle 5f
    mov rdx, rcx
5:  ret

# What a filter, a method or a function gets: a frame of the caller's, at rbp.
.equ FR_V, 0                        # the value,
.equ FR_A, 16                       # up to four arguments,
.equ FR_N, 80                       # how many there are,
.equ FR_KW, 88                      # the list of those with a name,
.equ FR_ID, 96                      # and which it is
.equ FR_SIZE, 104

# The values of the nodes rdi -> the frame rbp.
jj_args:
    push rbx
    push r12
    mov rbx, rdi
    xor r12d, r12d
    xor eax, eax
    lea rdi, [rbp+FR_A]
    mov ecx, 8
    rep stosq
1:  test rbx, rbx
    jz 3f
    mov rdi, rbx
    call jj_ev
    cmp r12, 4
    jae 2f
    mov rcx, r12
    shl rcx, 4
    mov [rbp+rcx+FR_A], rax
    mov [rbp+rcx+FR_A+8], rdx
2:  inc r12
    mov rbx, [rbx+N_NEXT]
    jmp 1b
3:  mov [rbp+FR_N], r12
    pop r12
    pop rbx
    ret

# The argument with the name rsi of the frame rbp -> rax, rdx and the flag C clear; or C set.
jj_kw:
    push rbx
    mov rbx, [rbp+FR_KW]
1:  test rbx, rbx
    jz 4f
    dec qword ptr [rip+jj_left]
    js jj_nosteps
    mov rdi, [rbx+N_B]
    mov rdx, [rdi+N_C]
    mov rdi, [rdi+N_B]
    xor ecx, ecx
2:  mov al, [rsi+rcx]
    cmp rcx, rdx
    jae 3f
    cmp al, [rdi+rcx]
    jne 35f
    inc rcx
    jmp 2b
3:  test al, al
    je 5f
35: mov rbx, [rbx+N_NEXT]
    jmp 1b
4:  stc
    pop rbx
    ret
5:  mov rdi, [rbx+N_A]
    call jj_ev
    clc
    pop rbx
    ret

# The argument ecx, or else the one with the name rsi -> as jj_kw.
jj_arg:
    cmp rcx, [rbp+FR_N]
    jae jj_kw
    shl rcx, 4
    mov rax, [rbp+rcx+FR_A]
    mov rdx, [rbp+rcx+FR_A+8]
    clc
    ret

.Le_call:
    push rbx
    push rbp
    sub rsp, FR_SIZE
    mov rbp, rsp
    mov rbx, rdi
    mov rdi, [rbx+N_A]
    mov rax, [rbx+N_C]
    mov [rbp+FR_KW], rax
    cmp dword ptr [rdi+N_KIND], K_ATTR
    jne 1f
    mov rax, [rbx+N_D]              # a method
    mov [rbp+FR_ID], rax
    mov rdi, [rdi+N_A]
    call jj_ev
    mov [rbp+FR_V], rax
    mov [rbp+FR_V+8], rdx
    mov rdi, [rbx+N_B]
    call jj_args
    call jj_method
    jmp 9f
1:  call jj_ev
    cmp al, V_MACRO
    je 3f
    cmp al, V_FUNC
    je 2f
    FAIL call
2:  mov [rbp+FR_ID], rdx
    mov rdi, [rbx+N_B]
    call jj_args
    call jj_func
    jmp 9f
3:  mov rdi, rdx
    mov rsi, rbx
    call jj_macro
9:  add rsp, FR_SIZE
    pop rbp
    pop rbx
    ret

# The macro rdi called by the node rsi -> the text it writes.
jj_macro:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov rbx, [rdi]                  # its statement
    mov r12, [rdi+8]                # the frame it was made in
    mov r14, rsi
    mov edi, 16                     # its own frame, not yet that at hand
    call jj_alloc
    mov [rax], r12
    mov qword ptr [rax+8], 0
    mov r12, rax
    mov r13, [r14+N_B]
    mov r15, [rbx+N_B]
1:  test r13, r13                   # the arguments in order
    jz 2f
    test r15, r15
    jz 8f
    mov rdi, r13
    call jj_ev
    mov rdi, [r15+N_A]
    mov r8, r12
    call jj_setin
    mov r13, [r13+N_NEXT]
    mov r15, [r15+N_NEXT]
    jmp 1b
2:  mov r13, [r14+N_C]              # those with a name
3:  test r13, r13
    jz 5f
    mov r15, [rbx+N_B]
    mov rcx, [r13+N_B]
4:  test r15, r15
    jz 8f
    dec qword ptr [rip+jj_left]
    js jj_nosteps
    cmp [r15+N_A], rcx
    je 45f
    mov r15, [r15+N_NEXT]
    jmp 4b
45: mov rsi, [r12+8]                # (not one that has a value already)
46: test rsi, rsi
    jz 47f
    dec qword ptr [rip+jj_left]
    js jj_nosteps
    cmp [rsi+8], rcx
    je 8f
    mov rsi, [rsi]
    jmp 46b
47: mov rdi, [r13+N_A]
    call jj_ev
    mov rdi, [r15+N_A]
    mov r8, r12
    call jj_setin
    mov r13, [r13+N_NEXT]
    jmp 3b
5:  mov r14, [rip+jj_fr]
    mov [rip+jj_fr], r12
    mov r15, [rbx+N_B]              # and what the others are when nobody says
6:  test r15, r15
    jz 7f
    mov rdi, [r15+N_A]
    mov rsi, [r12+8]
61: test rsi, rsi
    jz 62f
    dec qword ptr [rip+jj_left]
    js jj_nosteps
    cmp [rsi+8], rdi
    je 65f
    mov rsi, [rsi]
    jmp 61b
62: xor eax, eax
    xor edx, edx
    mov rdi, [r15+N_B]
    test rdi, rdi
    jz 63f
    call jj_ev
63: mov rdi, [r15+N_A]
    call jj_set
65: mov r15, [r15+N_NEXT]
    jmp 6b
7:  mov rdi, [rip+jj_rest]          # the arguments it has no name for: none, or the call would have been refused
    mov eax, V_TUPLE
    call .Lc_rest
    mov rdi, [rip+jj_rest+8]
    mov eax, V_MAP
    call .Lc_rest
    mov r13, [rip+jj_op]
    mov rdi, [rbx+N_C]
    call jj_body
    mov [rip+jj_fr], r14
    mov rdi, r13
    call jj_take
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
8:  FAIL margs
.Lc_rest:                           # the name rdi = nothing of the kind rax, unless there is none or it is a parameter
    xor edx, edx
    test rdi, rdi
    jz 3f
    mov rsi, [r12+8]
1:  test rsi, rsi
    jz jj_set
    cmp [rsi+8], rdi
    je 3f
    mov rsi, [rsi]
    jmp 1b
3:  ret

# ---- functions --------------------------------------------------------------------------------------------------------------

jj_func:
    mov rcx, [rbp+FR_ID]
    mov rax, [rbp+FR_A]
    mov rdx, [rbp+FR_A+8]
    mov r8, [rbp+FR_N]
    mov r9, [rbp+FR_KW]
    cmp ecx, FN_RANGE
    jne 1f
    test r9, r9                     # one to three, without names
    jnz 9f
    dec r8
    cmp r8, 2
    jbe .Lu_range
9:  FAIL margs
1:  cmp ecx, FN_NOW
    je 2f
    cmp ecx, FN_RAISE
    je 2f
    cmp r8, 1                       # one at most, and names
    ja 9b
    cmp ecx, FN_NS
    je .Lu_ns
    jmp .Lu_dict
2:  test r9, r9                     # one, with its name or without
    jnz 3f
    cmp r8, 1
    jne 9b
    jmp 4f
3:  test r8, r8
    jnz 9b
    cmp [r9+N_NEXT], r8
    jne 9b
    lea rsi, [rip+jk_format]
    cmp ecx, FN_NOW
    je 35f
    lea rsi, [rip+jk_message]
35: call jj_kw
    jc 9b
4:  cmp dword ptr [rbp+FR_ID], FN_NOW
    je jj_date
    jmp .Lu_raise
jk_format:  .asciz "format"
jk_message: .asciz "message"

.Lu_dict:                           # dict(a=1, ...), dict(map), dict(pairs)
    cmp al, V_GEN
    jne 0f
    call jj_list
    shl rax, 8
    or rax, V_LIST
    mov [rbp+FR_A], rax
    mov [rbp+FR_A+8], rdx
0:
    push rbx
    push r12
    push r13
    mov rbx, [rbp+FR_KW]
    call .Le_count
    mov rdi, rcx
    mov rax, [rbp+FR_A]
    shr rax, 8
    add rdi, rax
    shl rdi, 5
    call jj_alloc
    mov r12, rax
    xor r13d, r13d
    cmp qword ptr [rbp+FR_N], 0
    je 1f
    mov rax, [rbp+FR_A]
    cmp al, V_LIST
    je 5f
    cmp al, V_TUPLE
    je 5f
    cmp al, V_MAP
    jne 9f
    shr rax, 8
    mov r13, rax
    mov rsi, [rbp+FR_A+8]
    mov rdi, r12
    lea rcx, [rax*4]
    rep movsq
1:  test rbx, rbx
    jz 2f
    mov rdi, [rbx+N_A]
    call jj_ev
    mov rcx, [rbx+N_B]
    mov rsi, [rcx+N_B]
    mov rdi, [rcx+N_C]
    shl rdi, 8
    or rdi, V_STR
    mov r8, r12
    mov r9, r13
    call jj_put
    mov r13, r9
    mov rbx, [rbx+N_NEXT]
    jmp 1b
2:  mov rdx, r12
    mov rax, r13
    shl rax, 8
    or rax, V_MAP
    pop r13
    pop r12
    pop rbx
    ret
5:  push r14                        # a list of pairs
    push r15
    shr rax, 8
    mov r14, rax
    mov r15, [rbp+FR_A+8]
6:  test r14, r14
    jz 7f
    mov rax, [r15]
    mov rdx, [r15+8]
    call jj_list
    cmp rax, 2
    jne 8f
    mov rdi, [rdx]
    mov rsi, [rdx+8]
    mov rax, [rdx+16]
    mov rdx, [rdx+24]
    mov r8, r12
    mov r9, r13
    call jj_put
    mov r13, r9
    add r15, 16
    dec r14
    jmp 6b
7:  pop r15
    pop r14
    jmp 1b
8:  FAIL type
9:  FAIL type

.Lu_ns:                             # namespace(a=1, ...), namespace(map)
    call .Lu_dict
    push rbx
    push r12
    push r13
    mov rbx, rax
    shr rbx, 8
    mov r12, rdx
    mov edi, 16
    call jj_alloc
    mov qword ptr [rax], 0
    mov r13, rax
1:  test rbx, rbx
    jz 2f
    mov rcx, [r12]
    cmp cl, V_STR                   # (no member can be asked for by another key)
    jne 15f
    shr rcx, 8
    mov rsi, [r12+8]
    mov r10, [r12+16]
    mov r11, [r12+24]
    mov rdx, r13
    call jj_nsset
15: add r12, 32
    dec rbx
    jmp 1b
2:  mov eax, V_NS
    mov rdx, r13
    pop r13
    pop r12
    pop rbx
    ret

.Lu_raise:                          # raise_exception(text)
    call jj_str
    shr rax, 8
    mov rsi, rdx
    mov rdx, rax
    jmp jj_failn

.Lu_range:                          # range(stop), range(start, stop[, step])
    push rbx
    push r12
    push r13
    call jj_whole
    mov r8, rax                     # (the client's when one of these is)
    xor ebx, ebx                    # the next,
    mov r12, rdx                    # the stop,
    mov r13d, 1                     # the step
    cmp qword ptr [rbp+FR_N], 1
    je 1f
    mov rbx, rdx
    mov rax, [rbp+FR_A+16]
    mov rdx, [rbp+FR_A+24]
    call jj_whole
    or r8, rax
    mov r12, rdx
    cmp qword ptr [rbp+FR_N], 2
    je 1f
    mov rax, [rbp+FR_A+32]
    mov rdx, [rbp+FR_A+40]
    call jj_whole
    or r8, rax
    mov r13, rdx
    test rdx, rdx
    jnz 1f
    FAIL zero
1:  mov rax, r12                    # how many: (stop - start + step -+ 1) / step
    sub rax, rbx
    mov rcx, r13
    test rcx, rcx
    jns 2f
    neg rax
    neg rcx
2:  test rax, rax
    jg 3f
    xor eax, eax
    jmp 4f
3:  lea rax, [rax+rcx-1]
    xor edx, edx
    div rcx
4:  cmp rax, 100000                 # (the limit of jinja2's sandbox)
    jbe 5f
    FAIL vroom
5:  push rax
    mov rdi, rax
    shl rdi, 4
    call jj_alloc
    pop rcx
    mov rdx, rax
    mov rax, rcx
    shl rax, 8
    or rax, V_LIST
    mov rdi, rdx
6:  test rcx, rcx
    jz 7f
    mov [rdi], r8
    mov [rdi+8], rbx
    add rbx, r13
    add rdi, 16
    dec rcx
    jmp 6b
7:  pop r13
    pop r12
    pop rbx
    ret

# strftime_now(form): the day and the hour, UTC.  What stands for a % and its letter comes from where the % does.
jj_date:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    call jj_str
    mov r12, rdx
    mov r13, rax
    shr r13, 8
    add r13, r12
    mov rax, [rip+jj_now]
    xor edx, edx
    mov ecx, 86400
    div rcx
    mov rbp, rdx                    # the second of the day
    mov r14, rax
    call dc_civil
    mov rbx, r9                     # the year,
    mov r15, r8                     # the month
    mov r8, rdi                     # and the day
    lea rax, [r14+4]                # the day of the week: 1970-01-01 was a Thursday
    xor edx, edx
    mov ecx, 7
    div rcx
    mov r14, rdx                    # 0 Sunday
    push r8                         # [rsp+16] where what stands for a letter begins, [rsp+8] the day, [rsp] where the text does
    push r8
    push qword ptr [rip+jj_op]
2:  cmp r12, r13
    jae 9f
    mov al, [r12]
    inc r12
    cmp al, '%'
    je 3f
25: lea rsi, [r12-1]
    mov edx, 1
    call jj_out
    jmp 2b
3:  cmp r12, r13
    jae 8f
    mov rax, [rip+jj_op]
    mov [rsp+16], rax
    mov al, [r12]
    inc r12
    mov ecx, 2
    mov r9, [rsp+8]
    cmp al, 'd'
    je 7f
    lea r9, [r15+1]
    cmp al, 'm'
    je 7f
    cmp al, 'B'
    je 5f
    cmp al, 'b'
    je 5f
    cmp al, 'A'
    je 4f
    cmp al, 'a'
    je 4f
    mov r9, r14
    mov ecx, 1
    cmp al, 'w'
    je 7f
    mov ecx, 4
    mov r9, rbx
    cmp al, 'Y'
    je 7f
    cmp al, '%'
    je 25b
35: push rax
    mov rax, rbp
    xor edx, edx
    mov ecx, 60
    div rcx
    mov r9, rdx                     # the second
    xor edx, edx
    div rcx
    mov r10, rdx                    # the minute, and in rax the hour
    mov r11, rax
    pop rax
    mov ecx, 2
    cmp al, 'S'
    je 7f
    mov r9, r10
    cmp al, 'M'
    je 7f
    mov r9, r11
    cmp al, 'H'
    je 7f
    jmp 8f
4:  lea rsi, [rip+jj_wdays]         # names: the n-th of a list
    mov rcx, r14
    jmp 6f
5:  lea rsi, [rip+jj_months]
    mov rcx, r15
6:  test rcx, rcx
    jz 65f
61: inc rsi
    cmp byte ptr [rsi-1], 0
    jne 61b
    dec rcx
    jmp 6b
65: mov edx, 3
    cmp al, 'a'
    je 66f
    cmp al, 'b'
    je 66f
    call jj_outc
    jmp 75f
66: call jj_out
    jmp 75f
7:  mov rax, r9                     # rcx digits of r9
    sub rsp, 32
    mov rdi, rsp
    mov r8, rcx
    mov r9d, 10
71: xor edx, edx
    div r9
    add dl, '0'
    mov [rdi+rcx-1], dl
    dec rcx
    jnz 71b
    mov rsi, rsp
    mov rdx, r8
    call jj_out
    add rsp, 32
75: lea rsi, [r12-2]
    call jj_origin
    mov rdi, [rsp+16]
    mov rcx, [rip+jj_op]
    sub rcx, rdi
    add rdi, JT_SIZE
    mov eax, r8d
    rep stosb
    jmp 2b
8:  FAIL date
9:  pop rdi
    pop r8
    pop r8
    call jj_take
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret
jj_wdays:
    .irp n, Sunday, Monday, Tuesday, Wednesday, Thursday, Friday, Saturday
    .asciz "\n"
    .endr
jj_months:
    .irp n, January, February, March, April, May, June, July, August, September, October, November, December
    .asciz "\n"
    .endr
.balign 8

# ---- what filters and methods share -------------------------------------------------------------------------------------------

# rax, rdx as a text (Python's str).
jj_str:
    cmp al, V_STR
    je 1f
    push qword ptr [rip+jj_op]
    call jj_outv
    pop rdi
    jmp jj_take
1:  ret

# What is false (none, 0) is nothing to these filters: rax, rdx, or undefined in its place.
jj_some:
    call jj_true
    jnz 1f
    xor eax, eax
1:  ret

# rax, rdx has to be a text.
jj_istext:
    cmp al, V_STR
    jne 1f
    ret
1:  FAIL type

# The text rax, rdx without the characters of the text rdi, rsi (or white space, when that is none) at its ends: ecx & 1 the left,
# ecx & 2 the right.
jj_strip:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov ebx, ecx
    mov r12, rdx
    shr rax, 8
    lea r13, [rdx+rax]
    xor r14d, r14d                  # white space
    cmp dil, V_NONE
    jbe 1f
    mov rax, rdi
    call jj_istext
    mov r14, rsi
    shr rdi, 8
    lea r15, [rsi+rdi]
1:  test ebx, 1
    jz 3f
2:  cmp r12, r13
    jae 5f
    mov rsi, r12
    call .Lz_in
    jne 3f
    add r12, rdx
    cmp r12, r13
    cmova r12, r13
    jmp 2b
3:  test ebx, 2
    jz 5f
4:  cmp r12, r13
    jae 5f
    mov rsi, r13                    # where the last character begins
45: dec rsi
    cmp rsi, r12
    jbe 46f
    mov al, [rsi]
    and al, 0xc0
    cmp al, 0x80
    je 45b
46: push rsi
    call .Lz_in
    pop rsi
    jne 5f
    mov r13, rsi
    jmp 4b
5:  mov rax, r13
    sub rax, r12
    shl rax, 8
    or rax, V_STR
    mov rdx, r12
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
.Lz_in:                             # is the character at rsi one of them? -> the flag Z, rdx = its bytes
    dec qword ptr [rip+jj_left]
    js jj_nosteps
    call jj_point
    test r14, r14
    jz jj_space
    mov rdi, rsi
    mov rsi, r14
    mov rcx, r15
    call jj_find
    test rax, rax
    jz 1f
    cmp rax, rax
    ret
1:  test rsp, rsp
    ret

# The text rax, rdx with r8, r9 in the place of rdi, rsi, at most r10 times (-1: every time).
jj_repl:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, 24
    mov r12, rdx                    # what is still to be read
    shr rax, 8
    lea r13, [rdx+rax]
    mov rax, rdi
    call jj_istext
    mov rax, r8
    call jj_istext
    mov r14, rsi                    # what goes
    mov rbx, rdi
    shr rbx, 8
    mov r15, r9
    shr r8, 8
    mov [rsp], r8
    mov rbp, r10
    mov rax, [rip+jj_op]
    mov [rsp+8], rax
    test rbx, rbx
    jnz 2f
1:  test rbp, rbp                   # in the place of nothing: in front of every character, and at the end
    jz 3f
    mov rsi, r15
    mov rdx, [rsp]
    call jj_out
    cmp r12, r13
    jae 3f
    mov rsi, r12
    call jj_point
    mov rsi, r12
    add r12, rdx
    call jj_out
    dec rbp
    jmp 1b
2:  test rbp, rbp
    jz 3f
    mov rsi, r12
    mov rcx, r13
    mov rdi, r14
    mov rdx, rbx
    call jj_find
    test rax, rax
    jz 3f
    mov [rsp+16], rax
    mov rsi, r12
    mov rdx, rax
    sub rdx, r12
    call jj_out
    mov rsi, r15
    mov rdx, [rsp]
    call jj_out
    mov r12, [rsp+16]
    add r12, rbx
    dec rbp
    jmp 2b
3:  mov rsi, r12
    mov rdx, r13
    sub rdx, r12
    call jj_out
    mov rdi, [rsp+8]
    call jj_take
    add rsp, 24
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

# The text rax, rdx in other letters: ecx = 0 small, 1 capital, 2 the first capital and the others small, 3 so in every word
# (of letters),
# 4 so in every word as jinja2's filter has them.
jw_begin:   .asciz "-({[<"
jj_case:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    sub rsp, 24                     # {eight bytes for the letters, where the output began}
    mov ebx, ecx
    mov r12, rdx
    shr rax, 8
    lea r13, [rdx+rax]
    mov rax, [rip+jj_op]
    mov [rsp+16], rax
    xor ebp, ebp                    # 1: the character before is a letter (3), or there is one (2)
1:  cmp r12, r13
    jae 9f
    sub qword ptr [rip+jj_left], 3
    js jj_nosteps
    mov rsi, r12
    call jj_point
    mov r14, rdx
    mov ecx, 1
    cmp ebx, 1
    je 3f
    xor ecx, ecx
    cmp ebx, 0
    je 3f
    test ebp, ebp
    jnz 3f
    mov ecx, 1
3:  cmp ebx, 2
    je 32f
    cmp ebx, 4
    jne 31f
    xor ebp, ebp                    # (jinja2's own words: behind white space, - ( { [ and <)
    call jj_space
    je 34f
    lea rdx, [rip+jw_begin]
30: cmp byte ptr [rdx], 0
    je 32f
    cmp al, [rdx]
    lea rdx, [rdx+1]
    jne 30b
    cmp eax, 0x80
    jae 32f
    jmp 34f
31: cmp ebx, 3
    jne 34f
    cmp eax, 0xaa                   # (Python's: behind what has no other case, but for these two)
    je 32f
    cmp eax, 0xba
    je 32f
    xor ebp, ebp
    push rcx
    push rax
    mov ecx, 1
    call jj_letter
    cmp eax, [rsp]
    jne 315f
    xor ecx, ecx
    call jj_letter
    cmp eax, [rsp]
    je 316f
315: mov ebp, 1
316: pop rax
    pop rcx
    jmp 34f
32: mov ebp, 1
34: mov r9d, eax
    call jj_letter
    mov rsi, r12
    cmp eax, r9d
    jne 5f
    mov rdx, r14                    # as it was
    call jj_out
    jmp 8f
5:  mov r9d, eax
    call jj_origin
    mov rdi, rsp
    mov eax, r9d
    cmp eax, -1                     # two characters
    jne 6f
    mov word ptr [rdi], 0x5353      # "SS", as the first of a word "Ss"
    cmp ebx, 1
    je 60f
    cmp ebx, 4
    je 60f
    mov byte ptr [rdi+1], 's'
60:
    mov edx, 2
    jmp 7f
6:  cmp eax, -2
    jne 65f
    mov dword ptr [rdi], 0x0087cc69 # "i" and the dot above
    mov edx, 3
    jmp 7f
65: call utf8_put
    mov rsi, rsp
    mov rdx, rdi
    sub rdx, rsi
7:  mov rsi, rsp
    call jj_outo
8:  add r12, r14
    jmp 1b
9:  mov rdi, [rsp+16]
    call jj_take
    add rsp, 24
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

# The character eax as a small (ecx = 0) or a capital letter (1) -> eax; -1: "SS", -2: small i and a dot above.  Latin, Greek,
# Cyrillic and
# Armenian; every other character is as it was.  Clobbers rdx, r8, r10, r11.
jj_letter:
    cmp eax, 0x80
    jb 8f
    cmp eax, 0x2000                 # (none of the letters below is behind this)
    jae 9f
    sub qword ptr [rip+jj_left], 16
    js jj_nosteps
    test ecx, ecx
    lea r8, [rip+jj_small]
    jz 1f
    lea r8, [rip+jj_large]
1:  mov edx, [r8]                   # those whose way is not the way back of another
    test edx, edx
    jz 2f
    add r8, 8
    cmp edx, eax
    jne 1b
    mov eax, [r8-4]
    ret
2:  lea r8, [rip+jj_cases]
3:  movzx edx, word ptr [r8]        # the first capital of a row
    test edx, edx
    jz 9f
    mov r10d, eax                   # the capital this would be
    test ecx, ecx
    jz 4f
    movsx r11d, word ptr [r8+4]
    sub r10d, r11d
4:  cmp r10d, edx
    jb 5f
    movzx r11d, word ptr [r8+2]
    cmp r10d, r11d
    ja 5f
    mov r11d, r10d
    sub r11d, edx
    test r11w, [r8+6]
    jz 6f
5:  add r8, 8
    jmp 3b
6:  test ecx, ecx
    mov eax, r10d
    jnz 9f
    movsx r11d, word ptr [r8+4]
    add eax, r11d
9:  ret
8:  mov edx, eax                    # ASCII
    or edx, 0x20
    sub edx, 'a'
    cmp edx, 25
    ja 9b
    or eax, 0x20
    test ecx, ecx
    jz 9b
    xor eax, 0x20
    ret
.balign 4
jj_small:   .long 0x130, -2, 0x1e9e, 0xdf, 0
jj_large:   .long 0xdf, -1, 0x131, 'I', 0x17f, 'S', 0xb5, 0x39c, 0x3c2, 0x3a3, 0
jj_cases:                           # the first and the last capital, how far the small one is, 1: every other character is one
    .word 0xc0, 0xd6, 32, 0, 0xd8, 0xde, 32, 0
    .word 0x1a0, 0x1a4, 1, 1, 0x1af, 0x1af, 1, 0, 0x1b3, 0x1b5, 1, 1, 0x1cd, 0x1db, 1, 1, 0x1de, 0x1ee, 1, 1, 0x1f4, 0x1f4, 1, 0
    .word 0x1f8, 0x21e, 1, 1, 0x222, 0x232, 1, 1, 0x1f08, 0x1f0f, -8, 0, 0x1f18, 0x1f1d, -8, 0, 0x1f28, 0x1f2f, -8, 0
    .word 0x1f38, 0x1f3f, -8, 0, 0x1f48, 0x1f4d, -8, 0, 0x1f68, 0x1f6f, -8, 0
    .word 0x100, 0x12e, 1, 1, 0x132, 0x136, 1, 1, 0x139, 0x147, 1, 1, 0x14a, 0x176, 1, 1, 0x178, 0x178, -121, 0, 0x179, 0x17d, 1, 1
    .word 0x386, 0x386, 38, 0, 0x388, 0x38a, 37, 0, 0x38c, 0x38c, 64, 0, 0x38e, 0x38f, 63, 0, 0x391, 0x3a1, 32, 0, 0x3a3, 0x3ab, 32, 0
    .word 0x400, 0x40f, 80, 0, 0x410, 0x42f, 32, 0, 0x460, 0x480, 1, 1, 0x48a, 0x4be, 1, 1, 0x4c0, 0x4c0, 15, 0, 0x4c1, 0x4cd, 1, 1
    .word 0x4d0, 0x52e, 1, 1, 0x531, 0x556, 48, 0, 0x1e00, 0x1e94, 1, 1, 0x1ea0, 0x1efe, 1, 1, 0
.balign 8

# The parts of the text rax, rdx between the texts rdi, rsi (or, when that is none, between white space), at most r10 + 1 of
# them (-1: all).
jj_split:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    mov r12, rdx
    shr rax, 8
    lea r13, [rdx+rax]
    mov rbp, r10
    mov r15, [rip+jj_ve]            # the parts are put down from the end of the values, as those of a JSON text
    cmp dil, V_NONE
    jbe 5f
    mov rax, rdi
    call jj_istext
    mov r14, rsi
    mov rbx, rdi
    shr rbx, 8
    jnz 1f
    FAIL type
1:  xor eax, eax
    test rbp, rbp
    jz 2f
    mov rsi, r12
    mov rcx, r13
    mov rdi, r14
    mov rdx, rbx
    call jj_find
2:  mov rsi, r12
    test rax, rax
    jz 3f
    mov rdx, rax
    lea r12, [rax+rbx]
    dec rbp
    call .Lz_part
    jmp 1b
3:  mov rdx, r13
    call .Lz_part
    jmp 8f
5:  mov rcx, r13
    sub rcx, r12
    shl rcx, 2
    call jj_cost
51: mov rsi, r12                    # white space: also at the ends
    cmp r12, r13
    jae 8f
    call jj_point
    call jj_space
    jne 6f
    add r12, rdx
    jmp 51b
6:  test rbp, rbp
    jnz 7f
    mov rsi, r12                    # the rest is one part
    mov rdx, r13
    call .Lz_part
    jmp 8f
7:  dec rbp
    mov rbx, r12
71: mov rsi, rbx
    cmp rbx, r13
    jae 72f
    call jj_point
    call jj_space
    je 72f
    add rbx, rdx
    jmp 71b
72: mov rsi, r12
    mov rdx, rbx
    call .Lz_part
    mov r12, rbx
    jmp 51b
8:  call jj_unpile
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret
.Lz_part:                           # the text rsi .. rdx onto the pile
    mov rax, rdx
    sub rax, rsi
    shl rax, 8
    or rax, V_STR
    mov rdx, rsi

# rax, rdx onto the pile that grows down from the end of the values.
jj_pile:
    dec qword ptr [rip+jj_left]
    js jj_nosteps
    mov rcx, [rip+jj_ve]
    sub rcx, 16
    cmp rcx, [rip+jj_vp]
    jb 1f
    mov [rip+jj_ve], rcx
    mov [rcx], rax
    mov [rcx+8], rdx
    ret
1:  FAIL vroom

# What lies on the pile up to r15 -> a list of it, in the order it came: rax, rdx.
jj_unpile:
    mov rdi, r15
    sub rdi, [rip+jj_ve]
    push rdi
    call jj_alloc
    pop rcx
    mov rdx, rax
    mov rdi, rax
    mov rsi, r15
    mov rax, rcx
    shl rax, 4                      # (16 bytes each, and the count from the bit 8 on)
    or rax, V_LIST
1:  cmp rsi, [rip+jj_ve]
    jbe 2f
    sub rsi, 16
    mov rcx, [rsi]
    mov [rdi], rcx
    mov rcx, [rsi+8]
    mov [rdi+8], rcx
    add rdi, 16
    jmp 1b
2:  mov [rip+jj_ve], r15
    ret

# The lines of the text rax, rdx: what Python takes for the end of one, and \r\n is one end.
jj_lines:
    push r12
    push r13
    push r15
    mov r12, rdx
    shr rax, 8
    lea r13, [rdx+rax]
    lea rcx, [rax*4]                # (byte by byte)
    call jj_cost
    mov r15, [rip+jj_ve]
1:  cmp r12, r13
    jae 5f
    mov rdx, r12
    mov ecx, 1                      # the bytes of the end
2:  cmp rdx, r13
    jae 3f
    movzx eax, byte ptr [rdx]
    cmp eax, 10
    jb 25f
    cmp eax, 13
    jbe 3f
    cmp eax, 0x1c
    jb 25f
    cmp eax, 0x1e
    jbe 3f
    cmp eax, 0xc2
    je 21f
    cmp eax, 0xe2
    jne 25f
    cmp byte ptr [rdx+1], 0x80      # U+2028, U+2029
    jne 25f
    movzx eax, byte ptr [rdx+2]
    or eax, 1
    cmp eax, 0xa9
    jne 25f
    mov ecx, 3
    jmp 3f
21: cmp byte ptr [rdx+1], 0x85      # U+0085
    jne 25f
    mov ecx, 2
    jmp 3f
25: inc rdx
    jmp 2b
3:  mov rsi, r12
    lea r12, [rdx+rcx]
    cmp r12, r13
    jae 4f
    cmp word ptr [rdx], 0x0a0d
    jne 4f
    inc r12
4:  call .Lz_part
    jmp 1b
5:  call jj_unpile
    pop r15
    pop r13
    pop r12
    ret

# The list rax, rdx with the text rdi, rsi between its values, or of each the member r8, r9 (when that is not
# undefined).  r8 = 0xff: each has to be a text.
jj_join:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, 24
    mov r12, rdi
    mov r13, rsi
    mov r14, r8
    mov r15, r9
    call jj_list
    mov rbx, rax
    mov rbp, rdx
    mov rax, [rip+jj_op]
    mov [rsp], rax
    mov qword ptr [rsp+8], 0
1:  cmp [rsp+8], rbx
    jae 4f
    cmp qword ptr [rsp+8], 0
    je 2f
    mov rax, r12
    mov rdx, r13
    call jj_outv
2:  mov rax, [rbp]
    mov rdx, [rbp+8]
    cmp r14b, V_UNDEF
    je 3f
    cmp r14b, 0xff
    jne 25f
    call jj_istext
    jmp 3f
25: mov rdi, r14
    mov rsi, r15
    call jj_path
3:  call jj_outv
    add rbp, 16
    inc qword ptr [rsp+8]
    dec qword ptr [rip+jj_left]
    jns 1b
    jmp jj_nosteps
4:  mov rdi, [rsp]
    call jj_take
    add rsp, 24
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

# The member rdi, rsi of rax, rdx, a name with dots, or a number -> rax, rdx.
jj_path:
    cmp dil, V_STR
    jne jj_item
    push r12
    push r13
    mov r12, rsi
    shr rdi, 8
    lea r13, [rsi+rdi]
    mov rcx, rdi
    call jj_cost
1:  dec qword ptr [rip+jj_left]     # (a part looks for a member, however short it is)
    js jj_nosteps
    mov rsi, r12
2:  cmp r12, r13
    jae 3f
    cmp byte ptr [r12], '.'
    je 3f
    inc r12
    jmp 2b
3:  mov rdi, r12
    sub rdi, rsi
    call .Lh_num
    call jj_item
    inc r12
    cmp r12, r13
    jbe 1b
    pop r13
    pop r12
    ret
.Lh_num:                            # the rdi letters at rsi as an index: a number when they are digits, else a name
    xor r8d, r8d
    xor ecx, ecx
    test rdi, rdi
    jz 2f
    cmp rdi, 9
    ja 2f
1:  movzx r9d, byte ptr [rsi+rcx]
    sub r9d, '0'
    cmp r9d, 9
    ja 2f
    imul r8, r8, 10
    add r8, r9
    inc rcx
    cmp rcx, rdi
    jb 1b
    mov edi, V_INT
    mov rsi, r8
    ret
2:  shl rdi, 8
    or rdi, V_STR
    ret

# The pairs of the map rax, rdx as a list of tuples.
jj_pairs:
    cmp al, V_UNDEF
    je 3f
    cmp al, V_MAP
    je 1f
    FAIL type
1:  push rbx
    push r12
    mov rbx, rdx
    mov r12, rax
    shr r12, 8
    mov rdi, r12
    shl rdi, 4
    call jj_alloc                   # (a pair in a map lies as a tuple of two)
    mov rdx, rax
    mov rcx, r12
    mov rdi, rax
2:  test rcx, rcx
    jz 25f
    mov qword ptr [rdi], V_TUPLE+(2<<8)
    mov [rdi+8], rbx
    add rbx, 32
    add rdi, 16
    dec rcx
    jmp 2b
25: mov rax, r12
    shl rax, 8
    or rax, V_LIST
    pop r12
    pop rbx
    ret
3:  mov eax, V_LIST
    ret

# ---- methods ----------------------------------------------------------------------------------------------------------------

jj_method:
    mov rax, [rbp+FR_V]
    mov rdx, [rbp+FR_V+8]
    mov rdi, [rbp+FR_A]
    mov rsi, [rbp+FR_A+8]
    mov ecx, [rbp+FR_ID]
    cmp al, V_UNDEF
    jne 1f
    FAIL undef
1:  cmp ecx, M_ITEMS                # those of a map,
    jb 2f
    cmp ecx, M_GET
    ja 2f
    cmp al, V_MAP
    jne .Lm_no
    cmp ecx, M_KEYS
    jb jj_pairs
    je .Lm_keys
    cmp ecx, M_GET
    je .Lm_get
    push rbx                        # values
    push r12
    mov rbx, rdx
    mov r12, rax
    shr r12, 8
    mov rdi, r12
    shl rdi, 4
    call jj_alloc
    mov rdx, rax
    mov rcx, r12
    mov rdi, rax
11: test rcx, rcx
    jz 12f
    mov rax, [rbx+16]
    mov [rdi], rax
    mov rax, [rbx+24]
    mov [rdi+8], rax
    add rbx, 32
    add rdi, 16
    dec rcx
    jmp 11b
12: mov rax, r12
    shl rax, 8
    or rax, V_LIST
    pop r12
    pop rbx
    ret
2:  cmp al, V_LIST                  # of a list,
    je .Lm_oflist
    cmp al, V_TUPLE
    je .Lm_oflist
    cmp al, V_STR                   # and of a text
    jne .Lm_no
    cmp dil, V_UNDEF
    jne 21f
    cmp qword ptr [rbp+FR_N], 0
    jne .Lm_type
21: lea r8, [rip+jm_tab]
    movsxd rcx, dword ptr [r8+rcx*4]
    add rcx, r8
    jmp rcx
.balign 4
jm_tab:
    .long .Lm_strip - jm_tab, .Lm_lstrip - jm_tab, .Lm_rstrip - jm_tab, .Lm_starts - jm_tab, .Lm_ends - jm_tab
    .long .Lm_split - jm_tab, .Lm_replace - jm_tab, .Lm_no - jm_tab, .Lm_no - jm_tab, .Lm_no - jm_tab, .Lm_no - jm_tab
    .long .Lm_capital - jm_tab, .Lm_upper - jm_tab, .Lm_lower - jm_tab, .Lm_index - jm_tab, .Lm_count - jm_tab
    .long .Lm_title - jm_tab, jj_lines - jm_tab, .Lm_join - jm_tab, .Lm_no - jm_tab
.Lm_no:
    FAIL call
.Lm_type:
    FAIL type
.Lm_keys:
    call jj_list
    shl rax, 8
    or rax, V_LIST
    ret
.Lm_get:
    call .Lf_hashk
    call jj_mget
    jnc 1f
    mov rax, [rbp+FR_A+16]
    mov rdx, [rbp+FR_A+24]
    cmp qword ptr [rbp+FR_N], 2
    je 1f
    mov eax, V_NONE
1:  ret
.Lm_strip:
    mov ecx, 3
    jmp jj_strip
.Lm_lstrip:
    mov ecx, 1
    jmp jj_strip
.Lm_rstrip:
    mov ecx, 2
    jmp jj_strip
.Lm_split:
    mov r10, -1
    cmp qword ptr [rbp+FR_N], 2
    jne jj_split
    push rax
    push rdx
    mov rax, [rbp+FR_A+16]
    mov rdx, [rbp+FR_A+24]
    call jj_whole
    mov r10, rdx
    pop rdx
    pop rax
    jmp jj_split
.Lm_replace:
    mov r10, -1
    cmp qword ptr [rbp+FR_N], 3
    jne 1f
    push rax
    push rdx
    mov rax, [rbp+FR_A+32]
    mov rdx, [rbp+FR_A+40]
    call jj_whole
    mov r10, rdx
    pop rdx
    pop rax
1:  mov r8, [rbp+FR_A+16]
    mov r9, [rbp+FR_A+24]
    jmp jj_repl
.Lm_capital:
    mov ecx, 2
    jmp jj_case
.Lm_upper:
    mov ecx, 1
    jmp jj_case
.Lm_lower:
    xor ecx, ecx
    jmp jj_case
.Lm_title:
    mov ecx, 3
    jmp jj_case
.Lm_join:
    xchg rax, rdi
    xchg rdx, rsi
    mov r8d, 0xff                   # (each has to be a text)
    jmp jj_join

# startswith and endswith: a text, or a tuple of them.
.Lm_starts:
.Lm_ends:
    push rbx
    push r12
    mov r12d, 1
    lea rbx, [rbp+FR_A]
    cmp dil, V_TUPLE
    jne 1f
    mov rbx, rsi
    mov r12, rdi
    shr r12, 8
1:  test r12, r12
    jz 4f
    dec qword ptr [rip+jj_left]
    js jj_nosteps
    mov rax, [rbx]
    mov rdi, [rbx+8]
    call jj_istext
    shr rax, 8
    mov rcx, [rbp+FR_V]
    shr rcx, 8
    mov rsi, [rbp+FR_V+8]
    cmp rax, rcx
    ja 3f
    cmp dword ptr [rbp+FR_ID], M_STARTS
    je 2f
    add rsi, rcx
    sub rsi, rax
2:  mov rcx, rax
    call jj_cost
    mov rcx, rax
    test rcx, rcx                   # (none: the same)
    jz 77f
    repe cmpsb
77:
    je 5f
3:  add rbx, 16
    dec r12
    jmp 1b
4:  pop r12
    pop rbx
    jmp .Le_false
5:  pop r12
    pop rbx
    jmp .Le_true

.Lm_index:
.Lm_count:
    push rbx
    push r12
    push r13
    xchg rax, rdi
    call jj_istext
    shr rax, 8
    mov r13, rax
    mov rbx, rsi                    # what is looked for
    mov rsi, rdx
    shr rdi, 8
    lea rcx, [rdx+rdi]
    xor r12d, r12d
    test r13, r13
    jnz 1f
    xor edx, edx                    # nothing: at the start, and once more than there are characters
    cmp dword ptr [rbp+FR_ID], M_COUNT
    jne 3f
    sub rcx, rsi
    call jj_chars
    lea rdx, [rax+1]
    jmp 3f
1:  mov rdi, rbx
    mov rdx, r13
    call jj_find
    test rax, rax
    jz 2f
    inc r12
    lea rsi, [rax+r13]
    cmp dword ptr [rbp+FR_ID], M_COUNT
    je 1b
    mov rsi, [rbp+FR_V+8]
    mov rcx, rax
    sub rcx, rsi
    call jj_chars
    mov rdx, rax
    jmp 3f
2:  mov rdx, r12
    cmp dword ptr [rbp+FR_ID], M_COUNT
    jne .Lm_no2
3:  mov eax, V_INT
    pop r13
    pop r12
    pop rbx
    ret
.Lm_no2:
    FAIL value

.Lm_oflist:                         # index and count
    cmp ecx, M_INDEX
    je 1f
    cmp ecx, M_COUNT
    jne .Lm_no
1:  push rbx
    push r12
    push r13
    mov rbx, rdx
    xor r12d, r12d
    xor r13d, r13d
2:  mov rcx, [rbp+FR_V]
    shr rcx, 8
    cmp r12, rcx
    jae 4f
    dec qword ptr [rip+jj_left]
    js jj_nosteps
    mov rax, [rbx]
    mov rdx, [rbx+8]
    mov rdi, [rbp+FR_A]
    mov rsi, [rbp+FR_A+8]
    call jj_eq
    jne 3f
    inc r13
    mov rdx, r12
    cmp dword ptr [rbp+FR_ID], M_INDEX
    je 5f
3:  add rbx, 16
    inc r12
    jmp 2b
4:  mov rdx, r13
    cmp dword ptr [rbp+FR_ID], M_INDEX
    je .Lm_no2
5:  mov eax, V_INT
    pop r13
    pop r12
    pop rbx
    ret

# ---- tests ------------------------------------------------------------------------------------------------------------------

.Le_test:
    push rbx
    push r12
    push r13
    mov rbx, rdi
    mov rdi, [rbx+N_A]
    call jj_ev
    mov r12, rax
    mov r13, rdx
    xor eax, eax
    xor edx, edx
    mov rdi, [rbx+N_C]
    test rdi, rdi
    jz 1f
    call jj_ev
1:  mov rdi, rax
    mov rsi, rdx
    mov rax, r12
    mov rdx, r13
    mov rcx, [rbx+N_B]
    call jj_test
    mov edx, eax
    mov eax, V_BOOL
    pop r13
    pop r12
    pop rbx
    ret

# The test ecx (X_*) of rax, rdx with the argument rdi, rsi -> eax = 1 or 0.
jj_test:
    lea r8, [rip+jx_tab]
    movsxd rcx, dword ptr [r8+rcx*4]
    add rcx, r8
    movzx r9d, al
    jmp rcx
.balign 4
jx_tab:
    .long .Lx_def - jx_tab, .Lx_undef - jx_tab, .Lx_none - jx_tab, .Lx_string - jx_tab, .Lx_mapping - jx_tab
    .long .Lx_iter - jx_tab, .Lx_number - jx_tab, .Lx_integer - jx_tab, .Lx_float - jx_tab, .Lx_bool - jx_tab
    .long .Lx_true - jx_tab, .Lx_false - jx_tab, .Lx_callable - jx_tab, .Lx_eq - jx_tab, .Lx_ne - jx_tab, .Lx_in - jx_tab
    .long .Lx_odd - jx_tab, .Lx_even - jx_tab, .Lx_lt - jx_tab, .Lx_gt - jx_tab, .Lx_le - jx_tab, .Lx_ge - jx_tab
    .long .Lx_same - jx_tab, .Lx_seq - jx_tab
.Lx_def:
    cmp r9d, V_UNDEF
    jne .Lx_yes
    jmp .Lx_no
.Lx_undef:
    cmp r9d, V_UNDEF
    je .Lx_yes
    jmp .Lx_no
.Lx_none:
    cmp r9d, V_NONE
    je .Lx_yes
    jmp .Lx_no
.Lx_string:
    cmp r9d, V_STR
    je .Lx_yes
    jmp .Lx_no
.Lx_mapping:
    cmp r9d, V_MAP
    je .Lx_yes
    jmp .Lx_no
.Lx_iter:
    cmp r9d, V_LOOP
    je .Lx_yes
    cmp r9d, V_GEN
    je .Lx_yes
.Lx_seq:
    cmp r9d, V_UNDEF
    je .Lx_yes
    cmp r9d, V_STR
    jb .Lx_no
    cmp r9d, V_MAP
    jbe .Lx_yes
    jmp .Lx_no
.Lx_number:
    cmp r9d, V_BOOL
    jb .Lx_no
    cmp r9d, V_NUM
    jbe .Lx_yes
    jmp .Lx_no
.Lx_integer:
    cmp r9d, V_INT
    je .Lx_yes
    cmp r9d, V_NUM
    jne .Lx_no
    call .Lx_frac
    jz .Lx_yes
    jmp .Lx_no
.Lx_float:
    cmp r9d, V_NUM
    jne .Lx_no
    call .Lx_frac
    jnz .Lx_yes
    jmp .Lx_no
.Lx_bool:
    cmp r9d, V_BOOL
    je .Lx_yes
    jmp .Lx_no
.Lx_true:
    cmp r9d, V_BOOL
    jne .Lx_no
    test rdx, rdx
    jnz .Lx_yes
    jmp .Lx_no
.Lx_false:
    cmp r9d, V_BOOL
    jne .Lx_no
    test rdx, rdx
    jz .Lx_yes
    jmp .Lx_no
.Lx_callable:
    cmp r9d, V_MACRO
    je .Lx_yes
    cmp r9d, V_UNDEF                # (jinja2's has a call, that refuses)
    je .Lx_yes
    cmp r9d, V_METH
    jae .Lx_yes
    jmp .Lx_no
.Lx_same:                           # (1 is not the same as true)
    movzx r10d, dil
    cmp r9d, r10d
    jne .Lx_no
.Lx_eq:
    call jj_eq
    je .Lx_yes
    jmp .Lx_no
.Lx_ne:
    call jj_eq
    jne .Lx_yes
    jmp .Lx_no
.Lx_in:
    xchg rax, rdi
    xchg rdx, rsi
    jmp jj_isin
.Lx_odd:
    call jj_whole
    mov eax, edx
    and eax, 1
    ret
.Lx_even:
    call jj_whole
    mov eax, edx
    not eax
    and eax, 1
    ret
.Lx_lt:
    mov ecx, CO_LT
    jmp .Lx_rel
.Lx_gt:
    mov ecx, CO_GT
    jmp .Lx_rel
.Lx_le:
    mov ecx, CO_LE
    jmp .Lx_rel
.Lx_ge:
    mov ecx, CO_GE
.Lx_rel:
    xchg rax, rdi
    xchg rdx, rsi
    call jj_rel
    mov eax, ecx
    ret
.Lx_yes:
    mov eax, 1
    ret
.Lx_no:
    xor eax, eax
    ret
.Lx_frac:                           # do the letters of the number rax, rdx have a point or an exponent? -> the flag Z when not
    shr rax, 8
    mov rcx, rax
    call jj_cost
1:  mov cl, [rdx]
    cmp cl, '.'
    je 2f
    or cl, 0x20
    cmp cl, 'e'
    je 2f
    inc rdx
    dec rax
    jnz 1b
    ret
2:  test rsp, rsp
    ret

# ---- filters ----------------------------------------------------------------------------------------------------------------

.Le_filt:
    push rbx
    push rbp
    mov rbx, rdi
    mov rdi, [rbx+N_A]
    call jj_ev
    sub rsp, FR_SIZE
    mov rbp, rsp
    mov [rbp+FR_V], rax
    mov [rbp+FR_V+8], rdx
    mov rax, [rbx+N_D]
    mov [rbp+FR_KW], rax
    mov rax, [rbx+N_B]
    mov [rbp+FR_ID], rax
    mov rdi, [rbx+N_C]
    call jj_args
    call jj_filter
    add rsp, FR_SIZE
    pop rbp
    pop rbx
    ret

# The filter of the frame rbp -> rax, rdx.
jj_filter:
    push rbx
    push r12
    push r13
    push r14
    push r15
    call 1f
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
1:  mov rax, [rbp+FR_V]
    mov rdx, [rbp+FR_V+8]
    mov rcx, [rbp+FR_ID]
    lea r8, [rip+jf_tab]
    movsxd rcx, dword ptr [r8+rcx*4]
    add rcx, r8
    jmp rcx
.balign 4
jf_tab:
    .long .Lf_tojson - jf_tab, .Lf_length - jf_tab, .Lf_trim - jf_tab, jj_str - jf_tab, .Lf_join - jf_tab
    .long .Lf_default - jf_tab, .Lf_list - jf_tab, .Lf_items - jf_tab, .Lf_replace - jf_tab, .Lf_attrs - jf_tab
    .long .Lf_attrs - jf_tab, .Lf_plain - jf_tab, .Lf_plain - jf_tab, .Lf_map - jf_tab, .Lf_lower - jf_tab
    .long .Lf_upper - jf_tab, .Lf_last - jf_tab, .Lf_first - jf_tab, .Lf_int - jf_tab, .Lf_sort - jf_tab
    .long .Lf_unique - jf_tab, .Lf_min - jf_tab, .Lf_min - jf_tab, .Lf_capital - jf_tab, .Lf_reverse - jf_tab
    .long .Lf_title - jf_tab, .Lf_abs - jf_tab

.Lf_length:
    movzx ecx, al
    shr rax, 8
    cmp ecx, V_UNDEF
    je 1f
    cmp ecx, V_STR
    jb 9f
    je 2f
    cmp ecx, V_MAP
    ja 9f
1:  mov rdx, rax
    mov eax, V_INT
    ret
2:  mov rsi, rdx
    mov rcx, rax
    call jj_chars
    jmp 1b
9:  FAIL type
.Lf_trim:
    call jj_str
    mov rdi, [rbp+FR_A]
    mov rsi, [rbp+FR_A+8]
    cmp dil, V_UNDEF
    jne 1f
    cmp qword ptr [rbp+FR_N], 0     # (undefined, but there)
    je 1f
    FAIL type
1:  mov ecx, 3
    jmp jj_strip
.Lf_items:
    call jj_pairs

# The list rax, rdx as a generator: true also when it has nothing, gone through once, and without a length.
jj_gen:
    push rax
    push rdx
    mov edi, 16
    call jj_alloc
    pop rdx
    pop rcx
    shr rcx, 8
    mov [rax], rcx
    mov [rax+8], rdx
    mov rdx, rax
    mov eax, V_GEN
    ret
.Lf_list:
    call jj_list
    shl rax, 8
    or rax, V_LIST
    ret
.Lf_replace:
    call jj_str
    mov rbx, rax
    mov r12, rdx
    mov r10, -1
    cmp qword ptr [rbp+FR_N], 3
    jne 1f
    mov rax, [rbp+FR_A+32]
    mov rdx, [rbp+FR_A+40]
    call jj_whole
    mov r10, rdx
1:  push r10
    mov rax, [rbp+FR_A]
    mov rdx, [rbp+FR_A+8]
    call jj_str
    mov r13, rax
    mov r14, rdx
    mov rax, [rbp+FR_A+16]
    mov rdx, [rbp+FR_A+24]
    call jj_str
    mov r8, rax
    mov r9, rdx
    mov rdi, r13
    mov rsi, r14
    mov rax, rbx
    mov rdx, r12
    pop r10
    jmp jj_repl
.Lf_lower:
    xor ebx, ebx
    jmp .Lf_case
.Lf_upper:
    mov ebx, 1
    jmp .Lf_case
.Lf_capital:
    mov ebx, 2
    jmp .Lf_case
.Lf_title:
    mov ebx, 4
.Lf_case:
    call jj_str
    mov ecx, ebx
    jmp jj_case
.Lf_first:
    push rax
    push rdx
    call jj_list
    pop rsi
    pop rdi
    test rax, rax
    jz .Le_undef
    cmp dil, V_GEN                  # the others are still to come
    jne 1f
    dec rax
    mov [rsi], rax
    lea rcx, [rdx+16]
    mov [rsi+8], rcx
1:  mov rax, [rdx]
    mov rdx, [rdx+8]
    ret
.Lf_last:
    cmp al, V_GEN
    jne 1f
    FAIL type
1:  call jj_list
    test rax, rax
    jz .Le_undef
    shl rax, 4
    add rdx, rax
    mov rax, [rdx-16]
    mov rdx, [rdx-8]
    ret
.Lf_abs:
    call jj_whole
    test rdx, rdx
    jns 1f
    neg rdx
    jmp jj_range
1:  ret

.Lf_default:                        # default(other, boolean)
    mov rbx, rax
    mov r12, rdx
    cmp al, V_UNDEF
    je 2f
    mov ecx, 1
    lea rsi, [rip+jk_boolean]
    call jj_arg
    jc 1f
    call jj_true
    jz 1f
    mov rax, rbx
    mov rdx, r12
    call jj_true
    jz 2f
1:  mov rax, rbx
    mov rdx, r12
    ret
2:  xor ecx, ecx
    lea rsi, [rip+jk_other]
    call jj_arg
    jnc 3f
    mov eax, V_STR                  # ('': an empty text has an address, too, which a search looks at)
    mov rdx, [rip+jj_t]
3:  ret
jk_boolean: .asciz "boolean"
jk_other:   .asciz "default_value"
jk_attr:    .asciz "attribute"
jk_default: .asciz "default"
jk_reverse: .asciz "reverse"
jk_d:       .asciz "d"
jk_ascii:   .asciz "ensure_ascii"
jk_indent:  .asciz "indent"
jk_seps:    .asciz "separators"
jk_sort:    .asciz "sort_keys"

.Lf_join:                           # join(between, attribute)
    xor ecx, ecx
    lea rsi, [rip+jk_d]
    call jj_arg
    jnc 1f
    mov eax, V_STR
    mov rdx, [rip+jj_t]
1:  mov rbx, rax
    mov r12, rdx
    mov ecx, 1
    lea rsi, [rip+jk_attr]
    call jj_arg
    jnc 2f
    xor eax, eax
2:  mov r8, rax
    mov r9, rdx
    mov rdi, rbx
    mov rsi, r12
    mov rax, [rbp+FR_V]
    mov rdx, [rbp+FR_V+8]
    jmp jj_join

.Lf_int:                            # int(otherwise)
    movzx ecx, al
    cmp ecx, V_INT
    je 9f
    cmp ecx, V_BOOL
    je 8f
    cmp ecx, V_NUM
    je 5f
    cmp ecx, V_STR
    je 0f
    cmp ecx, V_UNDEF
    jne 7f
    FAIL undef
0:  xor edi, edi                    # a text: white space, a sign, digits
    mov ecx, 3
    call jj_strip
    shr rax, 8
1:  mov rcx, rax
    shl rcx, 3
    call jj_cost
    mov rsi, rdx
    lea r11, [rdx+rax]
    xor r9d, r9d                    # 1: below zero
    mov edi, V_INT                  # and the client's when one of its digits is
    test rax, rax
    jz 7f
    mov al, [rsi]
    cmp al, '+'
    je 15f
    cmp al, '-'
    jne 2f
    mov r9d, 1
15: inc rsi
2:  mov r10, rsi
    xor edx, edx
3:  cmp rsi, r11
    jae 34f
    movzx ecx, byte ptr [rsi]
    sub ecx, '0'
    cmp ecx, 9
    ja 35f
    mov rax, rdx
    shr rax, 59                     # (ten times that and a digit stay within 63 bits)
    jnz 33f
    lea rdx, [rdx+rdx*4]
    lea rdx, [rcx+rdx*2]
    call jj_origin
    shl r8d, 8
    or edi, r8d
    inc rsi
    jmp 3b
33: FAIL range
34: cmp rsi, r10
    je 7f
    jmp 4f
35: cmp cl, '.'-'0'                 # with a fraction: without it
    jne 37f
36: inc rsi
    cmp rsi, r11
    jae 365f
    movzx ecx, byte ptr [rsi]
    sub ecx, '0'
    cmp ecx, 9
    jbe 36b
    jmp 37f
365: lea rax, [r10+1]               # (a point alone is none)
    cmp rsi, rax
    je 7f
4:  mov eax, edi
    test r9d, r9d
    jz jj_range
    neg rdx
    jmp jj_range
37: cmp byte ptr [rsi], 0x80        # digits of other scripts, 1_000, 1e3: Python knows them, this does not
    jb 374f
    call jj_point
    lea rdx, [rip+jj_zeros]
371: movzx ecx, word ptr [rdx]
    test ecx, ecx
    jz 372f
    add rdx, 2
    mov r8d, eax
    sub r8d, ecx
    cmp r8d, 9
    ja 371b
    jmp 39f
372: lea ecx, [rax-0x10480]         # (beyond 16 bits not told apart: letters of old scripts and of formulas are taken for digits)
    cmp ecx, 0x1e960-0x10480
    jb 39f
    sub eax, 0x1fbf0
    cmp eax, 9
    jbe 39f
    jmp 7f
374: cmp rsi, r10
    je 7f
    inc rsi
    cmp rsi, r11
    jae 7f
    cmp cl, '_'-'0'
    je 38f
    or cl, 0x20
    cmp cl, ('e'-'0')|0x20
    jne 7f
    movzx eax, byte ptr [rsi]
    cmp al, '-'
    je 39f
    cmp al, '+'
    je 39f
38: movzx eax, byte ptr [rsi]
    sub eax, '0'
    cmp eax, 9
    ja 7f
39: FAIL form
5:  push rax                        # a number of the request's in letters: its digits, or its double
    push rdx
    call .Lx_frac
    pop rdx
    pop rax
    jnz 55f
    shr rax, 8
    jmp 1b
55: mov rsi, rdx
    call jj_origin
    vmovsd xmm0, [rdx-8]
    vcvttsd2si rdx, xmm0
    call jj_range
    mov eax, r8d
    shl eax, 8
    or eax, V_INT
    ret
7:  xor ecx, ecx
    lea rsi, [rip+jk_default]
    call jj_arg
    jnc 9f
    xor edx, edx
8:  mov eax, V_INT
9:  ret

.balign 2
jj_zeros:                           # the zeros of the other scripts, each with its nine digits behind it (Unicode's Nd)
    .word 0x660, 0x6f0, 0x7c0, 0x966, 0x9e6, 0xa66, 0xae6, 0xb66, 0xbe6, 0xc66, 0xce6, 0xd66, 0xde6, 0xe50, 0xed0, 0xf20
    .word 0x1040, 0x1090, 0x17e0, 0x1810, 0x1946, 0x19d0, 0x1a80, 0x1a90, 0x1b50, 0x1bb0, 0x1c40, 0x1c50, 0xa620, 0xa8d0, 0xa900, 0xa9d0
    .word 0xa9f0, 0xaa50, 0xabf0, 0xff10, 0

# The ecx arguments for the filter or test whose row (jr_row) rax is: ends in jj_fail when they are too few or too many.
jj_fits:
    movzx r8d, byte ptr [rax+1]
    cmp ecx, r8d
    jl 1f
    movzx r8d, byte ptr [rax+2]
    cmp ecx, r8d
    jg 1f
    ret
1:  FAIL margs

# selectattr(name, test, argument), rejectattr; select(test, argument), reject: in r15 what stands in front of the test's name.
.Lf_attrs:
    mov r15d, 1
    jmp 1f
.Lf_plain:
    xor r15d, r15d
1:  call jj_some
    call jj_list
    mov rbx, rdx                    # what is left to look at,
    mov r12, rax
    mov rdi, rax
    shl rdi, 4
    call jj_alloc
    push rax
    mov r13, rax                    # and where the next one goes
    mov r14, -1                     # the test, -1: is it true?
    cmp [rbp+FR_N], r15
    jbe 3f
    mov rcx, r15
    shl rcx, 4
    mov rax, [rbp+rcx+FR_A]
    mov rsi, [rbp+rcx+FR_A+8]
    call jj_istext
    mov rdx, rax
    shr rdx, 8
    lea rdi, [rip+jr_tests]
    call jr_row
    test rax, rax
    jnz 2f
    FAIL call
2:  mov ecx, [rbp+FR_N]
    sub ecx, r15d
    dec ecx
    call jj_fits
    movzx r14d, byte ptr [rax]
3:  test r12, r12
    jz 8f
    dec qword ptr [rip+jj_left]
    js jj_nosteps
    mov rax, [rbx]
    mov rdx, [rbx+8]
    test r15, r15
    jz 4f
    mov rdi, [rbp+FR_A]
    mov rsi, [rbp+FR_A+8]
    call jj_path
4:  cmp r14, 0
    jl 5f
    mov rcx, r15
    shl rcx, 4
    mov rdi, [rbp+rcx+FR_A+16]
    mov rsi, [rbp+rcx+FR_A+24]
    mov rcx, r14
    call jj_test
    jmp 6f
5:  call jj_true
    setne al
    movzx eax, al
6:  mov ecx, [rbp+FR_ID]            # (the numbers of those that keep what holds are odd)
    xor eax, ecx
    test eax, 1
    jnz 7f
    mov rax, [rbx]
    mov rdx, [rbx+8]
    mov [r13], rax
    mov [r13+8], rdx
    add r13, 16
7:  add rbx, 16
    dec r12
    jmp 3b
8:  pop rdx
    mov rax, r13
    sub rax, rdx
    shl rax, 4                      # (16 bytes each, and the count from the bit 8 on)
    jmp jj_gen

.Lf_map:                            # map(attribute=name, default=other), or map(filter, arguments)
    call jj_some
    call jj_list
    mov rbx, rdx
    mov r12, rax
    mov rdi, rax
    shl rdi, 4
    call jj_alloc
    mov r13, rax
    mov r14, r12
    shl r14, 8
    push rax
    lea rsi, [rip+jk_attr]
    call jj_kw
    jc 4f
    push rax
    push rdx
1:  test r12, r12
    jz 3f
    dec qword ptr [rip+jj_left]
    js jj_nosteps
    mov rax, [rbx]
    mov rdx, [rbx+8]
    mov rdi, [rsp+8]
    mov rsi, [rsp]
    call jj_path
    cmp al, V_UNDEF
    jne 2f
    lea rsi, [rip+jk_default]
    call jj_kw
    jnc 2f
    xor eax, eax
2:  mov [r13], rax
    mov [r13+8], rdx
    add rbx, 16
    add r13, 16
    dec r12
    jmp 1b
3:  pop rdx
    pop rdx
    pop rdx
    mov rax, r14
    jmp jj_gen
4:  mov rax, [rbp+FR_A]
    mov rsi, [rbp+FR_A+8]
    call jj_istext
    mov rdx, rax
    shr rdx, 8
    lea rdi, [rip+jr_filts]
    call jr_row
    test rax, rax
    jnz 5f
    FAIL call
5:  mov ecx, [rbp+FR_N]
    dec ecx
    call jj_fits
    sub rsp, FR_SIZE                # a frame for each: the arguments one further to the front
    mov rdi, rsp
    movzx eax, byte ptr [rax]
    mov [rdi+FR_ID], rax
    mov qword ptr [rdi+FR_KW], 0
    mov rax, [rbp+FR_N]
    dec rax
    mov [rdi+FR_N], rax
    lea rsi, [rbp+FR_A+16]
    add rdi, FR_A
    mov ecx, 6
    rep movsq
    xor eax, eax
    mov [rdi], rax
    mov [rdi+8], rax
    mov rax, rsp
    push rbp
    mov rbp, rax
6:  test r12, r12
    jz 7f
    dec qword ptr [rip+jj_left]
    js jj_nosteps
    mov rax, [rbx]
    mov rdx, [rbx+8]
    mov [rbp+FR_V], rax
    mov [rbp+FR_V+8], rdx
    call jj_filter
    mov [r13], rax
    mov [r13+8], rdx
    add rbx, 16
    add r13, 16
    dec r12
    jmp 6b
7:  pop rbp
    add rsp, FR_SIZE
    pop rdx
    mov rax, r14
    jmp jj_gen

# What a value is compared by: a text in small letters.
.Lf_key:
    cmp al, V_STR
    jne 1f
    xor ecx, ecx
    jmp jj_case
1:  ret

# rax, rdx has to be something that Python can put into a set: no list, no map, no tuple with one of them.  Clobbers rcx.
.Lf_hash:
    dec qword ptr [rip+jj_left]
    js jj_nosteps
    cmp al, V_LIST
    je 3f
    cmp al, V_MAP
    je 3f
    cmp al, V_TUPLE
    jne 2f
    call jj_in
    push rax
    push rdx
    mov rcx, rax
    shr rcx, 8
1:  dec rcx
    js 15f
    push rcx
    push rdx
    mov rax, [rdx]
    mov rdx, [rdx+8]
    call .Lf_hash
    pop rdx
    pop rcx
    add rdx, 16
    jmp 1b
15: pop rdx
    pop rax
    dec qword ptr [rip+jj_deep]
2:  ret
3:  FAIL type
.Lf_hashk:                          # the same for rdi, rsi: a key of a map
    cmp dil, V_STR
    je 2b
    push rax
    push rdx
    mov rax, rdi
    mov rdx, rsi
    call .Lf_hash
    pop rdx
    pop rax
    ret

.Lf_unique:
    call jj_list
    mov rbx, rdx
    mov r12, rax
    mov rdi, rax
    shl rdi, 5
    call jj_alloc                   # the values, then what they are compared by
    mov r13, rax
    mov r14, r12
    shl r14, 4
    add r14, rax
    xor r15d, r15d
1:  test r12, r12
    jz 4f
    mov rax, [rbx]
    mov rdx, [rbx+8]
    call .Lf_key
    call .Lf_hash
    push rax
    push rdx
    mov rdi, rax
    mov rsi, rdx
    mov rax, r15
    shl rax, 8
    or rax, V_LIST
    mov rdx, r14
    call jj_isin
    pop rdx
    pop rcx
    test eax, eax
    jnz 2f
    mov rdi, r15
    shl rdi, 4
    mov [r14+rdi], rcx
    mov [r14+rdi+8], rdx
    mov rax, [rbx]
    mov rdx, [rbx+8]
    mov [r13+rdi], rax
    mov [r13+rdi+8], rdx
    inc r15
2:  add rbx, 16
    dec r12
    jmp 1b
4:  mov rdx, r13
    mov rax, r15
    shl rax, 8
    jmp jj_gen

.Lf_min:                            # min and max: the first of them
    call jj_list
    mov rbx, rdx
    mov r12, rax
    test rax, rax
    jz .Le_undef
    mov r13, rbx                    # the best so far
1:  dec r12
    jz 3f
    dec qword ptr [rip+jj_left]
    js jj_nosteps
    add rbx, 16
    mov rax, [r13]
    mov rdx, [r13+8]
    call .Lf_key
    push rax
    push rdx
    mov rax, [rbx]
    mov rdx, [rbx+8]
    call .Lf_key
    pop rsi
    pop rdi
    cmp dword ptr [rbp+FR_ID], F_MAX
    jne 2f
    xchg rax, rdi
    xchg rdx, rsi
2:  call jj_order                   # the best so far, the new one (for max the other way round)
    jbe 1b
    mov r13, rbx
    jmp 1b
3:  mov rax, [r13]
    mov rdx, [r13+8]
    ret

.Lf_sort:                           # sort(reverse=, attribute=): those that are equal keep their order
    call jj_list
    mov rbx, rdx
    mov r12, rax
    mov rdi, rax
    shl rdi, 5
    call jj_alloc                   # {what it is compared by, the value}
    mov r13, rax
    xor r15d, r15d                  # 1: the largest first
    lea rsi, [rip+jk_reverse]
    call jj_kw
    jc 1f
    call jj_true
    setne r15b
1:  lea rsi, [rip+jk_attr]
    call jj_kw
    jnc 2f
    xor eax, eax
2:  push rax
    push rdx
    xor r14d, r14d                  # how many are in order
3:  cmp r14, r12
    jae 7f
    mov rax, [rbx]
    mov rdx, [rbx+8]
    mov rdi, [rsp+8]
    mov rsi, [rsp]
    cmp dil, V_UNDEF
    je 4f
    call jj_path
4:  call .Lf_key
    push rax
    push rdx
    push rbx
    mov rbx, r14
    shl rbx, 5
    add rbx, r13                    # where it may go
5:  cmp rbx, r13
    je 6f
    dec qword ptr [rip+jj_left]
    js jj_nosteps
    mov rax, [rbx-32]
    mov rdx, [rbx-24]
    mov rdi, [rsp+16]
    mov rsi, [rsp+8]
    test r15d, r15d
    jz 55f
    xchg rax, rdi
    xchg rdx, rsi
55: call jj_order                   # is it before the one there?
    jae 6f
    mov rax, [rbx-32]
    mov [rbx], rax
    mov rax, [rbx-24]
    mov [rbx+8], rax
    mov rax, [rbx-16]
    mov [rbx+16], rax
    mov rax, [rbx-8]
    mov [rbx+24], rax
    sub rbx, 32
    jmp 5b
6:  mov rdi, rbx
    pop rbx
    pop rdx
    pop rax
    mov [rdi], rax
    mov [rdi+8], rdx
    mov rax, [rbx]
    mov rdx, [rbx+8]
    mov [rdi+16], rax
    mov [rdi+24], rdx
    add rbx, 16
    inc r14
    jmp 3b
7:  pop rdx
    pop rdx
    mov rcx, r12                    # the values alone, moved to the front
    mov rsi, r13
    mov rdi, r13
8:  test rcx, rcx
    jz 9f
    mov rax, [rsi+16]
    mov [rdi], rax
    mov rax, [rsi+24]
    mov [rdi+8], rax
    add rsi, 32
    add rdi, 16
    dec rcx
    jmp 8b
9:  mov rax, r12
    shl rax, 8
    or rax, V_LIST
    mov rdx, r13
    ret

.Lf_reverse:
    cmp al, V_STR
    je 3f
    movzx r15d, al
    call jj_list
    mov rbx, rdx
    mov r12, rax
    mov rdi, rax
    shl rdi, 4
    call jj_alloc
    mov rdx, rax
    mov rcx, r12
    shl rcx, 4
    lea rdi, [rax+rcx]
    mov rcx, r12
1:  test rcx, rcx
    jz 2f
    sub rdi, 16
    mov rax, [rbx]
    mov [rdi], rax
    mov rax, [rbx+8]
    mov [rdi+8], rax
    add rbx, 16
    dec rcx
    jmp 1b
2:  mov rax, r12
    shl rax, 8
    cmp r15d, V_GEN                 # (of a generator a list, of a list a generator)
    jne jj_gen
    or rax, V_LIST
    ret
3:  call jj_list
    mov rbx, rdx
    mov r12, rax
    push qword ptr [rip+jj_op]
    shl rax, 4
    add rbx, rax
4:  test r12, r12
    jz 5f
    sub rbx, 16
    mov rdx, [rbx]
    mov rsi, [rbx+8]
    shr rdx, 8
    call jj_out
    dec r12
    jmp 4b
5:  pop rdi
    jmp jj_take

# ---- JSON -------------------------------------------------------------------------------------------------------------------

.Lf_tojson:                         # tojson(ensure_ascii, indent, separators=, sort_keys=)
    xor ecx, ecx
    lea rsi, [rip+jk_ascii]
    call jj_arg
    mov ebx, 0
    jc 1f
    call jj_true
    setne bl
1:  mov ecx, 1
    lea rsi, [rip+jk_indent]
    call jj_arg
    mov r12, -1
    jc 2f
    cmp al, V_NONE
    jbe 2f
    call jj_whole
    mov r12, rdx
    cmp rdx, 1000
    ja 9f
2:  lea rsi, [rip+jk_sort]
    call jj_kw
    mov r13d, 0
    jc 3f
    call jj_true
    setne r13b
3:  lea rsi, [rip+jk_seps]
    call jj_kw
    jc 4f
    cmp al, V_NONE
    je 4f
    call jj_list
    cmp rax, 2
    jne 9f
    mov rax, [rdx]
    call jj_istext
    mov [rip+jd_item], rax
    mov rax, [rdx+8]
    mov [rip+jd_item+8], rax
    mov rax, [rdx+16]
    call jj_istext
    mov [rip+jd_key], rax
    mov rax, [rdx+24]
    mov [rip+jd_key+8], rax
    jmp 6f
4:  mov eax, V_STR+(2<<8)
    lea rdx, [rip+jw_comma]
    test r12, r12
    js 5f
    mov eax, V_STR+(1<<8)           # (without the blank when each stands on a line of its own)
5:  mov [rip+jd_item], rax
    mov [rip+jd_item+8], rdx
    mov eax, V_STR+(2<<8)
    lea rdx, [rip+jw_colon]
    mov [rip+jd_key], rax
    mov [rip+jd_key+8], rdx
6:  mov [rip+jd_asc], rbx
    mov [rip+jd_ind], r12
    mov [rip+jd_sort], r13
    push qword ptr [rip+jj_op]
    mov rax, [rbp+FR_V]
    mov rdx, [rbp+FR_V+8]
    xor ecx, ecx
    call jj_dump
    pop rdi
    jmp jj_take
9:  FAIL type

# The value rax, rdx as `| tojson` writes it -> rax, rdx, a text.  Clobbers all caller-saved registers.
jj_dumped:
    mov ecx, V_STR+(2<<8)
    mov [rip+jd_item], rcx
    mov [rip+jd_key], rcx
    lea rcx, [rip+jw_comma]
    mov [rip+jd_item+8], rcx
    lea rcx, [rip+jw_colon]
    mov [rip+jd_key+8], rcx
    mov qword ptr [rip+jd_asc], 0
    mov qword ptr [rip+jd_ind], -1
    mov qword ptr [rip+jd_sort], 0
    push qword ptr [rip+jj_op]
    xor ecx, ecx
    call jj_dump
    pop rdi
    jmp jj_take

# rax, rdx as JSON into the output, ecx levels inside another value.
jj_dump:
    movzx r8d, al
    cmp r8d, V_STR
    je jj_dstr
    ja 3f
    cmp r8d, V_INT
    jae jj_outv
    lea rsi, [rip+jw_null]
    cmp r8d, V_NONE
    je jj_outc
    jb jj_nojson
    lea rsi, [rip+jw_false]
    test rdx, rdx
    jz jj_outc
    lea rsi, [rip+jw_true]
    jmp jj_outc
jj_nojson:
    FAIL json
3:  cmp r8d, V_MAP
    ja jj_nojson
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    call jj_in
    mov r12, rax
    mov rbx, rdx
    lea ebp, [rcx+1]
    mov r13, rax
    shr r13, 8                      # the count
    cmp r12b, V_MAP
    jne 4f
    cmp qword ptr [rip+jd_sort], 0
    je 4f
    call jj_sorted
4:  mov al, '['
    cmp r12b, V_MAP
    jne 5f
    mov al, '{'
5:  call jj_outb
    xor r14d, r14d
6:  cmp r14, r13
    jae 8f
    dec qword ptr [rip+jj_left]
    js jj_nosteps
    test r14, r14
    jz 65f
    mov rax, [rip+jd_item]
    mov rdx, [rip+jd_item+8]
    call jj_outv
65: mov ecx, ebp
    call .Ld_line
    mov rax, [rbx]
    mov rdx, [rbx+8]
    cmp r12b, V_MAP
    jne 7f
    cmp al, V_STR
    je 66f
    cmp al, V_INT                   # (a number as a key becomes a text)
    jne jj_nojson
    push qword ptr [rip+jj_op]
    call jj_outv
    pop rdi
    call jj_take
66: call jj_dstr
    mov rax, [rip+jd_key]
    mov rdx, [rip+jd_key+8]
    call jj_outv
    add rbx, 16
    mov rax, [rbx]
    mov rdx, [rbx+8]
7:  mov ecx, ebp
    call jj_dump
    add rbx, 16
    inc r14
    jmp 6b
8:  test r13, r13
    jz 85f
    lea ecx, [rbp-1]
    call .Ld_line
85: mov al, ']'
    cmp r12b, V_MAP
    jne 86f
    mov al, '}'
86: call jj_outb
    dec qword ptr [rip+jj_deep]
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret
.Ld_line:                           # a new line and the blanks of ecx levels, when that is asked for
    mov rax, [rip+jd_ind]
    test rax, rax
    js 3f
    push rbx
    mov ebx, ecx
    imul rbx, rax
    mov al, 10
    call jj_outb
1:  test rbx, rbx
    jle 2f
    mov al, ' '
    call jj_outb
    dec qword ptr [rip+jj_left]
    js jj_nosteps
    dec rbx
    jmp 1b
2:  pop rbx
3:  ret
jw_null:    .asciz "null"
jw_false:   .asciz "false"
jw_true:    .asciz "true"

# The r13 pairs at rbx in the order of their keys: a copy -> rbx.
jj_sorted:
    push r12
    push r14
    push r15
    mov rdi, r13
    shl rdi, 5
    call jj_alloc
    mov r14, rax
    mov rdi, rax
    mov rsi, rbx
    lea rcx, [r13*4]
    rep movsq
    mov rbx, r14
    mov r12d, 1
1:  cmp r12, r13
    jae 4f
    mov r15, r12
    shl r15, 5
    add r15, rbx
2:  cmp r15, rbx
    je 3f
    dec qword ptr [rip+jj_left]
    js jj_nosteps
    mov rdi, [r15]
    mov rsi, [r15+8]
    mov rax, [r15-32]
    mov rdx, [r15-24]
    call jj_order
    jae 3f
    mov ecx, 4
21: mov rax, [r15]
    mov rdx, [r15-32]
    mov [r15], rdx
    mov [r15-32], rax
    add r15, 8
    dec ecx
    jnz 21b
    sub r15, 64
    jmp 2b
3:  inc r12
    jmp 1b
4:  pop r15
    pop r14
    pop r12
    ret

# The text rax, rdx as a JSON string into the output.
jj_dstr:
    push rbx
    push r12
    push r13
    mov rbx, rdx                    # the first byte not yet written,
    mov r12, rdx                    # the one looked at,
    shr rax, 8
    lea r13, [rdx+rax]
    mov al, '"'
    call jj_outb
1:  cmp r12, r13
    jae 8f
    mov al, [r12]
    cmp al, 0x20
    jb 3f
    cmp al, '"'
    je 3f
    cmp al, '\\'
    je 3f
    cmp al, 0x7f
    jb 2f
    cmp qword ptr [rip+jd_asc], 0
    jne 3f
2:  inc r12
    jmp 1b
3:  mov rsi, rbx
    mov rdx, r12
    sub rdx, rbx
    call jj_out
    mov rsi, r12
    call jj_origin
    mov rsi, r12
    call jj_point
    add r12, rdx
    mov rbx, r12
    lea rsi, [rip+jd_esc]
4:  mov cl, [rsi]
    test cl, cl
    jz 5f
    add rsi, 2
    cmp cl, al
    jne 4b
    cmp eax, 0x80
    jae 5f
    sub rsp, 8
    mov byte ptr [rsp], '\\'
    mov al, [rsi-1]
    mov [rsp+1], al
    mov rsi, rsp
    mov edx, 2
    call jj_outo
    add rsp, 8
    jmp 1b
5:  cmp eax, 0x10000
    jb 6f
    push rax                        # two halves
    sub eax, 0x10000
    shr eax, 10
    add eax, 0xd800
    mov ecx, 'u'
    mov edx, 4
    call jj_hex
    pop rax
    and eax, 0x3ff
    add eax, 0xdc00
6:  mov ecx, 'u'
    mov edx, 4
    call jj_hex
    jmp 1b
8:  mov rsi, rbx
    mov rdx, r12
    sub rdx, rbx
    call jj_out
    mov al, '"'
    call jj_outb
    pop r13
    pop r12
    pop rbx
    ret
jd_esc:     .byte '"', '"', '\\', '\\', 10, 'n', 13, 'r', 9, 't', 8, 'b', 12, 'f', 0
.balign 8

# The JSON value at rsi (js_valid has passed it, so it is one and at most 64 levels deep) -> rax, rdx; rsi goes behind it.
# Its texts are the client's.  Clobbers rcx, rsi, rdi, r8, r9.
jj_json:
    call js_ws
    mov al, [rsi]
    cmp al, '"'
    je jj_jstr
    cmp al, '{'
    je .Lq_map
    cmp al, '['
    je .Lq_list
    cmp al, 't'
    je 1f
    cmp al, 'f'
    je 2f
    cmp al, 'n'
    je 3f
    jmp .Lq_num
1:  add rsi, 4
    jmp .Le_true
2:  add rsi, 5
    jmp .Le_false
3:  add rsi, 4
    mov eax, V_NONE
    xor edx, edx
    ret

.Lq_num:                            # V_INT for up to 18 digits, else the letters
    mov rdi, rsi
    xor edx, edx
    xor ecx, ecx
    cmp al, '-'
    jne 1f
    inc rsi
1:  movzx eax, byte ptr [rsi]
    sub eax, '0'
    cmp eax, 9
    ja 2f
    lea rdx, [rdx+rdx*4]
    lea rdx, [rax+rdx*2]
    inc ecx
    inc rsi
    jmp 1b
2:  add eax, '0'
    cmp al, '.'
    je 3f
    or al, 0x20
    cmp al, 'e'
    je 3f
    cmp ecx, 18
    ja 5f
    mov eax, V_INT+V_CLI
    cmp byte ptr [rdi], '-'
    jne 25f
    neg rdx
25: ret
3:  inc rsi                         # the rest of a fraction, an exponent
    mov al, [rsi]
    cmp al, '+'
    je 3b
    cmp al, '-'
    je 3b
    cmp al, '.'
    je 3b
    lea ecx, [rax-'0']
    cmp cl, 9
    jbe 3b
    or al, 0x20
    cmp al, 'e'
    jne 5f
    sub qword ptr [rip+jj_left], 512 # (an exponent is up to 400 multiplications)
    js jj_nosteps
    jmp 3b
5:  mov rcx, rsi                    # its double once and for all, and behind it the letters
    sub rcx, rdi
    cmp rcx, 100
    ja 7f
    add rcx, 256
    call jj_cost
    push rsi
    push rdi
    mov rsi, rdi
    call js_num
    pop rsi
    mov rcx, [rsp]
    sub rcx, rsi
    mov rdi, [rip+jj_tp]
    mov rax, [rip+jj_t]
    add rax, JT_TEXT-128
    cmp rdi, rax
    ja jj_full
    vmovsd [rdi], xmm0
    add rdi, 8
    mov rdx, rdi
    push rcx
    rep movsb
    mov [rip+jj_tp], rdi
    pop rcx
    mov r8, rcx
    lea rdi, [rdx+JT_SIZE]
    mov al, 1
    rep stosb
    mov rax, r8
    shl rax, 8
    or rax, V_NUM
    pop rsi
    ret
7:  FAIL digits

.Lq_list:
    push r15
    mov r15, [rip+jj_ve]
    inc rsi
1:  call js_ws
    cmp byte ptr [rsi], ']'
    je 3f
    cmp byte ptr [rsi], ','
    jne 2f
    inc rsi
2:  call jj_json
    call jj_pile
    jmp 1b
3:  inc rsi
    push rsi
    call jj_unpile
    pop rsi
    pop r15
    ret

.Lq_map:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r15, [rip+jj_ve]
    inc rsi
    xor ebx, ebx
1:  call js_ws
    cmp byte ptr [rsi], '}'
    je 5f
    cmp byte ptr [rsi], ','
    jne 2f
    inc rsi
    call js_ws
2:  call jj_jstr
    mov r12, rax
    mov r13, rdx
    call js_ws
    inc rsi                         # :
    call jj_json
    mov r14, r15                    # the key again: the later value, in the place of the first
    mov rcx, rbx
    push rsi
    push rax
    push rdx
    call jj_cost
3:  cmp r14, [rip+jj_ve]
    jbe 4f
    sub r14, 32
    cmp [r14+16], r12               # (the pile grows down: the value lies before its key)
    jne 3b
    mov rdi, r12
    mov rsi, r13
    mov rax, r12
    mov rdx, [r14+24]
    call jj_eq
    jne 3b
    pop rdx
    pop rax
    pop rsi
    mov [r14], rax
    mov [r14+8], rdx
    jmp 1b
4:  mov rax, r12
    mov rdx, r13
    call jj_pile
    pop rdx
    pop rax
    call jj_pile
    pop rsi
    add rbx, 8
    jmp 1b
5:  inc rsi
    push rsi
    call jj_unpile
    pop rsi
    shr rax, 9                      # two values are a pair
    shl rax, 8
    or rax, V_MAP
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

# The JSON string at rsi -> its text; rsi goes behind it.
jj_jstr:
    push rbx
    mov rdi, [rip+jj_tp]
    mov rbx, rdi
    mov r9, [rip+jj_t]
    add r9, JT_TEXT-16
    inc rsi
1:  cmp rdi, r9
    ja jj_full
    mov al, [rsi]
    cmp al, '"'
    je 5f
    cmp al, '\\'
    je 3f
    cmp al, 0x80
    jae 2f
    mov [rdi], al
    inc rsi
    inc rdi
    jmp 1b
2:  call jj_point                   # a character of several bytes, or one of none: U+FFFD, as everywhere (js_str)
    add rsi, rdx
    cmp edx, 1
    jne 4f
    mov eax, 0xfffd
    jmp 4f
3:  inc rsi
    call js_unesc
    cmp eax, -1
    je 1b
4:  call utf8_put
    jmp 1b
5:  inc rsi
    mov [rip+jj_tp], rdi
    mov rcx, rdi
    sub rcx, rbx
    push rcx
    lea rdi, [rbx+JT_SIZE]
    mov al, 1
    rep stosb
    pop rax
    mov rcx, rax
    call jj_cost
    shl rax, 8
    or rax, V_STR
    mov rdx, rbx
    pop rbx
    ret

# ---- the way in -------------------------------------------------------------------------------------------------------------

# The template rdi, rsi its length -> the flag C as jr_read has it.  Keeps rbx, rbp, r12 to r15.
jj_begin:
    call jr_read
    jc 9f
    mov [rip+jj_root], rax
    push rbx
    push r12
    lea rsi, [rip+jw_loop]
    mov edx, 4
    call jr_id
    mov [rip+jj_loop], rax
    lea rsi, [rip+jw_bos]
    mov edx, 9
    call jr_id
    mov [rip+jj_bos], rax
    lea rsi, [rip+jw_eos]
    mov edx, 9
    call jr_id
    mov [rip+jj_eos], rax
    lea rsi, [rip+jw_varargs]
    mov edx, 7
    call jr_find
    mov [rip+jj_rest], rax
    lea rsi, [rip+jw_kwargs]
    mov edx, 6
    call jr_find
    mov [rip+jj_rest+8], rax
    lea rbx, [rip+jj_fnames]
    xor r12d, r12d
1:  mov rsi, rbx
    xor edx, edx
2:  inc rdx
    cmp byte ptr [rsi+rdx], 0
    jne 2b
    lea rbx, [rbx+rdx+1]
    call jr_id
    lea rcx, [rip+jj_fns]
    mov [rcx+r12*8], rax
    inc r12
    cmp r12, FN_N
    jb 1b
    cmp qword ptr [rip+jj_t], 0
    jne 3f
    mov rdi, JT_SIZE*2+JV_SIZE
    call alloc
    mov [rip+jj_t], rax
    mov rcx, JT_SIZE*2
    add rax, rcx
    mov [rip+jj_v], rax
3:  pop r12
    pop rbx
    clc
9:  ret
jw_loop:    .asciz "loop"
jw_bos:     .asciz "bos_token"
jw_eos:     .asciz "eos_token"
jw_varargs: .asciz "varargs"
jw_kwargs:  .asciz "kwargs"
jj_fnames:                          # in the order of FN_*
    .asciz "range"
    .asciz "namespace"
    .asciz "raise_exception"
    .asciz "strftime_now"
    .asciz "dict"
.balign 8

# The JSON object at rdi, zero-terminated and passed by js_valid, whose members are the variables of the template -> eax = 0:
# rsi, rdx =
# the prompt, and JT_SIZE behind it its map; or 1: rsi, rdx = why there is none, and jj_at where in the template (jr_line
# makes a line
# of it), -1 = at none of its statements.  Keeps rbx, rbp, r12 to r15.
#
# The caller sets jj_now, the time for strftime_now.  What comes back lies in the areas of the walker until the next call.  The
# members `bos_token` and `eos_token` are taken for the model file's, whoever wrote them: a client's must not get in here.
jj_run:
    lea rsi, [rip+jj_vars]
# The same with the routine rsi in the place of the reader: it gets rdi, sets the variables (jj_set) and may clobber every
# register but rsp.  -> eax, rsi, rdx as there.
jj_with:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    mov [rip+jj_sp], rsp
    mov rbx, rdi
    mov rbp, rsi
    mov rax, [rip+jj_t]
    mov [rip+jj_tp], rax
    add rax, JT_TEXT
    mov [rip+jj_op], rax
    mov rax, [rip+jj_v]
    mov [rip+jj_vp], rax
    add rax, JV_SIZE
    mov [rip+jj_ve], rax
    mov qword ptr [rip+jj_left], JJ_STEPS
    xor eax, eax
    mov [rip+jj_deep], rax
    mov [rip+jj_fr], rax
    dec rax
    mov [rip+jj_at], rax
    call jj_push                    # the functions; variables of the same name stand before them
    xor r12d, r12d
1:  lea rcx, [rip+jj_fns]
    mov rdi, [rcx+r12*8]
    mov eax, V_FUNC
    mov rdx, r12
    call jj_set
    inc r12
    cmp r12, FN_N
    jb 1b
    call jj_push
    mov rdi, rbx
    call rbp
    mov rdi, [rip+jj_root]
    call jj_body
    mov rsi, [rip+jj_t]
    add rsi, JT_TEXT
    mov rdx, [rip+jj_op]
    sub rdx, rsi
    xor eax, eax
jj_leave:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

# The members of the JSON object at rdi as variables.  Clobbers r12, r13 and all caller-saved registers.
jj_vars:
    mov rsi, rdi
    call jj_json
    cmp al, V_MAP
    je 2f
    FAIL object
2:  mov r12, rdx
    mov r13, rax
    shr r13, 8
3:  test r13, r13
    jz 5f
    mov rdx, [r12]
    shr rdx, 8
    mov rsi, [r12+8]
    call jr_find
    test rax, rax
    jz 4f                           # (the template does not ask for it)
    mov rdi, rax
    mov rax, [r12+16]
    mov rdx, [r12+24]
    cmp al, V_STR
    jne 35f
    cmp rdi, [rip+jj_bos]           # the texts of these two are the model file's, not the client's
    je 32f
    cmp rdi, [rip+jj_eos]
    jne 35f
32: push rdi
    push rax
    lea rdi, [rdx+JT_SIZE]
    mov rcx, rax
    shr rcx, 8
    xor eax, eax
    rep stosb
    pop rax
    pop rdi
35: call jj_set
4:  add r12, 32
    dec r13
    jmp 3b
5:  ret

# The rdx bytes of UTF-8 at rsi as a text of the client -> rax, rdx.  Clobbers all caller-saved registers.
jj_client:
    mov rdi, [rip+jj_tp]
    mov rax, [rip+jj_t]
    add rax, JT_TEXT
    sub rax, rdi
    cmp rdx, rax
    ja jj_full
    mov rcx, rdx
    call jj_cost
    push rdi
    mov rcx, rdx
    rep movsb
    mov [rip+jj_tp], rdi
    pop rdi
    push rdi
    add rdi, JT_SIZE
    mov rcx, rdx
    mov al, 1
    rep stosb
    mov rax, rdx
    pop rdx
    shl rax, 8
    or rax, V_STR
    ret

# inferasm template <file> <requests>: the prompts that the chat template of the first file writes for the JSON objects of the
# second,
# one on a line.  For each a line "0 <bytes> <steps>", the prompt, its map (a byte 0 or 1 for each byte of the prompt) and a line
# feed; or "1 <bytes> <steps> <line>", why there is none, and a line feed; the line is 0 when the request itself is at fault.
# rbp = argv less the options, as in main.s.  Ends the program.
jj_command:
    mov rdi, [rbp+16]
    call map_file
    mov rdi, rax
    mov rsi, rdx
    call jj_begin
    jc jj_unread
    mov rdi, [rbp+24]
    call map_file
    mov rbx, rax
    mov r12, rdx
    lea rdi, [rdx+16]
    call alloc
    mov rdi, rax
    mov rsi, rbx
    mov rcx, r12
    rep movsb
    mov rbx, rax
    add r12, rax
2:  cmp rbx, r12
    jae 9f
    mov r13, rbx
3:  cmp byte ptr [r13], 10
    je 4f
    inc r13
    cmp r13, r12
    jb 3b
4:  mov byte ptr [r13], 0
    mov rsi, rbx
    call js_valid
    lea rsi, [rip+jw_bad]
    cmp eax, 1
    jne die
    mov eax, 201                    # time
    xor edi, edi
    syscall
    mov [rip+jj_now], rax
    mov rdi, rbx
    call jj_run
    mov ebp, eax
    mov r14, rsi
    mov r15, rdx
    mov rax, rbp
    call out_u64
    mov al, ' '
    call out_char
    mov rax, r15
    call out_u64
    mov al, ' '
    call out_char
    mov eax, JJ_STEPS
    sub rax, [rip+jj_left]
    call out_u64
    test ebp, ebp
    jz 45f
    mov al, ' '                     # of a refusal the line, too
    call out_char
    mov rdi, [rip+jj_at]
    xor eax, eax
    test rdi, rdi
    js 44f
    call jr_line
44: call out_u64
45: mov al, 10
    call out_char
    mov rsi, r14
    mov rdx, r15
    call out_bytes
    test ebp, ebp
    jnz 5f
    lea rsi, [r14+JT_SIZE]
    mov rdx, r15
    call out_bytes
5:  mov al, 10
    call out_char
    lea rbx, [r13+1]
    jmp 2b
9:  jmp exit_ok
# A template that jj_begin has refused: its line, and why, to stderr.  Ends the program.
jj_unread:
    call out_flush
    lea rsi, [rip+jw_line]
    call err_cstr
    mov rax, [rip+jr_el]
    lea rsi, [rip+jw_no+20]         # the number, from its end
    mov ecx, 10
1:  xor edx, edx
    div rcx
    add edx, '0'
    dec rsi
    mov [rsi], dl
    test rax, rax
    jnz 1b
    call err_cstr
    lea rsi, [rip+jw_colon]
    call err_cstr
    mov rsi, [rip+jr_em]
    call err_cstr
    lea rsi, [rip+jw_end]
    jmp die
jw_line:    .asciz "inferasm: the chat template, line "
jw_end:     .asciz "\n"
jw_bad:     .asciz "inferasm: a line of the requests is no JSON object\n"
