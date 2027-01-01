# AArch64.  Written by tools/a64/port.py from src/zzdense.s: a change belongs there, or
# in tools/a64/hand/ (docs/arm64.md).  The registers have the names of a64/defs.inc.
#
# The second forward pass: dense decoders of the llama kind (dense.inc names them), with
# the numbers of the model read from the file and not constants of the source.
#
# hp_check (zhparam.s), the first thing model_init does, comes here.  A file whose
# general.architecture is none of dn_archs goes on to the pass of model.s; one of dn_archs
# never returns there: its command runs in this file.  Those are `fwd`, with the output and
# the form of the dump file it has in main.s, `gen`, `embed` and `serve` (of embeddings), and
# the options -t, -b and -l; those about the weights and about drafts change nothing here.
#
# The norms, the exponential, the angles and the threads are those of the other files, the
# products and the place of the weights are in zzdnmul.s; what is here is the order of the
# pass, the rotation, the attention and the reading of the numbers.  The caches hold half
# floats.  The AArch64 port is made from this file (tools/a64/port.py)
# and writes the same bits (T-DENSE), but where a block of an activation
# for a Q8_0 matrix has nothing above about 4e-37, or an infinity: see a64/qdot.s.
#
# Code and constants lie in zcode, the section behind .text that zhparam.s began, so
# nothing that was measured moves (zzhook.s, which sorts behind this file, has a routine of
# every pass); the variables lie in zvars.
.include "defs.inc"

.equ DN_GRPS, 4
.equ DN_GRP, 1 << DN_GRPS           // tokens whose heads are computed together (dn_ajob)

.section zvars,"aw",@nobits
.balign 16
dn_v:
    .skip V_N*8                     // the numbers of the metadata
dn_dim:
    .skip DM_N*8                    // the extents that follow from them
dn_gt:
    .skip G_N*8                     // the tensors of the model
dn_lt:
    .skip DN_MAXB << L_SHIFT        // and of the blocks
dn_used:
    .skip MAX_TENSORS               // 1: the tensor has a place
dn_arch:
    .skip 8                         // the entry of dn_archs
dn_alen:
    .skip 8                         // the length of its name
dn_fl:
    .skip 8                         // its flags, and DB_EXPERTS
dn_isc:
    .skip 8                         // f32: 1 / the scale of the logits
dn_ku:
    .skip 8                         // experts of a token
dn_nused:
    .skip 8
dn_nbuf:
    .skip 64                        // a name of a tensor
dn_inv:
    .skip 8                         // f64: what a position turns every pair by
dn_kq:
    .skip 8                         // f32: 1 / sqrt(width of a head)
dn_ctx:
    .skip 8                         // cells of the caches
dn_past:
    .skip 8                         // tokens in them
dn_t:
    .skip 8                         // tokens of the batch
dn_ids:
    .skip 8
dn_il:
    .skip 8                         // the block, for the dump
dn_fd:
    .skip 8                         // the dump file, or -1
dn_st:
    .skip 8                         // bytes from a token to the next in what follows:
dn_h:
    .skip 8                         // the stream
dn_x:
    .skip 8                         // its norm, then what a half adds to it
dn_q:
    .skip 8
dn_k:
    .skip 8
dn_val:
    .skip 8
dn_o:
    .skip 8                         // what the heads have read
dn_g:
    .skip 8                         // the gate,
dn_u:
    .skip 8                         // and what it is multiplied with
dn_cs:
    .skip 8                         // cos and sin of a position
dn_lg:
    .skip 8                         // the logits, a vocabulary a token
dn_sc:
    .skip 8                         // scores, DN_GRP contexts a thread,
dn_scst:
    .skip 8                         // so many bytes apart
dn_lcur:
    .skip 8                         // the block in work
dn_nw:
    .skip 8                         // the weights of the norm in work
em_eos:
    .skip 8                         // embeddings: the token that ends every text, -1 = none
em_ids:
    .skip 8                         // the tokens of a text
em_on:
    .skip 8                         // 1: the pass computes no logits (an embedding; gen, whose dn_last does)
em_most:
    .skip 8                         // the server: tokens a text may have
em_req:
    .skip 8                         // its request,
em_text:
    .skip 8                         // a text of it,
em_lfd:
    .skip 8                         // and the socket it listens on
em_dim:
    .skip 8                         // values of a vector: the width of the model, or fewer
em_had:
    .skip 8                         // the tokens whose keys and values the caches hold (0: nobody
em_nhad:
    .skip 8                         // asks, the command), and how many
em_kept:
    .skip 8                         // tokens of the request that were not read again
dn_opts:
    .skip 8                         // the options of the line, a bit each (main.s), from cmd_nums
gn_nend:
    .skip 8                         // gen: how many tokens end a text,
gn_end:
    .skip DN_NEND*4                 // and which (u32)
    .skip 18*4096-(.-dn_v)          // whole pages, so that the variables of the program end
# where they did within one (zzio.s says why)

.section zcode,"ax",@progbits
.equ DN_HYBRID, 1                   // with zzdnlin.s
.include "dense.inc"
.globl dn_fd                        // zzchat.s
.globl dn_blame, dn_blame2, dn_aout, dn_qkv, dn_q, dn_k, dn_val, dn_o, dn_u, dn_x // zzdnlin.s
.globl dn_params                    // zzchat.s
.globl dn_check, dn_batch, dn_open, dn_opts
.globl dn_gt, dn_st, dn_t, dn_lcur  // zzdnmul.s
.globl dn_x, dn_g, dn_u, dn_o, dn_fl, dn_ku, dn_softmax, dn_out, dd_ffn // zzdnmoe.s
.globl dn_v, dn_lt, dn_dim, dn_ctx, dn_past, dn_lg, dn_arch, dn_last, dn_init, dn_whole // zzchat.s
.globl dn_first, dn_tokid, dn_adds_bos, dn_ends, gn_end, gn_nend, em_on, em_name, em_j1, em_j2, em_je1, em_je2, dm_kbos, dm_keos

# \reg = the vector of token r12 in \base.

