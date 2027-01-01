# The grammar of tool calls in JSON (D131): those of the forms 1 and 2 of zztool.s,
#   <tool_call> LF {"name": "NAME", "arguments": {...}} LF </tool_call>
# As in llama.cpp the name is one of the tools, "name" stands before "arguments", the keys of the
# arguments are the parameters of that tool, each once, the required ones are there before the
# object ends, and a value has a type its schema allows; since D162 the arguments fit the whole schema
# of the tool (sa_byte, zzzschema.s), unless that cannot be read.  (llama.cpp also holds the keys to the
# order of the list.)  Before the first call the answer is free
# text; what follows a call is the matter of tg_feed (gen.s).
#
# The reader has the state of tg_feed (TS_*, defs.inc) and three states more, JT_*.  In the object
# jc_step (gen.s) reads the JSON; what is asked here is whether the step it made may be made:
# which key begins, goes on or ends, which value begins, which object ends, and at how deep a place.
#   TS_VPOS  0: "name" comes, 1: "arguments" comes or is read, 2: it is there
#   TS_SEEN  the parameters given (bits)      TS_NL  1: the key is none of the parameters
# Llama 3's calls (form 6, zzllama.s) are the same with "parameters" for "arguments", without marks: JT_START comes
# before an answer, and TS_LN is 1 until the text can be nothing but a call, which is where the name begins.  "type":
# "function" may stand before the name (TS_VPOS 3, and then TS_NL 1).
# Mistral's (forms 7 to 9, zzmtool.s) have states of their own before and between the objects.  Nemo's calls stand in an array
# and have an "id" behind the arguments (TS_VPOS 4, and 5 when it is there); in the others the arguments are the only object.
# The calls of the forms 10 and 11 are XML with what is asked of these (zzxcall.s): states of their own from the mark to the end.
#
#   jt_begin    dh_begin        what the table of tg_build does not say, or no grammar
#   jt_tok, jt_take, jt_first   dnc_tgt, dnc_take, dnc_first     in the place of tg_*, which they
#                               go to when the calls are not JSON
#   jt_open, jt_given           dh_force: a call the prompt has opened, and what it says of it
#
# Linked in the section zcode (docs/agent-engineering.md, Code placement): nothing moves.
.include "defs.inc"

.section zcode,"ax",@progbits
.balign 32
.globl jt_zero, jt_begin, jt_tok, jt_take, jt_first, jt_open, jt_given
.globl jt_byte, jt_inner, jt_kind, jt_there, jt_left, jt_par_scan      # zzmtool.s, zzxcall.s
.weak gn_end, gn_nend                           # (a program without the model, tests/serve_stub.s, links this file too)

jt_k1:      .asciz "name\""
jt_k2:      .asciz "arguments\""
jt_k3:      .asciz "parameters\""
jt_ki:      .asciz "id\""
jt_kt:      .asciz "type\""
jt_kf:      .asciz "function\""
jt_j:       .ascii "{\"\":"
jt_kadd:    .asciz "additionalProperties"
jt_m1:      .ascii "inferasm: the tool list has a name that JSON writes with an escape, that is no UTF-8 or that is empty, "
            .ascii "or, with Mistral's templates, one with a [ or a blank at an end, or with MiMo's one with a >, or, with channels, one with a blank, a [ or a <: "
            .ascii "the calls of this answer are not held to the list\n"
.equ JT_M1, .-jt_m1
.balign 16

# Are the calls JSON?  -> CF set: yes.  Clobbers rax.
jt_json:
    mov rax, [rip+dh_form]
    cmp rax, 6
    jae 1f
    dec rax
    cmp rax, 2
    ret
1:  stc
    ret

# Behind tg_build, for a request with tools: whether a tool takes other keys than its parameters
# goes to the table, and a parameter that the list has twice is one there.  A name that JSON writes in
# another way (with a quotation mark, a backslash or a control character), or that is no UTF-8, cannot
# be compared byte by byte: then, or when a tool has an empty name or one that mt_named refuses, the calls are held to nothing, and a line
# says so, once a request.
# Clobbers all caller-saved registers.
jt_begin:
    mov qword ptr [rip+sa_on], 0
    mov qword ptr [rip+sa_tops], 0
    mov qword ptr [rip+sa_pars], 0
    cmp qword ptr [rip+tg_on], 0
    je 9f
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    mov rbx, [rip+tg_tab]
    mov r13, [rip+tg_nt]
    shl r13, 5
    add r13, rbx                    # r13 = the end of its tools
    mov r12, rbx
