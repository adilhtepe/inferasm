# A long piece of text without a break, merged into tokens (D168).
#
# bpe_piece (tok.s) looks at all symbols of a piece once for every rank that it merges.  That is the
# fastest for a word.  A piece of a million letters has thousands of ranks: 16 MiB, the longest
# request, took one to two minutes, in which the server does nothing else.  Here every pair of
# neighbours waits in the list of its rank, and only what a merge changes is looked at: the time grows
# with the length alone.  Which ranks have a list stands in a map of bits, with a second one over its words,
# so the lowest is found in 128 steps at most, whatever the order of the merges in the file.
#
#   bpe_long   the tokens of a piece of more than BPE_MAX (tok.s) bytes, as bpe_piece gives them
#
# The order is that of bpe_piece: the lowest rank, all its pairs from the left, then the lowest again.
# The lists are in no order.  That matters only where two pairs of a rank share a symbol, and those are
# pairs of the same symbol twice, in a run of it: so from any pair of a run bl_run goes to the
# begin of the run and merges all of it from there.
#
# Linked in the section zcode (docs/agent-engineering.md, Code placement): nothing moves.
.include "defs.inc"

.equ BL_RANKS, 1 << 19              # ranks at most (tok_bpe_init refuses more merges)
.equ BL_HEAD, 0xfff00000            # in the place of the pair before: this one is the first of the list of
                                    # rank bl_p - BL_HEAD,
.equ BL_NONE, 0xffffffff            # or in no list; and in bl_n and bl_h: no pair
.equ BL_MAX, BL_HEAD                # bytes of a piece: less than this
.equ BL_SUM, BL_RANKS/8
.equ BL_FIX, 4*BL_RANKS + 4*65536 + BL_SUM + BL_SUM/64      # bytes of the tables that do not grow with the piece

.section zvars,"aw",@nobits
.balign 8
bl_map:     .skip 8                 # the memory for a piece, and its bytes.  In it, u32 each:
bl_len:     .skip 8                 # first per byte of the piece, the length of the symbol that begins or ends there;
bl_n:       .skip 8                 # per byte, of the pair whose left symbol begins there, the next one in its list,
bl_p:       .skip 8                 # and the one before it;
bl_h:       .skip 8                 # per rank whose bit is set, the first of its list (else never read, so not filled);
bl_two:     .skip 8                 # and per two bytes, 2 + the rank of their pair, 0 = not looked up yet
bl_bits:    .skip 8                 # a bit per rank: it has a list; and from BL_SUM on a bit for each 64 of them
bl_same:    .skip 8                 # not 0: a run of the same symbol, and its length

.section zcode,"ax",@progbits
.balign 32
.globl bpe_long, BL_MAX

# From tok_long (ztok.s; in the AArch64 port bpe_piece): r12 = the bytes, r13 = how many (more than 1, less than
# BL_MAX), r14 = where the ids go, r15 = room left.  r14 and r15 move on; rbx, rbp, r12 and r13 stay.  Ends the
# program when the kernel refuses the memory.  Clobbers all other caller-saved registers.
bpe_long:
    push rbx
    push rbp
    lea rdi, [r13+r13*2]
    lea rdi, [rdi*4 + BL_FIX]
    mov [rip+bl_len], rdi
    call alloc
    mov [rip+bl_map], rax
    mov rbp, rax                    # rbp = the lengths
    lea rax, [rax+r13*4]
    mov [rip+bl_n], rax
    lea rax, [rax+r13*4]
    mov [rip+bl_p], rax
    lea rax, [rax+r13*4]
    mov [rip+bl_h], rax
    lea rdx, [rax+4*BL_RANKS]
    mov [rip+bl_two], rdx
    add rdx, 4*65536
    mov [rip+bl_bits], rdx
    mov edx, BL_NONE
    mov rdi, [rip+bl_p]
    xor ecx, ecx
2:  mov dword ptr [rbp+rcx*4], 1    # a symbol per byte
    mov [rdi+rcx*4], edx
    inc rcx
    cmp rcx, r13
    jb 2b
    lea rbx, [r13-2]                # from the end, so that a list begins with its leftmost pair
