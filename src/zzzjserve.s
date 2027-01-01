# Chat templates that no table of the server knows (D154), a form of zzchat.s (DT_JINJA): the interpreter of zzzjwalk.s writes
# the prompt.
#
#   jv_known    pl_known        the template is read; a start that fails names its line
#   jv_tokens   dc_sysmarks     what the server has to know of it, asked with small conversations: what ends an answer, whether it
#                               takes system texts and where, whether enable_thinking says anything to it
#   jv_prompt   dnc_prompt      the prompt of a conversation,
#   jv_decide   dnc_prompt      and that of a decision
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

.equ DT_JINJA, 8                    # (as in zzchat.s)
.equ DC_MARK, 64                    # (as in zzchat.s)
.equ JV_MOST, 4 << 20               # bytes of a prompt; pbuf holds five times as many (PB_SIZE, chat.s)
.equ JV_WORDS, 300                  # bytes of a refusal that are told
.equ JV_LATE, 1                     # jv_way: the template drops or refuses a system text behind a message of another role,
.equ JV_SECOND, 2                   # or a second one at the begin: such a conversation has them as one, in front
.equ JV_USER, 4                     # or it knows none: they go to the first question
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
.equ HY_HEAD, 1024                  # (names of the grammar have 511 bytes at most)
.equ HY_PRE, 64
.equ HY_POST, 128
.equ HY_BLANK, 1                    # hy_due: a blank at the begin of the text is not of it,
.equ HY_LINE, 2                     # an empty line goes in front of it
.equ DN_NONE, -2                    # (as in zzchat.s)

.section zvars,"aw",@nobits
.balign 8
jv_way:     .skip 8
jv_one:     .skip 8                 # not 0: the system texts of this conversation as one, by the bits of jv_way
jv_thinks:  .skip 8                 # not 0: the template asks for "thinking"
hy_on:      .skip 8                 # the answers have channels (hy_take)
hy_st:      .skip 8                 # where the answer is, HY_*
hy_n:       .skip 8                 # bytes of hy_head
hy_due:     .skip 8                 # what is to be done with the first text of a part, HY_BLANK and HY_LINE
hy_gap:     .skip 8                 # 1: "<|channel|>" was read, 2: and a blank stood behind it, so one behind "<|message|>" is not of the text either
hy_nn:      .skip 8                 # bytes of hy_name, 0: the header names no tool
hy_single:  .skip 8                 # not 0: the template writes one call of an answer
hy_head:    .skip HY_HEAD           # a header, or its part behind "<|channel|>"
hy_name:    .skip HY_HEAD           # the tool that it is for
hy_pre:     .skip HY_PRE            # what the template writes in front of a call: up to "to=functions",
hy_post:    .skip HY_POST           # and between the name and the arguments
hy_form:    .skip HY_PRE+HY_POST+64 # the whole call, as an entry of jv_forms
hy_ids:     .skip HY_N*4            # the marks, in the order of hy_marks, -1 = none
.balign 8
jv_unasked: .skip 8                 # not 0: th_eff says that this model may reason, but the client has not asked for it
jv_tpl:     .skip 16                # the template: address and length
jv_what:    .skip 8                 # 0: the conversation, 1: with an answer and a question behind it, 2: a decision
jv_ask:     .skip 16                # what is asked in a decision, and about which text: address and length
jv_about:   .skip 16
jv_doc:     .skip 8                 # the request that is made into variables
jv_msgs:    .skip 8                 # its list
jv_n:       .skip 8                 # and how many are in it
jv_sys:     .skip 16                # the system texts as one
jv_bos:     .skip 16                # the texts of the two tokens, as values
jv_eos:     .skip 16
jv_buf:     .skip 8                 # another prompt to compare with: JV_MOST bytes,
jv_bufn:    .skip 8                 # and how many it has
jv_split:   .skip 8                 # jv_marks: where in the output pl_end is
jv_lens:    .skip 8                 # a bit for each length that a mark has,
jv_begins:  .skip 32                # and one for each byte that a mark begins with
jv_astext:  .skip 8                 # not 0: the template takes the arguments of a call as a text
jv_nine:    .skip 8                 # not 0: it refuses an id of a call that has more than nine characters
jv_msg:     .skip JV_WORDS*2+8      # a refusal, as it stands in a JSON text

.section zcode,"ax",@progbits
.balign 32
.globl jv_known, jv_tokens, jv_prompt, jv_decide, jv_thinks, jv_unasked, hy_on, hy_st, hy_n, hy_take, hy_rest
.globl hy_tok, hy_feed, hy_byte, hy_forced, hy_start, hy_broken, hy_single     # zzcall.s, zzmtool.s, zztool.s
.weak dn_tokid, dm_kbos, dm_keos, gn_end, gn_nend, find_kv, tok_find, tok_n, tok_piece      # (as in zzchat.s)

hy_marks:   .asciz "<|start|>"
            .asciz "<|channel|>"
            .asciz "<|message|>"
            .asciz "<|end|>"
            .asciz "<|return|>"
            .asciz "<|call|>"
            .asciz "<|constrain|>"
hy_text:    .ascii "<|channel|>final<|message|>"
.equ HY_TEXT, .-hy_text
hy_to:      .asciz "to="
hy_final:   .asciz "final"
hy_role:    .asciz "assistant"
hy_fn:      .ascii "functions"
hy_dot:     .asciz "."
hy_ofn:     .asciz "to=functions."
hy_kname:   .asciz "to=functions.kqname"
hy_kcall:   .asciz "{\"kqkey\": \"kqvalue\"}<|call|>"
hy_kmess:   .ascii "<|message|>"
.equ HY_KMESS, .-hy_kmess
            .byte 0
hy_comm:    .asciz "ommentary"
hy_anal:    .asciz "nalysis"
hy_p7:      .ascii "{\"messages\":[{\"role\":\"user\",\"content\":\"kqquestion\"},{\"role\":\"assistant\",\"content\":\"\",\"tool_calls\":["
            .ascii "{\"id\":\"kq1234567\",\"type\":\"function\",\"function\":{\"name\":\"kqname\",\"arguments\":{}}},"
            .asciz "{\"id\":\"kq1234568\",\"type\":\"function\",\"function\":{\"name\":\"kqother\",\"arguments\":{}}}]}]}"
hy_wother:  .asciz "kqother"
hy_analysis: .ascii "analysis"
jv_ktpl:    .asciz "tokenizer.chat_template"
jv_messages: .asciz "messages"
jv_content: .asciz "content"
jv_reason:  .asciz "reasoning_content"
jv_effort:  .asciz "reasoning_effort"
jv_nested:  .asciz "effort"
jv_reasons: .asciz "reasoning"
jv_low:     .asciz "low"
jv_high:    .asciz "high"
jv_xhigh:   .asciz "xhigh"
jv_kwargs:  .asciz "chat_template_kwargs"
jv_type:    .asciz "type"
jv_text:    .asciz "text"
jv_blank:   .asciz "\n\n"
jv_kcallid: .asciz "tool_call_id"
jv_kid:     .asciz "id"
jv_nothing: .asciz "{}"
jv_role:    .ascii "role"
jv_system:  .ascii "system"
jv_user:    .ascii "user"
jv_asst:    .ascii "assistant"
jv_a:       .ascii "a"
jv_b:       .ascii "b"
jv_tools:   .ascii "tools"
jv_begin:   .ascii "add_generation_prompt"
jv_nbos:    .ascii "bos_token"
jv_neos:    .ascii "eos_token"
jv_think:   .ascii "enable_thinking"
jv_nthink:  .ascii "thinking"
jv_ncalls:  .ascii "tool_calls"
jv_nid:     .ascii "id"
jv_nfn:     .ascii "function"
jv_nname:   .ascii "name"
jv_nargs:   .ascii "arguments"
jv_ntool:   .ascii "tool"
    .skip 8                         # (jj_point looks three bytes ahead)
jv_wsys:    .asciz "kqsystem"       # words that no template has
jv_wlate:   .asciz "kqlater"
jv_gans:    .byte ' '
jv_wans:    .asciz "kqanswer"
jv_p1:      .asciz "{\"messages\":[{\"role\":\"system\",\"content\":\"kqsystem\"},{\"role\":\"user\",\"content\":\"kqquestion\"}]}"
jv_p2:      .asciz "{\"messages\":[{\"role\":\"system\",\"content\":\"kqsystem\"},{\"role\":\"user\",\"content\":\"kqquestion\"},{\"role\":\"assistant\",\"content\":\"kqanswer\"},{\"role\":\"system\",\"content\":\"kqlater\"},{\"role\":\"user\",\"content\":\"kqquestion\"}]}"
jv_p3:      .asciz "{\"messages\":[{\"role\":\"system\",\"content\":\"kqsystem\"},{\"role\":\"system\",\"content\":\"kqlater\"},{\"role\":\"user\",\"content\":\"kqquestion\"}]}"
jv_p4:      .asciz "{\"messages\":[{\"role\":\"user\",\"content\":\"kqquestion\"},{\"role\":\"assistant\",\"content\":\"kqanswer\"},{\"role\":\"user\",\"content\":\"kqquestion\"}]}"
jv_p6:      .ascii "{\"tools\":[{\"type\":\"function\",\"function\":{\"name\":\"kqname\",\"description\":\"kqoffered\",\"parameters\":{\"type\":\"object\","
            .ascii "\"properties\":{\"kqkey\":{\"type\":\"string\",\"description\":\"kqkeys\"}},\"required\":[\"kqkey\"]}}}],\"messages\":["
jv_p6s:     .ascii "{\"role\":\"system\",\"content\":\"kqsystem\"},"      # (blanks in its place: without one)
.equ JV_P6S, .-jv_p6s
            .ascii "{\"role\":\"user\",\"content\":\"kqquestion\"},{\"role\":\"assistant\","
jv_p6c:     .ascii "\"content\":\"\",\"tool_calls\":[{\"id\":"
jv_p6i:     .ascii "\"kq1234567\"   ,\"type\":\"function\","
            .ascii "\"function\":{\"name\":\"kqname\",\"arguments\":{\"kqkey\": \"kqvalue\"}}}]},{\"role\":\"tool\",\"tool_call_id\":"
jv_p6j:     .ascii "\"kq1234567\"   ,\"name\":\"kqname\","
            .ascii "\"content\":\"kqgave\""
.equ JV_P6C, .-jv_p6c
            .asciz "},{\"role\":\"user\",\"content\":\"kqquestion\"}]}"
.equ JV_P6, .-jv_p6
jv_told:    .ascii "\"content\":\"kqanswer\""        # (in the place of the call and what it gave)
.equ JV_TOLD, .-jv_told
jv_longer:  .ascii "\"kq1234567890\""
.equ JV_LONGER, .-jv_longer
jv_woffer:  .asciz "kqoffered"
# The calls that the answer side of the server knows, as a template writes them: dh_form and mt_kind as characters from '0' on (behind
# '9' comes ':'), the text.  With dh_form 1 mt_kind says that no line feed stands behind the mark (dh_force), with 3 that a value
# that is a text has quotation marks (dh_type).
jv_forms:   .asciz "10<tool_call>\n{\"name\": \"kqname\", \"arguments\": {\"kqkey\": \"kqvalue\"}}\n</tool_call>"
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
jv_p5:      .asciz "{\"messages\":[{\"role\":\"user\",\"content\":\"kqquestion\"}]}"
.balign 8

# ---- the start ----