1:  cmp dword ptr [r12+4], 0        # (a tool without a name cannot be called)
    je 7f
    mov rax, r12
    call jt_plain
    jne 7f
    mov rax, r12
    call mt_named
    jne 7f
    call jt_once
    jne 7f
    mov qword ptr [r12+JT_ANY], 0
    add r12, 32
    cmp r12, r13
    jb 1b
    mov rax, [rip+dh_form]
    cmp rax, 10                     # (XML: sa_params, behind all of this)
    jae 31f
    cmp rax, 3
    jb 30f
    cmp rax, 6
    jb 31f
30: mov rdi, [rip+tg_nt]
    call sa_begin
31:
    xor r14d, r14d                  # the tools of the table are those of the request, in their order,
    cmp qword ptr [rip+tc_force], 2     # without those tg_build left out: what has no name, and what
    jne 3f                          # is not the function of tool_choice (r14), as it is written there
    mov rsi, [rip+body]
    lea rdi, [rip+k_tool_choice]
    call js_get
    mov rsi, rax
    lea rdi, [rip+k_function]
    call js_get
    mov rsi, rax
    lea rdi, [rip+k_name]
    call js_get
    mov r14, rax
3:  mov rsi, [rip+body]
    lea rdi, [rip+k_tools]
    call js_get
    mov rsi, rax
    call js_first
    mov r12, rax
4:  test r12, r12
    jz 8f
    cmp rbx, r13
    jae 8f
    inc qword ptr [rip+sa_at]
    mov rsi, r12
    lea rdi, [rip+k_function]
    call js_get
    mov rbp, rax
    test rax, rax
    cmovz rbp, r12
    mov rsi, rbp
    lea rdi, [rip+k_name]
    call js_get
    test rax, rax
    jz 6f
    cmp byte ptr [rax], '"'
    jne 6f
    test r14, r14
    jz 5f
    mov r15, rax
    mov rsi, rax
    call str_end
    sub rax, r15
    xor ecx, ecx
41: mov dl, [r15+rcx]
    cmp dl, [r14+rcx]
    jne 6f
    inc rcx
    cmp rcx, rax
    jb 41b
5:  call jt_more
    mov [rbx+JT_ANY], rax
    call jt_schema
    add rbx, 32
6:  mov rsi, r12
    call js_next
    mov r12, rax
    jmp 4b
7:  mov qword ptr [rip+tg_on], 0
    call rq_ent
    bts qword ptr [rax+RQ_FLAG], RQB_NOFIT
    jc 8f
    mov edi, 2
    lea rsi, [rip+jt_m1]
    mov edx, JT_M1
    mov eax, SYS_write
    syscall
8:  cmp qword ptr [rip+dh_form], 6  # Llama 3's calls have no mark: any answer may be one
    jne 81f
    cmp qword ptr [rip+tg_min], 0
    jne 81f
    mov qword ptr [rip+tg_st+TS_ST], JT_START
81: cmp qword ptr [rip+dh_form], 10
    jb 82f
    call sa_params
82: call rq_types
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
9:  ret

# Does JSON write the name of the entry rax (a tool or a parameter) as it is?  js_esc makes whatever
# it changes longer.  -> ZF set: yes.  Clobbers rax, rcx, rdx, rsi, rdi, r8.
jt_plain:
    mov esi, [rax]
    mov edx, [rax+4]
    add rsi, [rip+tg_tab]
    add rsi, TG_NOFF
    mov rdi, [rip+tmp]
    push rdx
    call js_esc
    pop rdx
    sub rdi, [rip+tmp]
    cmp rdi, rdx
    ret

# The parameters of the tool r12: their names are looked at, and those of one name become one, with
# the types of the last and required if one of them is.  -> ZF clear: a name that is not plain.
# Clobbers all caller-saved registers.
jt_once:
    push rbx
    push rbp
    push r13
    push r14
    push r15
    mov ebp, [r12+8]
    shl rbp, 4
    add rbp, [rip+tg_tab]
    add rbp, TG_POFF                # rbp = the first, rbx = the end,
    mov ebx, [r12+12]
    shl rbx, 4
    add rbx, rbp
    mov r13, rbp                    # r13 = one to be read, r14 = the place of the next that stays
    mov r14, rbp
    mov qword ptr [r12+16], 0
