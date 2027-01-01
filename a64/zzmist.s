# AArch64.  Written by tools/a64/port.py from src/zzmist.s: a change belongs there, or
# in tools/a64/hand/ (docs/arm64.md).  The registers have the names of a64/defs.inc.
#
# The prompt of Mistral's templates (D136), a form of zzchat.s (DT_MISTRAL):
# <s>[SYSTEM_PROMPT]TEXT[/SYSTEM_PROMPT][INST]TEXT[/INST]TEXT</s>[INST]TEXT[/INST]
# No text is trimmed, nothing stands between the turns, and an answer begins behind [/INST].  Those of
# Nemo and older have no mark for the system text: it stands in the last question, before its text, when that
# is the last message.  What a template does is in the bits MIB_* of its row in zztpl.inc.
#
# The templates have a default system text, and fine-tuned models change it:
# default_system_message = "TEXT" + today + "TEXT"
# It is taken from the file.  The hash of the template has a byte 1 for each literal and its quotes, and the
# names between them, whose meaning is said in the rest of the template; and a byte 2 for a text that is
# empty, since a template may ask whether it is.  A template that has such a byte itself is none of those known.
#
# mi_default  dc_template     finds that text, and gives the template to be hashed
# mi_known    dc_template     the row of the template
# mi_tokens   dc_tokens       the marks of the system text, and of the reasoning
# mi_prompt   dnc_prompt      the prompt of a conversation,
# mi_decide   dnc_prompt      and that of a decision
# Tools (D137): zzmtool.s.
#
# Linked in the section zcode (docs/agent-engineering.md, Code placement): nothing moves.
#
# In this file r15 = the end of the prompt that is being written: it moves on with that, and the
# comments do not say it again.
.include "defs.inc"
.equ MIB_MARKED, 2                  // the system text has marks of its own
.equ MIB_SPACED, 3                  // a blank stands behind [INST], [SYSTEM_PROMPT] and before an answer
.equ MIB_NONEMPTY, 4                // an empty system text is none
.equ MIB_UNENDED, 8                 // an answer that is the first message, or the first behind the system text, has no end
.equ MIB_UNSAID, 7                  // the default text is not used, or left out where it is empty
.equ MIB_EOS, 6                     // (DTB_EOS of zzchat.s)
.equ DT_MISTRAL, 6                  // (as in zzchat.s)
.equ MI_DATE, 10                    // bytes of a date, 2026-12-30: in the text so many times the byte
.equ MI_TODAY, 1                    // for today
.equ MI_YESTERDAY, 2                // or yesterday

.section zcode,"ax",@progbits
.globl mi_default, mi_known, mi_tokens, mi_prompt, mi_decide, mi_t_inst, mi_t_einst, mi_t_eos

mi_t_inst:
    .asciz "[INST]"
mi_t_einst:
    .asciz "[/INST]"
mi_t_eos:
    .asciz "</s>"
mi_t_sys:
    .asciz "[SYSTEM_PROMPT]"
mi_t_esys:
    .asciz "[/SYSTEM_PROMPT]"
mi_t_think:
    .asciz "[THINK]"
mi_t_ethink:
    .asciz "[/THINK]"
mi_t_said:
    .asciz "default_system_message = "
mi_nl2:
    .asciz "\n\n"
mi_blank:
    .asciz " "
mi_names:
    .byte MI_TODAY                  // the names of dates in a default text, and what follows each
    .asciz " + today + "
    .byte MI_TODAY
    .asciz " + today_date + "
    .byte MI_YESTERDAY
    .asciz " + yesterday + "
    .byte MI_YESTERDAY
    .asciz " + yesterday_date + "
    .byte 0

# The template r12 .. r13, r14 = 0 when dc_default found no text of ChatML's in it.  With a default text as
# above -> r12 .. r13 = a copy with a byte 1 for every literal, or 2 for an empty text, mi_said = the text, a date
# as MI_DATE bytes.  With one of the bytes 0 to 2 in it: r12 = r13, whose hash no template has.  The same as spoken()
# and key() of tools/chat_templates.py.  Clobbers all caller-saved registers.
.balign 4
mi_default:
    PUSH x30
    cbnz r14, 9f
    mov rsi, r12
    mov rdx, r13
    LA rdi, mi_t_inst
    bl mem_find
    cbz rax, 9f
    mov rsi, r12
81: ldrb t0w, [rsi]
    cmp t0w, #MI_YESTERDAY
    b.hi 82f
    mov r13, r12
    POP x30
    ret