# From pl_known, when the template of the file is in no table: it is read.  Ends the program when that fails.  Clobbers all
# caller-saved registers.
jv_known:
    lea rsi, [rip+jv_ktpl]
    call find_kv
    mov rdi, [rax+K_VAL]            # (dc_template has looked at its kind)
    mov rsi, [rdi]
    add rdi, 8
    mov [rip+jv_tpl], rdi
    mov [rip+jv_tpl+8], rsi
    call jj_begin
    jc jj_unread
    lea rsi, [rip+jv_nthink]
    mov edx, 8
    call jr_find
    mov [rip+jv_thinks], rax
    mov qword ptr [rip+dnc_tpl], DT_JINJA
    jmp pl_first

# From dc_sysmarks, behind dc_kinds.  Clobbers all caller-saved registers, r13 and r14.
jv_tokens:
    push rbx
    push r12
    push r15
    mov eax, 201                    # time (a request has its own: `created`)
    xor edi, edi
    syscall
    mov [rip+jj_now], rax
    mov edi, JV_MOST
    call alloc
    mov [rip+jv_buf], rax
    mov edi, (MAX_CTX+8)*4          # (as many as prompt_tokens may write)
    call alloc
    mov [rip+pl_ids], rax
    lea rsi, [rip+dm_kbos]
    call jv_name
    mov [rip+jv_bos], rax
    mov [rip+jv_bos+8], rdx
    lea rsi, [rip+dm_keos]
    call jv_name
    mov [rip+jv_eos], rax
    mov [rip+jv_eos+8], rdx

    xor ebx, ebx                    # the marks
1:  cmp rbx, [rip+tok_n]
    jae 3f
    mov eax, ebx
    call jv_mark
    jnz 2f
    mov rdi, rbx
    call tok_piece
    lea rcx, [rdx-1]
    cmp rcx, DC_MARK
    jae 2f
    bts qword ptr [rip+jv_lens], rcx
    movzx eax, byte ptr [rax]
    lea rdx, [rip+jv_begins]
    mov ecx, eax
    shr eax, 3
    and ecx, 7
    movzx esi, byte ptr [rdx+rax]
    bts esi, ecx
    mov [rdx+rax], sil
2:  inc rbx
    jmp 1b

3:  mov dword ptr [rip+th_eff], 0
    lea rdi, [rip+jv_p1]            # does it take a system text,
    lea rsi, [rip+jv_wsys]
    call jv_has
    mov ecx, JV_USER
    jz 4f
    xor ebx, ebx
    lea rdi, [rip+jv_p2]            # and a later one,
    lea rsi, [rip+jv_wlate]
    call jv_has
    jnz 31f
    or ebx, JV_LATE
31: lea rdi, [rip+jv_p3]            # and a second?
    lea rsi, [rip+jv_wlate]
    call jv_has
    jnz 32f
    or ebx, JV_SECOND
32: mov ecx, ebx
4:  mov [rip+jv_way], rcx

    lea rdi, [rip+jv_p5]            # has it a blank before the text of an answer that the prompt has not (pl_gap)?
    xor eax, eax
    call jv_other
    cmp qword ptr [rip+jv_bufn], -1
    je 42f
    lea rdi, [rip+jv_p4]
    xor eax, eax
    call jv_render
    test eax, eax
    jnz 42f
    call jv_common
    cmp rax, [rip+jv_bufn]
    jne 42f
    sub rdx, rax
    cmp rdx, 9
    jb 42f
    add rsi, rax
    lea rdi, [rip+jv_gans]
    mov ecx, 9
    repe cmpsb
    jne 42f
    mov qword ptr [rip+pl_gap], 1

42: lea rdi, [rip+jv_p4]            # what ends an answer: the first mark behind its text, else eos_token
    lea rsi, [rip+jv_wans]
    call jv_has
    jz 6f
    push rax
    push rdx
    call hy_begin                   # (with channels what stands there ends one of them, and eos_token the answer)
    pop rdx
    pop rax
    cmp qword ptr [rip+hy_on], 0
    jne 6f
    mov r15, [rip+pbuf]
    mov rsi, rax                    # (rax = behind the word, rdx = the bytes from there on)
    cmp rdx, JV_MOST
    ja 6f
    call jv_marks
    mov rsi, [rip+pbuf]
5:  cmp rsi, r15
    jae 6f
    mov eax, [rsi+1]
    inc rsi
    cmp byte ptr [rsi-1], 0xff
    jne 5b
    add rsi, 4
    push rsi                        # (white space of the kind of the marks ends nothing)
    push rax
    mov rdi, rax
    call tok_piece
    mov rdi, rax
    pop rax
    pop rsi
51: dec rdx
    js 5b
    cmp byte ptr [rdi+rdx], ' '
    jbe 51b
    jmp 7f
6:  lea rsi, [rip+dm_keos]
    call dn_tokid
    cmp rax, -1
    jne 7f
    mov eax, [rip+gn_end]           # (or any other that ends a text)
    cmp qword ptr [rip+gn_nend], 0
    je 13f
7:  call pl_ender

    cmp qword ptr [rip+hy_on], 0
    je 71f
    mov eax, 1                      # it may reason unasked, in a channel of its own
    mov [rip+dnc_think], rax
    mov [rip+dnc_plain], rax
    mov dword ptr [rip+id_think], DN_NONE       # (what hy_take gives take_token to leave out)
    mov dword ptr [rip+id_ethink], -1
    jmp 12f
71: cmp dword ptr [rip+id_think], -1    # the reasoning, when the vocabulary has both marks (as in pl_tokens)
    je 8f
    cmp dword ptr [rip+id_ethink], -1
    jne 9f
8:  mov dword ptr [rip+id_think], -1
    mov dword ptr [rip+id_ethink], -1
    jmp 12f
9:  mov qword ptr [rip+dnc_think], 1
    xor ebx, ebx                    # does the prompt open it when it is asked for?
    mov dword ptr [rip+th_eff], 2
    lea rdi, [rip+jv_p5]
    xor eax, eax
    call jv_render
    test eax, eax
    jnz 91f
    cmp rdx, JV_MOST
    ja 91f
    mov r15, [rip+pbuf]
    call jv_marks
    call jv_open
    cmp qword ptr [rip+pl_open], 0
    setne bl
91: lea rdi, [rip+jv_p5]            # and does enable_thinking change the prompt?
    xor eax, eax
    call jv_other
    mov dword ptr [rip+th_eff], 0
    lea rdi, [rip+jv_p5]
    xor eax, eax
    call jv_render
    test eax, eax
    jnz 10f
    cmp rdx, [rip+jv_bufn]
    jne 11f
    call jv_common
    cmp rax, rdx
    jne 11f
10: inc rbx                         # no: the model may reason unasked (1), or does as its prompt has opened it (2)
    mov [rip+dnc_plain], rbx
    jmp 12f
11: mov [rip+dnc_opened], rbx       # yes: nobody who does not ask gets any
12: mov dword ptr [rip+th_eff], 0
    call jv_kit
    pop r15
    pop r12
    pop rbx
    ret
13: pop r15
    pop r12
    pop rbx
    jmp dc_noend

# Tools: the template is given a call, with its arguments as an object and as a text, and without a system text and with one.
# Where it writes the call as one of jv_forms, with no mark in front, and shows the tools, with a system text if it does without
# one, that is dh_form: the rest of the server goes by it (zztool.s, zzmtool.s).  Else it stays 0, and a request with tools is
# refused.  With channels the form is what the template writes in one of them (hy_learn), and hy_single says whether it writes one call
# of an answer alone.  Clobbers all caller-saved registers.
jv_kit:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov qword ptr [rip+dh_form], 1  # (so that there is the role "tool": dc_role)
    xor r15d, r15d
1:  mov eax, r15d
    shr eax, 1
    mov [rip+jv_astext], rax
    mov rdi, [rip+tmp]
    lea rsi, [rip+jv_p6]
    mov ecx, JV_P6
    rep movsb
    test r15d, 1
    jnz 2f
    mov rdi, [rip+tmp]
    add rdi, jv_p6s-jv_p6
    mov ecx, JV_P6S
    mov al, ' '
    rep stosb
2:  mov rdi, [rip+tmp]
    lea rsi, [rip+jv_woffer]
    call jv_has
    jz 7f
    cmp qword ptr [rip+hy_on], 0    # calls in a channel: the form is in the template's own words
    je 25f
    call hy_learn
    jz 7f
    lea r12, [rip+hy_form]
    jmp 4f
25: lea r12, [rip+jv_forms]
3:  lea rsi, [r12+2]
    mov rdi, r13
    mov rdx, r14
    call jv_in
    jnz 4f
    mov rsi, r12
    call cstr_len
    lea r12, [r12+rdx+1]
    cmp byte ptr [r12], 0
    jne 3b
7:  inc r15d
    cmp r15d, 4
    jb 1b
    xor eax, eax
    jmp 8f
4:  mov rdi, [rip+tmp]              # in front of it nothing may stand that is not in front of an answer, too: a mark of the template
    add rdi, jv_p6c-jv_p6           # around its calls ("<tool_calls>") would be a text to the client, and stand twice in the next prompt
    lea rsi, [rip+jv_told]
    mov ecx, JV_TOLD
    rep movsb
    mov ecx, JV_P6C-JV_TOLD
    mov al, ' '
    rep stosb
    mov rdi, [rip+tmp]
    xor eax, eax
    call jv_other
    mov rdi, [rip+tmp]
    add rdi, jv_p6c-jv_p6
    lea rsi, [rip+jv_p6c]
    mov ecx, JV_P6C
    rep movsb
    cmp qword ptr [rip+jv_bufn], -1
    je 7b
    mov rdi, [rip+tmp]
    lea rsi, [r12+2]
    call jv_has
    jz 7b
    mov rbx, rax
    lea rsi, [r12+2]
    call cstr_len
    sub rbx, rdx                    # rbx = the begin of the call
    mov rsi, r13
    mov rdx, r14
    call jv_common
    add rax, r13
41: cmp rax, rbx
    jae 5f
    cmp byte ptr [rax], ' '
    ja 7b
    inc rax
    jmp 41b
5:  test r15d, 1
    jnz 55f
    mov rdi, [rip+tmp]              # with a system text, too: both are there, and the call?
    add rdi, jv_p6s-jv_p6
    lea rsi, [rip+jv_p6s]
    mov ecx, JV_P6S
    rep movsb
    mov rdi, [rip+tmp]
    lea rsi, [rip+jv_wsys]
    call jv_has
    jz 6f
    lea rsi, [rip+jv_woffer]
    mov rdi, r13
    mov rdx, r14
    call jv_in
    jz 6f
    lea rsi, [r12+2]
    mov rdi, r13
    mov rdx, r14
    call jv_in
    jnz 55f
6:  xor eax, eax
    jmp 8f
55: movzx eax, byte ptr [r12+1]
    sub eax, '0'
    mov [rip+mt_kind], rax
    movzx eax, byte ptr [r12]
    sub eax, '0'
    mov [rip+dh_form], rax
    mov ecx, r15d                   # (only behind a system text: then a request without one would lose its tools)
    and ecx, 1
    mov [rip+dh_own], rcx
    cmp qword ptr [rip+hy_on], 0
    je 56f
    lea rdi, [rip+hy_p7]            # does it write a second call?
    lea rsi, [rip+hy_wother]
    call jv_has
    jnz 9f
    mov qword ptr [rip+hy_single], 1
    jmp 9f
56: sub eax, 7                      # 7 to 9, Mistral's: does it take a longer id?
    cmp eax, 2
    ja 9f
    mov rdi, [rip+tmp]
    add rdi, jv_p6i-jv_p6
    lea rsi, [rip+jv_longer]
    mov ecx, JV_LONGER
    rep movsb
    mov rdi, [rip+tmp]
    add rdi, jv_p6j-jv_p6
    lea rsi, [rip+jv_longer]
    mov ecx, JV_LONGER
    rep movsb
    mov rdi, [rip+tmp]
    xor eax, eax
    call jv_render
    mov eax, eax
    mov [rip+jv_nine], rax
    jmp 9f
