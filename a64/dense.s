# The dense decoders of the llama kind: the first models the port runs.  AArch64; follows
# src/zzdense.s routine by routine, and at the end src/zzdnmul.s, with the tables of
# src/dense.inc, and writes its bits (T-DENSE), but where qdot.s says that a Q8_0 product
# has others.
#
# Differences: the commands `fwd` and `gen` of main.s come here themselves (there is no other forward
# pass yet, A6), and the variables are read with LDV, two instructions of which the second
# loads.  The weights stay in the mapped file, but for the Q5_0 and Q5_1 matrices, and a
# head of a token is computed for itself.
.include "defs.inc"

.bss
.balign 16
dn_v:       .skip V_N*8             // the numbers of the metadata
dn_dim:     .skip DM_N*8            // the extents that follow from them
dn_gt:      .skip G_N*8             // the tensors of the model
dn_lt:      .skip DN_MAXB << L_SHIFT    // and of the blocks
dn_used:    .skip MAX_TENSORS       // 1: the tensor has a place
dn_arch:    .skip 8                 // the entry of dn_archs
dn_alen:    .skip 8                 // the length of its name
dn_nused:   .skip 8
dn_nbuf:    .skip 64                // a name of a tensor
dn_inv:     .skip 8                 // f64: what a position turns every pair by
dn_kq:      .skip 8                 // f32: 1 / sqrt(width of a head)
dn_ctx:     .skip 8                 // cells of the caches
dn_past:    .skip 8                 // tokens in them
dn_t:       .skip 8                 // tokens of the batch
dn_ids:     .skip 8
dn_il:      .skip 8                 // the block, for the dump
dn_fd:      .skip 8                 // the dump file, or -1
dn_st:      .skip 8                 // bytes from a token to the next in what follows:
dn_h:       .skip 8                 // the stream
dn_x:       .skip 8                 // its norm, then what a half adds to it
dn_q:       .skip 8
dn_k:       .skip 8
dn_val:     .skip 8
dn_o:       .skip 8                 // what the heads have read
dn_g:       .skip 8                 // the gate,
dn_u:       .skip 8                 // and what it is multiplied with
dn_cs:      .skip 8                 // cos and sin of a position
dn_lg:      .skip 8                 // the logits, a vocabulary a token
dn_sc:      .skip 8                 // scores, a context a thread,
dn_scst:    .skip 8                 // so many bytes apart
dn_lcur:    .skip 8                 // the block in work
dn_nw:      .skip 8                 // the weights of the norm in work
dn_ef:      .skip 8                 // dn_each: the routine
dn_akey:    .skip 8                 // the activations that are quantized: form + 8 * length, -1 = none
dn_ax:      .skip 8                 // the vectors they were made of
fj_y:       .skip 8                 // dn_fjob: the results of the first token
fj_ys:      .skip 8                 // and the bytes to those of the next
dnl_any:    .skip 8                 // 1: there are tensors of the type Q5_1
dnl_t:      .skip 8                 // dnl_job, dn_fjob: the tensor,
dnl_dst:    .skip 8                 // its new rows,
dnl_ob:     .skip 8                 // and their m + 16 d
dn_ob:      .skip 8                 // those of the product
dnl_off:    .skip MAX_TENSORS*8     // per tensor of the type Q5_1: m + 16 d of every block, f32
.balign 16
dn_ds:      .skip TMAX << 10        // per activation and block: scale times sum
dn_nolg:    .skip 8                 // 1: dn_batch computes no logits (em_on of src/)
gn_nend:    .skip 8                 // gen: how many tokens end a text,
gn_end:     .skip DN_NEND*4         // and which (u32)

.section .rodata
.balign 32
.include "dense.inc"

.text
.globl dn_check, dn_batch, dn_open

# \reg = the 8 bytes at \sym (aligned); the same for a float; and stored, through \tmp.
.macro LDV reg, sym
    adrp \reg, \sym
    ldr \reg, [\reg, :lo12:\sym]
.endm
.macro LDF reg, sym, tmp
    adrp \tmp, \sym
    ldr \reg, [\tmp, :lo12:\sym]
.endm
.macro STV reg, sym, tmp
    adrp \tmp, \sym
    str \reg, [\tmp, :lo12:\sym]
.endm
# \reg = the vector of token r12 in \base.  Changes t0.
.macro TOK reg, base
    LDV t0, dn_st
    mul t0, t0, r12
    LDV \reg, \base
    add \reg, \reg, t0