82: add rsi, rsi, #1
    cmp rsi, r13
    b.lo 81b
    mov rsi, r12
    mov rdx, r13
    LA rdi, mi_t_said
    bl mem_find
    cbz rax, 9f
    PUSH rbx
    PUSH rbp
    PUSH r14
    PUSH r15
    mov rbp, rax
    mov rdi, r13                    // (neither is longer than the template: a date in the text is shorter than
    sub rdi, rdi, r12               // its name and the signs and quotes around it)
    add rdi, rdi, #1
    bl alloc
    mov r14, rax                    // r14 = the copy, rdi its end
    mov rdi, r13
    sub rdi, rdi, r12
    add rdi, rdi, #1
    bl alloc
    mov r15, rax                    // r15 = the text, rbx its end
    mov rbx, rax
    mov rdi, r14
    mov rsi, r12
    add rcx, rbp, #25
    sub rcx, rcx, r12
    REP_MOVSB
1:  cmp rsi, r13                    // a literal
    b.hs 8f
    ldrb edx, [rsi]
    cmp edx, #'"'
    b.eq 2f
    cmp edx, #'\''
    b.ne 8f
2:  add rsi, rsi, #1
    mov t0w, #1
    strb t0w, [rdi]
    add rdi, rdi, #1
3:  cmp rsi, r13
    b.hs 8f
    ldrb eax, [rsi]
    cmp eax, edx
    b.eq 5f
    add rsi, rsi, #1
    cmp eax, #13                    // (Jinja makes a line feed of it)
    b.eq 8f
    cmp eax, #0xff                  // (in pbuf it marks a token)
    b.eq 8f
    cmp eax, #'\\'
    b.ne 4f
    cmp rsi, r13
    b.hs 8f
    ldrb eax, [rsi]
    add rsi, rsi, #1
    cmp eax, #'\\'
    b.eq 4f
    cmp eax, #'"'
    b.eq 4f
    cmp eax, #'\''
    b.eq 4f
    cmp eax, #'n'
    b.ne 8f
    mov eax, #10
4:  strb eax, [rbx]
    add rbx, rbx, #1
    b 3b
5:  add rsi, rsi, #1
    LA r8, mi_names                 // a name and another literal behind it?
6:  ldrb edx, [r8]
    add r8, r8, #1
    cbz edx, 7f
    mov r9, rsi
61: ldrb t0w, [r8]
    bfi rax, t0, #0, #8
    add r8, r8, #1
    cbz eax, 63f
    cmp r9, r13
    b.hs 62f
    ldrb t0w, [r9]
    cmp eax, t0w
    b.ne 62f
    add r9, r9, #1
    b 61b