# From hp_check (zhparam.s): rbp = the arguments ([rbp+8] the command).  Returns when the
# architecture is none of dn_archs; else runs the command and ends the program.
# Keeps rbx, rbp, r12 .. r15.
.balign 4
dn_check:
    PUSH x30
    LA rsi, dm_arch
    bl find_kv
    cbz rax, 9f
    ldr t0w, [rax, #K_TYPE]
    cmp t0w, #8
    b.ne 9f
    ldr rsi, [rax, #K_VAL]
    ldr rdx, [rsi]                  // rsi, rdx = the name in the file
    add rsi, rsi, #8
    LA rdi, dn_archs
1:  ldrb t0w, [rdi]
    cbz t0w, 9f
    mov ecx, #0
2:  ldrb t0w, [rdi, rcx]
    cbz t0w, 3f
    cmp rcx, rdx
    b.eq 4f
    ldrb t0w, [rsi, rcx]
    bfi rax, t0, #0, #8
    uxtb t0w, eax
    ldrb t1w, [rdi, rcx]
    cmp t0w, t1w
    b.ne 4f
    add rcx, rcx, #1
    b 2b
3:  cmp rcx, rdx
    b.eq 5f
4:  add rdi, rdi, #DN_ASIZE
    b 1b
5:  bl few_none                     // (zzfew.s) -e and -E are for the other pass
    adrp t0, dn_arch
    str rdi, [t0, :lo12:dn_arch]
    adrp t0, dn_alen
    str rdx, [t0, :lo12:dn_alen]
    ldr eax, [rdi, #DN_NAME]
    adrp t0, dn_fl
    str rax, [t0, :lo12:dn_fl]
    LA rsi, dm_fwd
    ldr rdi, [rbp, #8]
    bl str_eq
    b.eq dn_fwd
    LA rsi, dm_gen
    ldr rdi, [rbp, #8]
    bl str_eq
    b.eq dn_gen
    LA rsi, em_word
    ldr rdi, [rbp, #8]
    bl str_eq
    b.eq dn_embed
    LA rsi, em_word2
    ldr rdi, [rbp, #8]
    bl str_eq
    b.eq em_serve
    LA rsi, dn_word3
    ldr rdi, [rbp, #8]
    bl str_eq
    b.eq dn_decide
    adrp t0, dn_arch
    ldr rsi, [t0, :lo12:dn_arch]
    adrp t0, dn_alen
    ldr rdx, [t0, :lo12:dn_alen]
    LA rdi, em_cmd
    b .Ldn_stop_in
9:  POP x30
    ret

dn_decide:
    LA t1, lora_count
    ldr t0, [t1]
    cbnz t0, 199f                   // (zzchat.s)
    POP x30
    b dnc_decide
199:
    LA rsi, de_lora
    POP x30
    b die

# End the program: "inferasm: ", rdx bytes at rsi, the message rdi.
dn_stop:
    PUSH x30
.Ldn_stop_in:
    PUSH rdi
    PUSH rsi
    PUSH rdx
    LA rsi, dm_pre
    mov edx, #10
    bl 1f
    POP rdx
    POP rsi
    bl 1f
    POP rsi
    POP x30
    b die
1:  mov eax, #SYS_write
    mov edi, #2
    SYSCALL SYS_write
    ret
# The same for a name of dense.inc at rsi that ends with a 0.
dn_stopz:
    mov edx, #0
1:  ldrb t0w, [rsi, rdx]
    cbz t0w, dn_stop
    add rdx, rdx, #1
    b 1b

# Read the metadata into dn_v and check them.  Clobbers every register but rsp.
dn_params:
    LA rbx, kvs
    LA t0, n_kvs
    ldr r12, [t0]
1:  cbz r12, 20f
    ldr rsi, [rbx]                  // "<architecture>."
    ldr rdx, [rbx, #K_KLEN]
    adrp t0, dn_alen
    ldr rcx, [t0, :lo12:dn_alen]
    cmp rdx, rcx
    b.ls 30f
    ldrb t0w, [rsi, rcx]
    cmp t0w, #'.'
    b.ne 30f
    adrp t0, dn_arch
    ldr rdi, [t0, :lo12:dn_arch]
2:  subs rcx, rcx, #1
    b.mi 3f
    ldrb eax, [rsi, rcx]
    ldrb t0w, [rdi, rcx]
    cmp eax, t0w
    b.ne 30f
    b 2b
3:  adrp t0, dn_alen
    ldr rcx, [t0, :lo12:dn_alen]
    add rsi, rsi, rcx               // rsi, rdx = the rest of the key
    add rsi, rsi, #1
    sub rdx, rdx, rcx
    sub rdx, rdx, #1
    LA rdi, dn_keys
    mov r9d, #0
4:  ldrb t0w, [rdi]
    cbz t0w, 40f
    cmp rdx, #(DN_KSIZE-5)          // (longer than any name of the table)
    b.hi 18f
    add t1, rdi, rdx
    ldrb t0w, [t1, #4]
    cbnz t0w, 6f
    mov ecx, #0
5:  cmp rcx, rdx
    b.eq 7f
    ldrb eax, [rsi, rcx]
    cbz eax, 6f
    add t1, rdi, rcx
    ldrb t0w, [t1, #4]
    cmp eax, t0w
    b.ne 6f
    add rcx, rcx, #1
    b 5b
6:  add rdi, rdi, #DN_KSIZE
    b 4b
40: eor r9d, r9d, #1                // then the keys of zzdnlin.s
    cmp r9d, #0
    b.eq 18f
    adrp t0, dn_arch
    ldr rdi, [t0, :lo12:dn_arch]
    ldr t0w, [rdi, #DN_NAME]
    tbz t0w, #11, 18f
    LA rdi, dl_keys
    b 4b
30: cmp rdx, #DM_ARCHLEN            // another key.  The architecture, of every file: this one
    b.ne 34f
    LA rdi, dm_arch
    mov ecx, #0
35: ldrb eax, [rsi, rcx]
    ldrb t0w, [rdi, rcx]
    cmp eax, t0w
    b.ne 34f
    add rcx, rcx, #1
    cmp rcx, rdx
    b.lo 35b
    ldr t0w, [rbx, #K_TYPE]
    cmp t0w, #8
    b.ne 17f
    ldr rsi, [rbx, #K_VAL]
    ldr rcx, [rsi]
    adrp t1, dn_alen
    ldr t0, [t1, :lo12:dn_alen]
    cmp rcx, t0
    b.ne 17f
    adrp t0, dn_arch
    ldr rdi, [t0, :lo12:dn_arch]
36: add t0, rsi, rcx
    ldrb eax, [t0, #(8-1)]
    add t1, rdi, rcx
    ldrb t0w, [t1, #-1]
    cmp eax, t0w
    b.ne 17f
    subs rcx, rcx, #1
    b.ne 36b
    b 19f
34: LA rdi, dn_fams                 // of a family that may be there?
31: ldrb t0w, [rdi]
    cbz t0w, 18f
    mov ecx, #0
32: ldrb eax, [rdi, rcx]
    cbz eax, 19f
    cmp rcx, rdx
    b.hs 33f
    ldrb t0w, [rsi, rcx]
    cmp eax, t0w
    b.ne 33f
    add rcx, rcx, #1
    b 32b
33: add rdi, rdi, #DN_FSIZE
    b 31b
7:  ldrb eax, [rdi, #3]             // not with these flags: on to the next of the name
    cbz eax, 71f
    LA t2, dn_fl
    lsr t0, rax, #6
    add t1, t2, t0, lsl #3
    ldr t3, [t1]
    lsr t4, t3, rax
    tbz t4, #0, 6b
71: ldr ecx, [rbx, #K_TYPE]
    ldr rsi, [rbx, #K_VAL]
    ldrb r8d, [rdi, #1]             // the place in dn_v
    ldrb eax, [rdi]
    cmp eax, #DK_F32
    b.eq 10f
    cmp eax, #DK_NONE
    b.eq 11f
    cmp eax, #DK_ANY
    b.eq 19f
    cmp eax, #DK_ARR
    b.eq 13f
    cmp eax, #DK_YARN
    b.eq 14f
    cmp eax, #DK_F32Z
    b.eq 15f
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
    cmp eax, #DK_OPT
    b.eq 92f
    cmp eax, #DK_ZERO
    b.ne 12f
    cbnz rdx, 17f
    b 19f
13: mov rdx, rsi                    // an array
    cmp ecx, #9
    b.eq 12f
    b 17f
92: cbz rdx, 19f
    b 12f
15: cmp ecx, #6                     // the same, or 0
    b.ne 17f
    ldr t0w, [rsi]
    tst t0w, #0x7fffffff
    b.eq 19f
10: cmp ecx, #6                     // a finite number above 0
    b.ne 17f
    ldr edx, [rsi]
    sub eax, edx, #1
    mov t0w, #-2155872257
    cmp eax, t0w
    b.hs 17f
12:
                                    // (0 is "not in the file")
    cbz rdx, 17f
    LA rax, dn_v
    ldr t0, [rax, r8, lsl #3]       // a key that is there twice
    cbnz t0, 17f
    str rdx, [rax, r8, lsl #3]
    b 19f
14: cmp ecx, #8                     // "yarn", or as below
    b.ne 17f
    ldr t0, [rsi]
    cmp t0, #4
    b.ne 17f
    mov edx, #1
    ldr eax, [rsi, #8]
    LA t1, dm_yarn
    ldr t0w, [t1]
    cmp eax, t0w
    b.eq 12b
11: cmp ecx, #8
    b.ne 17f
    ldr t0, [rsi]
    cmp t0, #4
    b.ne 17f
    ldr eax, [rsi, #8]
    LA t1, dm_none
    ldr t0w, [t1]
    cmp eax, t0w
    b.eq 19f
17: LA rdi, de_val
    b 16f
18: LA rdi, de_key
16: ldr rsi, [rbx]
    ldr rdx, [rbx, #K_KLEN]
    b dn_stop
19: add rbx, rbx, #(1 << K_SHIFT)
    sub r12, r12, #1
    b 1b

20: LA rbx, dn_v
    LA rsi, dn_keys                 // what has to be there
21: ldrb t0w, [rsi]
    cbz t0w, 22f
    ldrb eax, [rsi, #1]
    ldrb ecx, [rsi, #3]
    ldrb t0w, [rsi, #2]
    cmp t0w, #0
    add rsi, rsi, #DN_KSIZE
    b.eq 21b
    cbz ecx, 211f
    LA t2, dn_fl
    lsr t0, rcx, #6
    add t1, t2, t0, lsl #3
    ldr t3, [t1]
    lsr t4, t3, rcx
    tbz t4, #0, 21b
211:
    ldr t0, [rbx, rax, lsl #3]
    cbnz t0, 21b
    sub rsi, rsi, #(DN_KSIZE-4)
    LA rdi, de_val
    b dn_stopz
22: ldr t0, [rbx]
    cmp t0, #DN_MAXB
    // WANT V_NB, a
    mov ecx, #V_NB
    b.hi dn_blame
    ldr rax, [rbx, #(V_D*8)]
    cmp rax, #32768
    // WANT V_D, a
    mov ecx, #V_D
    b.hi dn_blame
    tst eax, #7
    // WANT V_D, nz
    mov ecx, #V_D
    b.ne dn_blame
    adrp t0, dn_arch
    ldr rax, [t0, :lo12:dn_arch]
    ldr r11d, [rax, #DN_NAME]
    and r11d, r11d, #DN_LIN         // r11d = DN_LIN or 0
    ldr rax, [rbx, #(V_FF*8)]
    cmp rax, #32768
    // WANT V_FF, a
    mov ecx, #V_FF
    b.hi dn_blame
    tst eax, #7
    // WANT V_FF, nz
    mov ecx, #V_FF
    b.ne dn_blame
    ldr r8, [rbx, #(V_H*8)]
    cmp r8, #DN_MAXH
    // WANT V_H, a
    mov ecx, #V_H
    b.hi dn_blame
    ldr r9, [rbx, #(V_KV*8)]        // not there: as many as heads
    cmp r9, #0
    csel r9, r8, r9, eq
    str r9, [rbx, #(V_KV*8)]
    mov rax, r8
    mov edx, #0
    udiv t0, rax, r9
    msub rdx, t0, r9, rax
    cmp rdx, #0
    // WANT V_KV, nz
    mov ecx, #V_KV
    b.ne dn_blame
    ldr r10, [rbx, #(V_KL*8)]       // not there: the stream shared among the heads
    cbnz r10, 23f
    ldr rax, [rbx, #(V_D*8)]
    mov edx, #0
    udiv t0, rax, r8
    msub rdx, t0, r8, rax
    mov rax, t0
    cmp rdx, #0
    // WANT V_H, nz
    mov ecx, #V_H
    b.ne dn_blame
    mov r10, rax
23: str r10, [rbx, #(V_KL*8)]
    cmp r10, #DN_MAXHW
    // WANT V_KL, a
    mov ecx, #V_KL
    b.hi dn_blame
    cmp r10, #0
    // WANT V_KL, z
    mov ecx, #V_KL
    b.eq dn_blame
    tst r10d, #15
    // WANT V_KL, nz
    mov ecx, #V_KL
    b.ne dn_blame
    ldr rax, [rbx, #(V_VL*8)]       // not there: the stream shared among the heads, too
    cbnz rax, 24f
    ldr rax, [rbx, #(V_D*8)]
    mov edx, #0
    udiv t0, rax, r8
    msub rdx, t0, r8, rax
    mov rax, t0
24: cmp rax, r10
    // WANT V_VL, ne
    mov ecx, #V_VL
    b.ne dn_blame
    ldr rax, [rbx, #(V_ROT*8)]
    cbz rax, 25f
                                    // (dl_params looks at it)
    cbnz r11d, 25f
    cmp rax, r10
    // WANT V_ROT, ne
    mov ecx, #V_ROT
    b.ne dn_blame
25: mov rax, r8
    mul rax, rax, r10
    cmp rax, #32768
    // WANT V_H, a
    mov ecx, #V_H
    b.hi dn_blame
    ldr t0, [rbx, #(V_BASE*8)]
    cbnz t0, 26f
    adrp t0, dc_base
    ldr ecx, [t0, :lo12:dc_base]
    str rcx, [rbx, #(V_BASE*8)]
26: ldr t0w, [rbx, #(V_BASE*8)]
    mov t1w, #DN_MINBASE
    cmp t0w, t1w
    // WANT V_BASE, b
    mov ecx, #V_BASE
    b.lo dn_blame
    ldr t0, [rbx, #(V_YARN*8)]
    cbnz t0, 28f
    mov ecx, #V_YF                  // without YaRN none of its keys: another scaling, or
27: ldr t0, [rbx, rcx, lsl #3]      // numbers that say nothing
    cbnz t0, dn_blame
    add ecx, ecx, #1
    cmp ecx, #V_TS
    b.ls 27b
    b 281f
28: ldr t0w, [rbx, #(V_YF*8)]
    mov t1w, #DN_MINBASE
    cmp t0w, t1w
    // WANT V_YF, b
    mov ecx, #V_YF
    b.lo dn_blame
    ldr t0, [rbx, #(V_YO*8)]
    cmp t0, #0
    // WANT V_YO, e
    mov ecx, #V_YO
    b.eq dn_blame
    ldr t0w, [rbx, #(V_BASE*8)]     // (all pairs turn alike: none is slower)
    mov t1w, #DN_MINBASE
    cmp t0w, t1w
    // WANT V_BASE, e
    mov ecx, #V_BASE
    b.eq dn_blame
    ldr t0, [rbx, #(V_YB*8)]
    cbnz t0, 282f
    mov t0, #DN_YB
    str t0, [rbx, #(V_YB*8)]
282:
    ldr t0, [rbx, #(V_YS*8)]
    cbnz t0, 281f
    mov t0, #DN_YS
    str t0, [rbx, #(V_YS*8)]
281:
    LA rdi, dn_dim
    mov t0, #1
    str t0, [rdi]
    str rax, [rdi, #(DM_Q*8)]
    mul r9, r9, r10
    str r9, [rdi, #(DM_K*8)]
    str r10, [rdi, #(DM_H*8)]
    lsr r10, r10, #1
    str r10, [rdi, #(DM_R*8)]
    ldr rax, [rbx, #(V_D*8)]
    str rax, [rdi, #(DM_D*8)]
    ldr rax, [rbx, #(V_FF*8)]
    str rax, [rdi, #(DM_F*8)]
    cbnz r11d, dl_params
    ldr rcx, [rbx, #(V_E*8)]        // experts
    cbz rcx, 29f
    str rcx, [rdi, #(DM_E*8)]
    cmp rcx, #DN_MAXE
    // WANT V_E, a
    mov ecx, #V_E
    b.hi dn_blame
    ldr r8, [rbx, #(V_EU*8)]
    sub rcx, r8, #1
    cmp rcx, #DN_MAXU
    // WANT V_EU, ae
    mov ecx, #V_EU
    b.hs dn_blame
    ldr t0, [rbx, #(V_E*8)]
    cmp r8, t0
    // WANT V_EU, a
    mov ecx, #V_EU
    b.hi dn_blame
    adrp t0, dn_ku
    str r8, [t0, :lo12:dn_ku]
    ldr rcx, [rbx, #(V_XF*8)]       // their width: that of the feed-forward part without a
    cmp rcx, #0                     // key, as for the shared one
    csel rcx, rax, rcx, eq
    str rcx, [rbx, #(V_XF*8)]
    str rcx, [rdi, #(DM_X*8)]
    mov rdx, rcx
    cmp rdx, #32768
    // WANT V_XF, a
    mov ecx, #V_XF
    b.hi dn_blame
    tst edx, #7
    // WANT V_XF, nz
    mov ecx, #V_XF
    b.ne dn_blame
    add rdx, rdx, #4096             // slots for the activations of all of them (zzdnmul.s)
    add rdx, rdx, #4095
    lsr rdx, rdx, #13
    mul rdx, rdx, r8
    cmp rdx, #DN_MAXU
    // WANT V_EU, a
    mov ecx, #V_EU
    b.hi dn_blame
    ldr rdx, [rbx, #(V_SF*8)]
    cmp rdx, #0
    csel rdx, rax, rdx, eq
    str rdx, [rbx, #(V_SF*8)]
    str rdx, [rdi, #(DM_XS*8)]
    cmp rdx, #32768
    // WANT V_SF, a
    mov ecx, #V_SF
    b.hi dn_blame
    tst edx, #7
    // WANT V_SF, nz
    mov ecx, #V_SF
    b.ne dn_blame
    adrp t1, dn_fl
    ldr t0, [t1, :lo12:dn_fl]
    orr t0, t0, #(1 << DB_EXPERTS)
    adrp t2, dn_fl
    str t0, [t2, :lo12:dn_fl]
29: ret
# ecx = a place of dn_v: stop, naming its key.  Does not return.
dn_blame:
    LA rsi, dn_keys
dn_blame2:
                                    // the same, rsi = the table with the key; neither returns
1:  ldrb t0w, [rsi]
    cmp t0w, #DK_OPT
    b.ls 4f
    ldrb t0w, [rsi]                 // (the kinds between have no place)
    cmp t0w, #DK_ARR
    b.lo 2f
4:  ldrb t0w, [rsi, #1]
    uxtb t1w, ecx
    cmp t0w, t1w
    b.eq 3f
2:  add rsi, rsi, #DN_KSIZE
    b 1b
3:  add rsi, rsi, #4
    LA rdi, de_val
    b dn_stopz

# Find the tensors of a table and check their extents.  rbx = the table, r15 = the places
# they go to, r14 = the end of what stands before their names in dn_nbuf.
# Clobbers every register but rbx, rsp and r12 .. r15.
dn_find:
    PUSH x30
    PUSH rbx
    PUSH r12
1:  ldrb t0w, [rbx, #DN_THEAD]
    cbz t0w, 9f
    add rsi, rbx, #DN_THEAD         // the name
    mov rdi, r14
2:  ldrb t0w, [rsi]
    bfi rax, t0, #0, #8
    strb eax, [rdi]
    add rsi, rsi, #1
    add rdi, rdi, #1
    uxtb t0w, eax
    cbnz t0w, 2b
    ldrb ecx, [rbx, #5]             // the flag a model with it has,
    cbz ecx, 21f
    LA t2, dn_fl
    lsr t0, rcx, #6
    add t1, t2, t0, lsl #3
    ldr t3, [t1]
    lsr t4, t3, rcx
    tbz t4, #0, 8f
21: ldrb ecx, [rbx, #6]             // and the one it has not
    cbz ecx, 3f
    LA t2, dn_fl
    lsr t0, rcx, #6
    add t1, t2, t0, lsl #3
    ldr t3, [t1]
    lsr t4, t3, rcx
    tbnz t4, #0, 8f
3:  LA rsi, dn_nbuf
    bl find_tensor
    cbnz rax, 4f
    ldrb t0w, [rbx, #1]
    cbz t0w, 8f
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
    adrp t1, dn_nused
    ldr t0, [t1, :lo12:dn_nused]
    add t0, t0, #1
    adrp t2, dn_nused
    str t0, [t2, :lo12:dn_nused]
    LA rcx, dn_dim
    ldrb eax, [rbx, #2]
    ldr rax, [rcx, rax, lsl #3]
    ldr t0, [r12, #T_DIMS]
    cmp rax, t0
    b.ne 7f
    ldrb eax, [rbx, #3]
    ldr rax, [rcx, rax, lsl #3]
    ldr t0, [r12, #(T_DIMS+8)]
    cmp rax, t0
    b.ne 7f
    ldrb eax, [rbx, #4]
    ldr rax, [rcx, rax, lsl #3]
    ldr t0, [r12, #(T_DIMS+16)]
    cmp rax, t0
    b.ne 7f
    ldr t0, [r12, #(T_DIMS+24)]
    cmp t0, #1
    b.ne 7f
    ldrb t0w, [rbx, #3]
    cbnz t0w, 5f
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
9:  POP r12
    POP rbx
    POP x30
    ret

# Read the model and make room for dn_ctx tokens, TMAX a batch.  Clobbers every register
# but rsp.
dn_init:
    PUSH x30
    adrp t1, dn_v+V_NB*8            // (a server has read the numbers already)
    ldr t0, [t1, :lo12:dn_v+V_NB*8]
    cbnz t0, 1f
    bl dn_params
1:  LA rsi, dm_split                // a split model: are all its tensors here?
    bl find_kv
    cbz rax, 101f
    ldr t0w, [rax, #K_TYPE]         // (a u16, as gguf-split writes it)
    cmp t0w, #2
    b.ne 102f
    ldr rax, [rax, #K_VAL]
    ldrh t0w, [rax]
    cmp t0w, #1
    b.ls 101f
    LA rsi, dm_total
    bl find_kv
    cbz rax, 102f
    ldr ecx, [rax, #K_TYPE]         // (an i32; a u32 will do)
    sub ecx, ecx, #4
    cmp ecx, #1
    b.hi 102f
    ldr rax, [rax, #K_VAL]
    ldr eax, [rax]
    LA t1, n_tensors
    ldr t0, [t1]
    cmp rax, t0
    b.eq 101f
102:
    LA rsi, dm_split
    LA rdi, de_split
    POP x30
    b dn_stopz
101:
    LA rsi, dn_gtens+DN_THEAD       // the vocabulary is as large as the lookup table
    bl find_tensor
    cbz rax, 1f
    ldr rax, [rax, #(T_DIMS+8)]
    cmp rax, #1048576
    mov ecx, #V_VOC
    b.ls 199f
    POP x30
    b dn_blame
199:
    adrp t0, dn_dim+DM_V*8
    str rax, [t0, :lo12:dn_dim+DM_V*8]
    adrp t0, dn_v+V_VOC*8
    ldr rcx, [t0, :lo12:dn_v+V_VOC*8]
    cbz rcx, 1f
    cmp rax, rcx
    mov ecx, #V_VOC
    b.eq 199f
    POP x30
    b dn_blame
199:
1:  LA rbx, dn_gtens
    LA r15, dn_gt
    LA r14, dn_nbuf
    bl dn_find
    adrp t1, dn_gt+G_OUT*8
    ldr t0, [t1, :lo12:dn_gt+G_OUT*8]
    cbnz t0, 2f
    adrp t0, dn_gt+G_EMBD*8
    ldr rax, [t0, :lo12:dn_gt+G_EMBD*8]
    adrp t0, dn_gt+G_OUT*8
    str rax, [t0, :lo12:dn_gt+G_OUT*8]
2:  mov r13d, #0                    // the blocks
3:  LA t0, dm_blk
    ldr eax, [t0]
    LA r14, dn_nbuf
    str eax, [r14]
    add r14, r14, #4
    mov eax, r13d                   // below 256: up to three digits
    mov ecx, #100
    mov r8d, #0
4:  mov edx, #0
    udiv t0w, eax, ecx
    msub edx, t0w, ecx, eax
    mov eax, t0w
    orr r8d, r8d, eax
    cmp r8d, #0
    b.ne 5f
    cmp ecx, #1
    b.ne 6f
5:  add eax, eax, #'0'
    strb eax, [r14]
    add r14, r14, #1
6:  mov r9d, edx
    mov eax, ecx
    mov edx, #0
    mov ecx, #10
    udiv t0w, eax, ecx
    msub edx, t0w, ecx, eax
    mov eax, t0w
    mov ecx, eax
    mov eax, r9d
    cbnz ecx, 4b
    mov t0w, #'.'
    strb t0w, [r14]
    add r14, r14, #1
    mov r15, r13
    lsl r15, r15, #L_SHIFT
    LA rax, dn_lt
    add r15, r15, rax
    LA rbx, dn_ltens
    adrp t0, dn_arch
    ldr rax, [t0, :lo12:dn_arch]
    ldr t0w, [rax, #DN_NAME]
    tbz t0w, #11, 31f
    bl dl_table                     // (zzdnlin.s: two kinds of blocks)
31: bl dn_find
    bl dl_conv
    mov rdi, r13                    // its caches, f16, or the states of a linear block
    bl dl_room
    mov rbx, rdi
    bl alloc
    str rax, [r15, #(L_CK*8)]
    mov rdi, rbx
    bl alloc
    str rax, [r15, #(L_CV*8)]
    add r13, r13, #1
    adrp t1, dn_v+V_NB*8
    ldr t0, [t1, :lo12:dn_v+V_NB*8]
    cmp r13, t0
    b.lo 3b
    adrp t0, dn_nused               // every tensor of the file has a place
    ldr rax, [t0, :lo12:dn_nused]
    LA t1, n_tensors
    ldr t0, [t1]
    cmp rax, t0
    b.eq 8f
    LA rcx, dn_used
    LA rbx, tensors
7:  ldrb t0w, [rcx]
    cmp t0w, #0
    add rcx, rcx, #1
    add rbx, rbx, #((1<<T_SHIFT))
    b.ne 7b
    ldr rsi, [rbx, #(-(1<<T_SHIFT)+T_NAME)]
    ldr rdx, [rbx, #(-(1<<T_SHIFT)+T_NLEN)]
    LA rdi, de_extra
    b .Ldn_stop_in

8:  bl dnl_weights                  // where they lie and in which form (zzdnmul.s)
    adrp t0, dn_v+V_D*8             // the vectors of a batch
    ldr rax, [t0, :lo12:dn_v+V_D*8]
    adrp t0, dn_v+V_FF*8
    ldr rcx, [t0, :lo12:dn_v+V_FF*8]
    cmp rax, rcx
    csel rax, rcx, rax, lo
    adrp t0, dn_dim+DM_Q*8
    ldr rcx, [t0, :lo12:dn_dim+DM_Q*8]
    cmp rax, rcx
    csel rax, rcx, rax, lo
    adrp t0, dn_dim+DM_X*8
    ldr rcx, [t0, :lo12:dn_dim+DM_X*8]
    cmp rax, rcx
    csel rax, rcx, rax, lo
    adrp t0, dn_dim+DM_XS*8
    ldr rcx, [t0, :lo12:dn_dim+DM_XS*8]
    cmp rax, rcx
    csel rax, rcx, rax, lo
    bl dl_widest
    add rax, rax, #255              // (zeros behind a vector, for the rows with such: zzdnmul.s)
    and rax, rax, #0xffffffffffffff00
    lsl rax, rax, #2
    add rax, rax, #64
    adrp t0, dn_st
    str rax, [t0, :lo12:dn_st]
    lsl r12, rax, #7
    LA rbx, dn_h
9:  mov rdi, r12
    LA rax, dn_g                    // of the gate and its partner one for every expert that
    cmp rbx, rax                    // a token uses
    b.eq 91f
    LA rax, dn_u
    cmp rbx, rax
    b.ne 92f
91: adrp t0, dn_ku
    ldr rax, [t0, :lo12:dn_ku]
    cbz rax, 92f
    mul rdi, rdi, rax
92: bl alloc
    str rax, [rbx]
    add rbx, rbx, #8
    LA rax, dn_lg
    cmp rbx, rax
    b.lo 9b
    adrp t0, dn_dim+DM_V*8
    ldr rdi, [t0, :lo12:dn_dim+DM_V*8]
    lsl rdi, rdi, #9
    bl alloc
    adrp t0, dn_lg
    str rax, [t0, :lo12:dn_lg]
    adrp t0, dn_ctx
    ldr rax, [t0, :lo12:dn_ctx]
    lsl rax, rax, #2
    add rax, rax, #(64+63)
    and rax, rax, #0xffffffffffffffc0
    adrp t0, dn_scst
    str rax, [t0, :lo12:dn_scst]
    LA t0, pool_n
    ldr rdi, [t0]
    mul rdi, rdi, rax
    lsl rdi, rdi, #DN_GRPS
    bl alloc
    adrp t0, dn_sc
    str rax, [t0, :lo12:dn_sc]

    adrp t0, dn_dim+DM_R*8          // what a position turns pair i by: base^(-i / pairs)
    ldr rdi, [t0, :lo12:dn_dim+DM_R*8]
    lsl rdi, rdi, #3
    bl alloc
    adrp t0, dn_inv
    str rax, [t0, :lo12:dn_inv]
    adrp t0, dn_v+V_BASE*8
    ldr s31, [t0, :lo12:dn_v+V_BASE*8]
    fcvt d0, s31
    bl dn_log
    mov v6.16b, v0.16b
    adrp t1, dn_dim+DM_R*8
    ldr t0, [t1, :lo12:dn_dim+DM_R*8]
    scvtf d7, t0
    mov r12d, #0
10: scvtf d0, r12
    fmul d0, d0, d6
    fdiv d0, d0, d7
    bl dn_nexp
    adrp t0, dn_gt+G_FREQ*8
    ldr rcx, [t0, :lo12:dn_gt+G_FREQ*8]
    cbz rcx, 11f
    ldr edx, [rcx, r12, lsl #2]
    mov t0w, #DN_MINFREQ
    sub edx, edx, t0w
    mov t0w, #(0x7f800000-DN_MINFREQ)
    cmp edx, t0w
    b.hs 12f
    ldr s31, [rcx, r12, lsl #2]
    fcvt d1, s31
    fdiv d0, d0, d1
11: adrp t0, dn_inv
    ldr rcx, [t0, :lo12:dn_inv]
    str d0, [rcx, r12, lsl #3]
    add r12, r12, #1
    adrp t1, dn_dim+DM_R*8
    ldr t0, [t1, :lo12:dn_dim+DM_R*8]
    cmp r12, t0
    b.lo 10b
    b 13f
12: LA rsi, dn_gtens+G_FREQ*DN_TSIZE+DN_THEAD
    LA rdi, de_freq
    POP x30
    b dn_stopz
13: adrp t1, dn_dim+DM_H*8
    ldr t0, [t1, :lo12:dn_dim+DM_H*8]
    scvtf s0, t0
    fsqrt s0, s0
    adrp t0, dc_one
    ldr s1, [t0, :lo12:dc_one]
    fdiv s0, s1, s0
    adrp t1, dn_v+V_KQ*8
    ldr t0w, [t1, :lo12:dn_v+V_KQ*8]
    cbz t0w, 14f
    adrp t0, dn_v+V_KQ*8
    ldr s0, [t0, :lo12:dn_v+V_KQ*8]
14: adrp t0, dn_kq
    str s0, [t0, :lo12:dn_kq]
    adrp t1, dn_v+V_YARN*8
    ldr t0, [t1, :lo12:dn_v+V_YARN*8]
    cbz t0, 141f
    bl dn_yarn
    adrp t0, dc_one
    ldr s1, [t0, :lo12:dc_one]
141:
    adrp t1, dn_v+V_SL*8
    ldr t0w, [t1, :lo12:dn_v+V_SL*8]
    cbz t0w, 15f
    adrp t0, dn_v+V_SL*8
    ldr s31, [t0, :lo12:dn_v+V_SL*8]
    fdiv s1, s1, s31
    adrp t0, dn_isc
    str s1, [t0, :lo12:dn_isc]
15: POP x30
    ret

# YaRN, for the pairs of dn_inv.  A pair that turns more than V_YB times in the V_YO tokens the
# model was first made for stays as it is, one that turns less than V_YS times goes V_YF times
# slower, and those between by as much as their number is between the two.  cos and sin would then
# be multiplied with 1 + log(V_YF) / 10, divided by 1 + V_YM log(V_YF) / 10; here the scores are,
# with the square, since q and k are both turned.  Clobbers rax, rcx, rdx, r8, r9, xmm0-xmm7.
dn_yarn:
    PUSH x30
    adrp t0, dn_v+V_BASE*8
    ldr s31, [t0, :lo12:dn_v+V_BASE*8]
    fcvt d0, s31
    bl dn_log
    fmov r8, d0
    adrp t0, dn_v+V_YB*8
    ldr s31, [t0, :lo12:dn_v+V_YB*8]
    fcvt d0, s31
    bl .Ldn_turns
    frintm d0, d0                   // down
    movi v1.4s, #0
    fcmp d0, d1
    fcsel d0, d0, d1, gt
    fmov r9, d0
    adrp t0, dn_v+V_YS*8
    ldr s31, [t0, :lo12:dn_v+V_YS*8]
    fcvt d0, s31
    bl .Ldn_turns
    frintp d0, d0                   // up
    fmov d7, r9                     // xmm7 = the first pair that changes
    adrp t0, dn_dim+DM_R*8
    ldr rcx, [t0, :lo12:dn_dim+DM_R*8]
    add rax, rcx, rcx               // (the width of a head less 1, as others have it)
    sub rax, rax, #1
    scvtf d1, rax
    fcmp d0, d1                     // the first of those that change by all
    fcsel d0, d0, d1, mi
    fsub d0, d0, d7
    adrp t0, dc_thou
    ldr d31, [t0, :lo12:dc_thou]
    fcmp d0, d31
    fcsel d6, d0, d31, gt
    adrp t0, dn_v+V_YF*8
    ldr s31, [t0, :lo12:dn_v+V_YF*8]
    fcvt d4, s31
    adrp t0, dc_one
    ldr s31, [t0, :lo12:dc_one]
    fcvt d5, s31
    fdiv d4, d5, d4
    fsub d4, d5, d4                 // what a turn loses at most
    adrp t0, dn_inv
    ldr rdx, [t0, :lo12:dn_inv]
    mov eax, #0
1:  scvtf d0, rax
    fsub d0, d0, d7
    fdiv d0, d0, d6
    movi v1.4s, #0
    fcmp d0, d1
    fcsel d0, d0, d1, gt
    fcmp d0, d5
    fcsel d0, d0, d5, mi
    fmul d0, d0, d4
    fsub d0, d5, d0
    ldr d31, [rdx, rax, lsl #3]
    fmul d0, d0, d31
    str d0, [rdx, rax, lsl #3]
    add rax, rax, #1
    cmp rax, rcx
    b.lo 1b
    adrp t0, dn_v+V_YF*8
    ldr s31, [t0, :lo12:dn_v+V_YF*8]
    fcvt d0, s31
    bl dn_log
    adrp t0, dc_tenth
    ldr d31, [t0, :lo12:dc_tenth]
    fmul d0, d0, d31
    adrp t0, dn_v+V_YM*8
    ldr s31, [t0, :lo12:dn_v+V_YM*8]
    fcvt d1, s31
    fmul d1, d1, d0
    adrp t0, dc_one
    ldr s31, [t0, :lo12:dc_one]
    fcvt d5, s31
    fadd d0, d0, d5
    fadd d1, d1, d5
    fdiv d0, d0, d1
    fmul d0, d0, d0
    adrp t0, dn_kq
    ldr s31, [t0, :lo12:dn_kq]
    fcvt d1, s31
    fmul d0, d0, d1
    fcvt s0, d0
    adrp t0, dn_kq
    str s0, [t0, :lo12:dn_kq]
    POP x30
    ret
# xmm0 = the number of the pair, with a fraction, that turns xmm0 times in V_YO tokens; r8 = the
# logarithm of the base.  Clobbers rax, rcx, rdx, xmm1-xmm5.
.Ldn_turns:
    PUSH x30
    adrp t0, dc_2pi
    ldr d31, [t0, :lo12:dc_2pi]
    fmul d0, d0, d31
    adrp t1, dn_v+V_YO*8
    ldr t0, [t1, :lo12:dn_v+V_YO*8]
    scvtf d1, t0
    fdiv d0, d1, d0
    bl dn_log
    adrp t1, dn_dim+DM_R*8
    ldr t0, [t1, :lo12:dn_dim+DM_R*8]
    scvtf d1, t0
    fmul d0, d0, d1
    fmov d1, r8
    fdiv d0, d0, d1
    POP x30
    ret

.balign 8
dc_tenth:
    .double 0.1
dc_thou:
    .double 0.001
dc_one:
    .float 1.0

# xmm0 = log(xmm0), f64, for a finite normal number above 0: x = m 2^e with m in
# [1/sqrt 2, sqrt 2), log m = 2 atanh((m-1)/(m+1)) as a series of 13 terms.
# Clobbers rax, rcx, rdx, xmm1-xmm5.
.balign 4
dn_log:
    fmov rax, d0
    mov rcx, rax
    lsr rcx, rcx, #52
    sub rcx, rcx, #1023
    mov rdx, #0x000fffffffffffff
    and rax, rax, rdx
    mov rdx, #0x3ff0000000000000
    orr rax, rax, rdx
    fmov d0, rax
    mov eax, #1
    scvtf d5, rax                   // 1
    adrp t0, dc_sqrt2
    ldr d31, [t0, :lo12:dc_sqrt2]
    fcmp d0, d31
    b.lt 1f
    fadd d1, d5, d5
    fdiv d0, d0, d1
    add rcx, rcx, #1
1:  fsub d1, d0, d5
    fadd d2, d0, d5
    fdiv d1, d1, d2                 // s
    fmul d2, d1, d1
    movi v0.4s, #0
    mov eax, #25
2:  scvtf d3, rax
    fdiv d3, d5, d3
    fmul d0, d0, d2
    fadd d0, d0, d3
    subs eax, eax, #2
    b.pl 2b
    fmul d0, d0, d1
    fadd d0, d0, d0
    scvtf d3, rcx
    adrp t0, dc_ln2
    ldr d31, [t0, :lo12:dc_ln2]
    fmul d3, d3, d31
    fadd d0, d0, d3
    ret

# xmm0 = exp(-xmm0), f64, for |x| < 700: -x = n log 2 + r, the series of exp r with 18
# terms, the exponent n.  Clobbers rax, rcx, xmm1-xmm5.
dn_nexp:
    movi v1.4s, #0
    fsub d0, d1, d0
    adrp t0, dc_iln2
    ldr d31, [t0, :lo12:dc_iln2]
    fmul d1, d0, d31
    F2I fcvtns, rcx, d1, t0, t1     // nearest
    scvtf d1, rcx
    adrp t0, dc_ln2
    ldr d31, [t0, :lo12:dc_ln2]
    fmul d1, d1, d31
    fsub d0, d0, d1                 // r
    mov eax, #1
    scvtf d5, rax
    mov v1.16b, v5.16b
    mov eax, #18
1:  scvtf d2, rax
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
    LA t1, lora_count
    ldr t0, [t1]
    cbz t0, 1f
    LA rsi, de_lora
    POP x30
    b die
1:  ldr rdi, [rbp, #24]             // room for the ids: fewer than characters
    mov eax, #0
2:  add rax, rax, #1
    add t1, rdi, rax
    ldrb t0w, [t1, #-1]
    cbnz t0w, 2b
    lsl rdi, rax, #2
    bl alloc
    adrp t0, dn_ids
    str rax, [t0, :lo12:dn_ids]
    mov rbx, rax
    ldr r13, [rbp, #24]
    mov r12d, #0
3:  mov rsi, r13                    // a number; from 2^31 - 1 on it stays there, an id that
    mov eax, #0                     // is in no vocabulary
    mov edx, #0x7fffffff
31: ldrb ecx, [rsi]
    sub ecx, ecx, #'0'
    cmp ecx, #9
    b.hi 32f
    add rax, rax, rax, lsl #2
    add rax, rcx, rax, lsl #1
    cmp rax, rdx
    csel rax, rdx, rax, hi
    add rsi, rsi, #1
    b 31b
32: cmp rsi, r13
    b.eq .Ldn_ids
    mov r13, rsi
    str eax, [rbx, r12, lsl #2]
    add r12, r12, #1
    ldrb t0w, [r13]
    cbz t0w, 4f
    ldrb t0w, [r13]
    cmp t0w, #','
    b.ne .Ldn_ids
    add r13, r13, #1
    ldrb t0w, [r13]                 // one comma may follow the last
    cbnz t0w, 3b
4:  adrp t0, dn_ctx
    str r12, [t0, :lo12:dn_ctx]
    mov r14, rbp
    PUSH r12
    bl dn_init
    POP r12
    adrp t0, dn_v+V_CTX*8
    ldr rax, [t0, :lo12:dn_v+V_CTX*8]
    cbz rax, 5f
    cmp r12, rax
    b.hi .Ldn_ctx
5:  mov t0, #-1
    adrp t1, dn_fd
    str t0, [t1, :lo12:dn_fd]
    ldr rdi, [rbp, #16]
    ldrh t0w, [rdi]                 // "-" and the terminator: no dump file
    cmp t0w, #'-'
    b.eq 6f
    bl dn_open
6:  adrp t0, dn_ids
    ldr r15, [t0, :lo12:dn_ids]
7:  mov rdi, r15                    // a batch
    adrp t0, batch_n
    ldr rsi, [t0, :lo12:batch_n]
    cmp rsi, r12
    csel rsi, r12, rsi, hi
    mov r14, rsi
    bl dn_batch
    mov r13d, #0                    // a token of it
8:  adrp t0, dn_dim+DM_V*8
    ldr rbx, [t0, :lo12:dn_dim+DM_V*8]
    mov rsi, rbx
    mul rsi, rsi, r13
    lsl rsi, rsi, #2
    adrp t1, dn_lg
    ldr t0, [t1, :lo12:dn_lg]
    add rsi, rsi, t0
    bl dn_best
    PUSH rdx
    LA rsi, dm_pos
    bl out_cstr
    adrp t0, dn_past
    ldr rax, [t0, :lo12:dn_past]
    sub rax, rax, r14
    add rax, rax, r13
    bl out_u64
    LA rsi, dm_amax
    bl out_cstr
    POP rax
    bl out_u64
    mov t0w, #10
    bfi rax, t0, #0, #8
    bl out_char
    add r13, r13, #1
    cmp r13, r14
    b.lo 8b
    bl out_flush
    add r15, r15, r14, lsl #2
    subs r12, r12, r14
    b.ne 7b
    POP x30
    b exit_ok
.Ldn_ids:
    LA rsi, de_ids
    POP x30
    b die
.Ldn_ctx:
    LA rsi, de_ctx
    POP x30
    b die

# ---- embeddings ----
# A model that was trained for it gives one vector for a text: the values behind the last
# block and the output norm at the last token, scaled to the length 1.  The file says so
# with <architecture>.pooling_type = 3, and with tokenizer.ggml.add_eos_token which token
# ends every text (the vector is read there).  Other poolings are not built.
em_word:
    .asciz "embed"
em_kadd:
    .asciz "tokenizer.ggml.add_eos_token"
em_word2:
    .asciz "serve"
dn_word3:
    .asciz "decide"
em_cmd:
    .asciz ": of the commands that run a model the architecture has fwd, gen, embed, decide and serve\n"
em_post:
    .asciz "POST /v1/embeddings"
em_kname:
    .asciz "general.name"
em_dflt:
    .asciz "embedding"
em_kinput:
    .asciz "input"
em_kfmt:
    .asciz "encoding_format"
em_kdim:
    .asciz "dimensions"
em_vfloat:
    .asciz "float"
em_j1:
    .asciz "{\"object\":\"list\",\"data\":[{\"id\":\""
em_j2:
    .asciz "\",\"object\":\"model\",\"created\":0,\"owned_by\":\"inferasm\"}]}"
em_j3:
    .asciz "{\"object\":\"list\",\"data\":["
em_j4:
    .asciz "{\"object\":\"embedding\",\"index\":"
em_j5:
    .asciz ",\"embedding\":["
em_j6:
    .asciz "]}"
em_j7:
    .asciz "],\"model\":\""
em_j8:
    .asciz "\",\"usage\":{\"prompt_tokens\":"
em_j9:
    .asciz ",\"total_tokens\":"
em_j10:
    .asciz "}}"
em_je1:
    .asciz "{\"error\":{\"message\":\""
em_je2:
    .asciz "\",\"type\":\"invalid_request_error\"}}"
em_m_in:
    .asciz "input must be a text, a list of texts, a list of token ids or a list of such lists, and not empty"
em_m_id:
    .asciz "a token id must be a whole number below the size of the vocabulary"
em_m_fmt:
    .asciz "encoding_format must be float or base64"
em_m_dim:
    .asciz "dimensions must be a whole number from 1 to the width of the model"
em_m_ctx:
    .asciz "a text has more tokens than this server reads for one"
em_m_none:
    .asciz "a text has no token"
em_m_many:
    .asciz "the vectors of so many texts do not fit one answer"
em_m_nan:
    .asciz "the model gives no vector for a text: its values are no numbers, or all 0"
em_vb64:
    .asciz "base64"
em_j5b:
    .asciz ",\"embedding\":\""
em_j6b:
    .asciz "\"}"
em_b64:
    .ascii "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
em_l1:
    .asciz "inferasm: embeddings: "
em_l2:
    .asciz " texts, "
em_l3:
    .asciz " tokens ("
em_l3b:
    .asciz " not read again) in "
em_l4:
    .asciz " ms\n"
em_e_pool:
    .asciz "inferasm: embed: the model file does not say that the vector of a text is that of its last token (pooling_type 3): no embedding model the engine knows\n"
em_e_eos:
    .asciz "inferasm: embed: the model file adds an end token to every text and names none of its vocabulary\n"
em_e_none:
    .asciz "inferasm: embed: the text has no token\n"
em_e_ctx:
    .asciz "inferasm: embed: the text has more tokens than the context_length of the model\n"
em_e_nan:
    .asciz "inferasm: embed: the model gives no vector for the text: its values are no numbers, or all 0\n"
em_e_bos:
    .asciz "inferasm: embed: the model file puts a token before every text (tokenizer.ggml.add_bos_token), which is not built\n"
em_e_voc:
    .asciz "inferasm: embed: the tokenizer of the model file has more tokens than the model has rows for\n"
.balign 8
em_1e9:
    .double 1000000000.0
em_abs:
    .quad 0x7fffffffffffffff
em_one:
    .double 1.0
em_huge:
    .double 1.0e300

# `inferasm embed <text> <files...>`, from dn_check: the vector of the text, as a JSON
# array on one line.  Does not return.
.balign 4
dn_embed:
    LA t1, lora_count
    ldr t0, [t1]
    cbz t0, 1f
    LA rsi, de_lora
    POP x30
    b die
1:  bl em_end
    ldr rsi, [rbp, #16]
    mov edx, #0
2:  ldrb t0w, [rsi, rdx]
    cbz t0w, 3f
    add rdx, rdx, #1
    b 2b
3:  PUSH rdx
    lsl rdi, rdx, #2                // a token has a byte at the least; one more for the end
    add rdi, rdi, #8
    bl alloc
    adrp t0, em_ids
    str rax, [t0, :lo12:em_ids]
    POP rdx
    mov rdi, rax
    ldr rsi, [rbp, #16]
    add rcx, rdx, #1
    bl tok_encode
    adrp t0, em_ids
    ldr rdi, [t0, :lo12:em_ids]
    adrp t0, em_eos
    ldr rcx, [t0, :lo12:em_eos]
    cmn rcx, #1
    b.eq 4f
    str ecx, [rdi, rax, lsl #2]
    add rax, rax, #1
4:  cmp rax, #0
    LA rsi, em_e_none
    b.ne 199f
    POP x30
    b die
199:
    mov r12, rax
    adrp t0, dn_ctx
    str rax, [t0, :lo12:dn_ctx]
    bl dn_whole
    PUSH r12
    bl dn_init
    POP r12
    bl em_model
    adrp t0, dn_v+V_CTX*8
    ldr rax, [t0, :lo12:dn_v+V_CTX*8]
    cbz rax, 6f
    cmp r12, rax
    LA rsi, em_e_ctx
    b.ls 199f
    POP x30
    b die
199:
6:  adrp t0, em_ids
    ldr rdi, [t0, :lo12:em_ids]
    mov rsi, r12
    bl em_run
    cmp rax, #0
    LA rsi, em_e_nan
    b.ne 199f
    POP x30
    b die
199:
    mov rbx, rax                    // the vector
    mov r12d, #0
    mov t0w, #'['
    bfi rax, t0, #0, #8
    bl out_char
7:  cbz r12, 8f
    mov t0w, #','
    bfi rax, t0, #0, #8
    bl out_char
8:  ldr s31, [rbx, r12, lsl #2]
    fcvt d0, s31
    sub sp, sp, #32
    mov rdi, sp
    bl em_num
    mov rsi, sp
    mov rdx, rdi
    sub rdx, rdx, rsi
    bl out_bytes
    add sp, sp, #32
    add r12, r12, #1
    adrp t1, dn_v+V_D*8
    ldr t0, [t1, :lo12:dn_v+V_D*8]
    cmp r12, t0
    b.lo 7b
    mov t0w, #']'
    bfi rax, t0, #0, #8
    bl out_char
    mov t0w, #10
    bfi rax, t0, #0, #8
    bl out_char
    POP x30
    b exit_ok

# The token that ends every text -> em_eos, -1 when the file adds none.  Before dn_init:
# the keys of the tokenizer are not among its numbers.  Stops the program when the file
# says to add one and names none.  Clobbers rax, rcx, rdx, rsi, rdi, r8, r9.
em_end:
    PUSH x30
    mov t0, #-1
    adrp t1, em_eos
    str t0, [t1, :lo12:em_eos]
    bl dn_adds_bos
    cmp eax, #0
    LA rsi, em_e_bos
    b.eq 199f
    POP x30
    b die
199:
    LA rsi, em_kadd
    bl find_kv
    cbz rax, 9f
    ldr t0w, [rax, #K_TYPE]         // a bool
    cmp t0w, #7
    b.ne 9f
    ldr rax, [rax, #K_VAL]
    ldrb t0w, [rax]
    cbz t0w, 9f
    LA rsi, dm_keos
    bl find_kv
    cbz rax, 8f
    ldr ecx, [rax, #K_TYPE]         // a u32 or an i32
    sub ecx, ecx, #4
    cmp ecx, #1
    b.hi 8f
    ldr rax, [rax, #K_VAL]
    ldr eax, [rax]
    adrp t0, em_eos
    str rax, [t0, :lo12:em_eos]
9:  POP x30
    ret
8:  LA rsi, em_e_eos
    POP x30
    b die

# Behind dn_init: is it a model for embeddings, and is its end token one of the
# vocabulary?  Stops the program if not.
em_model:
    adrp t1, dn_v+V_POOL*8
    ldr t0, [t1, :lo12:dn_v+V_POOL*8]
    cmp t0, #3
    LA rsi, em_e_pool
    b.ne die
    adrp t0, em_eos
    ldr rax, [t0, :lo12:em_eos]
    cmn rax, #1
    b.eq 1f
    adrp t1, dn_dim+DM_V*8
    ldr t0, [t1, :lo12:dn_dim+DM_V*8]
    cmp rax, t0
    LA rsi, em_e_eos
    b.hs die
1:  LA t0, tok_n                    // a token without a row would end a server at the request
    ldr rax, [t0]
    adrp t1, dn_dim+DM_V*8          // that has it
    ldr t0, [t1, :lo12:dn_dim+DM_V*8]
    cmp rax, t0
    LA rsi, em_e_voc
    b.hi die
    adrp t0, dn_v+V_D*8
    ldr rax, [t0, :lo12:dn_v+V_D*8]
    adrp t0, em_dim
    str rax, [t0, :lo12:em_dim]
    ret

# The vector of a text.  rdi = its tokens, rsi = how many (1 or more, at most dn_ctx)
# -> rax = the vector, em_dim floats, of the length 1; it stays until the next pass.
# rax = 0 when the model gives none: values that are no numbers, or all 0.  The tokens go
# through the model batch_n at a time; the vector is the first em_dim values of the output
# norm of the last one, scaled in double precision.
# With em_had the tokens are remembered, and those the text has in common with the
# beginning of the one before are not read again: their keys and values are in the caches,
# and a value has the same bits whatever batch it was computed in (T-DENSE, T-EMBED).  The
# last token is always read: its output norm is the vector.
# Clobbers all caller-saved registers.
em_run:
    PUSH x30
    PUSH rbx
    PUSH r12
    PUSH r13
    PUSH r14
    PUSH r15
    mov r15, rdi
    mov r13, rsi
    adrp t0, dn_past
    str xzr, [t0, :lo12:dn_past]
    mov t0, #-1                     // no dump file
    adrp t1, dn_fd
    str t0, [t1, :lo12:dn_fd]
    mov t0, #1
    adrp t1, em_on
    str t0, [t1, :lo12:em_on]
    adrp t0, em_had
    ldr rdi, [t0, :lo12:em_had]
    cbz rdi, 1f
    sub rdx, r13, #1
    adrp t0, em_nhad
    ldr rcx, [t0, :lo12:em_nhad]
    cmp rcx, rdx
    csel rcx, rdx, rcx, hi          // so many at the most
    mov eax, #0
11: cmp rax, rcx
    b.hs 12f
    ldr edx, [rdi, rax, lsl #2]
    ldr t0w, [r15, rax, lsl #2]
    cmp edx, t0w
    b.ne 12f
    add rax, rax, #1
    b 11b
12: adrp t1, dl_n                   // (a linear block has nothing of them but its state)
    ldr t0, [t1, :lo12:dl_n]
    cbz t0, 13f
    mov eax, #0
13: adrp t0, dn_past
    str rax, [t0, :lo12:dn_past]
    adrp t1, em_kept
    ldr t0, [t1, :lo12:em_kept]
    add t0, t0, rax
    adrp t2, em_kept
    str t0, [t2, :lo12:em_kept]
    adrp t0, em_nhad
    str r13, [t0, :lo12:em_nhad]
    mov rsi, r15
    mov rcx, r13
    REP_MOVSD
    add r15, r15, rax, lsl #2
    sub r13, r13, rax
1:  mov rdi, r15
    adrp t0, batch_n
    ldr rsi, [t0, :lo12:batch_n]
    cmp rsi, r13
    csel rsi, r13, rsi, hi
    mov r14, rsi
    bl dn_batch
    add r15, r15, r14, lsl #2
    subs r13, r13, r14
    b.ne 1b
    sub r12, r14, #1                // the last token of the last batch
    // TOK rsi, dn_x
    mov rsi, r12
    adrp t1, dn_st
    ldr t0, [t1, :lo12:dn_st]
    mul rsi, rsi, t0
    adrp t1, dn_x
    ldr t0, [t1, :lo12:dn_x]
    add rsi, rsi, t0
    adrp t0, em_dim
    ldr rcx, [t0, :lo12:em_dim]
    movi v1.4s, #0
    mov eax, #0
2:  ldr s31, [rsi, rax, lsl #2]
    fcvt d0, s31
    fmul d0, d0, d0
    fadd d1, d1, d0
    add rax, rax, #1
    cmp rax, rcx
    b.lo 2b
    fsqrt d1, d1
    adrp t0, em_one
    ldr d2, [t0, :lo12:em_one]
    movi v3.4s, #0
    fcmp d1, d3                     // all zeros, or a value that is no number
    b.le 5f
    adrp t0, em_huge                // or an infinite one
    ldr d31, [t0, :lo12:em_huge]
    fcmp d1, d31
    b.ge 5f
    fdiv d2, d2, d1
    mov eax, #0
3:  ldr s31, [rsi, rax, lsl #2]
    fcvt d0, s31
    fmul d0, d0, d2
    fcvt s0, d0
    str s0, [rsi, rax, lsl #2]
    add rax, rax, #1
    cmp rax, rcx
    b.lo 3b
    mov rax, rsi
4:  POP r15
    POP r14
    POP r13
    POP r12
    POP rbx
    POP x30
    ret
5:  mov eax, #0
    b 4b

# xmm0, between -1 and 1, in decimal with nine places at rdi -> rdi = its end.  A value
# that is no number is written as 0.  Clobbers rax, rcx, rdx, rsi, xmm0, xmm1.
em_num:
    fmov rsi, d0
    LA t0, em_abs
    ldr q31, [t0]
    and v0.16b, v0.16b, v31.16b
    adrp t0, em_1e9
    ldr d31, [t0, :lo12:em_1e9]
    fmul d0, d0, d31
    adrp t0, em_1e9
    ldr d1, [t0, :lo12:em_1e9]
    fcmp d1, d0                     // (a value that is no number stays one, and becomes 0 below)
    fcsel d0, d1, d0, mi
    F2I fcvtns, rax, d0, t0, t1
    cmp rax, #0
    b.pl 1f
    mov eax, #0
    cmp xzr, xzr
1:  b.eq 2f
    tbz rsi, #63, 2f
    mov t0w, #'-'
    strb t0w, [rdi]
    add rdi, rdi, #1
2:  mov edx, #0
    movz ecx, #0xca00
    movk ecx, #0x3b9a, lsl #16
    udiv t0, rax, rcx
    msub rdx, t0, rcx, rax
    mov rax, t0
    add eax, eax, #'0'
    strb eax, [rdi]
    mov t0w, #'.'
    strb t0w, [rdi, #1]
    mov rax, rdx
    mov ecx, #10
    add rsi, rdi, #10
3:  mov edx, #0
    udiv t0, rax, rcx
    msub rdx, t0, rcx, rax
    mov rax, t0
    add edx, edx, #'0'
    strb edx, [rsi]
    sub rsi, rsi, #1
    add rdx, rdi, #1
    cmp rsi, rdx
    b.hi 3b
    add rdi, rdi, #11
    ret

# `inferasm serve <port> <files...>`, from dn_check (main.s has checked the port and read
# the vocabulary).  A model whose file says how the vectors of the tokens become one of the
# text (pooling_type) is one for embeddings; the others are served by zzchat.s.  The former: GET /health, GET /v1/models and
# POST /v1/embeddings on 127.0.0.1, one request at a time, a connection for each.  A text
# may have EM_CTX tokens, or as many as the model's context_length if that is less.
# Does not return: a signal ends it.
.equ EM_CTX, 8192
.equ EM_REQ, 16 << 20               // a request, as http.s has it
.equ EM_NAME, 1 << 16               // a longer general.name counts as none
.equ EM_TAIL, 4096+6*EM_NAME        // the end of an answer: a byte of the name is six at the most
.equ EM_RSP, 64 << 20               // an answer; a vector of 1,024 values has 13,400 bytes of it
em_serve:
    LA t1, lora_count
    ldr t0, [t1]
    cbz t0, 1f
    LA rsi, de_lora
    POP x30
    b die
1:  PUSH rbp
    bl dn_params
    POP rbp
    mov t0, #-1                     // no layers are written (dn_dump)
    adrp t1, dn_fd
    str t0, [t1, :lo12:dn_fd]
    adrp t1, dn_v+V_POOL*8
    ldr t0, [t1, :lo12:dn_v+V_POOL*8]
    cbnz t0, 199f
    POP x30
    b dnc_serve
199:
    ldr rsi, [rbp, #16]             // the port (dn_init keeps no register)
    bl parse_u64
    adrp t0, em_lfd
    str rax, [t0, :lo12:em_lfd]
    bl em_end
    mov t0, #EM_CTX
    adrp t1, dn_ctx
    str t0, [t1, :lo12:dn_ctx]
    bl dn_whole
    bl dn_init
    bl em_model
    adrp t0, dn_v+V_CTX*8
    ldr rax, [t0, :lo12:dn_v+V_CTX*8]
    mov ecx, #EM_CTX
    cmp rax, #0
    csel rax, rcx, rax, eq
    cmp rax, rcx
    csel rax, rcx, rax, hi
    adrp t0, em_most
    str rax, [t0, :lo12:em_most]
    mov edi, #EM_REQ
    bl alloc
    adrp t0, em_req
    str rax, [t0, :lo12:em_req]
    mov edi, #EM_REQ
    bl alloc
    adrp t0, em_text
    str rax, [t0, :lo12:em_text]
    mov edi, #EM_RSP
    bl alloc
    adrp t0, rbuf                   // the answer is written and sent as chat.s and http.s do it
    str rax, [t0, :lo12:rbuf]
    bl rb_reset
    mov edi, #((EM_CTX+8)*4)
    bl alloc
    adrp t0, em_ids
    str rax, [t0, :lo12:em_ids]
    mov edi, #((EM_CTX+8)*4)
    bl alloc
    adrp t0, em_had
    str rax, [t0, :lo12:em_had]
    sub sp, sp, #32                 // a client that leaves must not end the server
    mov t0, #1                      // SIG_IGN
    str t0, [sp]
    str xzr, [sp, #8]
    str xzr, [sp, #16]
    str xzr, [sp, #24]
    mov edi, #13
    mov rsi, sp
    mov edx, #0
    mov r10d, #8
    SYSCALL SYS_rt_sigaction
    add sp, sp, #32
    adrp t0, em_lfd
    ldr r12, [t0, :lo12:em_lfd]
    mov edi, #2
    mov esi, #1
    mov edx, #0
    SYSCALL SYS_socket
    tbnz rax, #63, .Lem_sock
    adrp t0, em_lfd
    str rax, [t0, :lo12:em_lfd]
    sub sp, sp, #16
    mov t0w, #1
    str t0w, [sp]
    adrp t0, em_lfd
    ldr rdi, [t0, :lo12:em_lfd]
    mov esi, #1
    mov edx, #2
    mov r10, sp
    mov r8d, #4
    SYSCALL SYS_setsockopt
    mov t0w, #2                     // sockaddr_in: family, port, 127.0.0.1
    strh t0w, [sp]
    mov eax, r12d
    rev16 eax, eax
    strh eax, [sp, #2]
    movz t0w, #0x7f
    movk t0w, #0x100, lsl #16
    str t0w, [sp, #4]
    str xzr, [sp, #8]
    adrp t0, em_lfd
    ldr rdi, [t0, :lo12:em_lfd]
    mov rsi, sp
    mov edx, #16
    SYSCALL SYS_bind
    add sp, sp, #16
    tbnz rax, #63, .Lem_sock
    adrp t0, em_lfd
    ldr rdi, [t0, :lo12:em_lfd]
    mov esi, #16
    SYSCALL SYS_listen
    tbnz rax, #63, .Lem_sock
    adrp t0, em_lfd
    ldr rdi, [t0, :lo12:em_lfd]
    bl door_open                    // places for connections (zzdoor.s)
    LA rsi, s_listen
    bl out_cstr
    mov rax, r12
    bl out_u64
    mov t0w, #10
    bfi rax, t0, #0, #8
    bl out_char
    bl ver_serve                    // the build on a line of its own, then out_flush (zver.s)
3:  bl door_next                    // a connection whose request is there as a whole (zzdoor.s)
    tbz rax, #63, 31f
    cmn rax, #4                     // a signal: again; anything else can last: a pause first
    b.eq 3b
    mov edi, #0
    mov esi, #0
    mov edx, #100
    SYS_POLL
    b 3b
31: adrp t0, cfd
    str rax, [t0, :lo12:cfd]
    adrp t0, client_gone
    str xzr, [t0, :lo12:client_gone]
    mov rdi, rax
    mov esi, #30
    bl sock_timeouts
    bl em_handle
    adrp t0, cfd
    ldr rdi, [t0, :lo12:cfd]
    bl door_close                   // (zzdoor.s)
    b 3b
.Lem_sock:
    LA rsi, e_sock
    POP x30
    b die

# Read one request from the connection cfd and answer it.  Clobbers every register but
# rsp.
em_handle:
    PUSH x30
    mov ebx, #0                     // bytes read
    mov r12d, #0                    // the body, once the header has ended
    mov r13, #-1                    // its length
    bl rb_reset
1:  mov edx, #(EM_REQ-1)
    subs rdx, rdx, rbx
    b.eq .Lem_large
    adrp t0, cfd
    ldr rdi, [t0, :lo12:cfd]
    adrp t0, em_req
    ldr rsi, [t0, :lo12:em_req]
    add rsi, rsi, rbx
    bl door_read
    cmp rax, #0
    b.le 9f                         // the client left, or sent nothing in time
    add rbx, rbx, rax
    adrp t0, em_req
    ldr rax, [t0, :lo12:em_req]
    strb wzr, [rax, rbx]
    cbnz r12, 4f
    mov rsi, rax
    add rdx, rax, rbx
    LA rdi, h_end
    bl mem_find
    cbz rax, 1b
    add r12, rax, #4
    adrp t0, em_req                 // Content-Length at the start of a header line
    ldr rsi, [t0, :lo12:em_req]
    mov rdx, r12
    LA rdi, h_clen
    bl find_nocase
    cbz rax, 3f
    add rsi, rax, #16
2:  ldrb t0w, [rsi]
    cmp t0w, #' '
    b.eq 20f
    ldrb t0w, [rsi]
    cmp t0w, #9
    b.ne 21f
20: add rsi, rsi, #1
    b 2b
21: ldrb eax, [rsi]
    sub eax, eax, #'0'
    cmp eax, #9
    b.hi 3f                         // not a number: as if the header were not there
    mov r13d, #0
22: ldrb eax, [rsi]
    sub eax, eax, #'0'
    cmp eax, #9
    b.hi 4f
    mov t0, #10
    mul r13, r13, t0
    add r13, r13, rax
    add rsi, rsi, #1
    mov t0, #EM_REQ
    cmp r13, t0
    b.ls 22b
    b .Lem_large
3:  adrp t0, em_req                 // no length: fine for a GET, not for a POST
    ldr rax, [t0, :lo12:em_req]
    mov r13d, #0
    ldr t0w, [rax]
    movz t1w, #0x4f50
    movk t1w, #0x5453, lsl #16
    cmp t0w, t1w
    b.ne 4f
    LA rsi, j_411
    LA rdi, st_411
    b .Lem_say
4:  mov rax, r12
    adrp t1, em_req
    ldr t0, [t1, :lo12:em_req]
    sub rax, rax, t0
    add rax, rax, r13
    mov t0, #(EM_REQ-1)
    cmp rax, t0
    b.hi .Lem_large
    cmp rbx, rax
    b.lo 1b
    strb wzr, [r12, r13]            // the body ends where Content-Length says
    adrp t0, em_req
    ldr rsi, [t0, :lo12:em_req]
    LA rdi, h_get_health
    bl route_is
    LA rsi, j_health
    LA rdi, st_200
    b.eq .Lem_say
    adrp t0, em_req
    ldr rsi, [t0, :lo12:em_req]
    LA rdi, h_get_models1
    bl route_is
    b.eq 5f
    adrp t0, em_req
    ldr rsi, [t0, :lo12:em_req]
    LA rdi, em_post
    bl route_is
    b.eq em_answer
    LA rsi, j_404
    LA rdi, st_404
    b .Lem_say
5:  LA rsi, em_j1                   // the one model, by the name its file gives it
    bl rb_cstr
    bl em_name
    LA rsi, em_j2
    LA rdi, st_200
    b .Lem_say
.Lem_large:
    LA rsi, j_413
    LA rdi, st_413
.Lem_say:
                                    // rsi = the rest of the answer, rdi = its status
    PUSH rdi
    bl rb_cstr
    POP rdi
    bl http_reply
9:  POP x30
    ret

# general.name of the file behind the answer, as the inside of a JSON string; when the file
# has none (or one beyond EM_NAME bytes) "embedding", in a chat server the architecture.  Clobbers all caller-saved registers.
em_name:
    PUSH x30
    LA rsi, em_kname
    bl find_kv
    cbz rax, 1f
    ldr t0w, [rax, #K_TYPE]
    cmp t0w, #8
    b.ne 1f
    ldr rsi, [rax, #K_VAL]
    ldr rdx, [rsi]
    cmp rdx, #65536
    b.hi 1f
    add rsi, rsi, #8
    POP x30
    b rb_esc
1:  LA rsi, em_dflt
    adrp t1, dnc_on
    ldr t0, [t1, :lo12:dnc_on]
    cmp t0, #0
    adrp t1, dn_arch
    ldr t0, [t1, :lo12:dn_arch]
    csel rsi, t0, rsi, ne
    POP x30
    b rb_cstr

# POST /v1/embeddings: r12 = the document, zero-terminated.  The vectors of its texts in
# the answer of the OpenAI API; what is not built is refused with status 400 and a
# message that says what.  A list of numbers is one text, given as its tokens: they are
# taken as they are, without the end token.  Clobbers every register but rsp.
em_answer:
    adrp t0, em_kept
    str xzr, [t0, :lo12:em_kept]
    PUSH xzr                        // 1: encoding_format is base64
    bl now_ms
    PUSH rax                        // when the request began
    mov rsi, r12
    bl js_valid
    cmp eax, #1
    b.eq 1f
    add sp, sp, #32
    LA rsi, j_400
    LA rdi, st_400
    b .Lem_say
1:  mov rsi, r12
    bl js_ws
    mov r12, rsi
    LA rdi, em_kfmt                 // encoding_format: float, or not there
    bl js_get
    cbz rax, 2f
    ldrb t0w, [rax]
    cmp t0w, #'n'
    b.eq 2f
    mov rbx, rax
    mov rsi, rax
    LA rdi, em_vfloat
    bl js_is_str
    b.eq 2f
    mov rsi, rbx
    LA rdi, em_vb64
    bl js_is_str
    LA rbx, em_m_fmt
    b.ne .Lem_no
    mov t0, #1                      // the vectors as base64 of their floats
    str t0, [sp, #16]
2:  adrp t0, dn_v+V_D*8             // dimensions: a beginning of the vector, scaled again (a
    ldr rax, [t0, :lo12:dn_v+V_D*8]
    adrp t0, em_dim                 // model has to be trained for that: its card says so)
    str rax, [t0, :lo12:em_dim]
    mov rsi, r12
    LA rdi, em_kdim
    bl js_get
    cbz rax, 3f
    ldrb t0w, [rax]
    cmp t0w, #'n'
    b.eq 3f
    LA rbx, em_m_dim
    ldrb t0w, [rax]
    bfi rcx, t0, #0, #8
    sub t0w, ecx, #'0'
    bfi rcx, t0, #0, #8
    uxtb t0w, ecx
    cmp t0w, #9
    b.hi .Lem_no
    mov rsi, rax
    bl em_whole
    sub rax, rax, #1
    adrp t1, dn_v+V_D*8
    ldr t0, [t1, :lo12:dn_v+V_D*8]
    cmp rax, t0
    b.hs .Lem_no
    add rax, rax, #1
    adrp t0, em_dim
    str rax, [t0, :lo12:em_dim]
3:  mov rsi, r12                    // input: a string or an array of numbers, or an array of these
    LA rdi, em_kinput
    bl js_get
    LA rbx, em_m_in
    cbz rax, .Lem_no
    mov r13, rax                    // the text in work
    mov r14d, #0                    // 1: of an array
    ldrb t0w, [rax]
    cmp t0w, #'"'
    b.eq 4f
    ldrb t0w, [rax]
    cmp t0w, #'['
    b.ne .Lem_no
    mov rsi, rax
    bl js_first
    cbz rax, .Lem_no
    ldrb t0w, [rax]
    cmp t0w, #'"'
    b.eq 31f
    ldrb t0w, [rax]
    cmp t0w, #'['
    b.ne 4f                         // numbers: r13 is their array (.Lem_ids looks at each)
31: mov r13, rax
    mov r14d, #1
4:  mov r15d, #0                    // texts done
    mov r12d, #0                    // their tokens
    LA rsi, em_j3
    bl rb_cstr
5:  sub sp, sp, #16                 // has the client left?  Then the rest is not computed.
    adrp t0, cfd
    ldr rdi, [t0, :lo12:cfd]
    mov rsi, sp
    mov edx, #1
    mov r10d, #0x42                 // MSG_PEEK | MSG_DONTWAIT
    mov r8d, #0
    mov r9d, #0
    SYSCALL SYS_recvfrom
    add sp, sp, #16
    cmp rax, #0                     // as client_check of http.s: bytes, or none yet (-11), mean it
    b.gt 51f                        // is there
    cmn rax, #11
    b.eq 51f
    add sp, sp, #32
    POP x30
    b rb_reset
51: LA rbx, em_m_in
    ldrb t0w, [r13]
    cmp t0w, #'['
    b.eq .Lem_ids
    ldrb t0w, [r13]
    cmp t0w, #'"'
    b.ne .Lem_no
    mov rsi, r13
    adrp t0, em_text
    ldr rdi, [t0, :lo12:em_text]
    bl js_str                       // rdi = the end of the text
    adrp t0, em_text
    ldr rsi, [t0, :lo12:em_text]
    mov rdx, rdi
    sub rdx, rdx, rsi
    adrp t0, em_ids
    ldr rdi, [t0, :lo12:em_ids]
    adrp t0, em_most
    ldr rcx, [t0, :lo12:em_most]
    add rcx, rcx, #1                // (one more than may be: a text that is too long shows)
    bl tok_encode
    adrp t0, em_ids
    ldr rdi, [t0, :lo12:em_ids]
    adrp t0, em_eos
    ldr rcx, [t0, :lo12:em_eos]
    cmn rcx, #1
    b.eq 6f
    str ecx, [rdi, rax, lsl #2]
    add rax, rax, #1
    b 6f
.Lem_ids:
                                    // the tokens of the array r13
    mov rsi, r13
    bl js_first
    cbz rax, .Lem_no
    mov ebp, #0                     // how many
52: ldrb t0w, [rax]
    bfi rcx, t0, #0, #8
    sub t0w, ecx, #'0'
    bfi rcx, t0, #0, #8
    uxtb t0w, ecx
    cmp t0w, #9
    b.hi .Lem_no
    PUSH rax
    mov rsi, rax
    bl em_whole
    POP rsi
    LA rbx, em_m_id
    adrp t1, dn_dim+DM_V*8
    ldr t0, [t1, :lo12:dn_dim+DM_V*8]
    cmp rax, t0
    b.hs .Lem_no
    LA rbx, em_m_ctx
    adrp t1, em_most
    ldr t0, [t1, :lo12:em_most]
    cmp rbp, t0
    b.hs .Lem_no
    adrp t0, em_ids
    ldr rdi, [t0, :lo12:em_ids]
    str eax, [rdi, rbp, lsl #2]
    add rbp, rbp, #1
    LA rbx, em_m_in
    bl js_next
    cbnz rax, 52b
    mov rax, rbp
6:  LA rbx, em_m_none
    cbz rax, .Lem_no
    LA rbx, em_m_ctx
    adrp t1, em_most
    ldr t0, [t1, :lo12:em_most]
    cmp rax, t0
    b.hi .Lem_no
    add r12, r12, rax
    mov rsi, rax
    bl em_run
    LA rbx, em_m_nan
    cbz rax, .Lem_no
    PUSH rax
    LA rbx, em_m_many               // room for this vector and the end of the answer?
    adrp t0, em_dim
    ldr rax, [t0, :lo12:em_dim]
    mov t0, #14
    mul rax, rax, t0
    add rax, rax, #397312
    adrp t1, rb_p
    ldr t0, [t1, :lo12:rb_p]
    add rax, rax, t0
    adrp t1, rbuf
    ldr t0, [t1, :lo12:rbuf]
    sub rax, rax, t0
    mov t0, #EM_RSP
    cmp rax, t0
    POP rax
    b.hi .Lem_no
    PUSH rax
    cbz r15, 7f
    adrp t0, rb_p
    ldr rdi, [t0, :lo12:rb_p]
    mov t0w, #','
    strb t0w, [rdi]
    adrp t1, rb_p
    ldr t0, [t1, :lo12:rb_p]
    add t0, t0, #1
    adrp t2, rb_p
    str t0, [t2, :lo12:rb_p]
7:  LA rsi, em_j4
    bl rb_cstr
    mov rax, r15
    bl rb_u64
    POP rbx                         // the vector
    ldr t0, [sp, #16]
    cbnz t0, 82f
    LA rsi, em_j5
    bl rb_cstr
    mov ebp, #0
8:  adrp t0, rb_p
    ldr rdi, [t0, :lo12:rb_p]
    cbz rbp, 81f
    mov t0w, #','
    strb t0w, [rdi]
    add rdi, rdi, #1
81: ldr s31, [rbx, rbp, lsl #2]
    fcvt d0, s31
    bl em_num
    adrp t0, rb_p
    str rdi, [t0, :lo12:rb_p]
    add rbp, rbp, #1
    adrp t1, em_dim
    ldr t0, [t1, :lo12:em_dim]
    cmp rbp, t0
    b.lo 8b
    LA rsi, em_j6
    bl rb_cstr
    b 86f
82: LA rsi, em_j5b                  // base64 of the floats as they lie in memory: three bytes
    bl rb_cstr                      // are four characters, and "=" fills the last four
    adrp t0, rb_p
    ldr rdi, [t0, :lo12:rb_p]
    adrp t0, em_dim
    ldr rcx, [t0, :lo12:em_dim]
    lsl rcx, rcx, #2                // bytes left
    LA r8, em_b64
83: cmp rcx, #3
    b.lo 84f
    ldrb eax, [rbx]
    lsl eax, eax, #8
    ldrb t0w, [rbx, #1]
    bfi eax, t0w, #0, #8
    lsl eax, eax, #8
    ldrb t0w, [rbx, #2]
    bfi eax, t0w, #0, #8
    mov edx, eax
    lsr edx, edx, #18
    ldrb edx, [r8, rdx]
    strb edx, [rdi]
    mov edx, eax
    lsr edx, edx, #12
    and edx, edx, #63
    ldrb edx, [r8, rdx]
    strb edx, [rdi, #1]
    mov edx, eax
    lsr edx, edx, #6
    and edx, edx, #63
    ldrb t0w, [r8, rdx]
    bfi rdx, t0, #0, #8
    strb edx, [rdi, #2]
    and eax, eax, #63
    ldrb t0w, [r8, rax]
    bfi rax, t0, #0, #8
    strb eax, [rdi, #3]
    add rbx, rbx, #3
    add rdi, rdi, #4
    sub rcx, rcx, #3
    b 83b
84: cbz rcx, 85f
    ldrb eax, [rbx]                 // one byte or two are left
    lsl eax, eax, #16
    cmp rcx, #2
    b.lo 841f
    ldrb edx, [rbx, #1]
    lsl edx, edx, #8
    orr eax, eax, edx
841:
    mov edx, eax
    lsr edx, edx, #18
    ldrb edx, [r8, rdx]
    strb edx, [rdi]
    mov edx, eax
    lsr edx, edx, #12
    and edx, edx, #63
    ldrb t0w, [r8, rdx]
    bfi rdx, t0, #0, #8
    strb edx, [rdi, #1]
    mov t0w, #'='
    strb t0w, [rdi, #2]
    cmp rcx, #2
    b.lo 842f
    lsr eax, eax, #6
    and eax, eax, #63
    ldrb t0w, [r8, rax]
    bfi rax, t0, #0, #8
    strb eax, [rdi, #2]
842:
    mov t0w, #'='
    strb t0w, [rdi, #3]
    add rdi, rdi, #4
85: adrp t0, rb_p
    str rdi, [t0, :lo12:rb_p]
    LA rsi, em_j6b
    bl rb_cstr
86: add r15, r15, #1
    cbz r14, 10f
    mov rsi, r13
    bl js_next
    mov r13, rax
    cbnz rax, 5b
10: LA rsi, em_j7
    bl rb_cstr
    bl em_name
    LA rsi, em_j8
    bl rb_cstr
    mov rax, r12
    bl rb_u64
    LA rsi, em_j9
    bl rb_cstr
    mov rax, r12
    bl rb_u64
    LA rsi, em_j10
    bl rb_cstr
    LA rdi, st_200
    bl http_reply
    bl rb_reset                     // the line on stderr
    LA rsi, em_l1
    bl rb_cstr
    mov rax, r15
    bl rb_u64
    LA rsi, em_l2
    bl rb_cstr
    mov rax, r12
    bl rb_u64
    LA rsi, em_l3
    bl rb_cstr
    adrp t0, em_kept
    ldr rax, [t0, :lo12:em_kept]
    bl rb_u64
    LA rsi, em_l3b
    bl rb_cstr
    bl now_ms
    POP rcx
    add sp, sp, #16
    sub rax, rax, rcx
    bl rb_u64
    LA rsi, em_l4
    bl rb_cstr
    mov edi, #2
    adrp t0, rbuf
    ldr rsi, [t0, :lo12:rbuf]
    adrp t0, rb_p
    ldr rdx, [t0, :lo12:rb_p]
    sub rdx, rdx, rsi
    SYSCALL SYS_write
    POP x30
    b rb_reset
.Lem_no:
                                    // rbx = what is wrong
    add sp, sp, #32
    bl rb_reset
    LA rsi, em_je1
    bl rb_cstr
    mov rsi, rbx
    bl rb_cstr
    LA rsi, em_je2
    LA rdi, st_400
    b .Lem_say

# The number at rsi, which begins with a digit -> rax, or -1 when it is no whole number
# below 2^53.  Clobbers rcx, rdx, rsi, r8, xmm0, xmm1, xmm2, xmm3.
em_whole:
    PUSH x30
    bl js_num
    F2I fcvtzs, rax, d0, t0, t1     // (2^63 for one that does not fit, which is no number below)
    scvtf d1, rax
    fcmp d0, d1
    b.vs 199f
    b.ne 1f
199:
    b.vs 1f
    mov rcx, rax
    lsr rcx, rcx, #53
    cmp rcx, #0
    b.eq 2f
1:  mov rax, #-1
2:  POP x30
    ret

# rsi = the logits of a token -> rdx = the most likely next one, of equal ones the first.
# Clobbers rax, rcx, xmm0, xmm1.
dn_best:
    adrp t0, dn_dim+DM_V*8
    ldr rcx, [t0, :lo12:dn_dim+DM_V*8]
    ldr s0, [rsi]
    mov edx, #0
    mov eax, #1
1:  cmp rax, rcx
    b.hs 3f
    ldr s1, [rsi, rax, lsl #2]
    fcmp s1, s0
    b.le 2f
    mov v0.16b, v1.16b
    mov rdx, rax
2:  add rax, rax, #1
    b 1b
3:  ret

# A text is read as many tokens at a time as there may be, unless the line has -b: then
# batch_n stays, 1 too.  Clobbers no general register.
dn_whole:
    adrp t1, dn_opts
    ldr t0w, [t1, :lo12:dn_opts]
    tbnz t0w, #1, 1f
    mov t0, #TMAX
    adrp t1, batch_n
    str t0, [t1, :lo12:batch_n]
1:  ret

# `inferasm gen <n> <text> <files...>`, from dn_check: at most n tokens after a text, the
# most likely one every time, and behind them the text they stand for.  The text gets no
# chat template, and the names of special tokens in it are text.  Does not return.
dn_gen:
    LA t1, lora_count
    ldr t0, [t1]
    cmp t0, #0
    LA rsi, de_lora
    b.eq 199f
    POP x30
    b die
199:
    bl dn_first
    mov rbx, rax                    // the token before the text, -1 = none
    ldr rsi, [rbp, #16]
    bl parse_u64
    mov r13, rax                    // r13 = tokens to generate
    cmp rax, #1048576
    b.hi .Ldn_ctx
    ldr rsi, [rbp, #24]
    mov edx, #0
1:  ldrb t0w, [rsi, rdx]
    cbz t0w, 2f
    add rdx, rdx, #1
    b 1b
2:  PUSH rsi
    PUSH rdx
    add rdi, rdx, r13               // a token has a byte at the least
    add rdi, rdi, #2
    lsl rdi, rdi, #2
    bl alloc
    POP rdx
    POP rsi
    mov r14, rax                    // r14 = the ids
    mov rdi, rax
    cmn rbx, #1
    b.eq 3f
    str ebx, [rdi]
    add rdi, rdi, #4
3:  add rcx, rdx, #1
    bl tok_encode
    mov r12, rax
    cmn rbx, #1
    b.eq 4f
    add r12, r12, #1
4:  cmp r12, #0                     // r12 = the tokens of the text
    LA rsi, de_none
    b.ne 199f
    POP x30
    b die
199:
    add rax, r12, r13
    cmp rax, #1048576
    b.hi .Ldn_ctx
    adrp t0, dn_ctx
    str rax, [t0, :lo12:dn_ctx]
    bl dn_whole
    PUSH r12
    PUSH r13
    PUSH r14
    bl dn_init
    bl dn_ends
    POP r14
    POP r13
    POP r12
    adrp t0, dn_v+V_CTX*8
    ldr rax, [t0, :lo12:dn_v+V_CTX*8]
    cbz rax, 6f
    adrp t1, dn_ctx
    ldr t0, [t1, :lo12:dn_ctx]
    cmp t0, rax
    b.hi .Ldn_ctx
6:  mov t0, #-1
    adrp t1, dn_fd
    str t0, [t1, :lo12:dn_fd]
    mov t0, #1                      // dn_batch computes no logits: dn_last does, for one token
    adrp t1, em_on
    str t0, [t1, :lo12:em_on]
    mov rbx, r14
7:  mov rdi, rbx                    // the text, a batch at a time
    adrp t0, batch_n
    ldr rsi, [t0, :lo12:batch_n]
    cmp rsi, r12
    csel rsi, r12, rsi, hi
    sub r12, r12, rsi
    add rbx, rbx, rsi, lsl #2
    bl dn_batch
    cbnz r12, 7b
    mov r14, rbx                    // r14 = the first new token, rbx = behind the last
8:  cbz r13, 10f
    bl dn_last
    adrp t0, dn_lg
    ldr rsi, [t0, :lo12:dn_lg]
    bl dn_best
    str edx, [rbx]
    mov r12, rdx
    mov rax, rdx
    bl out_u64
    mov t0w, #' '
    bfi rax, t0, #0, #8
    bl out_char
    bl out_flush
    LA rsi, gn_end                  // an end of the text?  It is printed, not said
    adrp t0, gn_nend
    ldr rcx, [t0, :lo12:gn_nend]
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
    mov esi, #1
    bl dn_batch
    b 8b
10: mov t0w, #10
    bfi rax, t0, #0, #8
    bl out_char
11: cmp r14, rbx
    b.hs 12f
    ldr edi, [r14]
    add r14, r14, #4
    LA t1, tok_n                    // (the matrix may have more rows than there are tokens)
    ldr t0, [t1]
    cmp rdi, t0
    b.hs 11b
    bl tok_piece
    mov rsi, rax
    bl out_bytes
    b 11b
12: mov t0w, #10
    bfi rax, t0, #0, #8
    bl out_char
    POP x30
    b exit_ok

# The logits of the last token of the batch before, which computed none, to dn_lg.
# Clobbers all caller-saved registers.
dn_last:
    PUSH x30
    adrp t0, dn_t
    ldr rsi, [t0, :lo12:dn_t]
    sub rsi, rsi, #1
    adrp t1, dn_st
    ldr t0, [t1, :lo12:dn_st]
    mul rsi, rsi, t0
    adrp t1, dn_x
    ldr t0, [t1, :lo12:dn_x]
    add rsi, rsi, t0
    mov t0, #1
    adrp t1, dn_t
    str t0, [t1, :lo12:dn_t]
    adrp t0, dn_gt+G_OUT*8
    ldr rdi, [t0, :lo12:dn_gt+G_OUT*8]
    adrp t0, dn_lg
    ldr rdx, [t0, :lo12:dn_lg]
    bl dn_mul

# The logits of all tokens of the batch at dn_lg by the scale of the file, where it has one.
# Clobbers rax, rcx, rdx, rsi, ymm0, ymm1.
    POP x30
dn_lscale:
    adrp t1, dn_isc
    ldr t0w, [t1, :lo12:dn_isc]
    cbz t0w, 9f
    LA t0, dn_isc
    ld1r {v1.4s}, [t0]
    mov v17.16b, v1.16b
    adrp t0, dn_dim+DM_V*8
    ldr rcx, [t0, :lo12:dn_dim+DM_V*8]
    adrp t1, dn_t
    ldr t0, [t1, :lo12:dn_t]
    mul rcx, rcx, t0
    adrp t0, dn_lg
    ldr rsi, [t0, :lo12:dn_lg]
    mov rdx, rcx
    and rdx, rdx, #0xfffffffffffffff8
    mov eax, #0
1:  cmp rax, rdx
    b.hs 2f
    add t0, rsi, rax, lsl #2
    ldp q31, q30, [t0]
    fmul v0.4s, v1.4s, v31.4s
    fmul v16.4s, v17.4s, v30.4s
    add t0, rsi, rax, lsl #2
    stp q0, q16, [t0]
    add rax, rax, #8
    b 1b
2:  cmp rax, rcx
    b.hs 9f
    ldr s31, [rsi, rax, lsl #2]
    fmul s0, s1, s31
    str s0, [rsi, rax, lsl #2]
    add rax, rax, #1
    b 2b
9:  ret

# Does the file put a token before every text?  Its key says so; without one a "llama-bpe",
# a "falcon3", a "tekken" and an SPM file does and no other (as llama.cpp has it).  -> eax = 1 or 0.
# Clobbers rcx, rdx, rsi, rdi, r8, r9.
dn_adds_bos:
    PUSH x30
    LA rsi, dm_kabos
    bl find_kv
    cbz rax, 1f
    ldr t0w, [rax, #K_TYPE]         // a bool
    cmp t0w, #7
    b.ne 1f
    ldr rax, [rax, #K_VAL]
    ldrb t0w, [rax]
    cmp t0w, #0
    cset eax, ne
    POP x30
    ret
1:  mov eax, #0
    LA t1, tk_kind
    ldr t0, [t1]
    cmp t0, #TK_LLAMA
    b.eq 2f
    LA t1, tk_kind
    ldr t0, [t1]
    cmp t0, #TK_FALCON
    b.eq 2f
    LA t1, tk_kind
    ldr t0, [t1]
    cmp t0, #TK_SPM
    b.eq 2f
    LA t1, tk_kind
    ldr t0, [t1]
    cmp t0, #TK_TEKKEN
2:  cset t0w, eq
    bfi rax, t0, #0, #8
    POP x30
    ret

# rsi = a key of the metadata -> rax = the id it holds, a u32 or an i32, or -1 without one
# or for one the tokenizer does not have.  With the tokenizer SPM the token before a text is 1 and the one
# behind it 2 where the file names none (as in llama.cpp; `embed` asks for the key itself, em_end).  Clobbers rcx, rdx, rsi, rdi, r8, r9.
dn_tokid:
    PUSH x30
    PUSH rsi
    bl find_kv
    POP rsi
    cbz rax, 3f
    ldr ecx, [rax, #K_TYPE]
    sub ecx, ecx, #4
    cmp ecx, #1
    b.hi 1f
    ldr rax, [rax, #K_VAL]
    ldr eax, [rax]
    LA t1, tok_n
    ldr t0, [t1]
    cmp rax, t0
    b.lo 2f
1:  mov rax, #-1
2:  POP x30
    ret
3:  LA t1, tk_kind
    ldr t0, [t1]
    cmp t0, #TK_SPM
    b.ne 1b
    ldr ecx, [rsi, #15]             // (behind "tokenizer.ggml.")
    mov eax, #1
    movz t0w, #0x6f62               // "bos_"
    movk t0w, #0x5f73, lsl #16
    cmp ecx, t0w
    b.eq 4f
    add eax, eax, #1
    movz t0w, #0x6f65               // "eos_"
    movk t0w, #0x5f73, lsl #16
    cmp ecx, t0w
    b.ne 1b
4:  POP x30                         // (a vocabulary of the kind has the tokens of the bytes, so these two are there)
    ret

# The token before every text -> rax, -1 = none.  Stops the program when the file says
# there is one and names none.  Clobbers rcx, rdx, rsi, rdi, r8, r9.
dn_first:
    PUSH x30
    bl dn_adds_bos
    cmp eax, #0
    mov rax, #-1
    b.eq 1f
    LA rsi, dm_kbos
    bl dn_tokid
    cmn rax, #1
    LA rsi, de_bos
    b.ne 199f
    POP x30
    b die
199:
1:  POP x30
    ret

# The tokens that end a text -> gn_end, their number -> gn_nend: those the file names and
# those with a text of dm_ends.  Clobbers all caller-saved registers.
dn_ends:
    PUSH x30
    PUSH rbx
    LA rbx, dm_keos
1:  mov rsi, rbx                    // dm_keos and dm_kend, one after the other
    bl dn_tokid
    bl .Ldn_end
    bl .Ldn_skip
    b.ne 1b
    LA rbx, dm_ends
2:  mov rsi, rbx
    mov edx, #0
3:  add rdx, rdx, #1
    ldrb t0w, [rsi, rdx]
    cbnz t0w, 3b
    bl tok_find
    bl .Ldn_end
    bl .Ldn_skip
    b.ne 2b
    POP rbx
    POP x30
    ret
.Ldn_end:
                                    // rax = one of them, or -1
    cmn rax, #1
    b.eq 1f
    adrp t0, gn_nend
    ldr rcx, [t0, :lo12:gn_nend]
    LA rdx, gn_end
    str eax, [rdx, rcx, lsl #2]
    adrp t1, gn_nend
    ldr t0, [t1, :lo12:gn_nend]
    add t0, t0, #1
    adrp t2, gn_nend
    str t0, [t2, :lo12:gn_nend]
1:  ret
.Ldn_skip:
                                    // rbx to the text behind the one at rbx: ZF = none
    add rbx, rbx, #1
    ldrb t0w, [rbx, #-1]
    cbnz t0w, .Ldn_skip
    ldrb t0w, [rbx]
    cmp t0w, #0
    ret

# Compute the next tokens.  rdi = ids (u32), rsi = how many, 1 .. TMAX, for which dn_ctx
# has room behind dn_past.  Leaves the logits of token i at dn_lg + i * vocabulary * 4
# and adds the tokens to dn_past.  Clobbers all caller-saved registers.
dn_batch:
    PUSH x30
    PUSH rbx
    PUSH rbp
    PUSH r12
    PUSH r13
    PUSH r14
    PUSH r15
    adrp t0, dn_t
    str rsi, [t0, :lo12:dn_t]
    mov rbp, rdi
    adrp t0, mv_jobno               // (blas.s: the products of a pass are numbered)
    str xzr, [t0, :lo12:mv_jobno]
    mov t0w, #-1
    adrp t1, dn_il
    str t0w, [t1, :lo12:dn_il]
    mov r12d, #0
1:  ldr r13d, [rbp, r12, lsl #2]
    adrp t1, dn_dim+DM_V*8
    ldr t0, [t1, :lo12:dn_dim+DM_V*8]
    cmp r13, t0
    b.hs .Ldn_tok
    adrp t0, dn_gt+G_EMBD*8
    ldr rbx, [t0, :lo12:dn_gt+G_EMBD*8]
    ldr edi, [rbx, #T_TYPE]
    ldr rsi, [rbx, #T_DIMS]
    bl type_row_bytes
    mul rax, rax, r13
    ldr t0, [rbx, #T_DATA]
    add rax, rax, t0
    mov rsi, rax
    ldr edi, [rbx, #T_TYPE]
    // TOK rdx, dn_h
    mov rdx, r12
    adrp t1, dn_st
    ldr t0, [t1, :lo12:dn_st]
    mul rdx, rdx, t0
    adrp t1, dn_h
    ldr t0, [t1, :lo12:dn_h]
    add rdx, rdx, t0
    ldr rcx, [rbx, #T_DIMS]
    bl dequant
    // TOK rsi, dn_h
    mov rsi, r12
    adrp t1, dn_st
    ldr t0, [t1, :lo12:dn_st]
    mul rsi, rsi, t0
    adrp t1, dn_h
    ldr t0, [t1, :lo12:dn_h]
    add rsi, rsi, t0
    adrp t0, dn_v+V_SE*8
    ldr s1, [t0, :lo12:dn_v+V_SE*8]
    bl dn_scale
    bl dn_angle
    add r12, r12, #1
    adrp t1, dn_t
    ldr t0, [t1, :lo12:dn_t]
    cmp r12, t0
    b.lo 1b
    LA rdi, dd_embd
    adrp t0, dn_h
    ldr rsi, [t0, :lo12:dn_h]
    bl dn_dump
    mov r13d, #0
    LA rbx, dn_lt                   // rbx = the tensors of the block
2:  adrp t0, dn_il
    str r13d, [t0, :lo12:dn_il]
    bl dn_attn
    bl dn_ffn
    LA rdi, dd_last
    adrp t0, dn_h
    ldr rsi, [t0, :lo12:dn_h]
    bl dn_dump
    add rbx, rbx, #(1 << L_SHIFT)
    add r13, r13, #1
    adrp t1, dn_v+V_NB*8
    ldr t0, [t1, :lo12:dn_v+V_NB*8]
    cmp r13, t0
    b.lo 2b
    mov t0w, #-1
    adrp t1, dn_il
    str t0w, [t1, :lo12:dn_il]
    adrp t0, dn_gt+G_ONORM*8
    ldr r8, [t0, :lo12:dn_gt+G_ONORM*8]
    bl dn_norms
    adrp t1, em_on                  // an embedding is read off the norm: no logits
    ldr t0, [t1, :lo12:em_on]
    cbnz t0, 4f
    adrp t0, dn_gt+G_OUT*8
    ldr rdi, [t0, :lo12:dn_gt+G_OUT*8]
    adrp t0, dn_x
    ldr rsi, [t0, :lo12:dn_x]
    adrp t0, dn_lg
    ldr rdx, [t0, :lo12:dn_lg]
    adrp t0, dn_dim+DM_V*8
    ldr rcx, [t0, :lo12:dn_dim+DM_V*8]
    lsl rcx, rcx, #2
    bl dn_mul
    bl dn_lscale
    mov r12d, #0
3:  adrp t0, dn_dim+DM_V*8
    ldr rdx, [t0, :lo12:dn_dim+DM_V*8]
    mov rsi, rdx
    mul rsi, rsi, r12
    lsl rsi, rsi, #2
    adrp t1, dn_lg
    ldr t0, [t1, :lo12:dn_lg]
    add rsi, rsi, t0
    LA rdi, dd_logits
    bl dn_record
    add r12, r12, #1
    adrp t1, dn_t
    ldr t0, [t1, :lo12:dn_t]
    cmp r12, t0
    b.lo 3b
4:  adrp t0, dn_t
    ldr rax, [t0, :lo12:dn_t]
    adrp t1, dn_past
    ldr t0, [t1, :lo12:dn_past]
    add t0, t0, rax
    adrp t2, dn_past
    str t0, [t2, :lo12:dn_past]
    POP r15
    POP r14
    POP r13
    POP r12
    POP rbp
    POP rbx
    POP x30
    ret
.Ldn_tok:
    LA rsi, de_tok
    POP x30
    b die

# cos and sin of the angles of token r12 (its pairs of cos, then those of sin).  The angle
# is formed and brought into one turn in f64: as f32 it would be 0.004 off at 100,000.
# Clobbers rax, rcx, rdx, rsi, rdi, xmm0-xmm7.
dn_angle:
    PUSH x30
    PUSH rbx
    PUSH r14
    PUSH r15
    // TOK r15, dn_cs
    mov r15, r12
    adrp t1, dn_st
    ldr t0, [t1, :lo12:dn_st]
    mul r15, r15, t0
    adrp t1, dn_cs
    ldr t0, [t1, :lo12:dn_cs]
    add r15, r15, t0
    adrp t0, dn_past
    ldr rax, [t0, :lo12:dn_past]
    add rax, rax, r12
    scvtf d7, rax
    adrp t0, dn_inv
    ldr r14, [t0, :lo12:dn_inv]
    mov ebx, #0
1:  ldr d31, [r14, rbx, lsl #3]
    fmul d0, d7, d31
    adrp t0, dc_i2pi
    ldr d31, [t0, :lo12:dc_i2pi]
    fmul d1, d0, d31
    frintm d1, d1                   // down
    adrp t0, dc_2pi
    ldr d31, [t0, :lo12:dc_2pi]
    fmul d1, d1, d31
    fsub d0, d0, d1
    fcvt s0, d0
    bl sincos
    adrp t0, dn_dim+DM_R*8
    ldr rcx, [t0, :lo12:dn_dim+DM_R*8]
    add rcx, r15, rcx, lsl #2
    str s1, [r15, rbx, lsl #2]
    str s0, [rcx, rbx, lsl #2]
    add rbx, rbx, #1
    adrp t1, dn_dim+DM_R*8
    ldr t0, [t1, :lo12:dn_dim+DM_R*8]
    cmp rbx, t0
    b.lo 1b
    POP r15
    POP r14
    POP rbx
    POP x30
    ret

# The RMS norm of the stream of every token into dn_x, with the weights r8.
# Clobbers all caller-saved registers, rbx and r12.
dn_norms:
    adrp t0, dn_nw
    str r8, [t0, :lo12:dn_nw]
    LA rdi, 1f
    b dn_each
1:
    // TOK rsi, dn_h
    mov rsi, r12
    adrp t1, dn_st
    ldr t0, [t1, :lo12:dn_st]
    mul rsi, rsi, t0
    adrp t1, dn_h
    ldr t0, [t1, :lo12:dn_h]
    add rsi, rsi, t0
    // TOK rdx, dn_x
    mov rdx, r12
    adrp t1, dn_st
    ldr t0, [t1, :lo12:dn_st]
    mul rdx, rdx, t0
    adrp t1, dn_x
    ldr t0, [t1, :lo12:dn_x]
    add rdx, rdx, t0
    adrp t0, dn_v+V_D*8
    ldr rcx, [t0, :lo12:dn_v+V_D*8]
    adrp t0, dn_nw
    ldr r8, [t0, :lo12:dn_nw]
    adrp t0, dn_v+V_EPS*8
    ldr s0, [t0, :lo12:dn_v+V_EPS*8]
    b rms_norm

# x[i] += y[i].  rsi = x, rdx = y, rcx = n, a multiple of 8.  Clobbers rcx, rdx, rsi, ymm0.
dn_add:
1:  ldp q0, q16, [rsi]
    ldp q31, q30, [rdx]
    fadd v0.4s, v0.4s, v31.4s
    fadd v16.4s, v16.4s, v30.4s
    stp q0, q16, [rsi]
    add rsi, rsi, #32
    add rdx, rdx, #32
    subs rcx, rcx, #8
    b.hi 1b
    ret

# The stream-wide vector rsi times xmm1, which is 0 for "no scale".  Clobbers rax, rcx,
# ymm0, ymm1.
dn_scale:
    adrp t0, dn_v+V_D*8
    ldr rcx, [t0, :lo12:dn_v+V_D*8]
dn_scale2:
                                    // the same for rcx values, a multiple of 8
    fmov eax, s1
    cbz eax, 2f
    dup v1.4s, v1.s[0]
    mov v17.16b, v1.16b
    mov eax, #0
1:  add t0, rsi, rax, lsl #2
    ldp q31, q30, [t0]
    fmul v0.4s, v1.4s, v31.4s
    fmul v16.4s, v17.4s, v30.4s
    add t0, rsi, rax, lsl #2
    stp q0, q16, [t0]
    add rax, rax, #8
    cmp rax, rcx
    b.lo 1b
2:  ret

# What a half adds, dn_x of every token: by the scale of the file, to the dump under the
# name rdi, and to the stream.  Clobbers all caller-saved registers, rbx and r12.
dn_out:
    PUSH x30
    PUSH rdi
    adrp t1, dn_v+V_SR*8
    ldr t0w, [t1, :lo12:dn_v+V_SR*8]
    cbz t0w, 1f
    LA rdi, 2f
    bl dn_each
1:  POP rdi
    adrp t0, dn_x
    ldr rsi, [t0, :lo12:dn_x]
    bl dn_dump
    b dn_adds
2:
    // TOK rsi, dn_x
    mov rsi, r12
    adrp t1, dn_st
    ldr t0, [t1, :lo12:dn_st]
    mul rsi, rsi, t0
    adrp t1, dn_x
    ldr t0, [t1, :lo12:dn_x]
    add rsi, rsi, t0
    adrp t0, dn_v+V_SR*8
    ldr s1, [t0, :lo12:dn_v+V_SR*8]
    b dn_scale

# dn_x of every token to its stream.  Clobbers all caller-saved registers, rbx and r12.
dn_adds:
    LA rdi, 1f
    POP x30
    b dn_each
1:
    // TOK rsi, dn_h
    mov rsi, r12
    adrp t1, dn_st
    ldr t0, [t1, :lo12:dn_st]
    mul rsi, rsi, t0
    adrp t1, dn_h
    ldr t0, [t1, :lo12:dn_h]
    add rsi, rsi, t0
    // TOK rdx, dn_x
    mov rdx, r12
    adrp t1, dn_st
    ldr t0, [t1, :lo12:dn_st]
    mul rdx, rdx, t0
    adrp t1, dn_x
    ldr t0, [t1, :lo12:dn_x]
    add rdx, rdx, t0
    adrp t0, dn_v+V_D*8
    ldr rcx, [t0, :lo12:dn_v+V_D*8]
    b dn_add

# The attention half of the block rbx: dn_h += attention(norm(dn_h)).
# Keeps rbx, rbp, r13.  Clobbers the other registers.
dn_attn:
    PUSH x30
    PUSH r13
    PUSH rbx
    adrp t0, dn_lcur
    str rbx, [t0, :lo12:dn_lcur]
    ldr r8, [rbx]
    bl dn_norms
    ldr rbx, [sp]
    bl dl_sort                      // (zzdnlin.s)
    cmp eax, #1
    b.hi dl_linear                  // goes on at dn_aout
    mov r13d, eax                   // r13 = 1: with a gate
    ldr rdi, [rbx, #(L_Q*8)]
    adrp t0, dn_x
    ldr rsi, [t0, :lo12:dn_x]
    adrp t0, dn_q
    ldr rdx, [t0, :lo12:dn_q]
    adrp t0, dn_st
    ldr rcx, [t0, :lo12:dn_st]
    bl dn_mul
    ldr rdi, [rbx, #(L_K*8)]
    adrp t0, dn_x
    ldr rsi, [t0, :lo12:dn_x]
    adrp t0, dn_k
    ldr rdx, [t0, :lo12:dn_k]
    adrp t0, dn_st
    ldr rcx, [t0, :lo12:dn_st]
    bl dn_mul_same
    ldr rdi, [rbx, #(L_V*8)]
    adrp t0, dn_x
    ldr rsi, [t0, :lo12:dn_x]
    adrp t0, dn_val
    ldr rdx, [t0, :lo12:dn_val]
    adrp t0, dn_st
    ldr rcx, [t0, :lo12:dn_st]
    bl dn_mul_same
    LA rdi, dn_qkv
    LA rax, dl_qkv
    cmp r13d, #0
    csel rdi, rax, rdi, ne
    bl dn_each
    LA rdi, dn_ajob
    bl pool_run
    cbz r13d, dn_aout
    LA rdi, dl_gate
    bl dn_each
# What the heads have read, in dn_o, to the stream.  Entered by a jump (dl_linear too) with rbx, the
# block, and r13 of dn_attn's caller on the stack; returns to that caller.
dn_aout:
    ldr rbx, [sp]
    ldr rdi, [rbx, #(L_O*8)]
    adrp t0, dn_o
    ldr rsi, [t0, :lo12:dn_o]
    adrp t0, dn_x
    ldr rdx, [t0, :lo12:dn_x]
    adrp t0, dn_st
    ldr rcx, [t0, :lo12:dn_st]
    bl dn_mul
    LA rdi, dd_attn
    bl dn_out
    POP rbx
    POP r13
    POP x30
    ret

# dn_each: the heads of token r12, of the block rbx, and those of k and v into the caches,
# where a head has all its cells one after the other, as half floats.
# Of the general registers it clobbers rax, rcx, rdx, rsi, r8, r9, r10, r11, r13, r14, r15.
dn_qkv:
    PUSH x30
    // TOK rsi, dn_q
    mov rsi, r12
    adrp t1, dn_st
    ldr t0, [t1, :lo12:dn_st]
    mul rsi, rsi, t0
    adrp t1, dn_q
    ldr t0, [t1, :lo12:dn_q]
    add rsi, rsi, t0
    ldr rdx, [rbx, #(L_QB*8)]
    ldr r15, [rbx, #(L_QN*8)]
    adrp t0, dn_v+V_H*8
    ldr r14, [t0, :lo12:dn_v+V_H*8]
    adrp t0, dn_dim+DM_Q*8
    ldr rcx, [t0, :lo12:dn_dim+DM_Q*8]
    bl dn_heads
    adrp t1, dn_v+V_TS*8
    ldr t0w, [t1, :lo12:dn_v+V_TS*8]
    cbz t0w, 3f
    adrp t0, dn_past                // q grows with the position: by V_TS log(1 + how many times
    ldr rax, [t0, :lo12:dn_past]
    add rax, rax, r12               // V_YO tokens stand before it)
    mov edx, #0
    adrp t1, dn_v+V_YO*8
    ldr t0, [t1, :lo12:dn_v+V_YO*8]
    udiv rax, rax, t0
    cbz rax, 3f
    add rax, rax, #1
    scvtf d0, rax
    bl dn_log
    adrp t0, dn_v+V_TS*8
    ldr s31, [t0, :lo12:dn_v+V_TS*8]
    fcvt d1, s31
    fmul d1, d1, d0
    adrp t0, dc_one
    ldr s31, [t0, :lo12:dc_one]
    fcvt d0, s31
    fadd d1, d1, d0
    fcvt s1, d1
    // TOK rsi, dn_q
    mov rsi, r12
    adrp t1, dn_st
    ldr t0, [t1, :lo12:dn_st]
    mul rsi, rsi, t0
    adrp t1, dn_q
    ldr t0, [t1, :lo12:dn_q]
    add rsi, rsi, t0
    adrp t0, dn_dim+DM_Q*8
    ldr rcx, [t0, :lo12:dn_dim+DM_Q*8]
    bl dn_scale2
3:
    // TOK rsi, dn_k
    mov rsi, r12
    adrp t1, dn_st
    ldr t0, [t1, :lo12:dn_st]
    mul rsi, rsi, t0
    adrp t1, dn_k
    ldr t0, [t1, :lo12:dn_k]
    add rsi, rsi, t0
    ldr rdx, [rbx, #(L_KB*8)]
    ldr r15, [rbx, #(L_KN*8)]
    adrp t0, dn_v+V_KV*8
    ldr r14, [t0, :lo12:dn_v+V_KV*8]
    adrp t0, dn_dim+DM_K*8
    ldr rcx, [t0, :lo12:dn_dim+DM_K*8]
    bl dn_heads
    ldr rdx, [rbx, #(L_VB*8)]
    cbz rdx, 2f
    // TOK rsi, dn_val
    mov rsi, r12
    adrp t1, dn_st
    ldr t0, [t1, :lo12:dn_st]
    mul rsi, rsi, t0
    adrp t1, dn_val
    ldr t0, [t1, :lo12:dn_val]
    add rsi, rsi, t0
    adrp t0, dn_dim+DM_K*8
    ldr rcx, [t0, :lo12:dn_dim+DM_K*8]
    bl dn_add
2:  adrp t0, dn_dim+DM_H*8
    ldr rcx, [t0, :lo12:dn_dim+DM_H*8]
    adrp t0, dn_past
    ldr r8, [t0, :lo12:dn_past]
    add r8, r8, r12
    mul r8, r8, rcx
    add r8, r8, r8                  // r8 = the cell in the caches of a head
    adrp t0, dn_ctx
    ldr r9, [t0, :lo12:dn_ctx]
    mul r9, r9, rcx
    add r9, r9, r9                  // r9 = the size of those
    // TOK rsi, dn_k
    mov rsi, r12
    adrp t1, dn_st
    ldr t0, [t1, :lo12:dn_st]
    mul rsi, rsi, t0
    adrp t1, dn_k
    ldr t0, [t1, :lo12:dn_k]
    add rsi, rsi, t0
    // TOK rdx, dn_val
    mov rdx, r12
    adrp t1, dn_st
    ldr t0, [t1, :lo12:dn_st]
    mul rdx, rdx, t0
    adrp t1, dn_val
    ldr t0, [t1, :lo12:dn_val]
    add rdx, rdx, t0
    ldr r10, [rbx, #(L_CK*8)]
    add r10, r10, r8
    ldr r11, [rbx, #(L_CV*8)]
    add r11, r11, r8
    adrp t0, dn_v+V_KV*8
    ldr r14, [t0, :lo12:dn_v+V_KV*8]
3:  mov eax, #0
4:  add t0, rsi, rax, lsl #2
    ldp q0, q16, [t0]
    add t0, rdx, rax, lsl #2
    ldp q1, q17, [t0]
    fcvtn v31.4h, v0.4s
    fcvtn2 v31.8h, v16.4s
    mov v0.16b, v31.16b
    fcvtn v31.4h, v1.4s
    fcvtn2 v31.8h, v17.4s
    mov v1.16b, v31.16b
    add t0, r10, rax, lsl #1
    str q0, [t0]
    add t0, r11, rax, lsl #1
    str q1, [t0]
    add rax, rax, #8
    cmp rax, rcx
    b.lo 4b
    add rsi, rsi, rcx, lsl #2
    add rdx, rdx, rcx, lsl #2
    add r10, r10, r9
    add r11, r11, r9
    subs r14, r14, #1
    b.ne 3b
    POP x30
    ret

# The heads of q or k of token r12: the bias, the norm, the rotation.  rsi = the values,
# rcx = how many, rdx = the bias or 0, r15 = the weights of the norm or 0, r14 = heads.
# Clobbers rax, rcx, rdx, rsi, rdi, r8, r9, r13, r14, ymm0-ymm5.
dn_heads:
    PUSH x30
    mov r13, rsi
    cbz rdx, 1f
    bl dn_add
1:  cbz r15, 2f
    mov rsi, r13
    mov rdx, r13
    adrp t0, dn_dim+DM_H*8
    ldr rcx, [t0, :lo12:dn_dim+DM_H*8]
    mov r8, r15
    adrp t0, dn_v+V_EPS*8
    ldr s0, [t0, :lo12:dn_v+V_EPS*8]
    bl rms_norm
2:  adrp t1, dn_fl
    ldrb t0w, [t1, :lo12:dn_fl]
    tbz t0w, #3, 21f
    adrp t0, dn_il                  // (r13 = the head)
    ldr eax, [t0, :lo12:dn_il]
    and eax, eax, #3
    cmp eax, #3
    b.eq 5f
21:
    // TOK r8, dn_cs  // r8 = cos, r9 = sin
    mov r8, r12
    adrp t1, dn_st
    ldr t0, [t1, :lo12:dn_st]
    mul r8, r8, t0
    adrp t1, dn_cs
    ldr t0, [t1, :lo12:dn_cs]
    add r8, r8, t0
    adrp t0, dn_dim+DM_R*8
    ldr rcx, [t0, :lo12:dn_dim+DM_R*8]
    add r9, r8, rcx, lsl #2
    mov rsi, r13
    adrp t1, dn_fl
    ldrb t0w, [t1, :lo12:dn_fl]
    tbz t0w, #0, 4f
    add rdx, rsi, rcx, lsl #2
3:  ldp q0, q16, [rsi]              // x[i] with x[i + d/2], eight pairs
    ldp q1, q17, [rdx]
    ldp q31, q30, [r8]
    fmul v2.4s, v0.4s, v31.4s
    fmul v18.4s, v16.4s, v30.4s
    ldp q31, q30, [r9]
    fmul v3.4s, v1.4s, v31.4s
    fmul v19.4s, v17.4s, v30.4s
    fsub v2.4s, v2.4s, v3.4s
    fsub v18.4s, v18.4s, v19.4s
    ldp q31, q30, [r9]
    fmul v0.4s, v0.4s, v31.4s
    fmul v16.4s, v16.4s, v30.4s
    ldp q31, q30, [r8]
    fmul v1.4s, v1.4s, v31.4s
    fmul v17.4s, v17.4s, v30.4s
    fadd v0.4s, v0.4s, v1.4s
    fadd v16.4s, v16.4s, v17.4s
    stp q2, q18, [rsi]
    stp q0, q16, [rdx]
    add rsi, rsi, #32
    add rdx, rdx, #32
    add r8, r8, #32
    add r9, r9, #32
    subs rcx, rcx, #8
    b.hi 3b
    b 5f
4:  ldp q0, q16, [rsi]              // a = x[2i] with b = x[2i + 1], four pairs:
    ldr q1, [r8]
    ldr q2, [r9]
    zip2 v3.4s, v1.4s, v1.4s
    zip1 v1.4s, v1.4s, v1.4s
    mov v17.16b, v3.16b             // each cos twice
    zip2 v3.4s, v2.4s, v2.4s
    zip1 v2.4s, v2.4s, v2.4s
    mov v18.16b, v3.16b             // each sin twice
    fmul v1.4s, v1.4s, v0.4s        // a cos, b cos
    fmul v17.4s, v17.4s, v16.4s
    rev64 v0.4s, v0.4s
    rev64 v16.4s, v16.4s
    fmul v2.4s, v2.4s, v0.4s        // b sin, a sin
    fmul v18.4s, v18.4s, v16.4s
    fadd v30.4s, v1.4s, v2.4s       // a cos - b sin, b cos + a sin
    fsub v31.4s, v1.4s, v2.4s
    rev64 v30.4s, v30.4s
    trn1 v1.4s, v31.4s, v30.4s
    fadd v30.4s, v17.4s, v18.4s
    fsub v31.4s, v17.4s, v18.4s
    rev64 v30.4s, v30.4s
    trn1 v17.4s, v31.4s, v30.4s
    stp q1, q17, [rsi]
    add rsi, rsi, #32
    add r8, r8, #16
    add r9, r9, #16
    subs rcx, rcx, #4
    b.hi 4b
5:  adrp t0, dn_dim+DM_H*8
    ldr rcx, [t0, :lo12:dn_dim+DM_H*8]
    add r13, r13, rcx, lsl #2
    subs r14, r14, #1
    b.ne 1b
    POP x30
    ret

# Job of a thread (rdi = its index): its share of the heads of all tokens, head by head.
# A head reads the cells up to its own token: the softmax of q . k / sqrt(d) weighs v.
# Up to DN_GRP tokens that read the same head of k and v go together: a block of its cells
# is opened to f32 once and read by all of them while it is in the first-level cache.
.equ AJ_F, 16384                    // bytes of an opened block
.equ AJ_Q, AJ_F                     // frame: q of every member of the group,
.equ AJ_O, AJ_Q+8*DN_GRP            // its result,
.equ AJ_N, AJ_O+8*DN_GRP            // and its cells
.equ AJ_END, AJ_N+8*DN_GRP          // the end of the share
.equ AJ_M, AJ_END+8                 // members
.equ AJ_MAX, AJ_M+8                 // the most cells of one
.equ AJ_BLK, AJ_MAX+8               // cells of a block, a multiple of 4
.equ AJ_CELL, AJ_BLK+8              // where the cells of the head begin, from the start of a cache
.equ AJ_SP, AJ_CELL+8               // the stack pointer of the caller
.equ AJ_SIZE, AJ_SP+8
dn_ajob:
    PUSH x30
    PUSH rbx
    PUSH rbp
    PUSH r12
    PUSH r13
    PUSH r14
    PUSH r15
    mov rax, sp
    sub sp, sp, #16384
    sub sp, sp, #432
    mov t0, sp
    and sp, t0, #-64
    str rax, [sp, #AJ_SP]
    mov r15, rdi
    lsl r15, r15, #DN_GRPS
    adrp t1, dn_scst
    ldr t0, [t1, :lo12:dn_scst]
    mul r15, r15, t0
    adrp t1, dn_sc                  // r15 = the scores
    ldr t0, [t1, :lo12:dn_sc]
    add r15, r15, t0
    mov rsi, rdi
    adrp t0, dn_t
    ldr rdi, [t0, :lo12:dn_t]
    adrp t1, dn_v+V_H*8
    ldr t0, [t1, :lo12:dn_v+V_H*8]
    mul rdi, rdi, t0
    LA t0, pool_n
    ldr rcx, [t0]
    bl part_range
    mov rbx, rax                    // rbx = head * tokens + token
    str rdx, [sp, #AJ_END]
    mov eax, #(AJ_F/4)
    mov edx, #0
    adrp t1, dn_dim+DM_H*8
    ldr t0, [t1, :lo12:dn_dim+DM_H*8]
    udiv t2, rax, t0
    msub rdx, t2, t0, rax
    mov rax, t2
    and rax, rax, #0xfffffffffffffffc
    str rax, [sp, #AJ_BLK]
.Laj_group:
    ldr t0, [sp, #AJ_END]
    cmp rbx, t0
    b.hs .Laj_done
    mov ebp, #0                     // rbp = members
    str rbp, [sp, #AJ_MAX]
    mov r14, #-1                    // r14 = the head of k and v
1:  mov rax, rbx
    mov edx, #0
    adrp t1, dn_t
    ldr t0, [t1, :lo12:dn_t]
    udiv t2, rax, t0
    msub rdx, t2, t0, rax
    mov rax, t2
    mov r12, rdx                    // r12 = the token
    mov r13, rax                    // r13 = the head
    adrp t0, dn_v+V_H*8
    ldr rax, [t0, :lo12:dn_v+V_H*8]
    mov edx, #0
    adrp t1, dn_v+V_KV*8
    ldr t0, [t1, :lo12:dn_v+V_KV*8]
    udiv rax, rax, t0
    mov rcx, rax
    mov rax, r13
    mov edx, #0
    udiv rax, rax, rcx
    cmp rbp, #0
    csel r14, rax, r14, eq
    cmp rax, r14
    b.ne 2f
    adrp t1, dn_dim+DM_H*8
    ldr t0, [t1, :lo12:dn_dim+DM_H*8]
    mul r13, r13, t0
    lsl r13, r13, #2
    // TOK rax, dn_q
    mov rax, r12
    adrp t1, dn_st
    ldr t0, [t1, :lo12:dn_st]
    mul rax, rax, t0
    adrp t1, dn_q
    ldr t0, [t1, :lo12:dn_q]
    add rax, rax, t0
    add rax, rax, r13
    add t0, sp, rbp, lsl #3
    str rax, [t0, #AJ_Q]
    // TOK rax, dn_o
    mov rax, r12
    adrp t1, dn_st
    ldr t0, [t1, :lo12:dn_st]
    mul rax, rax, t0
    adrp t1, dn_o
    ldr t0, [t1, :lo12:dn_o]
    add rax, rax, t0
    add rax, rax, r13
    add t0, sp, rbp, lsl #3
    str rax, [t0, #AJ_O]
    adrp t0, dn_past
    ldr rax, [t0, :lo12:dn_past]
    add rax, rax, r12
    add rax, rax, #1
    add t0, sp, rbp, lsl #3
    str rax, [t0, #AJ_N]
    ldr t0, [sp, #AJ_MAX]
    cmp rax, t0
    b.ls 11f
    str rax, [sp, #AJ_MAX]
11: add rbp, rbp, #1
    add rbx, rbx, #1
    cmp rbp, #DN_GRP
    b.hs 2f
    ldr t0, [sp, #AJ_END]
    cmp rbx, t0
    b.lo 1b
2:  str rbp, [sp, #AJ_M]
    adrp t1, dn_ctx
    ldr t0, [t1, :lo12:dn_ctx]
    mul r14, r14, t0
    adrp t1, dn_dim+DM_H*8
    ldr t0, [t1, :lo12:dn_dim+DM_H*8]
    mul r14, r14, t0
    add r14, r14, r14
    str r14, [sp, #AJ_CELL]

    mov r12d, #0                    // the scores: r12 = the first cell of a block
3:  adrp t0, dn_lcur
    ldr rsi, [t0, :lo12:dn_lcur]
    ldr rsi, [rsi, #(L_CK*8)]
    bl dn_cells
    mov r13, r14
    mov ebp, #0
4:  add t0, sp, rbp, lsl #3
    ldr rcx, [t0, #AJ_N]
    subs rcx, rcx, r12
    b.ls 5f
    cmp rcx, r13
    csel rcx, r13, rcx, hi          // cells of the block for this member
    add t0, sp, rbp, lsl #3
    ldr rsi, [t0, #AJ_Q]
    mov rdx, sp
    mov rdi, rbp
    adrp t1, dn_scst
    ldr t0, [t1, :lo12:dn_scst]
    mul rdi, rdi, t0
    add rdi, rdi, r15
    add rdi, rdi, r12, lsl #2
    bl dn_dots
5:  add rbp, rbp, #1
    ldr t0, [sp, #AJ_M]
    cmp rbp, t0
    b.lo 4b
    add r12, r12, r13
    ldr t0, [sp, #AJ_MAX]
    cmp r12, t0
    b.lo 3b

    mov ebp, #0
6:  mov rsi, rbp
    adrp t1, dn_scst
    ldr t0, [t1, :lo12:dn_scst]
    mul rsi, rsi, t0
    add rsi, rsi, r15
    add t0, sp, rbp, lsl #3
    ldr rcx, [t0, #AJ_N]
    bl dn_softmax
    add t0, sp, rbp, lsl #3
    ldr rdi, [t0, #AJ_O]
    adrp t0, dn_dim+DM_H*8
    ldr rcx, [t0, :lo12:dn_dim+DM_H*8]
    movi v0.4s, #0
    movi v16.4s, #0
    mov eax, #0
61: add t0, rdi, rax, lsl #2
    stp q0, q16, [t0]
    add rax, rax, #8
    cmp rax, rcx
    b.lo 61b
    add rbp, rbp, #1
    ldr t0, [sp, #AJ_M]
    cmp rbp, t0
    b.lo 6b

    mov r12d, #0                    // the values
7:  adrp t0, dn_lcur
    ldr rsi, [t0, :lo12:dn_lcur]
    ldr rsi, [rsi, #(L_CV*8)]
    bl dn_cells
    mov r13, r14
    mov ebp, #0
8:  add t0, sp, rbp, lsl #3
    ldr rcx, [t0, #AJ_N]
    subs rcx, rcx, r12
    b.ls 81f
    cmp rcx, r13
    csel rcx, r13, rcx, hi
    mov rsi, rbp
    adrp t1, dn_scst
    ldr t0, [t1, :lo12:dn_scst]
    mul rsi, rsi, t0
    add rsi, rsi, r15
    add rsi, rsi, r12, lsl #2
    mov rdx, sp
    add t0, sp, rbp, lsl #3
    ldr rdi, [t0, #AJ_O]
    bl dn_weigh
81: add rbp, rbp, #1
    ldr t0, [sp, #AJ_M]
    cmp rbp, t0
    b.lo 8b
    add r12, r12, r13
    ldr t0, [sp, #AJ_MAX]
    cmp r12, t0
    b.lo 7b
    b .Laj_group
.Laj_done:
    ldr t0, [sp, #AJ_SP]
    mov sp, t0
    POP r15
    POP r14
    POP r13
    POP r12
    POP rbp
    POP rbx
    POP x30
    ret

# For dn_ajob: the cells from r12 on of the cache rsi as f32 at the start of its frame
# -> r14 = how many, a block or what there is.  Clobbers rax, rcx, rdx, rsi, ymm0, ymm1.
dn_cells:
    ldr r14, [sp, #16784]
    sub r14, r14, r12
    ldr t0, [sp, #16792]
    cmp r14, t0
    ldr t0, [sp, #16792]
    csel r14, t0, r14, hi
    adrp t0, dn_dim+DM_H*8
    ldr rcx, [t0, :lo12:dn_dim+DM_H*8]
    mov rax, r12
    mul rax, rax, rcx
    add rsi, rsi, rax, lsl #1
    ldr t0, [sp, #16800]
    add rsi, rsi, t0
    mul rcx, rcx, r14
    mov rdx, sp
    mov eax, #0
1:  add t0, rsi, rax, lsl #1
    ldr q31, [t0]
    fcvtl2 v16.4s, v31.8h
    fcvtl v0.4s, v31.4h
    add t0, rsi, rax, lsl #1
    ldr q31, [t0, #16]
    fcvtl2 v17.4s, v31.8h
    fcvtl v1.4s, v31.4h
    add t0, rdx, rax, lsl #2
    stp q0, q16, [t0]
    add t0, rdx, rax, lsl #2
    stp q1, q17, [t0, #32]
    add rax, rax, #16
    cmp rax, rcx
    b.lo 1b
    ret

# The scores of q with cells: rdi[i] = dot_f32(q, cell i) / sqrt(d), four at a time, each
# with the operations of dot_f32 in its order.  rsi = q, rdx = the cells, rcx = how many;
# up to three more places are written.  Clobbers rax, rcx, rdx, rdi, r8 .. r11, ymm0-ymm13.
dn_dots:
    adrp t0, dn_dim+DM_H*8
    ldr r9, [t0, :lo12:dn_dim+DM_H*8]
    lsl r9, r9, #2
    LA t0, dn_kq
    ld1r {v13.4s}, [t0]
1:  add r8, rdx, r9
    add r10, rdx, r9, lsl #1
    add r11, r8, r9, lsl #1
    movi v0.4s, #0
    movi v16.4s, #0
    movi v1.4s, #0
    movi v17.4s, #0
    movi v2.4s, #0
    movi v18.4s, #0
    movi v3.4s, #0
    movi v19.4s, #0
    movi v4.4s, #0
    movi v20.4s, #0
    movi v5.4s, #0
    movi v21.4s, #0
    movi v6.4s, #0
    movi v22.4s, #0
    movi v7.4s, #0
    movi v23.4s, #0
    mov eax, #0
2:  add t0, rsi, rax
    ldp q8, q24, [t0]
    add t0, rsi, rax
    ldp q9, q25, [t0, #32]
    add t0, rdx, rax
    ldp q31, q30, [t0]
    fmul v10.4s, v8.4s, v31.4s
    fmul v26.4s, v24.4s, v30.4s
    add t0, rdx, rax
    ldp q31, q30, [t0, #32]
    fmul v11.4s, v9.4s, v31.4s
    fmul v27.4s, v25.4s, v30.4s
    fadd v0.4s, v0.4s, v10.4s
    fadd v16.4s, v16.4s, v26.4s
    fadd v1.4s, v1.4s, v11.4s
    fadd v17.4s, v17.4s, v27.4s
    add t0, r8, rax
    ldp q31, q30, [t0]
    fmul v10.4s, v8.4s, v31.4s
    fmul v26.4s, v24.4s, v30.4s
    add t0, r8, rax
    ldp q31, q30, [t0, #32]
    fmul v11.4s, v9.4s, v31.4s
    fmul v27.4s, v25.4s, v30.4s
    fadd v2.4s, v2.4s, v10.4s
    fadd v18.4s, v18.4s, v26.4s
    fadd v3.4s, v3.4s, v11.4s
    fadd v19.4s, v19.4s, v27.4s
    add t0, r10, rax
    ldp q31, q30, [t0]
    fmul v10.4s, v8.4s, v31.4s
    fmul v26.4s, v24.4s, v30.4s
    add t0, r10, rax
    ldp q31, q30, [t0, #32]
    fmul v11.4s, v9.4s, v31.4s
    fmul v27.4s, v25.4s, v30.4s
    fadd v4.4s, v4.4s, v10.4s
    fadd v20.4s, v20.4s, v26.4s
    fadd v5.4s, v5.4s, v11.4s
    fadd v21.4s, v21.4s, v27.4s
    add t0, r11, rax
    ldp q31, q30, [t0]
    fmul v10.4s, v8.4s, v31.4s
    fmul v26.4s, v24.4s, v30.4s
    add t0, r11, rax
    ldp q31, q30, [t0, #32]
    fmul v11.4s, v9.4s, v31.4s
    fmul v27.4s, v25.4s, v30.4s
    fadd v6.4s, v6.4s, v10.4s
    fadd v22.4s, v22.4s, v26.4s
    fadd v7.4s, v7.4s, v11.4s
    fadd v23.4s, v23.4s, v27.4s
    add rax, rax, #64
    cmp rax, r9
    b.lo 2b
    fadd v0.4s, v0.4s, v1.4s
    fadd v16.4s, v16.4s, v17.4s
    fadd v2.4s, v2.4s, v3.4s
    fadd v18.4s, v18.4s, v19.4s
    fadd v4.4s, v4.4s, v5.4s
    fadd v20.4s, v20.4s, v21.4s
    fadd v6.4s, v6.4s, v7.4s
    fadd v22.4s, v22.4s, v23.4s
    mov v1.16b, v0.16b
    mov v17.16b, v2.16b
    mov v0.16b, v16.16b
    mov v16.16b, v18.16b
    fadd v0.4s, v0.4s, v1.4s        // four sums of cell 0, four of cell 1
    fadd v16.4s, v16.4s, v17.4s
    mov v3.16b, v4.16b
    mov v19.16b, v6.16b
    mov v4.16b, v20.16b
    mov v20.16b, v22.16b
    fadd v4.4s, v4.4s, v3.4s        // of 2 and 3
    fadd v20.4s, v20.4s, v19.4s
    faddp v0.4s, v0.4s, v4.4s
    faddp v16.4s, v16.4s, v20.4s
    faddp v0.4s, v0.4s, v0.4s       // 0, 2, .., .., 1, 3
    faddp v16.4s, v16.4s, v16.4s
    mov v1.16b, v16.16b
    zip1 v0.4s, v0.4s, v1.4s
    fmul v0.4s, v0.4s, v13.4s
    str q0, [rdi]
    add rdi, rdi, #16
    add rdx, rdx, r9, lsl #2
    subs rcx, rcx, #4
    b.hi 1b
    ret

# rdi[j] += the sum over the cells of weight rsi[i] times value j of cell i, in the order of the
# cells.  rdx = the cells, rcx = how many.  Clobbers rax, r8 .. r11, ymm0-ymm10.
dn_weigh:
    adrp t0, dn_dim+DM_H*8
    ldr r9, [t0, :lo12:dn_dim+DM_H*8]
    lsl r9, r9, #2
    mov r10d, #0                    // bytes done of the result
1:  add r8, r10, #256
    cmp r8, r9
    b.hi 3f
    add t0, rdi, r10
    ldp q0, q16, [t0]
    add t0, rdi, r10
    ldp q1, q17, [t0, #(32*1)]
    add t0, rdi, r10
    ldp q2, q18, [t0, #(32*2)]
    add t0, rdi, r10
    ldp q3, q19, [t0, #(32*3)]
    add t0, rdi, r10
    ldp q4, q20, [t0, #(32*4)]
    add t0, rdi, r10
    ldp q5, q21, [t0, #(32*5)]
    add t0, rdi, r10
    ldp q6, q22, [t0, #(32*6)]
    add t0, rdi, r10
    ldp q7, q23, [t0, #(32*7)]
    add r11, rdx, r10
    mov eax, #0
2:  add t0, rsi, rax, lsl #2
    ld1r {v8.4s}, [t0]
    mov v24.16b, v8.16b
    ldp q31, q30, [r11]
    fmul v9.4s, v8.4s, v31.4s
    fmul v25.4s, v24.4s, v30.4s
    ldp q31, q30, [r11, #(32*0+32)]
    fmul v10.4s, v8.4s, v31.4s
    fmul v26.4s, v24.4s, v30.4s
    fadd v0.4s, v0.4s, v9.4s
    fadd v16.4s, v16.4s, v25.4s
    fadd v1.4s, v1.4s, v10.4s
    fadd v17.4s, v17.4s, v26.4s
    ldp q31, q30, [r11, #(32*2)]
    fmul v9.4s, v8.4s, v31.4s
    fmul v25.4s, v24.4s, v30.4s
    ldp q31, q30, [r11, #(32*2+32)]
    fmul v10.4s, v8.4s, v31.4s
    fmul v26.4s, v24.4s, v30.4s
    fadd v2.4s, v2.4s, v9.4s
    fadd v18.4s, v18.4s, v25.4s
    fadd v3.4s, v3.4s, v10.4s
    fadd v19.4s, v19.4s, v26.4s
    ldp q31, q30, [r11, #(32*4)]
    fmul v9.4s, v8.4s, v31.4s
    fmul v25.4s, v24.4s, v30.4s
    ldp q31, q30, [r11, #(32*4+32)]
    fmul v10.4s, v8.4s, v31.4s
    fmul v26.4s, v24.4s, v30.4s
    fadd v4.4s, v4.4s, v9.4s
    fadd v20.4s, v20.4s, v25.4s
    fadd v5.4s, v5.4s, v10.4s
    fadd v21.4s, v21.4s, v26.4s
    ldp q31, q30, [r11, #(32*6)]
    fmul v9.4s, v8.4s, v31.4s
    fmul v25.4s, v24.4s, v30.4s
    ldp q31, q30, [r11, #(32*6+32)]
    fmul v10.4s, v8.4s, v31.4s
    fmul v26.4s, v24.4s, v30.4s
    fadd v6.4s, v6.4s, v9.4s
    fadd v22.4s, v22.4s, v25.4s
    fadd v7.4s, v7.4s, v10.4s
    fadd v23.4s, v23.4s, v26.4s
    add r11, r11, r9
    add rax, rax, #1
    cmp rax, rcx
    b.lo 2b
    add t0, rdi, r10
    stp q0, q16, [t0]
    add t0, rdi, r10
    stp q1, q17, [t0, #(32*1)]
    add t0, rdi, r10
    stp q2, q18, [t0, #(32*2)]
    add t0, rdi, r10
    stp q3, q19, [t0, #(32*3)]
    add t0, rdi, r10
    stp q4, q20, [t0, #(32*4)]
    add t0, rdi, r10
    stp q5, q21, [t0, #(32*5)]
    add t0, rdi, r10
    stp q6, q22, [t0, #(32*6)]
    add t0, rdi, r10
    stp q7, q23, [t0, #(32*7)]
    mov r10, r8
    b 1b
3:  cmp r10, r9                     // the rest, 16 at a time
    b.hs 9f
    add t0, rdi, r10
    ldp q0, q16, [t0]
    add t0, rdi, r10
    ldp q1, q17, [t0, #32]
    add r11, rdx, r10
    mov eax, #0
4:  add t0, rsi, rax, lsl #2
    ld1r {v8.4s}, [t0]
    mov v24.16b, v8.16b
    ldp q31, q30, [r11]
    fmul v9.4s, v8.4s, v31.4s
    fmul v25.4s, v24.4s, v30.4s
    ldp q31, q30, [r11, #32]
    fmul v10.4s, v8.4s, v31.4s
    fmul v26.4s, v24.4s, v30.4s
    fadd v0.4s, v0.4s, v9.4s
    fadd v16.4s, v16.4s, v25.4s
    fadd v1.4s, v1.4s, v10.4s
    fadd v17.4s, v17.4s, v26.4s
    add r11, r11, r9
    add rax, rax, #1
    cmp rax, rcx
    b.lo 4b
    add t0, rdi, r10
    stp q0, q16, [t0]
    add t0, rdi, r10
    stp q1, q17, [t0, #32]
    add r10, r10, #64
    b 3b
9:  ret

# x = softmax(x): exp(x - max) / sum, the sum in f64, of every eighth value for itself, and the
# eight sums at the end.  rsi = x, rcx = n > 0; the room is a multiple of 8, and what is
# behind n in it is written.  Clobbers rax, rcx, rdx, r8, ymm0-ymm6.
dn_softmax:
    PUSH x30
    ldr eax, [rsi]                  // behind the end a value that does not change the max
    mov rdx, rcx
1:  tst edx, #7
    b.eq 2f
    str eax, [rsi, rdx, lsl #2]
    add rdx, rdx, #1
    b 1b
2:  ldp q4, q20, [rsi]              // (rdx = n, up to a multiple of 8)
    mov eax, #8
21: cmp rax, rdx
    b.hs 22f
    add t0, rsi, rax, lsl #2
    ldp q30, q29, [t0]
    fcmgt v31.4s, v4.4s, v30.4s
    bif v4.16b, v30.16b, v31.16b
    fcmgt v31.4s, v20.4s, v29.4s
    bif v20.16b, v29.16b, v31.16b
    add rax, rax, #8
    b 21b
22: mov v0.16b, v20.16b
    fcmgt v31.4s, v4.4s, v0.4s
    bif v4.16b, v0.16b, v31.16b
    ext v0.16b, v4.16b, v4.16b, #8
    fcmgt v31.4s, v4.4s, v0.4s
    bif v4.16b, v0.16b, v31.16b
    rev64 v0.4s, v4.4s
    fcmgt v31.4s, v4.4s, v0.4s
    bif v4.16b, v0.16b, v31.16b
    mov v20.16b, v4.16b
    mov r8d, #0
3:  add t0, rsi, r8, lsl #2
    ldp q0, q16, [t0]
    fsub v0.4s, v0.4s, v4.4s
    fsub v16.4s, v16.4s, v20.4s
    bl vexp8
    add t0, rsi, r8, lsl #2
    stp q0, q16, [t0]
    add r8, r8, #8
    cmp r8, rdx
    b.lo 3b
4:  cmp rcx, rdx                    // nothing behind the end
    b.hs 41f
    str wzr, [rsi, rcx, lsl #2]
    add rcx, rcx, #1
    b 4b
41: movi v5.4s, #0
    movi v21.4s, #0
    movi v6.4s, #0
    movi v22.4s, #0
    mov r8d, #0
5:  add t0, rsi, r8, lsl #2
    ldr q31, [t0]
    fcvtl2 v16.2d, v31.4s
    fcvtl v0.2d, v31.2s
    add t0, rsi, r8, lsl #2
    ldr q31, [t0, #16]
    fcvtl2 v17.2d, v31.4s
    fcvtl v1.2d, v31.2s
    fadd v5.2d, v5.2d, v0.2d
    fadd v21.2d, v21.2d, v16.2d
    fadd v6.2d, v6.2d, v1.2d
    fadd v22.2d, v22.2d, v17.2d
    add r8, r8, #8
    cmp r8, rdx
    b.lo 5b
    fadd v5.2d, v5.2d, v6.2d
    fadd v21.2d, v21.2d, v22.2d
    mov v0.16b, v21.16b
    fadd v5.2d, v5.2d, v0.2d
    faddp v5.2d, v5.2d, v5.2d
    fcvt s5, d5
    adrp t0, dc_one
    ldr s0, [t0, :lo12:dc_one]
    fdiv s0, s0, s5
    dup v0.4s, v0.s[0]
    mov v16.16b, v0.16b
    mov r8d, #0
6:  add t0, rsi, r8, lsl #2
    ldp q31, q30, [t0]
    fmul v1.4s, v0.4s, v31.4s
    fmul v17.4s, v16.4s, v30.4s
    add t0, rsi, r8, lsl #2
    stp q1, q17, [t0]
    add r8, r8, #8
    cmp r8, rdx
    b.lo 6b
    POP x30
    ret

# The feed-forward half of the block rbx: dn_h += down(silu(gate x) * up x), x = norm(dn_h).
# Keeps rbx, rbp, r13.  Clobbers the other registers.
dn_ffn:
    PUSH x30
    PUSH rbx
    ldr r8, [rbx, #(L_FN*8)]
    bl dn_norms
    ldr rbx, [sp]
    adrp t1, dn_fl
    ldr t0, [t1, :lo12:dn_fl]
    ubfx t2, t0, #DB_EXPERTS, #1
    cmp xzr, t2
    b.lo dn_moe
    ldr rdi, [rbx, #(L_FG*8)]
    adrp t0, dn_x
    ldr rsi, [t0, :lo12:dn_x]
    adrp t0, dn_g
    ldr rdx, [t0, :lo12:dn_g]
    adrp t0, dn_st
    ldr rcx, [t0, :lo12:dn_st]
    bl dn_mul
    ldr rdi, [rbx, #(L_FU*8)]
    adrp t0, dn_x
    ldr rsi, [t0, :lo12:dn_x]
    adrp t0, dn_u
    ldr rdx, [t0, :lo12:dn_u]
    adrp t0, dn_st
    ldr rcx, [t0, :lo12:dn_st]
    bl dn_mul_same
    LA rdi, 1f
    bl dn_each
    ldr rbx, [sp]
    ldr rdi, [rbx, #(L_FD*8)]
    adrp t0, dn_g
    ldr rsi, [t0, :lo12:dn_g]
    adrp t0, dn_x
    ldr rdx, [t0, :lo12:dn_x]
    adrp t0, dn_st
    ldr rcx, [t0, :lo12:dn_st]
    bl dn_mul
    LA rdi, dd_ffn
    bl dn_out
    POP rbx
    POP x30
    ret
1:
    // TOK rsi, dn_g
    mov rsi, r12
    adrp t1, dn_st
    ldr t0, [t1, :lo12:dn_st]
    mul rsi, rsi, t0
    adrp t1, dn_g
    ldr t0, [t1, :lo12:dn_g]
    add rsi, rsi, t0
    // TOK rdx, dn_u
    mov rdx, r12
    adrp t1, dn_st
    ldr t0, [t1, :lo12:dn_st]
    mul rdx, rdx, t0
    adrp t1, dn_u
    ldr t0, [t1, :lo12:dn_u]
    add rdx, rdx, t0
    adrp t0, dn_v+V_FF*8
    ldr rcx, [t0, :lo12:dn_v+V_FF*8]
    b swiglu

# Open the dump file.  rdi = path.  Clobbers rax, rcx, rdx, rsi, rdi, r11.
dn_open:
    mov eax, #2
    mov esi, #0x241                 // O_WRONLY | O_CREAT | O_TRUNC
    mov edx, #0644
    SYS_OPEN
    tbnz rax, #63, 1f
    adrp t0, dn_fd
    str rax, [t0, :lo12:dn_fd]
    ret
1:  LA rsi, de_dump
    b die

# A vector of the width of the stream of every token to the dump file, when one is open.
# rdi = name, rsi = the vector of the first token.  Nothing with -l, the logits only.
# Clobbers the caller-saved registers and r12.
dn_dump:
    PUSH x30
    adrp t1, dn_fd
    ldr t0, [t1, :lo12:dn_fd]
    tbnz t0, #63, 9f
    adrp t1, dump_logits_only
    ldr t0, [t1, :lo12:dump_logits_only]
    cbnz t0, 9f
    PUSH r14
    PUSH r15
    mov r14, rdi
    mov r15, rsi
    mov r12d, #0
1:  mov rdi, r14
    mov rsi, r15
    adrp t0, dn_v+V_D*8
    ldr rdx, [t0, :lo12:dn_v+V_D*8]
    bl dn_record
    adrp t1, dn_st
    ldr t0, [t1, :lo12:dn_st]
    add r15, r15, t0
    add r12, r12, #1
    adrp t1, dn_t
    ldr t0, [t1, :lo12:dn_t]
    cmp r12, t0
    b.lo 1b
    POP r15
    POP r14
9:  POP x30
    ret
# One record of token r12, in the form of dump_vec (model.s): name[24], block, 0, position,
# count, then the values.  rdi = name, rsi = values, rdx = count.
# Of the general registers it clobbers rax, rcx, rdx, rsi, rdi, r8, r9, r11.
dn_record:
    PUSH x30
    adrp t1, dn_fd
    ldr t0, [t1, :lo12:dn_fd]
    tbnz t0, #63, 9f
    mov r8, rsi
    mov r9, rdx
    sub sp, sp, #48
    movi v0.4s, #0
    str q0, [sp]
    str q0, [sp, #16]
    mov ecx, #0
1:  ldrb eax, [rdi, rcx]
    cbz eax, 2f
    strb eax, [sp, rcx]
    add ecx, ecx, #1
    b 1b
2:  adrp t0, dn_il
    ldr eax, [t0, :lo12:dn_il]
    str eax, [sp, #24]
    adrp t0, dn_past
    ldr rax, [t0, :lo12:dn_past]
    add rax, rax, r12
    str eax, [sp, #32]
    str r9d, [sp, #36]
    mov rsi, sp
    mov edx, #40
    bl 3f
    mov rsi, r8
    lsl rdx, r9, #2
    bl 3f
    add sp, sp, #48
9:  POP x30
    ret
3:  mov eax, #SYS_write             // all rdx bytes at rsi
    adrp t0, dn_fd
    ldr rdi, [t0, :lo12:dn_fd]
    SYSCALL SYS_write
    cmp rax, #0
    b.le 4f
    add rsi, rsi, rax
    subs rdx, rdx, rax
    b.ne 3b
    ret
4:  LA rsi, de_dump
    b die
