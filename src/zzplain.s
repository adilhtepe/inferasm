# The prompt of the plain chat templates (D143), a form of zzchat.s (DT_PLAIN): templates that do no more than put
# texts around the messages, and around the reasoning of an earlier answer (D146).  Such a form is data: sixteen texts, the
# PL_* below, and the flags PLF_*.  They are in zzplain.inc, which tools/plain_templates.py writes, with the hash of every
# template and the number of its form.  A form names another, or itself, for a prompt without reasoning (th_eff 0).
# Some have tools (D147): eight texts more, PL_HEAD and on, and the flags PLW_*; their calls are those of a form of zztool.s.
# With Llama 3's (D151, zzllama.s) the message behind the tools stands in their turn, whoever sent it, a call is a turn of its own,
# and what a tool gave is a JSON text.
# With Mistral Small 2409's (D152, zzmtool.s) the tools stand before the last question, and all their texts are fixed: the
# eight are empty.  Such a form has PLF_TAIL, and no other with tools has.
#
#   pl_known    dc_template     the form of a template that zztpl.inc does not have
#   pl_tokens   dc_sysmarks     its texts, with the marks in them as tokens, and what ends an answer
#   pl_prompt   dnc_prompt      the prompt of a conversation,
#   pl_decide   dnc_prompt      and that of a decision
#   pl_once, pl_ready  dc_ready, for every form: one token at the begin of a prompt, not two, and what is to be known
#                               of it before the answer: whether that begins with a blank, and where the text of a decision does
#
# A template without a place for a system text gets it as llama.cpp gives it: at the begin of the text of the first
# other message, with a line feed behind it (PLF_JOIN).
# Linked in the section zcode (docs/agent-engineering.md, Code placement): nothing moves.
#
# In this file r15 = the end of the prompt that is being written: it moves on with that, and the
# comments do not say it again.
.include "defs.inc"
.equ DN_NUMBERS, 1
.include "dense.inc"
.equ PL_BEFORE, 0                   # the token before everything, when the template writes it
.equ PL_BARE, 1                     # where the conversation begins without a system text: the default one
.equ PL_FIRST, 2                    # before a question that is the first message
.equ PL_USER, 3                     # before any other,
.equ PL_USER_END, 4                 # and behind each
.equ PL_ANSWER, 5                   # around an answer
.equ PL_ANSWER_END, 6
.equ PL_SYSTEM, 7                   # before a system text that is the first message,
.equ PL_SYSTEM_END, 8               # behind it,
.equ PL_SYSTEM_USER, 9              # or this where a question follows
.equ PL_LATER, 10                   # around a later one
.equ PL_LATER_END, 11
.equ PL_BEGIN, 12                   # the answer begins
.equ PL_REASON, 13                  # around the reasoning of an earlier answer, between PL_ANSWER and its text,
.equ PL_REASONED, 14
.equ PL_NONE, 15                    # or this where it has none to show
.equ PL_TEXTS, 16
.equ PL_SHUT, 16                    # in work one more: PL_ANSWER_END without its last byte, for PLF_TIGHT
.equ PL_HEAD, 17                    # with tools: before the system text that is the first message,
.equ PL_LIST, 18                    # between that and the tools,
.equ PL_TAIL, 19                    # and behind them;
.equ PL_BARED, 20                   # before them without one,
.equ PL_BARED_END, 21               # and behind;
.equ PL_GAVE, 22                    # before what the first tool gave,
.equ PL_GAVE_NEXT, 23               # between two,
.equ PL_GAVE_END, 24                # and behind the last
.equ PL_SLOTS, 25
.equ PL_OFF, PL_TEXTS+1             # behind the places of the texts the flags, the number of the form without reasoning,
.equ PL_TOOLS, PL_TEXTS+2           # and that of its tools, counted from 1, or 0
.equ PL_ROW, PL_TEXTS*4+12          # bytes of a form
.equ PLT_TEXTS, 8                   # the tools: the places of the texts from PL_HEAD on, and the flags:
.equ PLT_ROW, PLT_TEXTS*4+4
.equ PLW_CUT, 1                     # before the first call stands a line feed if the answer has a text without its reasoning,
.equ PLW_SENT, 2                    # or one as it came (neither: as it is written)
.equ PLW_AHEAD, 4                   # the tools stand before the system text
.equ PLW_UNOPENED, 8                # what a tool gave opens no turn when it is the first message
.equ PLW_FORM, 8                    # from this bit on dh_form
.equ PLF_SYSTEM, 1                  # the text of a role is trimmed
.equ PLF_USER, 2
.equ PLF_ANSWER, 4
.equ PLF_NONE, 8                    # an empty system text is as if it were not there
.equ PLF_JOIN, 16                   # (above)
.equ PLF_AS_USER, 32                # a later system text is a question,
.equ PLF_DROP, 64                   # or left out
.equ PLF_LATER, 128                 # it is trimmed
.equ PLF_SPLIT, 1 << 8              # an answer with </think> has its reasoning before that,
.equ PLF_FIELD, 1 << 9              # it is written, also that of reasoning_content,
.equ PLF_BEHIND, 1 << 10            # but only behind the last question,
.equ PLF_LAST, 1 << 11              # and there that of the last message, also where it has none
.equ PLF_INNER, 1 << 12             # without the line feeds around it,
.equ PLF_BARE, 1 << 13              # or the white space
.equ PLF_FEEDS, 1 << 14             # the text of an answer has no line feeds at its begin,
.equ PLF_SHOWN, 1 << 15             # or that of one whose reasoning is written
.equ PLF_UNCUT, 1 << 16             # the last message has neither PLF_SPLIT nor PLF_FEEDS
.equ PLF_LEFT, 1 << 17              # a text with one of the marks left in it, and without reasoning, is written as it is
.equ PLF_WRAPPED, 1 << 18           # what a tool gave is no question
.equ PLF_FOUND, 1 << 19             # reasoning of nothing is some
.equ PLF_TAIL, 1 << 20              # the system text stands in the last question, when that is the last message
.equ PLF_TIGHT, 1 << 21             # an answer that is the last message has no line feed behind it
.equ PLF_PLACES, PLF_BEHIND|PLF_LAST|PLF_UNCUT|PLF_TAIL|PLF_TIGHT     # the flags for which pl_scan looks
.equ PL_BOS, 1                      # these characters of a text stand for bos_token and eos_token
.equ PL_EOS, 2
.equ PL_FREE, 44                    # bytes for a message that sv_fits (zserve.s) counts at the least, whatever its text
.equ DT_PLAIN, 7                    # (as in zzchat.s)
.equ DH_LLAMA, 6                    # (dh_form, zztool.s)
.equ DH_NEMO, 7
.equ MT_SPACED, 8                   # (mt_kind, zzmtool.s)
.equ DC_MARK, 64                    # (as in zzchat.s)
.equ DC_BIG, 12 << 20               # (as in zzchat.s)
.equ PL_BLOCK, PL_SLOTS*16+32       # bytes of a form in work: pl_s, pl_flags, pl_open, pl_gap, pl_way
.equ PL_FLAGS_AT, PL_SLOTS*16
.equ PL_OPEN_AT, PL_SLOTS*16+8
.equ PL_GAP_AT, PL_SLOTS*16+16
.equ PL_WAY_AT, PL_SLOTS*16+24