62: ldrb t0w, [r8, #-1]             // another: r8 goes behind the end of this one
    cmp t0w, #0
    add r8, r8, #1
    b.ne 62b
    sub r8, r8, #1
    b 6b
63: mov rcx, r9
    sub rcx, rcx, rsi
    REP_MOVSB
    bfi rax, rdx, #0, #8
    mov ecx, #MI_DATE
    mov t0, rdi
    mov rdi, rbx
    mov rbx, t0
    REP_STOSB
    mov t0, rdi
    mov rdi, rbx
    mov rbx, t0
    b 1b
7:  mov rax, rsi                    // or the end of the tag
    cmp rax, r13
    b.hs 8f
    ldrb t0w, [rax]
    cmp t0w, #' '
    b.ne 71f
    add rax, rax, #1
    cmp rax, r13
    b.hs 8f
71: ldrb t0w, [rax]
    cmp t0w, #'-'
    b.ne 72f
    add rax, rax, #1
72: add rcx, rax, #2
    cmp rcx, r13
    b.hi 8f
    ldrh t0w, [rax]                 // %}
    mov t1w, #0x7d25
    cmp t0w, t1w
    b.ne 8f
    mov rcx, r13
    sub rcx, rcx, rsi
    cmp rbx, r15
    b.ne 73f
    mov t0w, #2                     // (an empty text is one literal, and nothing stands behind it yet)
    strb t0w, [rdi, #-1]
73: REP_MOVSB
    mov r12, r14
    mov r13, rdi
    adrp t0, mi_said
    str r15, [t0, :lo12:mi_said]
8:  POP r15
    POP r14
    POP rbp
    POP rbx
9:  POP x30
    ret

# ecx = the row of a template of Mistral's.  Keeps rcx; clobbers rax.
mi_known:
    mov t0, #DT_MISTRAL
    adrp t1, dnc_tpl
    str t0, [t1, :lo12:dnc_tpl]
    mov t0, #5
    adrp t1, dnc_date
    str t0, [t1, :lo12:dnc_date]
    adrp t0, mi_bits
    str rcx, [t0, :lo12:mi_bits]
    ubfx t0w, ecx, #MIB_EOS, #1
    cmp wzr, t0w
    adrp t1, dnc_eos
    ldr t0, [t1, :lo12:dnc_eos]
    cinc t0, t0, lo
    adrp t2, dnc_eos
    str t0, [t2, :lo12:dnc_eos]
    tbz ecx, #2, 1f
    tbnz ecx, #7, 1f
    adrp t0, mi_said
    ldr rax, [t0, :lo12:mi_said]
    adrp t0, dnc_sys
    str rax, [t0, :lo12:dnc_sys]
1:  b mt_known

# The marks of the system text, -1 where the file has none: Nemo's tokenizer, with a later template,
# reads them as text.  Clobbers all caller-saved registers.
mi_tokens:
    PUSH x30
    LA rsi, mi_t_sys
    bl cstr_len
    bl tok_find
    adrp t0, mi_sys
    str rax, [t0, :lo12:mi_sys]
    LA rsi, mi_t_esys
    bl cstr_len
    bl tok_find
    adrp t0, mi_esys
    str rax, [t0, :lo12:mi_esys]
    adrp t1, dnc_tpl
    ldr t0, [t1, :lo12:dnc_tpl]
    cmp t0, #DT_MISTRAL
    b.ne 9f
    LA rsi, mi_t_think              // the marks of the reasoning: a model whose vocabulary has them may reason, whatever
    bl cstr_len                     // its template says of it, and what it puts between them at the beginning of an answer
    bl tok_find                     // is that.  No template opens it, and that of an earlier answer is left out.
    cmn rax, #1
    b.eq 9f
    PUSH rax
    LA rsi, mi_t_ethink
    bl cstr_len
    bl tok_find
    POP rcx
    cmn rax, #1
    b.eq 9f
    adrp t0, id_think
    str ecx, [t0, :lo12:id_think]
    adrp t0, id_ethink
    str eax, [t0, :lo12:id_ethink]
    mov t0, #1
    adrp t1, dnc_think
    str t0, [t1, :lo12:dnc_think]
    mov t0, #1
    adrp t1, dnc_plain
    str t0, [t1, :lo12:dnc_plain]
9:  POP x30
    ret

# A turn of the system or of the user begins (its text follows), and ends.  Clobber rax, rcx, rsi.
mi_osys:
    PUSH x30
    adrp t0, mi_sys
    ldr rax, [t0, :lo12:mi_sys]
    LA rsi, mi_t_sys
    cmn rax, #1
    b.eq 1f
    bl pb_special
    POP x30
    b mi_gap
1:  bl pb_cstr
    POP x30
    b mi_gap
mi_oinst:
    PUSH x30
    adrp t0, id_im_start
    ldr eax, [t0, :lo12:id_im_start]
    bl pb_special
    POP x30
mi_gap:
    adrp t1, mi_bits
    ldr t0w, [t1, :lo12:mi_bits]
    tbz t0w, #3, 1f
    LA rsi, mi_blank
    b pb_cstr
1:  ret
mi_csys:
    adrp t0, mi_esys
    ldr rax, [t0, :lo12:mi_esys]
    LA rsi, mi_t_esys
    cmn rax, #1
    b.eq pb_cstr
    b pb_special
mi_cinst:
    adrp t0, dnc_eh
    ldr rax, [t0, :lo12:dnc_eh]
    b pb_special

# The default system text, its dates those of the request.  Clobbers all caller-saved registers.
mi_own:
    PUSH x30
    PUSH r12
    PUSH r13
    PUSH r14
    bl pb_guard
    adrp t0, dnc_sys
    ldr r12, [t0, :lo12:dnc_sys]
    mov r13, r12
    adrp t1, dnc_sysn
    ldr t0, [t1, :lo12:dnc_sysn]
    add r13, r13, t0
1:  cmp r12, r13
    b.hs 5f
    ldrb eax, [r12]
    cmp eax, #0xff                  // a mark: its token
    b.eq 3f
    cmp eax, #MI_YESTERDAY
    b.ls 4f
    strb eax, [r15]
    add r15, r15, #1
    add r12, r12, #1
    b 1b
3:  strb eax, [r15]
    ldr eax, [r12, #1]
    str eax, [r15, #1]
    add r15, r15, #5
    add r12, r12, #5
    b 1b
4:  sub eax, eax, #1
    adrp t0, mi_ago
    str rax, [t0, :lo12:mi_ago]
    add r12, r12, #MI_DATE
    bl dc_today
    adrp t0, mi_ago
    str xzr, [t0, :lo12:mi_ago]
    b 1b
5:  POP r14
    POP r13
    POP r12
    POP x30
    ret

# The prompt of the conversation whose first message is rbx: dnc_prompt of zzchat.s goes on here.
mi_prompt:
    mov r14, rbx                    // r14 = the first message
    adrp t0, mi_bare
    str xzr, [t0, :lo12:mi_bare]
    adrp t1, mi_bits
    ldr t0w, [t1, :lo12:mi_bits]
    tbz t0w, #8, 13f
    bl dc_role
    mov rax, rbx
    b.ne 12f
    mov rsi, rbx
    bl js_next
12: adrp t0, mi_bare
    str rax, [t0, :lo12:mi_bare]
13: bl mt_begin                     // where the tools stand
    adrp t1, mi_bits
    ldr t0w, [t1, :lo12:mi_bits]
    tbz t0w, #2, 1f
    bl dc_role
    b.eq 1f
    adrp t1, dnc_sys
    ldr t0, [t1, :lo12:dnc_sys]
    cbz t0, 1f
    adrp t1, dnc_sysn
    ldr t0, [t1, :lo12:dnc_sysn]
    cbnz t0, 11f
    adrp t1, mi_bits
    ldr t0w, [t1, :lo12:mi_bits]
    tbnz t0w, #4, 1f
11: bl mi_osys                      // no system turn: the one of the template
    bl mi_own
    bl mt_say
    bl mi_csys
1:  adrp t1, pb_over
    ldr t0, [t1, :lo12:pb_over]
    cbnz t0, dc_long
    bl mt_here
    bl mt_turn                      // calls, or what a tool gave
    b.ne 14f
    cmp eax, #2
    b.ne 7f
    adrp t1, mi_bare
    ldr t0, [t1, :lo12:mi_bare]
    cmp rbx, t0
    b.eq 7f
    b 41f
14: bl dc_role
    b.eq 5f
    cmp eax, #2
    b.eq 4f
    bl mi_oinst
    adrp t1, mi_bits
    ldr t0w, [t1, :lo12:mi_bits]
    tbnz t0w, #2, 3f
    mov rsi, rbx
    bl js_next
    cbnz rax, 3f
    mov r12, rbx                    // the last message: the system texts stand before it
    mov rbx, r14
2:  bl dc_role
    b.ne 21f
    bl dc_content
    LA rsi, mi_nl2
    bl pb_cstr
21: mov rsi, rbx
    bl js_next
    mov rbx, rax
    cbnz rax, 2b
    mov rbx, r12
3:  bl dc_content
    bl mi_cinst
    b 7f
4:  bl mi_gap
    bl dc_content
    adrp t1, mi_bare
    ldr t0, [t1, :lo12:mi_bare]
    cmp rbx, t0
    b.eq 7f
41: adrp t0, id_im_end
    ldr eax, [t0, :lo12:id_im_end]
    bl pb_special
    b 7f
5:  adrp t1, mi_bits
    ldr t0w, [t1, :lo12:mi_bits]
    tbz t0w, #2, 7f
    mov r12, r15
    bl mi_osys
    mov r13, r15
    bl dc_content
    cmp r15, r13
    b.ne 6f
    adrp t1, mi_bits
    ldr t0w, [t1, :lo12:mi_bits]
    tbz t0w, #4, 6f
    mov r15, r12                    // an empty one: as if it were not there
    b 7f
6:  cmp rbx, r14
    b.ne 61f
    bl mt_say
61: bl mi_csys
7:  mov rsi, rbx
    bl js_next
    mov rbx, rax
    cbnz rax, 1b
    bl mt_rest
    b dc_ready

# That of a decision: what is asked is the system text, the text the question.
mi_decide:
    adrp t1, mi_bits
    ldr t0w, [t1, :lo12:mi_bits]
    tbz t0w, #2, 1f
    bl mi_osys
    bl sy_ask
    bl mi_csys
    bl mi_oinst
    b 2f
1:  bl mi_oinst
    bl sy_ask
    LA rsi, mi_nl2
    bl pb_cstr
2:  bl sy_about
    bl mi_cinst
    b dc_ready
