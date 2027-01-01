# AArch64.  Written by tools/a64/port.py from src/zzzjserve.s: a change belongs there, or
# in tools/a64/hand/ (docs/arm64.md).  The registers have the names of a64/defs.inc.
#
# Chat templates that no table of the server knows (D154), a form of zzchat.s (DT_JINJA): the interpreter of zzzjwalk.s writes
# the prompt.
#
# jv_known    pl_known        the template is read; a start that fails names its line
# jv_tokens   dc_sysmarks     what the server has to know of it, asked with small conversations: what ends an answer, whether it
# takes system texts and where, whether enable_thinking says anything to it
# jv_prompt   dnc_prompt      the prompt of a conversation,
# jv_decide   dnc_prompt      and that of a decision
#
# What the template gets is not the request but what is made of it here (jv_vars): each message with a role of the closed list,
# the template's own word, its text, the reasoning and the calls of an answer, and whose result it is; tools, add_generation_prompt, bos_token, eos_token,
# enable_thinking and thinking, which chat_template_kwargs can set as well; reasoning_effort in a word that the template has; and
# what else chat_template_kwargs has and the template asks for.  So nothing that a client sends counts as the template's.
#
# In the prompt a mark is a token where all of its bytes are the template's (jv_marks); what a client wrote stays text.
#
# The areas of the walker are one for all requests: from jj_with to the end of jv_marks nothing here gives way.
#
# Linked in the section zcode (docs/agent-engineering.md, Code placement): nothing moves.
#
# In this file r15 = the end of the prompt that is being written: it moves on with that, and the
# comments do not say it again.
.include "defs.inc"
.equ DN_NUMBERS, 1
.include "dense.inc"
.include "zzzjinja.inc"

.equ DT_JINJA, 8                    // (as in zzchat.s)
.equ DC_MARK, 64                    // (as in zzchat.s)
.equ JV_MOST, 4 << 20               // bytes of a prompt; pbuf holds five times as many (PB_SIZE, chat.s)
.equ JV_WORDS, 300                  // bytes of a refusal that are told
.equ JV_LATE, 1                     // jv_way: the template drops or refuses a system text behind a message of another role,
.equ JV_SECOND, 2                   // or a second one at the begin: such a conversation has them as one, in front
.equ JV_USER, 4                     // or it knows none: they go to the first question
# The marks of an answer with channels, by their place in hy_marks and hy_ids,
.equ HY_START, 0
.equ HY_CHANNEL, 1
.equ HY_MESSAGE, 2
.equ HY_END, 3
.equ HY_RETURN, 4
.equ HY_CALL, 5
.equ HY_CONS, 6
.equ HY_N, 7
# and where one is: at its very begin, in front of a text, in the reasoning, in the answer proper, in a text that others follow, in one
# that is left out, in the arguments of a call.
.equ HY_FIRST, 0
.equ HY_HEADER, 1
.equ HY_ANALYSIS, 2
.equ HY_FINAL, 3
.equ HY_COMMENT, 4
.equ HY_LOST, 5
.equ HY_ARGS, 6
.equ HY_HEAD, 1024                  // (names of the grammar have 511 bytes at most)
.equ HY_PRE, 64
.equ HY_POST, 128
.equ HY_BLANK, 1                    // hy_due: a blank at the begin of the text is not of it,
.equ HY_LINE, 2                     // an empty line goes in front of it
.equ DN_NONE, -2                    // (as in zzchat.s)

.section zvars,"aw",@nobits
.balign 8
jv_way:
    .skip 8
jv_one:
    .skip 8                         // not 0: the system texts of this conversation as one, by the bits of jv_way
jv_thinks:
    .skip 8                         // not 0: the template asks for "thinking"
hy_on:
    .skip 8                         // the answers have channels (hy_take)
hy_st:
    .skip 8                         // where the answer is, HY_*
hy_n:
    .skip 8                         // bytes of hy_head
hy_due:
    .skip 8                         // what is to be done with the first text of a part, HY_BLANK and HY_LINE
hy_gap:
    .skip 8                         // 1: "<|channel|>" was read, 2: and a blank stood behind it, so one behind "<|message|>" is not of the text either
hy_nn:
    .skip 8                         // bytes of hy_name, 0: the header names no tool
hy_single:
    .skip 8                         // not 0: the template writes one call of an answer
hy_head:
    .skip HY_HEAD                   // a header, or its part behind "<|channel|>"
hy_name:
    .skip HY_HEAD                   // the tool that it is for
hy_pre:
    .skip HY_PRE                    // what the template writes in front of a call: up to "to=functions",
hy_post:
    .skip HY_POST                   // and between the name and the arguments
hy_form:
    .skip HY_PRE+HY_POST+64         // the whole call, as an entry of jv_forms
hy_ids:
    .skip HY_N*4                    // the marks, in the order of hy_marks, -1 = none
.balign 8
jv_unasked:
    .skip 8                         // not 0: th_eff says that this model may reason, but the client has not asked for it
jv_tpl:
    .skip 16                        // the template: address and length
jv_what:
    .skip 8                         // 0: the conversation, 1: with an answer and a question behind it, 2: a decision
jv_ask:
    .skip 16                        // what is asked in a decision, and about which text: address and length
jv_about:
    .skip 16
jv_doc:
    .skip 8                         // the request that is made into variables
jv_msgs:
    .skip 8                         // its list
jv_n:
    .skip 8                         // and how many are in it
jv_sys:
    .skip 16                        // the system texts as one
jv_bos:
    .skip 16                        // the texts of the two tokens, as values
jv_eos:
    .skip 16
jv_buf:
    .skip 8                         // another prompt to compare with: JV_MOST bytes,
jv_bufn:
    .skip 8                         // and how many it has
jv_split:
    .skip 8                         // jv_marks: where in the output pl_end is
jv_lens:
    .skip 8                         // a bit for each length that a mark has,
jv_begins:
    .skip 32                        // and one for each byte that a mark begins with
jv_astext:
    .skip 8                         // not 0: the template takes the arguments of a call as a text
jv_nine:
    .skip 8                         // not 0: it refuses an id of a call that has more than nine characters
jv_msg:
    .skip JV_WORDS*2+8              // a refusal, as it stands in a JSON text

.section zcode,"ax",@progbits
.globl jv_known, jv_tokens, jv_prompt, jv_decide, jv_thinks, jv_unasked, hy_on, hy_st, hy_n, hy_take, hy_rest
.globl hy_tok, hy_feed, hy_byte, hy_forced, hy_start, hy_broken, hy_single // zzcall.s, zzmtool.s, zztool.s
.weak dn_tokid, dm_kbos, dm_keos, gn_end, gn_nend, find_kv, tok_find, tok_n, tok_piece // (as in zzchat.s)

hy_marks:
    .asciz "<|start|>"
    .asciz "<|channel|>"
    .asciz "<|message|>"
    .asciz "<|end|>"
    .asciz "<|return|>"
    .asciz "<|call|>"
    .asciz "<|constrain|>"
hy_text:
    .ascii "<|channel|>final<|message|>"
.equ HY_TEXT, .-hy_text
hy_to:
    .asciz "to="
hy_final:
    .asciz "final"
hy_role:
    .asciz "assistant"
hy_fn:
    .ascii "functions"
hy_dot:
    .asciz "."
hy_ofn:
    .asciz "to=functions."
hy_kname:
    .asciz "to=functions.kqname"
hy_kcall:
    .asciz "{\"kqkey\": \"kqvalue\"}<|call|>"
hy_kmess:
    .ascii "<|message|>"
.equ HY_KMESS, .-hy_kmess
    .byte 0
hy_comm:
    .asciz "ommentary"
hy_anal:
    .asciz "nalysis"
hy_p7:
    .ascii "{\"messages\":[{\"role\":\"user\",\"content\":\"kqquestion\"},{\"role\":\"assistant\",\"content\":\"\",\"tool_calls\":["
    .ascii "{\"id\":\"kq1234567\",\"type\":\"function\",\"function\":{\"name\":\"kqname\",\"arguments\":{}}},"
    .asciz "{\"id\":\"kq1234568\",\"type\":\"function\",\"function\":{\"name\":\"kqother\",\"arguments\":{}}}]}]}"
hy_wother:
    .asciz "kqother"
hy_analysis:
    .ascii "analysis"
jv_ktpl:
    .asciz "tokenizer.chat_template"
jv_messages:
    .asciz "messages"
jv_content:
    .asciz "content"
jv_reason:
    .asciz "reasoning_content"
jv_effort:
    .asciz "reasoning_effort"
jv_nested:
    .asciz "effort"
jv_reasons:
    .asciz "reasoning"
jv_low:
    .asciz "low"
jv_high:
    .asciz "high"
jv_xhigh:
    .asciz "xhigh"
jv_kwargs:
    .asciz "chat_template_kwargs"
jv_type:
    .asciz "type"
jv_text:
    .asciz "text"
jv_blank:
    .asciz "\n\n"
jv_kcallid:
    .asciz "tool_call_id"
jv_kid:
    .asciz "id"
jv_nothing:
    .asciz "{}"
jv_role:
    .ascii "role"
jv_system:
    .ascii "system"
jv_user:
    .ascii "user"
jv_asst:
    .ascii "assistant"
jv_a:
    .ascii "a"
jv_b:
    .ascii "b"
jv_tools:
    .ascii "tools"
jv_begin:
    .ascii "add_generation_prompt"
jv_nbos:
    .ascii "bos_token"
jv_neos:
    .ascii "eos_token"
jv_think:
    .ascii "enable_thinking"
jv_nthink:
    .ascii "thinking"
jv_ncalls:
    .ascii "tool_calls"
jv_nid:
    .ascii "id"
jv_nfn:
    .ascii "function"
jv_nname:
    .ascii "name"
jv_nargs:
    .ascii "arguments"
jv_ntool:
    .ascii "tool"
    .skip 8                         // (jj_point looks three bytes ahead)
jv_wsys:
    .asciz "kqsystem"               // words that no template has
jv_wlate:
    .asciz "kqlater"
jv_gans:
    .byte ' '
jv_wans:
    .asciz "kqanswer"
jv_p1:
    .asciz "{\"messages\":[{\"role\":\"system\",\"content\":\"kqsystem\"},{\"role\":\"user\",\"content\":\"kqquestion\"}]}"
jv_p2:
    .asciz "{\"messages\":[{\"role\":\"system\",\"content\":\"kqsystem\"},{\"role\":\"user\",\"content\":\"kqquestion\"},{\"role\":\"assistant\",\"content\":\"kqanswer\"},{\"role\":\"system\",\"content\":\"kqlater\"},{\"role\":\"user\",\"content\":\"kqquestion\"}]}"
jv_p3:
    .asciz "{\"messages\":[{\"role\":\"system\",\"content\":\"kqsystem\"},{\"role\":\"system\",\"content\":\"kqlater\"},{\"role\":\"user\",\"content\":\"kqquestion\"}]}"
jv_p4:
    .asciz "{\"messages\":[{\"role\":\"user\",\"content\":\"kqquestion\"},{\"role\":\"assistant\",\"content\":\"kqanswer\"},{\"role\":\"user\",\"content\":\"kqquestion\"}]}"
jv_p6:
    .ascii "{\"tools\":[{\"type\":\"function\",\"function\":{\"name\":\"kqname\",\"description\":\"kqoffered\",\"parameters\":{\"type\":\"object\","
    .ascii "\"properties\":{\"kqkey\":{\"type\":\"string\",\"description\":\"kqkeys\"}},\"required\":[\"kqkey\"]}}}],\"messages\":["
jv_p6s:
    .ascii "{\"role\":\"system\",\"content\":\"kqsystem\"}," // (blanks in its place: without one)
.equ JV_P6S, .-jv_p6s
    .ascii "{\"role\":\"user\",\"content\":\"kqquestion\"},{\"role\":\"assistant\","
jv_p6c:
    .ascii "\"content\":\"\",\"tool_calls\":[{\"id\":"
jv_p6i:
    .ascii "\"kq1234567\"   ,\"type\":\"function\","
    .ascii "\"function\":{\"name\":\"kqname\",\"arguments\":{\"kqkey\": \"kqvalue\"}}}]},{\"role\":\"tool\",\"tool_call_id\":"
jv_p6j:
    .ascii "\"kq1234567\"   ,\"name\":\"kqname\","
    .ascii "\"content\":\"kqgave\""
.equ JV_P6C, .-jv_p6c
    .asciz "},{\"role\":\"user\",\"content\":\"kqquestion\"}]}"
.equ JV_P6, .-jv_p6
jv_told:
    .ascii "\"content\":\"kqanswer\"" // (in the place of the call and what it gave)
.equ JV_TOLD, .-jv_told
jv_longer:
    .ascii "\"kq1234567890\""
.equ JV_LONGER, .-jv_longer
jv_woffer:
    .asciz "kqoffered"
# The calls that the answer side of the server knows, as a template writes them: dh_form and mt_kind as characters from '0' on (behind
# '9' comes ':'), the text.  With dh_form 1 mt_kind says that no line feed stands behind the mark (dh_force), with 3 that a value
# that is a text has quotation marks (dh_type).
jv_forms:
    .asciz "10<tool_call>\n{\"name\": \"kqname\", \"arguments\": {\"kqkey\": \"kqvalue\"}}\n</tool_call>"
    .asciz "11<tool_call>{\"name\": \"kqname\", \"arguments\": {\"kqkey\": \"kqvalue\"}}</tool_call>"
    .asciz "30<tool_call>\n<function=kqname>\n<parameter=kqkey>\nkqvalue\n</parameter>\n</function>\n</tool_call>"
    .asciz "31<tool_call>\n<function=kqname>\n<parameter=kqkey>\n\"kqvalue\"\n</parameter>\n</function>\n</tool_call>"
    .asciz "90[TOOL_CALLS]kqname[ARGS]{\"kqkey\": \"kqvalue\"}"
    .asciz "83[TOOL_CALLS]kqname[CALL_ID]kq1234567[ARGS]{\"kqkey\": \"kqvalue\"}"
    .asciz "76[TOOL_CALLS][{\"name\": \"kqname\", \"arguments\": {\"kqkey\": \"kqvalue\"}, \"id\": \"kq1234567\"}]"
    .asciz "78[TOOL_CALLS] [{\"name\": \"kqname\", \"arguments\": {\"kqkey\": \"kqvalue\"}, \"id\": \"kq1234567\"}]"
    .asciz ":0<tool_call><function=kqname><parameter=kqkey>kqvalue</parameter></function></tool_call>"
    .asciz ";0<function name=\"kqname\"><param name=\"kqkey\">kqvalue</param></function>"
    .byte 0
jv_p5:
    .asciz "{\"messages\":[{\"role\":\"user\",\"content\":\"kqquestion\"}]}"

# ---- the start ----