.section zvars,"aw",@nobits
.balign 8
pl_form:    .skip 8                 # the row of the form
pl_s:       .skip PL_SLOTS*16       # that of the prompt in work (pl_pick), its texts: address and length, a token as byte 0xff and its id
pl_flags:   .skip 8
pl_open:    .skip 8                 # the begin of an answer opens the reasoning: 1 with the mark, 2 with a line feed behind it; 0 not
pl_gap:     .skip 8                 # 1: the template has a blank before the text of an answer that the begin of one has not
pl_way:     .skip 8                 # the flags of its tools
pl_both:    .skip PL_BLOCK*2        # the same five for a prompt with reasoning, and for one without
pl_all:     .skip 8                 # sv_most as the start left it
pl_join:    .skip 8                 # the first of the system texts that the next message has to begin with, or 0
pl_begun:   .skip 8                 # the first message
pl_tail:    .skip 8                 # the system text for the last question, or 0
pl_asked:   .skip 8                 # the last question, or the last message without one,
pl_last:    .skip 8                 # and that (pl_scan)
pl_why:     .skip 8                 # the reasoning of an answer,
pl_whyn:    .skip 8                 # its bytes,
pl_found:   .skip 8                 # and 1: it has some, if it be nothing
pl_cutn:    .skip 8                 # the bytes of its text without the reasoning before </think>, -1: it has none there,
pl_outn:    .skip 8                 # and of that as it is written
pl_end:     .skip 8                 # where in pbuf the turn of the answer begins, or the text of a decision,
pl_ids:     .skip 8                 # room for the tokens before that,
pl_at:      .skip 8                 # and how many of them the prompt has
pl_own:     .skip 8                 # 1: the template of the file, whichever it is, writes the token before a text itself
pl_fused:   .skip 8                 # 1: the prompt in work had that token twice
pl_lead:    .skip 8                 # 1: a blank at the begin of the answer is not of its text

.section zcode,"ax",@progbits
.balign 32
.globl pl_known, pl_tokens, pl_prompt, pl_decide, pl_once, pl_ready, pl_first, pl_answer, pl_valid, pl_at, pl_own, pl_fused, pl_lead, pl_gap, pl_put
.globl pl_ids, pl_end, pl_open, pl_ender, pl_shut     # zzzjserve.s
.weak dn_first, dn_tokid, dm_kbos, dm_keos, gn_end, gn_nend, find_kv, tok_find    # (as in zzchat.s)

pl_ktpl:    .asciz "tokenizer.chat_template"
pl_nl:      .asciz "\n"
pl_nl2:     .asciz "\n\n"
    .balign 8
.include "zzplain.inc"

# ---- the start ----

# The template of the file, whose hash dc_template has not found in zztpl.inc: is it one of these?  Here every byte
# counts, a default system text too.  -> dnc_tpl, dnc_bos and the form; ends the program when it is none.  Clobbers all
# caller-saved registers.
pl_known:
    lea rsi, [rip+pl_ktpl]
    call find_kv
    mov rsi, [rax+K_VAL]            # (dc_template has looked at its kind)
    mov rdx, [rsi]
    add rsi, 8
    mov rax, 0xcbf29ce484222325     # FNV-1a
    mov r9, 0x100000001b3
1:  test rdx, rdx
    jz 2f
    movzx ecx, byte ptr [rsi]
    xor rax, rcx
    imul rax, r9
    inc rsi
    dec rdx
    jmp 1b
2:  lea rsi, [rip+pl_rows]
    lea rdx, [rip+pl_rend]
3:  cmp rsi, rdx
    jae jv_known                    # (zzzjserve.s)
    mov rcx, [rsi]
    add rsi, 8
    mov r8, rcx
    xor r8, rax
    shr r8, 16
    jnz 3b
    movzx ecx, cx
    imul ecx, ecx, PL_ROW
    lea rax, [rip+pl_forms]
    add rax, rcx
    mov [rip+pl_form], rax
    mov qword ptr [rip+dnc_tpl], DT_PLAIN
    mov ecx, [rax+PL_BEFORE*4]
    lea rax, [rip+pl_texts]
    cmp byte ptr [rax+rcx], PL_BOS
    sete al
    movzx eax, al
    mov [rip+pl_own], rax
    mov rax, [rip+pl_form]
    call pl_kit
    jz pl_first
    mov eax, [rax+PLT_TEXTS*4]
    shr eax, PLW_FORM
    mov [rip+dh_form], rax          # (dh_start takes it away when the vocabulary has not the marks of a call)
    mov qword ptr [rip+mt_kind], MT_SPACED      # (for DH_NEMO)
    mov qword ptr [rip+dh_json], 1  # (in Qwen3.5's form the published ones write true, not True)
