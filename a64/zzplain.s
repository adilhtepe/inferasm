# AArch64.  Written by tools/a64/port.py from src/zzplain.s: a change belongs there, or
# in tools/a64/hand/ (docs/arm64.md).  The registers have the names of a64/defs.inc.
#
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
#
# In this file r15 = the end of the prompt that is being written: it moves on with that, and the
# comments do not say it again.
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
.equ PL_REASON, 13                  // around the reasoning of an earlier answer, between PL_ANSWER and its text,
.equ PL_REASONED, 14
.equ PL_NONE, 15                    // or this where it has none to show
.equ PL_TEXTS, 16
.equ PL_SHUT, 16                    // in work one more: PL_ANSWER_END without its last byte, for PLF_TIGHT
.equ PL_HEAD, 17                    // with tools: before the system text that is the first message,
.equ PL_LIST, 18                    // between that and the tools,
.equ PL_TAIL, 19                    // and behind them;
.equ PL_BARED, 20                   // before them without one,
.equ PL_BARED_END, 21               // and behind;
.equ PL_GAVE, 22                    // before what the first tool gave,
.equ PL_GAVE_NEXT, 23               // between two,
.equ PL_GAVE_END, 24                // and behind the last
.equ PL_SLOTS, 25
.equ PL_OFF, PL_TEXTS+1             // behind the places of the texts the flags, the number of the form without reasoning,
.equ PL_TOOLS, PL_TEXTS+2           // and that of its tools, counted from 1, or 0
.equ PL_ROW, PL_TEXTS*4+12          // bytes of a form
.equ PLT_TEXTS, 8                   // the tools: the places of the texts from PL_HEAD on, and the flags:
.equ PLT_ROW, PLT_TEXTS*4+4
.equ PLW_CUT, 1                     // before the first call stands a line feed if the answer has a text without its reasoning,
.equ PLW_SENT, 2                    // or one as it came (neither: as it is written)
.equ PLW_AHEAD, 4                   // the tools stand before the system text
.equ PLW_UNOPENED, 8                // what a tool gave opens no turn when it is the first message
.equ PLW_FORM, 8                    // from this bit on dh_form
.equ PLF_SYSTEM, 1                  // the text of a role is trimmed
.equ PLF_USER, 2
.equ PLF_ANSWER, 4
.equ PLF_NONE, 8                    // an empty system text is as if it were not there
.equ PLF_JOIN, 16                   // (above)
.equ PLF_AS_USER, 32                // a later system text is a question,
.equ PLF_DROP, 64                   // or left out
.equ PLF_LATER, 128                 // it is trimmed
.equ PLF_SPLIT, 1 << 8              // an answer with </think> has its reasoning before that,
.equ PLF_FIELD, 1 << 9              // it is written, also that of reasoning_content,
.equ PLF_BEHIND, 1 << 10            // but only behind the last question,
.equ PLF_LAST, 1 << 11              // and there that of the last message, also where it has none
.equ PLF_INNER, 1 << 12             // without the line feeds around it,
.equ PLF_BARE, 1 << 13              // or the white space
.equ PLF_FEEDS, 1 << 14             // the text of an answer has no line feeds at its begin,
.equ PLF_SHOWN, 1 << 15             // or that of one whose reasoning is written
.equ PLF_UNCUT, 1 << 16             // the last message has neither PLF_SPLIT nor PLF_FEEDS
.equ PLF_LEFT, 1 << 17              // a text with one of the marks left in it, and without reasoning, is written as it is
.equ PLF_WRAPPED, 1 << 18           // what a tool gave is no question
.equ PLF_FOUND, 1 << 19             // reasoning of nothing is some
.equ PLF_TAIL, 1 << 20              // the system text stands in the last question, when that is the last message
.equ PLF_TIGHT, 1 << 21             // an answer that is the last message has no line feed behind it
.equ PLF_PLACES, PLF_BEHIND|PLF_LAST|PLF_UNCUT|PLF_TAIL|PLF_TIGHT // the flags for which pl_scan looks
.equ PL_BOS, 1                      // these characters of a text stand for bos_token and eos_token
.equ PL_EOS, 2
.equ PL_FREE, 44                    // bytes for a message that sv_fits (zserve.s) counts at the least, whatever its text
.equ DT_PLAIN, 7                    // (as in zzchat.s)
.equ DH_LLAMA, 6                    // (dh_form, zztool.s)
.equ DH_NEMO, 7
.equ MT_SPACED, 8                   // (mt_kind, zzmtool.s)
.equ DC_MARK, 64                    // (as in zzchat.s)
.equ DC_BIG, 12 << 20               // (as in zzchat.s)
.equ PL_BLOCK, PL_SLOTS*16+32       // bytes of a form in work: pl_s, pl_flags, pl_open, pl_gap, pl_way
.equ PL_FLAGS_AT, PL_SLOTS*16
.equ PL_OPEN_AT, PL_SLOTS*16+8
.equ PL_GAP_AT, PL_SLOTS*16+16
.equ PL_WAY_AT, PL_SLOTS*16+24