8:  mov [rip+dh_form], rax
9:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

# rsi = the key of a token in the file -> rax, rdx = its text as a value.  Clobbers all caller-saved registers.
jv_name:
    call dn_tokid
    xor edx, edx
    cmp rax, -1
    je 1f
    mov edi, eax
    call tok_piece
    xchg rax, rdx
    jmp 2f
1:  xor eax, eax
    mov rdx, [rip+jj_t]             # (an empty text has an address, too)
2:  shl rax, 8
    or rax, V_STR
    ret

# Has the prompt of the request rdi the word rsi?  -> the flag Z when not; rax = behind it, rdx = the bytes from there on;
# r13, r14 = the prompt.  Clobbers all caller-saved registers.
jv_has:
    push rsi
    xor eax, eax
    call jv_render
    mov r13, rsi
    mov r14, rdx
    mov rdi, rsi
    pop rsi
    test eax, eax
    jz jv_in
    xor eax, eax
    ret
# The same of the rdx bytes at rdi -> the flag Z, rax and rdx.  Clobbers rcx, rdi, rsi.
jv_in:
    push rbx
    mov rbx, rsi
    add rdx, rdi                    # rdi .. rdx = what is left
1:  cmp rdi, rdx
    jae 8f
    xor ecx, ecx
2:  mov al, [rbx+rcx]
    test al, al
    jz 5f
    lea rsi, [rdi+rcx]
    cmp rsi, rdx
    jae 8f
    cmp al, [rsi]
    jne 3f
    inc rcx
    jmp 2b
3:  inc rdi
    jmp 1b
5:  lea rax, [rdi+rcx]
    sub rdx, rax
    test rsp, rsp
    jmp 9f
8:  xor eax, eax
9:  pop rbx
    ret

# ---- the variables ----

# The request rdi (a decision: 0) with jv_what = eax -> eax, rsi and rdx as jj_with.  Clobbers all caller-saved registers.
jv_render:
    mov [rip+jv_what], rax
    lea rsi, [rip+jv_vars]
    jmp jj_with

# The same into jv_buf, jv_bufn bytes (-1: refused), as far as it holds it.  -> eax = 1: refused, and rsi, rdx as jj_with.
# Clobbers all caller-saved registers.
jv_other:
    call jv_render
    mov qword ptr [rip+jv_bufn], -1
    test eax, eax
    jnz 1f
    mov ecx, JV_MOST
    cmp rdx, rcx
    cmova rdx, rcx
    mov [rip+jv_bufn], rdx
    mov rdi, [rip+jv_buf]
    mov rcx, rdx
    rep movsb
1:  ret

# The bytes that the rdx at rsi begin with as those of jv_buf do -> rax.  Clobbers rcx, rdi.
jv_common:
    xor eax, eax
    mov rdi, [rip+jv_buf]
1:  cmp rax, rdx
    jae 2f
    cmp rax, [rip+jv_bufn]
    jge 2f
    mov cl, [rsi+rax]
    cmp cl, [rdi+rax]
    jne 2f
    inc rax
    jmp 1b
2:  ret

# The variable of the name rsi, edx its bytes = rax, r8.  Clobbers all caller-saved registers.
jv_set:
    push rax
    push r8
    call jr_find
    mov rdi, rax
    pop rdx
    pop rax
    test rdi, rdi
    jnz jj_set                      # (0: the template does not ask for it)
    ret

# From jj_with: rdi = the request.  May clobber every register but rsp.
jv_vars:
    mov [rip+jv_doc], rdi
    cmp qword ptr [rip+jv_what], 2
    jne 1f
    call jv_asked
    jmp 12f
1:  call jv_thinking
    call jv_known_by                # first what the client names, then the server's, which counts
    call jv_talk
    mov rax, [rip+dnc_think]        # but whether to reason is the client's to say where no token parts the reasoning from the
    or rax, [rip+jc_on]             # answer: all that such a model writes is the answer
    or rax, [rip+tc_force]
    jz 2f
12: call jv_thinking
2:  mov rax, [rip+jv_n]
    shl rax, 8
    or rax, V_LIST
    mov r8, [rip+jv_msgs]
    lea rsi, [rip+jv_messages]
    mov edx, 8
    call jv_set
    call jv_offer
    lea rsi, [rip+jv_tools]
    mov edx, 5
    call jv_set
    mov eax, V_BOOL
    mov r8d, 1
    lea rsi, [rip+jv_begin]
    mov edx, 21
    call jv_set
    mov rax, [rip+jv_bos]
    mov r8, [rip+jv_bos+8]
    lea rsi, [rip+jv_nbos]
    mov edx, 9
    call jv_set
    mov rax, [rip+jv_eos]
    mov r8, [rip+jv_eos+8]
    lea rsi, [rip+jv_neos]
    mov edx, 9
    jmp jv_set

# Is reasoning asked for: enable_thinking, and "thinking", the name that Granite's and DeepSeek's templates have for it.
# Clobbers all caller-saved registers.
jv_thinking:
    call 1f
    lea rsi, [rip+jv_think]
    mov edx, 15
    call jv_set
    call 1f
    lea rsi, [rip+jv_nthink]
    mov edx, 8
    jmp jv_set
1:  xor r8d, r8d
    mov eax, V_BOOL
    cmp qword ptr [rip+jv_unasked], 0
    jne 2f
    cmp dword ptr [rip+th_eff], 0
    setne r8b
2:  ret

# The tools of the request -> rax, r8: none in a decision and where the list is empty.  A tool stands there as
# it was sent, or as {"type": "function", "function": ...} when it lacks one of the two or is the function alone; what is no
# object is none.  Clobbers all caller-saved
# registers.
jv_offer:
    cmp qword ptr [rip+jv_what], 2
    je 9f
    mov rsi, [rip+jv_doc]
    lea rdi, [rip+k_tools]
    call js_get
    mov rsi, rax
    call js_first
    test rax, rax
    jz 9f
    push rbx
    push r12
    push r13
    push r14
    mov rbx, rax
    call jv_count
    mov r12, rax                    # the list
    xor r13d, r13d                  # and how many are in it
1:  cmp byte ptr [rbx], '{'
    jne 3f
    mov rsi, rbx
    lea rdi, [rip+k_function]
    call js_get
    test rax, rax
    jz 15f
    push rax
    mov rsi, rbx
    lea rdi, [rip+jv_type]
    call js_get
    test rax, rax
    jz 14f
    mov rsi, rax
    lea rdi, [rip+k_function]
    call js_is_str
    jne 14f
    pop rax
    mov rsi, rbx
    call jj_json
    mov r14, rdx
    jmp 2f
14: pop rsi
    jmp 16f
15: mov rsi, rbx
16: call jj_json
    push rax
    push rdx
    mov edi, 64
    call jj_alloc
    mov r14, rax
    mov rdi, rax
    mov eax, 8 << 8 | V_STR
    lea r8, [rip+jv_nfn]
    lea rsi, [rip+jv_type]
    mov edx, 4
    call jv_two
    pop r8
    pop rax
    lea rsi, [rip+jv_nfn]
    mov edx, 8
    call jv_two
    mov eax, 2 << 8 | V_MAP
2:  mov rcx, r13
    shl rcx, 4
    mov [r12+rcx], rax
    mov [r12+rcx+8], r14
    inc r13
3:  mov rsi, rbx
    call js_next
    mov rbx, rax
    test rax, rax
    jnz 1b
    mov rax, r13
    mov r8, r12
    pop r14
    pop r13
    pop r12
    pop rbx
    shl rax, 8
    jz 9f
    or rax, V_LIST
    ret
9:  mov eax, V_NONE
    xor r8d, r8d
    ret

# rax = the first element of a list in the request -> rax = room for as many values.  Clobbers all caller-saved registers.
jv_count:
    push rbx
    xor ebx, ebx
1:  inc rbx
    mov rsi, rax
    call js_next
    test rax, rax
    jnz 1b
    mov rdi, rbx
    pop rbx
    shl rdi, 4
    jmp jj_alloc

# The members of chat_template_kwargs, and reasoning_effort in a word that the template has.  May clobber every register but
# rsp.
jv_known_by:
    mov rsi, [rip+jv_doc]
    lea rdi, [rip+jv_kwargs]
    call js_get
    test rax, rax
    jz 3f
    cmp byte ptr [rax], '{'
    jne 3f
    mov rsi, rax
    call js_obj_first
2:  mov rbx, rax                    # rbx = a key
    test rax, rax
    jz 3f
    mov rsi, rax
    call jj_json
    mov rsi, rdx
    mov rdx, rax                    # (a key is a text)
    shr rdx, 8
    call jr_find                    # (only what the template asks for is made into a value)
    mov r12, rax
    mov rsi, rbx
    call js_obj_val
    mov rbx, rax
    test r12, r12
    jz 25f
    mov rsi, rax
    call jj_json
    mov rdi, r12
    call jj_set
25: mov rsi, rbx
    call js_obj_next
    jmp 2b

3:  lea rsi, [rip+jv_effort]
    mov edx, 16
    call jr_find
    test rax, rax
    jz 9f                           # (nobody asks)
    mov r13, rax
    xor ebx, ebx                    # rbx = the word in th_tab, as req_think (chat.s) finds it: the last place that has one
    mov rsi, [rip+jv_doc]
    lea rdi, [rip+jv_reasons]
    call js_get
    lea rdi, [rip+jv_nested]
    call jv_word
    mov rax, [rip+jv_doc]
    lea rdi, [rip+jv_effort]
    call jv_word
    mov rsi, [rip+jv_doc]
    lea rdi, [rip+jv_kwargs]
    call js_get
    lea rdi, [rip+jv_effort]
    call jv_word
    mov rdi, [rip+dnc_think]        # 0: where no token parts the reasoning from the answer nobody but the template knows of it
    or rdi, [rip+jc_on]
    or rdi, [rip+tc_force]
    test rbx, rbx
    jnz 32f
    test rdi, rdi
    jz 9f                           # (what the client has under this name stays)
31: xor eax, eax                    # V_UNDEF: nothing said, nothing that is known, or no reasoning for which it would count
    jmp 8f
32: cmp byte ptr [rbx], 0           # (the word for no reasoning)
    je 4f
    cmp dword ptr [rip+th_eff], 0
    jne 4f
    test rdi, rdi
    jnz 31b
4:  lea rsi, [rbx+1]
    call jv_quoted
    jz 6f
    movzx ecx, byte ptr [rbx]       # the template has not this one: the next that it has, and no word for none
    xor eax, eax
    test ecx, ecx
    jz 8f
    lea rsi, [rip+jv_low]
    cmp ecx, 1
    je 5f
    cmp byte ptr [rbx+1], 'm'       # (medium and max)
    jne 41f
    cmp ecx, 2
    je 42f
41: lea rsi, [rip+jv_xhigh]
    call jv_quoted
    jz 6f
42: lea rsi, [rip+jv_high]
5:  call jv_quoted
    jz 6f
    lea rsi, [rbx+1]                # (and has no other one: it writes the word as it is, or has no use for it)
6:  mov r12, rsi
    call cstr_len
    mov rax, rdx
    shl rax, 8
    or rax, V_STR
    mov rdx, r12
8:  mov rdi, r13
    jmp jj_set
9:  ret

# The word of the member rdi of the object rax (0: there is none) -> rbx = its row in th_tab; when it is none of them, rbx stays.
# Clobbers rax, rcx, rdx, rsi, rdi, r8, r9.
jv_word:
    test rax, rax
    jz 9f
    cmp byte ptr [rax], '{'
    jne 9f
    mov rsi, rax
    call js_get
    test rax, rax
    jz 9f
    mov rsi, rax
    lea r8, [rip+th_tab]
