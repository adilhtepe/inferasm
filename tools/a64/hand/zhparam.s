The passage of src/zhparam.s that tools/a64/port.py does not translate as it stands: hp_dec
pushes as many registers as the number has digits.

@x86
hp_dec:
    mov ecx, 10
    xor esi, esi
1:  xor edx, edx
    div rcx
    add edx, '0'
    push rdx
    inc esi
    test rax, rax
    jnz 1b
2:  pop rax
    stosb
    dec esi
    jnz 2b
    ret
@=
hp_dec:
    sub rsp, 24                     # the digits, the last one first: 20 at most
    mov ecx, 10
    xor esi, esi
1:  xor edx, edx
    div rcx
    add edx, '0'
    mov [rsp+rsi], dl
    inc esi
    test rax, rax
    jnz 1b
2:  movzx eax, byte ptr [rsp+rsi-1]
    stosb
    dec esi
    jnz 2b
    add rsp, 24
    ret
@x86
1: jnz 2f
    mov al, '0'
@=
1:  test edx, edx
    jnz 2f
    mov al, '0'
