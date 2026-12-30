# The prompt of the plain chat templates (D143), a form of zzchat.s (DT_PLAIN): templates that do no more than put
# texts around the messages.  Such a form is data: thirteen texts, the PL_* below, and the flags PLF_*.  They are in
# zzplain.inc, which tools/plain_templates.py writes, with the hash of every template and the number of its form.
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
.equ PL_TEXTS, 13
.equ PL_ROW, PL_TEXTS*4+4           # bytes of a form: the places of the texts, and the flags
.equ PLF_SYSTEM, 1                  # the text of a role is trimmed
.equ PLF_USER, 2
.equ PLF_ANSWER, 4
.equ PLF_NONE, 8                    # an empty system text is as if it were not there
.equ PLF_JOIN, 16                   # (above)
.equ PLF_AS_USER, 32                # a later system text is a question,
.equ PLF_DROP, 64                   # or left out
.equ PLF_LATER, 128                 # it is trimmed
.equ PL_BOS, 1                      # these characters of a text stand for bos_token and eos_token
.equ PL_EOS, 2
.equ PL_FREE, 44                    # bytes for a message that sv_fits (zserve.s) counts at the least, whatever its text
.equ DT_PLAIN, 7                    # (as in zzchat.s)
.equ DC_MARK, 64                    # (as in zzchat.s)

.section zvars,"aw",@nobits
.balign 8
pl_form:    .skip 8                 # the row of the form
pl_flags:   .skip 8
pl_s:       .skip PL_TEXTS*16       # its texts: address and length, a token as byte 0xff and its id
pl_join:    .skip 8                 # the first of the system texts that the next message has to begin with, or 0
pl_open:    .skip 8                 # the begin of an answer opens the reasoning: 1 with the mark, 2 with a line feed behind it; 0 not
pl_gap:     .skip 8                 # 1: the template has a blank before the text of an answer that the begin of one has not
pl_end:     .skip 8                 # where in pbuf the turn of the answer begins, or the text of a decision,
pl_ids:     .skip 8                 # room for the tokens before that,
pl_at:      .skip 8                 # and how many of them the prompt has
pl_own:     .skip 8                 # 1: the template of the file, whichever it is, writes the token before a text itself
pl_fused:   .skip 8                 # 1: the prompt in work had that token twice
pl_lead:    .skip 8                 # 1: a blank at the begin of the answer is not of its text

.section zcode,"ax",@progbits
.balign 32
.globl pl_known, pl_tokens, pl_prompt, pl_decide, pl_once, pl_ready, pl_first, pl_answer, pl_valid, pl_at, pl_own, pl_fused, pl_lead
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
    jae dc_bad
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
    mov ecx, [rax+PL_TEXTS*4]
    mov [rip+pl_flags], rcx
    mov qword ptr [rip+dnc_tpl], DT_PLAIN
    mov ecx, [rax+PL_BEFORE*4]
    lea rax, [rip+pl_texts]
    cmp byte ptr [rax+rcx], PL_BOS
    sete al
    movzx eax, al
    mov [rip+pl_own], rax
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

# The texts of the form, with bos_token and eos_token in them and every mark as a token; the token that ends an answer; the
# reasoning.  From dc_sysmarks, behind dc_kinds.  Clobbers all caller-saved registers.
pl_tokens:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov rbx, 1                      # (what stands before everything is dnc_bos)
    xor r15d, r15d                  # r15 = bytes of all of them
1:  mov rax, [rip+pl_form]
    mov eax, [rax+rbx*4]
    lea rsi, [rip+pl_texts]
    add rsi, rax
    call pl_named
    add r15, rdx
    call dc_markup
    lea rcx, [rip+pl_s]
    mov rsi, rbx
    shl rsi, 4
    mov [rcx+rsi], rax
    mov [rcx+rsi+8], rdx
    inc rbx
    cmp rbx, PL_TEXTS
    jb 1b

    lea rbx, [rip+pl_s]             # what ends an answer: the first mark behind its text, else eos_token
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
4:  mov [rip+id_im_end], eax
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

7:  mov eax, [rip+id_think]         # the reasoning, when the vocabulary has both marks: whatever the template says, what
    mov edx, [rip+id_ethink]        # the model puts between them at the begin of an answer is that
    cmp eax, -1
    je 8f
    cmp edx, -1
    jne 9f