1:  cmp byte ptr [r8], 0xff
    je 9f
    lea rdi, [r8+1]
    call js_is_str
    je 3f
    inc r8
2:  inc r8
    cmp byte ptr [r8-1], 0
    jne 2b
    jmp 1b
3:  mov rbx, r8
9:  ret

# Stands the word rsi in quotes in the template?  -> ZF set: it does.  Keeps rsi; clobbers rax, rcx, rdx, rdi, r8.
jv_quoted:
    call cstr_len
    mov rdi, [rip+jv_tpl]
    mov r8, [rip+jv_tpl+8]
    sub r8, rdx
    sub r8, 2                       # r8 = the places it may begin at
1:  js 8f
    mov al, [rdi]
    cmp al, '"'
    je 2f
    cmp al, 39
    jne 4f
2:  cmp [rdi+rdx+1], al
    jne 4f
    xor ecx, ecx
3:  mov al, [rsi+rcx]
    cmp al, [rdi+rcx+1]
    jne 4f
    inc rcx
    cmp rcx, rdx
    jb 3b
    cmp eax, eax
    ret
4:  inc rdi
    dec r8
    jmp 1b
8:  test rsp, rsp
    ret

# The messages of the request -> jv_msgs, jv_n.  May clobber every register but rsp.
jv_talk:
    xor eax, eax
    mov [rip+jv_n], rax
    mov [rip+jv_sys], rax
    call jv_first
    mov ebx, 3                      # as many as there are, and three
1:  test rax, rax
    jz 2f
    inc rbx
    mov rsi, rax
    call js_next
    jmp 1b
2:  mov rdi, rbx
    shl rdi, 4
    call jj_alloc
    mov [rip+jv_msgs], rax

    xor r12d, r12d                  # which of jv_way's bits does it ask for?
    xor r13d, r13d                  # r13 = the system texts in front, -1 behind them
    call jv_first
    mov rbx, rax
21: test rbx, rbx
    jz 25f
    call dc_role
    jnz 23f
    or r12d, JV_USER
    test r13, r13
    js 22f
    inc r13
    cmp r13, 2
    jb 24f
    or r12d, JV_SECOND
    jmp 24f
22: or r12d, JV_LATE
    jmp 24f
23: mov r13, -1
24: mov rsi, rbx
    call js_next
    mov rbx, rax
    jmp 21b
25: and r12, [rip+jv_way]
    mov [rip+jv_one], r12
    jz 6f                           # the system texts as one
    mov r12, [rip+jj_op]
    xor r13d, r13d                  # 1: there is one
    call jv_first
    mov rbx, rax
3:  test rbx, rbx
    jz 5f
    call dc_role
    jnz 4f
    test r13d, r13d
    jz 35f
    lea rsi, [rip+jv_blank]         # an empty line between them, in a question a line feed, as in the forms of zzplain.s
    mov edx, 2
    test qword ptr [rip+jv_one], JV_USER
    jz 34f
    dec edx
34: call jj_out
35: mov r13d, 1
    call jv_said
    call jj_outv
4:  mov rsi, rbx
    call js_next
    mov rbx, rax
    jmp 3b
5:  test r13d, r13d
    jz 6f
    mov rdi, r12
    call jj_take
    mov [rip+jv_sys], rax
    mov [rip+jv_sys+8], rdx
    test qword ptr [rip+jv_one], JV_USER
    jnz 55f
    call jv_opens                   # they are the first message,
    jmp 6f
55: call jv_first                   # or a question when there is none
    mov rbx, rax
56: test rbx, rbx
    jz 57f
    call dc_role
    cmp eax, 1
    je 6f
    mov rsi, rbx
    call js_next
    mov rbx, rax
    jmp 56b
57: call jv_opens

6:  call jv_first
    mov rbx, rax
7:  test rbx, rbx
    jz 9f
    call dc_role
    mov r12d, eax
    jnz 71f
    cmp qword ptr [rip+jv_one], 0
    jne 8f
71: call jv_said
    cmp r12d, 1
    jne 72f
    test qword ptr [rip+jv_one], JV_USER
    jz 72f
    cmp qword ptr [rip+jv_sys], 0
    je 72f
    push rax                        # the system texts, a line feed, the question
    push rdx
    push qword ptr [rip+jj_op]
    mov rax, [rip+jv_sys]
    mov rdx, [rip+jv_sys+8]
    call jj_outv
    lea rsi, [rip+jv_blank]
    mov edx, 1
    call jj_out
    pop rdi
    pop rdx
    pop rax
    push rdi
    call jj_outv
    pop rdi
    call jj_take
    mov qword ptr [rip+jv_sys], 0
72: mov ecx, r12d
    call jv_add
    cmp r12d, 2
    ja 73f
    jb 8f
    call jv_called
    mov rsi, rbx                    # the reasoning of an answer
    lea rdi, [rip+jv_reason]
    call js_get
    test rax, rax
    jz 8f
    cmp byte ptr [rax], '"'
    jne 8f
    mov rsi, rax
    call jj_json
    mov r8, rdx
    lea rsi, [rip+jv_reason]
    mov edx, 17
    call jv_pair
    cmp qword ptr [rip+hy_on], 0
    je 8f
    mov rcx, [rip+jv_n]             # templates with channels have another name for it, "thinking", and refuse it beside the text of a
    shl rcx, 4                      # message with calls
    add rcx, [rip+jv_msgs]
    mov rdx, [rcx-8]                # its pairs, and how many
    mov rcx, [rcx-16]
    shr rcx, 8
    cmp rcx, 4                      # (role, content, tool_calls, reasoning_content)
    jb 725f
    cmp qword ptr [rdx+48], 256     # (V_STR and 256 for each byte)
    jae 8f
725: shl rcx, 5
    mov rax, [rdx+rcx-16]
    mov r8, [rdx+rcx-8]
    lea rsi, [rip+jv_nthink]
    mov edx, 8
    call jv_pair
    jmp 8f
73: mov rsi, rbx                    # what a tool gave: which call it was, and which tool
    lea rdi, [rip+jv_kcallid]
    call jv_ident
    jz 74f
    mov r8, rdx
    lea rsi, [rip+jv_kcallid]
    mov edx, 12
    call jv_pair
74: mov rsi, rbx
    lea rdi, [rip+k_name]
    call js_get
    test rax, rax
    jz 8f
    cmp byte ptr [rax], '"'
    jne 8f
    call jv_value
    mov r8, rdx
    lea rsi, [rip+jv_nname]
    mov edx, 4
    call jv_pair
8:  mov rsi, rbx
    call js_next
    mov rbx, rax
    jmp 7b
9:  cmp qword ptr [rip+jv_what], 1
    jne 10f
    mov eax, 1 << 8 | V_STR
    lea rdx, [rip+jv_a]
    mov ecx, 2
    call jv_add
    mov eax, 1 << 8 | V_STR
    lea rdx, [rip+jv_b]
    mov ecx, 1
    jmp jv_add
10: ret

# The first message of the request -> rax, 0 = none.  Clobbers rcx, rdx, rsi, rdi, r8, r9.
jv_first:
    mov rsi, [rip+jv_doc]
    lea rdi, [rip+jv_messages]
    call js_get
    mov rsi, rax
    jmp js_first

# jv_sys as a message: of the system, or with JV_USER a question.  Clobbers all caller-saved registers.
jv_opens:
    mov rax, [rip+jv_sys]
    mov rdx, [rip+jv_sys+8]
    xor ecx, ecx
    cmp qword ptr [rip+jv_way], JV_USER
    sete cl
# A message of the role ecx (as dc_role has them) with the text rax, rdx.  Clobbers all caller-saved registers.
jv_add:
    push rax
    push rdx
    push rcx
    mov edi, 160                    # room for five pairs
    call jj_alloc
    mov rdi, rax
    pop rcx
    mov eax, 4 << 8 | V_STR
    mov [rdi], rax
    lea rax, [rip+jv_role]
    mov [rdi+8], rax
    mov eax, 6 << 8 | V_STR
    lea rdx, [rip+jv_system]
    test ecx, ecx
    jz 1f
    mov eax, 4 << 8 | V_STR
    lea rdx, [rip+jv_user]
    cmp ecx, 1
    je 1f
    mov eax, 9 << 8 | V_STR
    lea rdx, [rip+jv_asst]
    cmp ecx, 2
    je 1f
    mov eax, 4 << 8 | V_STR
    lea rdx, [rip+jv_ntool]
1:  mov [rdi+16], rax
    mov [rdi+24], rdx
    mov eax, 7 << 8 | V_STR
    mov [rdi+32], rax
    lea rax, [rip+jv_content]
    mov [rdi+40], rax
    pop rdx
    pop rax
    mov [rdi+48], rax
    mov [rdi+56], rdx
    mov rcx, [rip+jv_n]
    inc qword ptr [rip+jv_n]
    shl rcx, 4
    add rcx, [rip+jv_msgs]
    mov eax, 2 << 8 | V_MAP
    mov [rcx], rax
    mov [rcx+8], rdi
    ret

# The last message has one more member: the name rsi, edx its bytes, and the value rax, r8.  Clobbers rcx, rdx, rdi, r9.
jv_pair:
    mov rcx, [rip+jv_n]
    shl rcx, 4
    add rcx, [rip+jv_msgs]
    mov rdi, [rcx-16]
    shr rdi, 8
    shl rdi, 5
    add rdi, [rcx-8]
    add qword ptr [rcx-16], 1 << 8
# A pair at rdi, which moves on, of the same.  Clobbers rdx.
jv_two:
    shl rdx, 8
    or rdx, V_STR
    mov [rdi], rdx
    mov [rdi+8], rsi
    mov [rdi+16], rax
    mov [rdi+24], r8
    add rdi, 32
    ret

# The calls of the message rbx go to the last message: each with its id, its type, and the name and the arguments of its function.
# What is no object is none.  Clobbers all caller-saved registers.
jv_called:
    call dc_calls
    jnz 1f
    ret
1:  push r12
    push r13
    push r14
    push r15
    mov r12, rax
    call jv_count
    push rax
    mov r15, rax
3:  cmp byte ptr [r12], '{'
    jne 5f
    mov edi, 160                    # three pairs, and the two of the function
    call jj_alloc
    mov r14, rax
    mov eax, 2 << 8 | V_MAP
    mov [r15], rax
    mov [r15+8], r14
    mov r13, r12                    # (a call without "function" has the two itself, as in dh_calls)
    mov rsi, r12
    lea rdi, [rip+k_function]
    call js_get
    test rax, rax
    cmovnz r13, rax
    mov rsi, r12
    lea rdi, [rip+jv_kid]
    call jv_ident
    mov rdi, r14
    jz 4f
    mov r8, rdx
    add qword ptr [r15], 1 << 8
    lea rsi, [rip+jv_nid]
    mov edx, 2
    call jv_two
4:  mov eax, 8 << 8 | V_STR
    lea r8, [rip+jv_nfn]
    lea rsi, [rip+jv_type]
    mov edx, 4
    call jv_two
    mov eax, 2 << 8 | V_MAP
    lea r8, [r14+96]
    lea rsi, [rip+jv_nfn]
    mov edx, 8
    call jv_two
    mov rsi, r13
    lea rdi, [rip+k_name]
    call js_get
    call jv_value
    mov r8, rdx
    lea rdi, [r14+96]
    lea rsi, [rip+jv_nname]
    mov edx, 4
    call jv_two
    mov rsi, r13
    lea rdi, [rip+k_arguments]
    call js_get
    mov rsi, rax
    call jv_args
    mov r8, rdx
    lea rdi, [r14+128]
    lea rsi, [rip+jv_nargs]
    mov edx, 9
    call jv_two
    add r15, 16