# From pl_known, when the template of the file is in no table: it is read.  Ends the program when that fails.  Clobbers all
# caller-saved registers.
.balign 4
jv_known:
    PUSH x30
    LA rsi, jv_ktpl
    bl find_kv
    ldr rdi, [rax, #K_VAL]          // (dc_template has looked at its kind)
    ldr rsi, [rdi]
    add rdi, rdi, #8
    adrp t0, jv_tpl
    str rdi, [t0, :lo12:jv_tpl]
    adrp t0, jv_tpl+8
    str rsi, [t0, :lo12:jv_tpl+8]
    bl jj_begin
    b.hs 199f
    POP x30
    b jj_unread
199:
    LA rsi, jv_nthink
    mov edx, #8
    bl jr_find
    adrp t0, jv_thinks
    str rax, [t0, :lo12:jv_thinks]
    mov t0, #DT_JINJA
    adrp t1, dnc_tpl
    str t0, [t1, :lo12:dnc_tpl]
    POP x30
    b pl_first

# From dc_sysmarks, behind dc_kinds.  Clobbers all caller-saved registers, r13 and r14.
jv_tokens:
    PUSH x30
    PUSH rbx
    PUSH r12
    PUSH r15
    mov edi, #0
    SYS_TIME
    adrp t0, jj_now
    str rax, [t0, :lo12:jj_now]
    mov edi, #JV_MOST
    bl alloc
    adrp t0, jv_buf
    str rax, [t0, :lo12:jv_buf]
    movz edi, #0x20                 // (as many as prompt_tokens may write)
    movk edi, #0x10, lsl #16
    bl alloc
    adrp t0, pl_ids
    str rax, [t0, :lo12:pl_ids]
    LA rsi, dm_kbos
    bl jv_name
    adrp t0, jv_bos
    str rax, [t0, :lo12:jv_bos]
    adrp t0, jv_bos+8
    str rdx, [t0, :lo12:jv_bos+8]
    LA rsi, dm_keos
    bl jv_name
    adrp t0, jv_eos
    str rax, [t0, :lo12:jv_eos]
    adrp t0, jv_eos+8
    str rdx, [t0, :lo12:jv_eos+8]

    mov ebx, #0                     // the marks
1:  LA t1, tok_n
    ldr t0, [t1]
    cmp rbx, t0
    b.hs 3f
    mov eax, ebx
    bl jv_mark
    b.ne 2f
    mov rdi, rbx
    bl tok_piece
    sub rcx, rdx, #1
    cmp rcx, #DC_MARK
    b.hs 2f
    LA t2, jv_lens
    lsr t0, rcx, #6
    add t1, t2, t0, lsl #3
    ldr t3, [t1]
    mov t4, #1
    lsl t4, t4, rcx
    orr t3, t3, t4
    str t3, [t1]
    ldrb eax, [rax]
    LA rdx, jv_begins
    mov ecx, eax
    lsr eax, eax, #3
    and ecx, ecx, #7
    ldrb esi, [rdx, rax]
    mov t0w, #1
    lsl t0w, t0w, ecx
    orr esi, esi, t0w
    strb esi, [rdx, rax]
2:  add rbx, rbx, #1
    b 1b

3:  adrp t0, th_eff
    str wzr, [t0, :lo12:th_eff]
    LA rdi, jv_p1                   // does it take a system text,
    LA rsi, jv_wsys
    bl jv_has
    mov ecx, #JV_USER
    b.eq 4f
    mov ebx, #0
    LA rdi, jv_p2                   // and a later one,
    LA rsi, jv_wlate
    bl jv_has
    b.ne 31f
    orr ebx, ebx, #JV_LATE
31: LA rdi, jv_p3                   // and a second?
    LA rsi, jv_wlate
    bl jv_has
    b.ne 32f
    orr ebx, ebx, #JV_SECOND
32: mov ecx, ebx
4:  adrp t0, jv_way
    str rcx, [t0, :lo12:jv_way]

    LA rdi, jv_p5                   // has it a blank before the text of an answer that the prompt has not (pl_gap)?
    mov eax, #0
    bl jv_other
    adrp t1, jv_bufn
    ldr t0, [t1, :lo12:jv_bufn]
    cmn t0, #1
    b.eq 42f
    LA rdi, jv_p4
    mov eax, #0
    bl jv_render
    cbnz eax, 42f
    bl jv_common
    adrp t1, jv_bufn
    ldr t0, [t1, :lo12:jv_bufn]
    cmp rax, t0
    b.ne 42f
    sub rdx, rdx, rax
    cmp rdx, #9
    b.lo 42f
    add rsi, rsi, rax
    LA rdi, jv_gans
    mov ecx, #9
    REPE_CMPSB
    b.ne 42f
    mov t0, #1
    adrp t1, pl_gap
    str t0, [t1, :lo12:pl_gap]

42: LA rdi, jv_p4                   // what ends an answer: the first mark behind its text, else eos_token
    LA rsi, jv_wans
    bl jv_has
    b.eq 6f
    PUSH rax
    PUSH rdx
    bl hy_begin                     // (with channels what stands there ends one of them, and eos_token the answer)
    POP rdx
    POP rax
    adrp t1, hy_on
    ldr t0, [t1, :lo12:hy_on]
    cbnz t0, 6f
    adrp t0, pbuf
    ldr r15, [t0, :lo12:pbuf]
    mov rsi, rax                    // (rax = behind the word, rdx = the bytes from there on)
    cmp rdx, #4194304
    b.hi 6f
    bl jv_marks
    adrp t0, pbuf
    ldr rsi, [t0, :lo12:pbuf]
5:  cmp rsi, r15
    b.hs 6f
    ldr eax, [rsi, #1]
    add rsi, rsi, #1
    ldrb t0w, [rsi, #-1]
    cmp t0w, #0xff
    b.ne 5b
    add rsi, rsi, #4
    PUSH rsi                        // (white space of the kind of the marks ends nothing)
    PUSH rax
    mov rdi, rax
    bl tok_piece
    mov rdi, rax
    POP rax
    POP rsi
51: subs rdx, rdx, #1
    b.mi 5b
    ldrb t0w, [rdi, rdx]
    cmp t0w, #' '
    b.ls 51b
    b 7f
6:  LA rsi, dm_keos
    bl dn_tokid
    cmn rax, #1
    b.ne 7f
    adrp t0, gn_end                 // (or any other that ends a text)
    ldr eax, [t0, :lo12:gn_end]
    adrp t1, gn_nend
    ldr t0, [t1, :lo12:gn_nend]
    cbz t0, 13f
7:  bl pl_ender

    adrp t1, hy_on
    ldr t0, [t1, :lo12:hy_on]
    cbz t0, 71f
    mov eax, #1                     // it may reason unasked, in a channel of its own
    adrp t0, dnc_think
    str rax, [t0, :lo12:dnc_think]
    adrp t0, dnc_plain
    str rax, [t0, :lo12:dnc_plain]
    mov t0w, #-2                    // (what hy_take gives take_token to leave out)
    adrp t1, id_think
    str t0w, [t1, :lo12:id_think]
    mov t0w, #-1
    adrp t1, id_ethink
    str t0w, [t1, :lo12:id_ethink]
    b 12f
71: adrp t1, id_think               // the reasoning, when the vocabulary has both marks (as in pl_tokens)
    ldr t0w, [t1, :lo12:id_think]
    cmn t0w, #1
    b.eq 8f
    adrp t1, id_ethink
    ldr t0w, [t1, :lo12:id_ethink]
    cmn t0w, #1
    b.ne 9f
8:  mov t0w, #-1
    adrp t1, id_think
    str t0w, [t1, :lo12:id_think]
    mov t0w, #-1
    adrp t1, id_ethink
    str t0w, [t1, :lo12:id_ethink]
    b 12f
9:  mov t0, #1
    adrp t1, dnc_think
    str t0, [t1, :lo12:dnc_think]
    mov ebx, #0                     // does the prompt open it when it is asked for?
    mov t0w, #2
    adrp t1, th_eff
    str t0w, [t1, :lo12:th_eff]
    LA rdi, jv_p5
    mov eax, #0
    bl jv_render
    cbnz eax, 91f
    cmp rdx, #4194304
    b.hi 91f
    adrp t0, pbuf
    ldr r15, [t0, :lo12:pbuf]
    bl jv_marks
    bl jv_open
    adrp t1, pl_open
    ldr t0, [t1, :lo12:pl_open]
    cmp t0, #0
    cset t0w, ne
    bfi rbx, t0, #0, #8
91: LA rdi, jv_p5                   // and does enable_thinking change the prompt?
    mov eax, #0
    bl jv_other
    adrp t0, th_eff
    str wzr, [t0, :lo12:th_eff]
    LA rdi, jv_p5
    mov eax, #0
    bl jv_render
    cbnz eax, 10f
    adrp t1, jv_bufn
    ldr t0, [t1, :lo12:jv_bufn]
    cmp rdx, t0
    b.ne 11f
    bl jv_common
    cmp rax, rdx
    b.ne 11f
10: add rbx, rbx, #1                // no: the model may reason unasked (1), or does as its prompt has opened it (2)
    adrp t0, dnc_plain
    str rbx, [t0, :lo12:dnc_plain]
    b 12f
11: adrp t0, dnc_opened             // yes: nobody who does not ask gets any
    str rbx, [t0, :lo12:dnc_opened]
12: adrp t0, th_eff
    str wzr, [t0, :lo12:th_eff]
    bl jv_kit
    POP r15
    POP r12
    POP rbx
    POP x30
    ret
13: POP r15
    POP r12
    POP rbx
    POP x30
    b dc_noend

# Tools: the template is given a call, with its arguments as an object and as a text, and without a system text and with one.
# Where it writes the call as one of jv_forms, with no mark in front, and shows the tools, with a system text if it does without
# one, that is dh_form: the rest of the server goes by it (zztool.s, zzmtool.s).  Else it stays 0, and a request with tools is
# refused.  With channels the form is what the template writes in one of them (hy_learn), and hy_single says whether it writes one call
# of an answer alone.  Clobbers all caller-saved registers.
jv_kit:
    PUSH x30
    PUSH rbx
    PUSH r12
    PUSH r13
    PUSH r14
    PUSH r15
    mov t0, #1                      // (so that there is the role "tool": dc_role)
    adrp t1, dh_form
    str t0, [t1, :lo12:dh_form]
    mov r15d, #0
1:  mov eax, r15d
    lsr eax, eax, #1
    adrp t0, jv_astext
    str rax, [t0, :lo12:jv_astext]
    adrp t0, tmp
    ldr rdi, [t0, :lo12:tmp]
    LA rsi, jv_p6
    mov ecx, #JV_P6
    REP_MOVSB
    tbnz r15d, #0, 2f
    adrp t0, tmp
    ldr rdi, [t0, :lo12:tmp]
    add rdi, rdi, #214
    mov ecx, #JV_P6S
    mov eax, #' '
    REP_STOSB
2:  adrp t0, tmp
    ldr rdi, [t0, :lo12:tmp]
    LA rsi, jv_woffer
    bl jv_has
    b.eq 7f
    adrp t1, hy_on                  // calls in a channel: the form is in the template's own words
    ldr t0, [t1, :lo12:hy_on]
    cbz t0, 25f
    bl hy_learn
    b.eq 7f
    LA r12, hy_form
    b 4f
25: LA r12, jv_forms
3:  add rsi, r12, #2
    mov rdi, r13
    mov rdx, r14
    bl jv_in
    b.ne 4f
    mov rsi, r12
    bl cstr_len
    add r12, r12, rdx
    add r12, r12, #1
    ldrb t0w, [r12]
    cbnz t0w, 3b
7:  add r15d, r15d, #1
    cmp r15d, #4
    b.lo 1b
    mov eax, #0
    b 8f
4:  adrp t0, tmp                    // in front of it nothing may stand that is not in front of an answer, too: a mark of the template
    ldr rdi, [t0, :lo12:tmp]
    add rdi, rdi, #312              // around its calls ("<tool_calls>") would be a text to the client, and stand twice in the next prompt
    LA rsi, jv_told
    mov ecx, #JV_TOLD
    REP_MOVSB
    mov ecx, #(JV_P6C-JV_TOLD)
    mov eax, #' '
    REP_STOSB
    adrp t0, tmp
    ldr rdi, [t0, :lo12:tmp]
    mov eax, #0
    bl jv_other
    adrp t0, tmp
    ldr rdi, [t0, :lo12:tmp]
    add rdi, rdi, #312
    LA rsi, jv_p6c
    mov ecx, #JV_P6C
    REP_MOVSB
    adrp t1, jv_bufn
    ldr t0, [t1, :lo12:jv_bufn]
    cmn t0, #1
    b.eq 7b
    adrp t0, tmp
    ldr rdi, [t0, :lo12:tmp]
    add rsi, r12, #2
    bl jv_has
    b.eq 7b
    mov rbx, rax
    add rsi, r12, #2
    bl cstr_len
    sub rbx, rbx, rdx               // rbx = the begin of the call
    mov rsi, r13
    mov rdx, r14
    bl jv_common
    add rax, rax, r13
41: cmp rax, rbx
    b.hs 5f
    ldrb t0w, [rax]
    cmp t0w, #' '
    b.hi 7b
    add rax, rax, #1
    b 41b
5:  tbnz r15d, #0, 55f
    adrp t0, tmp                    // with a system text, too: both are there, and the call?
    ldr rdi, [t0, :lo12:tmp]
    add rdi, rdi, #214
    LA rsi, jv_p6s
    mov ecx, #JV_P6S
    REP_MOVSB
    adrp t0, tmp
    ldr rdi, [t0, :lo12:tmp]
    LA rsi, jv_wsys
    bl jv_has
    b.eq 6f
    LA rsi, jv_woffer
    mov rdi, r13
    mov rdx, r14
    bl jv_in
    b.eq 6f
    add rsi, r12, #2
    mov rdi, r13
    mov rdx, r14
    bl jv_in
    b.ne 55f
6:  mov eax, #0
    b 8f
55: ldrb eax, [r12, #1]
    sub eax, eax, #'0'
    adrp t0, mt_kind
    str rax, [t0, :lo12:mt_kind]
    ldrb eax, [r12]
    sub eax, eax, #'0'
    adrp t0, dh_form
    str rax, [t0, :lo12:dh_form]
    mov ecx, r15d                   // (only behind a system text: then a request without one would lose its tools)
    and ecx, ecx, #1
    adrp t0, dh_own
    str rcx, [t0, :lo12:dh_own]
    adrp t1, hy_on
    ldr t0, [t1, :lo12:hy_on]
    cbz t0, 56f
    LA rdi, hy_p7                   // does it write a second call?
    LA rsi, hy_wother
    bl jv_has
    b.ne 9f
    mov t0, #1
    adrp t1, hy_single
    str t0, [t1, :lo12:hy_single]
    b 9f
56: sub eax, eax, #7                // 7 to 9, Mistral's: does it take a longer id?
    cmp eax, #2
    b.hi 9f
    adrp t0, tmp
    ldr rdi, [t0, :lo12:tmp]
    add rdi, rdi, #345
    LA rsi, jv_longer
    mov ecx, #JV_LONGER
    REP_MOVSB
    adrp t0, tmp
    ldr rdi, [t0, :lo12:tmp]
    add rdi, rdi, #473
    LA rsi, jv_longer
    mov ecx, #JV_LONGER
    REP_MOVSB
    adrp t0, tmp
    ldr rdi, [t0, :lo12:tmp]
    mov eax, #0
    bl jv_render
    adrp t0, jv_nine
    str rax, [t0, :lo12:jv_nine]
    b 9f
8:  adrp t0, dh_form
    str rax, [t0, :lo12:dh_form]
9:  POP r15
    POP r14
    POP r13
    POP r12
    POP rbx
    POP x30
    ret

# rsi = the key of a token in the file -> rax, rdx = its text as a value.  Clobbers all caller-saved registers.
jv_name:
    PUSH x30
    bl dn_tokid
    mov edx, #0
    cmn rax, #1
    b.eq 1f
    mov edi, eax
    bl tok_piece
    mov t0, rax
    mov rax, rdx
    mov rdx, t0
    b 2f
1:  mov eax, #0
    adrp t0, jj_t                   // (an empty text has an address, too)
    ldr rdx, [t0, :lo12:jj_t]
2:  lsl rax, rax, #8
    mov t0, #V_STR
    orr rax, rax, t0
    POP x30
    ret

# Has the prompt of the request rdi the word rsi?  -> the flag Z when not; rax = behind it, rdx = the bytes from there on;
# r13, r14 = the prompt.  Clobbers all caller-saved registers.
jv_has:
    PUSH x30
    PUSH rsi
    mov eax, #0
    bl jv_render
    mov r13, rsi
    mov r14, rdx
    mov rdi, rsi
    POP rsi
    cbnz eax, 199f
    POP x30
    b jv_in
199:
    mov eax, #0
    cmp xzr, xzr
    POP x30
    ret
# The same of the rdx bytes at rdi -> the flag Z, rax and rdx.  Clobbers rcx, rdi, rsi.
jv_in:
    PUSH rbx
    mov rbx, rsi
    add rdx, rdx, rdi               // rdi .. rdx = what is left
1:  cmp rdi, rdx
    b.hs 8f
    mov ecx, #0
2:  ldrb eax, [rbx, rcx]
    cbz eax, 5f
    add rsi, rdi, rcx
    cmp rsi, rdx
    b.hs 8f
    ldrb t0w, [rsi]
    cmp eax, t0w
    b.ne 3f
    add rcx, rcx, #1
    b 2b
3:  add rdi, rdi, #1
    b 1b
5:  add rax, rdi, rcx
    sub rdx, rdx, rax
    cmp sp, #0
    b 9f
8:  mov eax, #0
    cmp xzr, xzr
9:  POP rbx
    ret

# ---- the variables ----

# The request rdi (a decision: 0) with jv_what = eax -> eax, rsi and rdx as jj_with.  Clobbers all caller-saved registers.
jv_render:
    adrp t0, jv_what
    str rax, [t0, :lo12:jv_what]
    LA rsi, jv_vars
    b jj_with

# The same into jv_buf, jv_bufn bytes (-1: refused), as far as it holds it.  -> eax = 1: refused, and rsi, rdx as jj_with.
# Clobbers all caller-saved registers.
jv_other:
    PUSH x30
    bl jv_render
    mov t0, #-1
    adrp t1, jv_bufn
    str t0, [t1, :lo12:jv_bufn]
    cbnz eax, 1f
    mov ecx, #JV_MOST
    cmp rdx, rcx
    csel rdx, rcx, rdx, hi
    adrp t0, jv_bufn
    str rdx, [t0, :lo12:jv_bufn]
    adrp t0, jv_buf
    ldr rdi, [t0, :lo12:jv_buf]
    mov rcx, rdx
    REP_MOVSB
1:  POP x30
    ret

# The bytes that the rdx at rsi begin with as those of jv_buf do -> rax.  Clobbers rcx, rdi.
jv_common:
    mov eax, #0
    adrp t0, jv_buf
    ldr rdi, [t0, :lo12:jv_buf]
1:  cmp rax, rdx
    b.hs 2f
    adrp t1, jv_bufn
    ldr t0, [t1, :lo12:jv_bufn]
    cmp rax, t0
    b.ge 2f
    ldrb t0w, [rsi, rax]
    bfi rcx, t0, #0, #8
    uxtb t0w, ecx
    ldrb t1w, [rdi, rax]
    cmp t0w, t1w
    b.ne 2f
    add rax, rax, #1
    b 1b
2:  ret

# The variable of the name rsi, edx its bytes = rax, r8.  Clobbers all caller-saved registers.
jv_set:
    PUSH x30
.Ljv_set_in:
    PUSH rax
    PUSH r8
    bl jr_find
    mov rdi, rax
    POP rdx
    POP rax
    cbz rdi, 199f                   // (0: the template does not ask for it)
    POP x30
    b jj_set
199:
    POP x30
    ret

# From jj_with: rdi = the request.  May clobber every register but rsp.
jv_vars:
    PUSH x30
    adrp t0, jv_doc
    str rdi, [t0, :lo12:jv_doc]
    adrp t1, jv_what
    ldr t0, [t1, :lo12:jv_what]
    cmp t0, #2
    b.ne 1f
    bl jv_asked
    b 12f
1:  bl jv_thinking
    bl jv_known_by                  // first what the client names, then the server's, which counts
    bl jv_talk
    adrp t0, dnc_think              // but whether to reason is the client's to say where no token parts the reasoning from the
    ldr rax, [t0, :lo12:dnc_think]
    adrp t1, jc_on                  // answer: all that such a model writes is the answer
    ldr t0, [t1, :lo12:jc_on]
    orr rax, rax, t0
    adrp t1, tc_force
    ldr t0, [t1, :lo12:tc_force]
    orr rax, rax, t0
    cmp rax, #0
    b.eq 2f
12: bl jv_thinking
2:  adrp t0, jv_n
    ldr rax, [t0, :lo12:jv_n]
    lsl rax, rax, #8
    orr rax, rax, #V_LIST
    adrp t0, jv_msgs
    ldr r8, [t0, :lo12:jv_msgs]
    LA rsi, jv_messages
    mov edx, #8
    bl jv_set
    bl jv_offer
    LA rsi, jv_tools
    mov edx, #5
    bl jv_set
    mov eax, #V_BOOL
    mov r8d, #1
    LA rsi, jv_begin
    mov edx, #21
    bl jv_set
    adrp t0, jv_bos
    ldr rax, [t0, :lo12:jv_bos]
    adrp t0, jv_bos+8
    ldr r8, [t0, :lo12:jv_bos+8]
    LA rsi, jv_nbos
    mov edx, #9
    bl jv_set
    adrp t0, jv_eos
    ldr rax, [t0, :lo12:jv_eos]
    adrp t0, jv_eos+8
    ldr r8, [t0, :lo12:jv_eos+8]
    LA rsi, jv_neos
    mov edx, #9
    b .Ljv_set_in

# Is reasoning asked for: enable_thinking, and "thinking", the name that Granite's and DeepSeek's templates have for it.
# Clobbers all caller-saved registers.
jv_thinking:
    PUSH x30
    bl 1f
    LA rsi, jv_think
    mov edx, #15
    bl jv_set
    bl 1f
    LA rsi, jv_nthink
    mov edx, #8
    b .Ljv_set_in
1:  mov r8d, #0
    mov eax, #V_BOOL
    adrp t1, jv_unasked
    ldr t0, [t1, :lo12:jv_unasked]
    cbnz t0, 2f
    adrp t1, th_eff
    ldr t0w, [t1, :lo12:th_eff]
    cmp t0w, #0
    cset t0w, ne
    bfi r8, t0, #0, #8
2:  ret

# The tools of the request -> rax, r8: none in a decision and where the list is empty.  A tool stands there as
# it was sent, or as {"type": "function", "function": ...} when it lacks one of the two or is the function alone; what is no
# object is none.  Clobbers all caller-saved
# registers.
jv_offer:
    PUSH x30
    adrp t1, jv_what
    ldr t0, [t1, :lo12:jv_what]
    cmp t0, #2
    b.eq 9f
    adrp t0, jv_doc
    ldr rsi, [t0, :lo12:jv_doc]
    LA rdi, k_tools
    bl js_get
    mov rsi, rax
    bl js_first
    cbz rax, 9f
    PUSH rbx
    PUSH r12
    PUSH r13
    PUSH r14
    mov rbx, rax
    bl jv_count
    mov r12, rax                    // the list
    mov r13d, #0                    // and how many are in it
1:  ldrb t0w, [rbx]
    cmp t0w, #'{'
    b.ne 3f
    mov rsi, rbx
    LA rdi, k_function
    bl js_get
    cbz rax, 15f
    PUSH rax
    mov rsi, rbx
    LA rdi, jv_type
    bl js_get
    cbz rax, 14f
    mov rsi, rax
    LA rdi, k_function
    bl js_is_str
    b.ne 14f
    POP rax
    mov rsi, rbx
    bl jj_json
    mov r14, rdx
    b 2f
14: POP rsi
    b 16f
15: mov rsi, rbx
16: bl jj_json
    PUSH rax
    PUSH rdx
    mov edi, #64
    bl jj_alloc
    mov r14, rax
    mov rdi, rax
    mov eax, #(8 << 8 | V_STR)
    LA r8, jv_nfn
    LA rsi, jv_type
    mov edx, #4
    bl jv_two
    POP r8
    POP rax
    LA rsi, jv_nfn
    mov edx, #8
    bl jv_two
    mov eax, #(2 << 8 | V_MAP)
2:  mov rcx, r13
    lsl rcx, rcx, #4
    str rax, [r12, rcx]
    add t0, r12, rcx
    str r14, [t0, #8]
    add r13, r13, #1
3:  mov rsi, rbx
    bl js_next
    mov rbx, rax
    cbnz rax, 1b
    mov rax, r13
    mov r8, r12
    POP r14
    POP r13
    POP r12
    POP rbx
    lsl rax, rax, #8
    cmp rax, #0
    b.eq 9f
    orr rax, rax, #V_LIST
    POP x30
    ret
9:  mov eax, #V_NONE
    mov r8d, #0
    POP x30
    ret

# rax = the first element of a list in the request -> rax = room for as many values.  Clobbers all caller-saved registers.
jv_count:
    PUSH x30
    PUSH rbx
    mov ebx, #0
1:  add rbx, rbx, #1
    mov rsi, rax
    bl js_next
    cbnz rax, 1b
    mov rdi, rbx
    POP rbx
    lsl rdi, rdi, #4
    POP x30
    b jj_alloc

# The members of chat_template_kwargs, and reasoning_effort in a word that the template has.  May clobber every register but
# rsp.
jv_known_by:
    PUSH x30
    adrp t0, jv_doc
    ldr rsi, [t0, :lo12:jv_doc]
    LA rdi, jv_kwargs
    bl js_get
    cbz rax, 3f
    ldrb t0w, [rax]
    cmp t0w, #'{'
    b.ne 3f
    mov rsi, rax
    bl js_obj_first
2:  mov rbx, rax                    // rbx = a key
    cbz rax, 3f
    mov rsi, rax
    bl jj_json
    mov rsi, rdx
    mov rdx, rax                    // (a key is a text)
    lsr rdx, rdx, #8
    bl jr_find                      // (only what the template asks for is made into a value)
    mov r12, rax
    mov rsi, rbx
    bl js_obj_val
    mov rbx, rax
    cbz r12, 25f
    mov rsi, rax
    bl jj_json
    mov rdi, r12
    bl jj_set
25: mov rsi, rbx
    bl js_obj_next
    b 2b

3:  LA rsi, jv_effort
    mov edx, #16
    bl jr_find
    cbz rax, 9f                     // (nobody asks)
    mov r13, rax
    mov ebx, #0                     // rbx = the word in th_tab, as req_think (chat.s) finds it: the last place that has one
    adrp t0, jv_doc
    ldr rsi, [t0, :lo12:jv_doc]
    LA rdi, jv_reasons
    bl js_get
    LA rdi, jv_nested
    bl jv_word
    adrp t0, jv_doc
    ldr rax, [t0, :lo12:jv_doc]
    LA rdi, jv_effort
    bl jv_word
    adrp t0, jv_doc
    ldr rsi, [t0, :lo12:jv_doc]
    LA rdi, jv_kwargs
    bl js_get
    LA rdi, jv_effort
    bl jv_word
    adrp t0, dnc_think              // 0: where no token parts the reasoning from the answer nobody but the template knows of it
    ldr rdi, [t0, :lo12:dnc_think]
    adrp t1, jc_on
    ldr t0, [t1, :lo12:jc_on]
    orr rdi, rdi, t0
    adrp t1, tc_force
    ldr t0, [t1, :lo12:tc_force]
    orr rdi, rdi, t0
    cbnz rbx, 32f
    cbz rdi, 9f                     // (what the client has under this name stays)
31: mov eax, #0                     // V_UNDEF: nothing said, nothing that is known, or no reasoning for which it would count
    b 8f
32: ldrb t0w, [rbx]                 // (the word for no reasoning)
    cbz t0w, 4f
    adrp t1, th_eff
    ldr t0w, [t1, :lo12:th_eff]
    cbnz t0w, 4f
    cbnz rdi, 31b
4:  add rsi, rbx, #1
    bl jv_quoted
    b.eq 6f
    ldrb ecx, [rbx]                 // the template has not this one: the next that it has, and no word for none
    mov eax, #0
    cbz ecx, 8f
    LA rsi, jv_low
    cmp ecx, #1
    b.eq 5f
    ldrb t0w, [rbx, #1]             // (medium and max)
    cmp t0w, #'m'
    b.ne 41f
    cmp ecx, #2
    b.eq 42f
41: LA rsi, jv_xhigh
    bl jv_quoted
    b.eq 6f
42: LA rsi, jv_high
5:  bl jv_quoted
    b.eq 6f
    add rsi, rbx, #1                // (and has no other one: it writes the word as it is, or has no use for it)
6:  mov r12, rsi
    bl cstr_len
    mov rax, rdx
    lsl rax, rax, #8
    mov t0, #V_STR
    orr rax, rax, t0
    mov rdx, r12
8:  mov rdi, r13
    POP x30
    b jj_set
9:  POP x30
    ret

# The word of the member rdi of the object rax (0: there is none) -> rbx = its row in th_tab; when it is none of them, rbx stays.
# Clobbers rax, rcx, rdx, rsi, rdi, r8, r9.
jv_word:
    PUSH x30
    cbz rax, 9f
    ldrb t0w, [rax]
    cmp t0w, #'{'
    b.ne 9f
    mov rsi, rax
    bl js_get
    cbz rax, 9f
    mov rsi, rax
    LA r8, th_tab
1:  ldrb t0w, [r8]
    cmp t0w, #0xff
    b.eq 9f
    add rdi, r8, #1
    bl js_is_str
    b.eq 3f
    add r8, r8, #1
2:  add r8, r8, #1
    ldrb t0w, [r8, #-1]
    cbnz t0w, 2b
    b 1b
3:  mov rbx, r8
9:  POP x30
    ret

# Stands the word rsi in quotes in the template?  -> ZF set: it does.  Keeps rsi; clobbers rax, rcx, rdx, rdi, r8.
jv_quoted:
    PUSH x30
    bl cstr_len
    adrp t0, jv_tpl
    ldr rdi, [t0, :lo12:jv_tpl]
    adrp t0, jv_tpl+8
    ldr r8, [t0, :lo12:jv_tpl+8]
    sub r8, r8, rdx
    subs r8, r8, #2                 // r8 = the places it may begin at
1:  b.mi 8f
    ldrb t0w, [rdi]
    bfi rax, t0, #0, #8
    uxtb t0w, eax
    cmp t0w, #'"'
    b.eq 2f
    uxtb t0w, eax
    cmp t0w, #39
    b.ne 4f
2:  add t1, rdi, rdx
    ldrb t0w, [t1, #1]
    uxtb t2w, eax
    cmp t0w, t2w
    b.ne 4f
    mov ecx, #0
3:  ldrb t0w, [rsi, rcx]
    bfi rax, t0, #0, #8
    uxtb t0w, eax
    add t2, rdi, rcx
    ldrb t1w, [t2, #1]
    cmp t0w, t1w
    b.ne 4f
    add rcx, rcx, #1
    cmp rcx, rdx
    b.lo 3b
    cmp eax, eax
    POP x30
    ret
4:  add rdi, rdi, #1
    subs r8, r8, #1
    b 1b
8:  cmp sp, #0
    POP x30
    ret

# The messages of the request -> jv_msgs, jv_n.  May clobber every register but rsp.
jv_talk:
    PUSH x30
    mov eax, #0
    adrp t0, jv_n
    str rax, [t0, :lo12:jv_n]
    adrp t0, jv_sys
    str rax, [t0, :lo12:jv_sys]
    bl jv_first
    mov ebx, #3                     // as many as there are, and three
1:  cbz rax, 2f
    add rbx, rbx, #1
    mov rsi, rax
    bl js_next
    b 1b
2:  mov rdi, rbx
    lsl rdi, rdi, #4
    bl jj_alloc
    adrp t0, jv_msgs
    str rax, [t0, :lo12:jv_msgs]

    mov r12d, #0                    // which of jv_way's bits does it ask for?
    mov r13d, #0                    // r13 = the system texts in front, -1 behind them
    bl jv_first
    mov rbx, rax
21: cbz rbx, 25f
    bl dc_role
    b.ne 23f
    orr r12d, r12d, #JV_USER
    tbnz r13, #63, 22f
    add r13, r13, #1
    cmp r13, #2
    b.lo 24f
    orr r12d, r12d, #JV_SECOND
    b 24f
22: orr r12d, r12d, #JV_LATE
    b 24f
23: mov r13, #-1
24: mov rsi, rbx
    bl js_next
    mov rbx, rax
    b 21b
25: adrp t1, jv_way
    ldr t0, [t1, :lo12:jv_way]
    ands r12, r12, t0
    adrp t0, jv_one
    str r12, [t0, :lo12:jv_one]
    b.eq 6f                         // the system texts as one
    adrp t0, jj_op
    ldr r12, [t0, :lo12:jj_op]
    mov r13d, #0                    // 1: there is one
    bl jv_first
    mov rbx, rax
3:  cbz rbx, 5f
    bl dc_role
    b.ne 4f
    cbz r13d, 35f
    LA rsi, jv_blank                // an empty line between them, in a question a line feed, as in the forms of zzplain.s
    mov edx, #2
    adrp t1, jv_one
    ldr t0, [t1, :lo12:jv_one]
    tbz t0, #2, 34f
    sub edx, edx, #1
34: bl jj_out
35: mov r13d, #1
    bl jv_said
    bl jj_outv
4:  mov rsi, rbx
    bl js_next
    mov rbx, rax
    b 3b
5:  cbz r13d, 6f
    mov rdi, r12
    bl jj_take
    adrp t0, jv_sys
    str rax, [t0, :lo12:jv_sys]
    adrp t0, jv_sys+8
    str rdx, [t0, :lo12:jv_sys+8]
    adrp t1, jv_one
    ldr t0, [t1, :lo12:jv_one]
    tbnz t0, #2, 55f
    bl jv_opens                     // they are the first message,
    b 6f
55: bl jv_first                     // or a question when there is none
    mov rbx, rax
56: cbz rbx, 57f
    bl dc_role
    cmp eax, #1
    b.eq 6f
    mov rsi, rbx
    bl js_next
    mov rbx, rax
    b 56b
57: bl jv_opens

6:  bl jv_first
    mov rbx, rax
7:  cbz rbx, 9f
    bl dc_role
    mov r12d, eax
    b.ne 71f
    adrp t1, jv_one
    ldr t0, [t1, :lo12:jv_one]
    cbnz t0, 8f
71: bl jv_said
    cmp r12d, #1
    b.ne 72f
    adrp t1, jv_one
    ldr t0, [t1, :lo12:jv_one]
    tbz t0, #2, 72f
    adrp t1, jv_sys
    ldr t0, [t1, :lo12:jv_sys]
    cbz t0, 72f
    PUSH rax                        // the system texts, a line feed, the question
    PUSH rdx
    adrp t1, jj_op
    ldr t0, [t1, :lo12:jj_op]
    PUSH t0
    adrp t0, jv_sys
    ldr rax, [t0, :lo12:jv_sys]
    adrp t0, jv_sys+8
    ldr rdx, [t0, :lo12:jv_sys+8]
    bl jj_outv
    LA rsi, jv_blank
    mov edx, #1
    bl jj_out
    POP rdi
    POP rdx
    POP rax
    PUSH rdi
    bl jj_outv
    POP rdi
    bl jj_take
    adrp t0, jv_sys
    str xzr, [t0, :lo12:jv_sys]
72: mov ecx, r12d
    bl jv_add
    cmp r12d, #2
    b.hi 73f
    b.lo 8f
    bl jv_called
    mov rsi, rbx                    // the reasoning of an answer
    LA rdi, jv_reason
    bl js_get
    cbz rax, 8f
    ldrb t0w, [rax]
    cmp t0w, #'"'
    b.ne 8f
    mov rsi, rax
    bl jj_json
    mov r8, rdx
    LA rsi, jv_reason
    mov edx, #17
    bl jv_pair
    adrp t1, hy_on
    ldr t0, [t1, :lo12:hy_on]
    cbz t0, 8f
    adrp t0, jv_n                   // templates with channels have another name for it, "thinking", and refuse it beside the text of a
    ldr rcx, [t0, :lo12:jv_n]
    lsl rcx, rcx, #4                // message with calls
    adrp t1, jv_msgs
    ldr t0, [t1, :lo12:jv_msgs]
    add rcx, rcx, t0
    ldr rdx, [rcx, #-8]             // its pairs, and how many
    ldr rcx, [rcx, #-16]
    lsr rcx, rcx, #8
    cmp rcx, #4                     // (role, content, tool_calls, reasoning_content)
    b.lo 725f
    ldr t0, [rdx, #48]              // (V_STR and 256 for each byte)
    cmp t0, #256
    b.hs 8f
725:
    lsl rcx, rcx, #5
    add t0, rdx, rcx
    ldr rax, [t0, #-16]
    add t0, rdx, rcx
    ldr r8, [t0, #-8]
    LA rsi, jv_nthink
    mov edx, #8
    bl jv_pair
    b 8f
73: mov rsi, rbx                    // what a tool gave: which call it was, and which tool
    LA rdi, jv_kcallid
    bl jv_ident
    b.eq 74f
    mov r8, rdx
    LA rsi, jv_kcallid
    mov edx, #12
    bl jv_pair
74: mov rsi, rbx
    LA rdi, k_name
    bl js_get
    cbz rax, 8f
    ldrb t0w, [rax]
    cmp t0w, #'"'
    b.ne 8f
    bl jv_value
    mov r8, rdx
    LA rsi, jv_nname
    mov edx, #4
    bl jv_pair
8:  mov rsi, rbx
    bl js_next
    mov rbx, rax
    b 7b
9:  adrp t1, jv_what
    ldr t0, [t1, :lo12:jv_what]
    cmp t0, #1
    b.ne 10f
    mov eax, #(1 << 8 | V_STR)
    LA rdx, jv_a
    mov ecx, #2
    bl jv_add
    mov eax, #(1 << 8 | V_STR)
    LA rdx, jv_b
    mov ecx, #1
    b .Ljv_add_in
10: POP x30
    ret

# The first message of the request -> rax, 0 = none.  Clobbers rcx, rdx, rsi, rdi, r8, r9.
jv_first:
    PUSH x30
    adrp t0, jv_doc
    ldr rsi, [t0, :lo12:jv_doc]
    LA rdi, jv_messages
    bl js_get
    mov rsi, rax
    POP x30
    b js_first

# jv_sys as a message: of the system, or with JV_USER a question.  Clobbers all caller-saved registers.
jv_opens:
    adrp t0, jv_sys
    ldr rax, [t0, :lo12:jv_sys]
    adrp t0, jv_sys+8
    ldr rdx, [t0, :lo12:jv_sys+8]
    mov ecx, #0
    adrp t1, jv_way
    ldr t0, [t1, :lo12:jv_way]
    cmp t0, #JV_USER
    cset t0w, eq
    bfi rcx, t0, #0, #8
# A message of the role ecx (as dc_role has them) with the text rax, rdx.  Clobbers all caller-saved registers.
jv_add:
    PUSH x30
.Ljv_add_in:
    PUSH rax
    PUSH rdx
    PUSH rcx
    mov edi, #160                   // room for five pairs
    bl jj_alloc
    mov rdi, rax
    POP rcx
    mov eax, #(4 << 8 | V_STR)
    str rax, [rdi]
    LA rax, jv_role
    str rax, [rdi, #8]
    mov eax, #(6 << 8 | V_STR)
    LA rdx, jv_system
    cbz ecx, 1f
    mov eax, #(4 << 8 | V_STR)
    LA rdx, jv_user
    cmp ecx, #1
    b.eq 1f
    mov eax, #(9 << 8 | V_STR)
    LA rdx, jv_asst
    cmp ecx, #2
    b.eq 1f
    mov eax, #(4 << 8 | V_STR)
    LA rdx, jv_ntool
1:  str rax, [rdi, #16]
    str rdx, [rdi, #24]
    mov eax, #(7 << 8 | V_STR)
    str rax, [rdi, #32]
    LA rax, jv_content
    str rax, [rdi, #40]
    POP rdx
    POP rax
    str rax, [rdi, #48]
    str rdx, [rdi, #56]
    adrp t0, jv_n
    ldr rcx, [t0, :lo12:jv_n]
    adrp t1, jv_n
    ldr t0, [t1, :lo12:jv_n]
    add t0, t0, #1
    adrp t2, jv_n
    str t0, [t2, :lo12:jv_n]
    lsl rcx, rcx, #4
    adrp t1, jv_msgs
    ldr t0, [t1, :lo12:jv_msgs]
    add rcx, rcx, t0
    mov eax, #(2 << 8 | V_MAP)
    str rax, [rcx]
    str rdi, [rcx, #8]
    POP x30
    ret

# The last message has one more member: the name rsi, edx its bytes, and the value rax, r8.  Clobbers rcx, rdx, rdi, r9.
jv_pair:
    adrp t0, jv_n
    ldr rcx, [t0, :lo12:jv_n]
    lsl rcx, rcx, #4
    adrp t1, jv_msgs
    ldr t0, [t1, :lo12:jv_msgs]
    add rcx, rcx, t0
    ldr rdi, [rcx, #-16]
    lsr rdi, rdi, #8
    lsl rdi, rdi, #5
    ldr t0, [rcx, #-8]
    add rdi, rdi, t0
    ldr t0, [rcx, #-16]
    add t0, t0, #(1 << 8)
    str t0, [rcx, #-16]
# A pair at rdi, which moves on, of the same.  Clobbers rdx.
jv_two:
    lsl rdx, rdx, #8
    mov t0, #V_STR
    orr rdx, rdx, t0
    str rdx, [rdi]
    str rsi, [rdi, #8]
    str rax, [rdi, #16]
    str r8, [rdi, #24]
    add rdi, rdi, #32
    ret

# The calls of the message rbx go to the last message: each with its id, its type, and the name and the arguments of its function.
# What is no object is none.  Clobbers all caller-saved registers.
jv_called:
    PUSH x30
    bl dc_calls
    b.ne 1f
    POP x30
    ret
1:  PUSH r12
    PUSH r13
    PUSH r14
    PUSH r15
    mov r12, rax
    bl jv_count
    PUSH rax
    mov r15, rax
3:  ldrb t0w, [r12]
    cmp t0w, #'{'
    b.ne 5f
    mov edi, #160                   // three pairs, and the two of the function
    bl jj_alloc
    mov r14, rax
    mov eax, #(2 << 8 | V_MAP)
    str rax, [r15]
    str r14, [r15, #8]
    mov r13, r12                    // (a call without "function" has the two itself, as in dh_calls)
    mov rsi, r12
    LA rdi, k_function
    bl js_get
    cmp rax, #0
    csel r13, rax, r13, ne
    mov rsi, r12
    LA rdi, jv_kid
    bl jv_ident
    mov rdi, r14
    b.eq 4f
    mov r8, rdx
    ldr t0, [r15]
    add t0, t0, #(1 << 8)
    str t0, [r15]
    LA rsi, jv_nid
    mov edx, #2
    bl jv_two
4:  mov eax, #(8 << 8 | V_STR)
    LA r8, jv_nfn
    LA rsi, jv_type
    mov edx, #4
    bl jv_two
    mov eax, #(2 << 8 | V_MAP)
    add r8, r14, #96
    LA rsi, jv_nfn
    mov edx, #8
    bl jv_two
    mov rsi, r13
    LA rdi, k_name
    bl js_get
    bl jv_value
    mov r8, rdx
    add rdi, r14, #96
    LA rsi, jv_nname
    mov edx, #4
    bl jv_two
    mov rsi, r13
    LA rdi, k_arguments
    bl js_get
    mov rsi, rax
    bl jv_args
    mov r8, rdx
    add rdi, r14, #128
    LA rsi, jv_nargs
    mov edx, #9
    bl jv_two
    add r15, r15, #16
5:  mov rsi, r12
    bl js_next
    mov r12, rax
    cbnz rax, 3b
    POP r8
    mov rax, r15
    subs rax, rax, r8
    b.eq 6f                         // (16 bytes for each)
    lsl rax, rax, #4
    orr rax, rax, #V_LIST
    LA rsi, jv_ncalls
    mov edx, #10
    bl jv_pair
6:  POP r15
    POP r14
    POP r13
    POP r12
    POP x30
    ret

# The id of a call, the member rdi of the object rsi -> rax, rdx, and the flag Z when there is none.  Mistral's templates cut one, so
# there it is an empty text then; and it is the last nine characters of a longer one where the template refuses that.  Clobbers all
# caller-saved registers.
jv_ident:
    PUSH x30
    bl js_get
    cbz rax, 1f
    ldrb t0w, [rax]
    cmp t0w, #'"'
    b.eq 2f
1:  adrp t0, dh_form
    ldr rax, [t0, :lo12:dh_form]
    sub rax, rax, #7
    cmp rax, #2
    b.hi 8f
    mov eax, #V_STR
    adrp t0, jj_t
    ldr rdx, [t0, :lo12:jj_t]
    b 7f
2:  mov rsi, rax
    bl jj_json
    adrp t1, jv_nine
    ldr t0, [t1, :lo12:jv_nine]
    cbz t0, 7f
    mov rcx, rax
    lsr rcx, rcx, #8
    add rsi, rdx, rcx               // rsi goes back over nine characters
    mov ecx, #9
3:  cmp rsi, rdx
    b.ls 7f
    sub rsi, rsi, #1
    ldrb edi, [rsi]
    and edi, edi, #0xc0
    cmp edi, #0x80
    b.eq 3b
    subs ecx, ecx, #1
    b.ne 3b
    uxtb ecx, eax                   // (the kind stays)
    lsr rax, rax, #8
    add rax, rax, rdx
    sub rax, rax, rsi
    lsl rax, rax, #8
    orr rax, rax, rcx
    mov rdx, rsi
7:  cmp sp, #0
    POP x30
    ret
8:  mov eax, #0
    cmp xzr, xzr
    POP x30
    ret

# The value rax of the request, 0 = none -> rax, rdx, as a text: an empty one where it is none.  Clobbers all caller-saved registers.
jv_value:
    cbz rax, 1f
    mov rsi, rax
    ldrb t0w, [rsi]
    cmp t0w, #'"'
    b.eq jj_json
1:  mov eax, #V_STR
    adrp t0, jj_t
    ldr rdx, [t0, :lo12:jj_t]
    ret

# The arguments rsi of a call (0 = none) -> rax, rdx: an object, also where the client has sent it as a text, as most do; or a text,
# that of an object as JSON (jv_astext).  A text that holds no object stays one, but where a call has its parameters one by one there are none then, as
# in dh_params.  Clobbers all caller-saved registers.
jv_args:
    PUSH x30
    cbz rsi, 5f
    ldrb t0w, [rsi]
    cmp t0w, #'n'
    b.eq 5f
    ldrb t0w, [rsi]
    cmp t0w, #'"'
    b.eq 2f
    adrp t1, jv_astext
    ldr t0, [t1, :lo12:jv_astext]
    cbz t0, 21f
    bl jj_json                      // not the letters of the client: they may be no UTF-8, or a byte 0xff (jv_marks)
    POP x30
    b jj_dumped
21: ldrb t0w, [rsi]
    cmp t0w, #'{'
    b.ne 199f
    POP x30
    b jj_json
199:
    bl 8f
    b.eq 5f
    POP x30
    b jj_json
2:  adrp t1, jv_astext
    ldr t0, [t1, :lo12:jv_astext]
    cbz t0, 24f
    bl jj_json
    mov rcx, rax
    lsr rcx, rcx, #8
    mov rsi, rdx
22:
                                    // a text of nothing: no arguments
    cbz rcx, 7f
    ldrb t0w, [rsi]
    cmp t0w, #' '
    b.hi 23f
    add rsi, rsi, #1
    sub rcx, rcx, #1
    b 22b
23: POP x30
    ret
24: PUSH rsi
    adrp t0, tmp
    ldr rdi, [t0, :lo12:tmp]
    bl js_str
    strb wzr, [rdi]
    adrp t0, tmp
    ldr rsi, [t0, :lo12:tmp]
    bl cstr_len
    add rdx, rdx, rsi
    cmp rdx, rdi                    // (js_valid stops at a byte 0, behind which there may be more)
    b.ne 4f
    bl js_ws
    ldrb t0w, [rsi]                 // a text of nothing: no arguments
    cbz t0w, 6f
    ldrb t0w, [rsi]
    cmp t0w, #'{'
    b.ne 4f
    bl js_valid
    cmp eax, #1
    b.ne 4f
    adrp t0, tmp
    ldr rsi, [t0, :lo12:tmp]
    bl jj_json
    POP rcx
    POP x30
    ret
4:  POP rsi
    bl 8f
    b.eq 199f
    POP x30
    b jj_json
199:
    b 5f
6:  POP rsi
5:  adrp t1, jv_astext
    ldr t0, [t1, :lo12:jv_astext]
    cbnz t0, 7f
    mov eax, #V_MAP
    adrp t0, jj_t
    ldr rdx, [t0, :lo12:jj_t]
    POP x30
    ret
7:  mov eax, #(2 << 8 | V_STR)
    LA rdx, jv_nothing
    POP x30
    ret
8:  adrp t1, dh_form                // has a call its parameters one by one?  -> ZF
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #3
    b.eq 9f
    adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #10
    b.eq 9f
    adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #11
9:  ret

# The text of the message rbx: a text, the texts of a list (as pb_content has them), or a value as a template writes it -> rax, rdx.  Clobbers all caller-saved
# registers.
jv_said:
    PUSH x30
    mov rsi, rbx
    LA rdi, jv_content
    bl js_get
    cbz rax, 1f
    mov rsi, rax
    ldrb t0w, [rsi]
    bfi rax, t0, #0, #8
    uxtb t0w, eax
    cmp t0w, #'"'
    b.ne 199f
    POP x30
    b jj_json
199:
    uxtb t0w, eax
    cmp t0w, #'n'
    b.ne 2f
1:  mov eax, #V_STR
    adrp t0, jj_t                   // (an empty text has an address, too)
    ldr rdx, [t0, :lo12:jj_t]
    POP x30
    ret
2:  PUSH r12
    PUSH r13
    adrp t0, jj_op
    ldr r13, [t0, :lo12:jj_op]
    uxtb t0w, eax
    cmp t0w, #'['
    b.eq 3f
    bl jj_json                      // (anything else as {{ }} has it)
    bl jj_outv
    b 7f
3:  bl js_first
4:  mov r12, rax
    cbz rax, 7f
    mov rsi, rax
    ldrb t0w, [rsi]
    cmp t0w, #'"'
    b.eq 5f
    LA rdi, jv_type                 // a part of another type than "text" is left out
    bl js_get
    cbz rax, 45f
    mov rsi, rax
    LA rdi, jv_text
    bl js_is_str
    b.ne 6f
45: mov rsi, r12
    LA rdi, jv_text
    bl js_get
    cbz rax, 6f
    mov rsi, rax
    ldrb t0w, [rsi]
    cmp t0w, #'"'
    b.ne 6f
5:  bl jj_json
    bl jj_outv
6:  mov rsi, r12
    bl js_next
    b 4b
7:  mov rdi, r13
    bl jj_take
    POP r13
    POP r12
    POP x30
    ret

# The two messages of a decision.  May clobber every register but rsp.
jv_asked:
    PUSH x30
    adrp t0, jv_n
    str xzr, [t0, :lo12:jv_n]
    mov edi, #32
    bl jj_alloc
    adrp t0, jv_msgs
    str rax, [t0, :lo12:jv_msgs]
    adrp t0, jv_ask
    ldr rsi, [t0, :lo12:jv_ask]
    adrp t0, jv_ask+8
    ldr rdx, [t0, :lo12:jv_ask+8]
    bl jj_client
    adrp t1, jv_way
    ldr t0, [t1, :lo12:jv_way]
    cmp t0, #JV_USER
    b.eq 1f
    mov ecx, #0
    bl jv_add
    adrp t0, jv_about
    ldr rsi, [t0, :lo12:jv_about]
    adrp t0, jv_about+8
    ldr rdx, [t0, :lo12:jv_about+8]
    bl jj_client
    mov ecx, #1
    b .Ljv_add_in
1:  adrp t1, jj_op
    ldr t0, [t1, :lo12:jj_op]
    PUSH t0
    bl jj_outv
    LA rsi, jv_blank
    mov edx, #1
    bl jj_out
    adrp t0, jv_about
    ldr rsi, [t0, :lo12:jv_about]
    adrp t0, jv_about+8
    ldr rdx, [t0, :lo12:jv_about+8]
    bl jj_client
    bl jj_outv
    POP rdi
    bl jj_take
    mov ecx, #1
    b .Ljv_add_in

# ---- a prompt ----

# From dnc_prompt (zzchat.s), whose frame it has: r15 = behind the token before a text.  The prompt is written twice: with an
# answer and a question behind the conversation, and as it is.  What both begin with is what the next request has, too
# (pl_end).
jv_prompt:
    adrp t0, created
    ldr rax, [t0, :lo12:created]
    adrp t0, jj_now
    str rax, [t0, :lo12:jj_now]
    adrp t0, body
    ldr rdi, [t0, :lo12:body]
    mov eax, #1
    bl jv_other
    cbz eax, 1f
    LA rax, jx_steps                // (a limit is one for both)
    cmp rsi, rax
    b.eq jv_refused
1:  adrp t0, body
    ldr rdi, [t0, :lo12:body]
    mov eax, #0
jv_write:
    bl jv_render
    cbnz eax, jv_refused
    cmp rdx, #4194304
    b.hi dc_long
    mov rax, rdx
    adrp t1, jv_bufn
    ldr t0, [t1, :lo12:jv_bufn]
    tbnz t0, #63, 1f                // (the longer one was refused: the whole prompt)
    bl jv_common
1:  add rax, rax, rsi
    adrp t0, jv_split
    str rax, [t0, :lo12:jv_split]
    adrp t1, dnc_bos                // the token before a text is there: a template that writes it, too, does not bring a second
    ldr t0, [t1, :lo12:dnc_bos]
    cmn t0, #1
    b.eq 15f
    adrp t0, jv_bos
    ldr rcx, [t0, :lo12:jv_bos]
    lsr rcx, rcx, #8
    cmp rcx, #0
    b.eq 15f
    cmp rdx, rcx
    b.lo 15f
    mov t2, #0x6000000
    add t1, rsi, t2
    ldrb t0w, [t1]
    cbnz t0w, 15f
    adrp t0, jv_bos+8
    ldr rdi, [t0, :lo12:jv_bos+8]
    mov r8d, #0
12: ldrb t0w, [rdi, r8]
    bfi rax, t0, #0, #8
    uxtb t0w, eax
    ldrb t1w, [rsi, r8]
    cmp t0w, t1w
    b.ne 15f
    add r8, r8, #1
    cmp r8, rcx
    b.lo 12b
    add rsi, rsi, rcx
    sub rdx, rdx, rcx
15: adrp t0, pl_end
    str xzr, [t0, :lo12:pl_end]
    bl jv_marks
    adrp t1, pl_end
    ldr t0, [t1, :lo12:pl_end]
    cbnz t0, 2f
    adrp t0, pl_end
    str r15, [t0, :lo12:pl_end]
2:  bl jv_open
    bl hy_open
    b pl_shut

# Is the last mark of the prompt up to r15 the one that opens the reasoning?  -> pl_open: 1, at the very end, or 2, with white
# space behind it, 0: no (a text that only speaks of the mark goes on behind it).
# Clobbers rax, rcx, rsi, rdi.
jv_open:
    adrp t0, pbuf
    ldr rsi, [t0, :lo12:pbuf]
    adrp t0, id_think
    ldr eax, [t0, :lo12:id_think]
    mov edi, #0                     // rdi = behind it, 0: another one
3:  cmp rsi, r15
    b.hs 5f
    ldrb t0w, [rsi]
    cmp t0w, #0xff
    b.ne 4f
    ldr ecx, [rsi, #1]
    add rsi, rsi, #5
    mov edi, #0
    cmp ecx, eax
    csel rdi, rsi, rdi, eq
    b 3b
4:  add rsi, rsi, #1
    b 3b
5:  mov eax, #0
    cbz rdi, 6f
    add eax, eax, #1
    cmp rdi, r15
    b.eq 6f
    add eax, eax, #1
55: cmp rdi, r15
    b.hs 6f
    add rdi, rdi, #1
    ldrb t0w, [rdi, #-1]
    cmp t0w, #' '
    b.ls 55b
    mov eax, #0
6:  adrp t0, pl_open
    str rax, [t0, :lo12:pl_open]
    ret

# ---- answers with channels, as gpt-oss writes them (harmony) ----
#
# <|start|>assistant<|channel|>analysis<|message|>REASONING<|end|><|start|>assistant<|channel|>final<|message|>TEXT<|return|>
#
# The prompt ends with "<|start|>assistant".  The reasoning goes to the client as that between <think> and </think> does, the marks
# and what stands between them to nobody.  An answer that has no analysis has no reasoning.

# From jv_tokens: rax = behind the word kqanswer in the prompt that begins at r13.  Does a text stand behind the mark of the
# channel "final", and are the marks tokens?  Then hy_on is 1.  Clobbers all caller-saved registers, and r12.
hy_begin:
    PUSH x30
    sub rsi, rax, #35               // (8: the word)
    cmp rsi, r13
    b.lo 9f
    LA rdi, hy_text
    mov ecx, #HY_TEXT
    REPE_CMPSB
    b.ne 9f
    PUSH rbx
    LA r12, hy_marks
    mov ebx, #0
1:  mov rsi, r12
    bl cstr_len
    mov rsi, r12
    add r12, r12, rdx
    add r12, r12, #1
    bl tok_find
    cmn rax, #1
    b.eq 2f
    bl jv_mark
    b.eq 2f
    mov eax, #-1
2:  LA rcx, hy_ids
    str eax, [rcx, rbx, lsl #2]
    cmp ebx, #HY_END
    b.hi 3f
    cmn eax, #1                     // (the first four have to be there)
    b.eq 8f
3:  add ebx, ebx, #1
    cmp ebx, #HY_N
    b.lo 1b
    mov t0, #1
    adrp t1, hy_on
    str t0, [t1, :lo12:hy_on]
8:  POP rbx
9:  POP x30
    ret

# The prompt up to r15 is there: where does its answer begin?  In a header, when "<|start|>" is the last mark, else in the text; an answer that must
# be JSON and a decision have no reasoning, so the prompt goes on up to their text, and up to the name or the arguments of a call that
# must be made (hy_must).  Clobbers all caller-saved registers.
hy_open:
    PUSH x30
    adrp t1, hy_on
    ldr t0, [t1, :lo12:hy_on]
    cbz t0, 9f
    adrp t0, hy_n
    str xzr, [t0, :lo12:hy_n]
    adrp t0, hy_due
    str xzr, [t0, :lo12:hy_due]
    adrp t0, hy_gap
    str xzr, [t0, :lo12:hy_gap]
    adrp t0, hy_nn
    str xzr, [t0, :lo12:hy_nn]
    adrp t0, hy_st
    str xzr, [t0, :lo12:hy_st]
    adrp t0, pbuf
    ldr rsi, [t0, :lo12:pbuf]
    mov eax, #-1                    // eax = the last mark
1:  cmp rsi, r15
    b.hs 3f
    add rsi, rsi, #1
    ldrb t0w, [rsi, #-1]
    cmp t0w, #0xff
    b.ne 1b
    ldr eax, [rsi]
    add rsi, rsi, #4
    b 1b
3:  adrp t1, hy_ids+HY_START*4
    ldr t0w, [t1, :lo12:hy_ids+HY_START*4]
    cmp eax, t0w
    b.ne 5f
    adrp t1, tc_force
    ldr t0, [t1, :lo12:tc_force]
    cbz t0, 4f
    adrp t1, id_tc
    ldr t0w, [t1, :lo12:id_tc]
    cmn t0w, #1
    b.ne hy_must
4:  adrp t1, in_think
    ldr t0w, [t1, :lo12:in_think]
    cbnz t0w, 9f
    adrp t0, hy_ids+HY_CHANNEL*4
    ldr eax, [t0, :lo12:hy_ids+HY_CHANNEL*4]
    bl pb_special
    LA rsi, hy_final
    bl pb_cstr
    adrp t0, hy_ids+HY_MESSAGE*4
    ldr eax, [t0, :lo12:hy_ids+HY_MESSAGE*4]
    bl pb_special
5:  mov t0, #HY_FINAL
    adrp t1, hy_st
    str t0, [t1, :lo12:hy_st]
    adrp t0, in_think
    str wzr, [t0, :lo12:in_think]
    LA rax, lit28
    adrp t0, fl_lit
    str rax, [t0, :lo12:fl_lit]
9:  POP x30
    ret

# From dnc_next: the token eax was drawn -> eax: itself, when it is text or ends the answer; id_im_end, when the text ends with it;
# DN_NONE, when it is a mark or part of a header, or its text is dealt with here.  Clobbers all caller-saved registers.
hy_take:
    PUSH x30
    PUSH rbx
    PUSH r12
    mov ebx, eax
    adrp t1, hy_ids+HY_RETURN*4
    ldr t0w, [t1, :lo12:hy_ids+HY_RETURN*4]
    cmp eax, t0w
    b.eq 7f
    adrp t1, hy_ids+HY_CALL*4
    ldr t0w, [t1, :lo12:hy_ids+HY_CALL*4]
    cmp eax, t0w
    b.eq 7f
    adrp t0, hy_st
    ldr rcx, [t0, :lo12:hy_st]
    adrp t1, hy_ids+HY_END*4
    ldr t0w, [t1, :lo12:hy_ids+HY_END*4]
    cmp eax, t0w
    b.eq 3f
    adrp t1, hy_ids+HY_START*4
    ldr t0w, [t1, :lo12:hy_ids+HY_START*4]
    cmp eax, t0w
    b.eq 4f
    adrp t1, hy_ids+HY_CHANNEL*4
    ldr t0w, [t1, :lo12:hy_ids+HY_CHANNEL*4]
    cmp eax, t0w
    b.eq 41f
    adrp t1, hy_ids+HY_MESSAGE*4
    ldr t0w, [t1, :lo12:hy_ids+HY_MESSAGE*4]
    cmp eax, t0w
    b.eq 5f
    LA rsi, gn_end                  // (what ends every text ends this one, too)
    adrp t0, gn_nend
    ldr rcx, [t0, :lo12:gn_nend]
1:  subs rcx, rcx, #1
    b.mi 2f
    ldr t0w, [rsi, rcx, lsl #2]
    cmp t0w, eax
    b.ne 1b
    b 9f
2:  adrp t0, hy_st
    ldr rcx, [t0, :lo12:hy_st]
    cmp rcx, #HY_LOST
    b.eq 8f
    cmp rcx, #HY_HEADER
    b.lo 20f
    b.ne 6f
20: mov edi, eax                    // a word of the header, without the blanks in front of it: with some vocabularies one stands
    bl tok_piece                    // behind every mark
    mov rsi, rax
    LA rdi, hy_head
    adrp t0, hy_n
    ldr rcx, [t0, :lo12:hy_n]
    mov r12, rcx
21: subs rdx, rdx, #1
    b.mi 23f
    ldrb eax, [rsi]
    add rsi, rsi, #1
    cbnz rcx, 22f
    cmp eax, #' '
    b.hi 22f
    adrp t1, hy_gap
    ldr t0, [t1, :lo12:hy_gap]
    cbz t0, 21b
    mov t0, #2
    adrp t1, hy_gap
    str t0, [t1, :lo12:hy_gap]
    b 21b
22: cmp rcx, #HY_HEAD
    b.hs 23f
    strb eax, [rdi, rcx]
    add rcx, rcx, #1
    adrp t0, hy_n
    str rcx, [t0, :lo12:hy_n]
    b 21b
23: adrp t1, hy_st
    ldr t0, [t1, :lo12:hy_st]
    cbnz t0, 8f
    LA rsi, hy_to                   // an answer that begins with no mark, nor with whom it is for, has no parts: all of it is text
    mov edx, #0
24: cmp rdx, rcx
    b.hs 26f
    ldrb eax, [rdi, rdx]
    ldrb t0w, [rsi, rdx]
    cmp eax, t0w
    b.ne 25f
    add rdx, rdx, #1
    cmp rdx, #3
    b.lo 24b
    mov t0, #HY_HEADER
    adrp t1, hy_st
    str t0, [t1, :lo12:hy_st]
    b 8f
25: adrp t0, hy_n                   // what was held of it, and this token: without the white space in front of the whole
    str r12, [t0, :lo12:hy_n]
    bl hy_plain
    mov edi, ebx
    bl tok_piece
    mov rsi, rax
    mov rcx, rdx
    cbnz r12, 64f
251:
    cbz rcx, 64f
    ldrb t0w, [rsi]
    cmp t0w, #' '
    b.hi 64f
    add rsi, rsi, #1
    sub rcx, rcx, #1
    b 251b
26: adrp t0, n_new                  // it may still become that; not when this is the last token of the answer
    ldr rax, [t0, :lo12:n_new]
    add rax, rax, #1
    adrp t1, max_new
    ldr t0, [t1, :lo12:max_new]
    cmp rax, t0
    b.lo 8f
    bl hy_rest
    b 8f

3:  cmp rcx, #HY_FINAL
    b.eq 7f
                                    // (behind a text that is held it is its end, too)
    cbnz rcx, 4f
    adrp t1, hy_n
    ldr t0, [t1, :lo12:hy_n]
    cbnz t0, 7f
4:  bl hy_shut                      // (the arguments of a call end)
    adrp t0, hy_gap
    str xzr, [t0, :lo12:hy_gap]
    adrp t0, hy_nn
    str xzr, [t0, :lo12:hy_nn]
    b 42f
41: bl hy_shut
    mov t0, #1
    adrp t1, hy_gap
    str t0, [t1, :lo12:hy_gap]
    adrp t1, hy_st
    ldr t0, [t1, :lo12:hy_st]
    cmp t0, #HY_HEADER
    b.eq 411f
    adrp t0, hy_nn                  // (a header without a role, behind the arguments of a call)
    str xzr, [t0, :lo12:hy_nn]
    b 42f
411:
    bl hy_whom                      // (the header may say here whom it is for)
42: bl hy_rest                      // (what is held was text)
    mov t0, #HY_HEADER
    adrp t1, hy_st
    str t0, [t1, :lo12:hy_st]
    adrp t0, hy_n
    str xzr, [t0, :lo12:hy_n]
    b 8f

5:  bl hy_rest
    adrp t0, hy_st
    ldr rcx, [t0, :lo12:hy_st]
    cmp rcx, #HY_HEADER             // behind the header: which channel?
    b.hi 8f
    adrp t1, hy_nn                  // or is it a call?
    ldr t0, [t1, :lo12:hy_nn]
    cbnz t0, 57f
    bl hy_whom
    adrp t1, hy_nn
    ldr t0, [t1, :lo12:hy_nn]
    cbnz t0, 57f
    LA rdi, hy_ids+HY_MESSAGE*4+4
    mov r12d, #0                    // r12 = what is to be done with the begin of the text: the blank that the tokenizer puts
    bl sp_marked                    // behind a mark is not of it
    b.eq 50f
    adrp t1, hy_gap
    ldr t0, [t1, :lo12:hy_gap]
    cmp t0, #2
    b.ne 51f
50: mov r12d, #HY_BLANK
51: adrp t0, ct_p                   // and a second part of a kind begins behind an empty line
    ldr rax, [t0, :lo12:ct_p]
    adrp t1, ct_split
    ldr t0, [t1, :lo12:ct_split]
    cmp rax, t0
    b.eq 52f
    orr r12d, r12d, #HY_LINE
52: mov ecx, #8
    adrp t1, hy_n
    ldr t0, [t1, :lo12:hy_n]
    cmp t0, rcx
    b.lo 53f
    LA rsi, hy_head
    LA rdi, hy_analysis
    REPE_CMPSB
    b.ne 53f
    mov ecx, #HY_LOST               // reasoning behind a text has no place: it is left out
    adrp t1, in_think
    ldr t0w, [t1, :lo12:in_think]
    cbz t0w, 56f
    mov ecx, #HY_ANALYSIS
                                    // (the white space in front of the first is left out by tk_pre)
    tbnz r12d, #1, 56f
    mov r12d, #0
    b 56f
53: mov ecx, #HY_FINAL
    adrp t1, hy_n
    ldr t0, [t1, :lo12:hy_n]
    cbz t0, 55f
    adrp t1, hy_head                // commentary, a text in front of others: more follows
    ldrb t0w, [t1, :lo12:hy_head]
    cmp t0w, #'c'
    b.ne 55f
    mov ecx, #HY_COMMENT
55: adrp t1, in_think
    ldr t0w, [t1, :lo12:in_think]
    cbz t0w, 56f
    adrp t0, hy_st
    str rcx, [t0, :lo12:hy_st]
    bl th_end
    adrp t0, in_think
    str wzr, [t0, :lo12:in_think]
    adrp t0, hy_st
    ldr rcx, [t0, :lo12:hy_st]
    and r12d, r12d, #HY_BLANK
56: adrp t0, hy_st
    str rcx, [t0, :lo12:hy_st]
    adrp t0, hy_due
    str r12, [t0, :lo12:hy_due]
    b 8f

57: mov t0, #HY_ARGS
    adrp t1, hy_st
    str t0, [t1, :lo12:hy_st]
    adrp t0, hy_due
    str xzr, [t0, :lo12:hy_due]
    adrp t0, id_tc                  // to take_token the call begins here (it ends the reasoning), with the name in front of its arguments
    ldr eax, [t0, :lo12:id_tc]
    bl take_token
    bl hy_cap
    b 8f

6:  adrp t0, hy_due                 // text
    ldr r12, [t0, :lo12:hy_due]
    cbz r12, 9f
    mov edi, ebx                    // the first of a part
    bl tok_piece
    mov rsi, rax
    tbz r12d, #0, 61f
    adrp t1, hy_due
    ldr t0, [t1, :lo12:hy_due]
    and t0, t0, #HY_LINE
    adrp t2, hy_due
    str t0, [t2, :lo12:hy_due]
    cbz rdx, 8f
    ldrb t0w, [rsi]
    cmp t0w, #' '
    b.ne 61f
    add rsi, rsi, #1
    sub rdx, rdx, #1
61: cbz rdx, 8f
    adrp t0, hy_due
    str xzr, [t0, :lo12:hy_due]
    mov rbx, rsi
    tst r12d, #HY_LINE
    mov r12, rdx                    // rbx, r12 = its text
    b.eq 63f
    LA rsi, jv_blank
    mov ecx, #2
    adrp t1, hy_st
    ldr t0, [t1, :lo12:hy_st]
    cmp t0, #HY_ANALYSIS
    b.ne 62f
    bl tk_put
    b 63f
62: bl tk_text                      // (a stop string may be there)
63: mov rsi, rbx
    mov rcx, r12
    adrp t1, hy_st
    ldr t0, [t1, :lo12:hy_st]
    cmp t0, #HY_ANALYSIS
    b.ne 64f
    bl tk_put
    bl fl_reason
    b 8f
64: bl tk_add
8:  mov ebx, #-2
    b 9f
7:  adrp t0, id_im_end
    ldr ebx, [t0, :lo12:id_im_end]
9:  mov eax, ebx
    POP r12
    POP rbx
    POP x30
    ret

# From dnc_rest, the answer has ended, and from hy_take, a mark follows: what is held of an answer that began with no mark is text.  hy_plain: so it is, and what
# follows.  Clobber all caller-saved registers.
hy_rest:
    adrp t1, hy_st
    ldr t0, [t1, :lo12:hy_st]
    cbnz t0, 9f
    adrp t1, hy_n
    ldr t0, [t1, :lo12:hy_n]
    cbz t0, 9f
hy_plain:
    PUSH x30
    mov t0, #HY_FINAL
    adrp t1, hy_st
    str t0, [t1, :lo12:hy_st]
    bl th_end
    adrp t0, in_think
    str wzr, [t0, :lo12:in_think]
    LA rsi, hy_head
    adrp t0, hy_n
    ldr rcx, [t0, :lo12:hy_n]
    POP x30
    b tk_add
9:  ret

# ---- calls in a channel (D160) ----
#
# <|start|>assistant to=functions.NAME<|channel|>commentary <|constrain|> json<|message|>{...}<|call|>
#
# "to=" may stand behind the name of the channel, too, and "<|constrain|>" may be missing.  Another call follows behind "<|end|>" in
# the place of "<|call|>".  The header is read here.  What stands behind it goes to the client as a call of the form 9 of zzmtool.s:
# NAME[ARGS]{...}.  To the code that knows one token which opens a call that is "<|call|>", which an answer has at its end alone.

# In jv_kit: r13, r14 = a prompt with the call.  Is it written so?  -> the flag Z when not; else hy_form, hy_pre and hy_post.
# Clobbers all caller-saved registers.
hy_learn:
    PUSH x30
    PUSH rbx
    PUSH r12
    PUSH r15
    adrp t1, hy_ids+HY_CALL*4
    ldr t0w, [t1, :lo12:hy_ids+HY_CALL*4]
    cmn t0w, #1
    b.eq 8f
    add rax, r13, r14               // the prompt has to end in a header: a call begins there
    sub rax, rax, #1
2:  sub rax, rax, #1
    cmp rax, r13
    b.lo 8f
    ldrh t0w, [rax]                 // "<|"
    mov t1w, #0x7c3c
    cmp t0w, t1w
    b.ne 2b
    mov rsi, rax
    LA rdi, hy_marks                // <|start|>
    mov ecx, #9
    REPE_CMPSB
    b.ne 8f
    LA rsi, hy_kname
    mov rdi, r13
    mov rdx, r14
    bl jv_in
    b.eq 8f
    mov rbx, rax                    // rbx = behind the name
    sub r12, rax, #7                // r12 = the end of "to=functions"
    mov r15, r12                    // r15 = behind the role
1:  sub r15, r15, #1
    sub rax, r15, #9
    cmp rax, r13
    b.lo 8f
    mov rsi, rax
    LA rdi, hy_role
    mov ecx, #9
    REPE_CMPSB
    b.ne 1b
    mov rax, r12
    sub rax, rax, r15
    cmp rax, #HY_PRE
    b.hs 8f
    LA rsi, hy_kcall
    mov rdi, rbx
    add rdx, r13, r14
    sub rdx, rdx, rbx
    bl jv_in
    b.eq 8f
    PUSH rax                        // behind the call
    LA rsi, hy_kcall
    bl cstr_len
    POP rax
    mov rcx, rax
    sub rcx, rcx, rdx
    sub rcx, rcx, rbx               // rcx = the bytes between the name and the arguments
    cmp rcx, #HY_POST
    b.hs 8f
    cmp rcx, #HY_KMESS
    b.lo 8f
    LA rdi, hy_form
    mov t0w, #0x3039                // "90"
    strh t0w, [rdi]
    add rdi, rdi, #2
    mov rsi, r15
    mov rdx, rcx
    mov rcx, rax
    sub rcx, rcx, r15
    REP_MOVSB
    strb wzr, [rdi]
    LA rdi, hy_pre
    mov rsi, r15
    mov rcx, r12
    sub rcx, rcx, r15
    REP_MOVSB
    strb wzr, [rdi]
    LA rdi, hy_post
    mov rsi, rbx
    mov rcx, rdx
    REP_MOVSB
    strb wzr, [rdi]
    sub rsi, rdi, #11
    LA rdi, hy_kmess
    mov ecx, #HY_KMESS
    REPE_CMPSB
    b.ne 8f
    orr eax, eax, #1
    cmp eax, #0
    b 9f
8:  mov eax, #0
    cmp xzr, xzr
9:  POP r15
    POP r12
    POP rbx
    POP x30
    ret

# In mt_start, in the place of the marks of Mistral's.  Clobbers rax, rcx, rdi.
hy_start:
    mov t0w, #-1
    adrp t1, dh_etc
    str t0w, [t1, :lo12:dh_etc]
    LA rdi, mt_marks
    mov rax, #-1
    mov ecx, #8
    REP_STOSQ
    adrp t0, hy_ids+HY_CALL*4
    ldr eax, [t0, :lo12:hy_ids+HY_CALL*4]
    adrp t0, dh_tc
    str eax, [t0, :lo12:dh_tc]
    ret

# From hy_open: a call must be made.  The prompt goes on with its header as the template writes it: up to "to=functions", or, where the
# function is named, up to the arguments.  As hy_open.
hy_must:
    adrp t0, in_think
    str wzr, [t0, :lo12:in_think]
    LA rax, lit28
    adrp t0, fl_lit
    str rax, [t0, :lo12:fl_lit]
    LA rsi, hy_pre
    bl hy_puts
    adrp t1, tc_force
    ldr t0, [t1, :lo12:tc_force]
    cmp t0, #2
    b.ne 1f
    bl hy_named
    b.eq 1f
    LA rsi, hy_dot
    bl pb_cstr
    LA rsi, hy_name
    bl pb_cstr
    LA rsi, hy_post
    bl hy_puts
    mov t0, #HY_ARGS
    adrp t1, hy_st
    str t0, [t1, :lo12:hy_st]
    POP x30
    ret
1:  adrp t0, hy_nn
    str xzr, [t0, :lo12:hy_nn]
    LA rdi, hy_head                 // what is read already
    LA rsi, hy_ofn
    mov ecx, #12
    adrp t0, hy_n
    str rcx, [t0, :lo12:hy_n]
    REP_MOVSB
    mov t0, #HY_HEADER
    adrp t1, hy_st
    str t0, [t1, :lo12:hy_st]
    POP x30
    ret

# The name in tool_choice -> hy_name, closed by a 0, and hy_nn; the flag Z when there is none that a header can have.  Clobbers all
# caller-saved registers.
hy_named:
    PUSH x30
    adrp t0, body
    ldr rsi, [t0, :lo12:body]
    LA rdi, k_tool_choice
    bl js_get
    mov rsi, rax
    cbz rax, 8f
    LA rdi, k_function
    bl js_get
    mov rsi, rax
    cbz rax, 8f
    LA rdi, k_name
    bl js_get
    cbz rax, 8f
    ldrb t0w, [rax]
    cmp t0w, #'"'
    b.ne 8f
    PUSH rax
    mov rsi, rax
    bl js_skip
    POP rsi
    sub rax, rax, rsi
    cmp rax, #HY_HEAD
    b.hs 8f
    LA rdi, hy_name
    bl js_str
    strb wzr, [rdi]
    LA rsi, hy_name
    mov rcx, rdi
    sub rcx, rcx, rsi
    adrp t0, hy_nn
    str rcx, [t0, :lo12:hy_nn]
1:  cbz rcx, 7f
    ldrb t0w, [rsi]
    bfi rax, t0, #0, #8
    add rsi, rsi, #1
    sub rcx, rcx, #1
    uxtb t0w, eax                   // (a byte 0, too)
    cmp t0w, #' '
    b.ls 8f
    uxtb t0w, eax
    cmp t0w, #'<'
    b.eq 8f
    uxtb t0w, eax
    cmp t0w, #'['
    b.eq 8f
    uxtb t0w, eax                   // (a mark to prompt_tokens)
    cmp t0w, #0xff
    b.eq 8f
    b 1b
7:  adrp t1, hy_nn
    ldr t0, [t1, :lo12:hy_nn]
    cmp t0, #0
    POP x30
    ret
8:  mov eax, #0
    cmp xzr, xzr
    POP x30
    ret

# The text rsi, closed by a 0, to the prompt, with its marks as tokens.  A "<|channel|>" in it is one of the header that follows.
# Clobbers rax, rcx, rdx, rsi, rdi, r8.
hy_puts:
    PUSH x30
.Lhy_puts_in:
    bl pb_guard
    ldrb t0w, [rsi]
    bfi rax, t0, #0, #8
    uxtb t0w, eax
    cbz t0w, 9f
    uxtb t0w, eax
    cmp t0w, #'<'
    b.ne 5f
    mov edx, #0
    LA rdi, hy_marks
1:  mov ecx, #0
2:  ldrb t0w, [rdi, rcx]
    bfi rax, t0, #0, #8
    uxtb t0w, eax
    cbz t0w, 3f
    add rcx, rcx, #1
    uxtb t0w, eax
    add t2, rsi, rcx
    ldrb t1w, [t2, #-1]
    cmp t0w, t1w
    b.eq 2b
21: ldrb t0w, [rdi, rcx]            // another one: to the end of its text
    bfi rax, t0, #0, #8
    add rcx, rcx, #1
    uxtb t0w, eax
    cbnz t0w, 21b
    add rdi, rdi, rcx
22: add edx, edx, #1
    cmp edx, #HY_N
    b.lo 1b
    b 5f
3:  LA r8, hy_ids
    ldr eax, [r8, rdx, lsl #2]
    add rdi, rdi, rcx
    add rdi, rdi, #1
    cmn eax, #1                     // (no token: it is text)
    b.eq 22b
    add rsi, rsi, rcx
    cmp edx, #HY_CHANNEL
    b.ne 4f
    mov t0, #1
    adrp t1, hy_gap
    str t0, [t1, :lo12:hy_gap]
4:  bl pb_special
    b .Lhy_puts_in
5:  ldrb t0w, [rsi]
    bfi rax, t0, #0, #8
    strb eax, [r15]
    add rsi, rsi, #1
    add r15, r15, #1
    b .Lhy_puts_in
9:  POP x30
    ret

# In dh_force: the prompt ends as hy_must has left it.  The reader of the grammar and the text of the call are behind it -> rax = n_ids.
# Clobbers all caller-saved registers.
hy_forced:
    PUSH x30
    adrp t1, id_tc
    ldr t0w, [t1, :lo12:id_tc]
    cmn t0w, #1
    b.eq 9f
    LA r8, tg_st
    adrp t1, hy_st
    ldr t0, [t1, :lo12:hy_st]
    cmp t0, #HY_ARGS
    b.eq 1f
    adrp t1, hy_st
    ldr t0, [t1, :lo12:hy_st]
    cmp t0, #HY_HEADER
    b.ne 9f
    adrp t1, tg_on
    ldr t0, [t1, :lo12:tg_on]
    cbz t0, 9f
    LA rax, hy_dot
    bl hy_lit
    b 9f
1:  mov t0, #1
    adrp t1, in_tool
    str t0, [t1, :lo12:in_tool]
    bl hy_cap
    adrp t1, tg_on
    ldr t0, [t1, :lo12:tg_on]
    cbz t0, 9f
    str xzr, [r8, #TS_TOOL]         // (the table has this one alone)
    bl hy_inner
9:  adrp t0, n_ids
    ldr rax, [t0, :lo12:n_ids]
    POP x30
    ret

# The name of the tool, as the text of a call begins in the form 9.  Clobbers rcx, rsi, rdi.
hy_cap:
    adrp t0, cap
    ldr rdi, [t0, :lo12:cap]
    LA rsi, hy_name
    adrp t0, hy_nn
    ldr rcx, [t0, :lo12:hy_nn]
    REP_MOVSB
    LA rsi, mt_t_args               // ([ARGS])
    mov ecx, #6
    REP_MOVSB
    adrp t0, cap_p
    str rdi, [t0, :lo12:cap_p]
    ret

# In hy_take: a call that is open ends here.  Clobbers all caller-saved registers.
hy_shut:
    PUSH x30
    adrp t1, in_tool
    ldr t0, [t1, :lo12:in_tool]
    cbz t0, 1f
    adrp t0, in_tool
    str xzr, [t0, :lo12:in_tool]
    bl tool_finish
1:  POP x30
    ret

# In mt_find: the text cap .. cap_p is no call, it was cut or is broken.  It is given as text, with whom it was for in front of it.
# -> rbx = its arguments.  Clobbers rax, rcx, rsi, rdi.
hy_broken:
    adrp t0, ct_p
    ldr rdi, [t0, :lo12:ct_p]
    LA rsi, hy_ofn
    mov ecx, #13
    REP_MOVSB
    LA rsi, hy_name
    adrp t0, hy_nn
    ldr rcx, [t0, :lo12:hy_nn]
    REP_MOVSB
    LA rsi, hy_kmess
    mov ecx, #HY_KMESS
    REP_MOVSB
    adrp t0, ct_p
    str rdi, [t0, :lo12:ct_p]
    adrp t0, cap
    ldr rbx, [t0, :lo12:cap]
    adrp t1, hy_nn
    ldr t0, [t1, :lo12:hy_nn]
    add rbx, rbx, t0
    add rbx, rbx, #6                // ([ARGS])
    ret

# Does the header so far, or its part behind "<|channel|>", say that it is for a function?  Then hy_name is its name.  With tools alone.
# Clobbers rax, rcx, rdx, rsi, rdi, r8.
hy_whom:
    PUSH x30
    adrp t1, id_tc
    ldr t0w, [t1, :lo12:id_tc]
    cmn t0w, #1
    b.eq 9f
    LA rsi, hy_head
11: LA rdx, hy_head
    adrp t1, hy_n
    ldr t0, [t1, :lo12:hy_n]
    add rdx, rdx, t0
    PUSH rdx
    LA rdi, hy_ofn
    bl mem_find
    POP rdx
    cbz rax, 9f
    LA rcx, hy_head                 // (at its begin or behind a blank)
    cmp rax, rcx
    b.eq 1f
    ldrb t0w, [rax, #-1]
    cmp t0w, #' '
    b.eq 1f
    add rsi, rax, #1                // (or it is a part of another word)
    b 11b
1:  add rsi, rax, #13
    LA rdi, hy_name
    mov ecx, #0
2:  cmp rsi, rdx
    b.hs 3f
    ldrb t0w, [rsi]
    bfi rax, t0, #0, #8
    uxtb t0w, eax
    cmp t0w, #' '
    b.ls 3f
    uxtb t0w, eax                   // (<|constrain|>)
    cmp t0w, #'<'
    b.eq 3f
    strb eax, [rdi, rcx]
    add rcx, rcx, #1
    add rsi, rsi, #1
    b 2b
3:  adrp t0, hy_nn
    str rcx, [t0, :lo12:hy_nn]
9:  POP x30
    ret

# ---- the grammar of such a call (zzcall.s) ----

# May token edi come next?  -> eax = 1 yes, 0 no.  As jt_tok.
# Clobbers rcx, rdx, rsi, rdi, r8, r10, r11.
hy_tok:
    PUSH x30
    PUSH rdi
    LA rsi, tg_st
    LA rdi, tg_tmp
    mov ecx, #(TS_SIZE/8)
    REP_MOVSQ
    POP rdi
    LA r8, tg_tmp
    bl hy_feed
    cset eax, hs
    POP x30
    ret

# The reader at r8 takes token edi -> CF set when it cannot come here.  It is asked before hy_take has seen the token.  Clobbers as
# tg_feed.
hy_feed:
    PUSH x30
    PUSH rbx
    PUSH r12
    PUSH r13
    mov ebx, edi
    ldr rcx, [r8]
    cbnz rcx, 4f

    adrp t1, hy_st                  // ---- not in a call: does a header say "to=" here?
    ldr t0, [t1, :lo12:hy_st]
    cmp t0, #HY_HEADER
    b.hi .Lh_good
    LA r12, hy_head
    adrp t0, hy_n
    ldr r13, [t0, :lo12:hy_n]
    add r13, r13, r12
    mov edx, #0                     // edx = how many letters of it are there, 3: none, for no blank stood in front
1:  cmp r12, r13
    b.hs 2f
    bl hy_seek
    add r12, r12, #1
    b 1b
2:  PUSH rdx
    bl tok_piece
    mov r12, rax
    add r13, rax, rdx
    POP rdx
3:  cmp r12, r13
    b.hs .Lh_good
    bl hy_seek
    add r12, r12, #1
    cmp edx, #4
    b.ne 3b
    LA rax, hy_fn
    bl hy_lit
    b .Lh_text

4:  cmp rcx, #10                    // ---- behind a call: its end, or that of the answer
    b.ne 5f
    adrp t1, hy_ids+HY_CALL*4
    ldr t0w, [t1, :lo12:hy_ids+HY_CALL*4]
    cmp ebx, t0w
    b.eq .Lh_good
    adrp t1, hy_ids+HY_END*4        // (where one call may be made the answer ends with it: dh_one)
    ldr t0w, [t1, :lo12:hy_ids+HY_END*4]
    cmp ebx, t0w
    b.ne .Lh_bad
    mov t0, #28
    str t0, [r8]
    b .Lh_good
5:  cmp rcx, #28
    b.ne 6f
    adrp t1, hy_ids+HY_START*4
    ldr t0w, [t1, :lo12:hy_ids+HY_START*4]
    cmp ebx, t0w
    b.ne .Lh_bad
    LA rax, hy_role
    bl hy_lit
    mov t0, #29
    str t0, [r8]
    mov t0, #34
    str t0, [r8, #TS_LN]
    mov t0, #-1                     // (none is named yet)
    str t0, [r8, #TS_TOOL]
    b .Lh_good

6:  adrp t1, hy_ids+HY_CHANNEL*4    // ---- the marks of a header
    ldr t0w, [t1, :lo12:hy_ids+HY_CHANNEL*4]
    cmp ebx, t0w
    b.eq 7f
    adrp t1, hy_ids+HY_MESSAGE*4
    ldr t0w, [t1, :lo12:hy_ids+HY_MESSAGE*4]
    cmp ebx, t0w
    b.eq 71f
    adrp t1, hy_ids+HY_CONS*4
    ldr t0w, [t1, :lo12:hy_ids+HY_CONS*4]
    cmp ebx, t0w
    b.eq 71f
    mov eax, ebx
    adrp t1, jc_spec
    ldr t0, [t1, :lo12:jc_spec]
    cmp rax, t0
    b.hs .Lh_bad
    mov edi, ebx
    bl tok_piece
    cbz rdx, .Lh_bad
    mov r12, rax
    add r13, rax, rdx
.Lh_text:
    cmp r12, r13
    b.hs .Lh_good
    ldrb t0w, [r12]
    bfi rax, t0, #0, #8
    bl jt_byte
    b.lo .Lh_bad
    add r12, r12, #1
    b .Lh_text

7:  ldr t0, [r8, #TS_NL]            // <|channel|>: once
    cbnz t0, .Lh_bad
    bl hy_whole
    b.lo .Lh_bad
    mov t0, #1
    str t0, [r8, #TS_NL]
    mov t0, #32
    str t0, [r8]
    b .Lh_good
71: ldr t0, [r8, #TS_NL]            // <|constrain|> or <|message|>: behind the channel and the name
    cbz t0, .Lh_bad
    ldr t0, [r8]
    cmp t0, #34
    b.eq .Lh_bad
    bl hy_whole
    b.lo .Lh_bad
    adrp t1, hy_ids+HY_MESSAGE*4
    ldr t0w, [t1, :lo12:hy_ids+HY_MESSAGE*4]
    cmp ebx, t0w
    b.eq 72f
    ldr t0, [r8, #TS_NL]            // (the first of the two once)
    cmp t0, #1
    b.ne .Lh_bad
    mov t0, #2
    str t0, [r8, #TS_NL]
    mov t0, #33
    str t0, [r8]
    b .Lh_good
72: bl hy_inner
.Lh_good:
    cmp xzr, xzr
    POP r13
    POP r12
    POP rbx
    POP x30
    ret
.Lh_bad:
    cmn xzr, xzr
    POP r13
    POP r12
    POP rbx
    POP x30
    ret

# The byte at r12 behind edx letters of "to=" -> edx, 4: it is there.  Clobbers rax, rcx.
hy_seek:
    ldrb eax, [r12]
    cmp eax, #' '
    b.eq 1f
    cmp edx, #3
    b.hs 2f
    LA rcx, hy_to
    ldrb t0w, [rcx, rdx]
    cmp eax, t0w
    b.ne 3f
    add edx, edx, #1
    cmp edx, #3
    b.ne 2f
    add edx, edx, #1
    ret
1:  mov edx, #0
2:  ret
3:  mov edx, #3
    ret

# The reader at r8 waits for the text rax, and then for a name; TS_NL says whether the channel was named (2: and <|constrain|> was there).
# Clobbers rax.
hy_lit:
    str rax, [r8, #TS_LP]
    mov t0, #30
    str t0, [r8]
    mov t0, #31
    str t0, [r8, #TS_LN]
    str xzr, [r8, #TS_NLEN]
    str xzr, [r8, #TS_WS]
    mov eax, #0
    adrp t1, hy_gap
    ldr t0, [t1, :lo12:hy_gap]
    cmp t0, #0
    cset t0w, ne
    bfi rax, t0, #0, #8
    str rax, [r8, #TS_NL]
    ret

# It is behind the header: as behind [ARGS] in mt_one.  Clobbers rax, rcx, rdx, rdi.
hy_inner:
    mov t0, #12
    str t0, [r8]
    mov t0, #1
    str t0, [r8, #TS_VPOS]
    str xzr, [r8, #TS_NL]
    str xzr, [r8, #TS_WS]
    str xzr, [r8, #TS_LN]
    b jt_inner

# May a mark or a blank stand here in the header?  In HC_NAME one of a tool has to be whole.  -> CF set: no.  Keeps r8, rbx, r12, r13.
# Clobbers rax, rcx, rdx, rsi, rdi, r10, r11.
hy_whole:
    PUSH x30
    ldr rax, [r8]
    cmp rax, #33
    b.hs 8f                         // (and HC_ASK)
    cmp rax, #31
    b.ne 9f
    mov r11, #-1
    bl tg_tool_scan
    tbnz rax, #63, 9f
    str rax, [r8, #TS_TOOL]
    str xzr, [r8, #TS_WS]
8:  cmp xzr, xzr
    POP x30
    ret
9:  cmn xzr, xzr
    POP x30
    ret

# From jt_one: the reader at r8 in the state rcx, one of HC_*, takes the byte r11.  As jt_one.
# Clobbers rax, rcx, rdx, rsi, rdi, r10, r11.
hy_byte:
    PUSH x30
    cmp rcx, #31
    b.eq 3f
    b.hi 4f
    cmp rcx, #30
    b.eq 2f
    cmp rcx, #29
    b.ne 9f                         // (HC_NEXT: a mark alone)
    cmp r11d, #' '
    b.eq 7f
    mov t0, #30
    str t0, [r8]
    str xzr, [r8, #TS_WS]
2:  ldr rcx, [r8, #TS_LP]
    uxtb t0w, r11d
    ldrb t1w, [rcx]
    cmp t0w, t1w
    b.ne 9f
    add rcx, rcx, #1
    str rcx, [r8, #TS_LP]
    ldrb t0w, [rcx]
    cbnz t0w, 8f
    ldr rcx, [r8, #TS_LN]
    str rcx, [r8]
    b 8f
3:  bl tg_tool_scan                 // HC_NAME: the name of a tool goes on
    tbnz rax, #63, 31f
    str rsi, [r8, #TS_NBUF]
    ldr t0, [r8, #TS_NLEN]
    add t0, t0, #1
    str t0, [r8, #TS_NLEN]
    b 8f
31: uxtb t0w, r11d                  // or it is whole, and a blank stands behind it
    cmp t0w, #' '
    b.ne 9f
    bl hy_whole
    b.lo 9f
    mov t0, #33
    str t0, [r8]
    b 8f
4:  cmp rcx, #32
    b.ne 5f
    cmp r11d, #' '
    b.eq 7f
    LA rax, hy_comm
    cmp r11d, #'c'
    b.eq 41f
    LA rax, hy_anal
    cmp r11d, #'a'
    b.ne 9f
41: str rax, [r8, #TS_LP]
    mov t0, #33
    str t0, [r8, #TS_LN]
    ldr t0, [r8, #TS_TOOL]
    tbz t0, #63, 42f
    mov t0, #34                     // (whom it is for comes behind it)
    str t0, [r8, #TS_LN]
42: mov t0, #30
    str t0, [r8]
    str xzr, [r8, #TS_WS]
    b 8f
5:  cmp r11d, #' '
    b.eq 7f
    cmp rcx, #34
    b.ne 6f
    ldr t0, [r8, #TS_WS]
    cbz t0, 9f
    LA rax, hy_ofn
    bl hy_lit
    b 2b
6:
                                    // HC_REST
    ldr t0, [r8, #TS_NL]            // (in front of the channel blanks alone)
    cbz t0, 9f
    cmp r11d, #'-'
    b.eq 7f
    cmp r11d, #'_'
    b.eq 7f
    bl mt_letter
    b.lo 9f
7:  ldr t0, [r8, #TS_WS]
    add t0, t0, #1
    str t0, [r8, #TS_WS]
    ldr t0, [r8, #TS_WS]
    cmp t0, #32
    b.hi 9f
8:  cmp xzr, xzr
    POP x30
    ret
9:  cmn xzr, xzr
    POP x30
    ret

# That of a decision: what is asked is the system text, the text the question.  The other prompt has a text that begins otherwise.
jv_decide:
    adrp t0, created
    ldr rax, [t0, :lo12:created]
    adrp t0, jj_now
    str rax, [t0, :lo12:jj_now]
    mov r12, r15
    bl sy_ask
    mov r13, r15
    bl sy_about
    adrp t1, pb_over
    ldr t0, [t1, :lo12:pb_over]
    cbnz t0, dc_long
    adrp t0, jv_ask
    str r12, [t0, :lo12:jv_ask]
    mov rax, r13
    sub rax, rax, r12
    adrp t0, jv_ask+8
    str rax, [t0, :lo12:jv_ask+8]
    adrp t0, jv_about
    str r13, [t0, :lo12:jv_about]
    mov r14, r15
    sub r14, r14, r13
    mov rsi, r13                    // its first character that is no blank
1:  cmp rsi, r15
    b.hs 2f
    ldrb t0w, [rsi]
    cmp t0w, #' '
    b.hi 2f
    add rsi, rsi, #1
    b 1b
2:  LA rax, jv_a
    LA rcx, jv_b
    ldrb t0w, [rsi]
    cmp t0w, #'a'
    csel rax, rcx, rax, eq
    adrp t0, jv_about
    str rax, [t0, :lo12:jv_about]
    mov t0, #1
    adrp t1, jv_about+8
    str t0, [t1, :lo12:jv_about+8]
    mov edi, #0
    mov eax, #2
    bl jv_other
    adrp t0, jv_about
    str r13, [t0, :lo12:jv_about]
    adrp t0, jv_about+8
    str r14, [t0, :lo12:jv_about+8]
    mov r15, r12
    mov edi, #0
    mov eax, #2
    b jv_write

# Is the token eax a mark?  -> ZF set: one of the kind 2, 3 or 4, as in dc_markup, or one that ends a text, whatever its kind
# (as in dnc_tok, zzchat.s).  Clobbers rcx, rdx.
jv_mark:
    adrp t0, dnc_types              // (0: the file names no kinds)
    ldr rcx, [t0, :lo12:dnc_types]
    cbz rcx, 1f
    ldr ecx, [rcx, rax, lsl #2]
    sub ecx, ecx, #2
    cmp ecx, #2
    b.ls 3f
1:  LA rdx, gn_end
    adrp t0, gn_nend
    ldr rcx, [t0, :lo12:gn_nend]
2:  subs rcx, rcx, #1
    b.mi 4f
    ldr t0w, [rdx, rcx, lsl #2]
    cmp t0w, eax
    b.ne 2b
3:  mov ecx, #0
    b 5f
4:  mov ecx, #1
5:  cmp ecx, #0
    ret

# The rdx bytes of the output at rsi go to pbuf at r15, a mark of the template as byte 0xff and its id; where jv_split comes, pl_end
# is noted.  There is room.  Clobbers all caller-saved registers.
jv_marks:
    PUSH x30
    PUSH rbx
    PUSH r12
    PUSH r13
    PUSH r14
    mov r12, rsi
    add r13, rsi, rdx               // r12 .. r13 = what is left
    mov r14d, #0                    // behind the bytes that are the template's from r12 on, once they are looked for
1:  cmp r12, r13
    b.hs 9f
    mov ebx, #1                     // ebx = the bytes of the next piece
    ldrb eax, [r12]
    LA rcx, jv_begins
    mov edx, eax
    lsr eax, eax, #3
    and edx, edx, #7
    ldrb eax, [rcx, rax]
    lsr t0w, eax, edx
    tbz t0w, #0, 5f
    cmp r14, r12
    b.hi 25f
    mov r14, r12
2:  cmp r14, r13
    b.hs 25f
    mov t2, #0x6000000
    add t1, r14, t2
    ldrb t0w, [t1]
    cbnz t0w, 25f
    add r14, r14, #1
    b 2b
25: mov rbx, r14                    // the longest mark that stands there
    subs rbx, rbx, r12
    b.eq 4f
    mov eax, #DC_MARK
    cmp rbx, rax
    csel rbx, rax, rbx, hi
3:  sub rcx, rbx, #1
    LA t2, jv_lens
    lsr t0, rcx, #6
    add t1, t2, t0, lsl #3
    ldr t3, [t1]
    lsr t4, t3, rcx
    tbz t4, #0, 35f
    mov rsi, r12
    mov rdx, rbx
    bl tok_find
    cmn rax, #1
    b.eq 35f
    bl jv_mark
    b.eq 6f
35: subs rbx, rbx, #1
    b.ne 3b
4:  mov ebx, #1
5:  bl 8f
    ldrb t0w, [r12]
    bfi rax, t0, #0, #8
    strb eax, [r15]
    add r15, r15, #1
    add r12, r12, #1
    b 1b
6:  bl 8f
    mov t0w, #0xff
    strb t0w, [r15]
    str eax, [r15, #1]
    add r15, r15, #5
    add r12, r12, rbx
    b 1b
8:  adrp t1, pl_end                 // is the place in this piece?
    ldr t0, [t1, :lo12:pl_end]
    cbnz t0, 85f
    add rcx, r12, rbx
    adrp t1, jv_split
    ldr t0, [t1, :lo12:jv_split]
    cmp rcx, t0
    b.ls 85f
    adrp t0, pl_end
    str r15, [t0, :lo12:pl_end]
85: ret
9:  POP r14
    POP r13
    POP r12
    POP rbx
    POP x30
    ret

# rsi, rdx = why there is no prompt: the words go out as a text in JSON, status 400.
jv_refused:
    LA rax, jx_room                 // more text than there is room for: the message that a prompt has which is too long
    cmp rsi, rax
    b.eq dc_long
    LA rdi, jv_msg
    mov ecx, #JV_WORDS
    cmp rdx, rcx
    b.ls 2f
    mov rdx, rcx
1:  ldrb t0w, [rsi, rdx]            // (whole characters)
    bfi rax, t0, #0, #8
    and t0w, eax, #0xc0
    bfi rax, t0, #0, #8
    uxtb t0w, eax
    cmp t0w, #0x80
    b.ne 2f
    subs rdx, rdx, #1
    b.ne 1b
2:  cbz rdx, 5f
    ldrb t0w, [rsi]
    bfi rax, t0, #0, #8
    add rsi, rsi, #1
    sub rdx, rdx, #1
    uxtb t0w, eax
    cmp t0w, #' '
    b.hs 3f
    mov t0w, #' '
    bfi rax, t0, #0, #8
3:  uxtb t0w, eax
    cmp t0w, #'"'
    b.eq 4f
    uxtb t0w, eax
    cmp t0w, #'\\'
    b.ne 45f
4:  mov t0w, #'\\'
    strb t0w, [rdi]
    add rdi, rdi, #1
45: strb eax, [rdi]
    add rdi, rdi, #1
    b 2b
5:  strb wzr, [rdi]
    LA rcx, jv_msg
    b dc_no