3:  movzx eax, byte ptr [r12+rbx]
    movzx edx, byte ptr [r12+rbx+1]
    shl eax, 8
    or eax, edx
    mov rcx, [rip+bl_two]
    mov eax, [rcx+rax*4]
    test eax, eax
    jnz 4f
    call bl_rank
    add eax, 2
    movzx ecx, byte ptr [r12+rbx]
    movzx edx, byte ptr [r12+rbx+1]
    shl ecx, 8
    or ecx, edx
    mov rdx, [rip+bl_two]
    mov [rdx+rcx*4], eax
4:  sub eax, 2
    call bl_put
    dec rbx
    jns 3b

.Lnext:                             # rbx = the lowest rank with a list
    mov r8, [rip+bl_bits]
    xor ecx, ecx
5:  mov rax, [r8+rcx*8+BL_SUM]
    test rax, rax
    jnz 6f
    inc ecx
    cmp ecx, BL_SUM/64/8
    jb 5b
    jmp .Lout
6:  bsf rax, rax
    shl ecx, 6
    add ecx, eax
    mov rax, [r8+rcx*8]             # (not 0: its bit in the map above is set)
    bsf rax, rax
    shl ecx, 6
    lea ebx, [rcx+rax]
7:  mov rdx, [rip+bl_h]             # all pairs of this one; those it makes have other ranks
    mov eax, [rdx+rbx*4]
    cmp eax, BL_NONE
    je 71f
    push rbx
    mov ebx, eax
    call bl_run
    pop rbx
    jmp 7b
71: mov r8, [rip+bl_bits]           # its list is empty (it may have been from the start: the pairs of a list
    mov ecx, ebx                    # are taken away by merges of others too)
    shr ebx, 6
    mov eax, 1
    shl rax, cl
    not rax
    and [r8+rbx*8], rax
    cmp qword ptr [r8+rbx*8], 0
    jne .Lnext
    mov ecx, ebx
    shr ebx, 6
    mov eax, 1
    shl rax, cl
    not rax
    and [r8+rbx*8+BL_SUM], rax
    jmp .Lnext

.Lout:                              # the symbols as ids
    xor ebx, ebx
8:  cmp rbx, r13
    jae 12f
    test r15, r15                   # (no room: the caller sees a full buffer)
    jz 12f
    lea rsi, [r12+rbx]
    mov edx, [rbp+rbx*4]
    add rbx, rdx
    call tok_find
    cmp rax, -1
    je 9f
    mov [r14], eax
    add r14, 4
    dec r15
    jmp 8b
9:  push rbp                        # not a token: its bytes one by one
    mov ebp, edx
    sub rbx, rbp
10: lea rsi, [r12+rbx]
    mov edx, 1
    call tok_find
    inc rbx
    cmp rax, -1
    je 11f
    test r15, r15
    jz 11f
    mov [r14], eax
    add r14, 4
    dec r15
11: dec ebp
    jnz 10b
    pop rbp
    jmp 8b
12: mov rdi, [rip+bl_map]
    mov rsi, [rip+bl_len]
    mov eax, SYS_munmap
    syscall
    pop rbp
    pop rbx
    ret

# The pair at rbx, and where it is one of a run of the same symbol, all pairs of the run from its left, are merged,
# and the pairs with a neighbour go to their lists.  Clobbers rbx and all caller-saved registers.
bl_run:
    mov qword ptr [rip+bl_same], 0
    mov ecx, [rbp+rbx*4]
    lea rdi, [rbx+rcx]
    cmp [rbp+rdi*4], ecx
    jne 3f
    call bl_equal
    test eax, eax
    jnz 3f
    mov ecx, [rbp+rbx*4]
    mov [rip+bl_same], rcx
1:  test rbx, rbx                   # to the begin of the run
    jz 3f
    mov ecx, [rbp+rbx*4]
    mov eax, [rbp+rbx*4-4]
    cmp eax, ecx
    jne 3f
    mov rdi, rbx
    sub rdi, rcx
    call bl_equal
    test eax, eax
    jnz 3f
    mov ecx, [rbp+rbx*4]
    sub rbx, rcx
    jmp 1b