1:  cmp r13, rbx
    jae 7f
    mov rax, r13
    call jt_plain
    jne 9f
    mov rax, r13
    call xc_named
    jne 9f
    mov r15, rbp
2:  cmp r15, r14
    jae 4f
    mov ecx, [r13+4]
    cmp ecx, [r15+4]
    jne 3f
    test ecx, ecx
    jz 5f
    mov esi, [r13]
    mov edi, [r15]
    mov rax, [rip+tg_tab]
    lea rsi, [rax+rsi+TG_NOFF]
    lea rdi, [rax+rdi+TG_NOFF]
    repe cmpsb
    je 5f
3:  add r15, 16
    jmp 2b
4:  mov rax, [r13]                  # a new one
    mov [r14], rax
    add r14, 16
5:  mov rax, [r13+8]
    mov [r15+8], rax
    shr rax, 32
    jz 6f
    mov rax, r15                    # (a required one)
    sub rax, rbp
    shr rax, 4
    bts [r12+16], rax
6:  add r13, 16
    jmp 1b
7:  sub r14, rbp
    shr r14, 4
    mov [r12+12], r14d
    cmp eax, eax
9:  pop r15
    pop r14
    pop r13
    pop rbp
    pop rbx
    ret

# May the function rbp get other keys than the parameters it names?  -> rax = the types their values
# may have (as ty_of_schema gives them), 0: no.  As llama.cpp:
# when "additionalProperties" says so, or when there are "parameters", not {}, without it and "properties".  (In XML none, as in gen.s.)
# Clobbers all caller-saved registers and r15.
jt_more:
    cmp qword ptr [rip+dh_form], 10
    jae 8f
    mov rsi, rbp
    lea rdi, [rip+k_parameters]
    call js_get
    test rax, rax
    jz 8f
    cmp byte ptr [rax], '{'
    jne 8f
    mov r15, rax
    mov rsi, rax
    call js_obj_first
    test rax, rax
    jz 8f
    mov rsi, r15
    lea rdi, [rip+jt_kadd]
    call js_get
    test rax, rax
    jz 1f
    cmp byte ptr [rax], 'f'
    je 8f
    cmp byte ptr [rax], 't'
    je 7f
    mov rsi, rax
    cmp byte ptr [rax], '{'
    je ty_of_schema                 # (what else it may be says nothing)
1:  mov rsi, r15
    lea rdi, [rip+k_properties]
    call js_get
    test rax, rax
    jnz 8f
7:  mov eax, 0x7e
    ret
8:  xor eax, eax
    ret

# The arguments of the tool rbx of the table, the function rbp of the request, are held to its schema, unless that is
# empty: then it gets none (jt_more).  Clobbers all caller-saved registers.
jt_schema:
    mov rsi, rbp
    lea rdi, [rip+k_parameters]
    call js_get
    test rax, rax
    jz 9f
    cmp byte ptr [rax], '{'
    jne 9f
    push rax
    mov rsi, rax
    call js_obj_first
    pop rsi
    test rax, rax
    jz 9f
    mov rdi, rbx
    sub rdi, [rip+tg_tab]
    shr rdi, 5
    jmp sa_tool
9:  ret

# The reader of JSON at r8, before its first byte.  Clobbers rax, rcx, rdi.
jt_zero:
    mov rdi, r8
    xor eax, eax
    mov ecx, 7
    rep stosq
    ret

# The prompt has opened a call, behind tg_forced.  Clobbers rax.
jt_open:
    cmp qword ptr [rip+tg_on], 0
    je 9f
    mov qword ptr [rip+tg_st+TS_ST], JT_OPEN
    mov qword ptr [rip+tg_st+TS_WS], 0
    mov qword ptr [rip+tg_st+TS_LN], 0
    cmp qword ptr [rip+dh_form], 6
    jbe 9f
    push r8
    lea r8, [rip+tg_st]
    call mt_state
    pop r8
9:  ret