# The token before every text, if the tokenizer or the template (pl_own) puts one there: one, also where both do
# -> dnc_bos.  Clobbers all caller-saved registers.
pl_first:
    call dn_first
    mov [rip+dnc_bos], rax
    cmp rax, -1
    jne 1f
    cmp qword ptr [rip+pl_own], 0
    je 1f
    lea rsi, [rip+dm_kbos]
    call dn_tokid
    mov [rip+dnc_bos], rax
1:  ret

# The token eax ends an answer: into the list by which dnc_next and the grammars go.  Clobbers rcx, rdx, rsi.
pl_ender:
    mov [rip+id_im_end], eax
    mov [rip+id_im_start], eax
    lea rdx, [rip+gn_end]
    mov rcx, [rip+gn_nend]
    mov rsi, rcx
5:  dec rcx
    js 6f
    cmp [rdx+rcx*4], eax
    jne 5b
    jmp 7f
6:  cmp rsi, DN_NEND
    jae 7f
    mov [rdx+rsi*4], eax
    inc qword ptr [rip+gn_nend]
7:  ret

# The texts of both forms, with bos_token and eos_token in them and every mark as a token; the token that ends an answer; the
# reasoning.  From dc_sysmarks, behind dc_kinds.  Clobbers all caller-saved registers.
pl_tokens:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov rax, [rip+sv_most]
    mov [rip+pl_all], rax
    mov r14, [rip+pl_form]
    lea rbx, [rip+pl_both]
    call pl_side
    mov eax, [r14+PL_OFF*4]
    imul eax, eax, PL_ROW
    lea r14, [rip+pl_forms]
    add r14, rax
    lea rbx, [rip+pl_both+PL_BLOCK]
    call pl_side

    lea rbx, [rip+pl_both]          # what ends an answer, of both forms: the first mark behind its text, else eos_token
    mov rsi, [rbx+PL_ANSWER_END*16]
    mov rcx, [rbx+PL_ANSWER_END*16+8]
2:  test rcx, rcx
    jz 3f
    mov eax, [rsi+1]
    cmp byte ptr [rsi], 0xff
    je 4f
    inc rsi
    dec rcx
    jmp 2b
3:  lea rsi, [rip+dm_keos]
    call dn_tokid
    cmp rax, -1
    jne 4f
    mov eax, [rip+gn_end]           # (or any other that ends a text)
    cmp qword ptr [rip+gn_nend], 0
    jne 4f
    lea rsi, [rip+dc_e_tok]
    jmp die
4:  call pl_ender

    mov eax, [rip+id_think]         # the reasoning, when the vocabulary has both marks: whatever the template says, what
    mov edx, [rip+id_ethink]        # the model puts between them at the begin of an answer is that
    cmp eax, -1
    je 8f
    cmp edx, -1
    jne 9f
8:  mov dword ptr [rip+id_think], -1
    mov dword ptr [rip+id_ethink], -1
    jmp 12f
9:  mov qword ptr [rip+dnc_think], 1
    call pl_opens
    lea rbx, [rip+pl_both+PL_BLOCK]
    call pl_opens
    mov rcx, [rip+pl_both+PL_OPEN_AT]
    cmp r14, [rip+pl_form]
    je 10f
    test rcx, rcx                   # two forms: without reasoning there is none, as nobody asks for any; with it the prompt has
    setnz cl                        # opened it, or the model does
    movzx ecx, cl
    mov [rip+dnc_opened], rcx
    jmp 12f
10: cmp rcx, 1                      # one: 1, it may reason unasked, and 2, its prompt opens the reasoning
    mov eax, 2
    sbb eax, 0
    mov [rip+dnc_plain], rax
12: call pl_pick                    # (pl_valid may look at it before a prompt)
    mov edi, (MAX_CTX+8)*4          # (as many as prompt_tokens may write)
    call alloc
    mov [rip+pl_ids], rax
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

# rax = a form -> rax = the row of its tools; ZF set: it has none.  Clobbers rcx.
pl_kit:
    mov eax, [rax+PL_TOOLS*4]
    test eax, eax
    jz 1f
    imul eax, eax, PLT_ROW
    lea rcx, [rip+pl_tools-PLT_ROW]
    add rax, rcx                    # (an address: ZF clear)
1:  ret

# The texts of the form r14 -> the block rbx, but for pl_open; sv_most.  Clobbers all caller-saved registers, r12, r13, r15.
pl_side:
    push r14
    push rbx
    mov r12d, 1                     # (what stands before everything is dnc_bos)
    xor r15d, r15d                  # r15 = bytes of all of them
1:  mov r14, [rsp+8]
    mov eax, [r14+r12*4]
    lea rsi, [rip+pl_texts]
    add rsi, rax
    push r12
    call pl_named
    pop r12
    add r15, rdx
    call dc_markup
    mov rcx, [rsp]
    mov rsi, r12
    shl rsi, 4
    mov [rcx+rsi], rax
    mov [rcx+rsi+8], rdx
    inc r12
    cmp r12, PL_TEXTS
    jb 1b
    pop rbx
    pop r14
    mov eax, [r14+PL_TEXTS*4]
    mov [rbx+PL_FLAGS_AT], rax
    test eax, PLF_TIGHT
    jz 7f
    mov eax, [r14+PL_ANSWER_END*4]  # (cut before its marks are looked up: one of them may hold the line feed)
    lea rsi, [rip+pl_texts]
    add rsi, rax
    push r14
    call pl_named
    pop r14
    dec rdx
    call dc_markup
    mov [rbx+PL_SHUT*16], rax
    mov [rbx+PL_SHUT*16+8], rdx
7:  mov rax, r14
    call pl_kit
    jz 9f
    mov ecx, [rax+PLT_TEXTS*4]
    mov [rbx+PL_WAY_AT], rcx
    push r14
    mov r14, rax
    xor r12d, r12d