.section zvars,"aw",@nobits
.balign 8
pl_form:
    .skip 8                         // the row of the form
pl_s:
    .skip PL_SLOTS*16               // that of the prompt in work (pl_pick), its texts: address and length, a token as byte 0xff and its id
pl_flags:
    .skip 8
pl_open:
    .skip 8                         // the begin of an answer opens the reasoning: 1 with the mark, 2 with a line feed behind it; 0 not
pl_gap:
    .skip 8                         // 1: the template has a blank before the text of an answer that the begin of one has not
pl_way:
    .skip 8                         // the flags of its tools
pl_both:
    .skip PL_BLOCK*2                // the same five for a prompt with reasoning, and for one without
pl_all:
    .skip 8                         // sv_most as the start left it
pl_join:
    .skip 8                         // the first of the system texts that the next message has to begin with, or 0
pl_begun:
    .skip 8                         // the first message
pl_tail:
    .skip 8                         // the system text for the last question, or 0
pl_asked:
    .skip 8                         // the last question, or the last message without one,
pl_last:
    .skip 8                         // and that (pl_scan)
pl_why:
    .skip 8                         // the reasoning of an answer,
pl_whyn:
    .skip 8                         // its bytes,
pl_found:
    .skip 8                         // and 1: it has some, if it be nothing
pl_cutn:
    .skip 8                         // the bytes of its text without the reasoning before </think>, -1: it has none there,