.endm
.macro SAVE
    stp x30, rbx, [sp, #-64]!
    stp rbp, r12, [sp, #16]
    stp r13, r14, [sp, #32]
    str r15, [sp, #48]
.endm
.macro RESTORE
    ldr r15, [sp, #48]
    ldp r13, r14, [sp, #32]
    ldp rbp, r12, [sp, #16]
    ldp x30, rbx, [sp], #64
.endm

# From the command fwd (main.s): rbp = the arguments ([rbp+8] the command).  Returns when
# the architecture is none of dn_archs; else runs the command and ends the program.
# Keeps rbx, rbp, r12 .. r15.
dn_check:
    PUSH x30
    LA rsi, dm_arch
    bl find_kv
    POP x30
    cbz rax, 9f
    ldr t0w, [rax, #K_TYPE]
    cmp t0w, #8
    b.ne 9f
    ldr rsi, [rax, #K_VAL]
    ldr rdx, [rsi], #8              // rsi, rdx = the name in the file
    LA rdi, dn_archs
1:  ldrb t0w, [rdi]
    cbz t0w, 9f
    mov rcx, #0
2:  ldrb t0w, [rdi, rcx]
    cbz t0w, 3f
    cmp rcx, rdx
    b.eq 4f
    ldrb t1w, [rsi, rcx]
    cmp t1w, t0w
    b.ne 4f
    add rcx, rcx, #1
    b 2b
3:  cmp rcx, rdx
    b.eq 5f
4:  add rdi, rdi, #DN_ASIZE
    b 1b
5:  STV rdi, dn_arch, t0
    STV rdx, dn_alen, t0
    LA rsi, dm_gen
    ldr rdi, [rbp, #8]
    bl str_eq
    b.eq dn_gen
    b dn_fwd
9:  ret

# End the program: "inferasm: ", rdx bytes at rsi, the message rdi.
dn_stop:
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    LA rsi, dm_pre
    mov rdx, #10
    mov rdi, #2
    SYSCALL SYS_write
    mov rsi, r12
    mov rdx, r13
    mov rdi, #2
    SYSCALL SYS_write
    mov rsi, rbx
    b die
# The same for a name of dense.inc at rsi that ends with a 0.
dn_stopz:
    mov rdx, #0
1:  ldrb t0w, [rsi, rdx]
    cbz t0w, dn_stop
    add rdx, rdx, #1
    b 1b

# Read the metadata into dn_v and check them.  Clobbers every register but sp.
dn_params:
    PUSH x30
    LA rbx, kvs
    LDV r12, n_kvs
1:  cbz r12, 20f
    ldr rsi, [rbx, #K_KEY]          // "<architecture>."
    ldr rdx, [rbx, #K_KLEN]
    LDV rcx, dn_alen
    cmp rdx, rcx
    b.ls 30f
    ldrb t0w, [rsi, rcx]
    cmp t0w, #'.'
    b.ne 30f
    LDV rdi, dn_arch
2:  subs rcx, rcx, #1
    b.mi 3f
    ldrb t0w, [rsi, rcx]
    ldrb t1w, [rdi, rcx]
    cmp t0w, t1w
    b.ne 30f
    b 2b
3:  LDV rcx, dn_alen
    add rsi, rsi, rcx
    add rsi, rsi, #1                // rsi, rdx = the rest of the key
    sub rdx, rdx, rcx
    sub rdx, rdx, #1
    LA rdi, dn_keys
4:  ldrb t0w, [rdi]
    cbz t0w, 18f
    cmp rdx, #DN_KSIZE-5            // (longer than any name of the table)
    b.hi 18f
    add t2, rdi, #4
    ldrb t0w, [t2, rdx]
    cbnz t0w, 6f
    mov rcx, #0
5:  cmp rcx, rdx
    b.eq 7f
    ldrb t0w, [rsi, rcx]
    cbz t0w, 6f
    ldrb t1w, [t2, rcx]
    cmp t0w, t1w
    b.ne 6f
    add rcx, rcx, #1
    b 5b
6:  add rdi, rdi, #DN_KSIZE
    b 4b
30: cmp rdx, #DM_ARCHLEN            // another key.  The architecture, of every file: this one
    b.ne 34f
    LA rdi, dm_arch
    mov rcx, #0
35: ldrb t0w, [rsi, rcx]
    ldrb t1w, [rdi, rcx]
    cmp t0w, t1w
    b.ne 34f
    add rcx, rcx, #1
    cmp rcx, rdx
    b.lo 35b
    ldr t0w, [rbx, #K_TYPE]
    cmp t0w, #8
    b.ne 17f
    ldr rsi, [rbx, #K_VAL]
    ldr rcx, [rsi], #8
    LDV t0, dn_alen
    cmp rcx, t0
    b.ne 17f
    LDV rdi, dn_arch
36: sub rcx, rcx, #1
    ldrb t0w, [rsi, rcx]
    ldrb t1w, [rdi, rcx]
    cmp t0w, t1w
    b.ne 17f
    cbnz rcx, 36b
    b 19f
34: LA rdi, dn_fams                 // of a family that may be there?
31: ldrb t0w, [rdi]
    cbz t0w, 18f
    mov rcx, #0
32: ldrb t0w, [rdi, rcx]
    cbz t0w, 19f
    cmp rcx, rdx
    b.hs 33f
    ldrb t1w, [rsi, rcx]
    cmp t0w, t1w
    b.ne 33f
    add rcx, rcx, #1
    b 32b
33: add rdi, rdi, #DN_FSIZE
    b 31b
7:  ldr ecx, [rbx, #K_TYPE]
    ldr rsi, [rbx, #K_VAL]
    ldrb r8d, [rdi, #1]             // the place in dn_v
    ldrb eax, [rdi]
    cmp eax, #DK_F32
    b.eq 10f
    cmp eax, #DK_NONE
    b.eq 11f
    cmp eax, #DK_ANY
    b.eq 19f
    cmp ecx, #4                     // u32, i32, u64, i64: from 0 to 2^31 - 1
    b.eq 8f
    cmp ecx, #5
    b.eq 8f
    cmp ecx, #10
    b.eq 9f
    cmp ecx, #11
    b.ne 17f
9:  ldr rdx, [rsi]
    b 91f
8:  ldr edx, [rsi]
91: mov t0, #0x7fffffff
    cmp rdx, t0
    b.hi 17f
    cmp eax, #DK_ZERO
    b.ne 12f
    cbnz rdx, 17f
    b 19f
10: cmp ecx, #6                     // a finite number above 0
    b.ne 17f
    ldr edx, [rsi]
    sub eax, edx, #1
    mov t0w, #0x7f800000-1
    cmp eax, t0w
    b.hs 17f
12: cbz rdx, 17f                    // (0 is "not in the file")
    LA rax, dn_v
    ldr t0, [rax, r8, lsl #3]       // a key that is there twice
    cbnz t0, 17f
    str rdx, [rax, r8, lsl #3]
    b 19f
11: cmp ecx, #8
    b.ne 17f
    ldr rax, [rsi]
    cmp rax, #4
    b.ne 17f
    ldr eax, [rsi, #8]
    LA t0, dm_none
    ldr t0w, [t0]
    cmp eax, t0w
    b.eq 19f
17: LA rdi, de_val
    b 16f
18: LA rdi, de_key
16: ldr rsi, [rbx, #K_KEY]
    ldr rdx, [rbx, #K_KLEN]
    b dn_stop
19: add rbx, rbx, #1 << K_SHIFT
    sub r12, r12, #1
    b 1b

20: LA rbx, dn_v
    LA rsi, dn_keys                 // what has to be there
21: ldrb t0w, [rsi]
    cbz t0w, 22f
    ldrb eax, [rsi, #1]
    ldrb t1w, [rsi, #2]
    add rsi, rsi, #DN_KSIZE
    cbz t1w, 21b
    ldr t0, [rbx, rax, lsl #3]
    cbnz t0, 21b
    sub rsi, rsi, #DN_KSIZE-4
    LA rdi, de_val
    b dn_stopz
.macro WANT at, cond                // the key of the place \at is to blame when \cond holds
    mov ecx, #\at
    b.\cond dn_blame
.endm
22: ldr rax, [rbx, #V_NB*8]
    cmp rax, #DN_MAXB
    WANT V_NB, hi
    ldr rax, [rbx, #V_D*8]
    cmp rax, #DN_MAXW
    WANT V_D, hi
    tst rax, #7
    WANT V_D, ne
    ldr rax, [rbx, #V_FF*8]
    cmp rax, #DN_MAXW
    WANT V_FF, hi
    tst rax, #7
    WANT V_FF, ne
    ldr r8, [rbx, #V_H*8]
    cmp r8, #DN_MAXH
    WANT V_H, hi
    ldr r9, [rbx, #V_KV*8]          // not there: as many as heads
    cmp r9, #0
    csel r9, r8, r9, eq
    str r9, [rbx, #V_KV*8]
    udiv rax, r8, r9
    msub rdx, rax, r9, r8
    cmp rdx, #0
    WANT V_KV, ne
    ldr r10, [rbx, #V_KL*8]         // not there: the stream shared among the heads
    cbnz r10, 23f
    ldr rax, [rbx, #V_D*8]
    udiv r10, rax, r8
    msub rdx, r10, r8, rax
    cmp rdx, #0
    WANT V_H, ne
23: str r10, [rbx, #V_KL*8]
    cmp r10, #DN_MAXHW
    WANT V_KL, hi
    cmp r10, #0
    WANT V_KL, eq
    tst r10, #15
    WANT V_KL, ne
    ldr rax, [rbx, #V_VL*8]         // not there: the stream shared among the heads, too
    cbnz rax, 24f
    ldr rax, [rbx, #V_D*8]
    udiv rax, rax, r8
24: cmp rax, r10
    WANT V_VL, ne
    ldr rax, [rbx, #V_ROT*8]
    cbz rax, 25f
    cmp rax, r10
    WANT V_ROT, ne
25: mul rax, r8, r10
    cmp rax, #DN_MAXW
    WANT V_H, hi
    ldr t0, [rbx, #V_BASE*8]
    cbnz t0, 26f
    LA t0, dc_base
    ldr ecx, [t0]
    str rcx, [rbx, #V_BASE*8]
26: ldr t0w, [rbx, #V_BASE*8]
    mov t1w, #DN_MINBASE
    cmp t0w, t1w
    WANT V_BASE, lo
    LA rdi, dn_dim
    mov t0, #1
    str t0, [rdi, #DM_1*8]
    str rax, [rdi, #DM_Q*8]
    mul r9, r9, r10
    str r9, [rdi, #DM_K*8]
    str r10, [rdi, #DM_H*8]
    lsr r10, r10, #1
    str r10, [rdi, #DM_R*8]
    ldr rax, [rbx, #V_D*8]
    str rax, [rdi, #DM_D*8]
    ldr rax, [rbx, #V_FF*8]
    str rax, [rdi, #DM_F*8]
    POP x30
    ret
# ecx = a place of dn_v: stop, naming its key.
dn_blame:
    LA rsi, dn_keys
1:  ldrb t0w, [rsi]
    cmp t0w, #DK_F32
    b.hi 2f                         // (the kinds without a place)
    ldrb t0w, [rsi, #1]
    cmp t0w, ecx
    b.eq 3f
2:  add rsi, rsi, #DN_KSIZE
    b 1b
3:  add rsi, rsi, #4
    LA rdi, de_val
    b dn_stopz

# Find the tensors of a table and check their extents.  rbx = the table, r15 = the places
# they go to, r14 = the end of what stands before their names in dn_nbuf.
# Clobbers every register but rbx, sp and r12 .. r15.
dn_find:
    stp x30, rbx, [sp, #-32]!
    str r12, [sp, #16]
1:  ldrb t0w, [rbx, #4]
    cbz t0w, 9f
    add rsi, rbx, #4                // the name
    mov rdi, r14
2:  ldrb t0w, [rsi], #1
    strb t0w, [rdi], #1
    cbnz t0w, 2b
    ldrb t0w, [rbx, #1]
    LDV rax, dn_arch
    ldr eax, [rax, #DN_NAME]
    mov ecx, #DN_QKNORM
    cmp t0w, #DT_QKN
    b.eq 21f
    mov ecx, #DN_FREQS
    cmp t0w, #DT_FRQ
    b.ne 3f
21: tst eax, ecx
    b.eq 8f
3:  LA rsi, dn_nbuf
    bl find_tensor
    cbnz rax, 4f
    ldrb t0w, [rbx, #1]
    cmp t0w, #DT_FRQ
    b.ls 8f
    LA rsi, dn_nbuf
    LA rdi, de_miss
    b dn_stopz
4:  mov r12, rax
    LA rcx, tensors                 // it has a place
    sub rax, rax, rcx
    lsr rax, rax, #T_SHIFT
    LA rcx, dn_used
    mov t0w, #1
    strb t0w, [rcx, rax]
    LDV rax, dn_nused
    add rax, rax, #1
    STV rax, dn_nused, t0
    LA rcx, dn_dim
    ldrb eax, [rbx, #2]
    ldr rax, [rcx, rax, lsl #3]
    ldr t0, [r12, #T_DIMS]
    cmp rax, t0
    b.ne 7f
    ldrb eax, [rbx, #3]
    ldr rax, [rcx, rax, lsl #3]
    ldr t0, [r12, #T_DIMS+8]
    cmp rax, t0
    b.ne 7f
    ldr t0, [r12, #T_DIMS+16]
    cmp t0, #1
    b.ne 7f
    ldr t0, [r12, #T_DIMS+24]
    cmp t0, #1
    b.ne 7f
    ldrb t0w, [rbx, #3]
    cmp t0w, #DM_1
    b.ne 5f
    ldr rdi, [r12, #T_DIMS]         // one extent: its values as f32
    lsl rdi, rdi, #2
    bl alloc
    mov rdi, r12
    mov r12, rax
    mov rdx, rax
    bl tensor_f32
5:  ldrb eax, [rbx]
    str r12, [r15, rax, lsl #3]
8:  add rbx, rbx, #DN_TSIZE
    b 1b
7:  LA rsi, dn_nbuf
    LA rdi, de_dims
    b dn_stopz
9:  ldr r12, [sp, #16]
    ldp x30, rbx, [sp], #32
    ret

# Read the model and make room for dn_ctx tokens, TMAX a batch.  Clobbers every register
# but sp.
dn_init:
    PUSH x30
    bl dn_params
    LA rsi, dm_split                // a split model: are all its tensors here?
    bl find_kv
    cbz rax, 101f
    ldr t0w, [rax, #K_TYPE]
    cmp t0w, #2                     // (a u16, as gguf-split writes it)
    b.ne 102f
    ldr rax, [rax, #K_VAL]
    ldrh t0w, [rax]
    cmp t0w, #1
    b.ls 101f
    LA rsi, dm_total
    bl find_kv
    cbz rax, 102f
    ldr t0w, [rax, #K_TYPE]         // (an i32; a u32 will do)
    sub t0w, t0w, #4
    cmp t0w, #1
    b.hi 102f
    ldr rax, [rax, #K_VAL]
    ldr eax, [rax]
    LDV t0, n_tensors
    cmp rax, t0
    b.eq 101f
102:
    LA rsi, dm_split
    LA rdi, de_split
    b dn_stopz
101:
    LA rsi, dn_gtens+4              // the vocabulary is as large as the lookup table
    bl find_tensor
    cbz rax, 1f
    ldr rax, [rax, #T_DIMS+8]
    cmp rax, #DN_MAXV
    mov ecx, #V_VOC
    b.hi dn_blame
    STV rax, dn_dim+DM_V*8, t0
    LDV rcx, dn_v+V_VOC*8
    cbz rcx, 1f
    cmp rax, rcx
    mov ecx, #V_VOC
    b.ne dn_blame
1:  LA rbx, dn_gtens
    LA r15, dn_gt
    LA r14, dn_nbuf
    bl dn_find
    LDV rax, dn_gt+G_OUT*8
    cbnz rax, 2f
    LDV rax, dn_gt+G_EMBD*8
    STV rax, dn_gt+G_OUT*8, t0
2:  mov r13, #0                     // the blocks
3:  LA t0, dm_blk
    ldr eax, [t0]
    LA r14, dn_nbuf
    str eax, [r14], #4
    mov eax, r13d                   // below 256: up to three digits
    mov ecx, #100
    mov r8d, #0
    mov t2w, #10
4:  udiv t0w, eax, ecx
    msub r9d, t0w, ecx, eax
    orr r8d, r8d, t0w
    cbnz r8d, 5f
    cmp ecx, #1
    b.ne 6f
5:  add t0w, t0w, #'0'
    strb t0w, [r14], #1
6:  udiv ecx, ecx, t2w
    mov eax, r9d
    cbnz ecx, 4b
    mov t0w, #'.'
    strb t0w, [r14], #1
    LA r15, dn_lt
    add r15, r15, r13, lsl #L_SHIFT
    LA rbx, dn_ltens
    bl dn_find
    LDV rdi, dn_dim+DM_K*8          // its caches, f16
    LDV t0, dn_ctx
    mul rdi, rdi, t0
    lsl rdi, rdi, #1
    mov rbx, rdi
    bl alloc
    str rax, [r15, #L_CK*8]
    mov rdi, rbx
    bl alloc
    str rax, [r15, #L_CV*8]
    add r13, r13, #1
    LDV t0, dn_v+V_NB*8
    cmp r13, t0
    b.lo 3b
    LDV rax, dn_nused               // every tensor of the file has a place
    LDV t0, n_tensors
    cmp rax, t0
    b.eq 8f
    LA rcx, dn_used
    LA rbx, tensors
7:  ldrb t0w, [rcx], #1
    add rbx, rbx, #1 << T_SHIFT
    cbnz t0w, 7b
    sub rbx, rbx, #1 << T_SHIFT
    ldr rsi, [rbx, #T_NAME]
    ldr rdx, [rbx, #T_NLEN]
    LA rdi, de_extra
    b dn_stop

8:  bl dnl_weights                  // where they lie and in which form
    LDV rax, dn_v+V_D*8             // the vectors of a batch
    LDV rcx, dn_v+V_FF*8
    cmp rax, rcx
    csel rax, rcx, rax, lo
    LDV rcx, dn_dim+DM_Q*8
    cmp rax, rcx
    csel rax, rcx, rax, lo
    add rax, rax, #255              // (zeros behind a vector, for the rows with such)
    and rax, rax, #-256
    lsl rax, rax, #2
    add rax, rax, #64
    STV rax, dn_st, t0
    lsl r12, rax, #7
    LA rbx, dn_h
9:  mov rdi, r12
    bl alloc
    str rax, [rbx], #8
    LA rax, dn_lg
    cmp rbx, rax
    b.lo 9b
    LDV rdi, dn_dim+DM_V*8
    lsl rdi, rdi, #9                // TMAX floats a token
    bl alloc
    STV rax, dn_lg, t0
    LDV rax, dn_ctx
    lsl rax, rax, #2
    add rax, rax, #64+63
    and rax, rax, #-64
    STV rax, dn_scst, t0
    LDV rdi, pool_n
    mul rdi, rdi, rax
    bl alloc
    STV rax, dn_sc, t0

    LDV rdi, dn_dim+DM_R*8          // what a position turns pair i by: base^(-i / pairs)
    lsl rdi, rdi, #3
    bl alloc
    STV rax, dn_inv, t0
    LDF s0, dn_v+V_BASE*8, t0
    fcvt d0, s0
    bl dn_log
    fmov d6, d0
    LDV t0, dn_dim+DM_R*8
    scvtf d7, t0
    mov r12, #0
10: scvtf d0, r12
    fmul d0, d0, d6
    fdiv d0, d0, d7
    bl dn_nexp
    LDV rcx, dn_gt+G_FREQ*8
    cbz rcx, 11f
    ldr t0w, [rcx, r12, lsl #2]
    mov t1w, #DN_MINFREQ
    sub t0w, t0w, t1w
    mov t1w, #0x7f800000-DN_MINFREQ
    cmp t0w, t1w
    b.hs 12f
    ldr s1, [rcx, r12, lsl #2]
    fcvt d1, s1
    fdiv d0, d0, d1
11: LDV rcx, dn_inv
    str d0, [rcx, r12, lsl #3]
    add r12, r12, #1
    LDV t0, dn_dim+DM_R*8
    cmp r12, t0
    b.lo 10b
    b 13f
12: LA rsi, dn_gtens+G_FREQ*DN_TSIZE+4
    LA rdi, de_freq
    b dn_stopz
13: LDV t0, dn_dim+DM_H*8
    scvtf s0, t0
    fsqrt s0, s0
    fmov s1, #1.0
    fdiv s0, s1, s0
    STV s0, dn_kq, t0
    POP x30
    ret

# d0 = log(d0), f64, for a finite normal number above 0: x = m 2^e with m in
# [1/sqrt 2, sqrt 2), log m = 2 atanh((m-1)/(m+1)) as a series of 13 terms.
# Clobbers rax, rcx, t0, v1-v5.
dn_log:
    fmov rax, d0
    lsr rcx, rax, #52
    sub rcx, rcx, #1023
    and rax, rax, #0x000fffffffffffff
    orr rax, rax, #0x3ff0000000000000
    fmov d0, rax
    fmov d5, #1.0
    LDF d1, dc_sqrt2, t0
    fcmp d0, d1
    b.lo 1f
    fadd d1, d5, d5
    fdiv d0, d0, d1
    add rcx, rcx, #1
1:  fsub d1, d0, d5
    fadd d2, d0, d5
    fdiv d1, d1, d2                 // s
    fmul d2, d1, d1
    movi d0, #0
    mov eax, #25
2:  scvtf d3, eax
    fdiv d3, d5, d3
    fmul d0, d0, d2
    fadd d0, d0, d3
    subs eax, eax, #2
    b.pl 2b
    fmul d0, d0, d1
    fadd d0, d0, d0
    scvtf d3, rcx
    LDF d4, dc_ln2, t0
    fmul d3, d3, d4
    fadd d0, d0, d3
    ret

# d0 = exp(-d0), f64, for |x| < 700: -x = n log 2 + r, the series of exp r with 18 terms,
# the exponent n.  Clobbers rax, rcx, t0, v1-v5.
dn_nexp:
    movi d1, #0
    fsub d0, d1, d0
    LDF d2, dc_iln2, t0
    fmul d1, d0, d2
    fcvtns rcx, d1                  // nearest
    scvtf d1, rcx
    LDF d2, dc_ln2, t0
    fmul d1, d1, d2
    fsub d0, d0, d1                 // r
    fmov d5, #1.0
    fmov d1, d5
    mov eax, #18
1:  scvtf d2, eax
    fdiv d2, d0, d2
    fmul d1, d1, d2
    fadd d1, d1, d5
    subs eax, eax, #1
    b.ne 1b
    add rcx, rcx, #1023
    lsl rcx, rcx, #52
    fmov d2, rcx
    fmul d0, d1, d2
    ret

# `inferasm fwd <dump file, or -> <ids> <files...>`, from dn_check: the most likely next
# token after every token, batch_n tokens at a time.  Does not return.
dn_fwd:
    LDV t0, lora_count
    cbz t0, 1f
    LA rsi, de_lora
    b die
1:  ldr rdi, [rbp, #24]             // room for the ids: fewer than characters
    mov rax, #0
2:  ldrb t0w, [rdi, rax]
    add rax, rax, #1
    cbnz t0w, 2b
    lsl rdi, rax, #2
    bl alloc
    STV rax, dn_ids, t0
    mov rbx, rax
    ldr r13, [rbp, #24]
    mov r12, #0
3:  mov rsi, r13                    // a number; from 2^31 - 1 on it stays there, an id that
    mov rax, #0                     // is in no vocabulary
    mov rdx, #0x7fffffff
    mov t1, #10
31: ldrb t0w, [rsi]
    sub t0w, t0w, #'0'
    cmp t0w, #9
    b.hi 32f
    madd rax, rax, t1, t0
    cmp rax, rdx
    csel rax, rdx, rax, hi
    add rsi, rsi, #1
    b 31b
32: cmp rsi, r13
    b.eq .Ldn_ids
    mov r13, rsi
    str eax, [rbx, r12, lsl #2]
    add r12, r12, #1
    ldrb t0w, [r13], #1
    cbz t0w, 4f
    cmp t0w, #','
    b.ne .Ldn_ids
    ldrb t0w, [r13]                 // one comma may follow the last
    cbnz t0w, 3b
4:  STV r12, dn_ctx, t0
    stp rbp, r12, [sp, #-16]!
    bl dn_init
    ldp rbp, r12, [sp], #16
    LDV rax, dn_v+V_CTX*8
    cbz rax, 5f
    cmp r12, rax
    b.hi .Ldn_ctx
5:  mov t1, #-1
    STV t1, dn_fd, t0
    ldr rdi, [rbp, #16]
    ldrh t0w, [rdi]
    cmp t0w, #'-'                   // "-" and the terminator: no dump file
    b.eq 6f
    bl dn_open
6:  LDV r15, dn_ids
7:  mov rdi, r15                    // a batch
    LDV rsi, batch_n
    cmp rsi, r12
    csel rsi, r12, rsi, hi
    mov r14, rsi
    bl dn_batch
    mov r13, #0                     // a token of it
8:  LDV rbx, dn_dim+DM_V*8
    mul rsi, rbx, r13
    LDV t0, dn_lg
    add rsi, t0, rsi, lsl #2
    bl dn_best
    PUSH rdx
    LA rsi, dm_pos
    bl out_cstr
    LDV rax, dn_past
    sub rax, rax, r14
    add rax, rax, r13
    bl out_u64
    LA rsi, dm_amax
    bl out_cstr
    POP rax
    bl out_u64
    mov eax, #10
    bl out_char
    add r13, r13, #1
    cmp r13, r14
    b.lo 8b
    bl out_flush
    add r15, r15, r14, lsl #2
    subs r12, r12, r14
    b.ne 7b
    b exit_ok
.Ldn_ids:
    LA rsi, de_ids
    b die
.Ldn_ctx:
    LA rsi, de_ctx
    b die

# rsi = the logits of a token -> rdx = the most likely next one, of equal ones the first.
# Clobbers rax, rcx, v0, v1.
dn_best:
    LDV rcx, dn_dim+DM_V*8
    ldr s0, [rsi]
    mov rdx, #0
    mov rax, #1
1:  cmp rax, rcx
    b.hs 3f
    ldr s1, [rsi, rax, lsl #2]
    fcmp s1, s0
    b.le 2f
    b.vs 2f
    fmov s0, s1
    mov rdx, rax
2:  add rax, rax, #1
    b 1b
3:  ret

# `inferasm gen <n> <text> <files...>`, from dn_check: at most n tokens after a text, the
# most likely one every time, and behind them the text they stand for.  The text gets no
# chat template, and the names of special tokens in it are text.  Does not return.
dn_gen:
    LDV t0, lora_count
    cbz t0, 1f
    LA rsi, de_lora
    b die
1:  bl dn_first
    mov rbx, rax                    // the token before the text, -1 = none
    ldr rsi, [rbp, #16]
    bl parse_u64
    mov r13, rax                    // r13 = tokens to generate
    cmp rax, #DN_MAXC
    b.hi .Ldn_ctx
    ldr r15, [rbp, #24]
    mov r12, #0
1:  ldrb t0w, [r15, r12]
    cbz t0w, 2f
    add r12, r12, #1
    b 1b
2:  add rdi, r12, r13               // a token has a byte at the least
    add rdi, rdi, #2
    lsl rdi, rdi, #2
    bl alloc
    mov r14, rax                    // r14 = the ids
    mov rdi, rax
    cmn rbx, #1
    b.eq 3f
    str ebx, [rdi], #4
3:  mov rsi, r15
    mov rdx, r12
    add rcx, r12, #1
    bl tok_encode
    mov r12, rax
    cmn rbx, #1
    b.eq 4f
    add r12, r12, #1
4:  cbz r12, .Ldn_none              // r12 = the tokens of the text
    add rax, r12, r13
    cmp rax, #DN_MAXC
    b.hi .Ldn_ctx
    STV rax, dn_ctx, t0
    LDV t0, batch_set               // without -b: as many tokens a batch as there may be
    cbnz t0, 5f
    mov t0, #TMAX
    STV t0, batch_n, t1
5:  stp r12, r13, [sp, #-32]!
    str r14, [sp, #16]
    bl dn_init
    bl dn_ends
    ldr r14, [sp, #16]
    ldp r12, r13, [sp], #32
    LDV rax, dn_v+V_CTX*8
    cbz rax, 6f
    LDV t0, dn_ctx
    cmp t0, rax
    b.hi .Ldn_ctx
6:  mov t1, #-1
    STV t1, dn_fd, t0
    mov t1, #1                      // dn_batch computes no logits: dn_last does, for one token
    STV t1, dn_nolg, t0
    mov rbx, r14
7:  mov rdi, rbx                    // the text, a batch at a time
    LDV rsi, batch_n
    cmp rsi, r12
    csel rsi, r12, rsi, hi
    sub r12, r12, rsi
    add rbx, rbx, rsi, lsl #2
    bl dn_batch
    cbnz r12, 7b
    mov r14, rbx                    // r14 = the first new token, rbx = behind the last
8:  cbz r13, 10f
    bl dn_last
    LDV rsi, dn_lg
    bl dn_best
    str edx, [rbx]
    mov r12, rdx
    mov rax, rdx
    bl out_u64
    mov eax, #' '
    bl out_char
    bl out_flush
    LA rsi, gn_end                  // an end of the text?  It is printed, not said
    LDV rcx, gn_nend
9:  cbz rcx, 91f
    sub rcx, rcx, #1
    ldr t0w, [rsi, rcx, lsl #2]
    cmp t0w, r12d
    b.ne 9b
    b 10f
91: add rbx, rbx, #4
    subs r13, r13, #1
    b.eq 10f
    sub rdi, rbx, #4
    mov rsi, #1
    bl dn_batch
    b 8b
10: mov eax, #10
    bl out_char
11: cmp r14, rbx
    b.hs 12f
    ldr edi, [r14], #4
    LDV t0, tok_n
    cmp rdi, t0                     // (the matrix may have more rows than there are tokens)
    b.hs 11b
    bl tok_piece
    mov rsi, rax
    bl out_bytes
    b 11b
12: mov eax, #10
    bl out_char
    b exit_ok
.Ldn_none:
    LA rsi, de_none
    b die

# The logits of the last token of the batch before, which computed none, to dn_lg.
# Clobbers all caller-saved registers.
dn_last:
    LDV rsi, dn_t
    sub rsi, rsi, #1
    LDV t0, dn_st
    mul rsi, rsi, t0
    LDV t0, dn_x
    add rsi, rsi, t0
    mov t1, #1
    STV t1, dn_t, t0
    LDV rdi, dn_gt+G_OUT*8
    LDV rdx, dn_lg
    b dn_mul

# Does the file put a token before every text?  Its key says so; without one a "llama-bpe"
# file does and no other (as llama.cpp has it).  -> eax = 1 or 0.
# Clobbers what find_kv does, t0.
dn_adds_bos:
    PUSH x30
    LA rsi, dm_kabos
    bl find_kv
    POP x30
    cbz rax, 1f
    ldr t0w, [rax, #K_TYPE]
    cmp t0w, #7                     // a bool
    b.ne 1f
    ldr rax, [rax, #K_VAL]
    ldrb t0w, [rax]
    cmp t0w, #0
    cset eax, ne
    ret
1:  LDV t0, tk_kind
    cmp t0, #TK_LLAMA
    cset eax, eq
    ret

# rsi = a key of the metadata -> rax = the id it holds, a u32 or an i32, or -1 without one
# or for one the tokenizer does not have.  Clobbers what find_kv does, t0.
dn_tokid:
    PUSH x30
    bl find_kv
    POP x30
    cbz rax, 1f
    ldr t0w, [rax, #K_TYPE]
    sub t0w, t0w, #4
    cmp t0w, #1
    b.hi 1f
    ldr rax, [rax, #K_VAL]
    ldr eax, [rax]
    LDV t0, tok_n
    cmp rax, t0
    b.lo 2f
1:  mov rax, #-1
2:  ret

# The token before every text -> rax, -1 = none.  Stops the program when the file says
# there is one and names none.  Clobbers what find_kv does, t0.
dn_first:
    PUSH x30
    bl dn_adds_bos
    mov t0w, eax
    mov rax, #-1
    cbz t0w, 1f
    LA rsi, dm_kbos
    bl dn_tokid
    cmn rax, #1
    b.ne 1f
    LA rsi, de_bos
    b die
1:  POP x30
    ret

# The tokens that end a text -> gn_end, their number -> gn_nend: those the file names and
# those with a text of dm_ends.  Clobbers all caller-saved registers.
dn_ends:
    stp x30, rbx, [sp, #-16]!
    LA rbx, dm_keos
1:  mov rsi, rbx                    // dm_keos and dm_kend, one after the other
    bl dn_tokid
    bl .Ldn_end
    bl .Ldn_skip
    b.ne 1b
    LA rbx, dm_ends
2:  mov rsi, rbx
    mov rdx, #0
3:  add rdx, rdx, #1
    ldrb t0w, [rsi, rdx]
    cbnz t0w, 3b
    bl tok_find
    bl .Ldn_end
    bl .Ldn_skip
    b.ne 2b
    ldp x30, rbx, [sp], #16
    ret
.Ldn_end:                           // rax = one of them, or -1
    cmn rax, #1
    b.eq 1f
    LDV rcx, gn_nend
    LA rdx, gn_end
    str eax, [rdx, rcx, lsl #2]
    add rcx, rcx, #1
    STV rcx, gn_nend, t0
1:  ret
.Ldn_skip:                          // rbx to the text behind the one at rbx: Z = none
    ldrb t0w, [rbx], #1
    cbnz t0w, .Ldn_skip
    ldrb t0w, [rbx]
    cmp t0w, #0
    ret

# Compute the next tokens.  rdi = ids (u32), rsi = how many, 1 .. TMAX, for which dn_ctx
# has room behind dn_past.  Leaves the logits of token i at dn_lg + i * vocabulary * 4
# and adds the tokens to dn_past.  Clobbers all caller-saved registers.
dn_batch:
    SAVE
    STV rsi, dn_t, t0
    mov rbp, rdi
    mov t1, #-1
    STV t1, dn_il, t0
    mov r12, #0
1:  ldr r13d, [rbp, r12, lsl #2]
    LDV t0, dn_dim+DM_V*8
    cmp r13, t0
    b.hs .Ldn_tok
    LDV rbx, dn_gt+G_EMBD*8
    ldr edi, [rbx, #T_TYPE]
    ldr rsi, [rbx, #T_DIMS]
    bl type_row_bytes
    ldr rsi, [rbx, #T_DATA]
    madd rsi, rax, r13, rsi
    ldr edi, [rbx, #T_TYPE]
    TOK rdx, dn_h
    ldr rcx, [rbx, #T_DIMS]
    bl dequant
    bl dn_angle
    add r12, r12, #1
    LDV t0, dn_t
    cmp r12, t0
    b.lo 1b
    LA rdi, dd_embd
    LDV rsi, dn_h
    bl dn_dump
    mov r13, #0
    LA rbx, dn_lt                   // rbx = the tensors of the block
2:  STV r13, dn_il, t0
    bl dn_attn
    bl dn_ffn
    LA rdi, dd_last
    LDV rsi, dn_h
    bl dn_dump
    add rbx, rbx, #1 << L_SHIFT
    add r13, r13, #1
    LDV t0, dn_v+V_NB*8
    cmp r13, t0
    b.lo 2b
    mov t1, #-1
    STV t1, dn_il, t0
    LDV r8, dn_gt+G_ONORM*8
    bl dn_norms
    LDV t0, dn_nolg
    cbnz t0, 4f
    LDV rdi, dn_gt+G_OUT*8
    LDV rsi, dn_x
    LDV rdx, dn_lg
    LDV rcx, dn_dim+DM_V*8
    lsl rcx, rcx, #2
    bl dn_mul
    mov r12, #0
3:  LDV rdx, dn_dim+DM_V*8
    mul rsi, rdx, r12
    LDV t0, dn_lg
    add rsi, t0, rsi, lsl #2
    LA rdi, dd_logits
    bl dn_record
    add r12, r12, #1
    LDV t0, dn_t
    cmp r12, t0
    b.lo 3b
4:  LDV t1, dn_t
    LDV rax, dn_past
    add rax, rax, t1
    STV rax, dn_past, t0
    RESTORE
    ret
.Ldn_tok:
    LA rsi, de_tok
    b die

# cos and sin of the angles of token r12 (its pairs of cos, then those of sin).  The angle
# is formed and brought into one turn in f64: as f32 it would be 0.004 off at 100,000.
# Clobbers rax, rcx, rdx, rsi, rdi, t0, t1, v0-v7.
dn_angle:
    stp x30, rbx, [sp, #-32]!
    stp r14, r15, [sp, #16]
    TOK r15, dn_cs
    LDV rax, dn_past
    add rax, rax, r12
    scvtf d7, rax
    LDV r14, dn_inv
    mov rbx, #0
1:  ldr d0, [r14, rbx, lsl #3]
    fmul d0, d7, d0
    LDF d2, dc_i2pi, t0
    fmul d1, d0, d2
    frintm d1, d1                   // down
    LDF d2, dc_2pi, t0
    fmul d1, d1, d2
    fsub d0, d0, d1
    fcvt s0, d0
    bl sincos
    LDV rcx, dn_dim+DM_R*8
    add rcx, r15, rcx, lsl #2
    str s1, [r15, rbx, lsl #2]
    str s0, [rcx, rbx, lsl #2]
    add rbx, rbx, #1
    LDV t0, dn_dim+DM_R*8
    cmp rbx, t0
    b.lo 1b
    ldp r14, r15, [sp, #16]
    ldp x30, rbx, [sp], #32
    ret

# The RMS norm of the stream of every token into dn_x, with the weights r8.
# Clobbers all caller-saved registers, rbx and r12.
dn_norms:
    STV r8, dn_nw, t0
    LA rdi, 1f
    b dn_each
1:  TOK rsi, dn_h
    TOK rdx, dn_x
    LDV rcx, dn_v+V_D*8
    LDV r8, dn_nw
    LDF s0, dn_v+V_EPS*8, t0
    b rms_norm

# x[i] += y[i].  rsi = x, rdx = y, rcx = n, a multiple of 8.  Clobbers rcx, rdx, rsi, v0-v3.
dn_add:
1:  ldp q0, q1, [rsi]
    ldp q2, q3, [rdx], #32
    fadd v0.4s, v0.4s, v2.4s
    fadd v1.4s, v1.4s, v3.4s
    stp q0, q1, [rsi], #32
    subs rcx, rcx, #8
    b.hi 1b
    ret

# dn_x of every token to its stream.  Clobbers all caller-saved registers, rbx and r12.
dn_adds:
    LA rdi, 1f
    b dn_each
1:  TOK rsi, dn_h
    TOK rdx, dn_x
    LDV rcx, dn_v+V_D*8
    b dn_add

# The attention half of the block rbx: dn_h += attention(norm(dn_h)).
# Keeps rbx, rbp, r13.  Clobbers the other registers.
dn_attn:
    stp x30, rbx, [sp, #-32]!
    str r13, [sp, #16]
    STV rbx, dn_lcur, t0
    ldr r8, [rbx, #L_AN*8]
    bl dn_norms
    ldr rbx, [sp, #8]
    ldr rdi, [rbx, #L_Q*8]
    LDV rsi, dn_x
    LDV rdx, dn_q
    LDV rcx, dn_st
    bl dn_mul
    ldr rdi, [rbx, #L_K*8]
    LDV rsi, dn_x
    LDV rdx, dn_k
    LDV rcx, dn_st
    bl dn_mul_same
    ldr rdi, [rbx, #L_V*8]
    LDV rsi, dn_x
    LDV rdx, dn_val
    LDV rcx, dn_st
    bl dn_mul_same
    LA rdi, dn_qkv
    bl dn_each
    LA rdi, dn_ajob
    bl pool_run
    ldr rbx, [sp, #8]
    ldr rdi, [rbx, #L_O*8]
    LDV rsi, dn_o
    LDV rdx, dn_x
    LDV rcx, dn_st
    bl dn_mul
    LA rdi, dd_attn
    LDV rsi, dn_x
    bl dn_dump
    bl dn_adds
    ldr r13, [sp, #16]
    ldp x30, rbx, [sp], #32
    ret

# dn_each: the heads of token r12, of the block rbx, and those of k and v into the caches,
# where a head has all its cells one after the other, as half floats.
dn_qkv:
    PUSH x30
    TOK rsi, dn_q
    ldr rdx, [rbx, #L_QB*8]
    ldr r15, [rbx, #L_QN*8]
    LDV r14, dn_v+V_H*8
    LDV rcx, dn_dim+DM_Q*8
    bl dn_heads
    TOK rsi, dn_k
    ldr rdx, [rbx, #L_KB*8]
    ldr r15, [rbx, #L_KN*8]
    LDV r14, dn_v+V_KV*8
    LDV rcx, dn_dim+DM_K*8
    bl dn_heads
    ldr rdx, [rbx, #L_VB*8]
    cbz rdx, 2f
    TOK rsi, dn_val
    LDV rcx, dn_dim+DM_K*8
    bl dn_add
2:  LDV rcx, dn_dim+DM_H*8
    LDV r8, dn_past
    add r8, r8, r12
    mul r8, r8, rcx
    lsl r8, r8, #1                  // r8 = the cell in the caches of a head
    LDV r9, dn_ctx
    mul r9, r9, rcx
    lsl r9, r9, #1                  // r9 = the size of those
    TOK rsi, dn_k
    TOK rdx, dn_val
    ldr r10, [rbx, #L_CK*8]
    add r10, r10, r8
    ldr r11, [rbx, #L_CV*8]
    add r11, r11, r8
    LDV r14, dn_v+V_KV*8
3:  mov rax, #0
4:  ldp q0, q1, [rsi], #32
    ldp q2, q3, [rdx], #32
    fcvtn v0.4h, v0.4s
    fcvtn2 v0.8h, v1.4s
    fcvtn v2.4h, v2.4s
    fcvtn2 v2.8h, v3.4s
    str q0, [r10, rax]
    str q2, [r11, rax]
    add rax, rax, #16
    cmp rax, rcx, lsl #1
    b.lo 4b
    add r10, r10, r9
    add r11, r11, r9
    subs r14, r14, #1
    b.ne 3b
    POP x30
    ret

# The heads of q or k of token r12: the bias, the norm, the rotation.  rsi = the values,
# rcx = how many, rdx = the bias or 0, r15 = the weights of the norm or 0, r14 = heads.
# Clobbers rax, rcx, rdx, rsi, rdi, r8, r9, r13, r14, t0, v0-v7, v16-v21.
dn_heads:
    PUSH x30
    mov r13, rsi
    cbz rdx, 1f
    bl dn_add
1:  cbz r15, 2f
    mov rsi, r13
    mov rdx, r13
    LDV rcx, dn_dim+DM_H*8
    mov r8, r15
    LDF s0, dn_v+V_EPS*8, t0
    bl rms_norm
2:  TOK r8, dn_cs                   // r8 = cos, r9 = sin
    LDV rcx, dn_dim+DM_R*8
    add r9, r8, rcx, lsl #2
    mov rsi, r13
    LDV rax, dn_arch
    ldr eax, [rax, #DN_NAME]
    tst eax, #DN_HALVES
    b.eq 4f
    add rdx, rsi, rcx, lsl #2
3:  ldp q0, q4, [rsi]               // x[i] with x[i + d/2], eight pairs
    ldp q1, q5, [rdx]
    ldp q16, q17, [r8], #32
    ldp q18, q19, [r9], #32
    fmul v2.4s, v0.4s, v16.4s
    fmul v6.4s, v4.4s, v17.4s
    fmul v3.4s, v1.4s, v18.4s
    fmul v7.4s, v5.4s, v19.4s
    fsub v2.4s, v2.4s, v3.4s
    fsub v6.4s, v6.4s, v7.4s
    fmul v0.4s, v0.4s, v18.4s
    fmul v4.4s, v4.4s, v19.4s
    fmul v1.4s, v1.4s, v16.4s
    fmul v5.4s, v5.4s, v17.4s
    fadd v0.4s, v0.4s, v1.4s
    fadd v4.4s, v4.4s, v5.4s
    stp q2, q6, [rsi], #32
    stp q0, q4, [rdx], #32
    subs rcx, rcx, #8
    b.hi 3b
    b 5f
4:  ld2 {v0.4s, v1.4s}, [rsi]       // x[2i] with x[2i + 1], four pairs
    ldr q4, [r8], #16
    ldr q5, [r9], #16
    fmul v2.4s, v0.4s, v4.4s
    fmul v3.4s, v1.4s, v5.4s
    fsub v2.4s, v2.4s, v3.4s
    fmul v0.4s, v0.4s, v5.4s
    fmul v1.4s, v1.4s, v4.4s
    fadd v3.4s, v0.4s, v1.4s
    st2 {v2.4s, v3.4s}, [rsi], #32
    subs rcx, rcx, #4
    b.hi 4b
5:  LDV rcx, dn_dim+DM_H*8
    add r13, r13, rcx, lsl #2
    subs r14, r14, #1
    b.ne 1b
    POP x30
    ret

# Job of a thread (rdi = its index): its share of the heads of all tokens.  A head reads
# the cells up to its own token: the softmax of q . k / sqrt(d) weighs v.
dn_ajob:
    SAVE
    sub sp, sp, #32
    LDV r15, dn_scst
    mul r15, r15, rdi
    LDV t0, dn_sc
    add r15, r15, t0                // r15 = the scores
    mov rsi, rdi
    LDV rdi, dn_t
    LDV t0, dn_v+V_H*8
    mul rdi, rdi, t0
    LDV rcx, pool_n
    bl part_range
    mov rbx, rax                    // rbx = a head of a token
    str rdx, [sp]
1:  ldr t0, [sp]
    cmp rbx, t0
    b.hs 9f
    LDV t1, dn_v+V_H*8
    udiv r12, rbx, t1               // r12 = the token
    msub r13, r12, t1, rbx          // r13 = the head
    LDV t2, dn_v+V_KV*8             // its head of k and v
    udiv t2, t1, t2
    udiv rax, r13, t2
    LDV t2, dn_ctx
    mul rax, rax, t2
    LDV rcx, dn_dim+DM_H*8
    lsl rcx, rcx, #1
    mul r14, rax, rcx               // r14 = where its cells begin
    mul r13, r13, rcx
    lsl r13, r13, #1
    TOK rax, dn_q
    add rax, rax, r13
    str rax, [sp, #8]               // q
    TOK rax, dn_o
    add rax, rax, r13
    str rax, [sp, #16]              // the result
    LDV rax, dn_past
    add rax, rax, r12
    add rax, rax, #1
    str rax, [sp, #24]              // cells
    LDV rax, dn_lcur
    ldr rbp, [rax, #L_CK*8]
    add rbp, rbp, r14
    mov r13, #0
2:  ldr rsi, [sp, #8]               // the operations of dot_f32 in its order
    LDV rcx, dn_dim+DM_H*8
    movi v0.4s, #0
    movi v1.4s, #0
    movi v2.4s, #0
    movi v3.4s, #0
21: ldp q16, q17, [rbp], #32
    ldp q4, q5, [rsi], #32
    ldp q6, q7, [rsi], #32
    fcvtl v18.4s, v16.4h
    fcvtl2 v19.4s, v16.8h
    fcvtl v20.4s, v17.4h
    fcvtl2 v21.4s, v17.8h
    fmul v4.4s, v4.4s, v18.4s
    fmul v5.4s, v5.4s, v19.4s
    fmul v6.4s, v6.4s, v20.4s
    fmul v7.4s, v7.4s, v21.4s
    fadd v0.4s, v0.4s, v4.4s
    fadd v1.4s, v1.4s, v5.4s
    fadd v2.4s, v2.4s, v6.4s
    fadd v3.4s, v3.4s, v7.4s
    subs rcx, rcx, #16
    b.hi 21b
    fadd v0.4s, v0.4s, v2.4s
    fadd v1.4s, v1.4s, v3.4s
    fadd v0.4s, v0.4s, v1.4s
    faddp v0.4s, v0.4s, v0.4s
    faddp s0, v0.2s
    LDF s1, dn_kq, t0
    fmul s0, s0, s1
    str s0, [r15, r13, lsl #2]
    add r13, r13, #1
    ldr t0, [sp, #24]
    cmp r13, t0
    b.lo 2b
    mov rsi, r15
    mov rcx, r13
    bl dn_softmax
    LDV rax, dn_lcur
    ldr rdx, [rax, #L_CV*8]
    add rdx, rdx, r14
    ldr rdi, [sp, #16]
    LDV rcx, dn_dim+DM_H*8
    movi v0.4s, #0
    mov rax, #0
3:  str q0, [rdi, rax]
    add rax, rax, #16
    cmp rax, rcx, lsl #2
    b.lo 3b
    mov r13, #0
4:  add t0, r15, r13, lsl #2
    ld1r {v2.4s}, [t0]
    mov rax, rcx
    mov rsi, rdi
5:  ldr q1, [rdx], #16
    fcvtl v0.4s, v1.4h
    fcvtl2 v1.4s, v1.8h
    ldp q3, q4, [rsi]
    fmul v0.4s, v2.4s, v0.4s
    fmul v1.4s, v2.4s, v1.4s
    fadd v0.4s, v0.4s, v3.4s
    fadd v1.4s, v1.4s, v4.4s
    stp q0, q1, [rsi], #32
    subs rax, rax, #8
    b.hi 5b
    add r13, r13, #1
    ldr t0, [sp, #24]
    cmp r13, t0
    b.lo 4b
    add rbx, rbx, #1
    b 1b
9:  add sp, sp, #32
    RESTORE
    ret

.macro VMAX2 a, b                   // as vmaxps: the second one where one is a NaN
    fcmgt v2.4s, \a\().4s, \b\().4s
    bif \a\().16b, \b\().16b, v2.16b
.endm
# x = softmax(x): exp(x - max) / sum, the sum in f64, of every eighth value for itself, and the
# eight sums at the end.  rsi = x, rcx = n > 0; the room is a multiple of 8, and what is
# behind n in it is written.  Clobbers rax, rcx, rdx, r8, t0, v0-v7, v16-v19, v23-v26.
dn_softmax:
    PUSH x30
    ldr eax, [rsi]                  // behind the end a value that does not change the max
    mov rdx, rcx
1:  tst rdx, #7
    b.eq 2f
    str eax, [rsi, rdx, lsl #2]
    add rdx, rdx, #1
    b 1b
2:  ldp q4, q5, [rsi]               // (rdx = n, up to a multiple of 8)
    mov r8, #8
21: cmp r8, rdx
    b.hs 22f
    add rax, rsi, r8, lsl #2
    ldp q0, q1, [rax]
    VMAX2 v4, v0
    VMAX2 v5, v1
    add r8, r8, #8
    b 21b
22: VMAX2 v4, v5
    ext v0.16b, v4.16b, v4.16b, #8
    VMAX2 v4, v0
    rev64 v0.4s, v4.4s
    VMAX2 v4, v0
    mov r8, #0
3:  add rax, rsi, r8, lsl #2
    ldp q0, q1, [rax]
    fsub v0.4s, v0.4s, v4.4s
    fsub v1.4s, v1.4s, v4.4s
    bl vexp8
    stp q0, q1, [rax]
    add r8, r8, #8
    cmp r8, rdx
    b.lo 3b
4:  cmp rcx, rdx                    // nothing behind the end
    b.hs 41f
    str wzr, [rsi, rcx, lsl #2]
    add rcx, rcx, #1
    b 4b
41: movi v23.2d, #0
    movi v24.2d, #0
    movi v25.2d, #0
    movi v26.2d, #0
    mov r8, #0
5:  add rax, rsi, r8, lsl #2
    ldp q0, q1, [rax]
    fcvtl v2.2d, v0.2s
    fcvtl2 v3.2d, v0.4s
    fcvtl v0.2d, v1.2s
    fcvtl2 v1.2d, v1.4s
    fadd v23.2d, v23.2d, v2.2d
    fadd v24.2d, v24.2d, v3.2d
    fadd v25.2d, v25.2d, v0.2d
    fadd v26.2d, v26.2d, v1.2d
    add r8, r8, #8
    cmp r8, rdx
    b.lo 5b
    fadd v23.2d, v23.2d, v25.2d
    fadd v24.2d, v24.2d, v26.2d
    fadd v23.2d, v23.2d, v24.2d
    faddp d5, v23.2d
    fcvt s5, d5
    fmov s0, #1.0
    fdiv s0, s0, s5
    dup v0.4s, v0.s[0]
    mov r8, #0
6:  add rax, rsi, r8, lsl #2
    ldp q1, q2, [rax]
    fmul v1.4s, v0.4s, v1.4s
    fmul v2.4s, v0.4s, v2.4s
    stp q1, q2, [rax]
    add r8, r8, #8
    cmp r8, rdx
    b.lo 6b
    POP x30
    ret

# The feed-forward half of the block rbx: dn_h += down(silu(gate x) * up x), x = norm(dn_h).
# Keeps rbx, rbp, r13.  Clobbers the other registers.
dn_ffn:
    stp x30, rbx, [sp, #-16]!
    ldr r8, [rbx, #L_FN*8]
    bl dn_norms
    ldr rbx, [sp, #8]
    ldr rdi, [rbx, #L_FG*8]
    LDV rsi, dn_x
    LDV rdx, dn_g
    LDV rcx, dn_st
    bl dn_mul
    ldr rdi, [rbx, #L_FU*8]
    LDV rsi, dn_x
    LDV rdx, dn_u
    LDV rcx, dn_st
    bl dn_mul_same
    LA rdi, 1f
    bl dn_each
    ldr rbx, [sp, #8]
    ldr rdi, [rbx, #L_FD*8]
    LDV rsi, dn_g
    LDV rdx, dn_x
    LDV rcx, dn_st
    bl dn_mul
    LA rdi, dd_ffn
    LDV rsi, dn_x
    bl dn_dump
    bl dn_adds
    ldp x30, rbx, [sp], #16
    ret
1:  TOK rsi, dn_g
    TOK rdx, dn_u
    LDV rcx, dn_v+V_FF*8
    b swiglu

# Open the dump file.  rdi = path.  Clobbers rax, rdx, rsi, rdi, r10, x8, t0, t6.
dn_open:
    mov rsi, rdi
    mov rdi, #-100                  // AT_FDCWD
    mov rdx, #0x241                 // O_WRONLY | O_CREAT | O_TRUNC
    mov r10, #0644
    SYSCALL SYS_openat
    tbnz rax, #63, 1f
    STV rax, dn_fd, t0
    ret
1:  LA rsi, de_dump
    b die

# A vector of the width of the stream of every token to the dump file, when one is open.
# rdi = name, rsi = the vector of the first token.  Clobbers the caller-saved registers
# and r12.
dn_dump:
    LDV t0, dn_fd
    tbnz t0, #63, 9f
    stp x30, r14, [sp, #-32]!
    str r15, [sp, #16]
    mov r14, rdi
    mov r15, rsi
    mov r12, #0
1:  mov rdi, r14
    mov rsi, r15
    LDV rdx, dn_v+V_D*8
    bl dn_record
    LDV t0, dn_st
    add r15, r15, t0
    add r12, r12, #1
    LDV t0, dn_t
    cmp r12, t0
    b.lo 1b
    ldr r15, [sp, #16]
    ldp x30, r14, [sp], #32
9:  ret
# One record of token r12, in the form of dump_vec (src/model.s): name[24], block, 0,
# position, count, then the values.  rdi = name, rsi = values, rdx = count.
# Clobbers rax, rcx, rdx, rsi, rdi, r8, r9, x8, t0, t1, t6.
dn_record:
    LDV t0, dn_fd
    tbnz t0, #63, 9f
    mov r8, rsi
    mov r9, rdx
    sub sp, sp, #64
    str x30, [sp, #48]
    stp xzr, xzr, [sp]
    stp xzr, xzr, [sp, #16]
    mov rcx, #0
1:  ldrb t0w, [rdi, rcx]
    cbz t0w, 2f
    strb t0w, [sp, rcx]
    add rcx, rcx, #1
    b 1b
2:  LDV t0, dn_il
    str t0w, [sp, #24]
    LDV rax, dn_past
    add rax, rax, r12
    str eax, [sp, #32]
    str r9d, [sp, #36]
    mov rsi, sp
    mov rdx, #40
    bl 3f
    mov rsi, r8
    lsl rdx, r9, #2
    bl 3f
    ldr x30, [sp, #48]
    add sp, sp, #64
9:  ret
3:  LDV rdi, dn_fd                  // all rdx bytes at rsi
    SYSCALL SYS_write
    cmp rax, #0
    b.le 4f
    add rsi, rsi, rax
    subs rdx, rdx, rax
    b.ne 3b
    ret
4:  LA rsi, de_dump
    b die

# ---- src/zzdnmul.s: the weights ----

# Behind the reading of the tensors, once: a second entry for a lookup table that is the
# output matrix too, for the lookup needs the rows as the file has them; Q5_0 and Q5_1
# matrices as Q8_0 rows; half of the rows for each half of the threads.
# Clobbers all caller-saved registers, rbx, r12 .. r15.
dnl_weights:
    PUSH x30
    LDV rax, dn_gt+G_EMBD*8
    LDV rcx, dn_gt+G_OUT*8
    cmp rax, rcx
    b.ne 1f
    LDV rdi, n_tensors
    add t1, rdi, #1
    STV t1, n_tensors, t0
    LA rcx, tensors
    add rdi, rcx, rdi, lsl #T_SHIFT
    STV rdi, dn_gt+G_OUT*8, t0
    ldp q0, q1, [rax]
    ldp q2, q3, [rax, #32]
    stp q0, q1, [rdi]
    stp q2, q3, [rdi, #32]
1:  mov r12, #0
2:  LA rbx, tensors
    add rbx, rbx, r12, lsl #T_SHIFT
    ldr rax, [rbx, #T_DIMS+8]
    lsr rax, rax, #1
    LA rcx, t_split
    str rax, [rcx, r12, lsl #3]
    LDV t0, dn_gt+G_EMBD*8
    cmp rbx, t0
    b.eq 3f
    ldr eax, [rbx, #T_TYPE]
    sub eax, eax, #GT_Q5_0
    cmp eax, #GT_Q5_1-GT_Q5_0
    b.hi 3f
    bl dnl_open
3:  add r12, r12, #1
    LDV t0, n_tensors
    cmp r12, t0
    b.lo 2b
    POP x30
    ret

# The Q5_0 or Q5_1 tensor rbx (index r12) as Q8_0 rows of a multiple of 256 values in
# private memory.  Keeps rbx, r12, r13.  Clobbers the other registers.
dnl_open:
    PUSH x30
    STV rbx, dnl_t, t0
    ldr r14, [rbx, #T_DIMS]
    add r14, r14, #255
    and r14, r14, #-256             // r14 = the new length
    ldr r15, [rbx, #T_DIMS+8]
    lsr rdi, r14, #5
    mov t0, #34
    mul rdi, rdi, t0
    mul rdi, rdi, r15
    bl alloc
    STV rax, dnl_dst, t0
    ldr eax, [rbx, #T_TYPE]
    cmp eax, #GT_Q5_1
    b.ne 1f
    lsr rdi, r14, #3
    mul rdi, rdi, r15
    bl alloc
    STV rax, dnl_ob, t0
    LA rcx, dnl_off
    str rax, [rcx, r12, lsl #3]
    mov t1, #1
    STV t1, dnl_any, t0
1:  LA rdi, dnl_job
    bl pool_run
    str r14, [rbx, #T_DIMS]
    mov eax, #GT_Q8_0
    str eax, [rbx, #T_TYPE]
    LDV rax, dnl_dst
    str rax, [rbx, #T_DATA]
    POP x30
    ret

# Its job.  rdi = thread index.
dnl_job:
    SAVE
    LDV rbx, dnl_t
    mov rsi, rdi
    ldr rdi, [rbx, #T_DIMS+8]
    LDV rcx, pool_n
    bl part_range
    mov r12, rax                    // row
    mov rbp, rdx
    ldr edi, [rbx, #T_TYPE]
    ldr rsi, [rbx, #T_DIMS]
    bl type_row_bytes
    mov r13, rax                    // bytes of a row in the file
    ldr r14, [rbx, #T_DIMS]
    lsr r14, r14, #5                // its blocks
    add r15, r14, #7
    and r15, r15, #-8               // and those of a new row
    LA t0, q5_bit
    ldr q18, [t0]
    movi v16.16b, #15
    movi v17.16b, #0xf0
1:  cmp r12, rbp
    b.hs 9f
    ldr rsi, [rbx, #T_DATA]
    madd rsi, r13, r12, rsi
    mov t0, #34
    mul t0, t0, r15
    LDV rdi, dnl_dst
    madd rdi, t0, r12, rdi
    LDV r8, dnl_ob
    lsl t0, r15, #2
    madd r8, t0, r12, r8
    mov rcx, r14
    ldr r9d, [rbx, #T_TYPE]
2:  ldrh eax, [rsi], #2
    strh eax, [rdi], #2
    cmp r9d, #GT_Q5_1
    b.ne 3f
    fmov s0, eax                    // m + 16 d
    fcvt s0, h0
    fmov s1, #16.0
    fmul s0, s0, s1
    ldr h1, [rsi], #2
    fcvt s1, h1
    fadd s0, s0, s1
    str s0, [r8], #4
3:  ldr q2, [rsi, #4]               // without the fifth bit q - 16 is the lower four with
    ushr v3.16b, v2.16b, #4         // the upper half of the byte set
    and v2.16b, v2.16b, v16.16b
    ldrb t0w, [rsi]
    ldrb t1w, [rsi, #1]
    dup v0.8b, t0w
    dup v1.8b, t1w
    ins v0.d[1], v1.d[0]
    cmtst v0.16b, v0.16b, v18.16b
    bic v0.16b, v17.16b, v0.16b
    orr v2.16b, v2.16b, v0.16b
    ldrb t0w, [rsi, #2]
    ldrb t1w, [rsi, #3]
    dup v0.8b, t0w
    dup v1.8b, t1w
    ins v0.d[1], v1.d[0]
    cmtst v0.16b, v0.16b, v18.16b
    bic v0.16b, v17.16b, v0.16b
    orr v3.16b, v3.16b, v0.16b
    stp q2, q3, [rdi], #32
    add rsi, rsi, #20
    subs rcx, rcx, #1
    b.ne 2b
    add r12, r12, #1
    b 1b
9:  RESTORE
    ret

# ---- work on every token ----

.equ DN_FEW, 8                      // tokens: fewer are done by the main thread alone
# Call the routine rdi for every token of the batch, r12 = its index, rbx = dn_lcur, the
# block: on all threads, or on this one when they are few.  The routine keeps rbx, rbp
# and r12 and may clobber the other registers.  Clobbers rbx and all but rbp, r13 .. r15.
dn_each:
    STV rdi, dn_ef, t0
    LA rdi, dn_ejob
    LDV t1, dn_t
    cmp t1, #DN_FEW
    b.hs pool_run
    stp x30, r13, [sp, #-32]!
    stp r14, r15, [sp, #16]
    LDV rbx, dn_lcur
    mov r12, #0
1:  LDV t0, dn_ef
    blr t0
    add r12, r12, #1
    LDV t0, dn_t
    cmp r12, t0
    b.lo 1b
    ldp r14, r15, [sp, #16]
    ldp x30, r13, [sp], #32
    ret
dn_ejob:
    SAVE
    mov rsi, rdi
    LDV rdi, dn_t
    LDV rcx, pool_n
    bl part_range
    mov r12, rax
    mov rbp, rdx
    LDV rbx, dn_lcur
    b 2f
1:  LDV t0, dn_ef
    blr t0
    add r12, r12, #1
2:  cmp r12, rbp
    b.lo 1b
    RESTORE
    ret

# ---- the products ----

# One product for all tokens.  rdi = the matrix, rsi = the activation of the first token
# (the others dn_st apart), rdx = its result, rcx = bytes from a result to the next.
# dn_mul_same: the activations are those of the product before; when the kernel wants them
# in the form they have, they are not quantized again.
# Clobbers all caller-saved registers.
dn_mul:
    mov t1, #-1
    STV t1, dn_akey, t0
dn_mul_same:
    SAVE
    mov rbx, rdi
    mov r13, rsi
    mov r14, rdx
    mov r15, rcx
    bl mv_begin
    STV r13, dn_ax, t0
    LDV rax, mv_kern
    LA t0, kern_float
    cmp rax, t0
    b.eq 20f
    LA t0, kern_q8                  // the form: 1 as Q8_0 has it, 2 as K blocks
    cmp rax, t0
    mov t1, #2
    csinc rbp, t1, xzr, ne
    LDV t1, mv_nin                  // and the length: Q5 rows are longer than Q8_0 rows
    add t1, rbp, t1, lsl #3
    LDV t0, dn_akey
    cmp t1, t0
    b.eq 4f
    STV t1, dn_akey, t0
    PUSH rbx
    LA rdi, dn_act
    bl dn_each
    POP rbx
4:  cmp rbp, #1
    b.ne 6f
    LA t1, dn_kq8
    STV t1, mv_kern, t0
    LA rcx, tensors                 // the part of Q5_1 that a signed byte does not hold
    sub rax, rbx, rcx
    lsr rax, rax, #T_SHIFT
    LA rcx, dnl_off
    ldr rax, [rcx, rax, lsl #3]
    cbz rax, 6f
    STV rax, dn_ob, t0
    LA t1, dn_offs
    STV t1, mv_post, t0
6:  mov rdi, rbx
    mov rsi, #0
    ldr rdx, [rbx, #T_DIMS+8]
    bl mv_seg
    mov r12, #0
7:  mov rdi, r12
    mov rsi, r14
    bl mv_pair
    add r14, r14, r15
    add r12, r12, #1
    LDV t0, dn_t
    cmp r12, t0
    b.lo 7b
    bl mv_run
9:  RESTORE
    ret
20: STV r14, fj_y, t0               // floats
    STV r15, fj_ys, t0
    STV rbx, dnl_t, t0
    LA rcx, tensors
    sub rax, rbx, rcx
    lsr rax, rax, #T_SHIFT
    LA rcx, t_split
    ldr rsi, [rcx, rax, lsl #3]     // rows of node 0, of node 1
    ldr rdx, [rbx, #T_DIMS+8]
    LDV t0, pool_n
    lsl t0, t0, #4
    udiv rcx, rdx, t0
    lsl rcx, rcx, #2
    add rcx, rcx, #4                // by fours, about four shares a thread
    sub rdx, rdx, rsi
    LA rdi, dn_fjob
    bl pool_rows
    b 9b

# dn_each: the activation of token r12, and for Q5_1 matrices what dn_offs needs of it.
dn_act:
    PUSH x30
    LDV rsi, dn_ax
    LDV t0, dn_st
    madd rsi, t0, r12, rsi
    mov rdi, r12
    bl mv_act
    LDV t0, dnl_any
    cbz t0, 9f
    LDV t0, dn_akey
    and t0, t0, #7
    cmp t0, #1
    b.ne 9f
    LA rsi, act_d
    add rsi, rsi, r12, lsl #10
    LA rdx, act_bs
    add rdx, rdx, r12, lsl #10
    LA rdi, dn_ds
    add rdi, rdi, r12, lsl #10
    LDV rcx, mv_nin
    lsr rcx, rcx, #5
1:  ldr q1, [rdx], #16
    ldp q2, q3, [rsi], #32
    sxtl v0.4s, v1.4h
    sxtl2 v1.4s, v1.8h
    scvtf v0.4s, v0.4s
    scvtf v1.4s, v1.4s
    fmul v0.4s, v0.4s, v2.4s
    fmul v1.4s, v1.4s, v3.4s
    stp q0, q1, [rdi], #32
    subs rcx, rcx, #8
    b.hi 1b
9:  POP x30
    ret

# After the kernel (mv_post): y[r] += the sum over the blocks of m + 16 d times what dn_act
# has written.  rbp = view, rsi = first row, rdx = end row, rcx = the pair, whose index is
# the token: a product here has one segment.
dn_offs:
    LA rax, mv_pairs
    sub rcx, rcx, rax
    LA r8, dn_ds
    add r8, r8, rcx, lsl #5
    LDV r9, mv_nin
    lsr r9, r9, #3                  // bytes of a row
    LDV rdi, dn_ob
    madd rdi, r9, rsi, rdi
    ldr r10, [rbp, #SEG_Y]
1:  movi v0.4s, #0
    movi v1.4s, #0
    mov rcx, r8
    mov rax, r9
2:  ldp q2, q3, [rcx], #32
    ldp q4, q5, [rdi], #32
    fmul v2.4s, v2.4s, v4.4s
    fmul v3.4s, v3.4s, v5.4s
    fadd v0.4s, v0.4s, v2.4s
    fadd v1.4s, v1.4s, v3.4s
    subs rax, rax, #32
    b.hi 2b
    fadd v0.4s, v0.4s, v1.4s
    faddp v0.4s, v0.4s, v0.4s
    faddp s0, v0.2s
    ldr s1, [r10, rsi, lsl #2]
    fadd s0, s0, s1
    str s0, [r10, rsi, lsl #2]
    add rsi, rsi, #1
    cmp rsi, rdx
    b.lo 1b
    ret

# One Q8_0 block: the four sums of its products to \sum, its scale to place \i of v7.
.macro Q8_ONE sum, i
    ldur q2, [r14, #2]
    ldur q3, [r14, #18]
    ldp q4, q5, [r8], #32
    movi \sum\().4s, #0
    sdot \sum\().4s, v2.16b, v4.16b
    sdot \sum\().4s, v3.16b, v5.16b
    ld1 {v7.h}[\i], [r14], t1
.endm
# The products of the four blocks whose sums are in v16 .. v19 to \acc.
.macro Q8_FOUR acc
    addp v16.4s, v16.4s, v17.4s
    addp v18.4s, v18.4s, v19.4s
    addp v16.4s, v16.4s, v18.4s
    scvtf v16.4s, v16.4s
    fcvtl v7.4s, v7.4h
    fmul v7.4s, v7.4s, v6.4s        // weight scale * activation scale (v6)
    fmul v16.4s, v16.4s, v7.4s
    fadd \acc\().4s, \acc\().4s, v16.4s
.endm
# Q8_0 rows as the file has them (a kernel as those of qdot.s): the sums of eight blocks,
# each times its two scales, to eight sums, which are added at the end.  Blocks that are
# missing to a multiple of eight count as 0.
dn_kq8:
    LDV r14, mv_rb
    mul r14, r14, r12
    ldr t0, [rbp, #SEG_W]
    add r14, r14, t0
    ldr r15, [rbp, #SEG_Y]
    LDV rbx, mv_nin
    lsr rbx, rbx, #5
    mov t1, #34
1:  ldr r8, [rbp, #SEG_Q]
    ldr r9, [rbp, #SEG_D]
    mov rcx, rbx
    movi v0.4s, #0
    movi v1.4s, #0
2:  cmp rcx, #8
    b.lo 3f
    Q8_ONE v16, 0
    Q8_ONE v17, 1
    Q8_ONE v18, 2
    Q8_ONE v19, 3
    ldr q6, [r9], #16
    Q8_FOUR v0
    Q8_ONE v16, 0
    Q8_ONE v17, 1
    Q8_ONE v18, 2
    Q8_ONE v19, 3
    ldr q6, [r9], #16
    Q8_FOUR v1
    sub rcx, rcx, #8
    b 2b
3:  cbz rcx, 6f                     // fewer: four, then what is left
    mov t2, #2
4:  movi v7.4s, #0
    movi v6.4s, #0                  // (behind the row lie the scales of an earlier product)
    .irp i, 0, 1, 2, 3
    movi v1\i\().4s, #0
    .endr
    .irp i, 0, 1, 2, 3
    cbz rcx, 5f
    Q8_ONE v1\i, \i
    ld1 {v6.s}[\i], [r9], #4
    sub rcx, rcx, #1
    .endr
5:  mov v16.16b, v10.16b
    mov v17.16b, v11.16b
    mov v18.16b, v12.16b
    mov v19.16b, v13.16b
    cmp t2, #2
    b.ne 51f
    Q8_FOUR v0
    mov t2, #1
    b 4b
51: Q8_FOUR v1
6:  fadd v0.4s, v0.4s, v1.4s
    faddp v0.4s, v0.4s, v0.4s
    faddp s0, v0.2s
    str s0, [r15, r12, lsl #2]
    add r12, r12, #1
    cmp r12, r13
    b.lo 1b
    ret

# The row job of floats: rows rsi .. rdx of the half rdi of the matrix dnl_t, of any type,
# with the activation of every token: the sum of eight places, of the upper and the lower
# four, of two pairs.  Four rows at a time are opened to f32, FJ_W bytes of each; rows that
# are missing to four are the last one again.
# The frame: 0 the end of the rows, 8 bytes of a row in the file, 16 of a part of it, 24
# bytes done of an opened row, 32 of the part, 40 bytes done of a row in the file; 64 the
# opened rows; behind them the sums, four a token.
.equ FJ_W, 4096
.equ FJ_S, 64+4*FJ_W
dn_fjob:
    SAVE
    sub sp, sp, #8, lsl #12
    sub sp, sp, #64
    LDV rbx, dnl_t
    cbz rdi, 1f
    LA rcx, tensors                 // the rows of the second half follow
    sub rax, rbx, rcx
    lsr rax, rax, #T_SHIFT
    LA rcx, t_split
    ldr rax, [rcx, rax, lsl #3]
    add rsi, rsi, rax
    add rdx, rdx, rax
1:  mov r12, rsi                    // r12 = row
    str rdx, [sp]
    ldr edi, [rbx, #T_TYPE]
    ldr rsi, [rbx, #T_DIMS]
    bl type_row_bytes
    str rax, [sp, #8]
    ldr edi, [rbx, #T_TYPE]
    mov rsi, #FJ_W/4
    bl type_row_bytes
    str rax, [sp, #16]
2:  stp xzr, xzr, [sp, #32]
    str xzr, [sp, #24]
3:  ldr rcx, [rbx, #T_DIMS]         // the next part of four rows
    ldr t0, [sp, #24]
    sub rcx, t0, rcx, lsl #2
    neg rcx, rcx
    mov t0, #FJ_W
    cmp rcx, t0
    csel rcx, t0, rcx, hi
    str rcx, [sp, #32]
    mov rbp, r12
    mov r13, #0
    add r14, sp, #64
4:  ldr edi, [rbx, #T_TYPE]
    ldr rsi, [rbx, #T_DATA]
    ldr t0, [sp, #8]
    madd rsi, t0, rbp, rsi
    ldr t0, [sp, #40]
    add rsi, rsi, t0
    mov rdx, r14
    ldr rcx, [sp, #32]
    lsr rcx, rcx, #2
    bl dequant
    add r14, r14, #FJ_W
    ldr t0, [sp]
    add t1, rbp, #1
    cmp t1, t0
    csel rbp, t1, rbp, lo
    add r13, r13, #1
    cmp r13, #4
    b.lo 4b
    mov r13, #0                     // r13 = token, r14 = its sums
    mov t0, #FJ_S
    add r14, sp, t0
5:  LDV rsi, dn_ax
    LDV t0, dn_st
    madd rsi, t0, r13, rsi
    ldr t0, [sp, #24]
    add rsi, rsi, t0
    cbnz t0, 6f
    .irp i, 0, 1, 2, 3, 4, 5, 6, 7
    movi v\i\().4s, #0
    .endr
    b 7f
6:  ldp q0, q1, [r14]
    ldp q2, q3, [r14, #32]
    ldp q4, q5, [r14, #64]
    ldp q6, q7, [r14, #96]
7:  ldr rcx, [sp, #32]
    add rdi, sp, #64
    add rdx, rdi, #FJ_W
    add r8, rdx, #FJ_W
    add r9, r8, #FJ_W
8:  ldp q16, q17, [rsi], #32
    ldp q18, q19, [rdi], #32
    ldp q20, q21, [rdx], #32
    ldp q22, q23, [r8], #32
    ldp q24, q25, [r9], #32
    fmul v18.4s, v18.4s, v16.4s
    fmul v19.4s, v19.4s, v17.4s
    fmul v20.4s, v20.4s, v16.4s
    fmul v21.4s, v21.4s, v17.4s
    fmul v22.4s, v22.4s, v16.4s
    fmul v23.4s, v23.4s, v17.4s
    fmul v24.4s, v24.4s, v16.4s
    fmul v25.4s, v25.4s, v17.4s
    fadd v0.4s, v0.4s, v18.4s
    fadd v1.4s, v1.4s, v19.4s
    fadd v2.4s, v2.4s, v20.4s
    fadd v3.4s, v3.4s, v21.4s
    fadd v4.4s, v4.4s, v22.4s
    fadd v5.4s, v5.4s, v23.4s
    fadd v6.4s, v6.4s, v24.4s
    fadd v7.4s, v7.4s, v25.4s
    subs rcx, rcx, #32
    b.hi 8b
    stp q0, q1, [r14]
    stp q2, q3, [r14, #32]
    stp q4, q5, [r14, #64]
    stp q6, q7, [r14, #96]
    ldp t0, t1, [sp, #24]
    add t0, t0, t1
    ldr t1, [rbx, #T_DIMS]
    cmp t0, t1, lsl #2
    b.lo 10f
    fadd v0.4s, v0.4s, v1.4s        // the last part: the results
    fadd v2.4s, v2.4s, v3.4s
    fadd v4.4s, v4.4s, v5.4s
    fadd v6.4s, v6.4s, v7.4s
    faddp v0.4s, v0.4s, v2.4s
    faddp v4.4s, v4.4s, v6.4s
    faddp v0.4s, v0.4s, v4.4s
    LDV rdi, fj_y
    LDV t0, fj_ys
    madd rdi, t0, r13, rdi
    add rdi, rdi, r12, lsl #2
    ldr rcx, [sp]
    sub rcx, rcx, r12               // rows there are
    cmp rcx, #4
    b.lo 9f
    str q0, [rdi]
    b 10f
9:  str s0, [rdi], #4
    ext v0.16b, v0.16b, v0.16b, #4
    subs rcx, rcx, #1
    b.ne 9b
10: add r14, r14, #128
    add r13, r13, #1
    LDV t0, dn_t
    cmp r13, t0
    b.lo 5b
    ldp t0, t1, [sp, #24]
    add t0, t0, t1
    ldr t1, [sp, #40]
    ldr t2, [sp, #16]
    add t1, t1, t2
    str t0, [sp, #24]
    str t1, [sp, #40]
    ldr t1, [rbx, #T_DIMS]
    cmp t0, t1, lsl #2
    b.lo 3b
    add r12, r12, #4
    ldr t0, [sp]
    cmp r12, t0
    b.lo 2b
    add sp, sp, #64
    add sp, sp, #8, lsl #12
    RESTORE
    ret