8:  mov eax, [r14+r12*4]
    lea rsi, [rip+pl_texts]
    add rsi, rax
    push r14
    push r12
    call pl_named
    pop r12
    pop r14
    add r15, rdx
    call dc_markup
    lea rcx, [r12+PL_HEAD]
    shl rcx, 4
    mov [rbx+rcx], rax
    mov [rbx+rcx+8], rdx
    inc r12
    cmp r12, PLT_TEXTS
    jb 8b
    pop r14
9:

    mov rsi, [rbx+PL_ANSWER*16]     # a blank before the text of an answer?
    mov rdi, [rbx+PL_BEGIN*16]
    mov rcx, [rbx+PL_BEGIN*16+8]
    cmp rcx, [rbx+PL_ANSWER*16+8]
    jae 3f
    test rcx, rcx
    jz 2f
    repe cmpsb
    jne 3f
2:  cmp byte ptr [rsi], ' '
    jne 3f
    mov qword ptr [rbx+PL_GAP_AT], 1

3:  mov rax, [rbx+PL_USER*16+8]     # sv_most (zserve.s): the bytes of a request of which no more tokens than the context
    add rax, [rbx+PL_USER_END*16+8] # has can come.  The texts once,
    mov rcx, [rbx+PL_REASON*16+8]
    add rcx, [rbx+PL_REASONED*16+8]
    mov rdx, [rbx+PL_NONE*16+8]
    cmp rcx, rdx
    cmovb rcx, rdx
    add rcx, [rbx+PL_ANSWER*16+8]
    add rcx, [rbx+PL_ANSWER_END*16+8]
    cmp rcx, rax
    cmova rax, rcx
    mov rcx, [rbx+PL_LATER*16+8]
    add rcx, [rbx+PL_LATER_END*16+8]
    cmp rcx, rax
    cmova rax, rcx                  # and with every message rax bytes
    mov rcx, [rbx+PL_GAVE*16+8]     # (the first of some results has two of their texts, any other the third;
    add rcx, [rbx+PL_GAVE_END*16+8] # a call is less than what is counted for its braces)
    cmp rcx, rax
    cmova rax, rcx
    mov rcx, [rbx+PL_GAVE_NEXT*16+8]
    cmp rcx, rax
    cmova rax, rcx
    cmp qword ptr [rip+dh_form], DH_LLAMA
    jne 10f                         # a call of Llama 3's is a turn: of the 67 bytes counted for the least of them 30 are the
    mov rcx, [rbx+PL_ANSWER*16+8]   # call's own, so 36 and one more are free for these two, 8 fewer than PL_FREE
    add rcx, [rbx+PL_ANSWER_END*16+8]
    add rcx, 8
    cmp rcx, rax
    cmova rax, rcx
10: mov rcx, rax
    mov rax, [rip+pl_all]
    sub rax, r15
    jbe 4f
    cmp rcx, PL_FREE
    jbe 5f
    imul rax, rax, PL_FREE
    xor edx, edx
    div rcx
    test rax, rax
    jnz 5f
4:  mov eax, 1
5:  cmp rax, [rip+sv_most]          # (the fewer of the two forms)
    jae 6f
    mov [rip+sv_most], rax
6:  ret

# Does the begin of an answer in the block rbx open the reasoning?  -> its pl_open.  Clobbers rax, rcx, rdx, rsi, rdi, r8.
pl_opens:
    mov eax, [rip+id_think]
    mov edx, [rip+id_ethink]
    mov rsi, [rbx+PL_BEGIN*16]
    mov rcx, [rbx+PL_BEGIN*16+8]
    add rcx, rsi                    # rcx = the end
    xor edi, edi                    # rdi = behind the mark, 0: closed again
1:  cmp rsi, rcx
    jae 3f
    cmp byte ptr [rsi], 0xff
    jne 2f
    mov r8d, [rsi+1]
    add rsi, 5
    cmp r8d, eax
    cmove rdi, rsi
    cmp r8d, edx
    jne 1b
    xor edi, edi
    jmp 1b
2:  inc rsi
    jmp 1b
3:  test rdi, rdi
    jz 4f
    inc qword ptr [rbx+PL_OPEN_AT]
    cmp rdi, rcx
    je 4f
    inc qword ptr [rbx+PL_OPEN_AT]
4:  ret

# The text rsi with the texts of the two tokens in the places of PL_BOS and PL_EOS, nothing for one the file does not
# name -> rsi = a new one, rdx = its length.  Clobbers all caller-saved registers, r12 to r14.
pl_named:
    mov r12, rsi
    call cstr_len
    mov r13, rdx                    # r13 = the bytes it will have
    mov rsi, r12
1:  movzx eax, byte ptr [rsi]
    test eax, eax
    jz 3f
    inc rsi
    cmp eax, PL_EOS
    ja 1b
    push rsi
    call pl_name
    pop rsi
    add r13, rdx
    jmp 1b
3:  lea rdi, [r13+1]
    call alloc
    mov r14, rax
    mov rdi, rax
4:  movzx eax, byte ptr [r12]
    inc r12
    test eax, eax
    jz 6f
    cmp eax, PL_EOS
    jbe 5f
    stosb
    jmp 4b
5:  push rdi
    call pl_name
    pop rdi
    mov rsi, rax
    mov rcx, rdx
    rep movsb
    jmp 4b
6:  mov rsi, r14
    mov rdx, rdi
    sub rdx, r14
    ret

# eax = PL_BOS or PL_EOS -> rax, rdx = the text of the token.  Clobbers all caller-saved registers.
pl_name:
    lea rsi, [rip+dm_kbos]
    lea rdx, [rip+dm_keos]
    cmp eax, PL_BOS
    cmovne rsi, rdx
    call dn_tokid
    xor edx, edx
    cmp rax, -1
    je 1f
    mov edi, eax
    call tok_piece
    cmp rdx, DC_MARK                # (dc_markup finds no longer one)
    ja 2f
1:  ret
2:  lea rsi, [rip+dc_e_tok]
    jmp die

# ---- a prompt ----

