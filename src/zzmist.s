# The prompt of Mistral's templates (D136), a form of zzchat.s (DT_MISTRAL):
#   <s>[SYSTEM_PROMPT]TEXT[/SYSTEM_PROMPT][INST]TEXT[/INST]TEXT</s>[INST]TEXT[/INST]
# No text is trimmed, nothing stands between the turns, and an answer begins behind [/INST].  Those of
# Nemo and older have no mark for the system text: it stands in the last question, before its text, when that
# is the last message.  What a template does is in the bits MIB_* of its row in zztpl.inc.
#
# The templates have a default system text, and fine-tuned models change it:
#   default_system_message = "TEXT" + today + "TEXT"
# It is taken from the file.  The hash of the template has a byte 1 for each literal and its quotes, and the
# names between them, whose meaning is said in the rest of the template; and a byte 2 for a text that is
# empty, since a template may ask whether it is.  A template that has such a byte itself is none of those known.
#
#   mi_default  dc_template     finds that text, and gives the template to be hashed
#   mi_known    dc_template     the row of the template
#   mi_tokens   dc_tokens       the marks of the system text, and of the reasoning
#   mi_prompt   dnc_prompt      the prompt of a conversation,
#   mi_decide   dnc_prompt      and that of a decision
# Tools (D137): zzmtool.s.
#
# Linked in the section zcode (docs/agent-engineering.md, Code placement): nothing moves.
#
# In this file r15 = the end of the prompt that is being written: it moves on with that, and the
# comments do not say it again.
.include "defs.inc"
.equ MIB_MARKED, 2                  # the system text has marks of its own
.equ MIB_SPACED, 3                  # a blank stands behind [INST], [SYSTEM_PROMPT] and before an answer
.equ MIB_NONEMPTY, 4                # an empty system text is none
.equ MIB_UNENDED, 8                 # an answer that is the first message, or the first behind the system text, has no end
.equ MIB_UNSAID, 7                  # the default text is not used, or left out where it is empty
.equ MIB_EOS, 6                     # (DTB_EOS of zzchat.s)
.equ DT_MISTRAL, 6                  # (as in zzchat.s)
.equ MI_DATE, 10                    # bytes of a date, 2026-12-30: in the text so many times the byte
.equ MI_TODAY, 1                    # for today
.equ MI_YESTERDAY, 2                # or yesterday

.section zcode,"ax",@progbits
.balign 32
.globl mi_default, mi_known, mi_tokens, mi_prompt, mi_decide, mi_t_inst, mi_t_einst, mi_t_eos

mi_t_inst:  .asciz "[INST]"
mi_t_einst: .asciz "[/INST]"
mi_t_eos:   .asciz "</s>"
mi_t_sys:   .asciz "[SYSTEM_PROMPT]"
mi_t_esys:  .asciz "[/SYSTEM_PROMPT]"
mi_t_think: .asciz "[THINK]"
mi_t_ethink: .asciz "[/THINK]"
mi_t_said:  .asciz "default_system_message = "
mi_nl2:     .asciz "\n\n"
mi_blank:   .asciz " "
mi_names:   .byte MI_TODAY              # the names of dates in a default text, and what follows each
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
mi_default:
    test r14, r14
    jnz 9f
    mov rsi, r12
    mov rdx, r13
    lea rdi, [rip+mi_t_inst]
    call mem_find
    test rax, rax
    jz 9f
    mov rsi, r12
81: cmp byte ptr [rsi], MI_YESTERDAY
    ja 82f
    mov r13, r12
    ret
82: inc rsi
    cmp rsi, r13
    jb 81b
    mov rsi, r12
    mov rdx, r13
    lea rdi, [rip+mi_t_said]
    call mem_find
    test rax, rax
    jz 9f
    push rbx
    push rbp
    push r14
    push r15
    mov rbp, rax
    mov rdi, r13                    # (neither is longer than the template: a date in the text is shorter than
    sub rdi, r12                    # its name and the signs and quotes around it)
    inc rdi
    call alloc
    mov r14, rax                    # r14 = the copy, rdi its end
    mov rdi, r13
    sub rdi, r12
    inc rdi
    call alloc
    mov r15, rax                    # r15 = the text, rbx its end
    mov rbx, rax
    mov rdi, r14
    mov rsi, r12
    lea rcx, [rbp+25]
    sub rcx, r12
    rep movsb
1:  cmp rsi, r13                    # a literal
    jae 8f
    movzx edx, byte ptr [rsi]
    cmp edx, '"'
    je 2f
    cmp edx, '\''
    jne 8f
2:  inc rsi
    mov byte ptr [rdi], 1
    inc rdi
