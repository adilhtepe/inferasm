# T-DAY: a program that calls dc_today (src/zzchat.s) for the days 1 .. DAYS-1 since 1970, in the
# first second of a day or in its last, by turns.  Writes to stdout, a line each: the date in the four
# forms that dnc_date names (2 Llama 3, 3 Granite, 4 SmolLM3, 5 Mistral), and the day before in the last
# of them.  Linked with all objects of the engine, begins at day_start.
.include "defs.inc"
.globl day_start
.bss
text:   .skip 256
.text
day_start:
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
    inc rbx
    cmp rbx, DAYS
    jb 1b
    mov eax, SYS_exit
    xor edi, edi
    syscall