# The form for the effort of the request -> pl_s, pl_flags, pl_open, pl_gap, pl_way.  Clobbers rax, rcx, rsi, rdi.
pl_pick:
    lea rsi, [rip+pl_both]
    lea rax, [rsi+PL_BLOCK]
    cmp dword ptr [rip+th_eff], 0
    cmove rsi, rax
    lea rdi, [rip+pl_s]
    mov ecx, PL_BLOCK
    rep movsb
    ret

# eax = PL_*: this text of the form goes to the prompt.  Clobbers rax, rcx, rdx, rsi, rdi.
pl_put:
    shl eax, 4
    lea rdx, [rip+pl_s]
    add rdx, rax
    call pb_guard
    mov rsi, [rdx]
    mov rcx, [rdx+8]
    mov rdi, r15
    rep movsb
    mov r15, rdi
    ret

# The next message -> rbx, 0 = none.  pl_skip: rbx, when it is not a system text that is as if it were not there.
# Clobbers all caller-saved registers.
pl_next:
    mov rsi, rbx
    call js_next
    mov rbx, rax
pl_skip:
    test dword ptr [rip+pl_flags], PLF_NONE
    jz 1f
    test rbx, rbx
    jz 1f
    call dc_role
    jnz 1f
    push r15
    call dc_content
    pop rax
    cmp qword ptr [rip+pb_over], 0
    jne 1f
    cmp rax, r15
    mov r15, rax
    je pl_next
1:  ret

# The text of the message rbx (0: none), edx = the flag that says whether it is trimmed; the system texts from pl_join on
# up to that message before it, each with a line feed, but for one that is the last.  Clobbers all caller-saved registers, r14.
pl_text:
    push rdx
    mov r14, r15
    mov rax, [rip+pl_join]
    test rax, rax
    jz 3f
    mov qword ptr [rip+pl_join], 0
    push rbx
    mov rbx, rax
1:  call dc_content
    lea rsi, [rip+pl_nl]
    call pb_cstr
    call pl_next
    cmp rbx, [rsp]
    jne 1b
    pop rbx
    test rbx, rbx
    jnz 3f
    dec r15
    jmp 4f
3:  call dc_content
4:  pop rdx
    test [rip+pl_flags], edx
    jz 5f
    mov rdi, r14
    jmp dc_trim
5:  ret

# Where the last question and the last message are -> pl_asked, pl_last, when a flag asks for it.  rbx = the first message.
# Clobbers all caller-saved registers, r12, r13.
pl_scan:
    test dword ptr [rip+pl_flags], PLF_PLACES
    jz 4f
    push rbx
    xor r12d, r12d
    xor r13d, r13d
1:  test rbx, rbx
    jz 3f
    mov r13, rbx
    call dc_role
    cmp eax, 1
    jne 2f
    call pl_gave
    je 2f
    mov r12, rbx
2:  mov rsi, rbx                    # (one that is as if it were not there is the last message all the same)
    call js_next
    mov rbx, rax
    jmp 1b
3:  test r12, r12
    cmovz r12, r13
    mov [rip+pl_asked], r12
    mov [rip+pl_last], r13
    pop rbx
4:  ret

# Is the question rbx what a tool gave (PLF_WRAPPED)?  -> ZF set = yes.  Clobbers all caller-saved registers.
pl_gave:
    test dword ptr [rip+pl_flags], PLF_WRAPPED
    jz 8f
    push r15                        # the text goes to the prompt for a moment
    call dc_content
    test dword ptr [rip+pl_flags], PLF_USER
    jz 1f
    mov rdi, [rsp]
    call dc_trim
1:  mov rcx, r15
    pop r15
    cmp qword ptr [rip+pb_over], 0  # (too long: the text went to the beginning again)
    jne 9f
    sub rcx, r15
    cmp rcx, 16
    jb 9f
    lea rsi, [r15+rcx-16]
    lea rdi, [rip+dc_t_etr]
    mov ecx, 16
    repe cmpsb
    jne 9f
    mov rsi, r15
    lea rdi, [rip+dc_t_tr]
    mov ecx, 15
    repe cmpsb
    ret
8:  or eax, 1                       # (ZF clear)
9:  ret

# The text of the earlier answer rbx, with its reasoning as the template has it -> r12 = where it begins.
# Clobbers all caller-saved registers, r13 and r14.
pl_said:
    mov qword ptr [rip+pl_cutn], -1
    mov r12, r15                    # r12 = where it is written,
    test dword ptr [rip+pl_flags], PLF_SPLIT|PLF_FIELD|PLF_FEEDS
    jnz 1f
    mov edx, PLF_ANSWER
    call pl_text
    mov rax, r15
    sub rax, r12
    mov [rip+pl_outn], rax
    ret
1:  xor edx, edx
    call pl_text
    cmp qword ptr [rip+pb_over], 0
    jne 29f
    mov rax, r15
    sub rax, r12
    cmp rax, DC_BIG
    ja 30f
    mov r13, r12                    # r13 = the text without the reasoning, up to r15,
    mov r14d, [rip+pl_flags]        # r14 = the flags
    xor eax, eax
    mov [rip+pl_found], rax
    mov [rip+pl_whyn], rax
    test r14d, PLF_UNCUT
    jz 2f
    cmp rbx, [rip+pl_last]
    jne 2f
    and r14d, ~(PLF_SPLIT|PLF_FEEDS)
2:  test r14d, PLF_FIELD
    jz 3f
    mov rsi, rbx
    lea rdi, [rip+k_reasoning_content]
    call js_get
    test rax, rax
    jz 3f
    cmp byte ptr [rax], '"'
    jne 3f
    mov rsi, rax
    mov rdi, [rip+tmp]
    call js_str
    sub rdi, [rip+tmp]
    mov [rip+pl_whyn], rdi
    jmp 9f
3:  test r14d, PLF_SPLIT
    jz 10f
    mov rsi, r12
    mov rdx, r15
    lea rdi, [rip+dc_t_ethink]
    call mem_find
    test rax, rax
    jz 10f
    mov r10, rax                    # r10 = the end of the reasoning, the first </think>,
    mov r9, r12                     # r9 = its begin: behind the last <think> before that
