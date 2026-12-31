# T-DAY: a program that calls dc_today (src/zzchat.s) for the days 1 .. DAYS-1 since 1970, in the
# first second of a day or in its last, by turns.  Writes to stdout, a line each: the date in the four
# forms that dnc_date names (2 Llama 3, 3 Granite, 4 SmolLM3, 5 Mistral), and the day before in the last
# of them; then what strftime_now (src/zzzjwalk.s, D154) makes of every letter it knows, at a time that
# goes through the seconds of a day.  Linked with all objects of the engine, begins at day_start.
.include "defs.inc"
.globl day_start
.bss
text:   .skip 256
.text
day_start:
    lea rdi, [rip+template]
    mov esi, offset template_n
    call jj_begin
    jc 9f
    lea rax, [rip+text]
    mov [rip+pbuf], rax
    mov ebx, 1                      # rbx = the day
1:  imul rax, rbx, 86400
    test bl, 1
    jz 2f
    add rax, 86399
2:  mov [rip+created], rax
    mov r15, [rip+pbuf]
    mov qword ptr [rip+mi_ago], 0
    mov r12d, 2                     # r12 = the form
3:  mov [rip+dnc_date], r12
    call dc_today
    mov byte ptr [r15], 10
    inc r15
    inc r12
    cmp r12, 6
    jb 3b
    mov qword ptr [rip+mi_ago], 1
    call dc_today
    mov byte ptr [r15], 10
    inc r15
    mov eax, SYS_write
    mov edi, 1
    mov rsi, [rip+pbuf]
    mov rdx, r15
    sub rdx, rsi
    syscall
    imul rax, rbx, 977
    xor edx, edx
    mov ecx, 86400
    div rcx
    imul rax, rbx, 86400
    add rax, rdx
    mov [rip+jj_now], rax
    lea rdi, [rip+request]
    call jj_run
    test eax, eax
    jnz 9f
    mov eax, SYS_write
    mov edi, 1
    syscall
    inc rbx
    cmp rbx, DAYS
    jb 1b
    mov eax, SYS_exit
    xor edi, edi
    syscall
9:  mov eax, SYS_exit
    mov edi, 1
    syscall
template: .ascii "{{ strftime_now('%Y-%m-%d %b %B %a %A %w %H:%M:%S %%') ~ '\\n' }}"
.equ template_n, . - template
request: .asciz "{}"
