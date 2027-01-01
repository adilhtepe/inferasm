# The part of T-JSON in assembly (tests/json_check.py links it with build/json.o into a program of its own): it calls the
# routines of src/json.s.  Not a part of the engine.
#
# Standard input: records, one behind the other: which routine (see calls), the length of the text, the length of the key and
# the most that the routine may write (32 bits each), the text, the key.  Standard output: for each record two words of 64 bits
# (what the routine gives, see there), the number of bytes (32 bits) and these bytes.
#
# A text ends right before a page that must not be touched, with its zero byte as the last one; the key too; and the place for
# what is written ends before such a page as well.  So a routine that reads or writes too far ends the program.
.intel_syntax noprefix
.include "defs.inc"
.equ PAGE, 65536                        # (as large as the pages of any AArch64 system)
.equ ROOM, 16*PAGE
.equ ALL, 64 << 20
.globl _start

.bss
.balign PAGE
texts:   .skip ROOM
guard1:  .skip PAGE
keys:    .skip PAGE
guard2:  .skip PAGE
outs:    .skip 6*ROOM
guard3:  .skip PAGE
in_buf:  .skip ALL
res_buf: .skip ALL

.text
_start:
    lea rdi, [rip+guard1]
    call forbid
    lea rdi, [rip+guard2]
    call forbid
    lea rdi, [rip+guard3]
    call forbid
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
    mov ecx, [r12+4]                # the text
    lea r15, [rip+guard1]
    sub r15, rcx
    cmp dword ptr [r12], 4          # (js_esc gets a length, no zero)
    je 3f
    dec r15
    mov byte ptr [r15+rcx], 0
3:  lea rsi, [r12+16]
    mov rdi, r15
    rep movsb
    mov ecx, [r12+8]                # the key
    lea rbx, [rip+guard2]
    sub rbx, rcx
    dec rbx
    mov byte ptr [rbx+rcx], 0
    mov rdi, rbx
    rep movsb
    mov ecx, [r12+12]               # where it may write
    lea rbp, [rip+guard3]
    sub rbp, rcx
    mov eax, [r12]
    mov [rip+which], rax
    mov ecx, [r12+4]
    mov [rip+length], rcx
    mov r12, rsi
    lea rdx, [rip+calls]
    movsxd rax, dword ptr [rdx+rax*4]
    add rax, rdx
    mov rsi, r15
    mov rdi, rbp
    call rax                        # -> rax, rdx, and up to rdi what was written from rbp on
    mov [r13], rax
    mov [r13+8], rdx
    mov rcx, rdi
    sub rcx, rbp
    mov [r13+16], ecx
    lea rdi, [r13+20]
    mov rsi, rbp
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

# The page at rdi is not to be touched.
forbid:
    mov esi, PAGE
    xor edx, edx
    mov r10d, 0x32                  # private, anonymous, here
    mov r8, -1
    xor r9d, r9d
    mov eax, SYS_mmap
    syscall
    test rax, rax
    js fails
    ret

# The routines: rsi = the text, rbx = the key, rdi = rbp = the place to write at.
.section .rodata
.balign 4
calls:
    .long c_valid-calls, c_str-calls, c_num-calls, c_copy-calls, c_esc-calls, c_skip-calls, c_walk-calls, c_get-calls, c_is-calls, c_none-calls
.bss
which:   .skip 8
length:  .skip 8
.text
c_valid:                            # 0: rax = the kind
    push rdi
    call js_valid
    pop rdi
    ret
c_str:                              # 1: rax = where it ends, and the text
    call js_str
    sub rax, r15
    ret
c_num:                              # 2: rax = the bits of the number
    call js_num
    vmovsd [rip+length], xmm0
    mov rax, [rip+length]
    mov rdi, rbp
    ret
c_copy:                             # 3: the copy
    call js_copy
    ret
c_esc:                              # 4: the inside of a string
    mov rdx, [rip+length]
    call js_esc
    ret
c_skip:                             # 5: rax = where the value ends
    push rdi
    call js_skip
    pop rdi
    sub rax, r15
    ret
c_walk:                             # 6: where the values begin and end, 32 bits each, of an object the keys before them
    cmp byte ptr [rsi], '{'
    je 3f
    call js_first
1:  test rax, rax
    jz 9f
    mov rsi, rax
    sub rax, r15
    mov [rdi], eax
    push rsi
    call js_skip
    pop rsi
    sub rax, r15
    mov [rdi+4], eax
    add rdi, 8
    call js_next
    jmp 1b
3:  call js_obj_first
4:  test rax, rax
    jz 9f
    mov rsi, rax
    sub rax, r15
    mov [rdi], eax
    call js_obj_val
    mov rsi, rax
    sub rax, r15
    mov [rdi+4], eax
    push rsi
    call js_skip
    pop rsi
    sub rax, r15
    mov [rdi+8], eax
    add rdi, 12
    call js_obj_next
    jmp 4b
9:  ret
c_get:                              # 7: rax = where the value of the key begins, or 0
    push rdi
    mov rdi, rbx
    call js_get
    pop rdi
    test rax, rax
    jz 1f
    sub rax, r15
1:  ret
c_is:                               # 8: rax = 1 when the value is the key as a string
    push rdi
    mov rdi, rbx
    call js_is_str
    sete al
    movzx eax, al
    pop rdi
    ret
c_none:                             # 9: rax = what js_first and js_get give where there is no value at all
    push rdi
    xor esi, esi
    call js_first
    push rax
    xor esi, esi
    mov rdi, rbx
    call js_get
    pop rcx
    or rax, rcx
    pop rdi
    ret
