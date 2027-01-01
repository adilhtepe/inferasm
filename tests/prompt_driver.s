# The part of T-PROMPT in assembly (tests/prompt_check.py links it with the engine's objects and with tests/serve_stub.s,
# whose start it takes the place of): it gives requests to the routine that writes the prompt of the large model, and texts
# of the model to the one that reads its tool calls.  Not a part of the engine.
#
# Standard input: records, one behind the other: what to do (0 = the prompt, 1 = a tool call), the length of the request, that
# of the text (32 bits each), the request, the text.  Standard output: for each record the number of bytes (32 bits), and
# these bytes.  A request ends right before a page that must not be touched, with its zero byte as the last one.
.include "defs.inc"
.equ PAGE, 65536                        # (as large as the pages of any AArch64 system)
.equ ROOM, 256*PAGE
.equ ALL, 256 << 20
.globl prompt_start

.bss
.balign PAGE
text:    .skip ROOM
guard:   .skip PAGE
in_buf:  .skip ALL
res_buf: .skip ALL
which:   .skip 8

.text
prompt_start:
    lea rdi, [rip+guard]            # the page behind the request is not to be touched
    mov esi, PAGE
    xor edx, edx
    mov r10d, 0x32                  # private, anonymous, here
    mov r8, -1
    xor r9d, r9d
    mov eax, SYS_mmap
    syscall
    test rax, rax
    js fails
    call chat_init
    lea r14, [rip+in_buf]           # all of the input, r14 = its end
1:  xor edi, edi
    mov rsi, r14
    mov edx, 1 << 20
    xor eax, eax
    syscall
    test rax, rax
    js fails
    add r14, rax
    test rax, rax
    jnz 1b
    lea r12, [rip+in_buf]
    lea r13, [rip+res_buf]
2:  cmp r12, r14
    jae 9f
    mov eax, [r12]
    mov [rip+which], rax
    mov ecx, [r12+4]                # the request
    lea r15, [rip+guard]
    sub r15, rcx
    dec r15
    mov byte ptr [r15+rcx], 0
    mov ebx, [r12+8]                # the length of the text
    lea rsi, [r12+12]
    mov rdi, r15
    rep movsb
    mov r12, rsi                    # the text
    mov rdi, r15
    cmp qword ptr [rip+which], 0
    jne 3f
    call chat_render
    jmp 4f
3:  mov rsi, r12
    mov rdx, rbx
    call chat_toolcall
4:  add r12, rbx                    # what it gives: rax to rdx
    mov rcx, rdx
    sub rcx, rax
    mov [r13], ecx
    lea rdi, [r13+4]
    mov rsi, rax
    rep movsb
    mov r13, rdi
    jmp 2b
9:  lea rsi, [rip+res_buf]
    sub r13, rsi
5:  mov edi, 1
    mov rdx, r13
    mov eax, 1
    push rsi
    syscall
    pop rsi
    test rax, rax
    jle fails
    add rsi, rax
    sub r13, rax
    jnz 5b
    xor edi, edi
    mov eax, 60
    syscall
fails:
    mov edi, 1
    mov eax, 60
    syscall
