# AArch64.  Written by tools/a64/port.py from src/zzlong.s: a change belongs there, or
# in tools/a64/hand/ (docs/arm64.md).  The registers have the names of a64/defs.inc.
#
# A long piece of text without a break, merged into tokens (D168).
#
# bpe_piece (tok.s) looks at all symbols of a piece once for every rank that it merges.  That is the
# fastest for a word.  A piece of a million letters has thousands of ranks: 16 MiB, the longest
# request, took one to two minutes, in which the server does nothing else.  Here every pair of
# neighbours waits in the list of its rank, and only what a merge changes is looked at: the time grows
# with the length alone.  Which ranks have a list stands in a map of bits, with a second one over its words,
# so the lowest is found in 128 steps at most, whatever the order of the merges in the file.
#
# bpe_long   the tokens of a piece of more than BPE_MAX (tok.s) bytes, as bpe_piece gives them
#
# The order is that of bpe_piece: the lowest rank, all its pairs from the left, then the lowest again.
# The lists are in no order.  That matters only where two pairs of a rank share a symbol, and those are
# pairs of the same symbol twice, in a run of it: so from any pair of a run bl_run goes to the
# begin of the run and merges all of it from there.
#
# Linked in the section zcode (docs/agent-engineering.md, Code placement): nothing moves.
.include "defs.inc"

.equ BL_RANKS, 1 << 19              // ranks at most (tok_bpe_init refuses more merges)
.equ BL_HEAD, 0xfff00000            // in the place of the pair before: this one is the first of the list of
# rank bl_p - BL_HEAD,
.equ BL_NONE, 0xffffffff            // or in no list; and in bl_n and bl_h: no pair
.equ BL_MAX, BL_HEAD                // bytes of a piece: less than this
.equ BL_SUM, BL_RANKS/8
.equ BL_FIX, 4*BL_RANKS + 4*65536 + BL_SUM + BL_SUM/64 // bytes of the tables that do not grow with the piece

.section zvars,"aw",@nobits
.balign 8
bl_map:
    .skip 8                         // the memory for a piece, and its bytes.  In it, u32 each:
bl_len:
    .skip 8                         // first per byte of the piece, the length of the symbol that begins or ends there;
bl_n:
    .skip 8                         // per byte, of the pair whose left symbol begins there, the next one in its list,
bl_p:
    .skip 8                         // and the one before it;
bl_h:
    .skip 8                         // per rank whose bit is set, the first of its list (else never read, so not filled);
bl_two:
    .skip 8                         // and per two bytes, 2 + the rank of their pair, 0 = not looked up yet
bl_bits:
    .skip 8                         // a bit per rank: it has a list; and from BL_SUM on a bit for each 64 of them
bl_same:
    .skip 8                         // not 0: a run of the same symbol, and its length

.section zcode,"ax",@progbits
.globl bpe_long, BL_MAX

# From tok_long (ztok.s; in the AArch64 port bpe_piece): r12 = the bytes, r13 = how many (more than 1, less than
# BL_MAX), r14 = where the ids go, r15 = room left.  r14 and r15 move on; rbx, rbp, r12 and r13 stay.  Ends the
# program when the kernel refuses the memory.  Clobbers all other caller-saved registers.
bpe_long:
    PUSH x30
    PUSH rbx
    PUSH rbp
    add rdi, r13, r13, lsl #1
    lsl rdi, rdi, #2
    add rdi, rdi, #2424832
    add rdi, rdi, #1024
    adrp t0, bl_len
    str rdi, [t0, :lo12:bl_len]
    bl alloc
    adrp t0, bl_map
    str rax, [t0, :lo12:bl_map]
    mov rbp, rax                    // rbp = the lengths
    add rax, rax, r13, lsl #2
    adrp t0, bl_n
    str rax, [t0, :lo12:bl_n]
    add rax, rax, r13, lsl #2
    adrp t0, bl_p
    str rax, [t0, :lo12:bl_p]
    add rax, rax, r13, lsl #2
    adrp t0, bl_h
    str rax, [t0, :lo12:bl_h]
    add rdx, rax, #2097152
    adrp t0, bl_two
    str rdx, [t0, :lo12:bl_two]
    add rdx, rdx, #262144
    adrp t0, bl_bits
    str rdx, [t0, :lo12:bl_bits]
    mov edx, #-1
    adrp t0, bl_p
    ldr rdi, [t0, :lo12:bl_p]
    mov ecx, #0
