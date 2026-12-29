The passages of src/zzwith.s that tools/a64/port.py does not translate as they stand: two quotients
of a product, milliseconds by tokens, which fits 64 bits.

@x86
    mul r8
    div rcx
@=
    imul rax, r8
    xor edx, edx
    div rcx

@x86
    mul r8
    div rbx
@=
    imul rax, r8
    xor edx, edx
    div rbx