4:  mov rsi, r9
    mov rdx, r10
    lea rdi, [rip+dc_t_think]
    call mem_find
    test rax, rax
    jz 5f
    lea r9, [rax+7]
    jmp 4b
5:  lea r13, [r10+8]                # the text: behind the last </think>,
6:  mov rsi, r13
    mov rdx, r15
    lea rdi, [rip+dc_t_ethink]
    call mem_find
    test rax, rax
    jz 7f
    lea r13, [rax+8]
    jmp 6b
7:  mov rsi, r13
    mov rcx, r15
    call pl_lead_nl                 # without the line feeds before it
    mov r13, rsi
    sub rcx, rsi
    mov [rip+pl_cutn], rcx
    mov rsi, r9
    mov rcx, r10
    call pl_feeds
    sub rcx, rsi
    mov [rip+pl_whyn], rcx
    mov rdi, [rip+tmp]
    rep movsb
9:  mov qword ptr [rip+pl_found], 1

10: test r14d, PLF_LEFT
    jz 13f
    cmp qword ptr [rip+pl_whyn], 0
    jne 13f
    mov rsi, r13
    mov rdx, r15
    lea rdi, [rip+dc_t_think]
    call mem_find
    test rax, rax
    jnz 11f
    mov rsi, r13
    mov rdx, r15
    lea rdi, [rip+dc_t_ethink]
    call mem_find
    test rax, rax
    jz 13f
11: mov rsi, r13                    # as it is
    mov rcx, r15
    sub rcx, r13
    mov [rip+pl_outn], rcx
    mov rdi, r12
    rep movsb
    mov r15, rdi
    ret

13: xor r8d, r8d                    # r8 = 1: the reasoning is written
    test r14d, PLF_FIELD
    jz 17f
    cmp rbx, [rip+pl_asked]
    ja 14f
    test r14d, PLF_BEHIND
    jnz 17f
    jmp 15f
14: test r14d, PLF_LAST
    jz 15f
    cmp rbx, [rip+pl_last]
    je 16f
15: mov rax, [rip+pl_whyn]
    test r14d, PLF_FOUND
    cmovnz rax, [rip+pl_found]
    test rax, rax
    jz 17f
16: inc r8d
17: push r8
    mov rsi, [rip+tmp]
    mov rcx, [rip+pl_whyn]
    add rcx, rsi
    test r14d, PLF_BARE
    jz 18f
    call dc_bare
    jmp 19f
18: test r14d, PLF_INNER
    jz 19f
    call pl_feeds
19: mov [rip+pl_why], rsi
    mov rdi, rcx                    # rdi = behind it, where the text goes
    sub rcx, rsi
    mov [rip+pl_whyn], rcx
    mov rsi, r13
    mov rcx, r15
    test r14d, PLF_ANSWER
    jz 20f
    call dc_bare
    jmp 22f
20: test r14d, PLF_FEEDS
    jnz 21f
    test r14d, PLF_SHOWN
    jz 22f
    cmp qword ptr [rsp], 0
    je 22f
21: call pl_lead_nl
22: sub rcx, rsi
    mov r13, rdi                    # r13, r14 = the text and its bytes
    mov r14, rcx
    mov [rip+pl_outn], rcx
    rep movsb
    mov r15, r12
    pop rax
    test eax, eax
    jz 23f
    mov eax, PL_REASON
    call pl_put
    call pb_guard
    mov rsi, [rip+pl_why]
    mov rcx, [rip+pl_whyn]
    mov rdi, r15
    rep movsb
    mov r15, rdi
    mov eax, PL_REASONED
    jmp 24f
23: mov eax, PL_NONE
24: call pl_put
    call pb_guard
    mov rsi, r13
    mov rcx, r14
    mov rdi, r15
    rep movsb
    mov r15, rdi
29: ret
30: mov qword ptr [rip+pb_over], 1  # so long a text does not fit
    ret

# The calls of the answer rbx, whose text pl_said has written.  Clobbers all caller-saved registers.
pl_calls:
    cmp qword ptr [rip+dh_form], DH_LLAMA
    je 9f                           # (l3_turn found none,
    cmp qword ptr [rip+dh_form], DH_NEMO
    je 9f                           # nor mt_turn)
    mov eax, [rip+pl_way]
    mov rdx, [rip+pl_outn]
    test eax, PLW_CUT|PLW_SENT
    jz 3f
    test eax, PLW_CUT
    jz 1f
    mov rdx, [rip+pl_cutn]
    test rdx, rdx
    jns 3f
1:  push r15                        # the text as it came goes to the prompt for a moment
    call dc_content
    mov rdx, r15
    pop r15
    sub rdx, r15
3:  xor eax, eax
    test rdx, rdx
    setne al
    mov [rip+dh_some], rax
    jmp dh_calls
9:  ret

# The tools of the request, a line feed between two.  Clobbers all caller-saved registers.
pl_list:
    cmp qword ptr [rip+dh_form], DH_LLAMA
    je l3_list
    push r12
    push r14
    mov r12, [rip+dh_tools]
    xor r14d, r14d                  # 1: one is written
1:  cmp byte ptr [r12], '{'         # (anything that is not an object is left out)
    jne 3f
    test r14d, r14d
    jz 2f
    lea rsi, [rip+pl_nl]
    call pb_cstr
2:  mov r14d, 1
    call dh_tool
3:  mov rsi, r12
    call js_next
    mov r12, rax
    test rax, rax
    jnz 1b
    pop r14
    pop r12
    ret

# The text from rsi to rcx without the line feeds around it, or (pl_lead_nl) before it -> rsi, rcx.  Clobbers nothing else.
pl_feeds:
    cmp rsi, rcx
    jae 1f
    cmp byte ptr [rcx-1], 10
    jne pl_lead_nl
    dec rcx
    jmp pl_feeds
pl_lead_nl:
    cmp rsi, rcx
    jae 1f
    cmp byte ptr [rsi], 10
    jne 1f
    inc rsi
    jmp pl_lead_nl
1:  ret

