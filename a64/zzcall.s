# AArch64.  Written by tools/a64/port.py from src/zzcall.s: a change belongs there, or
# in tools/a64/hand/ (docs/arm64.md).  The registers have the names of a64/defs.inc.
#
# The grammar of tool calls in JSON (D131): those of the forms 1 and 2 of zztool.s,
# <tool_call> LF {"name": "NAME", "arguments": {...}} LF </tool_call>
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
# TS_VPOS  0: "name" comes, 1: "arguments" comes or is read, 2: it is there
# TS_SEEN  the parameters given (bits)      TS_NL  1: the key is none of the parameters
# Llama 3's calls (form 6, zzllama.s) are the same with "parameters" for "arguments", without marks: JT_START comes
# before an answer, and TS_LN is 1 until the text can be nothing but a call, which is where the name begins.  "type":
# "function" may stand before the name (TS_VPOS 3, and then TS_NL 1).
# Mistral's (forms 7 to 9, zzmtool.s) have states of their own before and between the objects.  Nemo's calls stand in an array
# and have an "id" behind the arguments (TS_VPOS 4, and 5 when it is there); in the others the arguments are the only object.
# The calls of the forms 10 and 11 are XML with what is asked of these (zzxcall.s): states of their own from the mark to the end.
#
# jt_begin    dh_begin        what the table of tg_build does not say, or no grammar
# jt_tok, jt_take, jt_first   dnc_tgt, dnc_take, dnc_first     in the place of tg_*, which they
# go to when the calls are not JSON
# jt_open, jt_given           dh_force: a call the prompt has opened, and what it says of it
#
# Linked in the section zcode (docs/agent-engineering.md, Code placement): nothing moves.
.include "defs.inc"

.section zcode,"ax",@progbits
.globl jt_zero, jt_begin, jt_tok, jt_take, jt_first, jt_open, jt_given
.globl jt_byte, jt_inner, jt_kind, jt_there, jt_left, jt_par_scan // zzmtool.s, zzxcall.s
.weak gn_end, gn_nend               // (a program without the model, tests/serve_stub.s, links this file too)

jt_k1:
    .asciz "name\""
jt_k2:
    .asciz "arguments\""
jt_k3:
    .asciz "parameters\""
jt_ki:
    .asciz "id\""
jt_kt:
    .asciz "type\""
jt_kf:
    .asciz "function\""
jt_j:
    .ascii "{\"\":"
jt_kadd:
    .asciz "additionalProperties"
jt_m1:
    .ascii "inferasm: the tool list has a name that JSON writes with an escape, that is no UTF-8 or that is empty, "
    .ascii "or, with Mistral's templates, one with a [ or a blank at an end, or with MiMo's one with a >, or, with channels, one with a blank, a [ or a <: "
    .ascii "the calls of this answer are not held to the list\n"
.equ JT_M1, .-jt_m1

# Are the calls JSON?  -> CF set: yes.  Clobbers rax.
.balign 4
jt_json:
    adrp t0, dh_form
    ldr rax, [t0, :lo12:dh_form]
    cmp rax, #6
    b.hs 1f
    sub rax, rax, #1
    cmp rax, #2
    ret
1:  cmn xzr, xzr
    ret

# Behind tg_build, for a request with tools: whether a tool takes other keys than its parameters
# goes to the table, and a parameter that the list has twice is one there.  A name that JSON writes in
# another way (with a quotation mark, a backslash or a control character), or that is no UTF-8, cannot
# be compared byte by byte: then, or when a tool has an empty name or one that mt_named refuses, the calls are held to nothing, and a line
# says so, once a request.
# Clobbers all caller-saved registers.
jt_begin:
    PUSH x30
    adrp t0, sa_on
    str xzr, [t0, :lo12:sa_on]
    adrp t0, sa_tops
    str xzr, [t0, :lo12:sa_tops]
    adrp t0, sa_pars
    str xzr, [t0, :lo12:sa_pars]
    adrp t1, tg_on
    ldr t0, [t1, :lo12:tg_on]
    cbz t0, 9f
    PUSH rbx
    PUSH rbp
    PUSH r12
    PUSH r13
    PUSH r14
    PUSH r15
    adrp t0, tg_tab
    ldr rbx, [t0, :lo12:tg_tab]
    adrp t0, tg_nt
    ldr r13, [t0, :lo12:tg_nt]
    lsl r13, r13, #5
    add r13, r13, rbx               // r13 = the end of its tools
    mov r12, rbx