8:  mov dword ptr [rip+id_think], -1
    mov dword ptr [rip+id_ethink], -1
    jmp 13f
9:  mov qword ptr [rip+dnc_think], 1
    mov qword ptr [rip+dnc_plain], 1
    mov rsi, [rbx+PL_BEGIN*16]      # does the begin of an answer open it?  r12 = behind the mark, 0: closed again
    mov rcx, [rbx+PL_BEGIN*16+8]
    add rcx, rsi                    # rcx = the end
    xor r12d, r12d
10: cmp rsi, rcx
    jae 12f
    cmp byte ptr [rsi], 0xff
    jne 11f
    mov r8d, [rsi+1]
    add rsi, 5
    cmp r8d, eax
    cmove r12, rsi
    cmp r8d, edx
    jne 10b
    xor r12d, r12d
    jmp 10b
11: inc rsi
    jmp 10b
12: test r12, r12
    jz 13f
    mov qword ptr [rip+dnc_plain], 2
    inc qword ptr [rip+pl_open]
    cmp r12, rcx
    je 13f
    inc qword ptr [rip+pl_open]

13: mov rsi, [rbx+PL_ANSWER*16]     # a blank before the text of an answer?
    mov rdi, [rbx+PL_BEGIN*16]
    mov rcx, [rbx+PL_BEGIN*16+8]
    cmp rcx, [rbx+PL_ANSWER*16+8]
    jae 14f
    test rcx, rcx
    jz 17f
    repe cmpsb
    jne 14f
17:
    cmp byte ptr [rsi], ' '
    jne 14f
    mov qword ptr [rip+pl_gap], 1

14: mov rax, [rbx+PL_USER*16+8]     # sv_most (zserve.s): the bytes of a request of which no more tokens than the context
    add rax, [rbx+PL_USER_END*16+8] # has can come.  The texts once,
    mov rcx, [rbx+PL_ANSWER*16+8]
    add rcx, [rbx+PL_ANSWER_END*16+8]
    cmp rcx, rax
    cmova rax, rcx
    mov rcx, [rbx+PL_LATER*16+8]
    add rcx, [rbx+PL_LATER_END*16+8]
    cmp rcx, rax
    cmova rax, rcx                  # and with every message rax bytes
    mov rcx, rax
    mov rax, [rip+sv_most]
    sub rax, r15
    jbe 15f
    cmp rcx, PL_FREE
    jbe 16f
    imul rax, rax, PL_FREE
    xor edx, edx
    div rcx
    test rax, rax
    jnz 16f
15: mov eax, 1
16: mov [rip+sv_most], rax
    mov edi, (MAX_CTX+8)*4          # (as many as prompt_tokens may write)
    call alloc
    mov [rip+pl_ids], rax
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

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

# From dnc_prompt (zzchat.s), whose frame it has: rbx = the first message, r15 = behind the token before a text.
pl_prompt:
    mov qword ptr [rip+pl_join], 0
    call pl_skip
    mov r12d, PL_FIRST              # r12 = what stands before the next question,
    mov r13, -1                     # r13 = what is still to be written before anything else, -1 = nothing
    test dword ptr [rip+pl_flags], PLF_JOIN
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
    mov eax, PL_SYSTEM
    call pl_put
    mov edx, PLF_SYSTEM
    call pl_text
    mov r12d, PL_SYSTEM_USER
    mov r13d, PL_SYSTEM_END
    jmp 11f
5:  mov eax, PL_BARE
    call pl_put
6:  test rbx, rbx
    jz 12f
    cmp qword ptr [rip+pb_over], 0
    jne dc_long
    call dc_role
    cmp eax, 1
    je 9f
    ja 8f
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
8:  call pl_close
    mov eax, PL_ANSWER
    call pl_put
    mov edx, PLF_ANSWER
    call pl_text
    mov eax, PL_ANSWER_END
    jmp 10f
9:  mov eax, r12d
    call pl_put
    mov edx, PLF_USER
    call pl_text
    mov eax, PL_USER_END
10: call pl_put
    mov r12d, PL_USER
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

pl_close:
    mov rax, r13
    test rax, rax
    jns pl_put
    ret

# That of a decision: what is asked is the system text, the text the question.
pl_decide:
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
    cmp qword ptr [rip+dnc_tpl], DT_PLAIN
    jne 3f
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
pl_answer:
    cmp qword ptr [rip+pl_gap], 1
    ret