# From dnc_prompt (zzchat.s), whose frame it has: rbx = the first message, r15 = behind the token before a text.
pl_prompt:
    xor eax, eax
    mov [rip+pl_join], rax
    mov [rip+pl_tail], rax
    mov [rip+pl_begun], rbx
    call pl_pick
    call pl_skip
    call pl_scan
    mov r12d, PL_FIRST              # r12 = what stands before the next question,
    mov r13, -1                     # r13 = what is still to be written before anything else, -1 = nothing
    cmp qword ptr [rip+dh_form], DH_NEMO
    jne 24f
    call mt_begin                   # the tools stand before the last question
    jmp 25f
24: cmp qword ptr [rip+dh_tools], 0
    jne 16f                         # (no form with tools has PLF_JOIN, none with Llama 3's or Nemo's PLF_TIGHT)
25: test dword ptr [rip+pl_flags], PLF_JOIN
    jz 3f
    mov r14, rbx
1:  test rbx, rbx
    jz 2f
    call dc_role
    jnz 2f
    call pl_next
    jmp 1b
2:  cmp r14, rbx
    je 5f
    mov [rip+pl_join], r14
    mov eax, PL_BARE
    call pl_put
    test rbx, rbx
    jnz 6f
    jmp 9f                          # (system texts alone are a question)
3:  test rbx, rbx
    jz 5f
    call dc_role
    jnz 5f
    test dword ptr [rip+pl_flags], PLF_TAIL
    jz 4f
    mov [rip+pl_tail], rbx
    call pl_next
    jmp 5f
4:  mov eax, PL_SYSTEM
    call pl_put
    mov edx, PLF_SYSTEM
    call pl_text
    mov r12d, PL_SYSTEM_USER
    mov r13d, PL_SYSTEM_END
    jmp 11f
16: mov r12d, PL_USER               # the tools, with the first system text
    test rbx, rbx
    jz 19f
    call dc_role
    jnz 19f
    mov eax, PL_HEAD
    call pl_put
    test dword ptr [rip+pl_way], PLW_AHEAD
    jz 17f
    call pl_list
    mov eax, PL_LIST
    call pl_put
17: mov edx, PLF_SYSTEM
    call pl_text
    test dword ptr [rip+pl_way], PLW_AHEAD
    jnz 18f
    mov eax, PL_LIST
    call pl_put
    call pl_list
18: mov eax, PL_TAIL
    call pl_put
    cmp qword ptr [rip+dh_form], DH_LLAMA
    jne 11f
    call pl_next
    jmp 23f
19: mov eax, PL_BARED
    call pl_put
    call pl_list
    mov eax, PL_BARED_END
    call pl_put
    cmp qword ptr [rip+dh_form], DH_LLAMA
    jne 6f
23: test rbx, rbx                   # Llama 3's stand in the turn of this message
    jnz 14f
    jmp 12f
5:  mov eax, PL_BARE
    call pl_put
6:  test rbx, rbx
    jz 12f
    cmp qword ptr [rip+pb_over], 0
    jne dc_long
    cmp qword ptr [rip+dh_form], DH_NEMO
    jne 26f
    call mt_turn                    # Nemo's calls, or what a tool gave (nothing is to be written before them: PLF_TAIL)
    jne 26f
    cmp eax, 2
    jne 13f
    mov eax, PL_ANSWER_END
    jmp 10f
26: call dc_role
    cmp eax, 1
    je 9f
    cmp eax, 3
    je 7f
    cmp eax, 2
    je 8f
    test dword ptr [rip+pl_flags], PLF_DROP
    jnz 11f
    test dword ptr [rip+pl_flags], PLF_AS_USER
    jnz 9f
    call pl_close
    mov eax, PL_LATER
    call pl_put
    mov edx, PLF_LATER
    call pl_text
    mov eax, PL_LATER_END
    jmp 10f
7:  call pl_close                   # what tools gave: this message and those behind it
    mov eax, PL_GAVE
    test dword ptr [rip+pl_way], PLW_UNOPENED
    jz 20f
    cmp rbx, [rip+pl_begun]
    jne 20f
    call pl_unopened
    jmp 22f
20: call pl_put
22: lea rax, [rip+dc_content]
    lea rcx, [rip+l3_content]
    cmp qword ptr [rip+dh_form], DH_LLAMA
    cmove rax, rcx
    call rax
    call pl_next
    test rbx, rbx
    jz 21f
    call dc_role
    cmp eax, 3
    mov eax, PL_GAVE_NEXT
    je 20b
21: mov eax, PL_GAVE_END
    call pl_put
    mov r12d, PL_USER
    mov r13, -1
    jmp 6b
8:  call pl_close
    call l3_turn                    # (a call of Llama 3's)
    jz 13f
    mov eax, PL_ANSWER
    call pl_put
    call pl_said
    call pl_calls
    mov eax, PL_ANSWER_END
    test dword ptr [rip+pl_flags], PLF_TIGHT
    jz 15f
    mov ecx, PL_SHUT
    cmp rbx, [rip+pl_last]
    cmove eax, ecx
15: call pl_put
    jmp 13f
9:  call mt_here                    # (Nemo's tools)
    mov eax, r12d
    call pl_put
    mov rax, [rip+pl_tail]
    test rax, rax
    jz 14f
    cmp rbx, [rip+pl_last]
    jne 14f
    push rbx
    mov rbx, rax
    mov edx, PLF_SYSTEM
    call pl_text
    pop rbx
    mov eax, PL_SYSTEM_USER
    call pl_put
14:
    mov edx, PLF_USER
    call pl_text
    mov eax, PL_USER_END
10: call pl_put
13: mov r12d, PL_USER
    mov r13, -1
    test rbx, rbx
    jz 12f
11: call pl_next
    jmp 6b
12: cmp qword ptr [rip+pb_over], 0
    jne dc_long
    call pl_close
    mov [rip+pl_end], r15
pl_turn:
    mov eax, PL_BEGIN
    call pl_put