5:  mov rsi, r12
    call js_next
    mov r12, rax
    test rax, rax
    jnz 3b
    pop r8
    mov rax, r15
    sub rax, r8
    jz 6f                           # (16 bytes for each)
    shl rax, 4
    or rax, V_LIST
    lea rsi, [rip+jv_ncalls]
    mov edx, 10
    call jv_pair
6:  pop r15
    pop r14
    pop r13
    pop r12
    ret

# The id of a call, the member rdi of the object rsi -> rax, rdx, and the flag Z when there is none.  Mistral's templates cut one, so
# there it is an empty text then; and it is the last nine characters of a longer one where the template refuses that.  Clobbers all
# caller-saved registers.
jv_ident:
    call js_get
    test rax, rax
    jz 1f
    cmp byte ptr [rax], '"'
    je 2f
1:  mov rax, [rip+dh_form]
    sub rax, 7
    cmp rax, 2
    ja 8f
    mov eax, V_STR
    mov rdx, [rip+jj_t]
    jmp 7f
2:  mov rsi, rax
    call jj_json
    cmp qword ptr [rip+jv_nine], 0
    je 7f
    mov rcx, rax
    shr rcx, 8
    lea rsi, [rdx+rcx]              # rsi goes back over nine characters
    mov ecx, 9
3:  cmp rsi, rdx
    jbe 7f
    dec rsi
    movzx edi, byte ptr [rsi]
    and edi, 0xc0
    cmp edi, 0x80
    je 3b
    dec ecx
    jnz 3b
    movzx ecx, al                   # (the kind stays)
    shr rax, 8
    add rax, rdx
    sub rax, rsi
    shl rax, 8
    or rax, rcx
    mov rdx, rsi
7:  test rsp, rsp
    ret
8:  xor eax, eax
    ret

# The value rax of the request, 0 = none -> rax, rdx, as a text: an empty one where it is none.  Clobbers all caller-saved registers.
jv_value:
    test rax, rax
    jz 1f
    mov rsi, rax
    cmp byte ptr [rsi], '"'
    je jj_json
1:  mov eax, V_STR
    mov rdx, [rip+jj_t]
    ret

# The arguments rsi of a call (0 = none) -> rax, rdx: an object, also where the client has sent it as a text, as most do; or a text,
# that of an object as JSON (jv_astext).  A text that holds no object stays one, but where a call has its parameters one by one there are none then, as
# in dh_params.  Clobbers all caller-saved registers.
jv_args:
    test rsi, rsi
    jz 5f
    cmp byte ptr [rsi], 'n'
    je 5f
    cmp byte ptr [rsi], '"'
    je 2f
    cmp qword ptr [rip+jv_astext], 0
    je 21f
    call jj_json                    # not the letters of the client: they may be no UTF-8, or a byte 0xff (jv_marks)
    jmp jj_dumped
21: cmp byte ptr [rsi], '{'
    je jj_json
    call 8f
    je 5f
    jmp jj_json
2:  cmp qword ptr [rip+jv_astext], 0
    je 24f
    call jj_json
    mov rcx, rax
    shr rcx, 8
    mov rsi, rdx
22: test rcx, rcx                   # a text of nothing: no arguments
    jz 7f
    cmp byte ptr [rsi], ' '
    ja 23f
    inc rsi
    dec rcx
    jmp 22b
23: ret
24: push rsi
    mov rdi, [rip+tmp]
    call js_str
    mov byte ptr [rdi], 0
    mov rsi, [rip+tmp]
    call cstr_len
    add rdx, rsi
    cmp rdx, rdi                    # (js_valid stops at a byte 0, behind which there may be more)
    jne 4f
    call js_ws
    cmp byte ptr [rsi], 0           # a text of nothing: no arguments
    je 6f
    cmp byte ptr [rsi], '{'
    jne 4f
    call js_valid
    cmp eax, 1
    jne 4f
    mov rsi, [rip+tmp]
    call jj_json
    pop rcx
    ret
4:  pop rsi
    call 8f
    jne jj_json
    jmp 5f
6:  pop rsi
5:  cmp qword ptr [rip+jv_astext], 0
    jne 7f
    mov eax, V_MAP
    mov rdx, [rip+jj_t]
    ret
7:  mov eax, 2 << 8 | V_STR
    lea rdx, [rip+jv_nothing]
    ret
8:  cmp qword ptr [rip+dh_form], 3  # has a call its parameters one by one?  -> ZF
    je 9f
    cmp qword ptr [rip+dh_form], 10
    je 9f
    cmp qword ptr [rip+dh_form], 11
9:  ret

# The text of the message rbx: a text, the texts of a list (as pb_content has them), or a value as a template writes it -> rax, rdx.  Clobbers all caller-saved
# registers.
jv_said:
    mov rsi, rbx
    lea rdi, [rip+jv_content]
    call js_get
    test rax, rax
    jz 1f
    mov rsi, rax
    mov al, [rsi]
    cmp al, '"'
    je jj_json
    cmp al, 'n'
    jne 2f
1:  mov eax, V_STR
    mov rdx, [rip+jj_t]             # (an empty text has an address, too)
    ret
2:  push r12
    push r13
    mov r13, [rip+jj_op]
    cmp al, '['
    je 3f
    call jj_json                    # (anything else as {{ }} has it)
    call jj_outv
    jmp 7f
3:  call js_first
4:  mov r12, rax
    test rax, rax
    jz 7f
    mov rsi, rax
    cmp byte ptr [rsi], '"'
    je 5f
    lea rdi, [rip+jv_type]          # a part of another type than "text" is left out
    call js_get
    test rax, rax
    jz 45f
    mov rsi, rax
    lea rdi, [rip+jv_text]
    call js_is_str
    jne 6f
45: mov rsi, r12
    lea rdi, [rip+jv_text]
    call js_get
    test rax, rax
    jz 6f
    mov rsi, rax
    cmp byte ptr [rsi], '"'
    jne 6f
5:  call jj_json
    call jj_outv
6:  mov rsi, r12
    call js_next
    jmp 4b
7:  mov rdi, r13
    call jj_take
    pop r13
    pop r12
    ret

# The two messages of a decision.  May clobber every register but rsp.
jv_asked:
    mov qword ptr [rip+jv_n], 0
    mov edi, 32
    call jj_alloc
    mov [rip+jv_msgs], rax
    mov rsi, [rip+jv_ask]
    mov rdx, [rip+jv_ask+8]
    call jj_client
    cmp qword ptr [rip+jv_way], JV_USER
    je 1f
    xor ecx, ecx
    call jv_add
    mov rsi, [rip+jv_about]
    mov rdx, [rip+jv_about+8]
    call jj_client
    mov ecx, 1
    jmp jv_add
1:  push qword ptr [rip+jj_op]
    call jj_outv
    lea rsi, [rip+jv_blank]
    mov edx, 1
    call jj_out
    mov rsi, [rip+jv_about]
    mov rdx, [rip+jv_about+8]
    call jj_client
    call jj_outv
    pop rdi
    call jj_take
    mov ecx, 1
    jmp jv_add

# ---- a prompt ----

# From dnc_prompt (zzchat.s), whose frame it has: r15 = behind the token before a text.  The prompt is written twice: with an
# answer and a question behind the conversation, and as it is.  What both begin with is what the next request has, too
# (pl_end).
jv_prompt:
    mov rax, [rip+created]
    mov [rip+jj_now], rax
    mov rdi, [rip+body]
    mov eax, 1
    call jv_other
    test eax, eax
    jz 1f
    lea rax, [rip+jx_steps]         # (a limit is one for both)
    cmp rsi, rax
    je jv_refused
1:  mov rdi, [rip+body]
    xor eax, eax
jv_write:
    call jv_render
    test eax, eax
    jnz jv_refused
    cmp rdx, JV_MOST
    ja dc_long
    mov rax, rdx
    cmp qword ptr [rip+jv_bufn], 0
    jl 1f                           # (the longer one was refused: the whole prompt)
    call jv_common
1:  add rax, rsi
    mov [rip+jv_split], rax
    cmp qword ptr [rip+dnc_bos], -1 # the token before a text is there: a template that writes it, too, does not bring a second
    je 15f
    mov rcx, [rip+jv_bos]
    shr rcx, 8
    jz 15f
    cmp rdx, rcx
    jb 15f
    cmp byte ptr [rsi+JT_SIZE], 0
    jne 15f
    mov rdi, [rip+jv_bos+8]
    xor r8d, r8d
12: mov al, [rdi+r8]
    cmp al, [rsi+r8]
    jne 15f
    inc r8
    cmp r8, rcx
    jb 12b
    add rsi, rcx
    sub rdx, rcx
15:
    mov qword ptr [rip+pl_end], 0
    call jv_marks
    cmp qword ptr [rip+pl_end], 0
    jne 2f
    mov [rip+pl_end], r15
2:  call jv_open
    call hy_open
    jmp pl_shut

# Is the last mark of the prompt up to r15 the one that opens the reasoning?  -> pl_open: 1, at the very end, or 2, with white
# space behind it, 0: no (a text that only speaks of the mark goes on behind it).
# Clobbers rax, rcx, rsi, rdi.
jv_open:
    mov rsi, [rip+pbuf]
    mov eax, [rip+id_think]
    xor edi, edi                    # rdi = behind it, 0: another one
3:  cmp rsi, r15
    jae 5f
    cmp byte ptr [rsi], 0xff
    jne 4f
    mov ecx, [rsi+1]
    add rsi, 5
    xor edi, edi
    cmp ecx, eax
    cmove rdi, rsi
    jmp 3b
4:  inc rsi
    jmp 3b
5:  xor eax, eax
    test rdi, rdi
    jz 6f
    inc eax
    cmp rdi, r15
    je 6f
    inc eax
55: cmp rdi, r15
    jae 6f
    inc rdi
    cmp byte ptr [rdi-1], ' '
    jbe 55b
    xor eax, eax
6:  mov [rip+pl_open], rax
    ret

# ---- answers with channels, as gpt-oss writes them (harmony) ----
#
#   <|start|>assistant<|channel|>analysis<|message|>REASONING<|end|><|start|>assistant<|channel|>final<|message|>TEXT<|return|>
#
# The prompt ends with "<|start|>assistant".  The reasoning goes to the client as that between <think> and </think> does, the marks
# and what stands between them to nobody.  An answer that has no analysis has no reasoning.

# From jv_tokens: rax = behind the word kqanswer in the prompt that begins at r13.  Does a text stand behind the mark of the
# channel "final", and are the marks tokens?  Then hy_on is 1.  Clobbers all caller-saved registers, and r12.
hy_begin:
    lea rsi, [rax-8-HY_TEXT]        # (8: the word)
    cmp rsi, r13
    jb 9f
    lea rdi, [rip+hy_text]
    mov ecx, HY_TEXT
    repe cmpsb
    jne 9f
    push rbx
    lea r12, [rip+hy_marks]
    xor ebx, ebx
1:  mov rsi, r12
    call cstr_len
    mov rsi, r12
    lea r12, [r12+rdx+1]
    call tok_find
    cmp rax, -1
    je 2f
    call jv_mark
    jz 2f
    mov eax, -1
2:  lea rcx, [rip+hy_ids]
    mov [rcx+rbx*4], eax
    cmp ebx, HY_END
    ja 3f
    cmp eax, -1                     # (the first four have to be there)
    je 8f
3:  inc ebx
    cmp ebx, HY_N
    jb 1b
    mov qword ptr [rip+hy_on], 1
8:  pop rbx
9:  ret

