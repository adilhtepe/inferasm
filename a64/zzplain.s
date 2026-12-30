# AArch64.  Written by tools/a64/port.py from src/zzplain.s: a change belongs there, or
# in tools/a64/hand/ (docs/arm64.md).  The registers have the names of a64/defs.inc.
#
# The prompt of the plain chat templates (D143), a form of zzchat.s (DT_PLAIN): templates that do no more than put
# texts around the messages.  Such a form is data: thirteen texts, the PL_* below, and the flags PLF_*.  They are in
# zzplain.inc, which tools/plain_templates.py writes, with the hash of every template and the number of its form.
#
# pl_known    dc_template     the form of a template that zztpl.inc does not have
# pl_tokens   dc_sysmarks     its texts, with the marks in them as tokens, and what ends an answer
# pl_prompt   dnc_prompt      the prompt of a conversation,
# pl_decide   dnc_prompt      and that of a decision
# pl_once, pl_ready  dc_ready, for every form: one token at the begin of a prompt, not two, and what is to be known
# of it before the answer: whether that begins with a blank, and where the text of a decision does
#
# A template without a place for a system text gets it as llama.cpp gives it: at the begin of the text of the first
# other message, with a line feed behind it (PLF_JOIN).
# Linked in the section zcode (docs/agent-engineering.md, Code placement): nothing moves.
.include "defs.inc"
.equ DN_NUMBERS, 1
.include "dense.inc"
.equ PL_BEFORE, 0                   // the token before everything, when the template writes it
.equ PL_BARE, 1                     // where the conversation begins without a system text: the default one
.equ PL_FIRST, 2                    // before a question that is the first message
.equ PL_USER, 3                     // before any other,
.equ PL_USER_END, 4                 // and behind each
.equ PL_ANSWER, 5                   // around an answer
.equ PL_ANSWER_END, 6
.equ PL_SYSTEM, 7                   // before a system text that is the first message,
.equ PL_SYSTEM_END, 8               // behind it,
.equ PL_SYSTEM_USER, 9              // or this where a question follows
.equ PL_LATER, 10                   // around a later one
.equ PL_LATER_END, 11
.equ PL_BEGIN, 12                   // the answer begins
.equ PL_TEXTS, 13
.equ PL_ROW, PL_TEXTS*4+4           // bytes of a form: the places of the texts, and the flags
.equ PLF_SYSTEM, 1                  // the text of a role is trimmed
.equ PLF_USER, 2
.equ PLF_ANSWER, 4
.equ PLF_NONE, 8                    // an empty system text is as if it were not there
.equ PLF_JOIN, 16                   // (above)
.equ PLF_AS_USER, 32                // a later system text is a question,
.equ PLF_DROP, 64                   // or left out
.equ PLF_LATER, 128                 // it is trimmed
.equ PL_BOS, 1                      // these characters of a text stand for bos_token and eos_token
.equ PL_EOS, 2
.equ PL_FREE, 44                    // bytes for a message that sv_fits (zserve.s) counts at the least, whatever its text
.equ DT_PLAIN, 7                    // (as in zzchat.s)
.equ DC_MARK, 64                    // (as in zzchat.s)

.section zvars,"aw",@nobits
.balign 8
pl_form:
    .skip 8                         // the row of the form
pl_flags:
    .skip 8
pl_s:
    .skip PL_TEXTS*16               // its texts: address and length, a token as byte 0xff and its id
pl_join:
    .skip 8                         // the first of the system texts that the next message has to begin with, or 0
pl_open:
    .skip 8                         // the begin of an answer opens the reasoning: 1 with the mark, 2 with a line feed behind it; 0 not
pl_gap:
    .skip 8                         // 1: the template has a blank before the text of an answer that the begin of one has not
pl_end:
    .skip 8                         // where in pbuf the turn of the answer begins, or the text of a decision,
pl_ids:
    .skip 8                         // room for the tokens before that,
pl_at:
    .skip 8                         // and how many of them the prompt has
pl_own:
    .skip 8                         // 1: the template of the file, whichever it is, writes the token before a text itself
pl_fused:
    .skip 8                         // 1: the prompt in work had that token twice