# And it goes on with the text from rsi to rdi.  Clobbers all caller-saved registers but rdi.
jt_given:
    cmp qword ptr [rip+tg_on], 0
    je 9f
    push rbx
    push r12
    push rdi
    mov rbx, rsi
    mov r12, rdi
    lea r8, [rip+tg_st]
1:  cmp rbx, r12
    jae 2f
    mov al, [rbx]
    call jt_byte
    inc rbx
    jmp 1b
2:  pop rdi
    pop r12
    pop rbx
9:  ret

# May token edi come next?  -> eax = 1 yes, 0 no.  Clobbers as tg_tok.
jt_tok:
    call sa_spent                   # (too much was done for this place: longer tokens are passed over)
    jnz 9f
    cmp qword ptr [rip+hy_on], 0    # (the header of a call in a channel has marks: zzzjserve.s)
    jne hy_tok
    call jt_json
    jae dh_tok
    cmp qword ptr [rip+tg_st+TS_ST], TG_AFTER
    ja 1f
    jb tg_tok                       # (outside a call, where <tool_call> may be looked at there)
    cmp qword ptr [rip+dh_form], 7  # behind Nemo's array comes no other
    jne tg_tok
    cmp edi, [rip+id_tc]
    jne tg_tok
    xor eax, eax
    ret
1:
    push rdi
    lea rsi, [rip+tg_st]
    lea rdi, [rip+tg_tmp]
    mov ecx, TS_SIZE/8
    rep movsq
    pop rdi
    lea r8, [rip+tg_tmp]
    call jt_feed
    setnc al
    movzx eax, al
    or [rip+sb_some], rax
    ret
9:  xor eax, eax
    ret

# Token edi was chosen.  Clobbers as tg_take.
jt_take:
    call jt_json
    jae sg_take
    push rdi
    call sa_fresh
    pop rdi
    lea r8, [rip+tg_st]
    cmp qword ptr [rip+hy_on], 0
    jne hy_feed

# The reader at r8 takes token edi -> carry set when it cannot come here.  Clobbers as tg_feed.
jt_feed:
    cmp edi, [rip+id_tc]
    jne 1f
    cmp qword ptr [r8+TS_ST], JT_START
    je 11f
    cmp qword ptr [r8+TS_ST], JT_OPEN
    jb 10f
    cmp qword ptr [r8+TS_LN], 1     # (what began with a brace may still be any text: here a call begins behind it)
    jne 10f
11: mov qword ptr [r8+TS_ST], TG_CONTENT
10: call tg_feed                    # (between calls only)
    jc 9f
    mov qword ptr [r8+TS_ST], JT_OPEN
    mov qword ptr [r8+TS_WS], 0
    mov qword ptr [r8+TS_LN], 0
    cmp qword ptr [rip+dh_form], 6
    jbe 12f
    call mt_state
12: clc
9:  ret
1:  cmp edi, [rip+id_etc]
    jne 2f
    cmp qword ptr [r8+TS_ST], JT_TAIL
    je 13f
    call xc_shut
    jne 8f
13: mov qword ptr [r8+TS_ST], TG_ETC
    jmp tg_feed
2:  cmp qword ptr [r8+TS_ST], JT_OPEN
    jb tg_feed
    mov eax, edi
    cmp rax, [rip+jc_end1]
    je 8f
    cmp rax, [rip+jc_end2]
    je 8f
    cmp qword ptr [rip+dh_form], 8  # two of Mistral's marks stand in a call, and are read as their letters
    jb 22f
    cmp qword ptr [rip+dh_form], 10 # and two of MiniCPM5's
    jb 20f
    call xc_mark
    je 23f
    jmp 22f
20: cmp rax, [rip+mt_marks+6*8]
    je 21f
    cmp rax, [rip+mt_marks+7*8]
    jne 22f
21: mov rcx, [r8+TS_ST]
    cmp rcx, JT_NAME
    je 23f
    cmp rcx, JT_ID
    je 23f
22: cmp rax, [rip+jc_spec]
    jae 8f
23: push rdi
    call tok_piece
    pop rdi                         # (8 asks for the token once more)
    test rdx, rdx
    jz 8f
    push r12
    mov r12, rax
    lea r9, [rax+rdx]