# The prompt up to r15 is there: where does its answer begin?  In a header, when "<|start|>" is the last mark, else in the text; an answer that must
# be JSON and a decision have no reasoning, so the prompt goes on up to their text, and up to the name or the arguments of a call that
# must be made (hy_must).  Clobbers all caller-saved registers.
hy_open:
    cmp qword ptr [rip+hy_on], 0
    je 9f
    mov qword ptr [rip+hy_n], 0
    mov qword ptr [rip+hy_due], 0
    mov qword ptr [rip+hy_gap], 0
    mov qword ptr [rip+hy_nn], 0
    mov qword ptr [rip+hy_st], HY_FIRST
    mov rsi, [rip+pbuf]
    mov eax, -1                     # eax = the last mark
1:  cmp rsi, r15
    jae 3f
    inc rsi
    cmp byte ptr [rsi-1], 0xff
    jne 1b
    mov eax, [rsi]
    add rsi, 4
    jmp 1b
3:  cmp eax, [rip+hy_ids+HY_START*4]
    jne 5f
    cmp qword ptr [rip+tc_force], 0
    je 4f
    cmp dword ptr [rip+id_tc], -1
    jne hy_must
4:  cmp dword ptr [rip+in_think], 0
    jne 9f
    mov eax, [rip+hy_ids+HY_CHANNEL*4]
    call pb_special
    lea rsi, [rip+hy_final]
    call pb_cstr
    mov eax, [rip+hy_ids+HY_MESSAGE*4]
    call pb_special
5:  mov qword ptr [rip+hy_st], HY_FINAL
    mov dword ptr [rip+in_think], 0
    lea rax, [rip+lit28]
    mov [rip+fl_lit], rax
9:  ret

# From dnc_next: the token eax was drawn -> eax: itself, when it is text or ends the answer; id_im_end, when the text ends with it;
# DN_NONE, when it is a mark or part of a header, or its text is dealt with here.  Clobbers all caller-saved registers.
hy_take:
    push rbx
    push r12
    mov ebx, eax
    cmp eax, [rip+hy_ids+HY_RETURN*4]
    je 7f
    cmp eax, [rip+hy_ids+HY_CALL*4]
    je 7f
    mov rcx, [rip+hy_st]
    cmp eax, [rip+hy_ids+HY_END*4]
    je 3f
    cmp eax, [rip+hy_ids+HY_START*4]
    je 4f
    cmp eax, [rip+hy_ids+HY_CHANNEL*4]
    je 41f
    cmp eax, [rip+hy_ids+HY_MESSAGE*4]
    je 5f
    lea rsi, [rip+gn_end]           # (what ends every text ends this one, too)
    mov rcx, [rip+gn_nend]
1:  dec rcx
    js 2f
    cmp [rsi+rcx*4], eax
    jne 1b
    jmp 9f
2:  mov rcx, [rip+hy_st]
    cmp rcx, HY_LOST
    je 8f
    cmp rcx, HY_HEADER
    jb 20f
    jne 6f
20: mov edi, eax                    # a word of the header, without the blanks in front of it: with some vocabularies one stands
    call tok_piece                  # behind every mark
    mov rsi, rax
    lea rdi, [rip+hy_head]
    mov rcx, [rip+hy_n]
    mov r12, rcx
21: dec rdx
    js 23f
    mov al, [rsi]
    inc rsi
    test rcx, rcx
    jnz 22f
    cmp al, ' '
    ja 22f
    cmp qword ptr [rip+hy_gap], 0
    je 21b
    mov qword ptr [rip+hy_gap], 2
    jmp 21b
22: cmp rcx, HY_HEAD
    jae 23f
    mov [rdi+rcx], al
    inc rcx
    mov [rip+hy_n], rcx
    jmp 21b
23: cmp qword ptr [rip+hy_st], HY_FIRST
    jne 8f
    lea rsi, [rip+hy_to]            # an answer that begins with no mark, nor with whom it is for, has no parts: all of it is text
    xor edx, edx
24: cmp rdx, rcx
    jae 26f
    mov al, [rdi+rdx]
    cmp al, [rsi+rdx]
    jne 25f
    inc rdx
    cmp rdx, 3
    jb 24b
    mov qword ptr [rip+hy_st], HY_HEADER
    jmp 8f
25: mov [rip+hy_n], r12             # what was held of it, and this token: without the white space in front of the whole
    call hy_plain
    mov edi, ebx
    call tok_piece
    mov rsi, rax
    mov rcx, rdx
    test r12, r12
    jnz 64f
251: test rcx, rcx
    jz 64f
    cmp byte ptr [rsi], ' '
    ja 64f
    inc rsi
    dec rcx
    jmp 251b
26: mov rax, [rip+n_new]            # it may still become that; not when this is the last token of the answer
    inc rax
    cmp rax, [rip+max_new]
    jb 8f
    call hy_rest
    jmp 8f

3:  cmp rcx, HY_FINAL
    je 7f
    cmp rcx, HY_FIRST               # (behind a text that is held it is its end, too)
    jne 4f
    cmp qword ptr [rip+hy_n], 0
    jne 7f
4:  call hy_shut                    # (the arguments of a call end)
    mov qword ptr [rip+hy_gap], 0
    mov qword ptr [rip+hy_nn], 0
    jmp 42f
41: call hy_shut
    mov qword ptr [rip+hy_gap], 1
    cmp qword ptr [rip+hy_st], HY_HEADER
    je 411f
    mov qword ptr [rip+hy_nn], 0    # (a header without a role, behind the arguments of a call)
    jmp 42f
411:
    call hy_whom                    # (the header may say here whom it is for)
42: call hy_rest                    # (what is held was text)
    mov qword ptr [rip+hy_st], HY_HEADER
    mov qword ptr [rip+hy_n], 0
    jmp 8f

5:  call hy_rest
    mov rcx, [rip+hy_st]
    cmp rcx, HY_HEADER              # behind the header: which channel?
    ja 8f
    cmp qword ptr [rip+hy_nn], 0    # or is it a call?
    jne 57f
    call hy_whom
    cmp qword ptr [rip+hy_nn], 0
    jne 57f
    lea rdi, [rip+hy_ids+HY_MESSAGE*4+4]
    xor r12d, r12d                  # r12 = what is to be done with the begin of the text: the blank that the tokenizer puts
    call sp_marked                  # behind a mark is not of it
    je 50f
    cmp qword ptr [rip+hy_gap], 2
    jne 51f
50: mov r12d, HY_BLANK
51: mov rax, [rip+ct_p]             # and a second part of a kind begins behind an empty line
    cmp rax, [rip+ct_split]
    je 52f
    or r12d, HY_LINE
52: mov ecx, 8
    cmp [rip+hy_n], rcx
    jb 53f
    lea rsi, [rip+hy_head]
    lea rdi, [rip+hy_analysis]
    repe cmpsb
    jne 53f
    mov ecx, HY_LOST                # reasoning behind a text has no place: it is left out
    cmp dword ptr [rip+in_think], 0
    je 56f
    mov ecx, HY_ANALYSIS
    test r12d, HY_LINE              # (the white space in front of the first is left out by tk_pre)
    jnz 56f
    xor r12d, r12d
    jmp 56f
53: mov ecx, HY_FINAL
    cmp qword ptr [rip+hy_n], 0
    je 55f
    cmp byte ptr [rip+hy_head], 'c' # commentary, a text in front of others: more follows
    jne 55f
    mov ecx, HY_COMMENT
55: cmp dword ptr [rip+in_think], 0
    je 56f
    mov [rip+hy_st], rcx
    call th_end
    mov dword ptr [rip+in_think], 0
    mov rcx, [rip+hy_st]
    and r12d, HY_BLANK
56: mov [rip+hy_st], rcx
    mov [rip+hy_due], r12
    jmp 8f

57: mov qword ptr [rip+hy_st], HY_ARGS
    mov qword ptr [rip+hy_due], 0
    mov eax, [rip+id_tc]            # to take_token the call begins here (it ends the reasoning), with the name in front of its arguments
    call take_token
    call hy_cap
    jmp 8f

6:  mov r12, [rip+hy_due]           # text
    test r12, r12
    jz 9f
    mov edi, ebx                    # the first of a part
    call tok_piece
    mov rsi, rax
    test r12d, HY_BLANK
    jz 61f
    and qword ptr [rip+hy_due], HY_LINE
    test rdx, rdx
    jz 8f
    cmp byte ptr [rsi], ' '
    jne 61f
    inc rsi
    dec rdx
61: test rdx, rdx
    jz 8f
    mov qword ptr [rip+hy_due], 0
    mov rbx, rsi
    test r12d, HY_LINE
    mov r12, rdx                    # rbx, r12 = its text
    jz 63f
    lea rsi, [rip+jv_blank]
    mov ecx, 2
    cmp qword ptr [rip+hy_st], HY_ANALYSIS
    jne 62f
    call tk_put
    jmp 63f
62: call tk_text                    # (a stop string may be there)
63: mov rsi, rbx
    mov rcx, r12
    cmp qword ptr [rip+hy_st], HY_ANALYSIS
    jne 64f
    call tk_put
    call fl_reason
    jmp 8f
64: call tk_add
8:  mov ebx, DN_NONE
    jmp 9f
7:  mov ebx, [rip+id_im_end]
9:  mov eax, ebx
    pop r12
    pop rbx
    ret

# From dnc_rest, the answer has ended, and from hy_take, a mark follows: what is held of an answer that began with no mark is text.  hy_plain: so it is, and what
# follows.  Clobber all caller-saved registers.
hy_rest:
    cmp qword ptr [rip+hy_st], HY_FIRST
    jne 9f
    cmp qword ptr [rip+hy_n], 0
    je 9f
hy_plain:
    mov qword ptr [rip+hy_st], HY_FINAL
    call th_end
    mov dword ptr [rip+in_think], 0
    lea rsi, [rip+hy_head]
    mov rcx, [rip+hy_n]
    jmp tk_add
9:  ret

# ---- calls in a channel (D160) ----
#
#   <|start|>assistant to=functions.NAME<|channel|>commentary <|constrain|> json<|message|>{...}<|call|>
#
# "to=" may stand behind the name of the channel, too, and "<|constrain|>" may be missing.  Another call follows behind "<|end|>" in
# the place of "<|call|>".  The header is read here.  What stands behind it goes to the client as a call of the form 9 of zzmtool.s:
# NAME[ARGS]{...}.  To the code that knows one token which opens a call that is "<|call|>", which an answer has at its end alone.

# In jv_kit: r13, r14 = a prompt with the call.  Is it written so?  -> the flag Z when not; else hy_form, hy_pre and hy_post.
# Clobbers all caller-saved registers.
hy_learn:
    push rbx
    push r12
    push r15
    cmp dword ptr [rip+hy_ids+HY_CALL*4], -1
    je 8f
    lea rax, [r13+r14-1]            # the prompt has to end in a header: a call begins there
2:  dec rax
    cmp rax, r13
    jb 8f
    cmp word ptr [rax], 0x7c3c      # "<|"
    jne 2b
    mov rsi, rax
    lea rdi, [rip+hy_marks]         # <|start|>
    mov ecx, 9
    repe cmpsb
    jne 8f
    lea rsi, [rip+hy_kname]
    mov rdi, r13
    mov rdx, r14
    call jv_in
    jz 8f
    mov rbx, rax                    # rbx = behind the name
    lea r12, [rax-7]                # r12 = the end of "to=functions"
    mov r15, r12                    # r15 = behind the role