3:  cmp rsi, r13
    jae 8f
    movzx eax, byte ptr [rsi]
    cmp eax, edx
    je 5f
    inc rsi
    cmp eax, 13                     # (Jinja makes a line feed of it)
    je 8f
    cmp eax, 0xff                   # (in pbuf it marks a token)
    je 8f
    cmp eax, '\\'
    jne 4f
    cmp rsi, r13
    jae 8f
    movzx eax, byte ptr [rsi]
    inc rsi
    cmp eax, '\\'
    je 4f
    cmp eax, '"'
    je 4f
    cmp eax, '\''
    je 4f
    cmp eax, 'n'
    jne 8f
    mov eax, 10
4:  mov [rbx], al
    inc rbx
    jmp 3b
5:  inc rsi
    lea r8, [rip+mi_names]          # a name and another literal behind it?
6:  movzx edx, byte ptr [r8]
    inc r8
    test edx, edx
    jz 7f
    mov r9, rsi
61: mov al, [r8]
    inc r8
    test al, al
    jz 63f
    cmp r9, r13
    jae 62f
    cmp al, [r9]
    jne 62f
    inc r9
    jmp 61b
62: cmp byte ptr [r8-1], 0          # another: r8 goes behind the end of this one
    lea r8, [r8+1]
    jne 62b
    dec r8
    jmp 6b
63: mov rcx, r9
    sub rcx, rsi
    rep movsb
    mov al, dl
    mov ecx, MI_DATE
    xchg rdi, rbx
    rep stosb
    xchg rdi, rbx
    jmp 1b
7:  mov rax, rsi                    # or the end of the tag
    cmp rax, r13
    jae 8f
    cmp byte ptr [rax], ' '
    jne 71f
    inc rax
    cmp rax, r13
    jae 8f
71: cmp byte ptr [rax], '-'
    jne 72f
    inc rax
72: lea rcx, [rax+2]
    cmp rcx, r13
    ja 8f
    cmp word ptr [rax], 0x7d25      # %}
    jne 8f
    mov rcx, r13
    sub rcx, rsi
    cmp rbx, r15
    jne 73f
    mov byte ptr [rdi-1], 2         # (an empty text is one literal, and nothing stands behind it yet)
73: rep movsb
    mov r12, r14
    mov r13, rdi
    mov [rip+mi_said], r15
8:  pop r15
    pop r14
    pop rbp
    pop rbx
9:  ret

# ecx = the row of a template of Mistral's.  Keeps rcx; clobbers rax.
mi_known:
    mov qword ptr [rip+dnc_tpl], DT_MISTRAL
    mov qword ptr [rip+dnc_date], 5
    mov [rip+mi_bits], rcx
    bt ecx, MIB_EOS
    adc qword ptr [rip+dnc_eos], 0
    bt ecx, MIB_MARKED
    jnc 1f
    bt ecx, MIB_UNSAID
    jc 1f
    mov rax, [rip+mi_said]
    mov [rip+dnc_sys], rax
1:  jmp mt_known

# The marks of the system text, -1 where the file has none: Nemo's tokenizer, with a later template,
# reads them as text.  Clobbers all caller-saved registers.
mi_tokens:
    lea rsi, [rip+mi_t_sys]
    call cstr_len
    call tok_find
    mov [rip+mi_sys], rax
    lea rsi, [rip+mi_t_esys]
    call cstr_len
    call tok_find
    mov [rip+mi_esys], rax
    cmp qword ptr [rip+dnc_tpl], DT_MISTRAL
    jne 9f
    lea rsi, [rip+mi_t_think]       # the marks of the reasoning: a model whose vocabulary has them may reason, whatever
    call cstr_len                   # its template says of it, and what it puts between them at the beginning of an answer
    call tok_find                   # is that.  No template opens it, and that of an earlier answer is left out.
    cmp rax, -1
    je 9f
    push rax
    lea rsi, [rip+mi_t_ethink]
    call cstr_len
    call tok_find
    pop rcx
    cmp rax, -1
    je 9f
    mov [rip+id_think], ecx
    mov [rip+id_ethink], eax
    mov qword ptr [rip+dnc_think], 1
    mov qword ptr [rip+dnc_plain], 1
9:  ret

# A turn of the system or of the user begins (its text follows), and ends.  Clobber rax, rcx, rsi.
mi_osys:
    mov rax, [rip+mi_sys]
    lea rsi, [rip+mi_t_sys]
    cmp rax, -1
    je 1f
    call pb_special
    jmp mi_gap
1:  call pb_cstr
    jmp mi_gap
mi_oinst:
    mov eax, [rip+id_im_start]
    call pb_special