2:  mov t0w, #1                     // a symbol per byte
    str t0w, [rbp, rcx, lsl #2]
    str edx, [rdi, rcx, lsl #2]
    add rcx, rcx, #1
    cmp rcx, r13
    b.lo 2b
    sub rbx, r13, #2                // from the end, so that a list begins with its leftmost pair
3:  ldrb eax, [r12, rbx]
    add t0, r12, rbx
    ldrb edx, [t0, #1]
    lsl eax, eax, #8
    orr eax, eax, edx
    adrp t0, bl_two
    ldr rcx, [t0, :lo12:bl_two]
    ldr eax, [rcx, rax, lsl #2]
    cbnz eax, 4f
    bl bl_rank
    add eax, eax, #2
    ldrb ecx, [r12, rbx]
    add t0, r12, rbx
    ldrb edx, [t0, #1]
    lsl ecx, ecx, #8
    orr ecx, ecx, edx
    adrp t0, bl_two
    ldr rdx, [t0, :lo12:bl_two]
    str eax, [rdx, rcx, lsl #2]
4:  sub eax, eax, #2
    bl bl_put
    subs rbx, rbx, #1
    b.pl 3b

.Lnext:
                                    // rbx = the lowest rank with a list
    adrp t0, bl_bits
    ldr r8, [t0, :lo12:bl_bits]
    mov ecx, #0
5:  add t0, r8, rcx, lsl #3
    add t1, t0, #65536
    ldr rax, [t1]
    cbnz rax, 6f
    add ecx, ecx, #1
    cmp ecx, #(BL_SUM/64/8)
    b.lo 5b
    b .Lout
6:  rbit t0, rax
    clz rax, t0
    lsl ecx, ecx, #6
    add ecx, ecx, eax
    ldr rax, [r8, rcx, lsl #3]      // (not 0: its bit in the map above is set)
    rbit t0, rax
    clz rax, t0
    lsl ecx, ecx, #6
    add ebx, ecx, eax
7:  adrp t0, bl_h                   // all pairs of this one; those it makes have other ranks
    ldr rdx, [t0, :lo12:bl_h]
    ldr eax, [rdx, rbx, lsl #2]
    cmn eax, #1
    b.eq 71f
    PUSH rbx
    mov ebx, eax
    bl bl_run
    POP rbx
    b 7b
71: adrp t0, bl_bits                // its list is empty (it may have been from the start: the pairs of a list
    ldr r8, [t0, :lo12:bl_bits]
    mov ecx, ebx                    // are taken away by merges of others too)
    lsr ebx, ebx, #6
    mov eax, #1
    lsl rax, rax, rcx
    mvn rax, rax
    ldr t0, [r8, rbx, lsl #3]
    and t0, t0, rax
    str t0, [r8, rbx, lsl #3]
    ldr t0, [r8, rbx, lsl #3]
    cbnz t0, .Lnext
    mov ecx, ebx
    lsr ebx, ebx, #6
    mov eax, #1
    lsl rax, rax, rcx
    mvn rax, rax
    add t1, r8, rbx, lsl #3
    add t2, t1, #65536
    ldr t0, [t2]
    and t0, t0, rax
    add t3, r8, rbx, lsl #3
    add t4, t3, #65536
    str t0, [t4]
    b .Lnext

.Lout:
                                    // the symbols as ids
    mov ebx, #0
8:  cmp rbx, r13
    b.hs 12f
                                    // (no room: the caller sees a full buffer)
    cbz r15, 12f
    add rsi, r12, rbx
    ldr edx, [rbp, rbx, lsl #2]
    add rbx, rbx, rdx
    bl tok_find
    cmn rax, #1
    b.eq 9f
    str eax, [r14]
    add r14, r14, #4
    sub r15, r15, #1
    b 8b
9:  PUSH rbp                        // not a token: its bytes one by one
    mov ebp, edx
    sub rbx, rbx, rbp
10: add rsi, r12, rbx
    mov edx, #1
    bl tok_find
    add rbx, rbx, #1
    cmn rax, #1
    b.eq 11f
    cbz r15, 11f
    str eax, [r14]
    add r14, r14, #4
    sub r15, r15, #1
11: subs ebp, ebp, #1
    b.ne 10b
    POP rbp
    b 8b
12: adrp t0, bl_map
    ldr rdi, [t0, :lo12:bl_map]
    adrp t0, bl_len
    ldr rsi, [t0, :lo12:bl_len]
    SYSCALL SYS_munmap
    POP rbp
    POP rbx
    POP x30
    ret

# The pair at rbx, and where it is one of a run of the same symbol, all pairs of the run from its left, are merged,
# and the pairs with a neighbour go to their lists.  Clobbers rbx and all caller-saved registers.
bl_run:
    PUSH x30
    adrp t0, bl_same
    str xzr, [t0, :lo12:bl_same]
    ldr ecx, [rbp, rbx, lsl #2]
    add rdi, rbx, rcx
    ldr t0w, [rbp, rdi, lsl #2]
    cmp t0w, ecx
    b.ne 3f
    bl bl_equal
    cbnz eax, 3f
    ldr ecx, [rbp, rbx, lsl #2]
    adrp t0, bl_same
    str rcx, [t0, :lo12:bl_same]
1:
                                    // to the begin of the run
    cbz rbx, 3f
    ldr ecx, [rbp, rbx, lsl #2]
    add t0, rbp, rbx, lsl #2
    ldr eax, [t0, #-4]
    cmp eax, ecx
    b.ne 3f
    mov rdi, rbx
    sub rdi, rdi, rcx
    bl bl_equal
    cbnz eax, 3f
    ldr ecx, [rbp, rbx, lsl #2]
    sub rbx, rbx, rcx
    b 1b
3:  mov rax, rbx                    // rbx and its right neighbour: one symbol
    bl bl_take
    ldr eax, [rbp, rbx, lsl #2]
    add rax, rax, rbx
    bl bl_take
    ldr ecx, [rbp, rbx, lsl #2]
    add rax, rbx, rcx
    ldr t0w, [rbp, rax, lsl #2]
    add ecx, ecx, t0w
    str ecx, [rbp, rbx, lsl #2]
    add rax, rbx, rcx
    add t0, rbp, rax, lsl #2
    str ecx, [t0, #-4]
                                    // with the one before it
    cbz rbx, 4f
    PUSH rbx
    add t0, rbp, rbx, lsl #2
    ldr eax, [t0, #-4]
    sub rbx, rbx, rax
    mov rax, rbx
    bl bl_take
    bl bl_rank
    bl bl_put
    POP rbx
4:  ldr ecx, [rbp, rbx, lsl #2]     // rdi = the one behind it
    add rdi, rbx, rcx
    cmp rdi, r13
    b.hs 6f
    adrp t0, bl_same
    ldr rcx, [t0, :lo12:bl_same]
    cbz rcx, 5f
    ldr t0w, [rbp, rdi, lsl #2]     // the run goes on when the next two are that symbol
    cmp t0w, ecx
    b.ne 5f
    bl bl_equal
    cbnz eax, 5f
    adrp t0, bl_same
    ldr rcx, [t0, :lo12:bl_same]
    ldr eax, [rbp, rbx, lsl #2]
    add rdi, rbx, rax
    add rdi, rdi, rcx
    cmp rdi, r13
    b.hs 5f
    ldr t0w, [rbp, rdi, lsl #2]
    cmp t0w, ecx
    b.ne 5f
    bl bl_equal
    cbnz eax, 5f
    ldr eax, [rbp, rbx, lsl #2]     // (the pair of this one with the next comes when that is merged)
    add rbx, rbx, rax
    b 3b
5:  bl bl_rank
    POP x30
    b bl_put
6:  POP x30
    ret

# Are the ecx bytes at rbx and at rdi of the piece the same? -> eax = 0: yes.  Clobbers rcx, rdx, rdi.
bl_equal:
    add rdi, rdi, r12
    add rdx, r12, rbx
1:  ldrb eax, [rdx]
    ldrb t0w, [rdi]
    cmp eax, t0w
    b.ne 2f
    add rdx, rdx, #1
    add rdi, rdi, #1
    subs ecx, ecx, #1
    b.ne 1b
    mov eax, #0
    ret
2:  mov eax, #1
    ret

# The rank of the symbol at rbx with the next one -> eax, -1 = no merge.  Clobbers all other caller-saved registers.
bl_rank:
    add rsi, r12, rbx
    ldr edx, [rbp, rbx, lsl #2]
    add rdi, rsi, rdx
    add rax, rbx, rdx
    ldr ecx, [rbp, rax, lsl #2]
    b mrg_rank

# The pair at rbx goes to the front of the list of rank eax, unless that is -1.  Clobbers rcx, rdx, rdi, r8, r9.
bl_put:
    cmn eax, #1
    b.eq 3f
    adrp t0, bl_bits
    ldr r8, [t0, :lo12:bl_bits]
    mov ecx, eax
    mov edi, eax
    lsr edi, edi, #6
    mov edx, #1
    lsl rdx, rdx, rcx
    ldr t0, [r8, rdi, lsl #3]
    tst t0, rdx
    b.ne 1f
    ldr t0, [r8, rdi, lsl #3]       // the first of its rank
    orr t0, t0, rdx
    str t0, [r8, rdi, lsl #3]
    mov ecx, edi
    lsr edi, edi, #6
    mov edx, #1
    lsl rdx, rdx, rcx
    add t1, r8, rdi, lsl #3
    add t2, t1, #65536
    ldr t0, [t2]
    orr t0, t0, rdx
    add t3, r8, rdi, lsl #3
    add t4, t3, #65536
    str t0, [t4]
    mov ecx, #-1
    adrp t0, bl_h
    ldr rdx, [t0, :lo12:bl_h]
    b 4f
1:  adrp t0, bl_h
    ldr rdx, [t0, :lo12:bl_h]
    ldr ecx, [rdx, rax, lsl #2]
4:  str ebx, [rdx, rax, lsl #2]
    adrp t0, bl_n
    ldr rdi, [t0, :lo12:bl_n]
    str ecx, [rdi, rbx, lsl #2]
    adrp t0, bl_p
    ldr rdi, [t0, :lo12:bl_p]
    cmn ecx, #1
    b.eq 2f
    str ebx, [rdi, rcx, lsl #2]
2:  mov ecx, eax
    mov t0w, #BL_HEAD
    add ecx, ecx, t0w
    str ecx, [rdi, rbx, lsl #2]
3:  ret

# The pair at rax leaves its list, if it is in one.  Clobbers rcx, rdx, rdi, r8.
bl_take:
    adrp t0, bl_p
    ldr rdi, [t0, :lo12:bl_p]
    ldr ecx, [rdi, rax, lsl #2]
    cmn ecx, #1
    b.eq 3f
    mov t0w, #-1
    str t0w, [rdi, rax, lsl #2]
    adrp t0, bl_n
    ldr rdx, [t0, :lo12:bl_n]
    ldr r8d, [rdx, rax, lsl #2]
    cmn r8d, #1
    b.eq 1f
    str ecx, [rdi, r8, lsl #2]
1:  cmn ecx, #1048576
    b.lo 2f
    mov t0w, #BL_HEAD
    sub ecx, ecx, t0w
    adrp t0, bl_h
    ldr rdx, [t0, :lo12:bl_h]
2:  str r8d, [rdx, rcx, lsl #2]
3:  ret