1:  dec r15
    lea rax, [r15-9]
    cmp rax, r13
    jb 8f
    mov rsi, rax
    lea rdi, [rip+hy_role]
    mov ecx, 9
    repe cmpsb
    jne 1b
    mov rax, r12
    sub rax, r15
    cmp rax, HY_PRE
    jae 8f
    lea rsi, [rip+hy_kcall]
    mov rdi, rbx
    lea rdx, [r13+r14]
    sub rdx, rbx
    call jv_in
    jz 8f
    push rax                        # behind the call
    lea rsi, [rip+hy_kcall]
    call cstr_len
    pop rax
    mov rcx, rax
    sub rcx, rdx
    sub rcx, rbx                    # rcx = the bytes between the name and the arguments
    cmp rcx, HY_POST
    jae 8f
    cmp rcx, HY_KMESS
    jb 8f
    lea rdi, [rip+hy_form]
    mov word ptr [rdi], 0x3039      # "90"
    add rdi, 2
    mov rsi, r15
    mov rdx, rcx
    mov rcx, rax
    sub rcx, r15
    rep movsb
    mov byte ptr [rdi], 0
    lea rdi, [rip+hy_pre]
    mov rsi, r15
    mov rcx, r12
    sub rcx, r15
    rep movsb
    mov byte ptr [rdi], 0
    lea rdi, [rip+hy_post]
    mov rsi, rbx
    mov rcx, rdx
    rep movsb
    mov byte ptr [rdi], 0
    lea rsi, [rdi-HY_KMESS]
    lea rdi, [rip+hy_kmess]
    mov ecx, HY_KMESS
    repe cmpsb
    jne 8f
    or eax, 1
    jmp 9f
8:  xor eax, eax
9:  pop r15
    pop r12
    pop rbx
    ret

# In mt_start, in the place of the marks of Mistral's.  Clobbers rax, rcx, rdi.
hy_start:
    mov dword ptr [rip+dh_etc], -1
    lea rdi, [rip+mt_marks]
    mov rax, -1
    mov ecx, 8
    rep stosq
    mov eax, [rip+hy_ids+HY_CALL*4]
    mov [rip+dh_tc], eax
    ret

# From hy_open: a call must be made.  The prompt goes on with its header as the template writes it: up to "to=functions", or, where the
# function is named, up to the arguments.  As hy_open.
hy_must:
    mov dword ptr [rip+in_think], 0
    lea rax, [rip+lit28]
    mov [rip+fl_lit], rax
    lea rsi, [rip+hy_pre]
    call hy_puts
    cmp qword ptr [rip+tc_force], 2
    jne 1f
    call hy_named
    jz 1f
    lea rsi, [rip+hy_dot]
    call pb_cstr
    lea rsi, [rip+hy_name]
    call pb_cstr
    lea rsi, [rip+hy_post]
    call hy_puts
    mov qword ptr [rip+hy_st], HY_ARGS
    ret
1:  mov qword ptr [rip+hy_nn], 0
    lea rdi, [rip+hy_head]          # what is read already
    lea rsi, [rip+hy_ofn]
    mov ecx, 12
    mov [rip+hy_n], rcx
    rep movsb
    mov qword ptr [rip+hy_st], HY_HEADER
    ret

# The name in tool_choice -> hy_name, closed by a 0, and hy_nn; the flag Z when there is none that a header can have.  Clobbers all
# caller-saved registers.
hy_named:
    mov rsi, [rip+body]
    lea rdi, [rip+k_tool_choice]
    call js_get
    mov rsi, rax
    test rax, rax
    jz 8f
    lea rdi, [rip+k_function]
    call js_get
    mov rsi, rax
    test rax, rax
    jz 8f
    lea rdi, [rip+k_name]
    call js_get
    test rax, rax
    jz 8f
    cmp byte ptr [rax], '"'
    jne 8f
    push rax
    mov rsi, rax
    call js_skip
    pop rsi
    sub rax, rsi
    cmp rax, HY_HEAD
    jae 8f
    lea rdi, [rip+hy_name]
    call js_str
    mov byte ptr [rdi], 0
    lea rsi, [rip+hy_name]
    mov rcx, rdi
    sub rcx, rsi
    mov [rip+hy_nn], rcx
1:  test rcx, rcx
    jz 7f
    mov al, [rsi]
    inc rsi
    dec rcx
    cmp al, ' '                     # (a byte 0, too)
    jbe 8f
    cmp al, '<'
    je 8f
    cmp al, '['
    je 8f
    cmp al, 0xff                    # (a mark to prompt_tokens)
    je 8f
    jmp 1b
7:  cmp qword ptr [rip+hy_nn], 0
    ret
8:  xor eax, eax
    ret

# The text rsi, closed by a 0, to the prompt, with its marks as tokens.  A "<|channel|>" in it is one of the header that follows.
# Clobbers rax, rcx, rdx, rsi, rdi, r8.
hy_puts:
    call pb_guard
    mov al, [rsi]
    test al, al
    jz 9f
    cmp al, '<'
    jne 5f
    xor edx, edx
    lea rdi, [rip+hy_marks]
1:  xor ecx, ecx
2:  mov al, [rdi+rcx]
    test al, al
    jz 3f
    inc rcx
    cmp al, [rsi+rcx-1]
    je 2b
21: mov al, [rdi+rcx]               # another one: to the end of its text
    inc rcx
    test al, al
    jnz 21b
    add rdi, rcx
22: inc edx
    cmp edx, HY_N
    jb 1b
    jmp 5f
3:  lea r8, [rip+hy_ids]
    mov eax, [r8+rdx*4]
    lea rdi, [rdi+rcx+1]
    cmp eax, -1                     # (no token: it is text)
    je 22b
    add rsi, rcx
    cmp edx, HY_CHANNEL
    jne 4f
    mov qword ptr [rip+hy_gap], 1
4:  call pb_special
    jmp hy_puts
5:  mov al, [rsi]
    mov [r15], al
    inc rsi
    inc r15
    jmp hy_puts
9:  ret

# In dh_force: the prompt ends as hy_must has left it.  The reader of the grammar and the text of the call are behind it -> rax = n_ids.
# Clobbers all caller-saved registers.
hy_forced:
    cmp dword ptr [rip+id_tc], -1
    je 9f
    lea r8, [rip+tg_st]
    cmp qword ptr [rip+hy_st], HY_ARGS
    je 1f
    cmp qword ptr [rip+hy_st], HY_HEADER
    jne 9f
    cmp qword ptr [rip+tg_on], 0
    je 9f
    lea rax, [rip+hy_dot]
    call hy_lit
    jmp 9f
1:  mov qword ptr [rip+in_tool], 1
    call hy_cap
    cmp qword ptr [rip+tg_on], 0
    je 9f
    mov qword ptr [r8+TS_TOOL], 0   # (the table has this one alone)
    call hy_inner
9:  mov rax, [rip+n_ids]
    ret

# The name of the tool, as the text of a call begins in the form 9.  Clobbers rcx, rsi, rdi.
hy_cap:
    mov rdi, [rip+cap]
    lea rsi, [rip+hy_name]
    mov rcx, [rip+hy_nn]
    rep movsb
    lea rsi, [rip+mt_t_args]        # ([ARGS])
    mov ecx, 6
    rep movsb
    mov [rip+cap_p], rdi
    ret

# In hy_take: a call that is open ends here.  Clobbers all caller-saved registers.
hy_shut:
    cmp qword ptr [rip+in_tool], 0
    je 1f
    mov qword ptr [rip+in_tool], 0
    call tool_finish
1:  ret

# In mt_find: the text cap .. cap_p is no call, it was cut or is broken.  It is given as text, with whom it was for in front of it.
# -> rbx = its arguments.  Clobbers rax, rcx, rsi, rdi.
hy_broken:
    mov rdi, [rip+ct_p]
    lea rsi, [rip+hy_ofn]
    mov ecx, 13
    rep movsb
    lea rsi, [rip+hy_name]
    mov rcx, [rip+hy_nn]
    rep movsb
    lea rsi, [rip+hy_kmess]
    mov ecx, HY_KMESS
    rep movsb
    mov [rip+ct_p], rdi
    mov rbx, [rip+cap]
    add rbx, [rip+hy_nn]
    add rbx, 6                      # ([ARGS])
    ret

# Does the header so far, or its part behind "<|channel|>", say that it is for a function?  Then hy_name is its name.  With tools alone.
# Clobbers rax, rcx, rdx, rsi, rdi, r8.
hy_whom:
    cmp dword ptr [rip+id_tc], -1
    je 9f
    lea rsi, [rip+hy_head]
11: lea rdx, [rip+hy_head]
    add rdx, [rip+hy_n]
    push rdx
    lea rdi, [rip+hy_ofn]
    call mem_find
    pop rdx
    test rax, rax
    jz 9f
    lea rcx, [rip+hy_head]          # (at its begin or behind a blank)
    cmp rax, rcx
    je 1f
    cmp byte ptr [rax-1], ' '
    je 1f
    lea rsi, [rax+1]                # (or it is a part of another word)
    jmp 11b
1:  lea rsi, [rax+13]
    lea rdi, [rip+hy_name]
    xor ecx, ecx
2:  cmp rsi, rdx
    jae 3f
    mov al, [rsi]
    cmp al, ' '
    jbe 3f
    cmp al, '<'                     # (<|constrain|>)
    je 3f
    mov [rdi+rcx], al
    inc rcx
    inc rsi
    jmp 2b
3:  mov [rip+hy_nn], rcx
9:  ret

# ---- the grammar of such a call (zzcall.s) ----

# May token edi come next?  -> eax = 1 yes, 0 no.  As jt_tok.
# Clobbers rcx, rdx, rsi, rdi, r8, r10, r11.
hy_tok:
    push rdi
    lea rsi, [rip+tg_st]
    lea rdi, [rip+tg_tmp]
    mov ecx, TS_SIZE/8
    rep movsq
    pop rdi
    lea r8, [rip+tg_tmp]
    call hy_feed
    setnc al
    movzx eax, al
    ret

# The reader at r8 takes token edi -> CF set when it cannot come here.  It is asked before hy_take has seen the token.  Clobbers as
# tg_feed.
hy_feed:
    push rbx
    push r12
    push r13
    mov ebx, edi
    mov rcx, [r8+TS_ST]
    cmp rcx, TG_CONTENT
    jne 4f

    cmp qword ptr [rip+hy_st], HY_HEADER    # ---- not in a call: does a header say "to=" here?
    ja .Lh_good
    lea r12, [rip+hy_head]
    mov r13, [rip+hy_n]
    add r13, r12
    xor edx, edx                    # edx = how many letters of it are there, 3: none, for no blank stood in front
1:  cmp r12, r13
    jae 2f
    call hy_seek
    inc r12
    jmp 1b
2:  push rdx
    call tok_piece
    mov r12, rax
    lea r13, [rax+rdx]
    pop rdx
3:  cmp r12, r13
    jae .Lh_good
    call hy_seek
    inc r12
    cmp edx, 4
    jne 3b
    lea rax, [rip+hy_fn]
    call hy_lit
    jmp .Lh_text

4:  cmp rcx, TG_AFTER               # ---- behind a call: its end, or that of the answer
    jne 5f
    cmp ebx, [rip+hy_ids+HY_CALL*4]
    je .Lh_good
    cmp ebx, [rip+hy_ids+HY_END*4]  # (where one call may be made the answer ends with it: dh_one)
    jne .Lh_bad
    mov qword ptr [r8+TS_ST], HC_NEXT
    jmp .Lh_good
5:  cmp rcx, HC_NEXT
    jne 6f
    cmp ebx, [rip+hy_ids+HY_START*4]
    jne .Lh_bad
    lea rax, [rip+hy_role]
    call hy_lit
    mov qword ptr [r8+TS_ST], HC_ROLE
    mov qword ptr [r8+TS_LN], HC_ASK
    mov qword ptr [r8+TS_TOOL], -1  # (none is named yet)
    jmp .Lh_good