3:  mov al, [r12]
    call jt_byte
    jc 4f
    inc r12
    cmp r12, r9
    jb 3b
    clc
4:  pop r12
    ret
8:  cmp qword ptr [r8+TS_ST], JT_START      # a mark, or a token without a text
    je 81f
    cmp qword ptr [r8+TS_LN], 1
    je 81f
    cmp qword ptr [rip+dh_form], 6  # behind Llama 3's call the answer ends, with any token that ends one
    jne 83f
    cmp qword ptr [r8+TS_ST], JT_TAIL
    jne 83f
    lea rcx, [rip+gn_end]
    mov rax, [rip+gn_nend]
82: dec rax
    js 83f
    cmp [rcx+rax*4], edi
    jne 82b
    clc
    ret
81: mov qword ptr [r8+TS_ST], TG_CONTENT
    clc
    ret
83: stc
    ret

# The bytes that may come next, as tg_first.  Clobbers all caller-saved registers.
jt_first:
    call jt_json
    jae sg_first
    cmp qword ptr [rip+tg_st+TS_ST], JT_OPEN
    jb tg_first
    cmp qword ptr [rip+tok_fb], 0
    jne 1f
    push qword ptr [rip+tg_st+TS_ST]        # the table of the first bytes is made there
    mov qword ptr [rip+tg_st+TS_ST], TG_CONTENT
    call tg_first
    pop qword ptr [rip+tg_st+TS_ST]
1:  push rbx
    vpxor xmm0, xmm0, xmm0
    vmovdqu [rip+tg_fs], xmm0
    vmovdqu [rip+tg_fs+16], xmm0
    xor ebx, ebx
3:  lea rsi, [rip+tg_st]
    lea rdi, [rip+tg_tmp]
    mov ecx, TS_SIZE/8
    rep movsq
    lea r8, [rip+tg_tmp]
    mov al, bl
    call jt_byte
    jc 4f
    bts dword ptr [rip+tg_fs], ebx
4:  inc ebx
    cmp ebx, 256
    jb 3b
    pop rbx
    jmp sa_first

# The reader at r8, in a state JT_*, takes the byte al -> carry set when it cannot come here.  Where the
# answer may still be any text (JT_START, TS_LN 1) every byte can, and one that is not that of a call makes it text.
# Keeps r8, r9, r12, rbx.  Clobbers rax, rcx, rdx, rsi, rdi, r10, r11.
jt_byte:
    mov rcx, [r8+TS_ST]
    cmp rcx, TG_CONTENT
    je 2f
    cmp rcx, JT_START
    je 3f
    call jt_one
    jnc 9f
    cmp qword ptr [r8+TS_LN], 1
    je 1f
    stc
    ret
1:  mov qword ptr [r8+TS_ST], TG_CONTENT
2:  clc
9:  ret
3:  cmp al, ' '
    jbe 2b                          # white space before it
    cmp al, '{'
    jne 1b
    mov qword ptr [r8+TS_ST], JT_OPEN
    call jt_one
    mov qword ptr [r8+TS_LN], 1
    clc
    ret
jt_one:
    movzx r11d, al
    mov rcx, [r8+TS_ST]
    cmp rcx, HC_NEXT
    jae hy_byte
    cmp rcx, XC_WORD
    jae xc_one
    cmp rcx, JT_NAME
    jae mt_one
    cmp rcx, JT_IN
    je 5f
    cmp rcx, JT_OPEN
    jne 1f
    cmp al, '{'
    je 4f
1:  cmp al, ' '                     # around the object: white space
    je 2f
    cmp al, 10
    je 2f
    cmp al, 9
    je 2f
    cmp al, 13
    jne 3f
2:  inc qword ptr [r8+TS_WS]
    cmp qword ptr [r8+TS_WS], JC_WS
    ja 3f
    clc
    ret
3:  stc
    ret
4:  mov qword ptr [r8+TS_ST], JT_IN
    mov qword ptr [r8+TS_VPOS], 0
    mov qword ptr [r8+TS_NL], 0
    add r8, TS_JS
    call jt_zero
    sub r8, TS_JS