pl_lead:
    .skip 8                         // 1: a blank at the begin of the answer is not of its text

.section zcode,"ax",@progbits
.globl pl_known, pl_tokens, pl_prompt, pl_decide, pl_once, pl_ready, pl_first, pl_answer, pl_valid, pl_at, pl_own, pl_fused, pl_lead
.weak dn_first, dn_tokid, dm_kbos, dm_keos, gn_end, gn_nend, find_kv, tok_find // (as in zzchat.s)

pl_ktpl:
    .asciz "tokenizer.chat_template"
pl_nl:
    .asciz "\n"
pl_nl2:
    .asciz "\n\n"
.balign 8
.include "zzplain.inc"

# ---- the start ----

# The template of the file, whose hash dc_template has not found in zztpl.inc: is it one of these?  Here every byte
# counts, a default system text too.  -> dnc_tpl, dnc_bos and the form; ends the program when it is none.  Clobbers all
# caller-saved registers.
.balign 4
pl_known:
    PUSH x30
    LA rsi, pl_ktpl
    bl find_kv
    ldr rsi, [rax, #K_VAL]          // (dc_template has looked at its kind)
    ldr rdx, [rsi]
    add rsi, rsi, #8
    movz rax, #0x2325               // FNV-1a
    movk rax, #0x8422, lsl #16
    movk rax, #0x9ce4, lsl #32
    movk rax, #0xcbf2, lsl #48
    movz r9, #0x1b3
    movk r9, #0x100, lsl #32
1:  cbz rdx, 2f
    ldrb ecx, [rsi]
    eor rax, rax, rcx
    mul rax, rax, r9
    add rsi, rsi, #1
    sub rdx, rdx, #1
    b 1b
2:  LA rsi, pl_rows
    LA rdx, pl_rend
3:  cmp rsi, rdx
    b.lo 199f
    POP x30
    b dc_bad
199:
    ldr rcx, [rsi]
    add rsi, rsi, #8
    mov r8, rcx
    eor r8, r8, rax
    lsr r8, r8, #16
    cmp r8, #0
    b.ne 3b
    uxth ecx, ecx
    mov t0w, #PL_ROW
    mul ecx, ecx, t0w
    LA rax, pl_forms
    add rax, rax, rcx
    adrp t0, pl_form
    str rax, [t0, :lo12:pl_form]
    ldr ecx, [rax, #(PL_TEXTS*4)]
    adrp t0, pl_flags
    str rcx, [t0, :lo12:pl_flags]
    mov t0, #DT_PLAIN
    adrp t1, dnc_tpl
    str t0, [t1, :lo12:dnc_tpl]
    ldr ecx, [rax]
    LA rax, pl_texts
    ldrb t0w, [rax, rcx]
    cmp t0w, #PL_BOS
    cset eax, eq
    adrp t0, pl_own
    str rax, [t0, :lo12:pl_own]
# The token before every text, if the tokenizer or the template (pl_own) puts one there: one, also where both do
# -> dnc_bos.  Clobbers all caller-saved registers.
    b .Lpl_first_in
pl_first:
    PUSH x30
.Lpl_first_in:
    bl dn_first
    adrp t0, dnc_bos
    str rax, [t0, :lo12:dnc_bos]
    cmn rax, #1
    b.ne 1f
    adrp t1, pl_own
    ldr t0, [t1, :lo12:pl_own]
    cbz t0, 1f
    LA rsi, dm_kbos
    bl dn_tokid
    adrp t0, dnc_bos
    str rax, [t0, :lo12:dnc_bos]
1:  POP x30
    ret

# The texts of the form, with bos_token and eos_token in them and every mark as a token; the token that ends an answer; the
# reasoning.  From dc_sysmarks, behind dc_kinds.  Clobbers all caller-saved registers.
pl_tokens:
    PUSH x30
    PUSH rbx
    PUSH r12
    PUSH r13
    PUSH r14
    PUSH r15
    mov rbx, #1                     // (what stands before everything is dnc_bos)
    mov r15d, #0                    // r15 = bytes of all of them
1:  adrp t0, pl_form
    ldr rax, [t0, :lo12:pl_form]
    ldr eax, [rax, rbx, lsl #2]
    LA rsi, pl_texts
    add rsi, rsi, rax
    bl pl_named
    add r15, r15, rdx
    bl dc_markup
    LA rcx, pl_s
    mov rsi, rbx
    lsl rsi, rsi, #4
    str rax, [rcx, rsi]
    add t0, rcx, rsi
    str rdx, [t0, #8]
    add rbx, rbx, #1
    cmp rbx, #PL_TEXTS
    b.lo 1b

    LA rbx, pl_s                    // what ends an answer: the first mark behind its text, else eos_token
    ldr rsi, [rbx, #(PL_ANSWER_END*16)]
    ldr rcx, [rbx, #(PL_ANSWER_END*16+8)]
2:  cbz rcx, 3f
    ldr eax, [rsi, #1]
    ldrb t0w, [rsi]
    cmp t0w, #0xff
    b.eq 4f
    add rsi, rsi, #1
    sub rcx, rcx, #1
    b 2b
3:  LA rsi, dm_keos
    bl dn_tokid
    cmn rax, #1
    b.ne 4f
    adrp t0, gn_end                 // (or any other that ends a text)
    ldr eax, [t0, :lo12:gn_end]
    adrp t1, gn_nend
    ldr t0, [t1, :lo12:gn_nend]
    cbnz t0, 4f
    LA rsi, dc_e_tok
    POP x30
    b die
4:  adrp t0, id_im_end
    str eax, [t0, :lo12:id_im_end]
    adrp t0, id_im_start
    str eax, [t0, :lo12:id_im_start]
    LA rdx, gn_end
    adrp t0, gn_nend
    ldr rcx, [t0, :lo12:gn_nend]
    mov rsi, rcx
5:  subs rcx, rcx, #1
    b.mi 6f
    ldr t0w, [rdx, rcx, lsl #2]
    cmp t0w, eax
    b.ne 5b
    b 7f
6:  cmp rsi, #DN_NEND
    b.hs 7f
    str eax, [rdx, rsi, lsl #2]
    adrp t1, gn_nend
    ldr t0, [t1, :lo12:gn_nend]
    add t0, t0, #1
    adrp t2, gn_nend
    str t0, [t2, :lo12:gn_nend]

7:  adrp t0, id_think               // the reasoning, when the vocabulary has both marks: whatever the template says, what
    ldr eax, [t0, :lo12:id_think]
    adrp t0, id_ethink              // the model puts between them at the begin of an answer is that
    ldr edx, [t0, :lo12:id_ethink]
    cmn eax, #1
    b.eq 8f
    cmn edx, #1
    b.ne 9f
8:  mov t0w, #-1
    adrp t1, id_think
    str t0w, [t1, :lo12:id_think]
    mov t0w, #-1
    adrp t1, id_ethink
    str t0w, [t1, :lo12:id_ethink]
    b 13f
9:  mov t0, #1
    adrp t1, dnc_think
    str t0, [t1, :lo12:dnc_think]
    mov t0, #1
    adrp t1, dnc_plain
    str t0, [t1, :lo12:dnc_plain]
    ldr rsi, [rbx, #(PL_BEGIN*16)]  // does the begin of an answer open it?  r12 = behind the mark, 0: closed again
    ldr rcx, [rbx, #(PL_BEGIN*16+8)]
    add rcx, rcx, rsi               // rcx = the end
    mov r12d, #0
10: cmp rsi, rcx
    b.hs 12f
    ldrb t0w, [rsi]
    cmp t0w, #0xff
    b.ne 11f
    ldr r8d, [rsi, #1]
    add rsi, rsi, #5
    cmp r8d, eax
    csel r12, rsi, r12, eq
    cmp r8d, edx
    b.ne 10b
    mov r12d, #0
    b 10b
11: add rsi, rsi, #1
    b 10b
12: cbz r12, 13f
    mov t0, #2
    adrp t1, dnc_plain
    str t0, [t1, :lo12:dnc_plain]
    adrp t1, pl_open
    ldr t0, [t1, :lo12:pl_open]
    add t0, t0, #1
    adrp t2, pl_open
    str t0, [t2, :lo12:pl_open]
    cmp r12, rcx
    b.eq 13f
    adrp t1, pl_open
    ldr t0, [t1, :lo12:pl_open]
    add t0, t0, #1
    adrp t2, pl_open
    str t0, [t2, :lo12:pl_open]

13: ldr rsi, [rbx, #(PL_ANSWER*16)] // a blank before the text of an answer?
    ldr rdi, [rbx, #(PL_BEGIN*16)]
    ldr rcx, [rbx, #(PL_BEGIN*16+8)]
    ldr t0, [rbx, #(PL_ANSWER*16+8)]
    cmp rcx, t0
    b.hs 14f
    cbz rcx, 17f
    REPE_CMPSB
    b.ne 14f
17: ldrb t0w, [rsi]
    cmp t0w, #' '
    b.ne 14f
    mov t0, #1
    adrp t1, pl_gap
    str t0, [t1, :lo12:pl_gap]

14: ldr rax, [rbx, #(PL_USER*16+8)] // sv_most (zserve.s): the bytes of a request of which no more tokens than the context
    ldr t0, [rbx, #(PL_USER_END*16+8)] // has can come.  The texts once,
    add rax, rax, t0
    ldr rcx, [rbx, #(PL_ANSWER*16+8)]
    ldr t0, [rbx, #(PL_ANSWER_END*16+8)]
    add rcx, rcx, t0
    cmp rcx, rax
    csel rax, rcx, rax, hi
    ldr rcx, [rbx, #(PL_LATER*16+8)]
    ldr t0, [rbx, #(PL_LATER_END*16+8)]
    add rcx, rcx, t0
    cmp rcx, rax
    csel rax, rcx, rax, hi          // and with every message rax bytes
    mov rcx, rax
    adrp t0, sv_most
    ldr rax, [t0, :lo12:sv_most]
    subs rax, rax, r15
    b.ls 15f
    cmp rcx, #PL_FREE
    b.ls 16f
    mov t0, #PL_FREE
    mul rax, rax, t0
    mov edx, #0
    udiv t0, rax, rcx
    msub rdx, t0, rcx, rax
    mov rax, t0
    cbnz rax, 16f
15: mov eax, #1
16: adrp t0, sv_most
    str rax, [t0, :lo12:sv_most]
    movz edi, #0x20                 // (as many as prompt_tokens may write)
    movk edi, #0x10, lsl #16
    bl alloc
    adrp t0, pl_ids
    str rax, [t0, :lo12:pl_ids]
    POP r15
    POP r14
    POP r13
    POP r12
    POP rbx
    POP x30
    ret

# The text rsi with the texts of the two tokens in the places of PL_BOS and PL_EOS, nothing for one the file does not
# name -> rsi = a new one, rdx = its length.  Clobbers all caller-saved registers, r12 to r14.
pl_named:
    PUSH x30
    mov r12, rsi
    bl cstr_len
    mov r13, rdx                    // r13 = the bytes it will have
    mov rsi, r12
1:  ldrb eax, [rsi]
    cbz eax, 3f
    add rsi, rsi, #1
    cmp eax, #PL_EOS
    b.hi 1b
    PUSH rsi
    bl pl_name
    POP rsi
    add r13, r13, rdx
    b 1b
3:  add rdi, r13, #1
    bl alloc
    mov r14, rax
    mov rdi, rax
4:  ldrb eax, [r12]
    add r12, r12, #1
    cbz eax, 6f
    cmp eax, #PL_EOS
    b.ls 5f
    strb eax, [rdi], #1
    b 4b
5:  PUSH rdi
    bl pl_name
    POP rdi
    mov rsi, rax
    mov rcx, rdx
    REP_MOVSB
    b 4b
6:  mov rsi, r14
    mov rdx, rdi
    sub rdx, rdx, r14
    POP x30
    ret

# eax = PL_BOS or PL_EOS -> rax, rdx = the text of the token.  Clobbers all caller-saved registers.
pl_name:
    PUSH x30
    LA rsi, dm_kbos
    LA rdx, dm_keos
    cmp eax, #PL_BOS
    csel rsi, rdx, rsi, ne
    bl dn_tokid
    mov edx, #0
    cmn rax, #1
    b.eq 1f
    mov edi, eax
    bl tok_piece
    cmp rdx, #DC_MARK               // (dc_markup finds no longer one)
    b.hi 2f
1:  POP x30
    ret
2:  LA rsi, dc_e_tok
    POP x30
    b die

# ---- a prompt ----

# eax = PL_*: this text of the form goes to the prompt.  Clobbers rax, rcx, rdx, rsi, rdi.
pl_put:
    PUSH x30
    lsl eax, eax, #4
    LA rdx, pl_s
    add rdx, rdx, rax
    bl pb_guard
    ldr rsi, [rdx]
    ldr rcx, [rdx, #8]
    mov rdi, r15
    REP_MOVSB
    mov r15, rdi
    POP x30
    ret

# The next message -> rbx, 0 = none.  pl_skip: rbx, when it is not a system text that is as if it were not there.
# Clobbers all caller-saved registers.
pl_next:
    PUSH x30
.Lpl_next_in:
    mov rsi, rbx
    bl js_next
    mov rbx, rax
    b .Lpl_skip_in
pl_skip:
    PUSH x30
.Lpl_skip_in:
    adrp t1, pl_flags
    ldr t0w, [t1, :lo12:pl_flags]
    tbz t0w, #3, 1f
    cbz rbx, 1f
    bl dc_role
    b.ne 1f
    PUSH r15
    bl dc_content
    POP rax
    adrp t1, pb_over
    ldr t0, [t1, :lo12:pb_over]
    cbnz t0, 1f
    cmp rax, r15
    mov r15, rax
    b.eq .Lpl_next_in
1:  POP x30
    ret

# The text of the message rbx (0: none), edx = the flag that says whether it is trimmed; the system texts from pl_join on
# up to that message before it, each with a line feed, but for one that is the last.  Clobbers all caller-saved registers, r14.
pl_text:
    PUSH x30
    PUSH rdx
    mov r14, r15
    adrp t0, pl_join
    ldr rax, [t0, :lo12:pl_join]
    cbz rax, 3f
    adrp t0, pl_join
    str xzr, [t0, :lo12:pl_join]
    PUSH rbx
    mov rbx, rax
1:  bl dc_content
    LA rsi, pl_nl
    bl pb_cstr
    bl pl_next
    ldr t0, [sp]
    cmp rbx, t0
    b.ne 1b
    POP rbx
    cbnz rbx, 3f
    sub r15, r15, #1
    b 4f
3:  bl dc_content
4:  POP rdx
    adrp t1, pl_flags
    ldr t0w, [t1, :lo12:pl_flags]
    tst t0w, edx
    b.eq 5f
    mov rdi, r14
    POP x30
    b dc_trim
5:  POP x30
    ret

# From dnc_prompt (zzchat.s), whose frame it has: rbx = the first message, r15 = behind the token before a text.
pl_prompt:
    adrp t0, pl_join
    str xzr, [t0, :lo12:pl_join]
    bl pl_skip
    mov r12d, #PL_FIRST             // r12 = what stands before the next question,
    mov r13, #-1                    // r13 = what is still to be written before anything else, -1 = nothing
    adrp t1, pl_flags
    ldr t0w, [t1, :lo12:pl_flags]
    tbz t0w, #4, 3f
    mov r14, rbx
1:  cbz rbx, 2f
    bl dc_role
    b.ne 2f
    bl pl_next
    b 1b
2:  cmp r14, rbx
    b.eq 5f
    adrp t0, pl_join
    str r14, [t0, :lo12:pl_join]
    mov eax, #PL_BARE
    bl pl_put
    cbnz rbx, 6f
    b 9f                            // (system texts alone are a question)
3:  cbz rbx, 5f
    bl dc_role
    b.ne 5f
    mov eax, #PL_SYSTEM
    bl pl_put
    mov edx, #PLF_SYSTEM
    bl pl_text
    mov r12d, #PL_SYSTEM_USER
    mov r13d, #PL_SYSTEM_END
    b 11f
5:  mov eax, #PL_BARE
    bl pl_put
6:  cbz rbx, 12f
    adrp t1, pb_over
    ldr t0, [t1, :lo12:pb_over]
    cbnz t0, dc_long
    bl dc_role
    cmp eax, #1
    b.eq 9f
    b.hi 8f
    adrp t1, pl_flags
    ldr t0w, [t1, :lo12:pl_flags]
    tbnz t0w, #6, 11f
    adrp t1, pl_flags
    ldr t0w, [t1, :lo12:pl_flags]
    tbnz t0w, #5, 9f
    bl pl_close
    mov eax, #PL_LATER
    bl pl_put
    mov edx, #PLF_LATER
    bl pl_text
    mov eax, #PL_LATER_END
    b 10f
8:  bl pl_close
    mov eax, #PL_ANSWER
    bl pl_put
    mov edx, #PLF_ANSWER
    bl pl_text
    mov eax, #PL_ANSWER_END
    b 10f
9:  mov eax, r12d
    bl pl_put
    mov edx, #PLF_USER
    bl pl_text
    mov eax, #PL_USER_END
10: bl pl_put
    mov r12d, #PL_USER
    mov r13, #-1
    cbz rbx, 12f
11: bl pl_next
    b 6b
12: adrp t1, pb_over
    ldr t0, [t1, :lo12:pb_over]
    cbnz t0, dc_long
    bl pl_close
    adrp t0, pl_end
    str r15, [t0, :lo12:pl_end]
pl_turn:
    mov eax, #PL_BEGIN
    bl pl_put
    adrp t1, pl_open
    ldr t0, [t1, :lo12:pl_open]
    cbz t0, dc_ready
    adrp t1, th_eff
    ldr t0w, [t1, :lo12:th_eff]
    cbnz t0w, dc_ready
    LA rsi, pl_nl2                  // no reasoning in an answer that must be JSON, nor in a decision: it is closed
    LA rax, pl_nl
    adrp t1, pl_open
    ldr t0, [t1, :lo12:pl_open]
    cmp t0, #1
    csel rsi, rax, rsi, ne
    bl pb_cstr
    adrp t0, id_ethink
    ldr eax, [t0, :lo12:id_ethink]
    bl pb_special
    LA rsi, pl_nl2
    bl pb_cstr
    b dc_ready

pl_close:
    mov rax, r13
    cmp rax, #0
    b.pl pl_put
    ret

# That of a decision: what is asked is the system text, the text the question.
pl_decide:
    mov eax, #PL_SYSTEM
    adrp t1, pl_flags
    ldr t0w, [t1, :lo12:pl_flags]
    tbz t0w, #4, 1f
    mov eax, #PL_BARE
    bl pl_put
    mov eax, #PL_FIRST
1:  bl pl_put
    bl pl_once
    mov r12, r15                    // r12 = where the text to be trimmed begins
    bl sy_ask
    adrp t1, pl_flags
    ldr t0w, [t1, :lo12:pl_flags]
    tbnz t0w, #4, 3f
    adrp t1, pl_flags
    ldr t0w, [t1, :lo12:pl_flags]
    tbz t0w, #0, 2f
    mov rdi, r12
    bl dc_trim
2:  mov eax, #PL_SYSTEM_USER
    bl pl_put
    mov r12, r15
    b 4f
3:  LA rsi, pl_nl
    bl pb_cstr
4:  adrp t0, pl_end
    str r15, [t0, :lo12:pl_end]
    bl sy_about
    adrp t1, pl_flags
    ldr t0w, [t1, :lo12:pl_flags]
    tbz t0w, #1, 5f
    mov rdi, r12
    bl dc_trim
5:  mov eax, #PL_USER_END
    bl pl_put
    b pl_turn

# ---- of every form ----

# The prompt begins with the token before a text, dnc_bos.  When the template begins its first turn with the same mark
# and does not write that token itself, there is one of them, as in llama.cpp.  Clobbers rax, rcx, rsi, rdi.
pl_once:
    adrp t0, pl_fused
    str xzr, [t0, :lo12:pl_fused]
    adrp t1, pl_own
    ldr t0, [t1, :lo12:pl_own]
    cbnz t0, 1f
    adrp t0, dnc_bos
    ldr rax, [t0, :lo12:dnc_bos]
    cmn rax, #1
    b.eq 1f
    adrp t0, pbuf
    ldr rdi, [t0, :lo12:pbuf]
    sub rcx, r15, #10
    cmp rcx, rdi
    b.lo 1f
    ldrb t0w, [rdi, #5]
    cmp t0w, #0xff
    b.ne 1f
    ldr t0w, [rdi, #6]
    cmp t0w, eax
    b.ne 1f
    add rsi, rdi, #5
    mov rcx, r15
    sub rcx, rcx, rsi
    REP_MOVSB
    mov r15, rdi
    adrp t1, pl_end
    ldr t0, [t1, :lo12:pl_end]
    sub t0, t0, #5
    adrp t2, pl_end
    str t0, [t2, :lo12:pl_end]
    mov t0, #1
    adrp t1, pl_fused
    str t0, [t1, :lo12:pl_fused]
1:  ret

# The prompt is in ids.  With the tokenizer SPM the text behind a mark begins with a blank, so the model writes one that is
# not of its answer: the template puts it there again when the answer comes back in the next request.  The same where the
# template itself has the blank.  -> pl_lead; with a form of this file also pl_at, the tokens before pl_end: a kept conversation
# is that of a prompt which has as many of them (dc_match), and a decision with another text goes on there.  The text
# up to that place is made tokens once more, and compared: where it is cut, it may have others at its end.  rax = the
# tokens of the prompt, r15 = its end in pbuf, both stay.  Clobbers rcx, rdx, rsi, rdi, r8-r11.
pl_ready:
    PUSH x30
    PUSH rax
    lsl rdi, rax, #2
    adrp t1, ids
    ldr t0, [t1, :lo12:ids]
    add rdi, rdi, t0
    bl sp_marked
    cset eax, eq
    adrp t1, pl_gap
    ldr t0, [t1, :lo12:pl_gap]
    orr rax, rax, t0
    adrp t0, pl_lead
    str rax, [t0, :lo12:pl_lead]
    POP rax
    adrp t1, dnc_tpl
    ldr t0, [t1, :lo12:dnc_tpl]
    cmp t0, #DT_PLAIN
    b.ne 3f
    PUSH r15
    PUSH rbx
    PUSH r12
    mov r12, rax
    adrp t0, ids
    ldr rbx, [t0, :lo12:ids]
    adrp t0, pl_ids
    ldr rax, [t0, :lo12:pl_ids]
    adrp t0, ids
    str rax, [t0, :lo12:ids]
    adrp t0, pl_end
    ldr r15, [t0, :lo12:pl_end]
    bl prompt_tokens
    mov rcx, rax
    mov rax, r12
    mov rsi, rbx
    adrp t0, pl_ids
    ldr rdi, [t0, :lo12:pl_ids]
    adrp t0, ids
    str rsi, [t0, :lo12:ids]
    adrp t0, n_ids
    str rax, [t0, :lo12:n_ids]
    POP r12
    POP rbx
    POP r15
    cmp rcx, rax
    b.lo 1f
    sub rcx, rax, #1                // (one token at the least is read)
1:  mov edx, #0
2:  cmp rdx, rcx
    b.ge 4f
    ldr r8d, [rsi, rdx, lsl #2]
    ldr t0w, [rdi, rdx, lsl #2]
    cmp r8d, t0w
    b.ne 4f
    add rdx, rdx, #1
    b 2b
4:  adrp t0, pl_at
    str rdx, [t0, :lo12:pl_at]
3:  POP x30
    ret

# From dnc_valid (zzchat.s), whose frame it has, with eax = 0: a request in the queue, and no token stands before a text.
pl_valid:
    adrp t1, pl_s+PL_BEGIN*16+8
    ldr t0, [t1, :lo12:pl_s+PL_BEGIN*16+8]
    cbnz t0, dc_valid
    POP rbx
    POP x30
    ret

# eax = the token of an answer symbol, for sp_answer (zzspm.s): ZF set when a blank goes before it.
pl_answer:
    adrp t1, pl_gap
    ldr t0, [t1, :lo12:pl_gap]
    cmp t0, #1
    ret