pl_outn:
    .skip 8                         // and of that as it is written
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
.globl pl_known, pl_tokens, pl_prompt, pl_decide, pl_once, pl_ready, pl_first, pl_answer, pl_valid, pl_at, pl_own, pl_fused, pl_lead, pl_gap, pl_put
.globl pl_ids, pl_end, pl_open, pl_ender, pl_shut // zzzjserve.s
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
    b.lo 199f                       // (zzzjserve.s)
    POP x30
    b jv_known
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
    adrp t0, pl_form
    ldr rax, [t0, :lo12:pl_form]
    bl pl_kit
    b.eq .Lpl_first_in
    ldr eax, [rax, #(PLT_TEXTS*4)]
    lsr eax, eax, #PLW_FORM
    adrp t0, dh_form                // (dh_start takes it away when the vocabulary has not the marks of a call)
    str rax, [t0, :lo12:dh_form]
    mov t0, #MT_SPACED              // (for DH_NEMO)
    adrp t1, mt_kind
    str t0, [t1, :lo12:mt_kind]
    mov t0, #1                      // (in Qwen3.5's form the published ones write true, not True)
    adrp t1, dh_json
    str t0, [t1, :lo12:dh_json]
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

# The token eax ends an answer: into the list by which dnc_next and the grammars go.  Clobbers rcx, rdx, rsi.
pl_ender:
    adrp t0, id_im_end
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
7:  ret

# The texts of both forms, with bos_token and eos_token in them and every mark as a token; the token that ends an answer; the
# reasoning.  From dc_sysmarks, behind dc_kinds.  Clobbers all caller-saved registers.
pl_tokens:
    PUSH x30
    PUSH rbx
    PUSH r12
    PUSH r13
    PUSH r14
    PUSH r15
    adrp t0, sv_most
    ldr rax, [t0, :lo12:sv_most]
    adrp t0, pl_all
    str rax, [t0, :lo12:pl_all]
    adrp t0, pl_form
    ldr r14, [t0, :lo12:pl_form]
    LA rbx, pl_both
    bl pl_side
    ldr eax, [r14, #(PL_OFF*4)]
    mov t0w, #PL_ROW
    mul eax, eax, t0w
    LA r14, pl_forms
    add r14, r14, rax
    LA rbx, pl_both+PL_BLOCK
    bl pl_side

    LA rbx, pl_both                 // what ends an answer, of both forms: the first mark behind its text, else eos_token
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
4:  bl pl_ender

    adrp t0, id_think               // the reasoning, when the vocabulary has both marks: whatever the template says, what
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
    b 12f
9:  mov t0, #1
    adrp t1, dnc_think
    str t0, [t1, :lo12:dnc_think]
    bl pl_opens
    LA rbx, pl_both+PL_BLOCK
    bl pl_opens
    adrp t0, pl_both+PL_OPEN_AT
    ldr rcx, [t0, :lo12:pl_both+PL_OPEN_AT]
    adrp t1, pl_form
    ldr t0, [t1, :lo12:pl_form]
    cmp r14, t0
    b.eq 10f
    cmp rcx, #0                     // two forms: without reasoning there is none, as nobody asks for any; with it the prompt has
    cset ecx, ne                    // opened it, or the model does
    adrp t0, dnc_opened
    str rcx, [t0, :lo12:dnc_opened]
    b 12f
10: cmp rcx, #1                     // one: 1, it may reason unasked, and 2, its prompt opens the reasoning
    mov eax, #2
    sbc eax, eax, wzr
    adrp t0, dnc_plain
    str rax, [t0, :lo12:dnc_plain]
12: bl pl_pick                      // (pl_valid may look at it before a prompt)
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

# rax = a form -> rax = the row of its tools; ZF set: it has none.  Clobbers rcx.
pl_kit:
    ldr eax, [rax, #(PL_TOOLS*4)]
    cmp eax, #0
    b.eq 1f
    mov t0w, #PLT_ROW
    mul eax, eax, t0w
    LA rcx, pl_tools-PLT_ROW
    adds rax, rax, rcx              // (an address: ZF clear)
1:  ret

# The texts of the form r14 -> the block rbx, but for pl_open; sv_most.  Clobbers all caller-saved registers, r12, r13, r15.
pl_side:
    PUSH x30
    PUSH r14
    PUSH rbx
    mov r12d, #1                    // (what stands before everything is dnc_bos)
    mov r15d, #0                    // r15 = bytes of all of them
1:  ldr r14, [sp, #16]
    ldr eax, [r14, r12, lsl #2]
    LA rsi, pl_texts
    add rsi, rsi, rax
    PUSH r12
    bl pl_named
    POP r12
    add r15, r15, rdx
    bl dc_markup
    ldr rcx, [sp]
    mov rsi, r12
    lsl rsi, rsi, #4
    str rax, [rcx, rsi]
    add t0, rcx, rsi
    str rdx, [t0, #8]
    add r12, r12, #1
    cmp r12, #PL_TEXTS
    b.lo 1b
    POP rbx
    POP r14
    ldr eax, [r14, #(PL_TEXTS*4)]
    str rax, [rbx, #PL_FLAGS_AT]
    tbz eax, #21, 7f
    ldr eax, [r14, #(PL_ANSWER_END*4)] // (cut before its marks are looked up: one of them may hold the line feed)
    LA rsi, pl_texts
    add rsi, rsi, rax
    PUSH r14
    bl pl_named
    POP r14
    sub rdx, rdx, #1
    bl dc_markup
    str rax, [rbx, #(PL_SHUT*16)]
    str rdx, [rbx, #(PL_SHUT*16+8)]
7:  mov rax, r14
    bl pl_kit
    b.eq 9f
    ldr ecx, [rax, #(PLT_TEXTS*4)]
    str rcx, [rbx, #PL_WAY_AT]
    PUSH r14
    mov r14, rax
    mov r12d, #0
8:  ldr eax, [r14, r12, lsl #2]
    LA rsi, pl_texts
    add rsi, rsi, rax
    PUSH r14
    PUSH r12
    bl pl_named
    POP r12
    POP r14
    add r15, r15, rdx
    bl dc_markup
    add rcx, r12, #PL_HEAD
    lsl rcx, rcx, #4
    str rax, [rbx, rcx]
    add t0, rbx, rcx
    str rdx, [t0, #8]
    add r12, r12, #1
    cmp r12, #PLT_TEXTS
    b.lo 8b
    POP r14
9:

    ldr rsi, [rbx, #(PL_ANSWER*16)] // a blank before the text of an answer?
    ldr rdi, [rbx, #(PL_BEGIN*16)]
    ldr rcx, [rbx, #(PL_BEGIN*16+8)]
    ldr t0, [rbx, #(PL_ANSWER*16+8)]
    cmp rcx, t0
    b.hs 3f
    cbz rcx, 2f
    REPE_CMPSB
    b.ne 3f
2:  ldrb t0w, [rsi]
    cmp t0w, #' '
    b.ne 3f
    mov t0, #1
    str t0, [rbx, #PL_GAP_AT]

3:  ldr rax, [rbx, #(PL_USER*16+8)] // sv_most (zserve.s): the bytes of a request of which no more tokens than the context
    ldr t0, [rbx, #(PL_USER_END*16+8)] // has can come.  The texts once,
    add rax, rax, t0
    ldr rcx, [rbx, #(PL_REASON*16+8)]
    ldr t0, [rbx, #(PL_REASONED*16+8)]
    add rcx, rcx, t0
    ldr rdx, [rbx, #(PL_NONE*16+8)]
    cmp rcx, rdx
    csel rcx, rdx, rcx, lo
    ldr t0, [rbx, #(PL_ANSWER*16+8)]
    add rcx, rcx, t0
    ldr t0, [rbx, #(PL_ANSWER_END*16+8)]
    add rcx, rcx, t0
    cmp rcx, rax
    csel rax, rcx, rax, hi
    ldr rcx, [rbx, #(PL_LATER*16+8)]
    ldr t0, [rbx, #(PL_LATER_END*16+8)]
    add rcx, rcx, t0
    cmp rcx, rax
    csel rax, rcx, rax, hi          // and with every message rax bytes
    ldr rcx, [rbx, #(PL_GAVE*16+8)] // (the first of some results has two of their texts, any other the third;
    ldr t0, [rbx, #(PL_GAVE_END*16+8)] // a call is less than what is counted for its braces)
    add rcx, rcx, t0
    cmp rcx, rax
    csel rax, rcx, rax, hi
    ldr rcx, [rbx, #(PL_GAVE_NEXT*16+8)]
    cmp rcx, rax
    csel rax, rcx, rax, hi
    adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #DH_LLAMA
    b.ne 10f                        // a call of Llama 3's is a turn: of the 67 bytes counted for the least of them 30 are the
    ldr rcx, [rbx, #(PL_ANSWER*16+8)] // call's own, so 36 and one more are free for these two, 8 fewer than PL_FREE
    ldr t0, [rbx, #(PL_ANSWER_END*16+8)]
    add rcx, rcx, t0
    add rcx, rcx, #8
    cmp rcx, rax
    csel rax, rcx, rax, hi
10: mov rcx, rax
    adrp t0, pl_all
    ldr rax, [t0, :lo12:pl_all]
    subs rax, rax, r15
    b.ls 4f
    cmp rcx, #PL_FREE
    b.ls 5f
    mov t0, #PL_FREE
    mul rax, rax, t0
    mov edx, #0
    udiv t0, rax, rcx
    msub rdx, t0, rcx, rax
    mov rax, t0
    cbnz rax, 5f
4:  mov eax, #1
5:  adrp t1, sv_most                // (the fewer of the two forms)
    ldr t0, [t1, :lo12:sv_most]
    cmp rax, t0
    b.hs 6f
    adrp t0, sv_most
    str rax, [t0, :lo12:sv_most]
6:  POP x30
    ret

# Does the begin of an answer in the block rbx open the reasoning?  -> its pl_open.  Clobbers rax, rcx, rdx, rsi, rdi, r8.
pl_opens:
    adrp t0, id_think
    ldr eax, [t0, :lo12:id_think]
    adrp t0, id_ethink
    ldr edx, [t0, :lo12:id_ethink]
    ldr rsi, [rbx, #(PL_BEGIN*16)]
    ldr rcx, [rbx, #(PL_BEGIN*16+8)]
    add rcx, rcx, rsi               // rcx = the end
    mov edi, #0                     // rdi = behind the mark, 0: closed again
1:  cmp rsi, rcx
    b.hs 3f
    ldrb t0w, [rsi]
    cmp t0w, #0xff
    b.ne 2f
    ldr r8d, [rsi, #1]
    add rsi, rsi, #5
    cmp r8d, eax
    csel rdi, rsi, rdi, eq
    cmp r8d, edx
    b.ne 1b
    mov edi, #0
    b 1b
2:  add rsi, rsi, #1
    b 1b
3:  cbz rdi, 4f
    ldr t0, [rbx, #PL_OPEN_AT]
    add t0, t0, #1
    str t0, [rbx, #PL_OPEN_AT]
    cmp rdi, rcx
    b.eq 4f
    ldr t0, [rbx, #PL_OPEN_AT]
    add t0, t0, #1
    str t0, [rbx, #PL_OPEN_AT]
4:  ret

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

# The form for the effort of the request -> pl_s, pl_flags, pl_open, pl_gap, pl_way.  Clobbers rax, rcx, rsi, rdi.
pl_pick:
    LA rsi, pl_both
    add rax, rsi, #PL_BLOCK
    adrp t1, th_eff
    ldr t0w, [t1, :lo12:th_eff]
    cmp t0w, #0
    csel rsi, rax, rsi, eq
    LA rdi, pl_s
    mov ecx, #PL_BLOCK
    REP_MOVSB
    ret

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

# Where the last question and the last message are -> pl_asked, pl_last, when a flag asks for it.  rbx = the first message.
# Clobbers all caller-saved registers, r12, r13.
pl_scan:
    PUSH x30
    adrp t1, pl_flags
    ldr t0w, [t1, :lo12:pl_flags]
    movz t2w, #0xc00
    movk t2w, #0x31, lsl #16
    tst t0w, t2w
    b.eq 4f
    PUSH rbx
    mov r12d, #0
    mov r13d, #0
1:  cbz rbx, 3f
    mov r13, rbx
    bl dc_role
    cmp eax, #1
    b.ne 2f
    bl pl_gave
    b.eq 2f
    mov r12, rbx
2:  mov rsi, rbx                    // (one that is as if it were not there is the last message all the same)
    bl js_next
    mov rbx, rax
    b 1b
3:  cmp r12, #0
    csel r12, r13, r12, eq
    adrp t0, pl_asked
    str r12, [t0, :lo12:pl_asked]
    adrp t0, pl_last
    str r13, [t0, :lo12:pl_last]
    POP rbx
4:  POP x30
    ret

# Is the question rbx what a tool gave (PLF_WRAPPED)?  -> ZF set = yes.  Clobbers all caller-saved registers.
pl_gave:
    PUSH x30
    adrp t1, pl_flags
    ldr t0w, [t1, :lo12:pl_flags]
    tbz t0w, #18, 8f
    PUSH r15                        // the text goes to the prompt for a moment
    bl dc_content
    adrp t1, pl_flags
    ldr t0w, [t1, :lo12:pl_flags]
    tbz t0w, #1, 1f
    ldr rdi, [sp]
    bl dc_trim
1:  mov rcx, r15
    POP r15
    adrp t1, pb_over                // (too long: the text went to the beginning again)
    ldr t0, [t1, :lo12:pb_over]
    cmp t0, #0
    b.ne 9f
    sub rcx, rcx, r15
    cmp rcx, #16
    b.lo 9f
    add rsi, r15, rcx
    sub rsi, rsi, #16
    LA rdi, dc_t_etr
    mov ecx, #16
    REPE_CMPSB
    b.ne 9f
    mov rsi, r15
    LA rdi, dc_t_tr
    mov ecx, #15
    REPE_CMPSB
    POP x30
    ret
8:  orr eax, eax, #1                // (ZF clear)
    cmp eax, #0
9:  POP x30
    ret

# The text of the earlier answer rbx, with its reasoning as the template has it -> r12 = where it begins.
# Clobbers all caller-saved registers, r13 and r14.
pl_said:
    PUSH x30
    mov t0, #-1
    adrp t1, pl_cutn
    str t0, [t1, :lo12:pl_cutn]
    mov r12, r15                    // r12 = where it is written,
    adrp t1, pl_flags
    ldr t0w, [t1, :lo12:pl_flags]
    mov t2w, #(PLF_SPLIT|PLF_FIELD|PLF_FEEDS)
    tst t0w, t2w
    b.ne 1f
    mov edx, #PLF_ANSWER
    bl pl_text
    mov rax, r15
    sub rax, rax, r12
    adrp t0, pl_outn
    str rax, [t0, :lo12:pl_outn]
    POP x30
    ret
1:  mov edx, #0
    bl pl_text
    adrp t1, pb_over
    ldr t0, [t1, :lo12:pb_over]
    cbnz t0, 29f
    mov rax, r15
    sub rax, rax, r12
    cmp rax, #12582912
    b.hi 30f
    mov r13, r12                    // r13 = the text without the reasoning, up to r15,
    adrp t0, pl_flags               // r14 = the flags
    ldr r14d, [t0, :lo12:pl_flags]
    mov eax, #0
    adrp t0, pl_found
    str rax, [t0, :lo12:pl_found]
    adrp t0, pl_whyn
    str rax, [t0, :lo12:pl_whyn]
    tbz r14d, #16, 2f
    adrp t1, pl_last
    ldr t0, [t1, :lo12:pl_last]
    cmp rbx, t0
    b.ne 2f
    mov t0w, #-16641
    and r14d, r14d, t0w
2:  tbz r14d, #9, 3f
    mov rsi, rbx
    LA rdi, k_reasoning_content
    bl js_get
    cbz rax, 3f
    ldrb t0w, [rax]
    cmp t0w, #'"'
    b.ne 3f
    mov rsi, rax
    adrp t0, tmp
    ldr rdi, [t0, :lo12:tmp]
    bl js_str
    adrp t1, tmp
    ldr t0, [t1, :lo12:tmp]
    sub rdi, rdi, t0
    adrp t0, pl_whyn
    str rdi, [t0, :lo12:pl_whyn]
    b 9f
3:  tbz r14d, #8, 10f
    mov rsi, r12
    mov rdx, r15
    LA rdi, dc_t_ethink
    bl mem_find
    cbz rax, 10f
    mov r10, rax                    // r10 = the end of the reasoning, the first </think>,
    mov r9, r12                     // r9 = its begin: behind the last <think> before that
4:  mov rsi, r9
    mov rdx, r10
    LA rdi, dc_t_think
    bl mem_find
    cbz rax, 5f
    add r9, rax, #7
    b 4b
5:  add r13, r10, #8                // the text: behind the last </think>,
6:  mov rsi, r13
    mov rdx, r15
    LA rdi, dc_t_ethink
    bl mem_find
    cbz rax, 7f
    add r13, rax, #8
    b 6b
7:  mov rsi, r13
    mov rcx, r15
    bl pl_lead_nl                   // without the line feeds before it
    mov r13, rsi
    sub rcx, rcx, rsi
    adrp t0, pl_cutn
    str rcx, [t0, :lo12:pl_cutn]
    mov rsi, r9
    mov rcx, r10
    bl pl_feeds
    sub rcx, rcx, rsi
    adrp t0, pl_whyn
    str rcx, [t0, :lo12:pl_whyn]
    adrp t0, tmp
    ldr rdi, [t0, :lo12:tmp]
    REP_MOVSB
9:  mov t0, #1
    adrp t1, pl_found
    str t0, [t1, :lo12:pl_found]

10: tbz r14d, #17, 13f
    adrp t1, pl_whyn
    ldr t0, [t1, :lo12:pl_whyn]
    cbnz t0, 13f
    mov rsi, r13
    mov rdx, r15
    LA rdi, dc_t_think
    bl mem_find
    cbnz rax, 11f
    mov rsi, r13
    mov rdx, r15
    LA rdi, dc_t_ethink
    bl mem_find
    cbz rax, 13f
11: mov rsi, r13                    // as it is
    mov rcx, r15
    sub rcx, rcx, r13
    adrp t0, pl_outn
    str rcx, [t0, :lo12:pl_outn]
    mov rdi, r12
    REP_MOVSB
    mov r15, rdi
    POP x30
    ret

13: mov r8d, #0                     // r8 = 1: the reasoning is written
    tbz r14d, #9, 17f
    adrp t1, pl_asked
    ldr t0, [t1, :lo12:pl_asked]
    cmp rbx, t0
    b.hi 14f
    tbnz r14d, #10, 17f
    b 15f
14: tbz r14d, #11, 15f
    adrp t1, pl_last
    ldr t0, [t1, :lo12:pl_last]
    cmp rbx, t0
    b.eq 16f
15: adrp t0, pl_whyn
    ldr rax, [t0, :lo12:pl_whyn]
    tst r14d, #PLF_FOUND
    adrp t1, pl_found
    ldr t0, [t1, :lo12:pl_found]
    csel rax, t0, rax, ne
    cbz rax, 17f
16: add r8d, r8d, #1
17: PUSH r8
    adrp t0, tmp
    ldr rsi, [t0, :lo12:tmp]
    adrp t0, pl_whyn
    ldr rcx, [t0, :lo12:pl_whyn]
    add rcx, rcx, rsi
    tbz r14d, #13, 18f
    bl dc_bare
    b 19f
18: tbz r14d, #12, 19f
    bl pl_feeds
19: adrp t0, pl_why
    str rsi, [t0, :lo12:pl_why]
    mov rdi, rcx                    // rdi = behind it, where the text goes
    sub rcx, rcx, rsi
    adrp t0, pl_whyn
    str rcx, [t0, :lo12:pl_whyn]
    mov rsi, r13
    mov rcx, r15
    tbz r14d, #2, 20f
    bl dc_bare
    b 22f
20: tbnz r14d, #14, 21f
    tbz r14d, #15, 22f
    ldr t0, [sp]
    cbz t0, 22f
21: bl pl_lead_nl
22: sub rcx, rcx, rsi
    mov r13, rdi                    // r13, r14 = the text and its bytes
    mov r14, rcx
    adrp t0, pl_outn
    str rcx, [t0, :lo12:pl_outn]
    REP_MOVSB
    mov r15, r12
    POP rax
    cbz eax, 23f
    mov eax, #PL_REASON
    bl pl_put
    bl pb_guard
    adrp t0, pl_why
    ldr rsi, [t0, :lo12:pl_why]
    adrp t0, pl_whyn
    ldr rcx, [t0, :lo12:pl_whyn]
    mov rdi, r15
    REP_MOVSB
    mov r15, rdi
    mov eax, #PL_REASONED
    b 24f
23: mov eax, #PL_NONE
24: bl pl_put
    bl pb_guard
    mov rsi, r13
    mov rcx, r14
    mov rdi, r15
    REP_MOVSB
    mov r15, rdi
29: POP x30
    ret
30: mov t0, #1                      // so long a text does not fit
    adrp t1, pb_over
    str t0, [t1, :lo12:pb_over]
    POP x30
    ret

# The calls of the answer rbx, whose text pl_said has written.  Clobbers all caller-saved registers.
pl_calls:
    PUSH x30
    adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #DH_LLAMA
    b.eq 9f                         // (l3_turn found none,
    adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #DH_NEMO
    b.eq 9f                         // nor mt_turn)
    adrp t0, pl_way
    ldr eax, [t0, :lo12:pl_way]
    adrp t0, pl_outn
    ldr rdx, [t0, :lo12:pl_outn]
    tst eax, #(PLW_CUT|PLW_SENT)
    b.eq 3f
    tbz eax, #0, 1f
    adrp t0, pl_cutn
    ldr rdx, [t0, :lo12:pl_cutn]
    tbz rdx, #63, 3f
1:  PUSH r15                        // the text as it came goes to the prompt for a moment
    bl dc_content
    mov rdx, r15
    POP r15
    sub rdx, rdx, r15
3:  mov eax, #0
    cmp rdx, #0
    cset t0w, ne
    bfi rax, t0, #0, #8
    adrp t0, dh_some
    str rax, [t0, :lo12:dh_some]
    POP x30
    b dh_calls
9:  POP x30
    ret

# The tools of the request, a line feed between two.  Clobbers all caller-saved registers.
pl_list:
    PUSH x30
    adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #DH_LLAMA
    b.ne 199f
    POP x30
    b l3_list
199:
    PUSH r12
    PUSH r14
    adrp t0, dh_tools
    ldr r12, [t0, :lo12:dh_tools]
    mov r14d, #0                    // 1: one is written
1:  ldrb t0w, [r12]                 // (anything that is not an object is left out)
    cmp t0w, #'{'
    b.ne 3f
    cbz r14d, 2f
    LA rsi, pl_nl
    bl pb_cstr
2:  mov r14d, #1
    bl dh_tool
3:  mov rsi, r12
    bl js_next
    mov r12, rax
    cbnz rax, 1b
    POP r14
    POP r12
    POP x30
    ret

# The text from rsi to rcx without the line feeds around it, or (pl_lead_nl) before it -> rsi, rcx.  Clobbers nothing else.
pl_feeds:
    cmp rsi, rcx
    b.hs 1f
    ldrb t0w, [rcx, #-1]
    cmp t0w, #10
    b.ne pl_lead_nl
    sub rcx, rcx, #1
    b pl_feeds
pl_lead_nl:
    cmp rsi, rcx
    b.hs 1f
    ldrb t0w, [rsi]
    cmp t0w, #10
    b.ne 1f
    add rsi, rsi, #1
    b pl_lead_nl
1:  ret

# From dnc_prompt (zzchat.s), whose frame it has: rbx = the first message, r15 = behind the token before a text.
pl_prompt:
    mov eax, #0
    adrp t0, pl_join
    str rax, [t0, :lo12:pl_join]
    adrp t0, pl_tail
    str rax, [t0, :lo12:pl_tail]
    adrp t0, pl_begun
    str rbx, [t0, :lo12:pl_begun]
    bl pl_pick
    bl pl_skip
    bl pl_scan
    mov r12d, #PL_FIRST             // r12 = what stands before the next question,
    mov r13, #-1                    // r13 = what is still to be written before anything else, -1 = nothing
    adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #DH_NEMO
    b.ne 24f
    bl mt_begin                     // the tools stand before the last question
    b 25f
24: adrp t1, dh_tools
    ldr t0, [t1, :lo12:dh_tools]
    cbnz t0, 16f                    // (no form with tools has PLF_JOIN, none with Llama 3's or Nemo's PLF_TIGHT)
25: adrp t1, pl_flags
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
    adrp t1, pl_flags
    ldr t0w, [t1, :lo12:pl_flags]
    tbz t0w, #20, 4f
    adrp t0, pl_tail
    str rbx, [t0, :lo12:pl_tail]
    bl pl_next
    b 5f
4:  mov eax, #PL_SYSTEM
    bl pl_put
    mov edx, #PLF_SYSTEM
    bl pl_text
    mov r12d, #PL_SYSTEM_USER
    mov r13d, #PL_SYSTEM_END
    b 11f
16: mov r12d, #PL_USER              // the tools, with the first system text
    cbz rbx, 19f
    bl dc_role
    b.ne 19f
    mov eax, #PL_HEAD
    bl pl_put
    adrp t1, pl_way
    ldr t0w, [t1, :lo12:pl_way]
    tbz t0w, #2, 17f
    bl pl_list
    mov eax, #PL_LIST
    bl pl_put
17: mov edx, #PLF_SYSTEM
    bl pl_text
    adrp t1, pl_way
    ldr t0w, [t1, :lo12:pl_way]
    tbnz t0w, #2, 18f
    mov eax, #PL_LIST
    bl pl_put
    bl pl_list
18: mov eax, #PL_TAIL
    bl pl_put
    adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #DH_LLAMA
    b.ne 11f
    bl pl_next
    b 23f
19: mov eax, #PL_BARED
    bl pl_put
    bl pl_list
    mov eax, #PL_BARED_END
    bl pl_put
    adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #DH_LLAMA
    b.ne 6f
23:
                                    // Llama 3's stand in the turn of this message
    cbnz rbx, 14f
    b 12f
5:  mov eax, #PL_BARE
    bl pl_put
6:  cbz rbx, 12f
    adrp t1, pb_over
    ldr t0, [t1, :lo12:pb_over]
    cbnz t0, dc_long
    adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #DH_NEMO
    b.ne 26f
    bl mt_turn                      // Nemo's calls, or what a tool gave (nothing is to be written before them: PLF_TAIL)
    b.ne 26f
    cmp eax, #2
    b.ne 13f
    mov eax, #PL_ANSWER_END
    b 10f
26: bl dc_role
    cmp eax, #1
    b.eq 9f
    cmp eax, #3
    b.eq 7f
    cmp eax, #2
    b.eq 8f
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
7:  bl pl_close                     // what tools gave: this message and those behind it
    mov eax, #PL_GAVE
    adrp t1, pl_way
    ldr t0w, [t1, :lo12:pl_way]
    tbz t0w, #3, 20f
    adrp t1, pl_begun
    ldr t0, [t1, :lo12:pl_begun]
    cmp rbx, t0
    b.ne 20f
    bl pl_unopened
    b 22f
20: bl pl_put
22: LA rax, dc_content
    LA rcx, l3_content
    adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #DH_LLAMA
    csel rax, rcx, rax, eq
    blr rax
    bl pl_next
    cbz rbx, 21f
    bl dc_role
    cmp eax, #3
    mov eax, #PL_GAVE_NEXT
    b.eq 20b
21: mov eax, #PL_GAVE_END
    bl pl_put
    mov r12d, #PL_USER
    mov r13, #-1
    b 6b
8:  bl pl_close
    bl l3_turn                      // (a call of Llama 3's)
    b.eq 13f
    mov eax, #PL_ANSWER
    bl pl_put
    bl pl_said
    bl pl_calls
    mov eax, #PL_ANSWER_END
    adrp t1, pl_flags
    ldr t0w, [t1, :lo12:pl_flags]
    tbz t0w, #21, 15f
    mov ecx, #PL_SHUT
    adrp t1, pl_last
    ldr t0, [t1, :lo12:pl_last]
    cmp rbx, t0
    csel eax, ecx, eax, eq
15: bl pl_put
    b 13f
9:  bl mt_here                      // (Nemo's tools)
    mov eax, r12d
    bl pl_put
    adrp t0, pl_tail
    ldr rax, [t0, :lo12:pl_tail]
    cbz rax, 14f
    adrp t1, pl_last
    ldr t0, [t1, :lo12:pl_last]
    cmp rbx, t0
    b.ne 14f
    PUSH rbx
    mov rbx, rax
    mov edx, #PLF_SYSTEM
    bl pl_text
    POP rbx
    mov eax, #PL_SYSTEM_USER
    bl pl_put
14: mov edx, #PLF_USER
    bl pl_text
    mov eax, #PL_USER_END
10: bl pl_put
13: mov r12d, #PL_USER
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
pl_shut:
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

# What PL_GAVE and PL_GAVE_NEXT both end with: the first without the begin of its turn.  Clobbers rax, rcx, rsi, rdi.
pl_unopened:
    PUSH x30
    bl pb_guard
    adrp t0, pl_s+PL_GAVE*16
    ldr rsi, [t0, :lo12:pl_s+PL_GAVE*16]
    adrp t1, pl_s+PL_GAVE*16+8      // rsi, rdi = the ends of the two
    ldr t0, [t1, :lo12:pl_s+PL_GAVE*16+8]
    add rsi, rsi, t0
    adrp t0, pl_s+PL_GAVE_NEXT*16
    ldr rdi, [t0, :lo12:pl_s+PL_GAVE_NEXT*16]
    adrp t1, pl_s+PL_GAVE_NEXT*16+8
    ldr t0, [t1, :lo12:pl_s+PL_GAVE_NEXT*16+8]
    add rdi, rdi, t0
    mov ecx, #0                     // rcx = bytes they share
1:  adrp t1, pl_s+PL_GAVE*16+8
    ldr t0, [t1, :lo12:pl_s+PL_GAVE*16+8]
    cmp rcx, t0
    b.hs 2f
    adrp t1, pl_s+PL_GAVE_NEXT*16+8
    ldr t0, [t1, :lo12:pl_s+PL_GAVE_NEXT*16+8]
    cmp rcx, t0
    b.hs 2f
    sub rsi, rsi, #1
    sub rdi, rdi, #1
    add rcx, rcx, #1
    ldrb eax, [rsi]
    ldrb t0w, [rdi]
    cmp eax, t0w
    b.eq 1b
    add rsi, rsi, #1
    sub rcx, rcx, #1
2:  mov rdi, r15
    REP_MOVSB
    mov r15, rdi
    POP x30
    ret

pl_close:
    mov rax, r13
    cmp rax, #0
    b.pl pl_put
    ret

# That of a decision: what is asked is the system text, the text the question.
pl_decide:
    bl pl_pick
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
    adrp t1, dnc_tpl                // (or DT_JINJA)
    ldr t0, [t1, :lo12:dnc_tpl]
    cmp t0, #DT_PLAIN
    b.lo 3f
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
# Clobbers no general register.
pl_answer:
    adrp t1, pl_gap
    ldr t0, [t1, :lo12:pl_gap]
    cmp t0, #1
    ret