5:  push rbx
    push r12
    push r13
    mov rbx, [r8+TS_JS]             # before the step: the state, the depth, whether the string
    mov r12, [r8+TS_JS+16]          # is a key
    mov r13, [r8+TS_JS+32]
    add r8, TS_JS
    mov al, r11b
    call jc_step
    lea r8, [r8-TS_JS]
    jc .Lt_bad
    mov rcx, [r8+TS_JS]             # and behind it
    mov rdx, [r8+TS_JS+16]
    cmp r12, 2                      # inside the arguments of a tool whose schema is read, that says what may come
    jb 6f
    call sa_held
    jz 6f
    xor edx, edx
    mov al, r11b
    call sa_byte
    test eax, eax
    jz .Lt_bad
    cmp qword ptr [r8+TS_JS+16], 2
    jb .Lt_done
    jmp .Lt_good
6:  mov rcx, [r8+TS_JS]
    mov rdx, [r8+TS_JS+16]
    cmp rdx, r12
    jb .Lt_close
    ja .Lt_open
    cmp r12, 2                      # inside a value of the arguments: any JSON
    ja .Lt_good
    cmp rbx, JM_OBJ0
    je 1f
    cmp rbx, JM_KEY
    jne 2f
1:  cmp rcx, JM_STR
    jne .Lt_good                    # (white space)
    jmp .Lt_key
2:  cmp rbx, JM_VALUE
    jne 3f
    cmp rcx, JM_VALUE
    je .Lt_good
    cmp r12, 2
    je .Lt_type
    cmp r11b, '"'                   # the name is a string, the arguments none
    jne .Lt_bad
    cmp qword ptr [r8+TS_VPOS], 3
    je 21f
    cmp qword ptr [r8+TS_VPOS], 4
    je 22f
    cmp qword ptr [r8+TS_VPOS], 0
    jne .Lt_bad
    mov qword ptr [r8+TS_NLEN], 0
    mov qword ptr [r8+TS_LN], 0     # (from here on it is a call)
    jmp .Lt_good
21: lea rax, [rip+jt_kf]            # "type" has one value
    mov [r8+TS_LP], rax
    jmp .Lt_good
22: mov qword ptr [r8+TS_NLEN], 0   # "id" is a string
    jmp .Lt_good
3:  lea rax, [rbx-JM_STR]
    cmp rax, JM_UTF-JM_STR
    jbe .Lt_string
    cmp rcx, JM_KEY                 # a comma: when another key may come
    jne .Lt_good
    cmp r12, 2
    je 4f
    cmp qword ptr [r8+TS_VPOS], 1
    je .Lt_good
    ja 31f
    cmp qword ptr [r8+TS_NL], 0     # (behind "type")
    je .Lt_bad
    jmp .Lt_good
31: cmp qword ptr [r8+TS_VPOS], 2   # (Nemo's: "id" behind the arguments)
    jne .Lt_bad
    cmp qword ptr [rip+dh_form], 7
    jne .Lt_bad
    mov qword ptr [r8+TS_VPOS], 4
    jmp .Lt_good
4:  call jt_left
    jz .Lt_bad
.Lt_good:
    clc
    jmp 9f
.Lt_bad:
    stc
9:  pop r13
    pop r12
    pop rbx
    ret

.Lt_open:                           # an object or an array begins
    cmp r12, 1
    jb .Lt_good                     # the call
    ja 1f
    cmp qword ptr [r8+TS_VPOS], 1   # the arguments
    jne .Lt_bad
    cmp r11b, '{'
    jne .Lt_bad
    mov qword ptr [r8+TS_SEEN], 0
    call sa_held
    jz .Lt_good
    mov rdx, rcx
    mov al, r11b
    call sa_byte
    test eax, eax
    jz .Lt_bad
    jmp .Lt_good
1:  cmp r12, 2
    ja .Lt_good
.Lt_type:                           # a value of the arguments begins: its type
    call jt_kind
    test rdx, [r8+TS_MASK]
    jz .Lt_bad
    jmp .Lt_good

.Lt_close:                          # one ends
    cmp r12, 2
    ja .Lt_good
    jb 1f
    call jt_there                   # the arguments: every required one is there
    jne .Lt_bad
.Lt_done:
    mov qword ptr [r8+TS_VPOS], 2
    cmp qword ptr [rip+dh_form], 8  # there no object stands around them: the call has ended
    jb .Lt_good
    mov qword ptr [r8+TS_ST], TG_AFTER
    mov qword ptr [r8+TS_WS], 0
    jmp .Lt_good