6:  cmp ebx, [rip+hy_ids+HY_CHANNEL*4]      # ---- the marks of a header
    je 7f
    cmp ebx, [rip+hy_ids+HY_MESSAGE*4]
    je 71f
    cmp ebx, [rip+hy_ids+HY_CONS*4]
    je 71f
    mov eax, ebx
    cmp rax, [rip+jc_spec]
    jae .Lh_bad
    mov edi, ebx
    call tok_piece
    test rdx, rdx
    jz .Lh_bad
    mov r12, rax
    lea r13, [rax+rdx]
.Lh_text:
    cmp r12, r13
    jae .Lh_good
    mov al, [r12]
    call jt_byte
    jc .Lh_bad
    inc r12
    jmp .Lh_text

7:  cmp qword ptr [r8+TS_NL], 0     # <|channel|>: once
    jne .Lh_bad
    call hy_whole
    jc .Lh_bad
    mov qword ptr [r8+TS_NL], 1
    mov qword ptr [r8+TS_ST], HC_CHAN
    jmp .Lh_good
71: cmp qword ptr [r8+TS_NL], 0     # <|constrain|> or <|message|>: behind the channel and the name
    je .Lh_bad
    cmp qword ptr [r8+TS_ST], HC_ASK
    je .Lh_bad
    call hy_whole
    jc .Lh_bad
    cmp ebx, [rip+hy_ids+HY_MESSAGE*4]
    je 72f
    cmp qword ptr [r8+TS_NL], 1     # (the first of the two once)
    jne .Lh_bad
    mov qword ptr [r8+TS_NL], 2
    mov qword ptr [r8+TS_ST], HC_REST
    jmp .Lh_good
72: call hy_inner
.Lh_good:
    clc
    pop r13
    pop r12
    pop rbx
    ret
.Lh_bad:
    stc
    pop r13
    pop r12
    pop rbx
    ret

# The byte at r12 behind edx letters of "to=" -> edx, 4: it is there.  Clobbers rax, rcx.
hy_seek:
    movzx eax, byte ptr [r12]
    cmp al, ' '
    je 1f
    cmp edx, 3
    jae 2f
    lea rcx, [rip+hy_to]
    cmp al, [rcx+rdx]
    jne 3f
    inc edx
    cmp edx, 3
    jne 2f
    inc edx
    ret
1:  xor edx, edx
2:  ret
3:  mov edx, 3
    ret

# The reader at r8 waits for the text rax, and then for a name; TS_NL says whether the channel was named (2: and <|constrain|> was there).
# Clobbers rax.
hy_lit:
    mov [r8+TS_LP], rax
    mov qword ptr [r8+TS_ST], HC_FN
    mov qword ptr [r8+TS_LN], HC_NAME
    mov qword ptr [r8+TS_NLEN], 0
    mov qword ptr [r8+TS_WS], 0
    xor eax, eax
    cmp qword ptr [rip+hy_gap], 0
    setne al
    mov [r8+TS_NL], rax
    ret

# It is behind the header: as behind [ARGS] in mt_one.  Clobbers rax, rcx, rdx, rdi.
hy_inner:
    mov qword ptr [r8+TS_ST], JT_IN
    mov qword ptr [r8+TS_VPOS], 1
    mov qword ptr [r8+TS_NL], 0
    mov qword ptr [r8+TS_WS], 0
    mov qword ptr [r8+TS_LN], 0
    jmp jt_inner

# May a mark or a blank stand here in the header?  In HC_NAME one of a tool has to be whole.  -> CF set: no.  Keeps r8, rbx, r12, r13.
# Clobbers rax, rcx, rdx, rsi, rdi, r10, r11.
hy_whole:
    mov rax, [r8+TS_ST]
    cmp rax, HC_REST
    jae 8f                          # (and HC_ASK)
    cmp rax, HC_NAME
    jne 9f
    mov r11, -1
    call tg_tool_scan
    test rax, rax
    js 9f
    mov [r8+TS_TOOL], rax
    mov qword ptr [r8+TS_WS], 0
8:  clc
    ret
9:  stc
    ret

# From jt_one: the reader at r8 in the state rcx, one of HC_*, takes the byte r11.  As jt_one.
# Clobbers rax, rcx, rdx, rsi, rdi, r10, r11.
hy_byte:
    cmp rcx, HC_NAME
    je 3f
    ja 4f
    cmp rcx, HC_FN
    je 2f
    cmp rcx, HC_ROLE
    jne 9f                          # (HC_NEXT: a mark alone)
    cmp r11b, ' '
    je 7f
    mov qword ptr [r8+TS_ST], HC_FN
    mov qword ptr [r8+TS_WS], 0
2:  mov rcx, [r8+TS_LP]
    cmp r11b, [rcx]
    jne 9f
    inc rcx
    mov [r8+TS_LP], rcx
    cmp byte ptr [rcx], 0
    jne 8f
    mov rcx, [r8+TS_LN]
    mov [r8+TS_ST], rcx
    jmp 8f
3:  call tg_tool_scan               # HC_NAME: the name of a tool goes on
    test rax, rax
    js 31f
    mov [r8+TS_NBUF], rsi
    inc qword ptr [r8+TS_NLEN]
    jmp 8f
31: cmp r11b, ' '                   # or it is whole, and a blank stands behind it
    jne 9f
    call hy_whole
    jc 9f
    mov qword ptr [r8+TS_ST], HC_REST
    jmp 8f
4:  cmp rcx, HC_CHAN
    jne 5f
    cmp r11b, ' '
    je 7f
    lea rax, [rip+hy_comm]
    cmp r11b, 'c'
    je 41f
    lea rax, [rip+hy_anal]
    cmp r11b, 'a'
    jne 9f
41: mov [r8+TS_LP], rax
    mov qword ptr [r8+TS_LN], HC_REST
    cmp qword ptr [r8+TS_TOOL], 0
    jge 42f
    mov qword ptr [r8+TS_LN], HC_ASK        # (whom it is for comes behind it)
42:
    mov qword ptr [r8+TS_ST], HC_FN
    mov qword ptr [r8+TS_WS], 0
    jmp 8f
5:  cmp r11b, ' '
    je 7f
    cmp rcx, HC_ASK
    jne 6f
    cmp qword ptr [r8+TS_WS], 0
    je 9f
    lea rax, [rip+hy_ofn]
    call hy_lit
    jmp 2b
6:                                  # HC_REST
    cmp qword ptr [r8+TS_NL], 0     # (in front of the channel blanks alone)
    je 9f
    cmp r11b, '-'
    je 7f
    cmp r11b, '_'
    je 7f
    call mt_letter
    jc 9f
7:  inc qword ptr [r8+TS_WS]
    cmp qword ptr [r8+TS_WS], JC_WS
    ja 9f
8:  clc
    ret
9:  stc
    ret

# That of a decision: what is asked is the system text, the text the question.  The other prompt has a text that begins otherwise.
jv_decide:
    mov rax, [rip+created]
    mov [rip+jj_now], rax
    mov r12, r15
    call sy_ask
    mov r13, r15
    call sy_about
    cmp qword ptr [rip+pb_over], 0
    jne dc_long
    mov [rip+jv_ask], r12
    mov rax, r13
    sub rax, r12
    mov [rip+jv_ask+8], rax
    mov [rip+jv_about], r13
    mov r14, r15
    sub r14, r13
    mov rsi, r13                    # its first character that is no blank
1:  cmp rsi, r15
    jae 2f
    cmp byte ptr [rsi], ' '
    ja 2f
    inc rsi
    jmp 1b
2:  lea rax, [rip+jv_a]
    lea rcx, [rip+jv_b]
    cmp byte ptr [rsi], 'a'
    cmove rax, rcx
    mov [rip+jv_about], rax
    mov qword ptr [rip+jv_about+8], 1
    xor edi, edi
    mov eax, 2
    call jv_other
    mov [rip+jv_about], r13
    mov [rip+jv_about+8], r14
    mov r15, r12
    xor edi, edi
    mov eax, 2
    jmp jv_write

# Is the token eax a mark?  -> ZF set: one of the kind 2, 3 or 4, as in dc_markup, or one that ends a text, whatever its kind
# (as in dnc_tok, zzchat.s).  Clobbers rcx, rdx.
jv_mark:
    mov rcx, [rip+dnc_types]        # (0: the file names no kinds)
    test rcx, rcx
    jz 1f
    mov ecx, [rcx+rax*4]
    sub ecx, 2
    cmp ecx, 2
    jbe 3f
1:  lea rdx, [rip+gn_end]
    mov rcx, [rip+gn_nend]
2:  dec rcx
    js 4f
    cmp [rdx+rcx*4], eax
    jne 2b
3:  xor ecx, ecx
    jmp 5f
4:  mov ecx, 1
5:  test ecx, ecx
    ret

# The rdx bytes of the output at rsi go to pbuf at r15, a mark of the template as byte 0xff and its id; where jv_split comes, pl_end
# is noted.  There is room.  Clobbers all caller-saved registers.
jv_marks:
    push rbx
    push r12
    push r13
    push r14
    mov r12, rsi
    lea r13, [rsi+rdx]              # r12 .. r13 = what is left
    xor r14d, r14d                  # behind the bytes that are the template's from r12 on, once they are looked for
1:  cmp r12, r13
    jae 9f
    mov ebx, 1                      # ebx = the bytes of the next piece
    movzx eax, byte ptr [r12]
    lea rcx, [rip+jv_begins]
    mov edx, eax
    shr eax, 3
    and edx, 7
    movzx eax, byte ptr [rcx+rax]
    bt eax, edx
    jnc 5f
    cmp r14, r12
    ja 25f
    mov r14, r12
2:  cmp r14, r13
    jae 25f
    cmp byte ptr [r14+JT_SIZE], 0
    jne 25f
    inc r14
    jmp 2b
25: mov rbx, r14                    # the longest mark that stands there
    sub rbx, r12
    jz 4f
    mov eax, DC_MARK
    cmp rbx, rax
    cmova rbx, rax
3:  lea rcx, [rbx-1]
    bt qword ptr [rip+jv_lens], rcx
    jnc 35f
    mov rsi, r12
    mov rdx, rbx
    call tok_find
    cmp rax, -1
    je 35f
    call jv_mark
    jz 6f
35: dec rbx
    jnz 3b
4:  mov ebx, 1
5:  call 8f
    mov al, [r12]
    mov [r15], al
    inc r15
    inc r12
    jmp 1b
6:  call 8f
    mov byte ptr [r15], 0xff
    mov [r15+1], eax
    add r15, 5
    add r12, rbx
    jmp 1b
8:  cmp qword ptr [rip+pl_end], 0   # is the place in this piece?
    jne 85f
    lea rcx, [r12+rbx]
    cmp rcx, [rip+jv_split]
    jbe 85f
    mov [rip+pl_end], r15
85: ret
9:  pop r14
    pop r13
    pop r12
    pop rbx
    ret

# rsi, rdx = why there is no prompt: the words go out as a text in JSON, status 400.
jv_refused:
    lea rax, [rip+jx_room]          # more text than there is room for: the message that a prompt has which is too long
    cmp rsi, rax
    je dc_long
    lea rdi, [rip+jv_msg]
    mov ecx, JV_WORDS
    cmp rdx, rcx
    jbe 2f
    mov rdx, rcx
1:  mov al, [rsi+rdx]               # (whole characters)
    and al, 0xc0
    cmp al, 0x80
    jne 2f
    dec rdx
    jnz 1b
2:  test rdx, rdx
    jz 5f
    mov al, [rsi]
    inc rsi
    dec rdx
    cmp al, ' '
    jae 3f
    mov al, ' '
3:  cmp al, '"'
    je 4f
    cmp al, '\\'
    jne 45f
4:  mov byte ptr [rdi], '\\'
    inc rdi
45: mov [rdi], al
    inc rdi
    jmp 2b
5:  mov byte ptr [rdi], 0
    lea rcx, [rip+jv_msg]
    jmp dc_no