1:  ldr t0w, [r12, #4]              // (a tool without a name cannot be called)
    cbz t0w, 7f
    mov rax, r12
    bl jt_plain
    b.ne 7f
    mov rax, r12
    bl mt_named
    b.ne 7f
    bl jt_once
    b.ne 7f
    str xzr, [r12, #24]
    add r12, r12, #32
    cmp r12, r13
    b.lo 1b
    adrp t0, dh_form
    ldr rax, [t0, :lo12:dh_form]
    cmp rax, #10                    // (XML: sa_params, behind all of this)
    b.hs 31f
    cmp rax, #3
    b.lo 30f
    cmp rax, #6
    b.lo 31f
30: adrp t0, tg_nt
    ldr rdi, [t0, :lo12:tg_nt]
    bl sa_begin
31: mov r14d, #0                    // the tools of the table are those of the request, in their order,
    adrp t1, tc_force               // without those tg_build left out: what has no name, and what
    ldr t0, [t1, :lo12:tc_force]
    cmp t0, #2
    b.ne 3f                         // is not the function of tool_choice (r14), as it is written there
    adrp t0, body
    ldr rsi, [t0, :lo12:body]
    LA rdi, k_tool_choice
    bl js_get
    mov rsi, rax
    LA rdi, k_function
    bl js_get
    mov rsi, rax
    LA rdi, k_name
    bl js_get
    mov r14, rax
3:  adrp t0, body
    ldr rsi, [t0, :lo12:body]
    LA rdi, k_tools
    bl js_get
    mov rsi, rax
    bl js_first
    mov r12, rax
4:  cbz r12, 8f
    cmp rbx, r13
    b.hs 8f
    adrp t1, sa_at
    ldr t0, [t1, :lo12:sa_at]
    add t0, t0, #1
    adrp t2, sa_at
    str t0, [t2, :lo12:sa_at]
    mov rsi, r12
    LA rdi, k_function
    bl js_get
    mov rbp, rax
    cmp rax, #0
    csel rbp, r12, rbp, eq
    mov rsi, rbp
    LA rdi, k_name
    bl js_get
    cbz rax, 6f
    ldrb t0w, [rax]
    cmp t0w, #'"'
    b.ne 6f
    cbz r14, 5f
    mov r15, rax
    mov rsi, rax
    bl str_end
    sub rax, rax, r15
    mov ecx, #0
41: ldrb t0w, [r15, rcx]
    bfi rdx, t0, #0, #8
    uxtb t0w, edx
    ldrb t1w, [r14, rcx]
    cmp t0w, t1w
    b.ne 6f
    add rcx, rcx, #1
    cmp rcx, rax
    b.lo 41b
5:  bl jt_more
    str rax, [rbx, #24]
    bl jt_schema
    add rbx, rbx, #32
6:  mov rsi, r12
    bl js_next
    mov r12, rax
    b 4b
7:  adrp t0, tg_on
    str xzr, [t0, :lo12:tg_on]
    bl rq_ent
    ldr t0, [rax, #RQ_FLAG]
    ubfx t1, t0, #RQB_NOFIT, #1
    cmp xzr, t1
    orr t0, t0, #(1 << RQB_NOFIT)
    str t0, [rax, #RQ_FLAG]
    b.lo 8f
    mov edi, #2
    LA rsi, jt_m1
    mov edx, #JT_M1
    SYSCALL SYS_write
8:  adrp t1, dh_form                // Llama 3's calls have no mark: any answer may be one
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #6
    b.ne 81f
    adrp t1, tg_min
    ldr t0, [t1, :lo12:tg_min]
    cbnz t0, 81f
    mov t0, #14
    adrp t1, tg_st+TS_ST
    str t0, [t1, :lo12:tg_st+TS_ST]
81: adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #10
    b.lo 82f
    bl sa_params
82: bl rq_types
    POP r15
    POP r14
    POP r13
    POP r12
    POP rbp
    POP rbx
9:  POP x30
    ret

# Does JSON write the name of the entry rax (a tool or a parameter) as it is?  js_esc makes whatever
# it changes longer.  -> ZF set: yes.  Clobbers rax, rcx, rdx, rsi, rdi, r8.
jt_plain:
    PUSH x30
    ldr esi, [rax]
    ldr edx, [rax, #4]
    adrp t1, tg_tab
    ldr t0, [t1, :lo12:tg_tab]
    add rsi, rsi, t0
    add rsi, rsi, #40960
    adrp t0, tmp
    ldr rdi, [t0, :lo12:tmp]
    PUSH rdx
    bl js_esc
    POP rdx
    adrp t1, tmp
    ldr t0, [t1, :lo12:tmp]
    sub rdi, rdi, t0
    cmp rdi, rdx
    POP x30
    ret

# The parameters of the tool r12: their names are looked at, and those of one name become one, with
# the types of the last and required if one of them is.  -> ZF clear: a name that is not plain.
# Clobbers all caller-saved registers.
jt_once:
    PUSH x30
    PUSH rbx
    PUSH rbp
    PUSH r13
    PUSH r14
    PUSH r15
    ldr ebp, [r12, #8]
    lsl rbp, rbp, #4
    adrp t1, tg_tab
    ldr t0, [t1, :lo12:tg_tab]
    add rbp, rbp, t0
    add rbp, rbp, #8192             // rbp = the first, rbx = the end,
    ldr ebx, [r12, #12]
    lsl rbx, rbx, #4
    add rbx, rbx, rbp
    mov r13, rbp                    // r13 = one to be read, r14 = the place of the next that stays
    mov r14, rbp
    str xzr, [r12, #16]
1:  cmp r13, rbx
    b.hs 7f
    mov rax, r13
    bl jt_plain
    b.ne 9f
    mov rax, r13
    bl xc_named
    b.ne 9f
    mov r15, rbp
2:  cmp r15, r14
    b.hs 4f
    ldr ecx, [r13, #4]
    ldr t0w, [r15, #4]
    cmp ecx, t0w
    b.ne 3f
    cbz ecx, 5f
    ldr esi, [r13]
    ldr edi, [r15]
    adrp t0, tg_tab
    ldr rax, [t0, :lo12:tg_tab]
    add rsi, rax, rsi
    add rsi, rsi, #40960
    add rdi, rax, rdi
    add rdi, rdi, #40960
    REPE_CMPSB
    b.eq 5f
3:  add r15, r15, #16
    b 2b
4:  ldr rax, [r13]                  // a new one
    str rax, [r14]
    add r14, r14, #16
5:  ldr rax, [r13, #8]
    str rax, [r15, #8]
    lsr rax, rax, #32
    cmp rax, #0
    b.eq 6f
    mov rax, r15                    // (a required one)
    sub rax, rax, rbp
    lsr rax, rax, #4
    add t2, r12, #16
    lsr t0, rax, #6
    add t1, t2, t0, lsl #3
    ldr t3, [t1]
    mov t4, #1
    lsl t4, t4, rax
    orr t3, t3, t4
    str t3, [t1]
6:  add r13, r13, #16
    b 1b
7:  sub r14, r14, rbp
    lsr r14, r14, #4
    str r14d, [r12, #12]
    cmp eax, eax
9:  POP r15
    POP r14
    POP r13
    POP rbp
    POP rbx
    POP x30
    ret

# May the function rbp get other keys than the parameters it names?  -> rax = the types their values
# may have (as ty_of_schema gives them), 0: no.  As llama.cpp:
# when "additionalProperties" says so, or when there are "parameters", not {}, without it and "properties".  (In XML none, as in gen.s.)
# Clobbers all caller-saved registers and r15.
jt_more:
    PUSH x30
    adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #10
    b.hs 8f
    mov rsi, rbp
    LA rdi, k_parameters
    bl js_get
    cbz rax, 8f
    ldrb t0w, [rax]
    cmp t0w, #'{'
    b.ne 8f
    mov r15, rax
    mov rsi, rax
    bl js_obj_first
    cbz rax, 8f
    mov rsi, r15
    LA rdi, jt_kadd
    bl js_get
    cbz rax, 1f
    ldrb t0w, [rax]
    cmp t0w, #'f'
    b.eq 8f
    ldrb t0w, [rax]
    cmp t0w, #'t'
    b.eq 7f
    mov rsi, rax
    ldrb t0w, [rax]
    cmp t0w, #'{'
    b.ne 199f                       // (what else it may be says nothing)
    POP x30
    b ty_of_schema
199:
1:  mov rsi, r15
    LA rdi, k_properties
    bl js_get
    cbnz rax, 8f
7:  mov eax, #0x7e
    POP x30
    ret
8:  mov eax, #0
    POP x30
    ret

# The arguments of the tool rbx of the table, the function rbp of the request, are held to its schema, unless that is
# empty: then it gets none (jt_more).  Clobbers all caller-saved registers.
jt_schema:
    PUSH x30
    mov rsi, rbp
    LA rdi, k_parameters
    bl js_get
    cbz rax, 9f
    ldrb t0w, [rax]
    cmp t0w, #'{'
    b.ne 9f
    PUSH rax
    mov rsi, rax
    bl js_obj_first
    POP rsi
    cbz rax, 9f
    mov rdi, rbx
    adrp t1, tg_tab
    ldr t0, [t1, :lo12:tg_tab]
    sub rdi, rdi, t0
    lsr rdi, rdi, #5
    POP x30
    b sa_tool
9:  POP x30
    ret

# The reader of JSON at r8, before its first byte.  Clobbers rax, rcx, rdi.
jt_zero:
    mov rdi, r8
    mov eax, #0
    mov ecx, #7
    REP_STOSQ
    ret

# The prompt has opened a call, behind tg_forced.  Clobbers rax.
jt_open:
    PUSH x30
    adrp t1, tg_on
    ldr t0, [t1, :lo12:tg_on]
    cbz t0, 9f
    mov t0, #11
    adrp t1, tg_st+TS_ST
    str t0, [t1, :lo12:tg_st+TS_ST]
    adrp t0, tg_st+TS_WS
    str xzr, [t0, :lo12:tg_st+TS_WS]
    adrp t0, tg_st+TS_LN
    str xzr, [t0, :lo12:tg_st+TS_LN]
    adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #6
    b.ls 9f
    PUSH r8
    LA r8, tg_st
    bl mt_state
    POP r8
9:  POP x30
    ret

# And it goes on with the text from rsi to rdi.  Clobbers all caller-saved registers but rdi.
jt_given:
    PUSH x30
    adrp t1, tg_on
    ldr t0, [t1, :lo12:tg_on]
    cbz t0, 9f
    PUSH rbx
    PUSH r12
    PUSH rdi
    mov rbx, rsi
    mov r12, rdi
    LA r8, tg_st
1:  cmp rbx, r12
    b.hs 2f
    ldrb t0w, [rbx]
    bfi rax, t0, #0, #8
    bl jt_byte
    add rbx, rbx, #1
    b 1b
2:  POP rdi
    POP r12
    POP rbx
9:  POP x30
    ret

# May token edi come next?  -> eax = 1 yes, 0 no.  Clobbers as tg_tok.
jt_tok:
    PUSH x30
    bl sa_spent                     // (too much was done for this place: longer tokens are passed over)
    b.ne 9f
    adrp t1, hy_on                  // (the header of a call in a channel has marks: zzzjserve.s)
    ldr t0, [t1, :lo12:hy_on]
    cbz t0, 199f
    POP x30
    b hy_tok
199:
    bl jt_json
    b.lo 199f
    POP x30
    b dh_tok
199:
    adrp t1, tg_st+TS_ST
    ldr t0, [t1, :lo12:tg_st+TS_ST]
    cmp t0, #10
    b.hi 1f
    b.hs 199f                       // (outside a call, where <tool_call> may be looked at there)
    POP x30
    b tg_tok
199:
    adrp t1, dh_form                // behind Nemo's array comes no other
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #7
    b.eq 199f
    POP x30
    b tg_tok
199:
    adrp t1, id_tc
    ldr t0w, [t1, :lo12:id_tc]
    cmp edi, t0w
    b.eq 199f
    POP x30
    b tg_tok
199:
    mov eax, #0
    POP x30
    ret
1:  PUSH rdi
    LA rsi, tg_st
    LA rdi, tg_tmp
    mov ecx, #(TS_SIZE/8)
    REP_MOVSQ
    POP rdi
    LA r8, tg_tmp
    bl jt_feed
    cset eax, hs
    adrp t1, sb_some
    ldr t0, [t1, :lo12:sb_some]
    orr t0, t0, rax
    adrp t2, sb_some
    str t0, [t2, :lo12:sb_some]
    POP x30
    ret
9:  mov eax, #0
    POP x30
    ret

# Token edi was chosen.  Clobbers as tg_take.
jt_take:
    PUSH x30
    bl jt_json
    b.lo 199f
    POP x30
    b sg_take
199:
    PUSH rdi
    bl sa_fresh
    POP rdi
    LA r8, tg_st
    adrp t1, hy_on
    ldr t0, [t1, :lo12:hy_on]
    cbz t0, 199f
    POP x30
    b hy_feed
199:

# The reader at r8 takes token edi -> carry set when it cannot come here.  Clobbers as tg_feed.
    b .Ljt_feed_in
jt_feed:
    PUSH x30
.Ljt_feed_in:
    adrp t1, id_tc
    ldr t0w, [t1, :lo12:id_tc]
    cmp edi, t0w
    b.ne 1f
    ldr t0, [r8]
    cmp t0, #14
    b.eq 11f
    ldr t0, [r8]
    cmp t0, #11
    b.lo 10f
    ldr t0, [r8, #TS_LN]            // (what began with a brace may still be any text: here a call begins behind it)
    cmp t0, #1
    b.ne 10f
11: str xzr, [r8]
10: bl tg_feed                      // (between calls only)
    b.lo 9f
    mov t0, #11
    str t0, [r8]
    str xzr, [r8, #TS_WS]
    str xzr, [r8, #TS_LN]
    adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #6
    b.ls 12f
    bl mt_state
12: cmp xzr, xzr
9:  POP x30
    ret
1:  adrp t1, id_etc
    ldr t0w, [t1, :lo12:id_etc]
    cmp edi, t0w
    b.ne 2f
    ldr t0, [r8]
    cmp t0, #13
    b.eq 13f
    bl xc_shut
    b.ne 8f
13: mov t0, #9
    str t0, [r8]
    POP x30
    b tg_feed
2:  ldr t0, [r8]
    cmp t0, #11
    b.hs 199f
    POP x30
    b tg_feed
199:
    mov eax, edi
    adrp t1, jc_end1
    ldr t0, [t1, :lo12:jc_end1]
    cmp rax, t0
    b.eq 8f
    adrp t1, jc_end2
    ldr t0, [t1, :lo12:jc_end2]
    cmp rax, t0
    b.eq 8f
    adrp t1, dh_form                // two of Mistral's marks stand in a call, and are read as their letters
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #8
    b.lo 22f
    adrp t1, dh_form                // and two of MiniCPM5's
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #10
    b.lo 20f
    bl xc_mark
    b.eq 23f
    b 22f
20: adrp t1, mt_marks+6*8
    ldr t0, [t1, :lo12:mt_marks+6*8]
    cmp rax, t0
    b.eq 21f
    adrp t1, mt_marks+7*8
    ldr t0, [t1, :lo12:mt_marks+7*8]
    cmp rax, t0
    b.ne 22f
21: ldr rcx, [r8]
    cmp rcx, #15
    b.eq 23f
    cmp rcx, #17
    b.eq 23f
22: adrp t1, jc_spec
    ldr t0, [t1, :lo12:jc_spec]
    cmp rax, t0
    b.hs 8f
23: PUSH rdi
    bl tok_piece
    POP rdi                         // (8 asks for the token once more)
    cbz rdx, 8f
    PUSH r12
    mov r12, rax
    add r9, rax, rdx
3:  ldrb t0w, [r12]
    bfi rax, t0, #0, #8
    bl jt_byte
    b.lo 4f
    add r12, r12, #1
    cmp r12, r9
    b.lo 3b
    cmp xzr, xzr
4:  POP r12
    POP x30
    ret
8:  ldr t0, [r8]                    // a mark, or a token without a text
    cmp t0, #14
    b.eq 81f
    ldr t0, [r8, #TS_LN]
    cmp t0, #1
    b.eq 81f
    adrp t1, dh_form                // behind Llama 3's call the answer ends, with any token that ends one
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #6
    b.ne 83f
    ldr t0, [r8]
    cmp t0, #13
    b.ne 83f
    LA rcx, gn_end
    adrp t0, gn_nend
    ldr rax, [t0, :lo12:gn_nend]
82: subs rax, rax, #1
    b.mi 83f
    ldr t0w, [rcx, rax, lsl #2]
    cmp t0w, edi
    b.ne 82b
    cmp xzr, xzr
    POP x30
    ret
81: str xzr, [r8]
    cmp xzr, xzr
    POP x30
    ret
83: cmn xzr, xzr
    POP x30
    ret

# The bytes that may come next, as tg_first.  Clobbers all caller-saved registers.
jt_first:
    PUSH x30
    bl jt_json
    b.lo 199f
    POP x30
    b sg_first
199:
    adrp t1, tg_st+TS_ST
    ldr t0, [t1, :lo12:tg_st+TS_ST]
    cmp t0, #11
    b.hs 199f
    POP x30
    b tg_first
199:
    LA t1, tok_fb
    ldr t0, [t1]
    cbnz t0, 1f
    adrp t1, tg_st+TS_ST            // the table of the first bytes is made there
    ldr t0, [t1, :lo12:tg_st+TS_ST]
    PUSH t0
    adrp t0, tg_st+TS_ST
    str xzr, [t0, :lo12:tg_st+TS_ST]
    bl tg_first
    POP t0
    adrp t1, tg_st+TS_ST
    str t0, [t1, :lo12:tg_st+TS_ST]
1:  PUSH rbx
    movi v0.4s, #0
    LA t0, tg_fs
    str q0, [t0]
    LA t0, tg_fs+16
    str q0, [t0]
    mov ebx, #0
3:  LA rsi, tg_st
    LA rdi, tg_tmp
    mov ecx, #(TS_SIZE/8)
    REP_MOVSQ
    LA r8, tg_tmp
    bfi rax, rbx, #0, #8
    bl jt_byte
    b.lo 4f
    LA t2, tg_fs
    lsr t0, rbx, #5
    add t1, t2, t0, lsl #2
    ldr t3w, [t1]
    mov t4w, #1
    lsl t4w, t4w, ebx
    orr t3w, t3w, t4w
    str t3w, [t1]
4:  add ebx, ebx, #1
    cmp ebx, #256
    b.lo 3b
    POP rbx
    POP x30
    b sa_first

# The reader at r8, in a state JT_*, takes the byte al -> carry set when it cannot come here.  Where the
# answer may still be any text (JT_START, TS_LN 1) every byte can, and one that is not that of a call makes it text.
# Keeps r8, r9, r12, rbx.  Clobbers rax, rcx, rdx, rsi, rdi, r10, r11.
jt_byte:
    PUSH x30
    ldr rcx, [r8]
    cbz rcx, 2f
    cmp rcx, #14
    b.eq 3f
    bl jt_one
    b.hs 9f
    ldr t0, [r8, #TS_LN]
    cmp t0, #1
    b.eq 1f
    cmn xzr, xzr
    POP x30
    ret
1:  str xzr, [r8]
2:  cmp xzr, xzr
9:  POP x30
    ret
3:  uxtb t0w, eax
    cmp t0w, #' '
    b.ls 2b                         // white space before it
    uxtb t0w, eax
    cmp t0w, #'{'
    b.ne 1b
    mov t0, #11
    str t0, [r8]
    bl jt_one
    mov t0, #1
    str t0, [r8, #TS_LN]
    cmp xzr, xzr
    POP x30
    ret
jt_one:
    PUSH x30
    uxtb r11d, eax
    ldr rcx, [r8]
    cmp rcx, #28
    b.lo 199f
    POP x30
    b hy_byte
199:
    cmp rcx, #20
    b.lo 199f
    POP x30
    b xc_one
199:
    cmp rcx, #15
    b.lo 199f
    POP x30
    b mt_one
199:
    cmp rcx, #12
    b.eq 5f
    cmp rcx, #11
    b.ne 1f
    uxtb t0w, eax
    cmp t0w, #'{'
    b.eq 4f
1:  uxtb t0w, eax                   // around the object: white space
    cmp t0w, #' '
    b.eq 2f
    uxtb t0w, eax
    cmp t0w, #10
    b.eq 2f
    uxtb t0w, eax
    cmp t0w, #9
    b.eq 2f
    uxtb t0w, eax
    cmp t0w, #13
    b.ne 3f
2:  ldr t0, [r8, #TS_WS]
    add t0, t0, #1
    str t0, [r8, #TS_WS]
    ldr t0, [r8, #TS_WS]
    cmp t0, #32
    b.hi 3f
    cmp xzr, xzr
    POP x30
    ret
3:  cmn xzr, xzr
    POP x30
    ret
4:  mov t0, #12
    str t0, [r8]
    str xzr, [r8, #TS_VPOS]
    str xzr, [r8, #TS_NL]
    add r8, r8, #TS_JS
    bl jt_zero
    sub r8, r8, #TS_JS
5:  PUSH rbx
    PUSH r12
    PUSH r13
    ldr rbx, [r8, #TS_JS]           // before the step: the state, the depth, whether the string
    ldr r12, [r8, #(TS_JS+16)]      // is a key
    ldr r13, [r8, #(TS_JS+32)]
    add r8, r8, #TS_JS
    bfi rax, r11, #0, #8
    bl jc_step
    sub r8, r8, #88
    b.lo .Lt_bad
    ldr rcx, [r8, #TS_JS]           // and behind it
    ldr rdx, [r8, #(TS_JS+16)]
    cmp r12, #2                     // inside the arguments of a tool whose schema is read, that says what may come
    b.lo 6f
    bl sa_held
    b.eq 6f
    mov edx, #0
    bfi rax, r11, #0, #8
    bl sa_byte
    cbz eax, .Lt_bad
    ldr t0, [r8, #(TS_JS+16)]
    cmp t0, #2
    b.lo .Lt_done
    b .Lt_good
6:  ldr rcx, [r8, #TS_JS]
    ldr rdx, [r8, #(TS_JS+16)]
    cmp rdx, r12
    b.lo .Lt_close
    b.hi .Lt_open
    cmp r12, #2                     // inside a value of the arguments: any JSON
    b.hi .Lt_good
    cmp rbx, #3
    b.eq 1f
    cmp rbx, #4
    b.ne 2f
1:  cmp rcx, #7
    b.ne .Lt_good                   // (white space)
    b .Lt_key
2:  cmp rbx, #1
    b.ne 3f
    cmp rcx, #1
    b.eq .Lt_good
    cmp r12, #2
    b.eq .Lt_type
    uxtb t0w, r11d                  // the name is a string, the arguments none
    cmp t0w, #'"'
    b.ne .Lt_bad
    ldr t0, [r8, #TS_VPOS]
    cmp t0, #3
    b.eq 21f
    ldr t0, [r8, #TS_VPOS]
    cmp t0, #4
    b.eq 22f
    ldr t0, [r8, #TS_VPOS]
    cbnz t0, .Lt_bad
    str xzr, [r8, #TS_NLEN]
    str xzr, [r8, #TS_LN]           // (from here on it is a call)
    b .Lt_good
21: LA rax, jt_kf                   // "type" has one value
    str rax, [r8, #TS_LP]
    b .Lt_good
22: str xzr, [r8, #TS_NLEN]         // "id" is a string
    b .Lt_good
3:  sub rax, rbx, #7
    cmp rax, #3
    b.ls .Lt_string
    cmp rcx, #4                     // a comma: when another key may come
    b.ne .Lt_good
    cmp r12, #2
    b.eq 4f
    ldr t0, [r8, #TS_VPOS]
    cmp t0, #1
    b.eq .Lt_good
    b.hi 31f
    ldr t0, [r8, #TS_NL]            // (behind "type")
    cbz t0, .Lt_bad
    b .Lt_good
31: ldr t0, [r8, #TS_VPOS]          // (Nemo's: "id" behind the arguments)
    cmp t0, #2
    b.ne .Lt_bad
    adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #7
    b.ne .Lt_bad
    mov t0, #4
    str t0, [r8, #TS_VPOS]
    b .Lt_good
4:  bl jt_left
    b.eq .Lt_bad
.Lt_good:
    cmp xzr, xzr
    b 9f
.Lt_bad:
    cmn xzr, xzr
9:  POP r13
    POP r12
    POP rbx
    POP x30
    ret

.Lt_open:
                                    // an object or an array begins
    cmp r12, #1
    b.lo .Lt_good                   // the call
    b.hi 1f
    ldr t0, [r8, #TS_VPOS]          // the arguments
    cmp t0, #1
    b.ne .Lt_bad
    uxtb t0w, r11d
    cmp t0w, #'{'
    b.ne .Lt_bad
    str xzr, [r8, #TS_SEEN]
    bl sa_held
    b.eq .Lt_good
    mov rdx, rcx
    bfi rax, r11, #0, #8
    bl sa_byte
    cbz eax, .Lt_bad
    b .Lt_good
1:  cmp r12, #2
    b.hi .Lt_good
.Lt_type:
                                    // a value of the arguments begins: its type
    bl jt_kind
    ldr t0, [r8, #TS_MASK]
    tst rdx, t0
    b.eq .Lt_bad
    b .Lt_good

.Lt_close:
                                    // one ends
    cmp r12, #2
    b.hi .Lt_good
    b.lo 1f
    bl jt_there                     // the arguments: every required one is there
    b.ne .Lt_bad
.Lt_done:
    mov t0, #2
    str t0, [r8, #TS_VPOS]
    adrp t1, dh_form                // there no object stands around them: the call has ended
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #8
    b.lo .Lt_good
    mov t0, #10
    str t0, [r8]
    str xzr, [r8, #TS_WS]
    b .Lt_good
1:  adrp t1, dh_form                // the call
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #7
    b.eq 2f
    ldr t0, [r8, #TS_VPOS]
    cmp t0, #2
    b.ne .Lt_bad
    mov t0, #13
    str t0, [r8]
    str xzr, [r8, #TS_WS]
    b .Lt_good
2:  ldr t0, [r8, #TS_VPOS]          // Nemo's has an id
    cmp t0, #5
    b.ne .Lt_bad
    mov t0, #19
    str t0, [r8]
    str xzr, [r8, #TS_WS]
    b .Lt_good

.Lt_key:
                                    // a key begins
    cmp r12, #2
    b.eq 1f
    LA rax, jt_k1
    LA rcx, jt_k2
    LA rdx, jt_k3
    adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #6
    csel rcx, rdx, rcx, eq
    ldr t0, [r8, #TS_VPOS]
    cmp t0, #0
    csel rax, rcx, rax, ne
    LA rcx, jt_ki
    ldr t0, [r8, #TS_VPOS]
    cmp t0, #4
    csel rax, rcx, rax, eq
    str rax, [r8, #TS_LP]
    b .Lt_good
1:  bl jt_left
    b.eq .Lt_bad
    str xzr, [r8, #TS_NLEN]
    str xzr, [r8, #TS_NL]
    b .Lt_good

.Lt_string:
                                    // inside a string
    cbz r13, 5f
    cmp r12, #2
    b.eq 1f
    ldr rcx, [r8, #TS_LP]           // "name" or "arguments"
11: uxtb t0w, r11d
    ldrb t1w, [rcx]
    cmp t0w, t1w
    b.ne 12f
    add rcx, rcx, #1
    str rcx, [r8, #TS_LP]
    b .Lt_good
12: adrp t1, dh_form                // Llama 3's: "type" may stand before "name"
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #6
    b.ne .Lt_bad
    LA rax, jt_k1
    cmp rax, rcx
    b.ne .Lt_bad
    ldr t0, [r8, #TS_NL]
    cbnz t0, .Lt_bad
    mov t0, #1
    str t0, [r8, #TS_NL]
    mov t0, #3
    str t0, [r8, #TS_VPOS]
    LA rcx, jt_kt
    b 11b
1:  ldr t0, [r8, #TS_NL]            // a key of the arguments
    cbnz t0, 3f
    uxtb t0w, r11d
    cmp t0w, #'"'
    b.ne 2f
    mov r11, #-1
    bl jt_par_scan
    tbnz rax, #63, 3f               // a parameter begins with it, no more
    add t2, r8, #TS_SEEN            // (rsi = its entry, rcx = its place)
    lsr t0, rcx, #6
    add t1, t2, t0, lsl #3
    ldr t3, [t1]
    lsr t4, t3, rcx
    and t4, t4, #1
    cmp xzr, t4
    mov t5, #1
    lsl t5, t5, rcx
    orr t3, t3, t5
    str t3, [t1]
    b.lo .Lt_bad                    // (a second time)
    ldr eax, [rsi, #8]
    str rax, [r8, #TS_MASK]
    b .Lt_good
2:  bl jt_par_scan
    tbnz rax, #63, 3f
    str rdx, [r8, #TS_NBUF]         // a name that goes on so
    ldr t0, [r8, #TS_NLEN]
    add t0, t0, #1
    str t0, [r8, #TS_NLEN]
    b .Lt_good
3:  bl tg_tool_ent                  // none of the parameters
    ldr rcx, [rax, #24]
    cbz rcx, .Lt_bad
    cmp rbx, #8                     // nor may it become one: only these two escapes give a character
    b.ne 4f                         // that a name of the table can have
    uxtb t0w, r11d
    cmp t0w, #'u'
    b.eq .Lt_bad
    uxtb t0w, r11d
    cmp t0w, #'/'
    b.eq .Lt_bad
4:  mov t0, #1
    str t0, [r8, #TS_NL]
    str rcx, [r8, #TS_MASK]
    b .Lt_good
5:  cmp r12, #1                     // a value: the name of the tool, or one of the arguments
    b.ne .Lt_good
    ldr t0, [r8, #TS_VPOS]
    cmp t0, #3
    b.eq 7f
    ldr t0, [r8, #TS_VPOS]
    cmp t0, #4
    b.eq 8f
    uxtb t0w, r11d
    cmp t0w, #'"'
    b.ne 6f
    mov r11, #-1
    bl tg_tool_scan
    tbnz rax, #63, .Lt_bad
    str rax, [r8, #TS_TOOL]
    mov t0, #1
    str t0, [r8, #TS_VPOS]
    b .Lt_good
6:  bl tg_tool_scan
    tbnz rax, #63, .Lt_bad
    str rsi, [r8, #TS_NBUF]
    ldr t0, [r8, #TS_NLEN]
    add t0, t0, #1
    str t0, [r8, #TS_NLEN]
    b .Lt_good
7:  ldr rcx, [r8, #TS_LP]           // the value of "type"
    uxtb t0w, r11d
    ldrb t1w, [rcx]
    cmp t0w, t1w
    b.ne .Lt_bad
    add rcx, rcx, #1
    str rcx, [r8, #TS_LP]
    uxtb t0w, r11d
    cmp t0w, #'"'
    b.ne .Lt_good
    str xzr, [r8, #TS_VPOS]
    b .Lt_good
8:  uxtb t0w, r11d                  // the id: nine letters or digits
    cmp t0w, #'"'
    b.eq 81f
    bl mt_letter
    b.lo .Lt_bad
    ldr t0, [r8, #TS_NLEN]
    add t0, t0, #1
    str t0, [r8, #TS_NLEN]
    ldr t0, [r8, #TS_NLEN]
    cmp t0, #9
    b.hi .Lt_bad
    b .Lt_good
81: ldr t0, [r8, #TS_NLEN]
    cmp t0, #9
    b.ne .Lt_bad
    mov t0, #5
    str t0, [r8, #TS_VPOS]
    b .Lt_good

# The type of the JSON value that begins with the byte r11 -> edx = its bit, as schema_type has them, or 0.  Clobbers rax, rcx.
jt_kind:
    mov edx, #0
    mov ecx, #2
    uxtb t0w, r11d
    cmp t0w, #'{'
    csel edx, ecx, edx, eq
    mov ecx, #4
    uxtb t0w, r11d
    cmp t0w, #'['
    csel edx, ecx, edx, eq
    mov ecx, #8
    uxtb t0w, r11d
    cmp t0w, #'-'
    csel edx, ecx, edx, eq
    sub eax, r11d, #48
    cmp eax, #9
    csel edx, ecx, edx, ls
    mov ecx, #16
    uxtb t0w, r11d
    cmp t0w, #'t'
    csel edx, ecx, edx, eq
    uxtb t0w, r11d
    cmp t0w, #'f'
    csel edx, ecx, edx, eq
    mov ecx, #32
    uxtb t0w, r11d
    cmp t0w, #'n'
    csel edx, ecx, edx, eq
    mov ecx, #64
    uxtb t0w, r11d
    cmp t0w, #'"'
    csel edx, ecx, edx, eq
    ret

# Is every required parameter there?  -> ZF set: yes.  Clobbers rax, rcx, rdx.
jt_there:
    PUSH x30
    bl tg_tool_ent
    ldr rcx, [rax, #16]
    ldr rdx, [r8, #TS_SEEN]
    and rdx, rdx, rcx
    cmp rdx, rcx
    POP x30
    ret

# The reader of JSON of the reader r8, as if it stood behind the key of an object.  Clobbers rax, rcx, rdx, rdi.
jt_inner:
    PUSH x30
    PUSH rbx
    add r8, r8, #TS_JS
    bl jt_zero
    mov ebx, #0
1:  LA rax, jt_j
    ldrb t0w, [rax, rbx]
    bfi rax, t0, #0, #8
    bl jc_step
    add ebx, ebx, #1
    cmp ebx, #4
    b.lo 1b
    sub r8, r8, #TS_JS
    POP rbx
    POP x30
    ret

# May the arguments have one more key?  -> ZF set: no.  Clobbers rax, rcx, rdx.
jt_left:
    PUSH x30
    bl tg_tool_ent
    ldr t0, [rax, #24]
    cmp t0, #0
    b.ne 9f
    ldr ecx, [rax, #12]             // (64 at most)
    mov rdx, #-1
    neg ecx, ecx
    add ecx, ecx, #64
    cmp ecx, #64
    b.eq 8f                         // it has none
    lsr rdx, rdx, rcx
    ldr t0, [r8, #TS_SEEN]
    cmp rdx, t0
    POP x30
    ret
8:  cmp ecx, ecx
9:  POP x30
    ret

# The parameter of the tool of the call whose name is the name so far (r11 = -1), or goes on
# with the byte r11 -> rax = 0, rsi = its entry, rcx = its place, rdx = its name; or rax = -1.
# One that was given is passed over, but not where other keys may come: there it must not be taken
# for another one.  Clobbers rdi, r10.
jt_par_scan:
    PUSH x30
    PUSH rbx
    PUSH r12
    PUSH r13
    PUSH r14
    bl tg_tool_ent
    mov r12, rax
    mov ebx, #0
1:  ldr t0w, [r12, #12]
    cmp ebx, t0w
    b.hs 8f
    ldr t0, [r12, #24]
    cbnz t0, 2f
    add t2, r8, #TS_SEEN
    lsr t0, rbx, #6
    add t1, t2, t0, lsl #3
    ldr t3, [t1]
    lsr t4, t3, rbx
    tbnz t4, #0, 7f
2:  ldr r13d, [r12, #8]
    add r13, r13, rbx
    lsl r13, r13, #4
    adrp t1, tg_tab
    ldr t0, [t1, :lo12:tg_tab]
    add r13, r13, t0
    add r13, r13, #8192
    ldr edx, [r13, #4]
    ldr esi, [r13]
    adrp t1, tg_tab
    ldr t0, [t1, :lo12:tg_tab]
    add rsi, rsi, t0
    add rsi, rsi, #40960
    mov r14, rsi
    bl tg_cmp
    b.eq 9f
7:  add ebx, ebx, #1
    b 1b
8:  mov rax, #-1
    b 91f
9:  mov eax, #0
    mov rsi, r13
    mov ecx, ebx
    mov rdx, r14
91: POP r14
    POP r13
    POP r12
    POP rbx
    POP x30
    ret