1:  cmp qword ptr [rip+dh_form], 7  # the call
    je 2f
    cmp qword ptr [r8+TS_VPOS], 2
    jne .Lt_bad
    mov qword ptr [r8+TS_ST], JT_TAIL
    mov qword ptr [r8+TS_WS], 0
    jmp .Lt_good
2:  cmp qword ptr [r8+TS_VPOS], 5   # Nemo's has an id
    jne .Lt_bad
    mov qword ptr [r8+TS_ST], JT_NEXT
    mov qword ptr [r8+TS_WS], 0
    jmp .Lt_good

.Lt_key:                            # a key begins
    cmp r12, 2
    je 1f
    lea rax, [rip+jt_k1]
    lea rcx, [rip+jt_k2]
    lea rdx, [rip+jt_k3]
    cmp qword ptr [rip+dh_form], 6
    cmove rcx, rdx
    cmp qword ptr [r8+TS_VPOS], 0
    cmovne rax, rcx
    lea rcx, [rip+jt_ki]
    cmp qword ptr [r8+TS_VPOS], 4
    cmove rax, rcx
    mov [r8+TS_LP], rax
    jmp .Lt_good
1:  call jt_left
    jz .Lt_bad
    mov qword ptr [r8+TS_NLEN], 0
    mov qword ptr [r8+TS_NL], 0
    jmp .Lt_good

.Lt_string:                         # inside a string
    test r13, r13
    jz 5f
    cmp r12, 2
    je 1f
    mov rcx, [r8+TS_LP]             # "name" or "arguments"
11: cmp r11b, [rcx]
    jne 12f
    inc rcx
    mov [r8+TS_LP], rcx
    jmp .Lt_good
12: cmp qword ptr [rip+dh_form], 6  # Llama 3's: "type" may stand before "name"
    jne .Lt_bad
    lea rax, [rip+jt_k1]
    cmp rax, rcx
    jne .Lt_bad
    cmp qword ptr [r8+TS_NL], 0
    jne .Lt_bad
    mov qword ptr [r8+TS_NL], 1
    mov qword ptr [r8+TS_VPOS], 3
    lea rcx, [rip+jt_kt]
    jmp 11b
1:  cmp qword ptr [r8+TS_NL], 0     # a key of the arguments
    jne 3f
    cmp r11b, '"'
    jne 2f
    mov r11, -1
    call jt_par_scan
    test rax, rax
    js 3f                           # a parameter begins with it, no more
    bts [r8+TS_SEEN], rcx           # (rsi = its entry, rcx = its place)
    jc .Lt_bad                      # (a second time)
    mov eax, [rsi+8]
    mov [r8+TS_MASK], rax
    jmp .Lt_good
2:  call jt_par_scan
    test rax, rax
    js 3f
    mov [r8+TS_NBUF], rdx           # a name that goes on so
    inc qword ptr [r8+TS_NLEN]
    jmp .Lt_good
3:  call tg_tool_ent                # none of the parameters
    mov rcx, [rax+JT_ANY]
    test rcx, rcx
    jz .Lt_bad
    cmp rbx, JM_ESC                 # nor may it become one: only these two escapes give a character
    jne 4f                          # that a name of the table can have
    cmp r11b, 'u'
    je .Lt_bad
    cmp r11b, '/'
    je .Lt_bad
4:  mov qword ptr [r8+TS_NL], 1
    mov [r8+TS_MASK], rcx
    jmp .Lt_good
5:  cmp r12, 1                      # a value: the name of the tool, or one of the arguments
    jne .Lt_good
    cmp qword ptr [r8+TS_VPOS], 3
    je 7f
    cmp qword ptr [r8+TS_VPOS], 4
    je 8f
    cmp r11b, '"'
    jne 6f
    mov r11, -1
    call tg_tool_scan
    test rax, rax
    js .Lt_bad
    mov [r8+TS_TOOL], rax
    mov qword ptr [r8+TS_VPOS], 1
    jmp .Lt_good
6:  call tg_tool_scan
    test rax, rax
    js .Lt_bad
    mov [r8+TS_NBUF], rsi
    inc qword ptr [r8+TS_NLEN]
    jmp .Lt_good