mi_gap:
    test dword ptr [rip+mi_bits], 1 << MIB_SPACED
    jz 1f
    lea rsi, [rip+mi_blank]
    jmp pb_cstr
1:  ret
mi_csys:
    mov rax, [rip+mi_esys]
    lea rsi, [rip+mi_t_esys]
    cmp rax, -1
    je pb_cstr
    jmp pb_special
mi_cinst:
    mov rax, [rip+dnc_eh]
    jmp pb_special

# The default system text, its dates those of the request.  Clobbers all caller-saved registers.
mi_own:
    push r12
    push r13
    push r14
    call pb_guard
    mov r12, [rip+dnc_sys]
    mov r13, r12
    add r13, [rip+dnc_sysn]
1:  cmp r12, r13
    jae 5f
    movzx eax, byte ptr [r12]
    cmp eax, 0xff                   # a mark: its token
    je 3f
    cmp eax, MI_YESTERDAY
    jbe 4f
    mov [r15], al
    inc r15
    inc r12
    jmp 1b
3:  mov [r15], al
    mov eax, [r12+1]
    mov [r15+1], eax
    add r15, 5
    add r12, 5
    jmp 1b
4:  dec eax
    mov [rip+mi_ago], rax
    add r12, MI_DATE
    call dc_today
    mov qword ptr [rip+mi_ago], 0
    jmp 1b
5:  pop r14
    pop r13
    pop r12
    ret

# The prompt of the conversation whose first message is rbx: dnc_prompt of zzchat.s goes on here.
mi_prompt:
    mov r14, rbx                    # r14 = the first message
    mov qword ptr [rip+mi_bare], 0
    test dword ptr [rip+mi_bits], 1 << MIB_UNENDED
    jz 13f
    call dc_role
    mov rax, rbx
    jnz 12f
    mov rsi, rbx
    call js_next
12: mov [rip+mi_bare], rax
13: call mt_begin                   # where the tools stand
    test dword ptr [rip+mi_bits], 1 << MIB_MARKED
    jz 1f
    call dc_role
    jz 1f
    cmp qword ptr [rip+dnc_sys], 0
    je 1f
    cmp qword ptr [rip+dnc_sysn], 0
    jne 11f
    test dword ptr [rip+mi_bits], 1 << MIB_NONEMPTY
    jnz 1f
11: call mi_osys                    # no system turn: the one of the template
    call mi_own
    call mt_say
    call mi_csys
1:  cmp qword ptr [rip+pb_over], 0
    jne dc_long
    call mt_here
    call mt_turn                    # calls, or what a tool gave
    jne 14f
    cmp eax, 2
    jne 7f
    cmp rbx, [rip+mi_bare]
    je 7f
    jmp 41f
14: call dc_role
    jz 5f
    cmp eax, 2
    je 4f
    call mi_oinst
    test dword ptr [rip+mi_bits], 1 << MIB_MARKED
    jnz 3f
    mov rsi, rbx
    call js_next
    test rax, rax
    jnz 3f
    mov r12, rbx                    # the last message: the system texts stand before it
    mov rbx, r14
2:  call dc_role
    jnz 21f
    call dc_content
    lea rsi, [rip+mi_nl2]
    call pb_cstr
21: mov rsi, rbx
    call js_next
    mov rbx, rax
    test rax, rax
    jnz 2b
    mov rbx, r12
3:  call dc_content
    call mi_cinst
    jmp 7f
4:  call mi_gap
    call dc_content
    cmp rbx, [rip+mi_bare]
    je 7f
41: mov eax, [rip+id_im_end]
    call pb_special
    jmp 7f
5:  test dword ptr [rip+mi_bits], 1 << MIB_MARKED
    jz 7f
    mov r12, r15
    call mi_osys
    mov r13, r15
    call dc_content
    cmp r15, r13
    jne 6f
    test dword ptr [rip+mi_bits], 1 << MIB_NONEMPTY
    jz 6f
    mov r15, r12                    # an empty one: as if it were not there
    jmp 7f
6:  cmp rbx, r14
    jne 61f
    call mt_say
61: call mi_csys
7:  mov rsi, rbx
    call js_next
    mov rbx, rax
    test rax, rax
    jnz 1b
    call mt_rest
    jmp dc_ready

# That of a decision: what is asked is the system text, the text the question.
mi_decide:
    test dword ptr [rip+mi_bits], 1 << MIB_MARKED
    jz 1f
    call mi_osys
    call sy_ask
    call mi_csys
    call mi_oinst
    jmp 2f
1:  call mi_oinst
    call sy_ask
    lea rsi, [rip+mi_nl2]
    call pb_cstr
2:  call sy_about
    call mi_cinst
    jmp dc_ready