pl_shut:
    cmp qword ptr [rip+pl_open], 0
    je dc_ready
    cmp dword ptr [rip+th_eff], 0
    jne dc_ready
    lea rsi, [rip+pl_nl2]           # no reasoning in an answer that must be JSON, nor in a decision: it is closed
    lea rax, [rip+pl_nl]
    cmp qword ptr [rip+pl_open], 1
    cmovne rsi, rax
    call pb_cstr
    mov eax, [rip+id_ethink]
    call pb_special
    lea rsi, [rip+pl_nl2]
    call pb_cstr
    jmp dc_ready

# What PL_GAVE and PL_GAVE_NEXT both end with: the first without the begin of its turn.  Clobbers rax, rcx, rsi, rdi.
pl_unopened:
    call pb_guard
    mov rsi, [rip+pl_s+PL_GAVE*16]
    add rsi, [rip+pl_s+PL_GAVE*16+8]        # rsi, rdi = the ends of the two
    mov rdi, [rip+pl_s+PL_GAVE_NEXT*16]
    add rdi, [rip+pl_s+PL_GAVE_NEXT*16+8]
    xor ecx, ecx                    # rcx = bytes they share
1:  cmp rcx, [rip+pl_s+PL_GAVE*16+8]
    jae 2f
    cmp rcx, [rip+pl_s+PL_GAVE_NEXT*16+8]
    jae 2f
    dec rsi
    dec rdi
    inc rcx
    mov al, [rsi]
    cmp al, [rdi]
    je 1b
    inc rsi
    dec rcx
2:  mov rdi, r15
    rep movsb
    mov r15, rdi
    ret

pl_close:
    mov rax, r13
    test rax, rax
    jns pl_put
    ret

# That of a decision: what is asked is the system text, the text the question.
pl_decide:
    call pl_pick
    mov eax, PL_SYSTEM
    test dword ptr [rip+pl_flags], PLF_JOIN
    jz 1f
    mov eax, PL_BARE
    call pl_put
    mov eax, PL_FIRST
1:  call pl_put
    call pl_once
    mov r12, r15                    # r12 = where the text to be trimmed begins
    call sy_ask
    test dword ptr [rip+pl_flags], PLF_JOIN
    jnz 3f
    test dword ptr [rip+pl_flags], PLF_SYSTEM
    jz 2f
    mov rdi, r12
    call dc_trim
2:  mov eax, PL_SYSTEM_USER
    call pl_put
    mov r12, r15
    jmp 4f
3:  lea rsi, [rip+pl_nl]
    call pb_cstr
4:  mov [rip+pl_end], r15
    call sy_about
    test dword ptr [rip+pl_flags], PLF_USER
    jz 5f
    mov rdi, r12
    call dc_trim
5:  mov eax, PL_USER_END
    call pl_put
    jmp pl_turn

# ---- of every form ----

# The prompt begins with the token before a text, dnc_bos.  When the template begins its first turn with the same mark
# and does not write that token itself, there is one of them, as in llama.cpp.  Clobbers rax, rcx, rsi, rdi.
pl_once:
    mov qword ptr [rip+pl_fused], 0
    cmp qword ptr [rip+pl_own], 0
    jne 1f
    mov rax, [rip+dnc_bos]
    cmp rax, -1
    je 1f
    mov rdi, [rip+pbuf]
    lea rcx, [r15-10]
    cmp rcx, rdi
    jb 1f
    cmp byte ptr [rdi+5], 0xff
    jne 1f
    cmp [rdi+6], eax
    jne 1f
    lea rsi, [rdi+5]
    mov rcx, r15
    sub rcx, rsi
    rep movsb
    mov r15, rdi
    sub qword ptr [rip+pl_end], 5
    mov qword ptr [rip+pl_fused], 1
1:  ret

# The prompt is in ids.  With the tokenizer SPM the text behind a mark begins with a blank, so the model writes one that is
# not of its answer: the template puts it there again when the answer comes back in the next request.  The same where the
# template itself has the blank.  -> pl_lead; with a form of this file also pl_at, the tokens before pl_end: a kept conversation
# is that of a prompt which has as many of them (dc_match), and a decision with another text goes on there.  The text
# up to that place is made tokens once more, and compared: where it is cut, it may have others at its end.  rax = the
# tokens of the prompt, r15 = its end in pbuf, both stay.  Clobbers rcx, rdx, rsi, rdi, r8-r11.
pl_ready:
    push rax
    lea rdi, [rax*4]
    add rdi, [rip+ids]
    call sp_marked
    sete al
    movzx eax, al
    or rax, [rip+pl_gap]
    mov [rip+pl_lead], rax
    pop rax
    cmp qword ptr [rip+dnc_tpl], DT_PLAIN   # (or DT_JINJA)
    jb 3f
    push r15
    push rbx
    push r12
    mov r12, rax
    mov rbx, [rip+ids]
    mov rax, [rip+pl_ids]
    mov [rip+ids], rax
    mov r15, [rip+pl_end]
    call prompt_tokens
    mov rcx, rax
    mov rax, r12
    mov rsi, rbx
    mov rdi, [rip+pl_ids]
    mov [rip+ids], rsi
    mov [rip+n_ids], rax
    pop r12
    pop rbx
    pop r15
    cmp rcx, rax
    jb 1f
    lea rcx, [rax-1]                # (one token at the least is read)
1:  xor edx, edx
2:  cmp rdx, rcx
    jge 4f
    mov r8d, [rsi+rdx*4]
    cmp r8d, [rdi+rdx*4]
    jne 4f
    inc rdx
    jmp 2b
4:  mov [rip+pl_at], rdx
3:  ret

# From dnc_valid (zzchat.s), whose frame it has, with eax = 0: a request in the queue, and no token stands before a text.
pl_valid:
    cmp qword ptr [rip+pl_s+PL_BEGIN*16+8], 0
    jne dc_valid
    pop rbx
    ret

# eax = the token of an answer symbol, for sp_answer (zzspm.s): ZF set when a blank goes before it.
# Clobbers no general register.
pl_answer:
    cmp qword ptr [rip+pl_gap], 1
    ret