3:  mov rax, rbx                    # rbx and its right neighbour: one symbol
    call bl_take
    mov eax, [rbp+rbx*4]
    add rax, rbx
    call bl_take
    mov ecx, [rbp+rbx*4]
    lea rax, [rbx+rcx]
    add ecx, [rbp+rax*4]
    mov [rbp+rbx*4], ecx
    lea rax, [rbx+rcx]
    mov [rbp+rax*4-4], ecx
    test rbx, rbx                   # with the one before it
    jz 4f
    push rbx
    mov eax, [rbp+rbx*4-4]
    sub rbx, rax
    mov rax, rbx
    call bl_take
    call bl_rank
    call bl_put
    pop rbx
4:  mov ecx, [rbp+rbx*4]            # rdi = the one behind it
    lea rdi, [rbx+rcx]
    cmp rdi, r13
    jae 6f
    mov rcx, [rip+bl_same]
    test rcx, rcx
    jz 5f
    cmp [rbp+rdi*4], ecx            # the run goes on when the next two are that symbol
    jne 5f
    call bl_equal
    test eax, eax
    jnz 5f
    mov rcx, [rip+bl_same]
    mov eax, [rbp+rbx*4]
    lea rdi, [rbx+rax]
    add rdi, rcx
    cmp rdi, r13
    jae 5f
    cmp [rbp+rdi*4], ecx
    jne 5f
    call bl_equal
    test eax, eax
    jnz 5f
    mov eax, [rbp+rbx*4]            # (the pair of this one with the next comes when that is merged)
    add rbx, rax
    jmp 3b
5:  call bl_rank
    jmp bl_put
6:  ret

# Are the ecx bytes at rbx and at rdi of the piece the same? -> eax = 0: yes.  Clobbers rcx, rdx, rdi.
bl_equal:
    add rdi, r12
    lea rdx, [r12+rbx]
1:  mov al, [rdx]
    cmp al, [rdi]
    jne 2f
    inc rdx
    inc rdi
    dec ecx
    jnz 1b
    xor eax, eax
    ret
2:  mov eax, 1
    ret

# The rank of the symbol at rbx with the next one -> eax, -1 = no merge.  Clobbers all other caller-saved registers.
bl_rank:
    lea rsi, [r12+rbx]
    mov edx, [rbp+rbx*4]
    lea rdi, [rsi+rdx]
    lea rax, [rbx+rdx]
    mov ecx, [rbp+rax*4]
    jmp mrg_rank

# The pair at rbx goes to the front of the list of rank eax, unless that is -1.  Clobbers rcx, rdx, rdi, r8, r9.
bl_put:
    cmp eax, -1
    je 3f
    mov r8, [rip+bl_bits]
    mov ecx, eax
    mov edi, eax
    shr edi, 6
    mov edx, 1
    shl rdx, cl
    test [r8+rdi*8], rdx
    jnz 1f
    or [r8+rdi*8], rdx              # the first of its rank
    mov ecx, edi
    shr edi, 6
    mov edx, 1
    shl rdx, cl
    or [r8+rdi*8+BL_SUM], rdx
    mov ecx, BL_NONE
    mov rdx, [rip+bl_h]
    jmp 4f
1:  mov rdx, [rip+bl_h]
    mov ecx, [rdx+rax*4]
4:  mov [rdx+rax*4], ebx
    mov rdi, [rip+bl_n]
    mov [rdi+rbx*4], ecx
    mov rdi, [rip+bl_p]
    cmp ecx, BL_NONE
    je 2f
    mov [rdi+rcx*4], ebx
2:  mov ecx, eax
    add ecx, BL_HEAD
    mov [rdi+rbx*4], ecx
3:  ret

# The pair at rax leaves its list, if it is in one.  Clobbers rcx, rdx, rdi, r8.
bl_take:
    mov rdi, [rip+bl_p]
    mov ecx, [rdi+rax*4]
    cmp ecx, BL_NONE
    je 3f
    mov dword ptr [rdi+rax*4], BL_NONE
    mov rdx, [rip+bl_n]
    mov r8d, [rdx+rax*4]
    cmp r8d, BL_NONE
    je 1f
    mov [rdi+r8*4], ecx
1:  cmp ecx, BL_HEAD
    jb 2f
    sub ecx, BL_HEAD
    mov rdx, [rip+bl_h]
2:  mov [rdx+rcx*4], r8d
3:  ret