7:  mov rcx, [r8+TS_LP]             # the value of "type"
    cmp r11b, [rcx]
    jne .Lt_bad
    inc rcx
    mov [r8+TS_LP], rcx
    cmp r11b, '"'
    jne .Lt_good
    mov qword ptr [r8+TS_VPOS], 0
    jmp .Lt_good
8:  cmp r11b, '"'                   # the id: nine letters or digits
    je 81f
    call mt_letter
    jc .Lt_bad
    inc qword ptr [r8+TS_NLEN]
    cmp qword ptr [r8+TS_NLEN], 9
    ja .Lt_bad
    jmp .Lt_good
81: cmp qword ptr [r8+TS_NLEN], 9
    jne .Lt_bad
    mov qword ptr [r8+TS_VPOS], 5
    jmp .Lt_good

# The type of the JSON value that begins with the byte r11 -> edx = its bit, as schema_type has them, or 0.  Clobbers rax, rcx.
jt_kind:
    xor edx, edx
    mov ecx, 2
    cmp r11b, '{'
    cmove edx, ecx
    mov ecx, 4
    cmp r11b, '['
    cmove edx, ecx
    mov ecx, 8
    cmp r11b, '-'
    cmove edx, ecx
    lea eax, [r11-'0']
    cmp eax, 9
    cmovbe edx, ecx
    mov ecx, 16
    cmp r11b, 't'
    cmove edx, ecx
    cmp r11b, 'f'
    cmove edx, ecx
    mov ecx, 32
    cmp r11b, 'n'
    cmove edx, ecx
    mov ecx, 64
    cmp r11b, '"'
    cmove edx, ecx
    ret

# Is every required parameter there?  -> ZF set: yes.  Clobbers rax, rcx, rdx.
jt_there:
    call tg_tool_ent
    mov rcx, [rax+16]
    mov rdx, [r8+TS_SEEN]
    and rdx, rcx
    cmp rdx, rcx
    ret

# The reader of JSON of the reader r8, as if it stood behind the key of an object.  Clobbers rax, rcx, rdx, rdi.
jt_inner:
    push rbx
    add r8, TS_JS
    call jt_zero
    xor ebx, ebx
1:  lea rax, [rip+jt_j]
    mov al, [rax+rbx]
    call jc_step
    inc ebx
    cmp ebx, 4
    jb 1b
    sub r8, TS_JS
    pop rbx
    ret

# May the arguments have one more key?  -> ZF set: no.  Clobbers rax, rcx, rdx.
jt_left:
    call tg_tool_ent
    cmp qword ptr [rax+JT_ANY], 0
    jne 9f
    mov ecx, [rax+12]               # (64 at most)
    mov rdx, -1
    neg ecx
    add ecx, 64
    cmp ecx, 64
    je 8f                           # it has none
    shr rdx, cl
    cmp rdx, [r8+TS_SEEN]
    ret
8:  cmp ecx, ecx
9:  ret

# The parameter of the tool of the call whose name is the name so far (r11 = -1), or goes on
# with the byte r11 -> rax = 0, rsi = its entry, rcx = its place, rdx = its name; or rax = -1.
# One that was given is passed over, but not where other keys may come: there it must not be taken
# for another one.  Clobbers rdi, r10.
jt_par_scan:
    push rbx
    push r12
    push r13
    push r14
    call tg_tool_ent
    mov r12, rax
    xor ebx, ebx
1:  cmp ebx, [r12+12]
    jae 8f
    cmp qword ptr [r12+JT_ANY], 0
    jne 2f
    bt [r8+TS_SEEN], rbx
    jc 7f
2:  mov r13d, [r12+8]
    add r13, rbx
    shl r13, 4
    add r13, [rip+tg_tab]
    add r13, TG_POFF
    mov edx, [r13+4]
    mov esi, [r13]
    add rsi, [rip+tg_tab]
    add rsi, TG_NOFF
    mov r14, rsi
    call tg_cmp
    je 9f
7:  inc ebx
    jmp 1b
8:  mov rax, -1
    jmp 91f
9:  xor eax, eax
    mov rsi, r13
    mov ecx, ebx
    mov rdx, r14
91: pop r14
    pop r13
    pop r12
    pop rbx
    ret
