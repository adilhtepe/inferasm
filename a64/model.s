# AArch64.  Written by tools/a64/port.py from src/model.s: a change belongs there, or
# in tools/a64/hand/ (docs/arm64.md).  The registers have the names of a64/defs.inc.
#
# Forward pass of the qwen4exp trunk for a batch of consecutive tokens.  Mathematics: SPEC.md.
# Every matrix product is one job for all tokens of the batch (blas.s, qdot.s).
.include "defs.inc"

.equ D, 2048                        // embedding width
.equ HCD, 8192                      // 4 residual streams
.equ N_LAYER, 40                    // trunk blocks
.equ N_BLK, 41                      // with the MTP draft block (index 40)
.equ N_SETS, 17                     // state sets: batches of up to 16 tokens keep every version
.equ LT_SHIFT, 9                    // 64 tensor slots of 8 bytes per layer
.equ N_SFX, 43
.equ VOCAB_MAX, 262144
.equ PLE_EOS, 248044

# slots of the per-layer tensor table
.equ X_HAN, 0
.equ X_HAD, 1
.equ X_HAU, 2
.equ X_HFN, 3
.equ X_HFD, 4
.equ X_HFU, 5
.equ X_FGI, 6
.equ X_FGIS, 7
.equ X_FGE, 8
.equ X_FUE, 9
.equ X_FDE, 10
.equ X_FGS, 11
.equ X_FUS, 12
.equ X_FDS, 13
.equ X_QKVG, 14
.equ X_CONV, 15
.equ X_DTB, 16
.equ X_SSA, 17
.equ X_BA, 18
.equ X_SSN, 19
.equ X_SSO, 20
.equ X_AQ, 21
.equ X_AK, 22
.equ X_AV, 23
.equ X_AO, 24
.equ X_AQN, 25
.equ X_AKN, 26
.equ X_PK, 27
.equ X_PV, 28
.equ X_PNK, 29
.equ X_PNQ, 30
.equ X_PNC, 31
.equ X_PCONV, 32
.equ X_IQP, 33
.equ X_IKP, 34
.equ X_IQN, 35
.equ X_IKN, 36
.equ X_NEH, 37
.equ X_NEN, 38
.equ X_NHN, 39
.equ X_NHCN, 40
.equ X_NHCD, 41
.equ X_NHCU, 42
.equ LORA_HC, (1<<X_HAD)|(1<<X_HAU)|(1<<X_HFD)|(1<<X_HFU)
.equ LORA_FFN, (1<<X_FGI)|(1<<X_FGIS)|(1<<X_FGE)|(1<<X_FUE)|(1<<X_FDE)|(1<<X_FGS)|(1<<X_FUS)|(1<<X_FDS)
.equ LORA_ATTN, (1<<X_QKVG)|(1<<X_BA)|(1<<X_SSO)|(1<<X_AQ)|(1<<X_AK)|(1<<X_AV)|(1<<X_AO)|(1<<X_IQP)|(1<<X_IKP)
.equ LORA_PLE_MTP, (1<<X_PK)|(1<<X_PV)|(1<<X_NEH)|(1<<X_NHCD)|(1<<X_NHCU)
.equ LORA_MATS, LORA_HC|LORA_FFN|LORA_ATTN|LORA_PLE_MTP
.equ REQ_ALL, 0x3fff                // slots every block needs
.equ REQ_L, 0x1fc000                // linear-attention blocks
.equ REQ_A, 0x1e07e00000            // full-attention blocks
.equ REQ_P, 0x1f8000000             // block 1 (PLE)
.equ REQ_M, 0x7e000000000           // block 40 (MTP)

.section .rodata
s_mtp_head:
    .ascii "mtp.head"
    NAMED e_head, "inferasm: no room in the tensor table for the draft head\n"
    NAMED e_list, "inferasm: a token id in the -F file is not in the vocabulary\n"
sx0:
    .asciz "hc_attn_norm.weight"
sx1:
    .asciz "hc_attn_down_inject.weight"
sx2:
    .asciz "hc_attn_up.weight"
sx3:
    .asciz "hc_ffn_norm.weight"
sx4:
    .asciz "hc_ffn_down_inject.weight"
sx5:
    .asciz "hc_ffn_up.weight"
sx6:
    .asciz "ffn_gate_inp.weight"
sx7:
    .asciz "ffn_gate_inp_shexp.weight"
sx8:
    .asciz "ffn_gate_exps.weight"
sx9:
    .asciz "ffn_up_exps.weight"
sx10:
    .asciz "ffn_down_exps.weight"
sx11:
    .asciz "ffn_gate_shexp.weight"
sx12:
    .asciz "ffn_up_shexp.weight"
sx13:
    .asciz "ffn_down_shexp.weight"
sx14:
    .asciz "attn_qkv_gate.weight"
sx15:
    .asciz "ssm_conv1d.weight"
sx16:
    .asciz "ssm_dt.bias"
sx17:
    .asciz "ssm_a"
sx18:
    .asciz "ssm_beta_alpha.weight"
sx19:
    .asciz "ssm_norm.weight"
sx20:
    .asciz "ssm_out.weight"
sx21:
    .asciz "attn_q.weight"
sx22:
    .asciz "attn_k.weight"
sx23:
    .asciz "attn_v.weight"
sx24:
    .asciz "attn_output.weight"
sx25:
    .asciz "attn_q_norm.weight"
sx26:
    .asciz "attn_k_norm.weight"
sx27:
    .asciz "ple_key.weight"
sx28:
    .asciz "ple_value.weight"
sx29:
    .asciz "ple_norm_key.weight"
sx30:
    .asciz "ple_norm_query.weight"
sx31:
    .asciz "ple_norm_conv.weight"
sx32:
    .asciz "ple_conv1d.weight"
sx33:
    .asciz "indexer.q_proj.weight"
sx34:
    .asciz "indexer.k_proj.weight"
sx35:
    .asciz "indexer.q_norm.weight"
sx36:
    .asciz "indexer.k_norm.weight"
sx37:
    .asciz "nextn.eh_proj.weight"
sx38:
    .asciz "nextn.enorm.weight"
sx39:
    .asciz "nextn.hnorm.weight"
sx40:
    .asciz "nextn.hc_head_norm.weight"
sx41:
    .asciz "nextn.hc_head_down.weight"
sx42:
    .asciz "nextn.hc_head_up.weight"
.balign 8
sfx_tab:
    .quad sx0, sx1, sx2, sx3, sx4, sx5, sx6, sx7, sx8, sx9, sx10, sx11, sx12, sx13
    .quad sx14, sx15, sx16, sx17, sx18, sx19, sx20, sx21, sx22, sx23, sx24, sx25, sx26
    .quad sx27, sx28, sx29, sx30, sx31, sx32, sx33, sx34, sx35, sx36
    .quad sx37, sx38, sx39, sx40, sx41, sx42
# global tensors, in the order of the g_* slots
gn0:
    .asciz "token_embd.weight"
gn1:
    .asciz "output.weight"
gn2:
    .asciz "output_hc_norm.weight"
gn3:
    .asciz "output_hc_down.weight"
gn4:
    .asciz "output_hc_up.weight"
gn5:
    .asciz "per_layer_token_embd.weight"
.balign 8
gn_tab:
    .quad gn0, gn1, gn2, gn3, gn4, gn5

# PLE hash constants (SPEC.md 7.1; the values of the ple.* keys of this model file, which
# hp_check of zhparam.s compares with the keys of the file that is loaded)
ple_mul:
    .quad 23703573157769, 20109073645365, 8052911324071
ple_off:
    .quad 0, 10000019, 20000098, 30000201, 40000322, 50000461, 60000602, 70000771
    .quad 80000960, 90001183, 100001412, 110001659, 120001912, 130002173, 140002444, 150002747
ple_voc:
    .quad 10000019, 10000079, 10000103, 10000121, 10000139, 10000141, 10000169, 10000189
    .quad 10000223, 10000229, 10000247, 10000253, 10000261, 10000271, 10000303, 10000339

.balign 16
f_abs:
    .long 0x7fffffff, 0, 0, 0
.balign 4
f_eps:
    .float 1.0e-6
f_eps_l2:
    .float 7.8125e-9                // 1e-6 / 128
f_rs128:
    .float 0.08838834764831845      // 1 / sqrt(128)
f_rs2048:
    .float 0.022097086912079608     // 1 / sqrt(2048)
f_quarter:
    .float 0.25
f_kq:
    .float 0.0625                   // 1 / sqrt(256)
f_clamp:
    .float 6.103515625e-5
f_one:
    .float 1.0
f_127:
    .float 127.0
f_theta:
    .long 0x3f1ab32b                // powf(1e7, -2/64) in single precision

# names of the dump records
d_hc_norm:
    .asciz "hc_norm"
d_hc_mixed:
    .asciz "hc_mixed"
d_hc_inj:
    .asciz "hc_inject"
d_hc_comb:
    .asciz "hc_combine"
d_embd:
    .asciz "embd"
d_ple_embd:
    .asciz "ple_embd"
d_ple_gv:
    .asciz "ple_gv"
d_ple_conv:
    .asciz "ple_conv"
d_qkvz:
    .asciz "qkvz"
d_ba:
    .asciz "beta_alpha"
d_beta:
    .asciz "beta"
d_decay:
    .asciz "decay"
d_conv_silu:
    .asciz "conv_silu"
d_qk_l2:
    .asciz "qk_l2"
d_delta:
    .asciz "delta_out"
d_lnorm:
    .asciz "lin_norm"
d_lfinal:
    .asciz "lin_final"
d_lout:
    .asciz "lin_out"
d_aq:
    .asciz "attn_q"
d_ak:
    .asciz "attn_k"
d_av:
    .asciz "attn_v"
d_agated:
    .asciz "attn_gated"
d_aout:
    .asciz "attn_out"
d_mlogits:
    .asciz "moe_logits"
d_mprobs:
    .asciz "moe_probs"
d_mtopk:
    .asciz "moe_topk"
d_mwn:
    .asciz "moe_weights"
d_mout:
    .asciz "moe_out"
d_fout:
    .asciz "ffn_out"
d_logits:
    .asciz "logits"

    NAMED e_missing, ": inferasm: the model has no such tensor, the engine needs it\n"
    NAMED e_shape, "inferasm: token_embd / output do not have the shape this engine is built for\n"
    NAMED e_ctx, "inferasm: the context is capped at 262144 tokens\n"
    NAMED e_ktype, "inferasm: a tensor of a type that is not supported\n"
    NAMED e_tok, "inferasm: token id is outside the vocabulary\n"
    NAMED e_route, "inferasm: the expert file is too short or names an expert above 255\n"
    NAMED e_exptype, "inferasm: the expert gate and up tensors differ in type\n"
    NAMED e_batch, "inferasm: batches hold 1 to 128 tokens\n"
    NAMED e_commit, "inferasm: internal error: a long batch must be committed whole\n"
    NAMED e_dump, "inferasm: cannot write the dump file\n"
s_blk:
    .ascii "blk."

.macro WSF name, size
    .equ O_\name, ws_off
    .set ws_off, ws_off + \size
.endm
.set ws_off, 0
    WSF R, HCD*4                    // residual streams
    WSF xn, HCD*4                   // normalized streams
    WSF sgt, HCD*4                  // stream gates
    WSF li, 264*4                   // low-rank bottleneck and inject rows
    WSF xm, D*4                     // mixed input of a sub-block
    WSF inj, 16
    WSF bo, D*4                     // output of a sub-block
    WSF pz, 12288*4
    WSF ba, 64*4
    WSF beta, 32*4
    WSF gdec, 32*4
    WSF dec, 32*4                   // exp(gdec)
    WSF cv, HCD*4
    WSF dout, 4096*4
    WSF lg, 256*4
    WSF pb, 256*4
    WSF top_i, 8*4
    WSF top_w, 8*4
    WSF eu, 8*512*4                 // up of the eight chosen experts
    WSF eg, 8*512*4                 // their gate, then silu(gate) * up
    WSF seu, 512*4                  // up of the shared expert
    WSF seg, 512*4                  // its gate, then silu(gate) * up
    WSF exs, 8*D*4                  // their outputs
    WSF ex, D*4
    WSF moe, D*4
    WSF sgate, 16
    WSF qf, HCD*4
    WSF kf, 512*4
    WSF vf, 512*4
    WSF rope_cs, 64*4               // cos[32], sin[32]
    WSF ple_emb, D*4
    WSF pkey, HCD*4
    WSF pval, D*4
    WSF pq, HCD*4
    WSF gv, HCD*4
    WSF nv, HCD*4
    WSF kr, 128*4                   // raw indexer key of the token
    WSF iq, 512*4                   // indexer query, 4 heads
    WSF nsel, 8                     // cache cells the token attends to
    WSF sel, SEL_MAX*4
    WSF asc, 16*SEL_MAX*4           // attention: score, then weight, of every cell per head
    WSF logits, VOCAB_MAX*4
.equ WS_SIZE, (ws_off + 4095) & -4096

.equ CW_SIZE, 3*HCD*4               // conv window of a linear-attention block
.equ LSTATE, CW_SIZE + 128*128*32*4 // + its delta-net state
.equ O_RING, 30*LSTATE              // PLE history, 9 columns, oldest first
.equ SET_SIZE, O_RING + 9*HCD*4


# Loop over the tokens of the batch: r12 = index, rbp = workspace of the token.
.equ PAD_FILL, 51
.equ PAD_FILL2, 234
.equ PAD_PC, 83
.equ PAD_FOL, 145
.equ PAD_QS, 8
.equ PAD_SC, 91
.equ PAD_V, 156
.equ PAD_EMB, 126
.equ PAD_LP1, 211
.equ PAD_DJB, 214
.equ PAD_PLE, 21
# The cache \tab (st_a .. st_p) of the current block for the token r12 -> \reg.
# The position of the token r12 -> \reg.
# A body between TPAR_BEGIN and TPAR_END is run once for every token of the batch, as the
# body of TLOOP is, but through tok_par: on the worker threads when the batch has several
# tokens, in no order.  It is entered with rbp = the token's workspace and r12 = its
# index, may clobber every register, must touch only that token's workspace and
# activation slots, and sees no register of the routine around it.
# Tell pool_rows what the main thread reads after the next product: bytes off .. off + len
# of the first token's workspace.  Clobbers rax.
# The same for the norm weights of the next mixer (tensor entry in rax; only f32 weights
# are read where they lie).  Clobbers rax.

# Dump a workspace vector of the current token (inside TLOOP).

.bss
.balign 64
.lcomm side_body, 8                 // side_set: the body for side_run
.lcomm side_late, 8                 // the body side_done runs through tok_par (0 = none)
.lcomm tk_rd, TMAX*8                // the layout of a batch (lay_seg), per token: the state set it reads,
.lcomm tk_wr, TMAX*8                // the set it writes,
.lcomm tk_pos, TMAX*8               // its position,
.lcomm tk_s0, TMAX*8                // the first token of its sequence in the batch,
.lcomm tk_e, TMAX*8                 // the token after the last of its sequence,
.lcomm tk_cx, TMAX*8                // its sequence: mcx or mcx1
.lcomm tk_sa, TMAX*8                // the K and the V cache of its sequence in the current
.lcomm tk_sb, TMAX*8                // full-attention block (attn_tok)
.lcomm bt_big, 8                    // the batch keeps only its last state (more than N_SETS - 1 tokens; and one more, zzpart.s)
.lcomm cur_co, 8                    // 8 * index of the current block: offset in st_a .. st_p
.lcomm at_top, 8                    // full_attn: the highest position of the batch + 1
.lcomm ws0, 8                       // TMAX workspaces
.lcomm bt_ids, TMAX*4               // fwd_batch2: the ids of both sequences
.lcomm fb_two, 8                    // the pass is one of fwd_batch2,
.lcomm fb_na, 8                     // with so many tokens of the first
.lcomm fb_nb, 8                     // and of the second sequence
.lcomm ltab, N_BLK << LT_SHIFT
.lcomm mtp_tens, 8                  // the draft head: a tensor entry of its own (mtp_head_init)
.lcomm mtp_tmp, 8                   // its rows as gathered, until model_localize has copied them,
.lcomm mtp_tmpn, 8                  // and their bytes
.lcomm g_tab, 6*8                   // token_embd, output, output_hc_norm, _down, _up, per_layer_token_embd
.lcomm cur_sr, 8
.lcomm cur_sp, 8
.lcomm sc_q, 8                      // scoring job: query, pooled keys, pools of node 0
.lcomm sc_pk, 8
.lcomm sc_half, 8
.lcomm q_scores, 8                  // -> score of every pool, per token of the batch (model_init)
.lcomm sc_n, TMAX*8                 // per token: the pools it scores, 0 = it attends to every cell
.lcomm qsa_iqn, 8                   // norm weights of the indexer query
.lcomm q_cs, 64*4
.lcomm tp_fn, 8                     // tok_par: the routine, tokens of node 0, two values
.lcomm tp_r0, 8                     // a body may read (set by the routine around it)
.lcomm tp_a, 8
.lcomm tp_b, 8
.lcomm ex_cnt, 256*4                // batch: tokens per expert, first item, fill cursor
.lcomm ex_start, 257*4
.lcomm ex_fill, 256*4
.lcomm ex_items, TMAX*8*4           // (token << 8) | rank in the token's choice, grouped by expert
.lcomm cur_lt, 8
.lcomm cur_sa, 8
.lcomm cur_sb, 8
.lcomm cur_il, 8
.lcomm cur_sub, 8                   // 0 = attention half, 1 = feed-forward half of a block
.lcomm cur_lidx, 8                  // index of the block among the linear-attention blocks
.lcomm n_vocab, 8
.lcomm dj_src, 8                    // delta job: state read, state written, workspace
.lcomm dj_dst, 8
.lcomm dj_ws, 8
.lcomm dj_nt, 8                     // 1: write the state past the caches
.lcomm djb_off, 8                   // batch delta job: offset of the block's delta-net state in a set
.lcomm djb_all, 8                   // 1: every token's version of the state is kept
.lcomm namebuf, 128
.lcomm loc_new, MAX_TENSORS*8       // new address of every tensor, 0 = not copied
.lcomm loc_both, 8
.globl lossy_bits
.lcomm lossy_bits, 8                // 0, or 6 / 5 / 4: bits per value for the Q8_0 tensors
.lcomm lossy_L, 8
.lcomm lossy_rs, 8
.lcomm lossy_tab, 256
.globl dump_logits_only
.lcomm dump_logits_only, 8
.globl head_last
.globl bt                           // zzwith.s
.globl lay_solo, tk_e, tk_wr, tk_rd, sets, bt_tok, prev1, prev2, N_SETS, HCD, O_RING, O_nv // zzpart.s
.lcomm head_last, 8                 // 0: all logits, 1: last only, 2: no logits (intermediate prefill)
.lcomm bt_save, 8
.lcomm ws_shift, 8
.lcomm gam_p, 8
.lcomm cvw_p, 8
.lcomm route, 8                     // test hook: forced expert choice, or 0
.lcomm route_n, 8                   // number of i32 entries in it
.balign 32
.lcomm gam, HCD*4                   // a norm weight vector
.lcomm ple_gk, HCD*4                // PLE: norm weights of key and query (the third is gam)
.lcomm ple_gq, HCD*4
.lcomm mtp_ge, 8                    // mtp_input: norm weights of the embedding and of the hidden state
.lcomm mtp_gh, 8
.lcomm cvw, 4*HCD*4                 // conv weights [4, 8192]
.lcomm t32a, 32*4
.lcomm t32b, 32*4

.balign 64
# What one sequence has in the model.  The routines work on the sequence in mcx; a second
# one lies in mcx1 (model_swap exchanges the two) and takes part in a pass through
# fwd_batch2, where every token of the batch has its sequence in tk_cx.
mcx:
sets:
    .space N_SETS*8                 // the state sets; sets[0] is the committed state
st_a:
    .space N_BLK*8                  // full-attention blocks: K cache, f16, 512 per token
st_b:
    .space N_BLK*8                  // full-attention blocks: V cache, f16, 512 per token
st_r:
    .space N_BLK*8                  // raw indexer keys of the last 32 positions, 32 x 128 f32, see qsa_pool
st_p:
    .space N_BLK*8                  // pooled indexer keys, 128 f32 per pool of 4 tokens
n_past:
    .space 8                        // committed tokens = position of the sequence's next token
prev1:
    .space 8                        // last committed token id, -1 when there is none
prev2:
    .space 8
bt:
    .space 8                        // tokens of the sequence in the last batch (during a pass: of the batch)
bt_tok:
    .space 8                        // their ids (u32)
ws_base:
    .space 8                        // the workspace of the first of them (during a pass: of the batch)
mtp_tok:
    .space 8
mtp_tok2:
    .space 8
mtp_p:
    .space 8
mtp_hs:
    .space 8                        // -> HCD*4 bytes, see mtp_draft
mtp_h:
    .space 8                        // -> (TMAX+1)*HCD*4: hidden states for the MTP block, see mtp_fill
.balign 64
mcx_end:
mcx1:
    .space mcx_end - mcx

.data
.balign 8
dump_fd:
    .quad -1
.globl ws_size, o_logits, mtp_rows, mtp_ids
mtp_rows:
    .quad 32768                     // rows of the output layer the draft head computes
mtp_ids:
    .quad 0                         // -> u32 per row of the draft head: its token id
state_size:
    .quad SET_SIZE + 11*32*128*4 + HCD*4 + 16
ws_size:
    .quad WS_SIZE
o_logits:
    .quad O_logits

.text
.globl mtp_follow, par_copy, SET_SIZE
.globl model_init, model_localize, fwd_batch, fwd_commit, dump_open, route_load
.globl loc_type, loc_skip, loc_q8_main, loc_next, g_tab, cur_lt, ex_cnt, X_FGE, X_FDE, tab_local // zenv.s
.globl loc_new, ltab, cur_il, LT_SHIFT // zzwake.s
.globl O_top_w, O_lg, route         // zzfew.s
.globl model_init_go, ple_mul, ple_off, ple_voc // zhparam.s
.globl fwd_batch2, model_swap
.globl mtp_fill, mtp_commit, mtp_draft, mtp_draft_end
.globl n_vocab, n_past, ws_base, model_reset, state_save, state_restore, state_size, state_hash
.globl ctx_save, ctx_load, ctx_size, st_a, st_b, st_p

# Open the dump file.  rdi = path.  Clobbers rax, rcx, rdx, rsi, rdi, r11.
dump_open:
    mov eax, #2
    mov esi, #0x241                 // O_WRONLY | O_CREAT | O_TRUNC
    mov edx, #0644
    SYS_OPEN
    tbnz rax, #63, 1f
    adrp t0, dump_fd
    str rax, [t0, :lo12:dump_fd]
    ret
1:  LA rsi, e_dump
    b die

# Test hook: take the experts of every block from a file instead of the engine's own top-8.
# The file holds i32 expert ids, 8 per block, 40 blocks per position.  The weights still
# come from the engine's own router probabilities.  rdi = path.
# Clobbers rax, rcx, rdx, rsi, rdi, r8-r11.
route_load:
    PUSH x30
    bl map_file
    adrp t0, route
    str rax, [t0, :lo12:route]
    lsr rdx, rdx, #2
    adrp t0, route_n
    str rdx, [t0, :lo12:route_n]
    POP x30
    ret

# Write rdx bytes at rsi to the dump file.  Clobbers rax, rcx, rdx, rsi, rdi, r11.
dump_write:
1:  cbz rdx, 2f
    adrp t0, dump_fd
    ldr rdi, [t0, :lo12:dump_fd]
    SYSCALL SYS_write
    cmp rax, #0
    b.le 3f
    add rsi, rsi, rax
    sub rdx, rdx, rax
    b 1b
2:  ret
3:  LA rsi, e_dump
    b die

# Append one record to the dump file, when one is open: a 40-byte header (name[24], block
# i32, half i32, position i32, count i32) and count 4-byte values.
# rdi = name, rsi = values, rdx = count, rcx = index of the token in the batch.
# Clobbers rax, rcx, rdx, rsi, rdi, r8, r9, r11.
dump_vec:
    PUSH x30
    adrp t1, dump_fd
    ldr t0, [t1, :lo12:dump_fd]
    tbnz t0, #63, 9f
    adrp t1, dump_logits_only
    ldr t0, [t1, :lo12:dump_logits_only]
    cbz t0, 10f
    adrp t1, n_vocab
    ldr t0, [t1, :lo12:n_vocab]
    cmp rdx, t0
    b.ne 9f
10: mov r8, rsi
    mov r9, rdx
    sub sp, sp, #48
    adrp t1, n_past
    ldr t0, [t1, :lo12:n_past]
    add rcx, rcx, t0
    str ecx, [sp, #32]
    movi v0.4s, #0
    str q0, [sp]
    str q0, [sp, #8]
    mov ecx, #0
1:  ldrb eax, [rdi, rcx]
    cbz eax, 2f
    strb eax, [sp, rcx]
    add ecx, ecx, #1
    cmp ecx, #23
    b.lo 1b
2:  adrp t0, cur_il
    ldr eax, [t0, :lo12:cur_il]
    str eax, [sp, #24]
    adrp t0, cur_sub
    ldr eax, [t0, :lo12:cur_sub]
    str eax, [sp, #28]
    str r9d, [sp, #36]
    mov rsi, sp
    mov edx, #40
    bl dump_write
    mov rsi, r8
    lsl rdx, r9, #2
    bl dump_write
    add sp, sp, #48
9:  POP x30
    ret

# rsi = adapter target name (NUL-terminated).
# eax = 1 matmul, 2 embedding lookup, 3 convolution, 0 unsupported.
# Clobbers caller-saved registers.
.globl model_lora_kind
model_lora_kind:
    PUSH x30
    PUSH rbx
    PUSH r12
    mov r12, rsi
    mov ebx, #0
1:  LA rax, gn_tab
    ldr rdi, [rax, rbx, lsl #3]
    mov rsi, r12
    bl str_eq
    b.eq 2f
    add ebx, ebx, #1
    cmp ebx, #6
    b.lo 1b
    b 3f
2:  mov eax, #2
    cbz ebx, 9f
    cmp ebx, #5
    b.eq 9f
    mov eax, #0
    cmp ebx, #2
    b.eq 9f
    mov eax, #1
    b 9f
3:  mov rsi, r12
    ldr t0w, [rsi]
    movz t1w, #0x6c62
    movk t1w, #0x2e6b, lsl #16
    cmp t0w, t1w
    b.ne 8f
    add rsi, rsi, #4
    ldrb eax, [rsi]
    sub eax, eax, #'0'
    cmp eax, #9
    b.hi 8f
    mov ecx, #0
4:  ldrb eax, [rsi]
    sub eax, eax, #'0'
    cmp eax, #9
    b.hi 5f
    mov t0w, #10
    mul ecx, ecx, t0w
    add ecx, ecx, eax
    cmp ecx, #40
    b.hi 8f
    add rsi, rsi, #1
    b 4b
5:  ldrb t0w, [rsi]
    cmp t0w, #'.'
    b.ne 8f
    add r12, rsi, #1
    mov ebx, #0
6:  LA rax, sfx_tab
    ldr rdi, [rax, rbx, lsl #3]
    mov rsi, r12
    bl str_eq
    b.eq 7f
    add ebx, ebx, #1
    cmp ebx, #N_SFX
    b.lo 6b
    b 8f
7:  mov eax, #3
    cmp ebx, #X_CONV
    b.eq 9f
    cmp ebx, #X_PCONV
    b.eq 9f
    movz rax, #0x7ff6
    movk rax, #0x19f4, lsl #16
    movk rax, #0x626, lsl #32
    lsr t0, rax, rbx
    and t0, t0, #1
    cmp xzr, t0
    cset eax, lo
    b 9f
8:  mov eax, #0
9:  POP r12
    POP rbx
    POP x30
    ret

# Find every tensor the forward pass uses and allocate the per-block state.  Before that
# the numbers the engine is built for are compared with the metadata of the files
# (hp_check, zhparam.s).  Stops with a message on a number, a tensor or a shape that is
# not the engine's.
# Call once, after the model files are loaded.  Clobbers all caller-saved registers.
model_init:
    b hp_check                      // (zhparam.s) the engine's numbers against the metadata of
model_init_go:
                                    // the files; it comes back with rbx, r12 and r13 pushed,
    PUSH r14                        // which the jump took the place of
    mov r12d, #0
1:  LA rax, gn_tab
    ldr rsi, [rax, r12, lsl #3]
    mov r14, rsi
    bl find_tensor
    cbz rax, .Lmissing
    LA rcx, g_tab
    str rax, [rcx, r12, lsl #3]
    mov rsi, r12
    lsl rsi, rsi, #5
    LA rcx, gn_dims
    add rsi, rsi, rcx
    bl dims_ok
    add r12, r12, #1
    cmp r12, #6
    b.lo 1b
    adrp t0, g_tab                  // token_embd [2048, vocab]
    ldr rax, [t0, :lo12:g_tab]
    adrp t0, g_tab+8                // output [2048, vocab]
    ldr rcx, [t0, :lo12:g_tab+8]
    ldr t0, [rax, #T_DIMS]
    cmp t0, #D
    b.ne .Lshape
    ldr t0, [rcx, #T_DIMS]
    cmp t0, #D
    b.ne .Lshape
    ldr rax, [rax, #(T_DIMS+8)]
    ldr t0, [rcx, #(T_DIMS+8)]
    cmp rax, t0
    b.ne .Lshape
    cmp rax, #262144
    b.hi .Lshape
    LA t1, tok_n                    // with a tokenizer: a piece for every id of the output
    ldr t0, [t1]
    cbz t0, .Lvoc_ok
    LA t1, tok_n
    ldr t0, [t1]
    cmp rax, t0
    b.hi .Lshape
.Lvoc_ok:
    adrp t0, n_vocab
    str rax, [t0, :lo12:n_vocab]
    mov t0, #-1
    adrp t1, prev1
    str t0, [t1, :lo12:prev1]
    mov t0, #-1
    adrp t1, prev2
    str t0, [t1, :lo12:prev2]

    mov r12d, #0                    // block
2:  mov rbx, #(REQ_ALL | REQ_L)
    mov eax, r12d
    and eax, eax, #3
    cmp eax, #3
    b.ne 3f
    movz rbx, #0x3fff
    movk rbx, #0x7e0, lsl #16
    movk rbx, #0x1e, lsl #32
3:  cmp r12d, #40
    b.ne 31f
    movz rbx, #0x3fff
    movk rbx, #0x7e0, lsl #16
    movk rbx, #0x1e, lsl #32
    mov rax, #REQ_M
    orr rbx, rbx, rax
31: cmp r12d, #1
    b.ne 4f
    mov rax, #REQ_P
    orr rbx, rbx, rax
4:  mov r13d, #0                    // slot
5:  LA rdi, namebuf
    LA t0, s_blk
    ldr eax, [t0]
    str eax, [rdi]
    add rdi, rdi, #4
    mov eax, r12d
    cmp eax, #10
    b.lo 6f
    mov edx, #0
    mov ecx, #10
    udiv t0w, eax, ecx
    msub edx, t0w, ecx, eax
    mov eax, t0w
    add eax, eax, #'0'
    strb eax, [rdi]
    add rdi, rdi, #1
    mov eax, edx
6:  add eax, eax, #'0'
    strb eax, [rdi]
    mov t0w, #'.'
    strb t0w, [rdi, #1]
    add rdi, rdi, #2
    LA rax, sfx_tab
    ldr rsi, [rax, r13, lsl #3]
7:  ldrb t0w, [rsi]
    bfi rax, t0, #0, #8
    strb eax, [rdi]
    add rsi, rsi, #1
    add rdi, rdi, #1
    uxtb t0w, eax
    cbnz t0w, 7b
    LA rsi, namebuf
    mov r14, rsi
    bl find_tensor
    cbnz rax, 8f
    lsr t0, rbx, r13
    tbnz t0, #0, .Lmissing
    b 81f
8:  mov rsi, r13
    lsl rsi, rsi, #5
    LA rcx, sfx_dims
    add rsi, rsi, rcx
    bl dims_ok
81: mov rcx, r12
    lsl rcx, rcx, #LT_SHIFT
    LA rdx, ltab
    add rdx, rdx, rcx
    str rax, [rdx, r13, lsl #3]
    add r13, r13, #1
    cmp r13, #N_SFX
    b.lo 5b
    cmp r12d, #40                   // caches of a full-attention block (the MTP block is one)
    b.eq 91f
    mov eax, r12d
    and eax, eax, #3
    cmp eax, #3
    b.ne 10f
91: mov edi, #(MAX_CTX*1024)        // K cache (memory is used as the context grows)
    bl alloc
    LA rcx, st_a
    str rax, [rcx, r12, lsl #3]
    mov edi, #(MAX_CTX*1024)        // V cache
    bl alloc
    LA rcx, st_b
    str rax, [rcx, r12, lsl #3]
    mov edi, #(32*128*4)
    bl alloc
    LA rcx, st_r
    str rax, [rcx, r12, lsl #3]
    mov edi, #((MAX_CTX/4)*512)
    bl alloc
    LA rcx, st_p
    str rax, [rcx, r12, lsl #3]
10: add r12, r12, #1
    cmp r12, #N_BLK
    b.lo 2b
    mov r12d, #0                    // state sets
11: movz edi, #0x8000
    movk edi, #0x3f1, lsl #16
    bl alloc
    LA rcx, sets
    str rax, [rcx, r12, lsl #3]
    add r12, r12, #1
    cmp r12, #N_SETS
    b.lo 11b
    mov rdi, #(TMAX*WS_SIZE)
    bl alloc
    adrp t0, ws_base
    str rax, [t0, :lo12:ws_base]
    adrp t0, ws0
    str rax, [t0, :lo12:ws0]
    mov edi, #(2*TMAX*(MAX_CTX/4)*4+TMAX*2048) // and as much again for qsa_sel, then the
    bl alloc                        // indexer queries of a batch side by side (score_job)
    adrp t0, q_scores
    str rax, [t0, :lo12:q_scores]
    movz edi, #0x8000               // the hidden states for the MTP block, both sequences
    movk edi, #0x40, lsl #16
    bl alloc
    adrp t0, mtp_h
    str rax, [t0, :lo12:mtp_h]
    movz edi, #0x8000
    movk edi, #0x40, lsl #16
    bl alloc
    adrp t0, mcx1+(mtp_h-mcx)
    str rax, [t0, :lo12:mcx1+(mtp_h-mcx)]
    mov edi, #(HCD*4)
    bl alloc
    adrp t0, mtp_hs
    str rax, [t0, :lo12:mtp_hs]
    mov edi, #(HCD*4)
    bl alloc
    adrp t0, mcx1+(mtp_hs-mcx)
    str rax, [t0, :lo12:mcx1+(mtp_hs-mcx)]
    mov r12d, #0                    // the second sequence: its caches (memory is used as
12: LA rcx, st_a                    // far as it grows) and its sets
    ldr t0, [rcx, r12, lsl #3]
    cbz t0, 13f
    mov edi, #(MAX_CTX*1024)
    bl alloc
    LA rcx, mcx1+(st_a-mcx)
    str rax, [rcx, r12, lsl #3]
    mov edi, #(MAX_CTX*1024)
    bl alloc
    LA rcx, mcx1+(st_b-mcx)
    str rax, [rcx, r12, lsl #3]
    mov edi, #(32*128*4)
    bl alloc
    LA rcx, mcx1+(st_r-mcx)
    str rax, [rcx, r12, lsl #3]
    mov edi, #((MAX_CTX/4)*512)
    bl alloc
    LA rcx, mcx1+(st_p-mcx)
    str rax, [rcx, r12, lsl #3]
13: add r12, r12, #1
    cmp r12, #N_BLK
    b.lo 12b
    mov r12d, #0
14: movz edi, #0x8000
    movk edi, #0x3f1, lsl #16
    bl alloc
    LA rcx, mcx1+(sets-mcx)
    str rax, [rcx, r12, lsl #3]
    add r12, r12, #1
    cmp r12, #N_SETS
    b.lo 14b
    mov t0, #-1
    adrp t1, mcx1+(prev1-mcx)
    str t0, [t1, :lo12:mcx1+(prev1-mcx)]
    mov t0, #-1
    adrp t1, mcx1+(prev2-mcx)
    str t0, [t1, :lo12:mcx1+(prev2-mcx)]
    adrp t0, ws0
    ldr rax, [t0, :lo12:ws0]
    adrp t0, mcx1+(ws_base-mcx)
    str rax, [t0, :lo12:mcx1+(ws_base-mcx)]
    bl mtp_head_init
    POP r14
    POP r13
    POP r12
    POP rbx
    POP x30
    ret
.Lmissing:
                                    // r14 = the name
    mov edx, #0
1:  ldrb t0w, [r14, rdx]
    cbz t0w, 2f
    add rdx, rdx, #1
    b 1b
2:  mov eax, #SYS_write
    mov edi, #2
    mov rsi, r14
    SYSCALL SYS_write
    LA rsi, e_missing
    POP x30
    b die
.Lshape:
    LA rsi, e_shape
    POP x30
    b die
.Ldims:
                                    // r14 = the name
    mov edx, #0
1:  ldrb t0w, [r14, rdx]
    cbz t0w, 2f
    add rdx, rdx, #1
    b 1b
2:  mov eax, #SYS_write
    mov edi, #2
    mov rsi, r14
    SYSCALL SYS_write
    LA rsi, e_dims
    b die

# Copy the weights the products read into private memory, placed like the row jobs use
# them: thread t of a node copies its share of that node's half of every matrix, so the
# pages land on the node that will read them.  Q8_0 rows are rearranged on the way
# (GT_Q8R: scales first, then values, those of four blocks interleaved; lossless), K blocks
# are stored with the weights of every two sub-blocks interleaved (GT_Q4KP, GT_Q5KP, GT_Q6KP;
# lossless) or, with the option lossy_bits = 6, 5 or 4, Q8_0 rows are
# stored with that many bits per value (GT_N6 / GT_N5 / GT_N4; not lossless).  The two
# lookup tables (token_embd, per_layer_token_embd) stay in the mapped file, unless -P asks
# for their copy (tab_local).
# Call once, after model_init.  Clobbers all caller-saved registers.
model_localize:
    PUSH x30
    PUSH rbx
    PUSH r12
    PUSH r13
    mov r12d, #0                    // rows of every matrix that go to node 0: half, or
90: LA t1, n_tensors                // node_split / 256 of a matrix the products give out
    ldr t0, [t1]
    cmp r12, t0
    b.hs 92f                        // in fixed shares (blas.s)
    mov rbx, r12
    lsl rbx, rbx, #T_SHIFT
    LA rax, tensors
    add rbx, rbx, rax
    ldr r13, [rbx, #(T_DIMS+8)]
    lsr r13, r13, #1
    LA t1, pool_n
    ldr t0, [t1]
    cmp t0, #2
    b.lo 91f
    ldr t0, [rbx, #(T_DIMS+16)]
    cmp t0, #1
    b.ne 91f
    ldr t0, [rbx, #(T_DIMS+24)]
    cmp t0, #1
    b.ne 91f
    bl env_loc_type
    mov edi, eax
    ldr rsi, [rbx, #T_DIMS]
    bl type_row_bytes
    ldr t0, [rbx, #(T_DIMS+8)]
    mul rax, rax, t0
    adrp t1, mv_static
    ldr t0, [t1, :lo12:mv_static]
    cmp rax, t0
    b.hs 91f
    ldr r13, [rbx, #(T_DIMS+8)]
    adrp t1, node_split
    ldr t0, [t1, :lo12:node_split]
    mul r13, r13, t0
    lsr r13, r13, #8
91: LA rax, t_split
    str r13, [rax, r12, lsl #3]
    add r12, r12, #1
    b 90b
92: adrp t0, lossy_bits             // table for the lossy formats: int8 value -> stored value
    ldr rax, [t0, :lo12:lossy_bits]
    cbz rax, 2f
    mov ecx, #1
    sub rdx, rax, #1
    mov t0, rcx
    mov rcx, rdx
    mov rdx, t0
    lsl rdx, rdx, rcx               // L = 2^(bits - 1)
    adrp t0, lossy_L
    str rdx, [t0, :lo12:lossy_L]
    sub eax, edx, #1
    scvtf s1, eax
    adrp t0, f_127                  // (L - 1) / 127
    ldr s31, [t0, :lo12:f_127]
    fdiv s1, s1, s31
    adrp t0, f_one
    ldr s2, [t0, :lo12:f_one]
    fdiv s2, s2, s1
    adrp t0, lossy_rs               // scale factor for the block scales
    str s2, [t0, :lo12:lossy_rs]
    LA rsi, lossy_tab
    mov rcx, #-128
1:  scvtf s0, ecx
    fmul s0, s0, s1
    F2I fcvtns, eax, s0, t0w, t1w
    add eax, eax, edx
    mov r8d, #1
    cmp eax, r8d
    csel eax, r8d, eax, lt
    add t0, rsi, rcx
    strb eax, [t0, #128]
    add rcx, rcx, #1
    cmp rcx, #128
    b.lt 1b
2:  mov r12d, #0                    // tensor index
    mov r13d, #0                    // bytes so far
1:  LA t1, n_tensors
    ldr t0, [t1]
    cmp r12, t0
    b.hs 3f
    mov rbx, r12
    lsl rbx, rbx, #T_SHIFT
    LA rax, tensors
    add rbx, rbx, rax
    adrp t1, g_tab
    ldr t0, [t1, :lo12:g_tab]
    cmp rbx, t0
    b.eq 2f
    adrp t1, g_tab+40
    ldr t0, [t1, :lo12:g_tab+40]
    cmp rbx, t0
    b.eq 2f
    bl env_loc_pick                 // loc_type, or on to loc_skip: an expert stack that
    mov edi, eax                    // stays in the mapped file (zenv.s)
    ldr rsi, [rbx, #T_DIMS]
    bl type_row_bytes
    ldr t0, [rbx, #(T_DIMS+8)]
    mul rax, rax, t0
    ldr t0, [rbx, #(T_DIMS+16)]
    mul rax, rax, t0
    ldr t0, [rbx, #(T_DIMS+24)]
    mul rax, rax, t0
    LA rcx, loc_new
    add rdx, r13, #1                // offset + 1 for now, 0 stays "not copied"
    str rdx, [rcx, r12, lsl #3]
    add r13, r13, rax
    add r13, r13, #4095
    and r13, r13, #0xfffffffffffff000
loc_skip:
2:  add r12, r12, #1
    b 1b
3:  mov rdi, r13
    bl alloc
    LA rcx, loc_new
    mov r12d, #0
4:  LA t1, n_tensors
    ldr t0, [t1]
    cmp r12, t0
    b.hs 5f
    ldr rdx, [rcx, r12, lsl #3]
    cbz rdx, 6f
    add rdx, rdx, rax
    sub rdx, rdx, #1
    str rdx, [rcx, r12, lsl #3]
6:  add r12, r12, #1
    b 4b
5:  adrp t0, loc_both
    str xzr, [t0, :lo12:loc_both]
    LA rdi, loc_job
    bl pool_run
    LA t1, pool_n
    ldr t0, [t1]
    cmp t0, #1
    b.hi 10f
    mov t0, #1                      // one thread: it also does the part of node 1
    adrp t1, loc_both
    str t0, [t1, :lo12:loc_both]
    mov edi, #0
    bl loc_job
10: mov r12d, #0                    // switch every copied tensor to its copy
7:  LA t1, n_tensors
    ldr t0, [t1]
    cmp r12, t0
    b.hs 9f
    LA rcx, loc_new
    ldr rdx, [rcx, r12, lsl #3]
    cbz rdx, 8f
    mov rbx, r12
    lsl rbx, rbx, #T_SHIFT
    LA rax, tensors
    add rbx, rbx, rax
    bl env_loc_type
    str rdx, [rbx, #T_DATA]
    str eax, [rbx, #T_TYPE]
8:  add r12, r12, #1
    b 7b
9:  adrp t0, mtp_tmp                // the draft head's rows as gathered: copied now
    ldr rdi, [t0, :lo12:mtp_tmp]
    cbz rdi, 11f
    adrp t0, mtp_tmpn
    ldr rsi, [t0, :lo12:mtp_tmpn]
    SYSCALL SYS_munmap
    adrp t0, mtp_tmp
    str xzr, [t0, :lo12:mtp_tmp]
11: bl env_tab_local                // tab_local (not under INFERASM_TEST=localize, zenv.s)
    POP r13
    POP r12
    POP rbx
    POP x30
    ret

# The end of model_localize: a warm-up pass, and with tab_mem set (-P) the two lookup
# tables (token_embd, per_layer_token_embd) are copied into private memory too.  A token
# reads 17 of their rows; where the file lies on a filesystem with large compressed
# records, a row that is not in the page cache costs most of a millisecond, and the page
# cache does not keep 10 GB of rows read once (D54).  The copy is a row job over pieces
# of TL_CH bytes.  Clobbers all caller-saved registers.
.equ TL_CH, 1 << 20
.section tabvars,"aw",@nobits       // after .bss: nothing there moves
.globl tab_mem
tab_mem:
    .space 8                        // -P
tl_dst:
    .space 8
tl_src:
    .space 8
tl_len:
    .space 8
tl_half:
    .space 8
mtp_bits:
    .space 8                        // one bit per token: the draft head holds it
mtp_dynp:
    .space 8                        // mtp_follow: the next of its rows
at_fill:
    .space 8                        // full_attn: only the caches (mtp_fill)
pc_dst:
    .space 8                        // par_copy
pc_src:
    .space 8
pc_len:
    .space 8
pc_half:
    .space 8
.text
tab_local:
    PUSH x30
    PUSH rbx
    PUSH r12
    adrp t1, route                  // (the pass chooses its own experts)
    ldr t0, [t1, :lo12:route]
    PUSH t0
    adrp t0, route
    str xzr, [t0, :lo12:route]
    mov t0, #1                      // (every version of the delta-net state is written)
    LA t1, djf_off
    str t0, [t1]
    LA rdi, tl_ids                  // first a pass of 16 tokens that leaves nothing behind:
    mov esi, #16                    // the state sets, workspaces and caches are touched by
    bl fwd_batch                    // the threads that use them while their nodes still have
    LA t0, djf_off
    str xzr, [t0]
    bl model_reset                  // free memory; later, and after the tables, they would
    POP t0                          // land where some is left
    adrp t1, route
    str t0, [t1, :lo12:route]
    LA t1, tab_mem
    ldr t0, [t1]
    cbz t0, 8f
    adrp t0, g_tab
    ldr rbx, [t0, :lo12:g_tab]
    bl 1f
    adrp t0, g_tab+40
    ldr rbx, [t0, :lo12:g_tab+40]
    bl 1f
8:  mov eax, #0                     // the timers start after this
    LA rdi, prof
    mov ecx, #16
    REP_STOSQ
    LA rdi, prof2
    mov ecx, #(32*3)
    REP_STOSQ
    LA rdi, prof_sj
    mov ecx, #7
    REP_STOSQ
    POP r12
    POP rbx
    POP x30
    ret
tl_ids:
    .long 760, 6511, 314, 9338, 369, 11751, 13, 561, 6511, 314, 9564, 369, 19241, 13, 561, 6511
.balign 4
1:  PUSH x30
    ldr edi, [rbx, #T_TYPE]
    ldr rsi, [rbx, #T_DIMS]
    bl type_row_bytes
    ldr t0, [rbx, #(T_DIMS+8)]      // bytes of the table
    mul rax, rax, t0
    mov r12, rax
    mov rdi, rax
    bl alloc
    LA t0, tl_dst
    str rax, [t0]
    ldr rcx, [rbx, #T_DATA]
    LA t0, tl_src
    str rcx, [t0]
    LA t0, tl_len
    str r12, [t0]
    add rax, r12, #1044480
    add rax, rax, #4095
    lsr rax, rax, #20               // pieces: half to the threads of each node
    mov rsi, rax
    lsr rsi, rsi, #1
    LA t0, tl_half
    str rsi, [t0]
    mov rdx, rax
    sub rdx, rdx, rsi
    LA rdi, tl_job
    mov ecx, #1
    bl pool_rows
    LA t0, tl_dst
    ldr rax, [t0]
    str rax, [rbx, #T_DATA]
    POP x30
    ret
# rdi = node, rsi = first piece, rdx = end piece (of the node's half).
tl_job:
    LA t0, tl_half
    ldr rax, [t0]
    mul rdi, rdi, rax
    add rsi, rsi, rdi
    add rdx, rdx, rdi
1:  mov rax, rsi
    lsl rax, rax, #20
    LA t0, tl_len
    ldr rcx, [t0]
    sub rcx, rcx, rax
    cmp rcx, #1048576
    b.ls 2f
    mov ecx, #TL_CH
2:  PUSH rsi
    PUSH rdx
    LA t0, tl_src
    ldr rsi, [t0]
    add rsi, rsi, rax
    LA t0, tl_dst
    ldr rdi, [t0]
    add rdi, rdi, rax
    mov r8, rsi
    add r9, rsi, rcx
    REP_MOVSB
    add rdi, r8, #4095              // the pages of the file that this piece brought into the
    and rdi, rdi, #0xfffffffffffff000 // page cache are given back at once (MADV_PAGEOUT; pages
    and r9, r9, #0xfffffffffffff000 // another process has mapped stay): 10 GB of them would
    mov rsi, r9                     // fill a node, and what is allocated later would land
    subs rsi, rsi, rdi              // on the other one
    b.ls 3f
    mov edx, #21
    SYS_MADVISE
3:  POP rdx
    POP rsi
    add rsi, rsi, #1
    cmp rsi, rdx
    b.lo 1b
    ret

# The draft head as a tensor of its own: the rows mtp_ids[0 .. mtp_rows) of the output
# layer, gathered, and appended to the tensor table, so that model_localize places half of
# it on each node like any matrix.  (Read in place, the first rows of the output layer all
# lie in node 0's half, and node 1's threads would fetch their share across the link.)
# mtp_ids: the numbers in the -F file in order (repeats skipped), then the lowest ids not
# listed; without -F the first mtp_rows ids.  Called at the end of model_init.
# Clobbers all caller-saved registers.
mtp_head_init:
    PUSH x30
    PUSH rbx
    PUSH r12
    PUSH r13
    PUSH r14
    adrp t0, g_tab+8                // output [2048, vocab]
    ldr rbx, [t0, :lo12:g_tab+8]
    ldr edi, [rbx, #T_TYPE]
    ldr rsi, [rbx, #T_DIMS]
    bl type_row_bytes
    mov r12, rax                    // bytes per row
    adrp t0, mtp_rows
    ldr rdi, [t0, :lo12:mtp_rows]
    lsl rdi, rdi, #2
    bl alloc
    adrp t0, mtp_ids
    str rax, [t0, :lo12:mtp_ids]
    adrp t0, n_vocab                // one bit per token: taken
    ldr rdi, [t0, :lo12:n_vocab]
    add rdi, rdi, #63
    lsr rdi, rdi, #3
    bl alloc
    mov r13, rax
    LA t0, mtp_bits
    str rax, [t0]
    mov r14d, #0                    // ids taken
    adrp t0, mtp_list
    ldr rdi, [t0, :lo12:mtp_list]
    cbz rdi, 5f
    bl map_file
    mov rsi, rax
    add r8, rax, rdx                // end of the text
4:  cmp rsi, r8                     // skip to the next number
    b.hs 5f
    ldrb ecx, [rsi]
    sub ecx, ecx, #'0'
    cmp ecx, #9
    b.ls 41f
    add rsi, rsi, #1
    b 4b
41: mov eax, #0
42: mov t0, #10
    mul rax, rax, t0
    add rax, rax, rcx
    add rsi, rsi, #1
    cmp rsi, r8
    b.hs 43f
    ldrb ecx, [rsi]
    sub ecx, ecx, #'0'
    cmp ecx, #9
    b.ls 42b
43: adrp t1, n_vocab
    ldr t0, [t1, :lo12:n_vocab]
    cmp rax, t0
    b.hs 8f
    lsr t0, rax, #6
    add t1, r13, t0, lsl #3
    ldr t2, [t1]
    lsr t3, t2, rax
    and t3, t3, #1
    cmp xzr, t3
    mov t4, #1
    lsl t4, t4, rax
    orr t2, t2, t4
    str t2, [t1]
    b.lo 4b                         // listed before
    adrp t0, mtp_ids
    ldr rdx, [t0, :lo12:mtp_ids]
    str eax, [rdx, r14, lsl #2]
    add r14, r14, #1
    adrp t1, mtp_rows
    ldr t0, [t1, :lo12:mtp_rows]
    cmp r14, t0
    b.lo 4b
5:  mov eax, #0                     // the rest: the lowest ids not taken
6:  adrp t1, mtp_rows
    ldr t0, [t1, :lo12:mtp_rows]
    cmp r14, t0
    b.hs 2f
    adrp t1, n_vocab
    ldr t0, [t1, :lo12:n_vocab]
    cmp rax, t0
    b.hs 2f
    lsr t0, rax, #6
    add t1, r13, t0, lsl #3
    ldr t2, [t1]
    lsr t3, t2, rax
    and t3, t3, #1
    cmp xzr, t3
    mov t4, #1
    lsl t4, t4, rax
    orr t2, t2, t4
    str t2, [t1]
    b.lo 7f
    adrp t0, mtp_ids
    ldr rdx, [t0, :lo12:mtp_ids]
    str eax, [rdx, r14, lsl #2]
    add r14, r14, #1
7:  add rax, rax, #1
    b 6b
8:  LA rsi, e_list
    POP x30
    b die
2:  adrp t0, mtp_rows
    ldr rdi, [t0, :lo12:mtp_rows]
    mul rdi, rdi, r12
    adrp t0, mtp_tmpn
    str rdi, [t0, :lo12:mtp_tmpn]
    bl alloc
    adrp t0, mtp_tmp
    str rax, [t0, :lo12:mtp_tmp]
    mov rdi, rax
    mov r14d, #0                    // row of the draft head
3:  adrp t0, mtp_ids
    ldr rax, [t0, :lo12:mtp_ids]
    ldr esi, [rax, r14, lsl #2]
    mul rsi, rsi, r12
    ldr t0, [rbx, #T_DATA]
    add rsi, rsi, t0
    mov rcx, r12
    REP_MOVSB
    add r14, r14, #1
    adrp t1, mtp_rows
    ldr t0, [t1, :lo12:mtp_rows]
    cmp r14, t0
    b.lo 3b
    LA t0, n_tensors
    ldr rax, [t0]
    cmp rax, #4096
    b.hs 9f
    mov rdi, rax
    lsl rdi, rdi, #T_SHIFT
    LA rcx, tensors
    add rdi, rdi, rcx
    add rax, rax, #1
    LA t0, n_tensors
    str rax, [t0]
    adrp t0, mtp_tens
    str rdi, [t0, :lo12:mtp_tens]
    mov rsi, rbx                    // a copy of the output layer's entry, then its own
    mov ecx, #(1 << T_SHIFT)        // name, rows and data
    REP_MOVSB
    adrp t0, mtp_tens
    ldr rdi, [t0, :lo12:mtp_tens]
    LA rax, s_mtp_head
    str rax, [rdi]
    mov t0, #8
    str t0, [rdi, #T_NLEN]
    adrp t0, mtp_rows
    ldr rax, [t0, :lo12:mtp_rows]
    str rax, [rdi, #(T_DIMS+8)]
    adrp t0, mtp_tmp
    ldr rax, [t0, :lo12:mtp_tmp]
    str rax, [rdi, #T_DATA]
    mov rsi, rbx
    adrp t0, mtp_ids
    ldr rdx, [t0, :lo12:mtp_ids]
    bl lora_alias
    bl s1_init                      // Q6_K rows: stored with 4 bits (D78); then the first stage
    POP r14
    POP r13
    POP r12
    POP rbx
    POP x30
    ret
9:  LA rsi, e_head
    POP x30
    b die

# The draft head follows the conversation (D57): its last MTP_DYN rows go, in turn, to
# the tokens of a prompt that the head does not hold.  An answer repeats the names and
# words of its conversation, and a token without a row cannot be drafted: of the tokens of
# the framework's answers the head held 92.6%, with the prompt's tokens 99.7%.  A row is
# copied from the output layer as the products read it; the token that had the row leaves.
# Drafts change, the text does not.  Call between passes, or in mtp_draft while no product is under way (s1_head).
# rdi = token ids (u32), rsi = their number.  Clobbers all caller-saved registers.
.equ MTP_DYN, 2048                  // a power of two; a prompt of the framework brings 550
mtp_follow:
    PUSH x30
    PUSH rbx
    PUSH r12
    PUSH r13
    PUSH r14
    PUSH r15
    mov r14, rdi
    mov r15, rsi
    adrp t0, mtp_tens
    ldr rbx, [t0, :lo12:mtp_tens]
    cbz rbx, 9f
    adrp t1, mtp_rows
    ldr t0, [t1, :lo12:mtp_rows]
    cmp t0, #MTP_DYN
    b.ls 9f
    ldr edi, [rbx, #T_TYPE]
    ldr rsi, [rbx, #T_DIMS]
    bl type_row_bytes
    mov r12, rax                    // bytes of a row
    LA t0, mtp_bits
    ldr r13, [t0]
    mov r8d, #0
.Lmf_next:
1:  cmp r8, r15
    b.hs 9f
    ldr eax, [r14, r8, lsl #2]
    add r8, r8, #1
    bl s1_follow                    // (first stage) ends with: cmp rax, [rip+n_vocab]
    b.hs 1b
    lsr t0, rax, #6
    add t1, r13, t0, lsl #3
    ldr t2, [t1]
    lsr t3, t2, rax
    and t3, t3, #1
    cmp xzr, t3
    mov t4, #1
    lsl t4, t4, rax
    orr t2, t2, t4
    str t2, [t1]
    b.lo 1b                         // the head holds it
    LA t0, mtp_dynp                 // the next of the rows that follow
    ldr rdx, [t0]
    add rcx, rdx, #1
    and ecx, ecx, #(MTP_DYN-1)
    LA t0, mtp_dynp
    str rcx, [t0]
    adrp t1, mtp_rows
    ldr t0, [t1, :lo12:mtp_rows]
    add rdx, rdx, t0
    sub rdx, rdx, #MTP_DYN
    adrp t0, mtp_ids
    ldr r9, [t0, :lo12:mtp_ids]
    ldr ecx, [r9, rdx, lsl #2]      // the token that leaves
    lsr t0, rcx, #6
    add t1, r13, t0, lsl #3
    ldr t2, [t1]
    mov t3, #1
    lsl t3, t3, rcx
    bic t2, t2, t3
    str t2, [t1]
    str eax, [r9, rdx, lsl #2]
    mov rdi, rdx
    mul rdi, rdi, r12
    ldr t0, [rbx, #T_DATA]
    add rdi, rdi, t0
    LA t1, mtp_n4
    ldr t0, [t1]
    cbnz t0, n4_follow              // the row with 4 bits (D78)
    mov rsi, rax
    mul rsi, rsi, r12
    adrp t0, g_tab+8
    ldr r9, [t0, :lo12:g_tab+8]
    ldr t0, [r9, #T_DATA]
    add rsi, rsi, t0
    mov rcx, r12
    REP_MOVSB
    b 1b
9:  POP r15
    POP r14
    POP r13
    POP r12
    POP rbx
    POP x30
    ret

# Type a tensor has after model_localize.  rbx = tensor entry -> eax.  Clobbers nothing else.
loc_type:
    ldr eax, [rbx, #T_TYPE]
    cmp eax, #GT_Q8_0
    b.ne 2f
    ldr t0, [rbx, #T_DIMS]
    tst t0, #255
    b.ne 1f
    mov eax, #GT_Q8R
    adrp t1, lossy_bits
    ldr t0, [t1, :lo12:lossy_bits]
    cbz t0, 1f
    mov eax, #(GT_N6+6)
    adrp t1, lossy_bits
    ldr t0w, [t1, :lo12:lossy_bits]
    sub eax, eax, t0w
1:  ret
2:  cmp eax, #GT_Q4_K               // K blocks of rows of whole blocks: their private form
    b.lo 1b
    cmp eax, #GT_Q6KP
    b.hi 1b
    cmp eax, #GT_Q6_K
    b.hi 3f                         // (the numbers of the private forms, in a file)
    ldr t0, [rbx, #T_DIMS]
    tst t0, #255
    b.ne 1b
    add eax, eax, #(GT_Q4KP-GT_Q4_K)
    ret
3:  LA rsi, e_ktype
    b die

# Pool job of model_localize.  rdi = thread index.
loc_job:
    PUSH x30
    PUSH rbx
    PUSH rbp
    PUSH r12
    PUSH r13
    PUSH r14
    PUSH r15
    sub sp, sp, #96                 // 0: destination, 8: source row bytes, 16: first row of the
    mov ebp, #0                     // matrix, 24: destination row bytes, 32: stored type, 40: values
    LA t0, pool_half                // threads on the node
    ldr r14, [t0]
    mov r15, rdi                    // index among them
    adrp t1, loc_both
    ldr t0, [t1, :lo12:loc_both]
    cbz t0, 10f
    mov ebp, #1                     // second call of a single thread: all of node 1
    mov r14d, #1
    mov r15d, #0
    b 1f
10: cmp rdi, r14
    b.lo 1f
    mov ebp, #1
    sub r15, r15, r14
    LA t0, pool_n
    ldr rax, [t0]
    sub rax, rax, r14
    mov r14, rax
1:  mov r12d, #0
2:  LA t1, n_tensors
    ldr t0, [t1]
    cmp r12, t0
    b.hs 9f
    LA rax, loc_new
    ldr rax, [rax, r12, lsl #3]
    cbz rax, 8f
    str rax, [sp]
    mov rbx, r12
    lsl rbx, rbx, #T_SHIFT
    LA rax, tensors
    add rbx, rbx, rax
    ldr edi, [rbx, #T_TYPE]
    ldr rsi, [rbx, #T_DIMS]
    bl type_row_bytes
    str rax, [sp, #8]
    bl env_loc_type
    str rax, [sp, #32]
    mov edi, eax
    ldr rsi, [rbx, #T_DIMS]
    bl type_row_bytes
    str rax, [sp, #24]
    ldr r13, [rbx, #(T_DIMS+16)]
    ldr t0, [rbx, #(T_DIMS+24)]     // matrices
    mul r13, r13, t0
    str xzr, [sp, #16]
3:  ldr rdi, [rbx, #(T_DIMS+8)]     // rows of a matrix
    LA rax, t_split
    ldr rax, [rax, r12, lsl #3]
    mov r9d, #0                     // first row of this node
    cbz ebp, 4f
    mov r9, rax
    sub rdi, rdi, rax
    b 5f
4:  mov rdi, rax
5:  mov rsi, r15
    mov rcx, r14
    PUSH r9
    bl part_range                   // share of this thread: rax .. rdx
    POP r9
    subs rdx, rdx, rax
    b.eq 6f
    add rax, rax, r9
    ldr t0, [sp, #16]               // first row to copy, rdx rows
    add rax, rax, t0
    mov rsi, rax
    ldr t0, [sp, #8]
    mul rsi, rsi, t0
    ldr t0, [rbx, #T_DATA]
    add rsi, rsi, t0
    mov rdi, rax
    ldr t0, [sp, #24]
    mul rdi, rdi, t0
    ldr t0, [sp]
    add rdi, rdi, t0
    ldr eax, [sp, #32]
    ldr t0w, [rbx, #T_TYPE]
    cmp t0w, #GT_N6
    b.hs 79f                        // (the draft head, D78)
    cmp eax, #GT_Q8R
    b.eq 12f
    cmp eax, #GT_N6
    b.hs 20f
    sub ecx, eax, #15
    cmp ecx, #(GT_Q6KP-GT_Q4KP)
    b.ls 30f
79: ldr t0, [sp, #8]                // any other type: as it is
    mul rdx, rdx, t0
    mov rcx, rdx
    REP_MOVSB
    b 6f
12: b env_q8copy                    // Q8_0: r8 = the blocks of a row, and here again for
loc_q8_main:
                                    // values: of every four blocks, four values of each in
13: add r11, rdi, r8, lsl #1        // turn (kern_q8r)
    mov ecx, #0
14: ldrh eax, [rsi]
    strh eax, [rdi, rcx, lsl #1]
    mov r9, rcx
    and r9, r9, #0xfffffffffffffffc
    lsl r9, r9, #5
    add r9, r9, r11                 // the four blocks of this one
    mov eax, ecx
    and eax, eax, #3
    add r9, r9, rax, lsl #2
    ldr eax, [rsi, #(2+4*0)]
    str eax, [r9]
    ldr eax, [rsi, #(2+4*1)]
    str eax, [r9, #(16*1)]
    ldr eax, [rsi, #(2+4*2)]
    str eax, [r9, #(16*2)]
    ldr eax, [rsi, #(2+4*3)]
    str eax, [r9, #(16*3)]
    ldr eax, [rsi, #(2+4*4)]
    str eax, [r9, #(16*4)]
    ldr eax, [rsi, #(2+4*5)]
    str eax, [r9, #(16*5)]
    ldr eax, [rsi, #(2+4*6)]
    str eax, [r9, #(16*6)]
    ldr eax, [rsi, #(2+4*7)]
    str eax, [r9, #(16*7)]
    add rsi, rsi, #34
    add rcx, rcx, #1
    cmp rcx, r8
    b.lo 14b
    ldr t0, [sp, #24]
    add rdi, rdi, t0
    subs rdx, rdx, #1
    b.ne 13b
    b 6f
20: ldr r8, [rbx, #T_DIMS]          // Q8_0 -> fewer bits per value
    lsr r8, r8, #5
    str rdx, [sp, #40]              // rows left
21: add r11, rdi, r8, lsl #1
    mov ecx, #0                     // block
22: ldrh eax, [rsi]                 // scale * 127 / (L - 1)
    fmov s0, eax
    fcvtl v0.4s, v0.4h
    adrp t0, lossy_rs
    ldr s31, [t0, :lo12:lossy_rs]
    fmul s0, s0, s31
    fcvtn v0.4h, v0.4s
    fmov eax, s0
    strh eax, [rdi, rcx, lsl #1]
    LA r10, lossy_tab+128
    mov edx, #0                     // the 32 stored values of the block, one per byte
23: add t0, rsi, rdx
    ldrsb rax, [t0, #2]
    ldrb eax, [r10, rax]
    add t0, sp, rdx
    strb eax, [t0, #48]
    add edx, edx, #1
    cmp edx, #32
    b.lo 23b
    mov edx, #0                     // low nibbles: value j and value j + 16
24: add t0, sp, rdx
    ldrb eax, [t0, #48]
    and eax, eax, #15
    add t1, sp, rdx
    ldrb t0w, [t1, #64]
    bfi r9, t0, #0, #8
    lsl t0w, r9d, #4
    bfi r9, t0, #0, #8
    orr eax, eax, r9d
    strb eax, [r11, rdx]
    add edx, edx, #1
    cmp edx, #16
    b.lo 24b
    add r11, r11, #16
    ldr eax, [sp, #32]
    cmp eax, #GT_N4
    b.eq 28f
    cmp eax, #GT_N5
    b.eq 26f
    mov edx, #0                     // 6 bits: two high bits of values j, j + 8, j + 16, j + 24
25: add t0, sp, rdx
    ldrb eax, [t0, #48]
    lsr eax, eax, #4
    add t0, sp, rdx
    ldrb r9d, [t0, #56]
    lsr r9d, r9d, #4
    lsl r9d, r9d, #2
    orr eax, eax, r9d
    add t0, sp, rdx
    ldrb r9d, [t0, #64]
    lsr r9d, r9d, #4
    lsl r9d, r9d, #4
    orr eax, eax, r9d
    add t0, sp, rdx
    ldrb r9d, [t0, #72]
    lsr r9d, r9d, #4
    lsl r9d, r9d, #6
    orr eax, eax, r9d
    strb eax, [r11, rdx]
    add edx, edx, #1
    cmp edx, #8
    b.lo 25b
    add r11, r11, #8
    b 28f
26: mov edx, #0                     // 5 bits: one high bit per value, value i at bit i
    mov r9d, #0
27: add t0, sp, rdx
    ldrb eax, [t0, #48]
    lsr eax, eax, #4
    mov t0w, ecx
    mov ecx, edx
    mov edx, t0w
    lsl eax, eax, ecx
    mov t0w, ecx
    mov ecx, edx
    mov edx, t0w
    orr r9d, r9d, eax
    add edx, edx, #1
    cmp edx, #32
    b.lo 27b
    str r9d, [r11]
    add r11, r11, #4
28: add rsi, rsi, #34
    add rcx, rcx, #1
    cmp rcx, r8
    b.lo 22b
    ldr t0, [sp, #24]
    add rdi, rdi, t0
    ldr t0, [sp, #40]
    subs t0, t0, #1
    str t0, [sp, #40]
    b.ne 21b
    b 6f
30: ldr rcx, [rbx, #T_DIMS]         // K blocks: the weights of every two sub-blocks
    lsr rcx, rcx, #8                // interleaved (k_perm)
    mul rcx, rcx, rdx
    bl k_perm
loc_next:
6:  ldr rax, [rbx, #(T_DIMS+8)]
    ldr t0, [sp, #16]
    add t0, t0, rax
    str t0, [sp, #16]
    subs r13, r13, #1
    b.ne 3b
8:  add r12, r12, #1
    b 2b
9:  add sp, sp, #96
    POP r15
    POP r14
    POP r13
    POP r12
    POP rbp
    POP rbx
    POP x30
    ret


# rdi = tensor entry, rdx = scratch (f32) -> rax = the tensor as f32: its own data when it
# is stored as f32, else the scratch, filled.  Clobbers what tensor_f32 clobbers.
tensor_ptr:
    PUSH x30
    ldr t0w, [rdi, #T_TYPE]
    cbnz t0w, 1f
    ldr rax, [rdi, #T_DATA]
    POP x30
    ret
1:  PUSH rdx
    bl tensor_f32
    POP rax
    POP x30
    ret

# y = softmax(x): exp(x - max) / sum, the sum in double precision.  Eight values at a time
# (vexp8 computes each value exactly as expf does), the sum in index order.
# rsi = x, rdx = y (may be x), rcx = n > 0; both hold n rounded up to a multiple of 8.
# Clobbers rax, r8, ymm0-ymm5.
softmax:
    PUSH x30
    ldr s4, [rsi]
    mov r8d, #1
1:  cmp r8, rcx
    b.hs 2f
    ldr s31, [rsi, r8, lsl #2]
    fcmp s4, s31
    fcsel s4, s4, s31, gt
    add r8, r8, #1
    b 1b
2:  dup v4.4s, v4.s[0]
    mov v20.16b, v4.16b
    mov r8d, #0
3:  add t0, rsi, r8, lsl #2
    ldp q0, q16, [t0]
    fsub v0.4s, v0.4s, v4.4s
    fsub v16.4s, v16.4s, v20.4s
    bl vexp8
    add t0, rdx, r8, lsl #2
    stp q0, q16, [t0]
    add r8, r8, #8
    cmp r8, rcx
    b.lo 3b
    movi v5.4s, #0
    mov r8d, #0
5:  ldr s31, [rdx, r8, lsl #2]
    fcvt d0, s31
    fadd d5, d5, d0
    add r8, r8, #1
    cmp r8, rcx
    b.lo 5b
    fcvt s5, d5
    adrp t0, f_one
    ldr s0, [t0, :lo12:f_one]
    fdiv s0, s0, s5
    dup v0.4s, v0.s[0]
    mov v16.16b, v0.16b
    mov r8d, #0
4:  add t0, rdx, r8, lsl #2
    ldp q31, q30, [t0]
    fmul v1.4s, v0.4s, v31.4s
    fmul v17.4s, v16.4s, v30.4s
    add t0, rdx, r8, lsl #2
    stp q1, q17, [t0]
    add r8, r8, #8
    cmp r8, rcx
    b.lo 4b
    POP x30
    ret

# Run fn (rdi) for every token of the batch: rbp = its workspace, r12 = its index (see
# TPAR_BEGIN).  One token, or a dump of the intermediate vectors being written: the calls
# are made here, in order.  Two or three tokens: with the helper threads (pool_pair).
# More: as a row job on all threads.  Clobbers all caller-saved registers.
tok_par:
    PUSH x30
.Ltok_par_in:
    PUSH rbx
    PUSH rbp
    PUSH r12
    PUSH r13
    PUSH r14
    PUSH r15
    adrp t0, tp_fn
    str rdi, [t0, :lo12:tp_fn]
    adrp t1, bt
    ldr t0, [t1, :lo12:bt]
    cmp t0, #2
    b.lo 1f
    adrp t1, dump_fd
    ldr t0, [t1, :lo12:dump_fd]
    tbnz t0, #63, 2f
    adrp t1, dump_logits_only
    ldr t0, [t1, :lo12:dump_logits_only]
    cbnz t0, 2f
1:
    // TLOOP
    mov r12d, #0
    adrp t0, ws_base
    ldr rbp, [t0, :lo12:ws_base]
77: PUSH rbp
    PUSH r12
    adrp t1, tp_fn                  // (the body may clobber every register)
    ldr t0, [t1, :lo12:tp_fn]
    blr t0
    POP r12
    POP rbp
    // TNEXT
    add rbp, rbp, #1712128
    add r12, r12, #1
    adrp t1, bt
    ldr t0, [t1, :lo12:bt]
    cmp r12, t0
    b.lo 77b
    b 9f
2:  adrp t1, bt                     // a row job for the tokens costs more than it saves below
    ldr t0, [t1, :lo12:bt]
    cmp t0, #4
    b.hs 3f                         // 4 tokens (measured); a token and its drafts go to the
    LA rdi, tp_one                  // main thread and its helper
    adrp t0, bt
    ldr rsi, [t0, :lo12:bt]
    bl pool_pair
    b 9f
3:  adrp t0, bt                     // the first half of the tokens to the threads of node 0
    ldr rsi, [t0, :lo12:bt]
    mov rdx, rsi
    lsr rsi, rsi, #1
    sub rdx, rdx, rsi
    adrp t0, tp_r0
    str rsi, [t0, :lo12:tp_r0]
    LA rdi, tp_job
    mov ecx, #1
    bl pool_rows
9:  POP r15
    POP r14
    POP r13
    POP r12
    POP rbp
    POP rbx
    POP x30
    ret
# Call of pool_pair for tok_par: rdi = token.
tp_one:
    mov r12, rdi
    mov rbp, rdi
    adrp t1, ws_size
    ldr t0, [t1, :lo12:ws_size]
    mul rbp, rbp, t0
    adrp t1, ws_base
    ldr t0, [t1, :lo12:ws_base]
    add rbp, rbp, t0
    adrp t1, tp_fn
    ldr t0, [t1, :lo12:tp_fn]
    br t0
# Row job of tok_par: rdi = node, rsi = first, rdx = end token of that node's half.
tp_job:
    PUSH x30
    PUSH rbx
    PUSH rbp
    PUSH r12
    PUSH r13
    PUSH r14
    PUSH r15
    mov r12, rsi
    mov r13, rdx
    cbz rdi, 1f
    adrp t1, tp_r0
    ldr t0, [t1, :lo12:tp_r0]
    add r12, r12, t0
    adrp t1, tp_r0
    ldr t0, [t1, :lo12:tp_r0]
    add r13, r13, t0
1:  mov rbp, r12
    adrp t1, ws_size
    ldr t0, [t1, :lo12:ws_size]
    mul rbp, rbp, t0
    adrp t1, ws_base
    ldr t0, [t1, :lo12:ws_base]
    add rbp, rbp, t0
    PUSH r12
    PUSH r13
    adrp t1, tp_fn
    ldr t0, [t1, :lo12:tp_fn]
    blr t0
    POP r13
    POP r12
    add r12, r12, #1
    cmp r12, r13
    b.lo 1b
    POP r15
    POP r14
    POP r13
    POP r12
    POP rbp
    POP rbx
    POP x30
    ret

# One product for the whole batch: y_t = W x_t for every token t.
# rdi = tensor entry (all its rows), rsi = workspace offset of x, rdx = workspace offset
# of y, rcx = 0 or a routine the worker threads run on every finished part of a result:
# fn(rbp = view with SEG_Y, rsi = first row, rdx = end row), free to clobber registers.
# Clobbers all caller-saved registers.
prod_dense:
    PUSH x30
    PUSH rbx
    PUSH rbp
    PUSH r12
    PUSH r13
    PUSH r14
    mov rbx, rdi
    mov r13, rsi
    mov r14, rdx
    PUSH rcx
    // PROF_ON P_MATVEC
    mrs t0, cntvct_el0
    mov eax, t0w
    lsr rdx, t0, #32
    lsl rdx, rdx, #32
    orr rax, rax, rdx
    adrp t1, prof+8*P_MATVEC
    ldr t0, [t1, :lo12:prof+8*P_MATVEC]
    sub t0, t0, rax
    adrp t2, prof+8*P_MATVEC
    str t0, [t2, :lo12:prof+8*P_MATVEC]
    mov rdi, rbx
    bl mv_begin
    POP rcx
    LA t0, mv_post
    str rcx, [t0]
    adrp t0, tp_a
    str r13, [t0, :lo12:tp_a]
    // TPAR_BEGIN
    LA rdi, 78f
    bl tok_par
    b 79f
78: adrp t0, tp_a
    ldr rsi, [t0, :lo12:tp_a]
    add rsi, rsi, rbp
    mov rdi, r12
    b mv_act
    // TPAR_END
    ret
79: mov rdi, rbx
    mov esi, #0
    ldr rdx, [rbx, #(T_DIMS+8)]
    bl mv_seg
    // TLOOP
    mov r12d, #0
    adrp t0, ws_base
    ldr rbp, [t0, :lo12:ws_base]
77: mov rdi, r12
    add rsi, rbp, r14
    bl mv_pair
    // TNEXT
    add rbp, rbp, #1712128
    add r12, r12, #1
    adrp t1, bt
    ldr t0, [t1, :lo12:bt]
    cmp r12, t0
    b.lo 77b
    bl mv_run
    // PROF_OFF P_MATVEC
    mrs t0, cntvct_el0
    mov eax, t0w
    lsr rdx, t0, #32
    lsl rdx, rdx, #32
    orr rax, rax, rdx
    adrp t1, prof+8*P_MATVEC
    ldr t0, [t1, :lo12:prof+8*P_MATVEC]
    add t0, t0, rax
    adrp t2, prof+8*P_MATVEC
    str t0, [t2, :lo12:prof+8*P_MATVEC]
    POP r14
    POP r13
    POP r12
    POP rbp
    POP rbx
    POP x30
    ret

# Several products of the same x in one job: y_k,t = W_k x_t for every tensor k of a list
# and every token t.  A job costs the same few microseconds however small it is, and the
# main thread waits for its last chunk, so two small products are cheaper as one.
# rdi = list of pairs {tensor entry, workspace offset of y}, rsi = workspace offset of x,
# rcx = pairs (> 0).  The tensors must have one element type and one row length; a list
# that does not is done one product after the other.  Clobbers all caller-saved registers.
prod_multi:
    PUSH x30
    PUSH rbx
    PUSH rbp
    PUSH r12
    PUSH r13
    PUSH r14
    PUSH r15
    mov rbx, rdi
    mov r13, rsi
    mov r15, rcx
    ldr rax, [rbx]                  // one type, one row length?
    ldr r8d, [rax, #T_TYPE]
    ldr r9, [rax, #T_DIMS]
    mov rcx, r15
    mov rdx, rbx
1:  ldr rax, [rdx]
    ldr t0w, [rax, #T_TYPE]
    cmp r8d, t0w
    b.ne 5f
    ldr t0, [rax, #T_DIMS]
    cmp r9, t0
    b.ne 5f
    add rdx, rdx, #16
    subs rcx, rcx, #1
    b.ne 1b
    // PROF_ON P_MATVEC
    mrs t0, cntvct_el0
    mov eax, t0w
    lsr rdx, t0, #32
    lsl rdx, rdx, #32
    orr rax, rax, rdx
    adrp t1, prof+8*P_MATVEC
    ldr t0, [t1, :lo12:prof+8*P_MATVEC]
    sub t0, t0, rax
    adrp t2, prof+8*P_MATVEC
    str t0, [t2, :lo12:prof+8*P_MATVEC]
    ldr rdi, [rbx]
    bl mv_begin
    LA t0, mv_post
    str xzr, [t0]
    adrp t0, tp_a
    str r13, [t0, :lo12:tp_a]
    // TPAR_BEGIN
    LA rdi, 78f
    bl tok_par
    b 79f
78: adrp t0, tp_a
    ldr rsi, [t0, :lo12:tp_a]
    add rsi, rsi, rbp
    mov rdi, r12
    b mv_act
    // TPAR_END
    ret
79:
2:  ldr rdi, [rbx]
    ldr r14, [rbx, #8]
    mov esi, #0
    ldr rdx, [rdi, #(T_DIMS+8)]
    bl mv_seg
    // TLOOP
    mov r12d, #0
    adrp t0, ws_base
    ldr rbp, [t0, :lo12:ws_base]
77: mov rdi, r12
    add rsi, rbp, r14
    bl mv_pair
    // TNEXT
    add rbp, rbp, #1712128
    add r12, r12, #1
    adrp t1, bt
    ldr t0, [t1, :lo12:bt]
    cmp r12, t0
    b.lo 77b
    add rbx, rbx, #16
    subs r15, r15, #1
    b.ne 2b
    bl mv_run
    // PROF_OFF P_MATVEC
    mrs t0, cntvct_el0
    mov eax, t0w
    lsr rdx, t0, #32
    lsl rdx, rdx, #32
    orr rax, rax, rdx
    adrp t1, prof+8*P_MATVEC
    ldr t0, [t1, :lo12:prof+8*P_MATVEC]
    add t0, t0, rax
    adrp t2, prof+8*P_MATVEC
    str t0, [t2, :lo12:prof+8*P_MATVEC]
    b 9f
5:  ldr rdi, [rbx]
    mov rsi, r13
    ldr rdx, [rbx, #8]
    mov ecx, #0
    bl prod_dense
    add rbx, rbx, #16
    subs r15, r15, #1
    b.ne 5b
9:  POP r15
    POP r14
    POP r13
    POP r12
    POP rbp
    POP rbx
    POP x30
    ret

# Hyper-connection mix (SPEC.md 3.1, 3.3) for every token: R -> xm, and inj when the down
# tensor has 260 rows.  rdi = norm, rsi = down or down_inject, rdx = up (tensor entries).
# Clobbers all caller-saved registers.
hc_mix:
    PUSH x30
    PUSH rbx
    PUSH rbp
    PUSH r12
    PUSH r13
    PUSH r14
    mov r13, rsi
    mov r14, rdx
    LA rdx, gam
    bl tensor_ptr
    adrp t0, gam_p
    str rax, [t0, :lo12:gam_p]
    adrp t0, tp_b
    str r13, [t0, :lo12:tp_b]
    ldr t0w, [r13, #T_TYPE]
    cmp t0w, #GT_Q8R
    b.ne .Lhc_plain
    ldr t0, [r13, #T_DIMS]
    cmp t0, #8192
    b.ne .Lhc_plain
    // PROF_ON P_MATVEC
    mrs t0, cntvct_el0
    mov eax, t0w
    lsr rdx, t0, #32
    lsl rdx, rdx, #32
    orr rax, rax, rdx
    adrp t1, prof+8*P_MATVEC
    ldr t0, [t1, :lo12:prof+8*P_MATVEC]
    sub t0, t0, rax
    adrp t2, prof+8*P_MATVEC
    str t0, [t2, :lo12:prof+8*P_MATVEC]
    mov rdi, r13
    bl mv_begin
    // TPAR_BEGIN
    LA rdi, 78f
    bl tok_par
    b 79f
78: PUSH x30
    mov rsi, rbp
    add rdx, rbp, #32768
    LA rax, slot_x
    str rdx, [rax, r12, lsl #3]
    adrp t0, gam_p
    ldr r8, [t0, :lo12:gam_p]
    mov ecx, #D
    adrp t0, f_eps
    ldr s0, [t0, :lo12:f_eps]
    PUSH r12
    PUSH r13
    PUSH r14
    PUSH r15
    mov rax, r12
    lsl rax, rax, #10
    LA r13, act_d
    add r13, r13, rax
    LA r14, act_bs
    add r14, r14, rax
    LA r12, act_q
    add r12, r12, rax, lsl #3
    PUSH r12
    bl rms_q8_4
    POP rdi
    mov ecx, #HCD
    bl hc_order                     // transpose_q8r, where the kernel reads them so (zzhook.s)
    POP r15
    POP r14
    POP r13
    POP r12
    // DUMPW d_hc_norm, xn, HCD
    LA rdi, d_hc_norm
    add rsi, rbp, #32768
    mov edx, #HCD
    mov rcx, r12
    bl dump_vec
    // TPAR_END
    POP x30
    ret
79: mov rdi, r13
    mov esi, #0
    ldr rdx, [rdi, #(T_DIMS+8)]
    bl mv_seg
    // TLOOP
    mov r12d, #0
    adrp t0, ws_base
    ldr rbp, [t0, :lo12:ws_base]
77: mov rdi, r12
    add rsi, rbp, #98304
    bl mv_pair
    // TNEXT
    add rbp, rbp, #1712128
    add r12, r12, #1
    adrp t1, bt
    ldr t0, [t1, :lo12:bt]
    cmp r12, t0
    b.lo 77b
    bl mv_run
    // PROF_OFF P_MATVEC
    mrs t0, cntvct_el0
    mov eax, t0w
    lsr rdx, t0, #32
    lsl rdx, rdx, #32
    orr rax, rax, rdx
    adrp t1, prof+8*P_MATVEC
    ldr t0, [t1, :lo12:prof+8*P_MATVEC]
    add t0, t0, rax
    adrp t2, prof+8*P_MATVEC
    str t0, [t2, :lo12:prof+8*P_MATVEC]
    b .Lhc_ready
.Lhc_plain:
    // TPAR_BEGIN
    LA rdi, 78f
    bl tok_par
    b 79f
78: PUSH x30
    mov rsi, rbp                    // the four streams, each with its own norm
    add rdx, rbp, #32768
    adrp t0, gam_p
    ldr r8, [t0, :lo12:gam_p]
    mov ecx, #D
    adrp t0, f_eps
    ldr s0, [t0, :lo12:f_eps]
    bl rms_norm4
    // DUMPW d_hc_norm, xn, HCD
    LA rdi, d_hc_norm
    add rsi, rbp, #32768
    mov edx, #HCD
    mov rcx, r12
    bl dump_vec
    // TPAR_END
    POP x30
    ret
79: mov rdi, r13
    mov esi, #O_xn
    mov edx, #O_li
    mov ecx, #0
    bl prod_dense
.Lhc_ready:
    // TPAR_BEGIN
    LA rdi, 78f
    bl tok_par
    b 79f
78: PUSH x30
    adrp t0, tp_b                   // the down tensor
    ldr rbx, [t0, :lo12:tp_b]
    add rsi, rbp, #98304
    ldr rcx, [rbx, #(T_DIMS+8)]
    adrp t0, f_quarter
    ldr s0, [t0, :lo12:f_quarter]
    bl vec_scale
    ldr t0, [rbx, #(T_DIMS+8)]
    cmp t0, #260
    b.ne 2f
    add t0, rbp, #98304
    ldr q0, [t0, #1024]
    add t0, rbp, #106496
    str q0, [t0, #1056]
2:  add rsi, rbp, #98304
    mov ecx, #256
    bl vec_silu
    // TPAR_END
    POP x30
    ret
79: mov rdi, r14
    mov esi, #O_li
    mov edx, #O_sgt
    LA rcx, post_sigmoid
    // MWARM O_xn, HCD*4  // the mix of the streams reads xn again
    adrp t0, ws_base
    ldr rax, [t0, :lo12:ws_base]
    add rax, rax, #32768
    LA t0, mw_ptr
    str rax, [t0]
    mov t0, #(HCD*4)
    LA t1, mw_len
    str t0, [t1]
    bl prod_dense
    // TPAR_BEGIN
    LA rdi, 78f
    bl tok_par
    b 79f
78: PUSH x30
    LA t0, f_quarter
    ld1r {v2.4s}, [t0]
    mov v18.16b, v2.16b
    mov ebx, #0
3:  add t0, rbp, rbx, lsl #2
    add t1, t0, #32768
    ldp q0, q16, [t1]
    add t0, rbp, rbx, lsl #2
    add t1, t0, #65536
    ldp q31, q30, [t1]
    fmul v0.4s, v0.4s, v31.4s
    fmul v16.4s, v16.4s, v30.4s
    add t0, rbp, rbx, lsl #2
    add t1, t0, #40960
    ldp q1, q17, [t1]
    add t0, rbp, rbx, lsl #2
    add t1, t0, #73728
    ldp q31, q30, [t1]
    fmul v1.4s, v1.4s, v31.4s
    fmul v17.4s, v17.4s, v30.4s
    fadd v0.4s, v0.4s, v1.4s
    fadd v16.4s, v16.4s, v17.4s
    add t0, rbp, rbx, lsl #2
    add t1, t0, #49152
    ldp q1, q17, [t1]
    add t0, rbp, rbx, lsl #2
    add t1, t0, #81920
    ldp q31, q30, [t1]
    fmul v1.4s, v1.4s, v31.4s
    fmul v17.4s, v17.4s, v30.4s
    fadd v0.4s, v0.4s, v1.4s
    fadd v16.4s, v16.4s, v17.4s
    add t0, rbp, rbx, lsl #2
    add t1, t0, #57344
    ldp q1, q17, [t1]
    add t0, rbp, rbx, lsl #2
    add t1, t0, #90112
    ldp q31, q30, [t1]
    fmul v1.4s, v1.4s, v31.4s
    fmul v17.4s, v17.4s, v30.4s
    fadd v0.4s, v0.4s, v1.4s
    fadd v16.4s, v16.4s, v17.4s
    fmul v0.4s, v0.4s, v2.4s
    fmul v16.4s, v16.4s, v18.4s
    add t0, rbp, rbx, lsl #2
    add t1, t0, #98304
    add t1, t1, #1056
    stp q0, q16, [t1]
    add rbx, rbx, #8
    cmp rbx, #D
    b.lo 3b
    // DUMPW d_hc_mixed, xm, D
    LA rdi, d_hc_mixed
    add rsi, rbp, #98304
    add rsi, rsi, #1056
    mov edx, #D
    mov rcx, r12
    bl dump_vec
    // TPAR_END
    POP x30
    ret
79: POP r14
    POP r13
    POP r12
    POP rbp
    POP rbx
    POP x30
    ret

# Hyper-connection combine (SPEC.md 3.2) for every token: R[d, s] += bo[d] * 2 sigmoid(inj[s]).
# Clobbers all caller-saved registers.
hc_combine:
    PUSH x30
    PUSH rbp
    PUSH r12
    PUSH r13
    // TPAR_BEGIN
    LA rdi, 78f
    bl tok_par
    b 79f
78: PUSH x30
    // DUMPW d_hc_inj, inj, 4
    LA rdi, d_hc_inj
    add rsi, rbp, #106496
    add rsi, rsi, #1056
    mov edx, #4
    mov rcx, r12
    bl dump_vec
    mov r13d, #0
1:  add t0, rbp, r13, lsl #2
    add t1, t0, #106496
    ldr s0, [t1, #1056]
    bl sigmoidf
    fadd s0, s0, s0
    dup v0.4s, v0.s[0]
    mov v16.16b, v0.16b
    mov rdx, r13
    lsl rdx, rdx, #13
    mov rax, rbp
    add rax, rax, rdx
    mov ecx, #0
2:  add t0, rbp, rcx, lsl #2
    add t1, t0, #106496
    add t1, t1, #1072
    ldp q31, q30, [t1]
    fmul v1.4s, v0.4s, v31.4s
    fmul v17.4s, v16.4s, v30.4s
    add t0, rax, rcx, lsl #2
    ldp q31, q30, [t0]
    fadd v1.4s, v1.4s, v31.4s
    fadd v17.4s, v17.4s, v30.4s
    add t0, rax, rcx, lsl #2
    stp q1, q17, [t0]
    add rcx, rcx, #8
    cmp rcx, #D
    b.lo 2b
    add r13, r13, #1
    cmp r13, #4
    b.lo 1b
    // DUMPW d_hc_comb, R, HCD
    LA rdi, d_hc_comb
    mov rsi, rbp
    mov edx, #HCD
    mov rcx, r12
    bl dump_vec
    // TPAR_END
    POP x30
    ret
79: POP r13
    POP r12
    POP rbp
    POP x30
    ret

# Feed-forward half (SPEC.md 6) for every token: xm -> bo.
# Clobbers all caller-saved registers.
ffn:
    PUSH x30
    PUSH rbx
    PUSH rbp
    PUSH r12
    PUSH r13
    PUSH r14
    sub sp, sp, #32                 // router logits and the gate of the shared expert
    // LT rdi, X_FGI
    adrp t0, cur_lt
    ldr rdi, [t0, :lo12:cur_lt]
    ldr rdi, [rdi, #(X_FGI*8)]
    str rdi, [sp]
    movz t0, #0x46b0
    movk t0, #0x3, lsl #16
    str t0, [sp, #8]
    // LT rdi, X_FGIS
    adrp t0, cur_lt
    ldr rdi, [t0, :lo12:cur_lt]
    ldr rdi, [rdi, #(X_FGIS*8)]
    str rdi, [sp, #16]
    movz t0, #0x1ef0
    movk t0, #0x5, lsl #16
    str t0, [sp, #24]
    mov rdi, sp
    movz esi, #0x8420
    movk esi, #0x1, lsl #16
    mov ecx, #2
    bl prod_multi
    add sp, sp, #32
    // TPAR_BEGIN
    LA rdi, 78f
    bl tok_par
    b 79f
78: PUSH x30
    // DUMPW d_mlogits, lg, 256
    LA rdi, d_mlogits
    add rsi, rbp, #212992
    add rsi, rsi, #1712
    mov edx, #256
    mov rcx, r12
    bl dump_vec
    add rsi, rbp, #212992
    add rsi, rsi, #1712
    add rdx, rbp, #212992
    add rdx, rdx, #2736
    mov ecx, #256
    bl softmax
    // DUMPW d_mprobs, pb, 256
    LA rdi, d_mprobs
    add rsi, rbp, #212992
    add rsi, rsi, #2736
    mov edx, #256
    mov rcx, r12
    bl dump_vec
    add rdi, rbp, #212992           // lg becomes the work copy for the selection
    add rdi, rdi, #1712
    add rsi, rbp, #212992
    add rsi, rsi, #2736
    mov ecx, #256
    bl vec_copy
    mov r13d, #0
1:  add rax, rbp, #212992           // largest remaining probability, lowest index on ties
    add rax, rax, #1712
    ldr s0, [rax]
    mov edx, #0
    mov ecx, #1
2:  ldr s1, [rax, rcx, lsl #2]
    fcmp s1, s0
    b.le 3f
    mov v0.16b, v1.16b
    mov edx, ecx
3:  add ecx, ecx, #1
    cmp ecx, #256
    b.lo 2b
    add t0, rbp, r13, lsl #2
    add t1, t0, #212992
    str edx, [t1, #3760]
    add t0, rbp, r13, lsl #2
    add t1, t0, #212992
    str s0, [t1, #3792]
    mov t0w, #0xbf800000            // -1: taken
    str t0w, [rax, rdx, lsl #2]
    add r13, r13, #1
    cmp r13, #8
    b.lo 1b
    adrp t0, route                  // test hook: forced choice (trunk blocks only)
    ldr r8, [t0, :lo12:route]
    cbz r8, 5f
    adrp t1, cur_il
    ldr t0, [t1, :lo12:cur_il]
    cmp t0, #N_LAYER
    b.hs 5f
    adrp t0, n_past
    ldr rax, [t0, :lo12:n_past]
    add rax, rax, r12
    mov t0, #N_LAYER
    mul rax, rax, t0
    adrp t1, cur_il
    ldr t0, [t1, :lo12:cur_il]
    add rax, rax, t0
    lsl rax, rax, #3
    add rcx, rax, #8
    adrp t1, route_n
    ldr t0, [t1, :lo12:route_n]
    cmp rcx, t0
    b.hi .Lroute
    add r8, r8, rax, lsl #2
    mov ecx, #0
4:  ldr eax, [r8, rcx, lsl #2]
    cmp eax, #256
    b.hs .Lroute
    add t0, rbp, rcx, lsl #2
    add t1, t0, #212992
    str eax, [t1, #3760]
    add t0, rbp, rax, lsl #2
    add t1, t0, #212992
    ldr s0, [t1, #2736]
    add t0, rbp, rcx, lsl #2
    add t1, t0, #212992
    str s0, [t1, #3792]
    add ecx, ecx, #1
    cmp ecx, #8
    b.lo 4b
5:
    // DUMPW d_mtopk, top_i, 8
    LA rdi, d_mtopk
    add rsi, rbp, #212992
    add rsi, rsi, #3760
    mov edx, #8
    mov rcx, r12
    bl dump_vec
    movi v0.4s, #0
    mov ecx, #0
6:  add t0, rbp, rcx, lsl #2
    add t1, t0, #212992
    ldr s31, [t1, #3792]
    fadd s0, s0, s31
    add ecx, ecx, #1
    cmp ecx, #8
    b.lo 6b
    bl few_mass                     // vmaxss xmm0, xmm0, [rip+f_clamp]; with -e also what the
    mov ecx, #0
7:  add t0, rbp, rcx, lsl #2
    add t1, t0, #212992
    ldr s1, [t1, #3792]
    fdiv s1, s1, s0
    add t0, rbp, rcx, lsl #2
    add t1, t0, #212992
    str s1, [t1, #3792]
    add ecx, ecx, #1
    cmp ecx, #8
    b.lo 7b
    // DUMPW d_mwn, top_w, 8
    LA rdi, d_mwn
    add rsi, rbp, #212992
    add rsi, rsi, #3792
    mov edx, #8
    mov rcx, r12
    bl dump_vec
    // TPAR_END
    POP x30
    ret
79:

    bl warm_begin                   // the idle threads fetch up and gate of the experts the
    mov r13d, #0                    // first token chose while the product is set up
1:  adrp t0, ws_base
    ldr rax, [t0, :lo12:ws_base]
    add t0, rax, r13, lsl #2
    add t1, t0, #212992
    ldr r14d, [t1, #3760]
    lsl r14, r14, #9
    // LT rdi, X_FUE
    adrp t0, cur_lt
    ldr rdi, [t0, :lo12:cur_lt]
    ldr rdi, [rdi, #(X_FUE*8)]
    mov rsi, r14
    mov edx, #512
    bl warm_add
    // LT rdi, X_FGE
    adrp t0, cur_lt
    ldr rdi, [t0, :lo12:cur_lt]
    ldr rdi, [rdi, #(X_FGE*8)]
    mov rsi, r14
    mov edx, #512
    bl warm_add
    bl few_next                     // inc r13; cmp r13, 8: or fewer (-e, zzfew.s)
    b.lo 1b
    bl warm_publish
    // LT rdi, X_FUE  // up and gate of the chosen experts: one product
    adrp t0, cur_lt
    ldr rdi, [t0, :lo12:cur_lt]
    ldr rdi, [rdi, #(X_FUE*8)]
    // LT rax, X_FGE
    adrp t0, cur_lt
    ldr rax, [t0, :lo12:cur_lt]
    ldr rax, [rax, #(X_FGE*8)]
    ldr ecx, [rdi, #T_TYPE]
    ldr t0w, [rax, #T_TYPE]
    cmp ecx, t0w
    b.ne .Lexp_type
    LA rdi, ex_cnt                  // group the choices of the batch by expert, so that
    mov eax, #0                     // an expert several tokens chose is read once
    mov ecx, #256
    REP_STOSD
    // TLOOP
    mov r12d, #0
    adrp t0, ws_base
    ldr rbp, [t0, :lo12:ws_base]
77: mov ecx, #0
1:  add t0, rbp, rcx, lsl #2
    add t1, t0, #212992
    ldr eax, [t1, #3760]
    LA rdx, ex_cnt
    ldr t0w, [rdx, rax, lsl #2]
    add t0w, t0w, #1
    str t0w, [rdx, rax, lsl #2]
    bl few_nextc                    // inc ecx; cmp ecx, 8: or fewer
    b.lo 1b
    // TNEXT
    add rbp, rbp, #1712128
    add r12, r12, #1
    adrp t1, bt
    ldr t0, [t1, :lo12:bt]
    cmp r12, t0
    b.lo 77b
    LA rsi, ex_cnt
    LA rdi, ex_start
    LA r8, ex_fill
    mov eax, #0
    mov ecx, #0
2:  str eax, [rdi, rcx, lsl #2]
    str eax, [r8, rcx, lsl #2]
    ldr t0w, [rsi, rcx, lsl #2]
    add eax, eax, t0w
    add ecx, ecx, #1
    cmp ecx, #256
    b.lo 2b
    str eax, [rdi, #(256*4)]
    mov r12d, #0                    // TLOOP, its "mov rbp, [rip+ws_base]" in env_ffn, which
    bl env_ffn                      // reads the experts of the pass ahead on a machine the
77: mov ecx, #0
3:  add t0, rbp, rcx, lsl #2
    add t1, t0, #212992
    ldr eax, [t1, #3760]
    LA r8, ex_fill
    ldr edx, [r8, rax, lsl #2]
    ldr t0w, [r8, rax, lsl #2]
    add t0w, t0w, #1
    str t0w, [r8, rax, lsl #2]
    mov rax, r12
    lsl eax, eax, #8
    orr eax, eax, ecx
    LA r8, ex_items
    str eax, [r8, rdx, lsl #2]
    bl few_nextc                    // inc ecx; cmp ecx, 8: or fewer
    b.lo 3b
    // TNEXT
    add rbp, rbp, #1712128
    add r12, r12, #1
    adrp t1, bt
    ldr t0, [t1, :lo12:bt]
    cmp r12, t0
    b.lo 77b
    // PROF_ON P_MATVEC
    mrs t0, cntvct_el0
    mov eax, t0w
    lsr rdx, t0, #32
    lsl rdx, rdx, #32
    orr rax, rax, rdx
    adrp t1, prof+8*P_MATVEC
    ldr t0, [t1, :lo12:prof+8*P_MATVEC]
    sub t0, t0, rax
    adrp t2, prof+8*P_MATVEC
    str t0, [t2, :lo12:prof+8*P_MATVEC]
    // LT rdi, X_FUE
    adrp t0, cur_lt
    ldr rdi, [t0, :lo12:cur_lt]
    ldr rdi, [rdi, #(X_FUE*8)]
    bl mv_begin
    LA rax, post_gate_silu          // silu of the gate results on the threads that
    LA t0, mv_post                  // computed them
    str rax, [t0]
    // TPAR_BEGIN
    LA rdi, 78f
    bl tok_par
    b 79f
78: add rsi, rbp, #98304
    add rsi, rsi, #1056
    mov rdi, r12
    b mv_act
    // TPAR_END
    ret
79: mov r13d, #0                    // expert
4:  LA rax, ex_cnt
    ldr t0w, [rax, r13, lsl #2]
    cbz t0w, 8f
    mov ebx, #0                     // 0: up, 1: gate
5:
    // LT rdi, X_FUE
    adrp t0, cur_lt
    ldr rdi, [t0, :lo12:cur_lt]
    ldr rdi, [rdi, #(X_FUE*8)]
    cbz ebx, 6f
    // LT rdi, X_FGE
    adrp t0, cur_lt
    ldr rdi, [t0, :lo12:cur_lt]
    ldr rdi, [rdi, #(X_FGE*8)]
6:  mov rsi, r13
    lsl rsi, rsi, #9
    mov edx, #512
    bl mv_seg
    LA rax, ex_start
    ldr r14d, [rax, r13, lsl #2]
7:  LA rax, ex_items
    ldr eax, [rax, r14, lsl #2]
    mov edi, eax
    lsr edi, edi, #8                // token: its slot
    uxtb eax, eax                   // rank
    lsl rax, rax, #11
    mov rsi, rdi
    movz t0, #0x2000
    movk t0, #0x1a, lsl #16
    mul rsi, rsi, t0
    adrp t1, ws_base
    ldr t0, [t1, :lo12:ws_base]
    add rsi, rsi, t0
    add rsi, rsi, rax
    add rsi, rsi, #212992
    add rsi, rsi, #3824
    cbz ebx, 71f
    add rsi, rsi, #16384
71: bl mv_pair
    add r14d, r14d, #1
    LA rax, ex_start
    add t1, rax, r13, lsl #2
    ldr t0w, [t1, #4]
    cmp r14d, t0w
    b.lo 7b
    add ebx, ebx, #1
    cmp ebx, #2
    b.lo 5b
8:  add r13, r13, #1
    cmp r13, #256
    b.lo 4b
    bl mv_run
    // PROF_OFF P_MATVEC
    mrs t0, cntvct_el0
    mov eax, t0w
    lsr rdx, t0, #32
    lsl rdx, rdx, #32
    orr rax, rax, rdx
    adrp t1, prof+8*P_MATVEC
    ldr t0, [t1, :lo12:prof+8*P_MATVEC]
    add t0, t0, rax
    adrp t2, prof+8*P_MATVEC
    str t0, [t2, :lo12:prof+8*P_MATVEC]
    bl warm_begin                   // their down matrices, while the shared expert's up and
    mov r13d, #0                    // gate are computed
81: adrp t0, ws_base
    ldr rax, [t0, :lo12:ws_base]
    add t0, rax, r13, lsl #2
    add t1, t0, #212992
    ldr esi, [t1, #3760]
    lsl rsi, rsi, #11
    // LT rdi, X_FDE
    adrp t0, cur_lt
    ldr rdi, [t0, :lo12:cur_lt]
    ldr rdi, [rdi, #(X_FDE*8)]
    mov edx, #D
    bl warm_add
    bl few_next                     // inc r13; cmp r13, 8: or fewer (-e, zzfew.s)
    b.lo 81b
    bl warm_publish
    LA rdi, ffn_mul                 // silu(gate) * up of the experts: on the main thread
    bl side_set                     // while the shared expert's up and gate are computed
    sub sp, sp, #32                 // shared expert: up and gate
    // LT rdi, X_FUS
    adrp t0, cur_lt
    ldr rdi, [t0, :lo12:cur_lt]
    ldr rdi, [rdi, #(X_FUS*8)]
    str rdi, [sp]
    movz t0, #0xcef0
    movk t0, #0x3, lsl #16
    str t0, [sp, #8]
    // LT rdi, X_FGS
    adrp t0, cur_lt
    ldr rdi, [t0, :lo12:cur_lt]
    ldr rdi, [rdi, #(X_FGS*8)]
    str rdi, [sp, #16]
    movz t0, #0xd6f0
    movk t0, #0x3, lsl #16
    str t0, [sp, #24]
    mov rdi, sp
    movz esi, #0x8420
    movk esi, #0x1, lsl #16
    mov ecx, #2
    bl prod_multi
    add sp, sp, #32
    bl side_done
    // PROF_ON P_MATVEC
    mrs t0, cntvct_el0
    mov eax, t0w
    lsr rdx, t0, #32
    lsl rdx, rdx, #32
    orr rax, rax, rdx
    adrp t1, prof+8*P_MATVEC
    ldr t0, [t1, :lo12:prof+8*P_MATVEC]
    sub t0, t0, rax
    adrp t2, prof+8*P_MATVEC
    str t0, [t2, :lo12:prof+8*P_MATVEC]
    // LT rdi, X_FDE  // down of the chosen experts: one product
    adrp t0, cur_lt
    ldr rdi, [t0, :lo12:cur_lt]
    ldr rdi, [rdi, #(X_FDE*8)]
    bl mv_begin
    // TPAR_BEGIN
    LA rdi, 78f
    bl tok_par
    b 79f
78: PUSH x30
    mov r13d, #0
9:  mov rax, r13
    lsl rax, rax, #11
    add rsi, rbp, rax
    add rsi, rsi, #229376
    add rsi, rsi, #3824
    add rdi, r13, r12, lsl #3       // slot
    bl mv_act
    bl few_next                     // inc r13; cmp r13, 8: or fewer (-e, zzfew.s)
    b.lo 9b
    // TPAR_END
    POP x30
    ret
79: mov r13d, #0
10: LA rax, ex_cnt
    ldr t0w, [rax, r13, lsl #2]
    cbz t0w, 12f
    // LT rdi, X_FDE
    adrp t0, cur_lt
    ldr rdi, [t0, :lo12:cur_lt]
    ldr rdi, [rdi, #(X_FDE*8)]
    mov rsi, r13
    lsl rsi, rsi, #11
    mov edx, #D
    bl mv_seg
    LA rax, ex_start
    ldr r14d, [rax, r13, lsl #2]
11: LA rax, ex_items
    ldr eax, [rax, r14, lsl #2]
    mov edx, eax
    lsr edx, edx, #8                // token
    uxtb eax, eax                   // rank
    add rdi, rax, rdx, lsl #3       // slot
    lsl rax, rax, #13
    movz t0, #0x2000
    movk t0, #0x1a, lsl #16
    mul rsi, rdx, t0
    adrp t1, ws_base
    ldr t0, [t1, :lo12:ws_base]
    add rsi, rsi, t0
    add rsi, rsi, rax
    add rsi, rsi, #249856
    add rsi, rsi, #3824
    bl mv_pair
    add r14d, r14d, #1
    LA rax, ex_start
    add t1, rax, r13, lsl #2
    ldr t0w, [t1, #4]
    cmp r14d, t0w
    b.lo 11b
12: add r13, r13, #1
    cmp r13, #256
    b.lo 10b
    bl mv_run
    // PROF_OFF P_MATVEC
    mrs t0, cntvct_el0
    mov eax, t0w
    lsr rdx, t0, #32
    lsl rdx, rdx, #32
    orr rax, rax, rdx
    adrp t1, prof+8*P_MATVEC
    ldr t0, [t1, :lo12:prof+8*P_MATVEC]
    add t0, t0, rax
    adrp t2, prof+8*P_MATVEC
    str t0, [t2, :lo12:prof+8*P_MATVEC]
    // TPAR_BEGIN
    LA rdi, 78f
    bl tok_par
    b 79f
78: add rsi, rbp, #249856
    add rsi, rsi, #1776
    add rdx, rbp, #245760
    add rdx, rdx, #3824
    mov ecx, #512
    b swiglu
    // TPAR_END
    ret
79: LA rdi, ffn_sum                 // the weighted sum of the experts: on the main thread
    bl side_set                     // while the shared expert's down is computed
    // LT rdi, X_FDS
    adrp t0, cur_lt
    ldr rdi, [t0, :lo12:cur_lt]
    ldr rdi, [rdi, #(X_FDS*8)]
    movz esi, #0xd6f0
    movk esi, #0x3, lsl #16
    movz edx, #0xdef0
    movk edx, #0x4, lsl #16
    mov ecx, #0
    // MWARM O_R, 2*HCD*4  // the combine and the next mixer: R and xn
    adrp t0, ws_base
    ldr rax, [t0, :lo12:ws_base]
    add rax, rax, #O_R
    LA t0, mw_ptr
    str rax, [t0]
    mov t0, #(2*HCD*4)
    LA t1, mw_len
    str t0, [t1]
    adrp t0, cur_il                 // and its norm weights: of the next block, or the head's
    ldr rax, [t0, :lo12:cur_il]
    add rax, rax, #1
    cmp rax, #N_LAYER
    b.hi 15f
    b.lo 14f
    adrp t0, g_tab+16
    ldr rax, [t0, :lo12:g_tab+16]
    b 16f
14: lsl rax, rax, #LT_SHIFT         // (rcx is the post-op of the product: 0)
    LA r8, ltab
    ldr rax, [r8, rax]
16:
    // NWARM
    ldr t0w, [rax, #T_TYPE]
    cbnz t0w, .Lnw70
    ldr rax, [rax, #T_DATA]
    LA t0, mw2_ptr
    str rax, [t0]
    mov t0, #(HCD*4)
    LA t1, mw2_len
    str t0, [t1]
.Lnw70:
15: bl prod_dense
    bl side_done
    // TPAR_BEGIN
    LA rdi, 78f
    bl tok_par
    b 79f
78: PUSH x30
    add t0, rbp, #331776
    ldr s0, [t0, #3824]
    bl sigmoidf
    dup v0.4s, v0.s[0]
    mov v16.16b, v0.16b
    mov ecx, #0
1:  add t0, rbp, rcx
    add t1, t0, #315392
    add t1, t1, #3824
    ldp q31, q30, [t1]
    fmul v1.4s, v0.4s, v31.4s
    fmul v17.4s, v16.4s, v30.4s
    add t0, rbp, rcx
    add t1, t0, #323584
    add t1, t1, #3824
    ldp q31, q30, [t1]
    fadd v1.4s, v1.4s, v31.4s
    fadd v17.4s, v17.4s, v30.4s
    add t0, rbp, rcx
    add t1, t0, #106496
    add t1, t1, #1072
    stp q1, q17, [t1]
    add ecx, ecx, #32
    cmp ecx, #8192
    b.lo 1b
    // DUMPW d_fout, bo, D
    LA rdi, d_fout
    add rsi, rbp, #106496
    add rsi, rsi, #1072
    mov edx, #D
    mov rcx, r12
    bl dump_vec
    // TPAR_END
    POP x30
    ret
79: POP r14
    POP r13
    POP r12
    POP rbp
    POP rbx
    POP x30
    ret
.Lroute:
    LA rsi, e_route
    POP x30
    b die
.Lexp_type:
    LA rsi, e_exptype
    POP x30
    b die

# Bodies of ffn, run as TPAR bodies are (rbp = the token's workspace, r12 = the token).
# silu(gate) * up of the eight chosen experts; the silu is done (post_gate_silu).
ffn_mul:
    PUSH x30
    add rsi, rbp, #229376
    add rsi, rsi, #3824
    add rdx, rbp, #212992
    add rdx, rdx, #3824
    bl few_len                      // mov ecx, 8*512: or fewer
    POP x30
    b vec_mul
# The weighted sum of their outputs, in the order of the choice.
ffn_sum:
    PUSH x30
    add rdi, rbp, #323584
    add rdi, rdi, #3824
    mov eax, #0
    mov ecx, #D
    REP_STOSD
    mov r13d, #0
1:  add t0, rbp, r13, lsl #2
    add t1, t0, #212992
    add t1, t1, #3792
    ld1r {v0.4s}, [t1]
    mov v16.16b, v0.16b
    mov rax, r13
    lsl rax, rax, #13
    add rax, rbp, rax
    add rax, rax, #249856
    add rax, rax, #3824
    mov ecx, #0
2:  add t0, rax, rcx
    ldp q31, q30, [t0]
    fmul v1.4s, v0.4s, v31.4s
    fmul v17.4s, v16.4s, v30.4s
    add t0, rbp, rcx
    add t1, t0, #323584
    add t1, t1, #3824
    ldp q31, q30, [t1]
    fadd v1.4s, v1.4s, v31.4s
    fadd v17.4s, v17.4s, v30.4s
    add t0, rbp, rcx
    add t1, t0, #323584
    add t1, t1, #3824
    stp q1, q17, [t1]
    add ecx, ecx, #32
    cmp ecx, #8192
    b.lo 2b
    bl few_next                     // inc r13; cmp r13, 8: or fewer (-e, zzfew.s)
    b.lo 1b
    // DUMPW d_mout, moe, D
    LA rdi, d_mout
    add rsi, rbp, #323584
    add rsi, rsi, #3824
    mov edx, #D
    mov rcx, r12
    bl dump_vec
    POP x30
    ret

# Work on every token that the next product does not read (rdi = a TPAR body).  With a batch
# of at most SIDE_MAX tokens the main thread does it once it has handed out that product,
# before its own part of it (side_fn, thread.s; the other threads take over that part if it
# is late); with more tokens side_done does it after the product, through tok_par.
# Clobbers rax.
.equ SIDE_MAX, 1                    // 1 measured better than 3 (D44)
side_set:
    adrp t1, bt
    ldr t0, [t1, :lo12:bt]
    cmp t0, #SIDE_MAX
    b.hi 1f
    adrp t0, side_body
    str rdi, [t0, :lo12:side_body]
    LA rax, side_run
    LA t0, side_fn
    str rax, [t0]
    ret
1:  adrp t0, side_late
    str rdi, [t0, :lo12:side_late]
    ret
# After the product: what side_set left to do.  Clobbers all caller-saved registers.
side_done:
    PUSH x30
    LA t1, side_fn                  // (no row job ran)
    ldr t0, [t1]
    cbz t0, 1f
    LA t0, side_fn
    str xzr, [t0]
    bl side_run
1:  adrp t0, side_late
    ldr rdi, [t0, :lo12:side_late]
    cbz rdi, 2f
    adrp t0, side_late
    str xzr, [t0, :lo12:side_late]
    b .Ltok_par_in
2:  POP x30
    ret
side_run:
    PUSH x30
    PUSH rbx
    PUSH rbp
    PUSH r12
    PUSH r13
    PUSH r14
    PUSH r15
    // TLOOP
    mov r12d, #0
    adrp t0, ws_base
    ldr rbp, [t0, :lo12:ws_base]
77: PUSH rbp
    PUSH r12
    adrp t1, side_body
    ldr t0, [t1, :lo12:side_body]
    blr t0
    POP r12
    POP rbp
    // TNEXT
    add rbp, rbp, #1712128
    add r12, r12, #1
    adrp t1, bt
    ldr t0, [t1, :lo12:bt]
    cmp r12, t0
    b.lo 77b
    POP r15
    POP r14
    POP r13
    POP r12
    POP rbp
    POP rbx
    POP x30
    ret

# Linear-attention half (SPEC.md 5) for every token, in order: xm -> bo.  Token t reads
# the conv window and the delta-net state of state set t and writes those of set t + 1
# (a batch of one sequence and up to 16 tokens writes its last delta-net state only, and
# fwd_commit makes the one it accepts: delta_fix).
# Clobbers all caller-saved registers.
lin_attn:
    PUSH x30
    PUSH rbx
    PUSH rbp
    PUSH r12
    PUSH r13
    PUSH r14
    PUSH r15
    // LT rdi, X_CONV  // conv weights are used by the post-op of the product
    adrp t0, cur_lt
    ldr rdi, [t0, :lo12:cur_lt]
    ldr rdi, [rdi, #(X_CONV*8)]
    LA rdx, cvw
    bl tensor_ptr
    adrp t0, cvw_p
    str rax, [t0, :lo12:cvw_p]
    // LT rdi, X_QKVG
    adrp t0, cur_lt
    ldr rdi, [t0, :lo12:cur_lt]
    ldr rdi, [rdi, #(X_QKVG*8)]
    movz esi, #0x8420
    movk esi, #0x1, lsl #16
    movz edx, #0xc430
    movk edx, #0x1, lsl #16
    LA rcx, post_qkvz
    bl prod_dense
    // LT rdi, X_BA
    adrp t0, cur_lt
    ldr rdi, [t0, :lo12:cur_lt]
    ldr rdi, [rdi, #(X_BA*8)]
    movz esi, #0x8420
    movk esi, #0x1, lsl #16
    movz edx, #0x8430
    movk edx, #0x2, lsl #16
    mov ecx, #0
    bl prod_dense
    // LT rdi, X_DTB
    adrp t0, cur_lt
    ldr rdi, [t0, :lo12:cur_lt]
    ldr rdi, [rdi, #(X_DTB*8)]
    LA rdx, t32a
    bl tensor_f32
    // LT rdi, X_SSA
    adrp t0, cur_lt
    ldr rdi, [t0, :lo12:cur_lt]
    ldr rdi, [rdi, #(X_SSA*8)]
    LA rdx, t32b
    bl tensor_f32
    // LT rdi, X_SSN
    adrp t0, cur_lt
    ldr rdi, [t0, :lo12:cur_lt]
    ldr rdi, [rdi, #(X_SSN*8)]
    LA rdx, gam
    bl tensor_f32
    adrp t1, bt
    ldr t0, [t1, :lo12:bt]
    cmp t0, #2
    b.lo 70f
    adrp t1, dump_fd
    ldr t0, [t1, :lo12:dump_fd]
    tbnz t0, #63, 72f
    adrp t1, dump_logits_only
    ldr t0, [t1, :lo12:dump_logits_only]
    cbnz t0, 72f
70:
    // TLOOP  // one token, or a pass that is dumped: token by token
    mov r12d, #0
    adrp t0, ws_base
    ldr rbp, [t0, :lo12:ws_base]
77: bl lin_p1
    adrp t0, cur_lidx
    ldr rax, [t0, :lo12:cur_lidx]
    movz t0, #0x8000
    movk t0, #0x21, lsl #16
    mul rax, rax, t0
    LA rcx, tk_rd
    ldr r13, [rcx, r12, lsl #3]
    add r13, r13, rax               // state read: window, then delta-net state
    LA rcx, tk_wr
    ldr r14, [rcx, r12, lsl #3]
    add r14, r14, rax               // state written
    add rax, r13, #98304
    adrp t0, dj_src
    str rax, [t0, :lo12:dj_src]
    add rax, r14, #98304
    adrp t0, dj_dst
    str rax, [t0, :lo12:dj_dst]
    adrp t0, dj_ws
    str rbp, [t0, :lo12:dj_ws]
    add rax, r12, #1                // the last token of the batch: nobody reads its new
    adrp t1, bt                     // state in this pass
    ldr t0, [t1, :lo12:bt]
    cmp rax, t0
    cset eax, eq
    adrp t0, dj_nt
    str rax, [t0, :lo12:dj_nt]
    LA rdi, delta_job               // the 32 value heads on all threads
    mov esi, #16
    mov edx, #16
    mov ecx, #1
    bl pool_rows
    bl lin_p3
    // TNEXT
    add rbp, rbp, #1712128
    add r12, r12, #1
    adrp t1, bt
    ldr t0, [t1, :lo12:bt]
    cmp r12, t0
    b.lo 77b
    b 73f
72: LA rdi, lin_p1                  // a batch: the delta rule for all its tokens in one job
    bl tok_par
    adrp t0, cur_lidx
    ldr rax, [t0, :lo12:cur_lidx]
    movz t0, #0x8000
    movk t0, #0x21, lsl #16
    mul rax, rax, t0
    add rax, rax, #98304
    adrp t0, djb_off
    str rax, [t0, :lo12:djb_off]
    mov eax, #0                     // every version for two sequences; a batch of one
    mov ecx, #0                     // sequence (up to 16 tokens) writes its last, and
    adrp t1, bt_big                 // fwd_commit makes the version it accepts (delta_fix);
    ldr t0, [t1, :lo12:bt_big]
    cbnz t0, 74f                    // the first pass touches every set (tab_local)
    adrp t0, fb_two
    ldr rdx, [t0, :lo12:fb_two]
    LA t1, djf_off
    ldr t0, [t1]
    orr rdx, rdx, t0
    cmp rdx, #0
    cset t0w, ne
    bfi rax, t0, #0, #8
    cset t0w, eq
    bfi rcx, t0, #0, #8
74: adrp t0, djb_all
    str rax, [t0, :lo12:djb_all]
    LA t0, djf_pend
    str rcx, [t0]
    adrp t0, bt
    ldr rax, [t0, :lo12:bt]
    LA t0, djf_bt
    str rax, [t0]
    LA rdi, delta_job_b
    mov esi, #(16*DJB_S)
    mov edx, #(16*DJB_S)
    mov ecx, #1
    bl pool_rows
    LA rdi, lin_p3
    bl tok_par
73:
    // LT rdi, X_SSO
    adrp t0, cur_lt
    ldr rdi, [t0, :lo12:cur_lt]
    ldr rdi, [rdi, #(X_SSO*8)]
    movz esi, #0x6b0
    movk esi, #0x3, lsl #16
    movz edx, #0xa430
    movk edx, #0x1, lsl #16
    mov ecx, #0
    // MWARM O_R, 2*HCD*4
    adrp t0, ws_base
    ldr rax, [t0, :lo12:ws_base]
    add rax, rax, #O_R
    LA t0, mw_ptr
    str rax, [t0]
    mov t0, #(2*HCD*4)
    LA t1, mw_len
    str t0, [t1]
    // LT rax, X_HFN  // and the norm weights of the next mixer
    adrp t0, cur_lt
    ldr rax, [t0, :lo12:cur_lt]
    ldr rax, [rax, #(X_HFN*8)]
    // NWARM
    ldr t0w, [rax, #T_TYPE]
    cbnz t0w, .Lnw88
    ldr rax, [rax, #T_DATA]
    LA t0, mw2_ptr
    str rax, [t0]
    mov t0, #(HCD*4)
    LA t1, mw2_len
    str t0, [t1]
.Lnw88:
    bl prod_dense
    // TLOOP
    mov r12d, #0
    adrp t0, ws_base
    ldr rbp, [t0, :lo12:ws_base]
77:
    // DUMPW d_lout, bo, D
    LA rdi, d_lout
    add rsi, rbp, #106496
    add rsi, rsi, #1072
    mov edx, #D
    mov rcx, r12
    bl dump_vec
    // TNEXT
    add rbp, rbp, #1712128
    add r12, r12, #1
    adrp t1, bt
    ldr t0, [t1, :lo12:bt]
    cmp r12, t0
    b.lo 77b
    POP r15
    POP r14
    POP r13
    POP r12
    POP rbp
    POP rbx
    POP x30
    ret

# Per-token parts of a linear-attention block around the delta rule.  rbp = workspace of the
# token, r12 = its index.  Clobber rbx and all caller-saved registers; in a batch they run
# through tok_par, so they touch only the token's workspace.
# Before: beta and decay of the 32 value heads, L2 norm of the q and k heads.
lin_p1:
    PUSH x30
    // DUMPW d_qkvz, pz, HCD
    LA rdi, d_qkvz
    add rsi, rbp, #114688
    add rsi, rsi, #1072
    mov edx, #HCD
    mov rcx, r12
    bl dump_vec
    // DUMPW d_ba, ba, 64
    LA rdi, d_ba
    add rsi, rbp, #163840
    add rsi, rsi, #1072
    mov edx, #64
    mov rcx, r12
    bl dump_vec
    mov ebx, #0
1:  add t0, rbp, rbx, lsl #2
    add t1, t0, #163840
    ldr s0, [t1, #1072]
    bl sigmoidf
    add t0, rbp, rbx, lsl #2
    add t1, t0, #163840
    str s0, [t1, #1328]
    add t0, rbp, rbx, lsl #2
    add t1, t0, #163840
    ldr s0, [t1, #1200]
    LA rax, t32a
    ldr s31, [rax, rbx, lsl #2]
    fadd s0, s0, s31
    bl softplusf
    LA rax, t32b
    ldr s31, [rax, rbx, lsl #2]
    fmul s0, s0, s31
    add t0, rbp, rbx, lsl #2
    add t1, t0, #163840
    str s0, [t1, #1456]
    bl expf
    add t0, rbp, rbx, lsl #2
    add t1, t0, #163840
    str s0, [t1, #1584]
    add rbx, rbx, #1
    cmp ebx, #32
    b.lo 1b
    // DUMPW d_beta, beta, 32
    LA rdi, d_beta
    add rsi, rbp, #163840
    add rsi, rsi, #1328
    mov edx, #32
    mov rcx, r12
    bl dump_vec
    // DUMPW d_decay, gdec, 32
    LA rdi, d_decay
    add rsi, rbp, #163840
    add rsi, rsi, #1456
    mov edx, #32
    mov rcx, r12
    bl dump_vec
    // DUMPW d_conv_silu, cv, HCD
    LA rdi, d_conv_silu
    add rsi, rbp, #163840
    add rsi, rsi, #1712
    mov edx, #HCD
    mov rcx, r12
    bl dump_vec
    mov ebx, #0                     // L2 norm of the 16 q heads and the 16 k heads
3:  add rsi, rbp, rbx, lsl #2
    add rsi, rsi, #163840
    add rsi, rsi, #1712
    mov rdx, rsi
    mov ecx, #128
    mov r8d, #0
    adrp t0, f_eps_l2
    ldr s0, [t0, :lo12:f_eps_l2]
    bl rms_norm
    add rsi, rbp, rbx, lsl #2
    add rsi, rsi, #163840
    add rsi, rsi, #1712
    mov ecx, #128
    adrp t0, f_rs128
    ldr s0, [t0, :lo12:f_rs128]
    bl vec_scale
    add rbx, rbx, #128
    cmp rbx, #4096
    b.lo 3b
    // DUMPW d_qk_l2, cv, 4096
    LA rdi, d_qk_l2
    add rsi, rbp, #163840
    add rsi, rsi, #1712
    mov edx, #4096
    mov rcx, r12
    bl dump_vec
    POP x30
    ret
# After: norm of the 32 output heads and the output gate.
lin_p3:
    PUSH x30
    // DUMPW d_delta, dout, 4096
    LA rdi, d_delta
    add rsi, rbp, #196608
    add rsi, rsi, #1712
    mov edx, #4096
    mov rcx, r12
    bl dump_vec
    mov ebx, #0
4:  add rsi, rbp, rbx, lsl #2
    add rsi, rsi, #196608
    add rsi, rsi, #1712
    mov rdx, rsi
    mov ecx, #128
    LA r8, gam
    adrp t0, f_eps
    ldr s0, [t0, :lo12:f_eps]
    bl rms_norm
    add rbx, rbx, #128
    cmp rbx, #4096
    b.lo 4b
    // DUMPW d_lnorm, dout, 4096
    LA rdi, d_lnorm
    add rsi, rbp, #196608
    add rsi, rsi, #1712
    mov edx, #4096
    mov rcx, r12
    bl dump_vec
    mov ecx, #0                     // output gate: sigmoid(z), applied by post_qkvz
5:  add t0, rbp, rcx
    add t1, t0, #147456
    add t1, t1, #1072
    ldp q0, q16, [t1]
    add t0, rbp, rcx
    add t1, t0, #196608
    add t1, t1, #1712
    ldp q31, q30, [t1]
    fmul v0.4s, v0.4s, v31.4s
    fmul v16.4s, v16.4s, v30.4s
    add t0, rbp, rcx
    add t1, t0, #196608
    add t1, t1, #1712
    stp q0, q16, [t1]
    add ecx, ecx, #32
    cmp ecx, #16384
    b.lo 5b
    // DUMPW d_lfinal, dout, 4096
    LA rdi, d_lfinal
    add rsi, rbp, #196608
    add rsi, rsi, #1712
    mov edx, #4096
    mov rcx, r12
    bl dump_vec
    POP x30
    ret

# Post-op of the hc `up` product: sigmoid of the finished part of the gate vector.
post_sigmoid:
    mov rcx, rdx
    sub rcx, rcx, rsi
    ldr rax, [rbp, #SEG_Y]
    add rsi, rax, rsi, lsl #2
    b vec_sigmoid

# Post-op of the product of the chosen experts' up and gate matrices: silu in place on the
# rows of a gate result (a result inside eg of a token's workspace); up results are left.
# rbp = view, rsi = first row, rdx = end row.
post_gate_silu:
    mov rcx, rdx
    subs rcx, rcx, rsi
    b.ls 1f
    ldr r8, [rbp, #SEG_Y]
    mov rax, r8
    adrp t1, ws_base
    ldr t0, [t1, :lo12:ws_base]
    sub rax, rax, t0
    mov edx, #0
    movz r9, #0x2000
    movk r9, #0x1a, lsl #16
    udiv t0, rax, r9                // rdx = offset of the result in the workspace
    msub rdx, t0, r9, rax
    mov rax, t0
    sub rdx, rdx, #229376
    sub rdx, rdx, #3824
    cmp rdx, #16384
    b.hs 1f
    add rsi, r8, rsi, lsl #2
    b vec_silu
1:  ret

# Post-op of the merged qkv / gate product of a linear-attention block (SPEC.md 5, steps
# 3, 4 and the gate of step 9).  Rows below 8192 are conv channels: the causal conv of
# kernel 4 over the window of the token's state set, silu, and the window of the next
# state set; rows from 8192 on are the output gate z: sigmoid in place.
# Tokens of a batch are handled in order for each part of the rows, so the window a token
# reads is already written.  rbp = view, rsi = first row, rdx = end row.
post_qkvz:
    PUSH x30
    PUSH rsi
    PUSH rdx
    cmp rsi, #8192
    b.hs 5f
    ldr r10, [rbp, #SEG_Y]          // pz of the token
    sub r11, r10, #114688           // its workspace
    sub r11, r11, #1072
    mov rax, r11
    adrp t1, ws_base
    ldr t0, [t1, :lo12:ws_base]
    sub rax, rax, t0
    mov edx, #0
    movz rcx, #0x2000
    movk rcx, #0x1a, lsl #16
    udiv rax, rax, rcx              // index of the token in the batch
    adrp t0, cur_lidx
    ldr rcx, [t0, :lo12:cur_lidx]
    movz t0, #0x8000
    movk t0, #0x21, lsl #16
    mul rcx, rcx, t0
    LA rdx, tk_rd
    ldr r8, [rdx, rax, lsl #3]
    add r8, r8, rcx                 // window read
    LA rdx, tk_wr
    ldr r9, [rdx, rax, lsl #3]
    add r9, r9, rcx                 // window written
    adrp t0, cvw_p
    ldr rdi, [t0, :lo12:cvw_p]
    mov rcx, rsi
    ldr rdx, [sp]
    mov eax, #HCD
    cmp rdx, rax
    csel rdx, rax, rdx, hi          // end channel
    add rdi, rdi, rcx, lsl #3
    add rdi, rdi, rcx, lsl #3       // weights of the channel: 4 floats
1:  ldr s0, [rdi]
    ldr s31, [r8, rcx, lsl #2]
    fmul s0, s0, s31
    add t0, r8, rcx, lsl #2
    add t1, t0, #32768
    ldr s1, [t1]
    add t0, r8, rcx, lsl #2
    add t1, t0, #65536
    ldr s2, [t1]
    ldr s3, [r10, rcx, lsl #2]
    str s1, [r9, rcx, lsl #2]
    add t0, r9, rcx, lsl #2
    add t1, t0, #32768
    str s2, [t1]
    add t0, r9, rcx, lsl #2
    add t1, t0, #65536
    str s3, [t1]
    ldr s31, [rdi, #4]
    fmul s1, s1, s31
    fadd s0, s0, s1
    ldr s31, [rdi, #8]
    fmul s2, s2, s31
    fadd s0, s0, s2
    ldr s31, [rdi, #12]
    fmul s3, s3, s31
    fadd s0, s0, s3
    add t0, r11, rcx, lsl #2
    add t1, t0, #163840
    str s0, [t1, #1712]
    add rdi, rdi, #16
    add rcx, rcx, #1
    cmp rcx, rdx
    b.lo 1b
    ldr rsi, [sp, #16]
    sub rcx, rcx, rsi
    add rsi, r11, rsi, lsl #2
    add rsi, rsi, #163840
    add rsi, rsi, #1712
    bl vec_silu
5:  POP rdx
    POP rsi
    cmp rdx, #8192
    b.ls 6f
    mov eax, #HCD
    cmp rsi, rax
    csel rsi, rax, rsi, lo
    mov rcx, rdx
    sub rcx, rcx, rsi
    ldr rax, [rbp, #SEG_Y]
    add rsi, rax, rsi, lsl #2
    POP x30
    b vec_sigmoid
6:  POP x30
    ret

# Row job: gated delta rule for value heads (SPEC.md 5, step 7).  Per head hv: state
# M[j*128 + i], key head hk = hv % 16; for every row j
# delta = (v[j] - decay * dot(M_j, k)) * beta;  M'_j = decay * M_j + delta * k;
# out[j] = dot(M'_j, q) / sqrt(128).
# Reads the state at dj_src, writes the new state at dj_dst; q, k, v, beta, decay and the
# output are in the workspace dj_ws.  rdi = node (heads 16 node ..), rsi = first, rdx = end.
# For a pass of one token and for passes that are dumped; batches use delta_job_b.
delta_job:
    PUSH rbx
    PUSH rbp
    PUSH r12
    PUSH r13
    PUSH r14
    PUSH r15
    lsl rdi, rdi, #4
    add r12, rsi, rdi
    add rbp, rdx, rdi
    adrp t0, dj_ws
    ldr r8, [t0, :lo12:dj_ws]
    adrp t0, dj_nt
    ldr r10, [t0, :lo12:dj_nt]
    adrp t1, dj_dst
    ldr t0, [t1, :lo12:dj_dst]
    tst t0, #31
    b.eq 1f
    mov r10d, #0
1:  mov r13, r12
    lsl r13, r13, #16
    mov r9, r13
    adrp t1, dj_src                 // state of this head
    ldr t0, [t1, :lo12:dj_src]
    add r13, r13, t0
    adrp t1, dj_dst
    ldr t0, [t1, :lo12:dj_dst]
    add r9, r9, t0
    mov rax, r12
    and eax, eax, #15
    lsl eax, eax, #9
    add r14, r8, rax                // q
    add r14, r14, #163840
    add r14, r14, #1712
    add r15, r14, #8192             // k
    add t0, r8, r12, lsl #2
    add t1, t0, #163840
    add t1, t1, #1584
    ld1r {v7.4s}, [t1]
    mov v23.16b, v7.16b
    mov ebx, #0
2:  movi v0.4s, #0
    movi v16.4s, #0
    movi v1.4s, #0
    movi v17.4s, #0
    mov ecx, #0
3:  add t0, r13, rcx
    ldp q2, q18, [t0]
    add t0, r15, rcx
    ldp q31, q30, [t0]
    fmul v2.4s, v2.4s, v31.4s
    fmul v18.4s, v18.4s, v30.4s
    fadd v0.4s, v0.4s, v2.4s
    fadd v16.4s, v16.4s, v18.4s
    add t0, r13, rcx
    ldp q3, q19, [t0, #32]
    add t0, r15, rcx
    ldp q31, q30, [t0, #32]
    fmul v3.4s, v3.4s, v31.4s
    fmul v19.4s, v19.4s, v30.4s
    fadd v1.4s, v1.4s, v3.4s
    fadd v17.4s, v17.4s, v19.4s
    add ecx, ecx, #64
    cmp ecx, #512
    b.lo 3b
    fadd v0.4s, v0.4s, v1.4s
    fadd v16.4s, v16.4s, v17.4s
    mov v1.16b, v16.16b
    fadd v0.4s, v0.4s, v1.4s
    faddp v0.4s, v0.4s, v0.4s
    faddp v0.4s, v0.4s, v0.4s
    fmul s0, s0, s7                 // decay * dot(M_j, k)
    mov rax, r12
    lsl rax, rax, #7
    add rax, rax, rbx
    add t0, r8, rax, lsl #2
    add t1, t0, #180224
    ldr s1, [t1, #1712]
    fsub s1, s1, s0
    add t0, r8, r12, lsl #2
    add t1, t0, #163840
    ldr s31, [t1, #1328]
    fmul s1, s1, s31
    dup v1.4s, v1.s[0]
    mov v22.16b, v1.16b             // delta
    mov v6.16b, v1.16b
    movi v0.4s, #0
    movi v16.4s, #0
    movi v1.4s, #0
    movi v17.4s, #0
    mov ecx, #0
    cbnz r10d, 40f
4:  add t0, r13, rcx
    ldp q31, q30, [t0]
    fmul v2.4s, v7.4s, v31.4s
    fmul v18.4s, v23.4s, v30.4s
    add t0, r15, rcx
    ldp q31, q30, [t0]
    fmul v3.4s, v6.4s, v31.4s
    fmul v19.4s, v22.4s, v30.4s
    fadd v2.4s, v2.4s, v3.4s
    fadd v18.4s, v18.4s, v19.4s
    add t0, r9, rcx
    stp q2, q18, [t0]
    add t0, r14, rcx
    ldp q31, q30, [t0]
    fmul v2.4s, v2.4s, v31.4s
    fmul v18.4s, v18.4s, v30.4s
    fadd v0.4s, v0.4s, v2.4s
    fadd v16.4s, v16.4s, v18.4s
    add t0, r13, rcx
    ldp q31, q30, [t0, #32]
    fmul v4.4s, v7.4s, v31.4s
    fmul v20.4s, v23.4s, v30.4s
    add t0, r15, rcx
    ldp q31, q30, [t0, #32]
    fmul v5.4s, v6.4s, v31.4s
    fmul v21.4s, v22.4s, v30.4s
    fadd v4.4s, v4.4s, v5.4s
    fadd v20.4s, v20.4s, v21.4s
    add t0, r9, rcx
    stp q4, q20, [t0, #32]
    add t0, r14, rcx
    ldp q31, q30, [t0, #32]
    fmul v4.4s, v4.4s, v31.4s
    fmul v20.4s, v20.4s, v30.4s
    fadd v1.4s, v1.4s, v4.4s
    fadd v17.4s, v17.4s, v20.4s
    add ecx, ecx, #64
    cmp ecx, #512
    b.lo 4b
    b 41f
40: add t0, r13, rcx
    ldp q31, q30, [t0]
    fmul v2.4s, v7.4s, v31.4s
    fmul v18.4s, v23.4s, v30.4s
    add t0, r15, rcx
    ldp q31, q30, [t0]
    fmul v3.4s, v6.4s, v31.4s
    fmul v19.4s, v22.4s, v30.4s
    fadd v2.4s, v2.4s, v3.4s
    fadd v18.4s, v18.4s, v19.4s
    add t0, r9, rcx
    stp q2, q18, [t0]
    add t0, r14, rcx
    ldp q31, q30, [t0]
    fmul v2.4s, v2.4s, v31.4s
    fmul v18.4s, v18.4s, v30.4s
    fadd v0.4s, v0.4s, v2.4s
    fadd v16.4s, v16.4s, v18.4s
    add t0, r13, rcx
    ldp q31, q30, [t0, #32]
    fmul v4.4s, v7.4s, v31.4s
    fmul v20.4s, v23.4s, v30.4s
    add t0, r15, rcx
    ldp q31, q30, [t0, #32]
    fmul v5.4s, v6.4s, v31.4s
    fmul v21.4s, v22.4s, v30.4s
    fadd v4.4s, v4.4s, v5.4s
    fadd v20.4s, v20.4s, v21.4s
    add t0, r9, rcx
    stp q4, q20, [t0, #32]
    add t0, r14, rcx
    ldp q31, q30, [t0, #32]
    fmul v4.4s, v4.4s, v31.4s
    fmul v20.4s, v20.4s, v30.4s
    fadd v1.4s, v1.4s, v4.4s
    fadd v17.4s, v17.4s, v20.4s
    add ecx, ecx, #64
    cmp ecx, #512
    b.lo 40b
41: fadd v0.4s, v0.4s, v1.4s
    fadd v16.4s, v16.4s, v17.4s
    mov v1.16b, v16.16b
    fadd v0.4s, v0.4s, v1.4s
    faddp v0.4s, v0.4s, v0.4s
    faddp v0.4s, v0.4s, v0.4s
    adrp t0, f_rs128
    ldr s31, [t0, :lo12:f_rs128]
    fmul s0, s0, s31
    add t0, r8, rax, lsl #2
    add t1, t0, #196608
    str s0, [t1, #1712]
    add r13, r13, #512
    add r9, r9, #512
    add ebx, ebx, #1
    cmp ebx, #128
    b.lo 2b
    add r12, r12, #1
    cmp r12, rbp
    b.lo 1b
    POP r15
    POP r14
    POP r13
    POP r12
    POP rbp
    POP rbx
    ret

# Row job: the gated delta rule (as delta_job) for all tokens of a batch.  For each value
# head and each row of its state, the row goes through the tokens in order while it is in
# the first-level cache: it is read from the set of the first token once, and each version
# that is kept is written past the caches to its set.  Tokens are taken DJB_G at a time
# (their q, k, v and outputs are copied to the stack, so that the same offsets in several
# workspaces do not fight for the same cache lines); between two groups the row goes
# through its set.  When the batch does not keep every version (djb_all = 0), only the
# version at the end of a group is written.
# A head is DJB_S parts of 128 / DJB_S rows, as in delta_job.
# rdi = node (heads 16 node ..), rsi = first part, rdx = end part (parts of a node: 16 DJB_S).
.equ DJB_SL, 2
.equ DJB_S, 1 << DJB_SL
# One batch of eight drafts plus the current token fits in one group.
# Reserve 64 bytes per scalar array and 80 for nine state pointers.
.equ DJB_G, 9
.equ DJB_ROW, 0
.equ DJB_K, 512
.equ DJB_DEC, DJB_K+DJB_G*512
.equ DJB_BETA, DJB_DEC+64
.equ DJB_DST, DJB_BETA+64
.equ DJB_SRC, DJB_DST+80
.equ DJB_G0, DJB_SRC+8
.equ DJB_LNT, DJB_SRC+16
.equ DJB_SP, DJB_SRC+24
.equ DJB_U, DJB_SRC+32
.equ DJB_J0, DJB_SRC+40
.equ DJB_Q, DJB_DEC+512
.equ DJB_V, DJB_Q+DJB_G*512
.equ DJB_OUT, DJB_V+DJB_G*512
.equ DJB_FRAME, DJB_OUT+DJB_G*512
delta_job_b:
    PUSH x30
    PUSH rbx
    PUSH rbp
    PUSH r12
    PUSH r13
    PUSH r14
    PUSH r15
    mov rax, sp
    sub sp, sp, #16384
    sub sp, sp, #3136
    mov t0, sp
    and sp, t0, #-64
    str rax, [sp, #DJB_SP]
    lsl rdi, rdi, #(4+DJB_SL)
    add rsi, rsi, rdi
    str rsi, [sp, #DJB_U]
    add rbp, rdx, rdi
10: ldr rax, [sp, #DJB_U]           // a part: head r12, rows DJB_J0 .. + 128 / DJB_S
    mov r12, rax
    lsr r12, r12, #DJB_SL
    and eax, eax, #(DJB_S-1)
    lsl eax, eax, #(7-DJB_SL)
    str rax, [sp, #DJB_J0]
    str xzr, [sp, #DJB_G0]
11: ldr rax, [sp, #DJB_G0]          // a group of tokens of one sequence: r10 = its size
    LA rcx, tk_e
    ldr r10, [rcx, rax, lsl #3]
    sub r10, r10, rax
    cmp r10, #DJB_G
    b.ls 12f
    mov r10d, #DJB_G
12: ldr rax, [sp, #DJB_G0]
    LA rcx, tk_rd
    ldr r13, [rcx, rax, lsl #3]
    adrp t1, djb_off
    ldr t0, [t1, :lo12:djb_off]
    add r13, r13, t0
    mov rdx, r12
    lsl rdx, rdx, #16
    add r13, r13, rdx
    ldr rdx, [sp, #DJB_J0]
    lsl rdx, rdx, #9
    add r13, r13, rdx
    str r13, [sp, #DJB_SRC]
    LA rcx, tk_e
    ldr rcx, [rcx, rax, lsl #3]
    add rax, rax, r10
    cmp rax, rcx                    // the last tokens of the sequence: nobody reads their state
    cset eax, eq                    // in this pass (but the drafts behind a prompt, zzpart.s)
    adrp t1, djb_all
    ldr t0, [t1, :lo12:djb_all]
    orr rax, rax, t0
    str rax, [sp, #DJB_LNT]
    mov r11d, #0
13: ldr rax, [sp, #DJB_G0]          // a token of the group: its inputs to the stack
    add rax, rax, r11
    LA rcx, tk_wr
    ldr r9, [rcx, rax, lsl #3]
    adrp t1, djb_off
    ldr t0, [t1, :lo12:djb_off]
    add r9, r9, t0
    mov rdx, r12
    lsl rdx, rdx, #16
    add r9, r9, rdx
    add rdx, r11, #1
    cmp rdx, r10
    b.eq 14f                        // the last of the group is always written
    adrp t1, djb_all
    ldr t0, [t1, :lo12:djb_all]
    cbnz t0, 14f
    mov r9d, #0
14: add t0, sp, r11, lsl #3
    str r9, [t0, #DJB_DST]
    movz t0, #0x2000
    movk t0, #0x1a, lsl #16
    mul rdi, rax, t0
    adrp t1, ws_base
    ldr t0, [t1, :lo12:ws_base]
    add rdi, rdi, t0
    add t0, rdi, r12, lsl #2
    add t1, t0, #163840
    ldr s0, [t1, #1584]
    add t0, sp, r11, lsl #2
    str s0, [t0, #DJB_DEC]
    add t0, rdi, r12, lsl #2
    add t1, t0, #163840
    ldr s0, [t1, #1328]
    add t0, sp, r11, lsl #2
    str s0, [t0, #DJB_BETA]
    mov r8, r11
    lsl r8, r8, #9
    mov rax, r12
    and eax, eax, #15
    lsl eax, eax, #9
    add rsi, rdi, rax               // q
    add rsi, rsi, #163840
    add rsi, rsi, #1712
    add rdx, sp, r8
    add rdx, rdx, #4096
    add rdx, rdx, #1536
    bl djb_cp
    add rsi, rdi, rax               // k
    add rsi, rsi, #172032
    add rsi, rsi, #1712
    add rdx, sp, r8
    add rdx, rdx, #DJB_K
    bl djb_cp
    mov rax, r12
    lsl rax, rax, #9
    add rsi, rdi, rax               // v of the head
    add rsi, rsi, #180224
    add rsi, rsi, #1712
    add rdx, sp, r8
    add rdx, rdx, #8192
    add rdx, rdx, #2048
    bl djb_cp
    LA t1, djf_pend                 // and for delta_fix, once per head: its inputs
    ldr t0, [t1]
    cbz t0, 15f
    ldr t0, [sp, #DJB_J0]
    cbnz t0, 15f
    ldr rcx, [sp, #DJB_G0]
    add rcx, rcx, r11
    bl djf_save
15: add r11, r11, #1
    cmp r11, r10
    b.lo 13b
    b 19f
19: ldr rbx, [sp, #DJB_J0]
20: ldr r13, [sp, #DJB_SRC]         // a row: first from the set, then from the stack
    mov r11d, #0
21: mov rax, r11
    lsl rax, rax, #9
    add r15, sp, rax
    add r15, r15, #DJB_K
    add r14, sp, rax
    add r14, r14, #4096
    add r14, r14, #1536
    add t0, sp, r11, lsl #2
    add t1, t0, #4096
    add t1, t1, #1024
    ld1r {v7.4s}, [t1]
    mov v23.16b, v7.16b
    movi v0.4s, #0
    movi v16.4s, #0
    movi v1.4s, #0
    movi v17.4s, #0
    mov ecx, #0
22: add t0, r13, rcx
    ldp q2, q18, [t0]
    add t0, r15, rcx
    ldp q31, q30, [t0]
    fmul v2.4s, v2.4s, v31.4s
    fmul v18.4s, v18.4s, v30.4s
    fadd v0.4s, v0.4s, v2.4s
    fadd v16.4s, v16.4s, v18.4s
    add t0, r13, rcx
    ldp q3, q19, [t0, #32]
    add t0, r15, rcx
    ldp q31, q30, [t0, #32]
    fmul v3.4s, v3.4s, v31.4s
    fmul v19.4s, v19.4s, v30.4s
    fadd v1.4s, v1.4s, v3.4s
    fadd v17.4s, v17.4s, v19.4s
    add ecx, ecx, #64
    cmp ecx, #512
    b.lo 22b
    fadd v0.4s, v0.4s, v1.4s
    fadd v16.4s, v16.4s, v17.4s
    mov v1.16b, v16.16b
    fadd v0.4s, v0.4s, v1.4s
    faddp v0.4s, v0.4s, v0.4s
    faddp v0.4s, v0.4s, v0.4s
    fmul s0, s0, s7                 // decay * dot(M_j, k)
    add rdx, sp, rax
    add rdx, rdx, #8192
    add rdx, rdx, #2048
    ldr s1, [rdx, rbx, lsl #2]
    fsub s1, s1, s0
    add t0, sp, r11, lsl #2
    ldr s31, [t0, #DJB_BETA]
    fmul s1, s1, s31
    dup v1.4s, v1.s[0]
    mov v22.16b, v1.16b             // delta
    mov v6.16b, v1.16b
    movi v0.4s, #0
    movi v16.4s, #0
    movi v1.4s, #0
    movi v17.4s, #0
    add t0, sp, r11, lsl #3
    ldr r9, [t0, #DJB_DST]
    mov rdx, rbx
    lsl rdx, rdx, #9
    add rcx, r11, #1
    cmp rcx, r10
    b.eq 26f
    cbz r9, 25f
    add r9, r9, rdx
    tst r9, #31
    b.ne 24f
    // DJB_UPD 1, 2
    mov ecx, #0
1:  add t0, r13, rcx
    ldp q31, q30, [t0]
    fmul v2.4s, v7.4s, v31.4s
    fmul v18.4s, v23.4s, v30.4s
    add t0, r15, rcx
    ldp q31, q30, [t0]
    fmul v3.4s, v6.4s, v31.4s
    fmul v19.4s, v22.4s, v30.4s
    fadd v2.4s, v2.4s, v3.4s
    fadd v18.4s, v18.4s, v19.4s
    add t0, sp, rcx
    stp q2, q18, [t0]
    add t0, r9, rcx
    stp q2, q18, [t0]
    add t0, r14, rcx
    ldp q31, q30, [t0]
    fmul v2.4s, v2.4s, v31.4s
    fmul v18.4s, v18.4s, v30.4s
    fadd v0.4s, v0.4s, v2.4s
    fadd v16.4s, v16.4s, v18.4s
    add t0, r13, rcx
    ldp q31, q30, [t0, #32]
    fmul v4.4s, v7.4s, v31.4s
    fmul v20.4s, v23.4s, v30.4s
    add t0, r15, rcx
    ldp q31, q30, [t0, #32]
    fmul v5.4s, v6.4s, v31.4s
    fmul v21.4s, v22.4s, v30.4s
    fadd v4.4s, v4.4s, v5.4s
    fadd v20.4s, v20.4s, v21.4s
    add t0, sp, rcx
    stp q4, q20, [t0, #32]
    add t0, r9, rcx
    stp q4, q20, [t0, #32]
    add t0, r14, rcx
    ldp q31, q30, [t0, #32]
    fmul v4.4s, v4.4s, v31.4s
    fmul v20.4s, v20.4s, v30.4s
    fadd v1.4s, v1.4s, v4.4s
    fadd v17.4s, v17.4s, v20.4s
    add ecx, ecx, #64
    cmp ecx, #512
    b.lo 1b
    b 29f
24:
    // DJB_UPD 1, 1
    mov ecx, #0
1:  add t0, r13, rcx
    ldp q31, q30, [t0]
    fmul v2.4s, v7.4s, v31.4s
    fmul v18.4s, v23.4s, v30.4s
    add t0, r15, rcx
    ldp q31, q30, [t0]
    fmul v3.4s, v6.4s, v31.4s
    fmul v19.4s, v22.4s, v30.4s
    fadd v2.4s, v2.4s, v3.4s
    fadd v18.4s, v18.4s, v19.4s
    add t0, sp, rcx
    stp q2, q18, [t0]
    add t0, r9, rcx
    stp q2, q18, [t0]
    add t0, r14, rcx
    ldp q31, q30, [t0]
    fmul v2.4s, v2.4s, v31.4s
    fmul v18.4s, v18.4s, v30.4s
    fadd v0.4s, v0.4s, v2.4s
    fadd v16.4s, v16.4s, v18.4s
    add t0, r13, rcx
    ldp q31, q30, [t0, #32]
    fmul v4.4s, v7.4s, v31.4s
    fmul v20.4s, v23.4s, v30.4s
    add t0, r15, rcx
    ldp q31, q30, [t0, #32]
    fmul v5.4s, v6.4s, v31.4s
    fmul v21.4s, v22.4s, v30.4s
    fadd v4.4s, v4.4s, v5.4s
    fadd v20.4s, v20.4s, v21.4s
    add t0, sp, rcx
    stp q4, q20, [t0, #32]
    add t0, r9, rcx
    stp q4, q20, [t0, #32]
    add t0, r14, rcx
    ldp q31, q30, [t0, #32]
    fmul v4.4s, v4.4s, v31.4s
    fmul v20.4s, v20.4s, v30.4s
    fadd v1.4s, v1.4s, v4.4s
    fadd v17.4s, v17.4s, v20.4s
    add ecx, ecx, #64
    cmp ecx, #512
    b.lo 1b
    b 29f
25:
    // DJB_UPD 1, 0
    mov ecx, #0
1:  add t0, r13, rcx
    ldp q31, q30, [t0]
    fmul v2.4s, v7.4s, v31.4s
    fmul v18.4s, v23.4s, v30.4s
    add t0, r15, rcx
    ldp q31, q30, [t0]
    fmul v3.4s, v6.4s, v31.4s
    fmul v19.4s, v22.4s, v30.4s
    fadd v2.4s, v2.4s, v3.4s
    fadd v18.4s, v18.4s, v19.4s
    add t0, sp, rcx
    stp q2, q18, [t0]
    add t0, r14, rcx
    ldp q31, q30, [t0]
    fmul v2.4s, v2.4s, v31.4s
    fmul v18.4s, v18.4s, v30.4s
    fadd v0.4s, v0.4s, v2.4s
    fadd v16.4s, v16.4s, v18.4s
    add t0, r13, rcx
    ldp q31, q30, [t0, #32]
    fmul v4.4s, v7.4s, v31.4s
    fmul v20.4s, v23.4s, v30.4s
    add t0, r15, rcx
    ldp q31, q30, [t0, #32]
    fmul v5.4s, v6.4s, v31.4s
    fmul v21.4s, v22.4s, v30.4s
    fadd v4.4s, v4.4s, v5.4s
    fadd v20.4s, v20.4s, v21.4s
    add t0, sp, rcx
    stp q4, q20, [t0, #32]
    add t0, r14, rcx
    ldp q31, q30, [t0, #32]
    fmul v4.4s, v4.4s, v31.4s
    fmul v20.4s, v20.4s, v30.4s
    fadd v1.4s, v1.4s, v4.4s
    fadd v17.4s, v17.4s, v20.4s
    add ecx, ecx, #64
    cmp ecx, #512
    b.lo 1b
    b 29f
26: add r9, r9, rdx                 // the last token of the group: the row is not needed again
    tst r9, #31
    b.ne 27f
    ldr t0, [sp, #DJB_LNT]
    cbz t0, 27f
    // DJB_UPD 0, 2
    mov ecx, #0
1:  add t0, r13, rcx
    ldp q31, q30, [t0]
    fmul v2.4s, v7.4s, v31.4s
    fmul v18.4s, v23.4s, v30.4s
    add t0, r15, rcx
    ldp q31, q30, [t0]
    fmul v3.4s, v6.4s, v31.4s
    fmul v19.4s, v22.4s, v30.4s
    fadd v2.4s, v2.4s, v3.4s
    fadd v18.4s, v18.4s, v19.4s
    add t0, r9, rcx
    stp q2, q18, [t0]
    add t0, r14, rcx
    ldp q31, q30, [t0]
    fmul v2.4s, v2.4s, v31.4s
    fmul v18.4s, v18.4s, v30.4s
    fadd v0.4s, v0.4s, v2.4s
    fadd v16.4s, v16.4s, v18.4s
    add t0, r13, rcx
    ldp q31, q30, [t0, #32]
    fmul v4.4s, v7.4s, v31.4s
    fmul v20.4s, v23.4s, v30.4s
    add t0, r15, rcx
    ldp q31, q30, [t0, #32]
    fmul v5.4s, v6.4s, v31.4s
    fmul v21.4s, v22.4s, v30.4s
    fadd v4.4s, v4.4s, v5.4s
    fadd v20.4s, v20.4s, v21.4s
    add t0, r9, rcx
    stp q4, q20, [t0, #32]
    add t0, r14, rcx
    ldp q31, q30, [t0, #32]
    fmul v4.4s, v4.4s, v31.4s
    fmul v20.4s, v20.4s, v30.4s
    fadd v1.4s, v1.4s, v4.4s
    fadd v17.4s, v17.4s, v20.4s
    add ecx, ecx, #64
    cmp ecx, #512
    b.lo 1b
    b 29f
27:
    // DJB_UPD 0, 1
    mov ecx, #0
1:  add t0, r13, rcx
    ldp q31, q30, [t0]
    fmul v2.4s, v7.4s, v31.4s
    fmul v18.4s, v23.4s, v30.4s
    add t0, r15, rcx
    ldp q31, q30, [t0]
    fmul v3.4s, v6.4s, v31.4s
    fmul v19.4s, v22.4s, v30.4s
    fadd v2.4s, v2.4s, v3.4s
    fadd v18.4s, v18.4s, v19.4s
    add t0, r9, rcx
    stp q2, q18, [t0]
    add t0, r14, rcx
    ldp q31, q30, [t0]
    fmul v2.4s, v2.4s, v31.4s
    fmul v18.4s, v18.4s, v30.4s
    fadd v0.4s, v0.4s, v2.4s
    fadd v16.4s, v16.4s, v18.4s
    add t0, r13, rcx
    ldp q31, q30, [t0, #32]
    fmul v4.4s, v7.4s, v31.4s
    fmul v20.4s, v23.4s, v30.4s
    add t0, r15, rcx
    ldp q31, q30, [t0, #32]
    fmul v5.4s, v6.4s, v31.4s
    fmul v21.4s, v22.4s, v30.4s
    fadd v4.4s, v4.4s, v5.4s
    fadd v20.4s, v20.4s, v21.4s
    add t0, r9, rcx
    stp q4, q20, [t0, #32]
    add t0, r14, rcx
    ldp q31, q30, [t0, #32]
    fmul v4.4s, v4.4s, v31.4s
    fmul v20.4s, v20.4s, v30.4s
    fadd v1.4s, v1.4s, v4.4s
    fadd v17.4s, v17.4s, v20.4s
    add ecx, ecx, #64
    cmp ecx, #512
    b.lo 1b
29: fadd v0.4s, v0.4s, v1.4s
    fadd v16.4s, v16.4s, v17.4s
    mov v1.16b, v16.16b
    fadd v0.4s, v0.4s, v1.4s
    faddp v0.4s, v0.4s, v0.4s
    faddp v0.4s, v0.4s, v0.4s
    adrp t0, f_rs128
    ldr s31, [t0, :lo12:f_rs128]
    fmul s0, s0, s31
    add rdx, sp, rax
    add rdx, rdx, #12288
    add rdx, rdx, #2560
    str s0, [rdx, rbx, lsl #2]
    mov r13, sp                     // DJB_ROW
    add r11, r11, #1
    cmp r11, r10
    b.lo 21b
    ldr t0, [sp, #DJB_SRC]
    add t0, t0, #512
    str t0, [sp, #DJB_SRC]
    add ebx, ebx, #1
    tst ebx, #(128/DJB_S-1)
    b.ne 20b
    mov r11d, #0
30: ldr rax, [sp, #DJB_G0]          // the outputs of the part to the workspaces
    add rax, rax, r11
    movz t0, #0x2000
    movk t0, #0x1a, lsl #16
    mul rdi, rax, t0
    adrp t1, ws_base
    ldr t0, [t1, :lo12:ws_base]
    add rdi, rdi, t0
    mov rax, r12
    lsl rax, rax, #9
    ldr rcx, [sp, #DJB_J0]
    add rdx, rdi, rax
    add rdx, rdx, #196608
    add rdx, rdx, #1712
    add rdx, rdx, rcx, lsl #2
    mov r8, r11
    lsl r8, r8, #9
    add rsi, sp, r8
    add rsi, rsi, #12288
    add rsi, rsi, #2560
    add rsi, rsi, rcx, lsl #2
    bl djb_cpr
    add r11, r11, #1
    cmp r11, r10
    b.lo 30b
    ldr rax, [sp, #DJB_G0]
    add rax, rax, r10
    str rax, [sp, #DJB_G0]
    adrp t1, bt
    ldr t0, [t1, :lo12:bt]
    cmp rax, t0
    b.lo 11b
    ldr rax, [sp, #DJB_U]
    add rax, rax, #1
    str rax, [sp, #DJB_U]
    cmp rax, rbp
    b.lo 10b
    ldr t0, [sp, #DJB_SP]
    mov sp, t0
    POP r15
    POP r14
    POP r13
    POP r12
    POP rbp
    POP rbx
    POP x30
    ret
# Copy 512 bytes from rsi to rdx.  Clobbers rcx, ymm0.
djb_cp:
    mov ecx, #0
1:  add t0, rsi, rcx
    ldp q0, q16, [t0]
    add t0, rdx, rcx
    stp q0, q16, [t0]
    add ecx, ecx, #32
    cmp ecx, #512
    b.lo 1b
    ret
# Copy the 512 / DJB_S bytes of a part from rsi to rdx.  Clobbers rcx, ymm0.
djb_cpr:
    mov ecx, #0
1:  add t0, rsi, rcx
    ldp q0, q16, [t0]
    add t0, rdx, rcx
    stp q0, q16, [t0]
    add ecx, ecx, #32
    cmp ecx, #(512/DJB_S)
    b.lo 1b
    ret
    .fill 15, 1, 0x90               // (layout: the code after this keeps its place mod 256)

# Rotate the first 64 dims of a vector with a cos / sin table (SPEC.md 10).
# rsi = vector, rax = table (cos[32], sin[32]).  Clobbers rcx, xmm0-xmm5.
.balign 4
rope:
    mov ecx, #0
1:  ldr s0, [rsi, rcx, lsl #2]      // x0
    add t0, rsi, rcx, lsl #2        // x1
    ldr s1, [t0, #(32*4)]
    ldr s2, [rax, rcx, lsl #2]      // cos
    add t0, rax, rcx, lsl #2        // sin
    ldr s3, [t0, #(32*4)]
    fmul s4, s0, s2
    fmul s5, s1, s3
    fsub s4, s4, s5
    str s4, [rsi, rcx, lsl #2]
    fmul s4, s0, s3
    fmul s5, s1, s2
    fadd s4, s4, s5
    add t0, rsi, rcx, lsl #2
    str s4, [t0, #(32*4)]
    add ecx, ecx, #1
    cmp ecx, #32
    b.lo 1b
    ret

# Full-attention half (SPEC.md 4, dense causal form of 9.3) for every token: xm -> bo.
# K and V of the tokens go to the caches of the block at positions n_past + t; token t
# attends to every position up to its own.  Clobbers all caller-saved registers.
full_attn:
    PUSH x30
    PUSH rbx
    PUSH rbp
    PUSH r12
    PUSH r13
    mov eax, #0                     // the highest position of the batch
    mov ecx, #0
    LA rdx, tk_pos
70: ldr t0, [rdx, rcx, lsl #3]
    cmp rax, t0
    ldr t0, [rdx, rcx, lsl #3]
    csel rax, t0, rax, lo
    add rcx, rcx, #1
    adrp t1, bt
    ldr t0, [t1, :lo12:bt]
    cmp rcx, t0
    b.lo 70b
    add rax, rax, #1
    adrp t0, at_top
    str rax, [t0, :lo12:at_top]
    cmp rax, #262144
    b.hi .Lctx
    sub sp, sp, #48
    LA t1, at_fill
    ldr t0, [t1]
    cbz t0, 60f
    // LT rdi, X_AK  // mtp_fill: K, V and the indexer key only
    adrp t0, cur_lt
    ldr rdi, [t0, :lo12:cur_lt]
    ldr rdi, [rdi, #(X_AK*8)]
    str rdi, [sp]
    movz t0, #0x9f00
    movk t0, #0x5, lsl #16
    str t0, [sp, #8]
    // LT rdi, X_AV
    adrp t0, cur_lt
    ldr rdi, [t0, :lo12:cur_lt]
    ldr rdi, [rdi, #(X_AV*8)]
    str rdi, [sp, #16]
    movz t0, #0xa700
    movk t0, #0x5, lsl #16
    str t0, [sp, #24]
    mov rdi, sp
    movz esi, #0x8420
    movk esi, #0x1, lsl #16
    mov ecx, #2
    bl prod_multi
    // LT rdi, X_IKP
    adrp t0, cur_lt
    ldr rdi, [t0, :lo12:cur_lt]
    ldr rdi, [rdi, #(X_IKP*8)]
    str rdi, [sp]
    mov t0, #O_kr
    str t0, [sp, #8]
    mov rdi, sp
    movz esi, #0x8420
    movk esi, #0x1, lsl #16
    mov ecx, #1
    bl prod_multi
    b 61f
60:
    // LT rdi, X_AQ  // q, k and v in one job
    adrp t0, cur_lt
    ldr rdi, [t0, :lo12:cur_lt]
    ldr rdi, [rdi, #(X_AQ*8)]
    str rdi, [sp]
    movz t0, #0x1f00
    movk t0, #0x5, lsl #16
    str t0, [sp, #8]
    // LT rdi, X_AK
    adrp t0, cur_lt
    ldr rdi, [t0, :lo12:cur_lt]
    ldr rdi, [rdi, #(X_AK*8)]
    str rdi, [sp, #16]
    movz t0, #0x9f00
    movk t0, #0x5, lsl #16
    str t0, [sp, #24]
    // LT rdi, X_AV
    adrp t0, cur_lt
    ldr rdi, [t0, :lo12:cur_lt]
    ldr rdi, [rdi, #(X_AV*8)]
    str rdi, [sp, #32]
    movz t0, #0xa700
    movk t0, #0x5, lsl #16
    str t0, [sp, #40]
    mov rdi, sp
    movz esi, #0x8420
    movk esi, #0x1, lsl #16
    mov ecx, #3
    bl prod_multi
    // LT rdi, X_IKP  // the indexer key, and with it the indexer query, which
    adrp t0, cur_lt
    ldr rdi, [t0, :lo12:cur_lt]
    ldr rdi, [rdi, #(X_IKP*8)]
    str rdi, [sp]                   // matters only past 512 full pools
    mov t0, #O_kr
    str t0, [sp, #8]
    // LT rdi, X_IQP
    adrp t0, cur_lt
    ldr rdi, [t0, :lo12:cur_lt]
    ldr rdi, [rdi, #(X_IQP*8)]
    str rdi, [sp, #16]
    movz t0, #0xf200
    movk t0, #0x7, lsl #16
    str t0, [sp, #24]
    mov ecx, #1
    adrp t0, at_top
    ldr rax, [t0, :lo12:at_top]
    cmp rax, #2052
    b.lo 20f
    mov ecx, #2
20: mov rdi, sp
    movz esi, #0x8420
    movk esi, #0x1, lsl #16
    bl prod_multi
61: add sp, sp, #48
    // LT rdi, X_AQN  // the norm weights of q and of k
    adrp t0, cur_lt
    ldr rdi, [t0, :lo12:cur_lt]
    ldr rdi, [rdi, #(X_AQN*8)]
    LA rdx, gam
    bl tensor_f32
    // LT rdi, X_AKN
    adrp t0, cur_lt
    ldr rdi, [t0, :lo12:cur_lt]
    ldr rdi, [rdi, #(X_AKN*8)]
    LA rdx, ple_gk
    bl tensor_f32
    LA rdi, attn_tok                // per token: norms, rope, its K and V into the cache
    bl tok_par
    // TLOOP  // the indexer: raw keys and pools, token after token,
    mov r12d, #0
    adrp t0, ws_base
    ldr rbp, [t0, :lo12:ws_base]
77: bl qsa_pool
    // TNEXT
    add rbp, rbp, #1712128
    add r12, r12, #1
    adrp t1, bt
    ldr t0, [t1, :lo12:bt]
    cmp r12, t0
    b.lo 77b
    LA t1, at_fill                  // mtp_fill: the caches are written, nobody reads the
    ldr t0, [t1]
    cbnz t0, 63f                    // attention's output
    // LT rdi, X_IQN  // then for all tokens: the queries, one job for the scores
    adrp t0, cur_lt
    ldr rdi, [t0, :lo12:cur_lt]
    ldr rdi, [rdi, #(X_IQN*8)]
    LA rdx, ple_gq                  // of the pools, and each token's choice of cells
    bl tensor_ptr
    adrp t0, qsa_iqn
    str rax, [t0, :lo12:qsa_iqn]
    LA rdi, qsa_prep
    bl tok_par
    adrp t0, q_scores               // the queries side by side: score_job reads those of
    ldr rdi, [t0, :lo12:q_scores]
    mov t0, #(2*TMAX*(MAX_CTX/4)*4) // SC_G tokens for every pool, and in the workspaces
    add rdi, rdi, t0
    // TLOOP  // they lie on the same lines of the caches (a
    mov r12d, #0
    adrp t0, ws_base
    ldr rbp, [t0, :lo12:ws_base]
77: add rsi, rbp, #520192           // workspace is a multiple of 8 KB)
    add rsi, rsi, #512
    mov ecx, #256
    REP_MOVSQ
    // TNEXT
    add rbp, rbp, #1712128
    add r12, r12, #1
    adrp t1, bt
    ldr t0, [t1, :lo12:bt]
    cmp r12, t0
    b.lo 77b
    mov eax, #0
    mov ecx, #0
    LA rdx, sc_n
71: ldr t0, [rdx, rcx, lsl #3]
    cmp rax, t0
    ldr t0, [rdx, rcx, lsl #3]
    csel rax, t0, rax, lo
    add rcx, rcx, #1
    adrp t1, bt
    ldr t0, [t1, :lo12:bt]
    cmp rcx, t0
    b.lo 71b
    cbz rax, 72f
    adrp t0, cur_sp
    ldr rcx, [t0, :lo12:cur_sp]
    adrp t0, sc_pk
    str rcx, [t0, :lo12:sc_pk]
    mov rsi, rax
    lsr rsi, rsi, #1
    adrp t0, sc_half
    str rsi, [t0, :lo12:sc_half]
    mov rdx, rax
    sub rdx, rdx, rsi
    LA rdi, score_job
    mov ecx, #64
    bl pool_rows
    LA rdi, qsa_sel
    bl tok_par
72: LA rdi, attn_score_job          // three jobs on all threads: q . K of every cell,
    adrp t0, bt
    ldr rsi, [t0, :lo12:bt]
    mov t0, #ATT_NCH
    mul rsi, rsi, t0
    mov rdx, rsi
    mov ecx, #1
    bl pool_rows
    LA rdi, attn_soft_job           // the softmax of every head,
    adrp t0, bt
    ldr rsi, [t0, :lo12:bt]
    lsl rsi, rsi, #3
    mov rdx, rsi
    mov ecx, #1
    bl pool_rows
    LA rdi, attn_v_job              // the weighted sum of V and the output gate
    adrp t0, bt
    ldr rsi, [t0, :lo12:bt]
    lsl rsi, rsi, #3
    mov rdx, rsi
    mov ecx, #1
    bl pool_rows
    // TLOOP
    mov r12d, #0
    adrp t0, ws_base
    ldr rbp, [t0, :lo12:ws_base]
77:
    // DUMPW d_agated, dout, 4096
    LA rdi, d_agated
    add rsi, rbp, #196608
    add rsi, rsi, #1712
    mov edx, #4096
    mov rcx, r12
    bl dump_vec
    // TNEXT
    add rbp, rbp, #1712128
    add r12, r12, #1
    adrp t1, bt
    ldr t0, [t1, :lo12:bt]
    cmp r12, t0
    b.lo 77b
    // LT rdi, X_AO
    adrp t0, cur_lt
    ldr rdi, [t0, :lo12:cur_lt]
    ldr rdi, [rdi, #(X_AO*8)]
    movz esi, #0x6b0
    movk esi, #0x3, lsl #16
    movz edx, #0xa430
    movk edx, #0x1, lsl #16
    mov ecx, #0
    // MWARM O_R, 2*HCD*4
    adrp t0, ws_base
    ldr rax, [t0, :lo12:ws_base]
    add rax, rax, #O_R
    LA t0, mw_ptr
    str rax, [t0]
    mov t0, #(2*HCD*4)
    LA t1, mw_len
    str t0, [t1]
    // LT rax, X_HFN  // and the norm weights of the next mixer
    adrp t0, cur_lt
    ldr rax, [t0, :lo12:cur_lt]
    ldr rax, [rax, #(X_HFN*8)]
    // NWARM
    ldr t0w, [rax, #T_TYPE]
    cbnz t0w, .Lnw127
    ldr rax, [rax, #T_DATA]
    LA t0, mw2_ptr
    str rax, [t0]
    mov t0, #(HCD*4)
    LA t1, mw2_len
    str t0, [t1]
.Lnw127:
    bl prod_dense
    // TLOOP
    mov r12d, #0
    adrp t0, ws_base
    ldr rbp, [t0, :lo12:ws_base]
77:
    // DUMPW d_aout, bo, D
    LA rdi, d_aout
    add rsi, rbp, #106496
    add rsi, rsi, #1072
    mov edx, #D
    mov rcx, r12
    bl dump_vec
    // TNEXT
    add rbp, rbp, #1712128
    add r12, r12, #1
    adrp t1, bt
    ldr t0, [t1, :lo12:bt]
    cmp r12, t0
    b.lo 77b
63: POP r13
    POP r12
    POP rbp
    POP rbx
    POP x30
    ret
.Lctx:
    LA rsi, e_ctx
    POP x30
    b die

# Work per token of a full-attention block before the indexer (through tok_par: rbp =
# workspace, r12 = index): q and k normed and rotated, q rounded to half precision, K and V
# of the token's position into the cache.  Touches the token's workspace and its own
# position of the cache.
attn_tok:
    PUSH x30
    mov ebx, #0
1:  add rsi, rbp, rbx, lsl #2       // 16 heads: [q (256) | gate (256)]
    add rsi, rsi, #331776
    add rsi, rsi, #3840
    mov rdx, rsi
    mov ecx, #256
    LA r8, gam
    adrp t0, f_eps
    ldr s0, [t0, :lo12:f_eps]
    bl rms_norm
    add rbx, rbx, #512
    cmp rbx, #8192
    b.lo 1b
    mov ebx, #0
2:  add rsi, rbp, rbx, lsl #2
    add rsi, rsi, #364544
    add rsi, rsi, #3840
    mov rdx, rsi
    mov ecx, #256
    LA r8, ple_gk
    adrp t0, f_eps
    ldr s0, [t0, :lo12:f_eps]
    bl rms_norm
    add rbx, rbx, #256
    cmp rbx, #512
    b.lo 2b
    // TKPOS rax
    LA rax, tk_pos
    ldr rax, [rax, r12, lsl #3]
    scvtf s6, eax                   // theta_0 = position
    mov ebx, #0
3:  mov v0.16b, v6.16b
    bl sincos
    add t0, rbp, rbx, lsl #2
    add t1, t0, #368640
    str s1, [t1, #3840]
    add t0, rbp, rbx, lsl #2
    add t1, t0, #368640
    str s0, [t1, #3968]
    adrp t0, f_theta
    ldr s31, [t0, :lo12:f_theta]
    fmul s6, s6, s31
    add ebx, ebx, #1
    cmp ebx, #32
    b.lo 3b
    mov ebx, #0
4:  add rsi, rbp, rbx, lsl #2
    add rsi, rsi, #331776
    add rsi, rsi, #3840
    add rax, rbp, #368640
    add rax, rax, #3840
    bl rope
    add rbx, rbx, #512
    cmp rbx, #8192
    b.lo 4b
    add rsi, rbp, #364544
    add rsi, rsi, #3840
    add rax, rbp, #368640
    add rax, rax, #3840
    bl rope
    add rsi, rbp, #368640
    add rsi, rsi, #768
    add rax, rbp, #368640
    add rax, rax, #3840
    bl rope
    // DUMPW d_aq, qf, HCD
    LA rdi, d_aq
    add rsi, rbp, #331776
    add rsi, rsi, #3840
    mov edx, #HCD
    mov rcx, r12
    bl dump_vec
    // DUMPW d_ak, kf, 512
    LA rdi, d_ak
    add rsi, rbp, #364544
    add rsi, rsi, #3840
    mov edx, #512
    mov rcx, r12
    bl dump_vec
    // DUMPW d_av, vf, 512
    LA rdi, d_av
    add rsi, rbp, #368640
    add rsi, rsi, #1792
    mov edx, #512
    mov rcx, r12
    bl dump_vec
# llama.cpp keeps K and V in half precision and converts q for the dot product
    mov ebx, #0
5:  add rsi, rbp, rbx, lsl #2
    add rsi, rsi, #331776
    add rsi, rsi, #3840
    mov ecx, #256
    bl f16_round
    add rbx, rbx, #512
    cmp rbx, #8192
    b.lo 5b
    // TKPOS rax
    LA rax, tk_pos
    ldr rax, [rax, r12, lsl #3]
    lsl rax, rax, #10               // 512 half floats per token
    // TKC rdi, st_a
    LA rdi, tk_cx
    ldr rdi, [rdi, r12, lsl #3]
    adrp t1, cur_co
    ldr t0, [t1, :lo12:cur_co]
    add rdi, rdi, t0
    ldr rdi, [rdi, #136]
    LA rcx, tk_sa
    str rdi, [rcx, r12, lsl #3]
    add rdi, rdi, rax
    // TKC rdx, st_b
    LA rdx, tk_cx
    ldr rdx, [rdx, r12, lsl #3]
    adrp t1, cur_co
    ldr t0, [t1, :lo12:cur_co]
    add rdx, rdx, t0
    ldr rdx, [rdx, #464]
    LA rcx, tk_sb
    str rdx, [rcx, r12, lsl #3]
    add rdx, rdx, rax
    mov ecx, #0
6:  add t0, rbp, rcx, lsl #1
    add t1, t0, #364544
    add t1, t1, #3840
    ldp q0, q16, [t1]
    fcvtn v31.4h, v0.4s
    fcvtn2 v31.8h, v16.4s
    str q31, [rdi, rcx]
    add t0, rbp, rcx, lsl #1
    add t1, t0, #368640
    add t1, t1, #1792
    ldp q0, q16, [t1]
    fcvtn v31.4h, v0.4s
    fcvtn2 v31.8h, v16.4s
    str q31, [rdx, rcx]
    add ecx, ecx, #16
    cmp ecx, #1024
    b.lo 6b
    POP x30
    ret

# Indexer of a full-attention block (SPEC.md 9).  qsa_pool, token after token: keep the raw
# key of the token and pool the keys of a finished group of 4 tokens.  Then for the batch
# (full_attn): qsa_prep, the score job, qsa_sel list the cache cells each token attends to
# in its workspace (sel, nsel): everything up to itself while at most 512 pools are
# complete, else the 512 best-scoring pools and the unfinished tail.
# qsa_pool uses rbp = workspace, r12 = index in the batch; clobbers all caller-saved registers.
qsa_pool:
    PUSH x30
    PUSH rbx
    PUSH r13
    PUSH r14
    PUSH r15
    // TKPOS r13  // rank = position of the token
    LA r13, tk_pos
    ldr r13, [r13, r12, lsl #3]
    add rsi, rbp, #520192           // raw key, as a half-precision cache keeps it
    mov ecx, #128
    bl f16_round
    mov rax, r13                    // A ring of 32, not 4: a draft that is verified and then
    and eax, eax, #31               // rejected has written the slot of its position, which
    lsl eax, eax, #9                // with 4 slots is the slot of a committed key of the
    // TKC rdi, st_r  // pool still open.  With 32 it is that of a position at
    LA rdi, tk_cx
    ldr rdi, [rdi, r12, lsl #3]
    adrp t1, cur_co
    ldr t0, [t1, :lo12:cur_co]
    add rdi, rdi, t0
    ldr rdi, [rdi, #792]
    add rdi, rdi, rax               // least 16 back from the last committed one (a batch has
    add rsi, rbp, #520192           // at most 16 drafts, zzwith.s), whose pool is done.
    mov ecx, #128
    REP_MOVSD
    mov rax, r13
    and eax, eax, #3
    cmp eax, #3
    b.ne 3f
    mov rsi, r13                    // the pool is complete: mean, norm, rotate, keep
    and esi, esi, #28
    lsl esi, esi, #9                // its four slots: 0-3, 4-7, .. 28-31
    // TKC rcx, st_r
    LA rcx, tk_cx
    ldr rcx, [rcx, r12, lsl #3]
    adrp t1, cur_co
    ldr t0, [t1, :lo12:cur_co]
    add rcx, rcx, t0
    ldr rcx, [rcx, #792]
    add rsi, rsi, rcx
    mov r14, r13
    lsr r14, r14, #2
    lsl r14, r14, #9
    // TKC rcx, st_p
    LA rcx, tk_cx
    ldr rcx, [rcx, r12, lsl #3]
    adrp t1, cur_co
    ldr t0, [t1, :lo12:cur_co]
    add rcx, rcx, t0
    ldr rcx, [rcx, #1120]
    add r14, r14, rcx
    LA t0, f_quarter
    ld1r {v3.4s}, [t0]
    mov v19.16b, v3.16b
    mov ecx, #0
1:  add t0, rsi, rcx
    ldp q0, q16, [t0]
    add t0, rsi, rcx
    ldp q31, q30, [t0, #512]
    fadd v0.4s, v0.4s, v31.4s
    fadd v16.4s, v16.4s, v30.4s
    add t0, rsi, rcx
    add t1, t0, #1024
    ldp q31, q30, [t1]
    fadd v0.4s, v0.4s, v31.4s
    fadd v16.4s, v16.4s, v30.4s
    add t0, rsi, rcx
    add t1, t0, #1536
    ldp q31, q30, [t1]
    fadd v0.4s, v0.4s, v31.4s
    fadd v16.4s, v16.4s, v30.4s
    fmul v0.4s, v0.4s, v3.4s
    fmul v16.4s, v16.4s, v19.4s
    add t0, r14, rcx
    stp q0, q16, [t0]
    add ecx, ecx, #32
    cmp ecx, #512
    b.lo 1b
    // LT rdi, X_IKN
    adrp t0, cur_lt
    ldr rdi, [t0, :lo12:cur_lt]
    ldr rdi, [rdi, #(X_IKN*8)]
    LA rdx, gam
    bl tensor_ptr
    mov r8, rax
    mov rsi, r14
    mov rdx, r14
    mov ecx, #128
    adrp t0, f_eps
    ldr s0, [t0, :lo12:f_eps]
    bl rms_norm
    sub rax, r13, #3                // position of the first member
    scvtf s6, eax
    mov ebx, #0
2:  mov v0.16b, v6.16b
    bl sincos
    LA rax, q_cs
    str s1, [rax, rbx, lsl #2]
    add t0, rax, rbx, lsl #2
    str s0, [t0, #(32*4)]
    adrp t0, f_theta
    ldr s31, [t0, :lo12:f_theta]
    fmul s6, s6, s31
    add ebx, ebx, #1
    cmp ebx, #32
    b.lo 2b
    mov rsi, r14
    LA rax, q_cs
    bl rope
    mov rsi, r14
    mov ecx, #128
    bl f16_round
3:  POP r15
    POP r14
    POP r13
    POP rbx
    POP x30
    ret

# Per token, through tok_par: with at most 512 complete pools the token attends to every
# cell up to itself (sc_n = 0); else its indexer query is made ready (4 heads, normed,
# rotated at the position, half precision) and sc_n = the pools it sees.
qsa_prep:
    PUSH x30
    // TKPOS r13
    LA r13, tk_pos
    ldr r13, [r13, r12, lsl #3]
    add r14, r13, #1
    lsr r14, r14, #2                // complete pools the token sees
    add rdi, rbp, #520192
    add rdi, rdi, #2568
    cmp r14, #512
    b.hi 5f
    mov eax, #0
4:  str eax, [rdi, rax, lsl #2]
    add rax, rax, #1
    cmp rax, r13
    b.ls 4b
    add t0, rbp, #520192
    str rax, [t0, #2560]
    LA rax, sc_n
    str xzr, [rax, r12, lsl #3]
    POP x30
    ret
5:  LA rax, sc_n
    str r14, [rax, r12, lsl #3]
    adrp t0, qsa_iqn
    ldr r15, [t0, :lo12:qsa_iqn]
    mov ebx, #0
6:  add rsi, rbp, rbx, lsl #2
    add rsi, rsi, #520192
    add rsi, rsi, #512
    mov rdx, rsi
    mov ecx, #128
    mov r8, r15
    adrp t0, f_eps
    ldr s0, [t0, :lo12:f_eps]
    bl rms_norm
    add rsi, rbp, rbx, lsl #2
    add rsi, rsi, #520192
    add rsi, rsi, #512
    add rax, rbp, #368640
    add rax, rax, #3840
    bl rope
    add rbx, rbx, #128
    cmp rbx, #512
    b.lo 6b
    add rsi, rbp, #520192
    add rsi, rsi, #512
    mov ecx, #512
    bl f16_round
    POP x30
    ret

# Per token, through tok_par, after the score job: the cells of the 512 best-scoring
# pools and of the unfinished tail into sel, nsel.  The 512th largest score is found on
# the bit patterns (scores are >= 0): one count of all scores by their bits 30..20, then
# the scores of the count's last bucket alone, gathered, by the rest of their bits; the
# pools at or above it are listed in a pass that skips four scores at a time (D56).  With
# 16,000 pools (a context of 64,000 tokens) this ran five times over all scores, on one
# thread for a single token.
.equ QS_BUF, 8192                   // frame: 2048 counters, then the pointer of the gathered scores
qsa_sel:
    LA rax, sc_n
    ldr r14, [rax, r12, lsl #3]
    cbz r14, 19f
    // TKPOS r13
    LA r13, tk_pos
    ldr r13, [r13, r12, lsl #3]
    sub sp, sp, #8192
    sub sp, sp, #16
    mov rsi, r12
    lsl rsi, rsi, #18
    adrp t0, q_scores
    ldr rax, [t0, :lo12:q_scores]
    add rsi, rsi, rax
    mov t0, #0x2000000
    add rax, rsi, t0
    str rax, [sp, #QS_BUF]          // this token's place for the gathered scores
    mov rdi, sp
    mov eax, #0
    mov ecx, #2048
    REP_STOSD
    mov r8d, #0
1:  ldr eax, [rsi, r8, lsl #2]
    lsr eax, eax, #20
    and eax, eax, #2047
    ldr t0w, [sp, rax, lsl #2]
    add t0w, t0w, #1
    str t0w, [sp, rax, lsl #2]
    add r8, r8, #1
    cmp r8, r14
    b.lo 1b
    mov ebx, #512                   // still to take
    mov eax, #2047
2:  ldr edx, [sp, rax, lsl #2]
    cmp edx, ebx
    b.hs 3f
    sub ebx, ebx, edx
    subs eax, eax, #1
    b.pl 2b
    mov eax, #0
3:  mov r15d, eax                   // r15d = the bits fixed so far, r9d = their mask
    lsl r15d, r15d, #20
    mov r9d, #0x7ff00000
    ldr rdi, [sp, #QS_BUF]          // the scores of that bucket
    mov r8d, #0
    mov r11d, #0                    // their number
4:  ldr edx, [rsi, r8, lsl #2]
    mov ecx, edx
    lsr ecx, ecx, #20
    and ecx, ecx, #2047
    cmp ecx, eax
    b.ne 5f
    str edx, [rdi, r11, lsl #2]
    add r11, r11, #1
5:  add r8, r8, #1
    cmp r8, r14
    b.lo 4b
    mov r10d, #12                   // the rest of the bits, a byte a pass: 19..12, 11..4, 7..0
7:  mov rdi, sp
    mov eax, #0
    mov ecx, #256
    REP_STOSD
    ldr rdi, [sp, #QS_BUF]
    mov r8d, #0
8:  ldr eax, [rdi, r8, lsl #2]
    mov edx, eax
    and edx, edx, r9d
    cmp edx, r15d
    b.ne 9f
    mov ecx, r10d
    lsr eax, eax, ecx
    uxtb eax, eax
    ldr t0w, [sp, rax, lsl #2]
    add t0w, t0w, #1
    str t0w, [sp, rax, lsl #2]
9:  add r8, r8, #1
    cmp r8, r11
    b.lo 8b
    mov eax, #255
10: ldr edx, [sp, rax, lsl #2]
    cmp edx, ebx
    b.hs 11f
    sub ebx, ebx, edx
    subs eax, eax, #1
    b.pl 10b
    mov eax, #0
11: mov ecx, r10d                   // this byte of the threshold; ebx of its bucket are taken
    lsl eax, eax, ecx
    orr r15d, r15d, eax
    mov eax, #255
    lsl eax, eax, ecx
    orr r9d, r9d, eax
    cbz r10d, 12f
    subs r10d, r10d, #8
    b.pl 7b
    mov r10d, #0
    b 7b
12: add rdi, rbp, #520192           // r15d = threshold pattern; ebx pools equal to it are taken
    add rdi, rdi, #2568
    mov ecx, #0
    mov r8d, #0                     // cells listed
    sub eax, r15d, #1               // pattern > threshold - 1 (as signed: both are >= -1)
    fmov s1, eax
    dup v1.4s, v1.s[0]
13: add r10, rcx, #4                // four scores at a time: none at or above the threshold?
    cmp r10, r14
    b.hi 131f
    add t0, rsi, rcx, lsl #2
    ldr q0, [t0]
    cmgt v0.4s, v0.4s, v1.4s
    MOVMSK4 eax, v0, v31, h31, t0
    cbnz eax, 14f
    mov rcx, r10
    b 13b
131:
    mov r10, r14                    // the last ones
    cmp rcx, r10
    b.hs 161f
14: ldr eax, [rsi, rcx, lsl #2]
    cmp eax, r15d
    b.lo 16f
    b.hi 15f
    cbz ebx, 16f
    sub ebx, ebx, #1
15: lsl eax, ecx, #2
    str eax, [rdi, r8, lsl #2]
    add eax, eax, #1
    add t0, rdi, r8, lsl #2
    str eax, [t0, #4]
    add eax, eax, #1
    add t0, rdi, r8, lsl #2
    str eax, [t0, #8]
    add eax, eax, #1
    add t0, rdi, r8, lsl #2
    str eax, [t0, #12]
    add r8, r8, #4
16: add rcx, rcx, #1
    cmp rcx, r10
    b.lo 14b
    cmp rcx, r14
    b.lo 13b
161:
    lsl rax, r14, #2                // the tail: cells of the unfinished pool
17: cmp rax, r13
    b.hi 18f
    str eax, [rdi, r8, lsl #2]
    add r8, r8, #1
    add rax, rax, #1
    b 17b
18: add t0, rbp, #520192
    str r8, [t0, #2560]
    add sp, sp, #8192
    add sp, sp, #16
19: ret

# Row job: score of pools for the indexer queries of the batch (SPEC.md 9.2, step 4):
# sum over the 4 heads of max(q_head . key, 0), times 1 / sqrt(128),
# for every token whose sc_n is beyond the pool.  The pools of a call (64, 32 KB of keys)
# are gone through once for every SC_G tokens of the batch, whose queries (2 KB each, the
# copies full_attn made) stay in the first-level cache meanwhile; with all tokens for each
# pool, the 256 KB of queries of a prompt batch came from the third-level cache for
# every pool.  The scores of token t are at q_scores + t * (MAX_CTX / 4) * 4.
# rdi = node (pools sc_half node ..), rsi = first, rdx = end.
.equ SC_G, 8
score_job:
    PUSH rbx
    PUSH r12
    PUSH r13
    PUSH r14
    PUSH r15
    adrp t0, sc_half
    ldr rax, [t0, :lo12:sc_half]
    mul rdi, rdi, rax
    add r12, rsi, rdi               // first pool
    add r13, rdx, rdi               // end
    mov r14d, #0                    // first token of the group
0:  add r15, r14, #SC_G             // its end
    adrp t1, bt
    ldr t0, [t1, :lo12:bt]
    cmp r15, t0
    b.ls 6f
    adrp t0, bt
    ldr r15, [t0, :lo12:bt]
6:  mov rsi, r12
1:  mov rbx, r14                    // token
4:  LA rax, sc_n
    ldr t0, [rax, rbx, lsl #3]
    cmp rsi, t0
    b.hs 5f
    LA r9, tk_cx                    // the pool in the pooled keys of the token's sequence
    ldr r9, [r9, rbx, lsl #3]
    adrp t1, cur_co
    ldr t0, [t1, :lo12:cur_co]
    add r9, r9, t0
    ldr r9, [r9, #1120]
    mov rax, rsi
    lsl rax, rax, #9
    add r9, r9, rax
    mov r8, rbx
    lsl r8, r8, #11
    adrp t0, q_scores
    ldr rax, [t0, :lo12:q_scores]
    add r8, r8, rax
    mov t0, #0x4000000
    add r8, r8, t0
    mov r10, rbx
    lsl r10, r10, #18
    add r10, r10, rax
    movi v0.4s, #0                  // the four heads together, two sums each as before
    movi v16.4s, #0
    movi v1.4s, #0                  // (one head after the other, the adds of a head waited
    movi v17.4s, #0
    movi v2.4s, #0                  // for each other: 3 cycles a step, where the multiplier
    movi v18.4s, #0
    movi v3.4s, #0                  // takes one a product)
    movi v19.4s, #0
    movi v4.4s, #0
    movi v20.4s, #0
    movi v5.4s, #0
    movi v21.4s, #0
    movi v6.4s, #0
    movi v22.4s, #0
    movi v7.4s, #0
    movi v23.4s, #0
    mov r11d, #0
3:  add t0, r9, r11
    ldp q8, q24, [t0]
    add t0, r9, r11
    ldp q9, q25, [t0, #32]
    add t0, r8, r11
    ldp q31, q30, [t0]
    fmul v10.4s, v8.4s, v31.4s
    fmul v26.4s, v24.4s, v30.4s
    fadd v0.4s, v0.4s, v10.4s
    fadd v16.4s, v16.4s, v26.4s
    add t0, r8, r11
    ldp q31, q30, [t0, #32]
    fmul v11.4s, v9.4s, v31.4s
    fmul v27.4s, v25.4s, v30.4s
    fadd v1.4s, v1.4s, v11.4s
    fadd v17.4s, v17.4s, v27.4s
    add t0, r8, r11
    ldp q31, q30, [t0, #512]
    fmul v10.4s, v8.4s, v31.4s
    fmul v26.4s, v24.4s, v30.4s
    fadd v2.4s, v2.4s, v10.4s
    fadd v18.4s, v18.4s, v26.4s
    add t0, r8, r11
    ldp q31, q30, [t0, #(512+32)]
    fmul v11.4s, v9.4s, v31.4s
    fmul v27.4s, v25.4s, v30.4s
    fadd v3.4s, v3.4s, v11.4s
    fadd v19.4s, v19.4s, v27.4s
    add t0, r8, r11
    add t1, t0, #1024
    ldp q31, q30, [t1]
    fmul v10.4s, v8.4s, v31.4s
    fmul v26.4s, v24.4s, v30.4s
    fadd v4.4s, v4.4s, v10.4s
    fadd v20.4s, v20.4s, v26.4s
    add t0, r8, r11
    add t1, t0, #(1024+32)
    ldp q31, q30, [t1]
    fmul v11.4s, v9.4s, v31.4s
    fmul v27.4s, v25.4s, v30.4s
    fadd v5.4s, v5.4s, v11.4s
    fadd v21.4s, v21.4s, v27.4s
    add t0, r8, r11
    add t1, t0, #1536
    ldp q31, q30, [t1]
    fmul v10.4s, v8.4s, v31.4s
    fmul v26.4s, v24.4s, v30.4s
    fadd v6.4s, v6.4s, v10.4s
    fadd v22.4s, v22.4s, v26.4s
    add t0, r8, r11
    add t1, t0, #(1536+32)
    ldp q31, q30, [t1]
    fmul v11.4s, v9.4s, v31.4s
    fmul v27.4s, v25.4s, v30.4s
    fadd v7.4s, v7.4s, v11.4s
    fadd v23.4s, v23.4s, v27.4s
    add r11d, r11d, #64
    cmp r11d, #512
    b.lo 3b
    fadd v0.4s, v0.4s, v1.4s        // per head: the two sums, the halves, then the pairs
    fadd v16.4s, v16.4s, v17.4s
    fadd v2.4s, v2.4s, v3.4s        // (x0 + x1) + (x2 + x3), which two vhaddps of one head
    fadd v18.4s, v18.4s, v19.4s
    fadd v4.4s, v4.4s, v5.4s        // gave: here the heads share them
    fadd v20.4s, v20.4s, v21.4s
    fadd v6.4s, v6.4s, v7.4s
    fadd v22.4s, v22.4s, v23.4s
    mov v1.16b, v16.16b
    fadd v0.4s, v0.4s, v1.4s
    mov v3.16b, v18.16b
    fadd v2.4s, v2.4s, v3.4s
    mov v5.16b, v20.16b
    fadd v4.4s, v4.4s, v5.4s
    mov v7.16b, v22.16b
    fadd v6.4s, v6.4s, v7.4s
    faddp v0.4s, v0.4s, v2.4s
    faddp v4.4s, v4.4s, v6.4s
    faddp v0.4s, v0.4s, v4.4s       // the sums of the four heads
    movi v1.4s, #0
    fcmgt v31.4s, v0.4s, v1.4s
    bif v0.16b, v1.16b, v31.16b
    mov s1, v0.s[1]                 // and their sum in the order of the heads
    fadd s1, s0, s1
    mov s2, v0.s[2]
    fadd s1, s1, s2
    mov s2, v0.s[3]
    fadd s1, s1, s2
    adrp t0, f_rs128
    ldr s31, [t0, :lo12:f_rs128]
    fmul s1, s1, s31
    str s1, [r10, rsi, lsl #2]
5:  add rbx, rbx, #1
    cmp rbx, r15
    b.lo 4b
    add rsi, rsi, #1
    cmp rsi, r13
    b.lo 1b
    mov r14, r15
    adrp t1, bt
    ldr t0, [t1, :lo12:bt]
    cmp r14, t0
    b.lo 0b
    POP r15
    POP r14
    POP r13
    POP r12
    POP rbx
    ret

# Attention of the tokens of a batch over the cache cells each attends to (sel, nsel), in
# three row jobs (SPEC.md 4, steps 8 and 9).  The 16 heads are two groups of 8 that share
# one K and one V head; the node of a row is that group.  Every value is computed with the
# operations, and in the order, of one head after the other (a score with two sums over
# alternate groups of 8 dimensions, an output as a sum over the cells in order), so the
# split changes no bit.  Reads qf (q and gate per head) and the half-precision K / V
# caches, writes dout; asc holds the scores, then the weights.
#
# Job 1: q . K.  Row = token * ATT_NCH + chunk of ATT_CH cells.  The K of a cell is
# converted to f32 once and multiplied with the q of the 8 heads, four at a time.
# rdi = group, rsi = first row, rdx = end row.
attn_score_job:
    PUSH rbx
    PUSH rbp
    PUSH r12
    PUSH r13
    PUSH r14
    PUSH r15
    sub sp, sp, #1056               // K of a cell as f32, then: row, end, group
    str rsi, [sp, #1024]
    str rdx, [sp, #1032]
    str rdi, [sp, #1040]
1:  ldr rax, [sp, #1024]
    mov edx, #0
    mov ecx, #ATT_NCH
    udiv t0, rax, rcx               // rax = token, rdx = chunk
    msub rdx, t0, rcx, rax
    mov rax, t0
    mov r14, rax
    adrp t1, ws_size
    ldr t0, [t1, :lo12:ws_size]
    mul rax, rax, t0
    adrp t1, ws_base
    ldr t0, [t1, :lo12:ws_base]
    add rax, rax, t0
    mov r8, rax                     // workspace of the token
    add t0, r8, #520192
    ldr rbp, [t0, #2560]
    lsl rbx, rdx, #7                // first cell
    cmp rbx, rbp
    b.hs 8f
    add r12, rbx, #ATT_CH
    cmp r12, rbp
    csel r12, rbp, r12, hi          // end cell
    add r10, r8, #520192
    add r10, r10, #2568
    ldr r13, [sp, #1040]
    mov r9, r13
    lsl r9, r9, #9
    LA r15, tk_sa
    ldr t0, [r15, r14, lsl #3]      // K of this group inside cell 0, in the token's sequence
    add r9, r9, t0
    mov r14, r13
    lsl r14, r14, #14
    add r14, r8, r14                // q of the first head of the group
    add r14, r14, #331776
    add r14, r14, #3840
    movz t0, #0x100
    movk t0, #0x1, lsl #16
    mul r15, r13, t0
    add r15, r8, r15                // scores of that head
    add r15, r15, #528384
    add r15, r15, #2600
    mov rdx, rbx                    // the caches are read from memory, not from a cache of the
9:  ldr eax, [r10, rdx, lsl #2]     // processor: ask for the whole chunk first, so that the
    lsl rax, rax, #10               // reads overlap instead of following one another
    prfm pldl1keep, [rax, r9]
    add t0, rax, r9
    prfm pldl1keep, [t0, #64]
    add t0, rax, r9
    prfm pldl1keep, [t0, #128]
    add t0, rax, r9
    prfm pldl1keep, [t0, #192]
    add t0, rax, r9
    prfm pldl1keep, [t0, #256]
    add t0, rax, r9
    prfm pldl1keep, [t0, #320]
    add t0, rax, r9
    prfm pldl1keep, [t0, #384]
    add t0, rax, r9
    prfm pldl1keep, [t0, #448]
    add rdx, rdx, #1
    cmp rdx, r12
    b.lo 9b
2:  ldr eax, [r10, rbx, lsl #2]
    lsl rax, rax, #10
    add rax, rax, r9
    mov ecx, #0
3:  ldr q31, [rax, rcx]
    fcvtl2 v16.4s, v31.8h
    fcvtl v0.4s, v31.4h
    add t0, sp, rcx, lsl #1
    stp q0, q16, [t0]
    add t0, rax, rcx
    ldr q31, [t0, #16]
    fcvtl2 v17.4s, v31.8h
    fcvtl v1.4s, v31.4h
    add t0, sp, rcx, lsl #1
    stp q1, q17, [t0, #32]
    add ecx, ecx, #32
    cmp ecx, #512
    b.lo 3b
    mov rdi, r14
    mov rsi, r15
    mov edx, #2
4:  movi v0.4s, #0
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
    mov ecx, #0
5:  add t0, sp, rcx
    ldp q8, q24, [t0]
    add t0, sp, rcx
    ldp q9, q25, [t0, #32]
    add t0, rdi, rcx
    ldp q31, q30, [t0]
    fmul v10.4s, v8.4s, v31.4s
    fmul v26.4s, v24.4s, v30.4s
    fadd v0.4s, v0.4s, v10.4s
    fadd v16.4s, v16.4s, v26.4s
    add t0, rdi, rcx
    ldp q31, q30, [t0, #(0+32)]
    fmul v10.4s, v9.4s, v31.4s
    fmul v26.4s, v25.4s, v30.4s
    fadd v1.4s, v1.4s, v10.4s
    fadd v17.4s, v17.4s, v26.4s
    add t0, rdi, rcx
    add t1, t0, #2048
    ldp q31, q30, [t1]
    fmul v10.4s, v8.4s, v31.4s
    fmul v26.4s, v24.4s, v30.4s
    fadd v2.4s, v2.4s, v10.4s
    fadd v18.4s, v18.4s, v26.4s
    add t0, rdi, rcx
    add t1, t0, #(2048+32)
    ldp q31, q30, [t1]
    fmul v10.4s, v9.4s, v31.4s
    fmul v26.4s, v25.4s, v30.4s
    fadd v3.4s, v3.4s, v10.4s
    fadd v19.4s, v19.4s, v26.4s
    add t0, rdi, rcx
    add t1, t0, #4096
    ldp q31, q30, [t1]
    fmul v10.4s, v8.4s, v31.4s
    fmul v26.4s, v24.4s, v30.4s
    fadd v4.4s, v4.4s, v10.4s
    fadd v20.4s, v20.4s, v26.4s
    add t0, rdi, rcx
    add t1, t0, #4096
    add t1, t1, #32
    ldp q31, q30, [t1]
    fmul v10.4s, v9.4s, v31.4s
    fmul v26.4s, v25.4s, v30.4s
    fadd v5.4s, v5.4s, v10.4s
    fadd v21.4s, v21.4s, v26.4s
    add t0, rdi, rcx
    add t1, t0, #4096
    add t1, t1, #2048
    ldp q31, q30, [t1]
    fmul v10.4s, v8.4s, v31.4s
    fmul v26.4s, v24.4s, v30.4s
    fadd v6.4s, v6.4s, v10.4s
    fadd v22.4s, v22.4s, v26.4s
    add t0, rdi, rcx
    add t1, t0, #4096
    add t1, t1, #2080
    ldp q31, q30, [t1]
    fmul v10.4s, v9.4s, v31.4s
    fmul v26.4s, v25.4s, v30.4s
    fadd v7.4s, v7.4s, v10.4s
    fadd v23.4s, v23.4s, v26.4s
    add ecx, ecx, #64
    cmp ecx, #1024
    b.lo 5b
    fadd v0.4s, v0.4s, v1.4s
    fadd v16.4s, v16.4s, v17.4s
    mov v8.16b, v16.16b
    fadd v0.4s, v0.4s, v8.4s
    faddp v0.4s, v0.4s, v0.4s
    faddp v0.4s, v0.4s, v0.4s
    adrp t0, f_kq
    ldr s31, [t0, :lo12:f_kq]
    fmul s0, s0, s31
    str s0, [rsi, rbx, lsl #2]
    fadd v2.4s, v2.4s, v3.4s
    fadd v18.4s, v18.4s, v19.4s
    mov v8.16b, v18.16b
    fadd v2.4s, v2.4s, v8.4s
    faddp v2.4s, v2.4s, v2.4s
    faddp v2.4s, v2.4s, v2.4s
    adrp t0, f_kq
    ldr s31, [t0, :lo12:f_kq]
    fmul s2, s2, s31
    add t0, rsi, rbx, lsl #2
    str s2, [t0, #(1*SEL_MAX*4)]
    fadd v4.4s, v4.4s, v5.4s
    fadd v20.4s, v20.4s, v21.4s
    mov v8.16b, v20.16b
    fadd v4.4s, v4.4s, v8.4s
    faddp v4.4s, v4.4s, v4.4s
    faddp v4.4s, v4.4s, v4.4s
    adrp t0, f_kq
    ldr s31, [t0, :lo12:f_kq]
    fmul s4, s4, s31
    add t0, rsi, rbx, lsl #2
    add t1, t0, #16384
    str s4, [t1, #64]
    fadd v6.4s, v6.4s, v7.4s
    fadd v22.4s, v22.4s, v23.4s
    mov v8.16b, v22.16b
    fadd v6.4s, v6.4s, v8.4s
    faddp v6.4s, v6.4s, v6.4s
    faddp v6.4s, v6.4s, v6.4s
    adrp t0, f_kq
    ldr s31, [t0, :lo12:f_kq]
    fmul s6, s6, s31
    add t0, rsi, rbx, lsl #2
    add t1, t0, #24576
    str s6, [t1, #96]
    add rdi, rdi, #8192
    add rsi, rsi, #32768
    add rsi, rsi, #128
    subs edx, edx, #1
    b.ne 4b
    add rbx, rbx, #1
    cmp rbx, r12
    b.lo 2b
8:  ldr rax, [sp, #1024]
    add rax, rax, #1
    str rax, [sp, #1024]
    ldr t0, [sp, #1032]
    cmp rax, t0
    b.lo 1b
    add sp, sp, #1056
    POP r15
    POP r14
    POP r13
    POP r12
    POP rbp
    POP rbx
    ret

# Job 2: the scores of a head become its weights.  Row = token * 8 + head inside the group.
# rdi = group, rsi = first row, rdx = end row.
attn_soft_job:
    PUSH x30
    PUSH rbx
    PUSH r12
    PUSH r13
    mov rbx, rsi
    mov r12, rdx
    mov r13, rdi
1:  mov rax, rbx
    lsr rax, rax, #3
    adrp t1, ws_size
    ldr t0, [t1, :lo12:ws_size]
    mul rax, rax, t0
    adrp t1, ws_base
    ldr t0, [t1, :lo12:ws_base]
    add rax, rax, t0
    add t0, rax, #520192
    ldr rcx, [t0, #2560]
    mov edx, ebx
    and edx, edx, #7
    add rdx, rdx, r13, lsl #3       // head
    mov t0, #(SEL_MAX*4)
    mul rdx, rdx, t0
    add rsi, rax, rdx
    add rsi, rsi, #528384
    add rsi, rsi, #2600
    mov rdx, rsi
    bl softmax
    add rbx, rbx, #1
    cmp rbx, r12
    b.lo 1b
    POP r13
    POP r12
    POP rbx
    POP x30
    ret

# Job 3: weighted sum of V and the output gate.  Row = token * 8 + slice of 32 of the 256
# dimensions; the 8 heads of the group one after the other, each over the cells in order.
# The slices are converted to f32 once, VC cells at a time, and the 8 heads take their
# sums over those cells from there, two heads at a time: what binds such a sum on this
# processor is the 32 bytes a cycle it loads, and the two heads share the loads of the
# values.  (Converted inside the sum, once for each head: 9.2 cycles a cell and head;
# this way 4.5.)
# rdi = group, rsi = first row, rdx = end row.
.equ VC, 64                         // cells converted at a time (8 KB as f32)
.equ VF_CV, SEL_MAX*64              // in the frame: the slice of every cell (f16), the f32
.equ VF_ACC, VF_CV+VC*128           // of VC cells, the 4 sums of each of the 8 heads,
.equ VF_L, VF_ACC+1024              // then: row, end, group, the stack pointer
attn_v_job:
    PUSH x30
    PUSH rbx
    PUSH rbp
    PUSH r12
    PUSH r13
    PUSH r14
    PUSH r15
    mov rax, sp
    sub sp, sp, #139264
    sub sp, sp, #1568
    mov t0, sp
    and sp, t0, #-64
    add t0, sp, #139264
    str rax, [t0, #1560]
    add t0, sp, #139264
    str rsi, [t0, #1536]
    add t0, sp, #139264
    str rdx, [t0, #1544]
    add t0, sp, #139264
    str rdi, [t0, #1552]
1:  add t0, sp, #139264
    ldr rax, [t0, #1536]
    mov r12, rax
    and r12d, r12d, #7
    lsl r12, r12, #7                // byte offset of the slice in the 256 f32 of a head
    lsr rax, rax, #3
    mov r11, rax                    // the token
    adrp t1, ws_size
    ldr t0, [t1, :lo12:ws_size]
    mul rax, rax, t0
    adrp t1, ws_base
    ldr t0, [t1, :lo12:ws_base]
    add rax, rax, t0
    mov r8, rax                     // workspace of the token
    add t0, r8, #520192
    ldr rbp, [t0, #2560]
    add r10, r8, #520192
    add r10, r10, #2568
    add t0, sp, #139264
    ldr r13, [t0, #1552]
    mov r9, r13
    lsl r9, r9, #9
    LA rax, tk_sb
    ldr t0, [rax, r11, lsl #3]
    add r9, r9, t0
    mov rax, r12
    lsr rax, rax, #1
    add r9, r9, rax                 // the slice of V of this group inside cell 0 (f16)
    movz t0, #0x100
    movk t0, #0x1, lsl #16
    mul r11, r13, t0
    add r11, r8, r11                // weights of the first head of the group
    add r11, r11, #528384
    add r11, r11, #2600
    mov r14, r13
    lsl r14, r14, #14
    add r14, r8, r14
    add r14, r14, #335872
    add r14, r14, #768
    add r14, r14, r12               // its gate, this slice
    mov r15, r13
    lsl r15, r15, #13
    add r15, r8, r15
    add r15, r15, #196608
    add r15, r15, #1712
    add r15, r15, r12               // its output, this slice
    mov ebx, #0                     // Gather the slice of every cell first.  In the cache
    mov rdx, sp                     // the slices lie 1024 bytes apart, which is 32 of the 512
9:  ldr eax, [r10, rbx, lsl #2]     // sets of the second-level cache: read in place, the 8
    lsl rax, rax, #10               // passes below would fetch every cell 8 times.
    add t0, rax, r9
    ldp q0, q16, [t0]
    add t0, rax, r9
    ldp q1, q17, [t0, #32]
    stp q0, q16, [rdx]
    stp q1, q17, [rdx, #32]
    add rdx, rdx, #64
    add rbx, rbx, #1
    cmp rbx, rbp
    b.lo 9b
    movi v0.4s, #0
    movi v16.4s, #0
    mov eax, #0
7:  add t0, sp, rax
    add t1, t0, #139264
    add t1, t1, #512
    stp q0, q16, [t1]
    add eax, eax, #32
    cmp eax, #1024
    b.lo 7b
    mov r9d, #0                     // first cell of the chunk
6:  add r10, r9, #VC
    cmp r10, rbp
    csel r10, rbp, r10, hi          // its end
    mov rax, r9
    lsl rax, rax, #6
    add rax, sp, rax
    add rdx, sp, #131072
    add rdx, rdx, #512
    mov rcx, r9
5:  ldr q31, [rax]
    fcvtl2 v16.4s, v31.8h
    fcvtl v0.4s, v31.4h
    ldr q31, [rax, #16]
    fcvtl2 v17.4s, v31.8h
    fcvtl v1.4s, v31.4h
    ldr q31, [rax, #32]
    fcvtl2 v18.4s, v31.8h
    fcvtl v2.4s, v31.4h
    ldr q31, [rax, #48]
    fcvtl2 v19.4s, v31.8h
    fcvtl v3.4s, v31.4h
    stp q0, q16, [rdx]
    stp q1, q17, [rdx, #32]
    stp q2, q18, [rdx, #64]
    stp q3, q19, [rdx, #96]
    add rax, rax, #64
    add rdx, rdx, #128
    add rcx, rcx, #1
    cmp rcx, r10
    b.lo 5b
    mov rsi, r11                    // weights of the first head of a pair
    add rdi, sp, #139264            // its sums
    add rdi, rdi, #512
    mov r8d, #4
4:  ldp q8, q24, [rdi]
    ldp q9, q25, [rdi, #32]
    ldp q10, q26, [rdi, #64]
    ldp q11, q27, [rdi, #96]
    ldp q12, q28, [rdi, #128]
    ldp q13, q29, [rdi, #160]
    ldp q14, q30, [rdi, #192]
    ldp q15, q31, [rdi, #224]
    add rax, sp, #131072
    add rax, rax, #512
    mov rbx, r9
3:  add t0, rsi, rbx, lsl #2
    ld1r {v4.4s}, [t0]
    mov v20.16b, v4.16b
    add t0, rsi, rbx, lsl #2
    add t1, t0, #8192
    add t1, t1, #32
    ld1r {v5.4s}, [t1]
    mov v21.16b, v5.16b
    ldp q0, q16, [rax]
    ldp q1, q17, [rax, #32]
    ldp q2, q18, [rax, #64]
    ldp q3, q19, [rax, #96]
    fmul v6.4s, v0.4s, v4.4s
    fmul v22.4s, v16.4s, v20.4s
    fadd v8.4s, v8.4s, v6.4s
    fadd v24.4s, v24.4s, v22.4s
    fmul v7.4s, v1.4s, v4.4s
    fmul v23.4s, v17.4s, v20.4s
    fadd v9.4s, v9.4s, v7.4s
    fadd v25.4s, v25.4s, v23.4s
    fmul v6.4s, v2.4s, v4.4s
    fmul v22.4s, v18.4s, v20.4s
    fadd v10.4s, v10.4s, v6.4s
    fadd v26.4s, v26.4s, v22.4s
    fmul v7.4s, v3.4s, v4.4s
    fmul v23.4s, v19.4s, v20.4s
    fadd v11.4s, v11.4s, v7.4s
    fadd v27.4s, v27.4s, v23.4s
    fmul v6.4s, v0.4s, v5.4s
    fmul v22.4s, v16.4s, v21.4s
    fadd v12.4s, v12.4s, v6.4s
    fadd v28.4s, v28.4s, v22.4s
    fmul v7.4s, v1.4s, v5.4s
    fmul v23.4s, v17.4s, v21.4s
    fadd v13.4s, v13.4s, v7.4s
    fadd v29.4s, v29.4s, v23.4s
    fmul v6.4s, v2.4s, v5.4s
    fmul v22.4s, v18.4s, v21.4s
    fadd v14.4s, v14.4s, v6.4s
    fadd v30.4s, v30.4s, v22.4s
    fmul v7.4s, v3.4s, v5.4s
    fmul v23.4s, v19.4s, v21.4s
    fadd v15.4s, v15.4s, v7.4s
    fadd v31.4s, v31.4s, v23.4s
    add rax, rax, #128
    add rbx, rbx, #1
    cmp rbx, r10
    b.lo 3b
    stp q8, q24, [rdi]
    stp q9, q25, [rdi, #32]
    stp q10, q26, [rdi, #64]
    stp q11, q27, [rdi, #96]
    stp q12, q28, [rdi, #128]
    stp q13, q29, [rdi, #160]
    stp q14, q30, [rdi, #192]
    stp q15, q31, [rdi, #224]
    add rsi, rsi, #16384
    add rsi, rsi, #64
    add rdi, rdi, #256
    subs r8d, r8d, #1
    b.ne 4b
    mov r9, r10
    cmp r9, rbp
    b.lo 6b
    add r12, sp, #139264
    add r12, r12, #512
    mov r13d, #8
2:  ldp q0, q16, [r14]
    LA t0, v_sign
    ldp q31, q30, [t0]
    eor v0.16b, v0.16b, v31.16b
    eor v16.16b, v16.16b, v30.16b
    bl vexp8
    LA t0, v_one
    ldp q31, q30, [t0]
    fadd v0.4s, v0.4s, v31.4s
    fadd v16.4s, v16.4s, v30.4s
    ldp q4, q20, [r12]
    fdiv v0.4s, v4.4s, v0.4s
    fdiv v16.4s, v20.4s, v16.4s
    stp q0, q16, [r15]
    ldp q0, q16, [r14, #32]
    LA t0, v_sign
    ldp q31, q30, [t0]
    eor v0.16b, v0.16b, v31.16b
    eor v16.16b, v16.16b, v30.16b
    bl vexp8
    LA t0, v_one
    ldp q31, q30, [t0]
    fadd v0.4s, v0.4s, v31.4s
    fadd v16.4s, v16.4s, v30.4s
    ldp q4, q20, [r12, #32]
    fdiv v0.4s, v4.4s, v0.4s
    fdiv v16.4s, v20.4s, v16.4s
    stp q0, q16, [r15, #32]
    ldp q0, q16, [r14, #64]
    LA t0, v_sign
    ldp q31, q30, [t0]
    eor v0.16b, v0.16b, v31.16b
    eor v16.16b, v16.16b, v30.16b
    bl vexp8
    LA t0, v_one
    ldp q31, q30, [t0]
    fadd v0.4s, v0.4s, v31.4s
    fadd v16.4s, v16.4s, v30.4s
    ldp q4, q20, [r12, #64]
    fdiv v0.4s, v4.4s, v0.4s
    fdiv v16.4s, v20.4s, v16.4s
    stp q0, q16, [r15, #64]
    ldp q0, q16, [r14, #96]
    LA t0, v_sign
    ldp q31, q30, [t0]
    eor v0.16b, v0.16b, v31.16b
    eor v16.16b, v16.16b, v30.16b
    bl vexp8
    LA t0, v_one
    ldp q31, q30, [t0]
    fadd v0.4s, v0.4s, v31.4s
    fadd v16.4s, v16.4s, v30.4s
    ldp q4, q20, [r12, #96]
    fdiv v0.4s, v4.4s, v0.4s
    fdiv v16.4s, v20.4s, v16.4s
    stp q0, q16, [r15, #96]
    add r12, r12, #128
    add r14, r14, #2048
    add r15, r15, #1024
    subs r13d, r13d, #1
    b.ne 2b
    add t0, sp, #139264
    ldr rax, [t0, #1536]
    add rax, rax, #1
    add t0, sp, #139264
    str rax, [t0, #1536]
    add t1, sp, #139264
    ldr t0, [t1, #1544]
    cmp rax, t0
    b.lo 1b
    add t1, sp, #139264
    ldr t0, [t1, #1560]
    mov sp, t0
    POP r15
    POP r14
    POP r13
    POP r12
    POP rbp
    POP rbx
    POP x30
    ret

# PLE table lookup (SPEC.md 7.1, 7.2) for the token of the current TLOOP step: the n-gram
# hash of the token and its two predecessors selects 16 rows of per_layer_token_embd
# -> ple_emb.  Uses rbp = workspace, r12 = index in the batch.
# Clobbers all caller-saved registers.
ple_gather:
    PUSH x30
    PUSH rbx
    PUSH r13
    PUSH r14
    PUSH r15
    adrp t0, bt_tok
    ldr rax, [t0, :lo12:bt_tok]
    ldr edi, [rax, r12, lsl #2]     // this token
    LA rcx, tk_cx                   // predecessors: from the sequence's tokens in the batch,
    ldr rcx, [rcx, r12, lsl #3]     // else its committed ones
    ldr r8, [rcx, #1456]
    ldr r9, [rcx, #1464]
    LA rcx, tk_s0
    mov rdx, r12
    ldr t0, [rcx, r12, lsl #3]
    subs rdx, rdx, t0
    b.eq 1f
    mov r9, r8
    add t0, rax, r12, lsl #2
    ldr r8d, [t0, #-4]
    cmp rdx, #2
    b.lo 1f
    add t0, rax, r12, lsl #2
    ldr r9d, [t0, #-8]
1:
                                    // the EOS / sequence-start cut
    tbnz r8, #63, 2f
    movz t0, #0xc8ec
    movk t0, #0x3, lsl #16
    cmp r8, t0
    b.ne 3f
2:  movz r8, #0xc8ec
    movk r8, #0x3, lsl #16
    movz r9, #0xc8ec
    movk r9, #0x3, lsl #16
3:  tbz r9, #63, 4f
    movz r9, #0xc8ec
    movk r9, #0x3, lsl #16
4:  adrp t1, ple_mul
    ldr t0, [t1, :lo12:ple_mul]
    mul rdi, rdi, t0
    adrp t1, ple_mul+8
    ldr t0, [t1, :lo12:ple_mul+8]
    mul r8, r8, t0
    adrp t1, ple_mul+16
    ldr t0, [t1, :lo12:ple_mul+16]
    mul r9, r9, t0
    eor rdi, rdi, r8
    mov r13, rdi                    // bigram hash
    eor rdi, rdi, r9
    mov r15, rdi                    // trigram hash
    adrp t0, g_tab+40
    ldr r14, [t0, :lo12:g_tab+40]
    mov ebx, #0
    LA t1, tab_mem                  // (a private copy of the table, -P, needs none of this)
    ldr t0, [t1]
    cbnz t0, 5f                     // the table is 10 GB of the mapped file and mostly not
50: mov rax, r13                    // in the page cache: ask for the pages of all 16 rows
    cmp ebx, #8                     // first (madvise WILLNEED), so that they are read side
    csel rax, r15, rax, hs          // by side and not one after the other (D54)
    mov edx, #0
    LA rcx, ple_voc
    ldr t0, [rcx, rbx, lsl #3]
    udiv t1, rax, t0
    msub rdx, t1, t0, rax
    LA rcx, ple_off
    ldr t0, [rcx, rbx, lsl #3]
    add rdx, rdx, t0
    PUSH rdx
    ldr edi, [r14, #T_TYPE]
    ldr rsi, [r14, #T_DIMS]
    bl type_row_bytes
    POP rdx
    mul rdx, rdx, rax
    ldr rdi, [r14, #T_DATA]
    add rdi, rdi, rdx
    add rsi, rdi, rax
    add rsi, rsi, #4095
    and rdi, rdi, #0xfffffffffffff000
    and rsi, rsi, #0xfffffffffffff000
    sub rsi, rsi, rdi
    mov edx, #3                     // MADV_WILLNEED
    SYS_MADVISE
    add ebx, ebx, #1
    cmp ebx, #16
    b.lo 50b
    mov ebx, #0
5:  mov rax, r13
    cmp ebx, #8
    csel rax, r15, rax, hs
    mov edx, #0
    LA rcx, ple_voc
    ldr t0, [rcx, rbx, lsl #3]
    udiv t1, rax, t0
    msub rdx, t1, t0, rax
    LA rcx, ple_off
    ldr t0, [rcx, rbx, lsl #3]      // row
    add rdx, rdx, t0
    PUSH rdx
    ldr edi, [r14, #T_TYPE]
    ldr rsi, [r14, #T_DIMS]
    bl type_row_bytes
    POP rdx
    PUSH rdx
    mul rdx, rdx, rax
    ldr rsi, [r14, #T_DATA]
    add rsi, rsi, rdx
    ldr edi, [r14, #T_TYPE]
    mov rdx, rbx
    lsl rdx, rdx, #9
    add rdx, rbp, rdx
    add rdx, rdx, #372736
    mov ecx, #128
    bl dequant
    POP rsi
    mov rdi, r14
    mov rdx, rbx
    lsl rdx, rdx, #9
    add rdx, rbp, rdx
    add rdx, rdx, #372736
    bl lora_lookup
    add ebx, ebx, #1
    cmp ebx, #16
    b.lo 5b
    // DUMPW d_ple_embd, ple_emb, D
    LA rdi, d_ple_embd
    add rsi, rbp, #372736
    mov edx, #D
    mov rcx, r12
    bl dump_vec
    POP r15
    POP r14
    POP r13
    POP rbx
    POP x30
    ret

# Through tok_par (rbp = workspace, r12 = index): the embedding row of the token into the
# four streams and its 16 rows of the n-gram table.  May clobber every register.
embed_tok:
    PUSH x30
    adrp t0, bt_tok
    ldr rax, [t0, :lo12:bt_tok]
    ldr r13d, [rax, r12, lsl #2]
    adrp t1, n_vocab
    ldr t0, [t1, :lo12:n_vocab]
    cmp r13, t0
    b.hs .Ltok
    adrp t0, g_tab                  // embedding row -> stream 0, then copied to the others
    ldr rbx, [t0, :lo12:g_tab]
    ldr edi, [rbx, #T_TYPE]
    ldr rsi, [rbx, #T_DIMS]
    bl type_row_bytes
    mul rax, rax, r13
    ldr rsi, [rbx, #T_DATA]
    add rsi, rsi, rax
    ldr edi, [rbx, #T_TYPE]
    mov rdx, rbp
    mov ecx, #D
    bl dequant
    mov rdi, rbx
    mov rsi, r13
    mov rdx, rbp
    bl lora_lookup
    // DUMPW d_embd, R, D
    LA rdi, d_embd
    mov rsi, rbp
    mov edx, #D
    mov rcx, r12
    bl dump_vec
    mov rsi, rbp
    add rdi, rbp, #8192
    mov ecx, #(3*D)
    REP_MOVSD
    bl ple_gather
    POP x30
    ret

# PLE injection into the residual, block 1 only (SPEC.md 7.3).  The history of a state set
# is 9 columns of HCD values, the oldest first: the normed gated values of the 9 positions
# before it.  The work per token runs through tok_par in two parts: ple_a needs nothing of
# other tokens; ple_b reads the columns of the positions 9, 6 and 3 before its own, from
# the committed history or from the workspace of an earlier token of the batch (all of
# ple_a is done by then), and writes the history of its own state set.
# Clobbers all caller-saved registers.
ple_inject:
    PUSH x30
    PUSH rbx
    PUSH rbp
    PUSH r12
    PUSH r13
    PUSH r14
    // LT rdi, X_PK
    adrp t0, cur_lt
    ldr rdi, [t0, :lo12:cur_lt]
    ldr rdi, [rdi, #(X_PK*8)]
    movz esi, #0xb000
    movk esi, #0x5, lsl #16
    movz edx, #0xd000
    movk edx, #0x5, lsl #16
    mov ecx, #0
    bl prod_dense
    // LT rdi, X_PV
    adrp t0, cur_lt
    ldr rdi, [t0, :lo12:cur_lt]
    ldr rdi, [rdi, #(X_PV*8)]
    movz esi, #0xb000
    movk esi, #0x5, lsl #16
    movz edx, #0x5000
    movk edx, #0x6, lsl #16
    mov ecx, #0
    bl prod_dense
    // LT rdi, X_PCONV  // dilated causal conv: taps at t-9, t-6, t-3, t
    adrp t0, cur_lt
    ldr rdi, [t0, :lo12:cur_lt]
    ldr rdi, [rdi, #(X_PCONV*8)]
    LA rdx, cvw
    bl tensor_f32
    // LT rdi, X_PNK  // the three norm weight vectors
    adrp t0, cur_lt
    ldr rdi, [t0, :lo12:cur_lt]
    ldr rdi, [rdi, #(X_PNK*8)]
    LA rdx, ple_gk
    bl tensor_f32
    // LT rdi, X_PNQ
    adrp t0, cur_lt
    ldr rdi, [t0, :lo12:cur_lt]
    ldr rdi, [rdi, #(X_PNQ*8)]
    LA rdx, ple_gq
    bl tensor_f32
    // LT rdi, X_PNC
    adrp t0, cur_lt
    ldr rdi, [t0, :lo12:cur_lt]
    ldr rdi, [rdi, #(X_PNC*8)]
    LA rdx, gam
    bl tensor_f32
    LA rdi, ple_a
    bl tok_par
    LA rdi, ple_b
    bl tok_par
    adrp t0, bt                     // a batch that keeps only its last version: its history
    ldr rax, [t0, :lo12:bt]
    adrp t1, bt_big                 // is the last 9 tokens' columns (ple_b wrote none)
    ldr t0, [t1, :lo12:bt_big]
    cbz t0, 2f
    LA rcx, tk_wr
    add t0, rcx, rax, lsl #3
    ldr rdi, [t0, #-8]
    mov t0, #O_RING
    add rdi, rdi, t0
    sub rax, rax, #9
    movz t0, #0x2000
    movk t0, #0x1a, lsl #16
    mul rax, rax, t0
    adrp t1, ws_base
    ldr t0, [t1, :lo12:ws_base]
    add rax, rax, t0
    mov edx, #9
1:  add rsi, rax, #487424
    mov ecx, #HCD
    REP_MOVSD
    add rax, rax, #1712128
    subs edx, edx, #1
    b.ne 1b
2:  POP r14
    POP r13
    POP r12
    POP rbp
    POP rbx
    POP x30
    ret

# First part for one token (rbp = workspace, r12 = index): normed key and query, the gate
# per stream, the gated value and its norm.  Touches only the token's workspace.
ple_a:
    PUSH x30
    mov ebx, #0
1:  add rsi, rbp, rbx, lsl #2
    add rsi, rsi, #380928
    mov rdx, rsi
    LA rax, ple_gk
    add r8, rax, rbx, lsl #2
    mov ecx, #D
    adrp t0, f_eps
    ldr s0, [t0, :lo12:f_eps]
    bl rms_norm
    add rbx, rbx, #D
    cmp rbx, #8192
    b.lo 1b
    mov ebx, #0
2:  add rsi, rbp, rbx, lsl #2
    add rdx, rbp, rbx, lsl #2
    add rdx, rdx, #421888
    LA rax, ple_gq
    add r8, rax, rbx, lsl #2
    mov ecx, #D
    adrp t0, f_eps
    ldr s0, [t0, :lo12:f_eps]
    bl rms_norm
    add rbx, rbx, #D
    cmp rbx, #8192
    b.lo 2b
    mov ebx, #0                     // per stream: scalar gate, gated value
3:  add rsi, rbp, rbx, lsl #2
    add rsi, rsi, #380928
    add rdx, rbp, rbx, lsl #2
    add rdx, rdx, #421888
    mov ecx, #D
    bl dot_f32
    adrp t0, f_rs2048
    ldr s31, [t0, :lo12:f_rs2048]
    fmul s0, s0, s31
    movi v1.4s, #0
    fcmp s0, s1
    b.eq 5f                         // sgn(0) = 0
    b.vs 5f
    adrp t0, f_abs
    ldr q31, [t0, :lo12:f_abs]
    and v2.16b, v0.16b, v31.16b
    adrp t0, f_eps
    ldr s31, [t0, :lo12:f_eps]
    fcmp s2, s31
    fcsel s2, s2, s31, gt
    fsqrt s2, s2
    fcmp s0, s1
    mov v0.16b, v2.16b
    b.gt 5f
    fsub s0, s1, s2
5:  bl sigmoidf
    add rdx, rbp, rbx, lsl #2
    add rdx, rdx, #454656
    mov ecx, #0
6:  add t0, rbp, rcx, lsl #2
    add t1, t0, #413696
    ldr s31, [t1]
    fmul s1, s0, s31
    str s1, [rdx, rcx, lsl #2]
    add ecx, ecx, #1
    cmp ecx, #D
    b.lo 6b
    add rbx, rbx, #D
    cmp rbx, #8192
    b.lo 3b
    // DUMPW d_ple_gv, gv, HCD
    LA rdi, d_ple_gv
    add rsi, rbp, #454656
    mov edx, #HCD
    mov rcx, r12
    bl dump_vec
    mov ebx, #0
7:  add rsi, rbp, rbx, lsl #2
    add rsi, rsi, #454656
    add rdx, rbp, rbx, lsl #2
    add rdx, rdx, #487424
    LA rax, gam
    add r8, rax, rbx, lsl #2
    mov ecx, #D
    adrp t0, f_eps
    ldr s0, [t0, :lo12:f_eps]
    bl rms_norm
    add rbx, rbx, #D
    cmp rbx, #8192
    b.lo 7b
    POP x30
    ret

# The column of the position rax before the token r12 (rax = 1 .. 9) -> rax.  Clobbers rcx.
ple_col:
    PUSH rdx
    LA rdx, tk_s0
    ldr rdx, [rdx, r12, lsl #3]     // the first token of the sequence in the batch
    mov rcx, r12
    sub rcx, rcx, rax
    cmp rcx, rdx
    b.lt 1f
    movz t0, #0x2000                // a token of the batch: its normed gated value
    movk t0, #0x1a, lsl #16
    mul rcx, rcx, t0
    adrp t1, ws_base
    ldr t0, [t1, :lo12:ws_base]
    add rcx, rcx, t0
    add rax, rcx, #487424
    POP rdx
    ret
1:  sub rcx, rcx, rdx               // before them: column 9 - rax + (r12 - first) of the
    add rcx, rcx, #9                // committed history of the sequence
    lsl rcx, rcx, #15
    LA rax, tk_rd
    ldr rax, [rax, rdx, lsl #3]
    add rax, rax, rcx
    mov t0, #0x3ed0000
    add rax, rax, t0
    POP rdx
    ret

# Second part for one token: the conv over the history, the history of the token's state
# set (a batch of more than N_SETS - 1 tokens keeps none but the last, ple_inject), silu,
# and the sum into the residual.
ple_b:
    PUSH x30
    mov eax, #9
    bl ple_col
    mov r9, rax
    mov eax, #6
    bl ple_col
    mov r10, rax
    mov eax, #3
    bl ple_col
    mov r11, rax
    LA r8, cvw
    mov ecx, #0
8:  ldr s0, [r8]
    ldr s31, [r9, rcx, lsl #2]
    fmul s0, s0, s31
    ldr s1, [r8, #4]
    ldr s31, [r10, rcx, lsl #2]
    fmul s1, s1, s31
    fadd s0, s0, s1
    ldr s1, [r8, #8]
    ldr s31, [r11, rcx, lsl #2]
    fmul s1, s1, s31
    fadd s0, s0, s1
    ldr s1, [r8, #12]
    add t0, rbp, rcx, lsl #2
    add t1, t0, #487424
    ldr s31, [t1]
    fmul s1, s1, s31
    fadd s0, s0, s1
    add t0, rbp, rcx, lsl #2
    add t1, t0, #163840
    str s0, [t1, #1712]
    add r8, r8, #16
    add rcx, rcx, #1
    cmp rcx, #8192
    b.lo 8b
    adrp t1, bt_big
    ldr t0, [t1, :lo12:bt_big]
    cbnz t0, 2f
    LA rcx, tk_wr                   // the history of the set this token writes: the columns
    ldr rdi, [rcx, r12, lsl #3]     // of the 8 positions before it, then its own
    mov t0, #O_RING
    add rdi, rdi, t0
    mov ebx, #9
1:  mov rax, rbx
    subs rax, rax, #1
    b.eq 11f
    bl ple_col
    mov rsi, rax
    b 12f
11: add rsi, rbp, #487424
12: mov ecx, #HCD
    REP_MOVSD
    subs ebx, ebx, #1
    b.ne 1b
2:  add rsi, rbp, #163840
    add rsi, rsi, #1712
    mov ecx, #HCD
    bl vec_silu
    // DUMPW d_ple_conv, cv, HCD
    LA rdi, d_ple_conv
    add rsi, rbp, #163840
    add rsi, rsi, #1712
    mov edx, #HCD
    mov rcx, r12
    bl dump_vec
    mov ecx, #0
9:  add t0, rbp, rcx
    add t1, t0, #454656
    ldp q0, q16, [t1]
    add t0, rbp, rcx
    add t1, t0, #163840
    add t1, t1, #1712
    ldp q31, q30, [t1]
    fadd v0.4s, v0.4s, v31.4s
    fadd v16.4s, v16.4s, v30.4s
    add t0, rbp, rcx
    ldp q31, q30, [t0]
    fadd v0.4s, v0.4s, v31.4s
    fadd v16.4s, v16.4s, v30.4s
    add t0, rbp, rcx
    stp q0, q16, [t0]
    add ecx, ecx, #32
    cmp ecx, #32768
    b.lo 9b
    POP x30
    ret

# Make block r13 (0 .. 40) the current one: its tensors and its state.
# Clobbers rax, rcx.
set_block:
    adrp t0, cur_il
    str r13, [t0, :lo12:cur_il]
    adrp t0, cur_sub
    str xzr, [t0, :lo12:cur_sub]
    mov rax, r13
    lsl rax, rax, #LT_SHIFT
    LA rcx, ltab
    add rax, rax, rcx
    adrp t0, cur_lt
    str rax, [t0, :lo12:cur_lt]
    lsl rax, r13, #3
    adrp t0, cur_co
    str rax, [t0, :lo12:cur_co]
    LA rcx, st_a
    ldr rax, [rcx, r13, lsl #3]
    adrp t0, cur_sa
    str rax, [t0, :lo12:cur_sa]
    LA rcx, st_b
    ldr rax, [rcx, r13, lsl #3]
    adrp t0, cur_sb
    str rax, [t0, :lo12:cur_sb]
    LA rcx, st_r
    ldr rax, [rcx, r13, lsl #3]
    adrp t0, cur_sr
    str rax, [t0, :lo12:cur_sr]
    LA rcx, st_p
    ldr rax, [rcx, r13, lsl #3]
    adrp t0, cur_sp
    str rax, [t0, :lo12:cur_sp]
    mov rax, r13
    lsr rax, rax, #2
    neg rax, rax
    add rax, rax, r13
    adrp t0, cur_lidx
    str rax, [t0, :lo12:cur_lidx]
    ret

# ---- MTP draft block (SPEC.md 12): block 40 predicts the token after the next one from
# the hidden state of a position and the token that follows it.  Its attention cache holds
# the pair (h of position p - 1, token p) at every position p; mtp_h[0] is the hidden
# state of the last committed position, mtp_h[t + 1] that of token t of the last batch.

# Work per token of mtp_input (through tok_par: rbp = workspace, r12 = index).
# The embedding of the token, normed; the hidden state, one norm over all 8192 values;
# per stream [e ; h_s] in exs.
mtp_in_a:
    PUSH x30
    adrp t0, bt_tok
    ldr rax, [t0, :lo12:bt_tok]
    ldr r13d, [rax, r12, lsl #2]
    adrp t0, g_tab
    ldr rbx, [t0, :lo12:g_tab]
    ldr edi, [rbx, #T_TYPE]
    ldr rsi, [rbx, #T_DIMS]
    bl type_row_bytes
    mul rax, rax, r13
    ldr rsi, [rbx, #T_DATA]
    add rsi, rsi, rax
    ldr edi, [rbx, #T_TYPE]
    add rdx, rbp, #315392
    add rdx, rdx, #3824
    mov ecx, #D
    bl dequant
    mov rdi, rbx
    mov rsi, r13
    add rdx, rbp, #315392
    add rdx, rdx, #3824
    bl lora_lookup
    adrp t0, mtp_ge
    ldr r8, [t0, :lo12:mtp_ge]
    add rsi, rbp, #315392
    add rsi, rsi, #3824
    mov rdx, rsi
    mov ecx, #D
    adrp t0, f_eps
    ldr s0, [t0, :lo12:f_eps]
    bl rms_norm
    adrp t0, mtp_gh
    ldr r8, [t0, :lo12:mtp_gh]
    mov rsi, r12
    lsl rsi, rsi, #15
    adrp t0, mtp_h
    ldr rax, [t0, :lo12:mtp_h]
    add rsi, rsi, rax
    add rdx, rbp, #32768
    mov ecx, #HCD
    adrp t0, f_eps
    ldr s0, [t0, :lo12:f_eps]
    bl rms_norm
    mov ebx, #0
1:  mov rax, rbx
    lsl rax, rax, #14
    add rdi, rbp, rax
    add rdi, rdi, #249856
    add rdi, rdi, #3824
    add rsi, rbp, #315392
    add rsi, rsi, #3824
    mov ecx, #D
    REP_MOVSD
    mov rax, rbx
    lsl rax, rax, #13
    add rsi, rbp, rax
    add rsi, rsi, #32768
    mov ecx, #D
    REP_MOVSD
    add ebx, ebx, #1
    cmp ebx, #4
    b.lo 1b
    POP x30
    ret
# The four activations of the token for the product of mtp_input.
mtp_in_b:
    PUSH x30
    mov ebx, #0
2:  mov rax, rbx
    lsl rax, rax, #14
    add rsi, rbp, rax
    add rsi, rsi, #249856
    add rsi, rsi, #3824
    add rdi, rbx, r12, lsl #2
    bl mv_act
    add ebx, ebx, #1
    cmp ebx, #4
    b.lo 2b
    POP x30
    ret
# The hidden state of the token to its place in mtp_h (mtp_fill).
mtp_keep:
    mov rsi, rbp
    add rdi, r12, #1
    lsl rdi, rdi, #15
    adrp t0, mtp_h
    ldr rax, [t0, :lo12:mtp_h]
    add rdi, rdi, rax
    mov ecx, #HCD
    REP_MOVSD
    ret

# Input of the MTP block for every token of the batch: R[:, s] = eh_proj [enorm(e); hnorm(h)_s].
# Token t uses mtp_h[t].  Clobbers all caller-saved registers.
mtp_input:
    PUSH x30
    PUSH rbx
    PUSH rbp
    PUSH r12
    PUSH r13
    // LT rdi, X_NEN  // the two norm weight vectors
    adrp t0, cur_lt
    ldr rdi, [t0, :lo12:cur_lt]
    ldr rdi, [rdi, #(X_NEN*8)]
    LA rdx, gam
    bl tensor_ptr
    adrp t0, mtp_ge
    str rax, [t0, :lo12:mtp_ge]
    // LT rdi, X_NHN
    adrp t0, cur_lt
    ldr rdi, [t0, :lo12:cur_lt]
    ldr rdi, [rdi, #(X_NHN*8)]
    LA rdx, ple_gk
    bl tensor_ptr
    adrp t0, mtp_gh
    str rax, [t0, :lo12:mtp_gh]
    LA rdi, mtp_in_a
    bl tok_par
    // PROF_ON P_MATVEC
    mrs t0, cntvct_el0
    mov eax, t0w
    lsr rdx, t0, #32
    lsl rdx, rdx, #32
    orr rax, rax, rdx
    adrp t1, prof+8*P_MATVEC
    ldr t0, [t1, :lo12:prof+8*P_MATVEC]
    sub t0, t0, rax
    adrp t2, prof+8*P_MATVEC
    str t0, [t2, :lo12:prof+8*P_MATVEC]
    // LT rdi, X_NEH
    adrp t0, cur_lt
    ldr rdi, [t0, :lo12:cur_lt]
    ldr rdi, [rdi, #(X_NEH*8)]
    bl mv_begin
    LA rdi, mtp_in_b
    bl tok_par
    // LT rdi, X_NEH
    adrp t0, cur_lt
    ldr rdi, [t0, :lo12:cur_lt]
    ldr rdi, [rdi, #(X_NEH*8)]
    mov esi, #0
    ldr rdx, [rdi, #(T_DIMS+8)]
    bl mv_seg
    // TLOOP
    mov r12d, #0
    adrp t0, ws_base
    ldr rbp, [t0, :lo12:ws_base]
77: mov ebx, #0
3:  mov rax, rbx
    lsl rax, rax, #13
    add rsi, rbp, rax
    add rdi, rbx, r12, lsl #2
    bl mv_pair
    add ebx, ebx, #1
    cmp ebx, #4
    b.lo 3b
    // TNEXT
    add rbp, rbp, #1712128
    add r12, r12, #1
    adrp t1, bt
    ldr t0, [t1, :lo12:bt]
    cmp r12, t0
    b.lo 77b
    bl mv_run
    // PROF_OFF P_MATVEC
    mrs t0, cntvct_el0
    mov eax, t0w
    lsr rdx, t0, #32
    lsl rdx, rdx, #32
    orr rax, rax, rdx
    adrp t1, prof+8*P_MATVEC
    ldr t0, [t1, :lo12:prof+8*P_MATVEC]
    add t0, t0, rax
    adrp t2, prof+8*P_MATVEC
    str t0, [t2, :lo12:prof+8*P_MATVEC]
    POP r13
    POP r12
    POP rbp
    POP rbx
    POP x30
    ret

# After fwd_batch and before fwd_commit: keep the hidden states of the batch and write the
# entries of its tokens into the attention cache of the MTP block.  The logits of the
# batch stay valid; the other workspace vectors are overwritten.
# Clobbers all caller-saved registers.
mtp_fill:
    PUSH x30
    PUSH rbx
    PUSH rbp
    PUSH r12
    PUSH r13
    bl lay_solo
    // PROF_ON P_PLE
    mrs t0, cntvct_el0
    mov eax, t0w
    lsr rdx, t0, #32
    lsl rdx, rdx, #32
    orr rax, rax, rdx
    adrp t1, prof+8*P_PLE
    ldr t0, [t1, :lo12:prof+8*P_PLE]
    sub t0, t0, rax
    adrp t2, prof+8*P_PLE
    str t0, [t2, :lo12:prof+8*P_PLE]
    LA rdi, mtp_keep
    bl tok_par
    mov r13d, #40
    bl set_block
    bl mtp_input
    // LT rdi, X_HAN
    adrp t0, cur_lt
    ldr rdi, [t0, :lo12:cur_lt]
    ldr rdi, [rdi]
    // LT rsi, X_HAD
    adrp t0, cur_lt
    ldr rsi, [t0, :lo12:cur_lt]
    ldr rsi, [rsi, #(X_HAD*8)]
    // LT rdx, X_HAU
    adrp t0, cur_lt
    ldr rdx, [t0, :lo12:cur_lt]
    ldr rdx, [rdx, #(X_HAU*8)]
    bl hc_mix
    mov t0, #1                      // the caches of the block are what this is for: its
    LA t1, at_fill
    str t0, [t1]
    bl full_attn                    // attention itself is computed when a draft is made
    LA t0, at_fill
    str xzr, [t0]
    // PROF_OFF P_PLE
    mrs t0, cntvct_el0
    mov eax, t0w
    lsr rdx, t0, #32
    lsl rdx, rdx, #32
    orr rax, rax, rdx
    adrp t1, prof+8*P_PLE
    ldr t0, [t1, :lo12:prof+8*P_PLE]
    add t0, t0, rax
    adrp t2, prof+8*P_PLE
    str t0, [t2, :lo12:prof+8*P_PLE]
    POP r13
    POP r12
    POP rbp
    POP rbx
    POP x30
    ret

# The first rdi tokens of the last batch were committed: their last hidden state is the
# one the next token pairs with.  Clobbers rcx, rsi, rdi.
mtp_commit:
    lsl rdi, rdi, #15
    adrp t0, mtp_h
    ldr rsi, [t0, :lo12:mtp_h]
    add rsi, rsi, rdi
    adrp t0, mtp_h
    ldr rdi, [t0, :lo12:mtp_h]
    mov ecx, #HCD
    REP_MOVSD
    ret

# Draft step rsi (0, 1, ..): the most likely token after the token rdi.  Step 0: rdi is the
# token about to be placed at the next position (n_past), paired with the hidden state of
# the last committed position.  Step k > 0: rdi is the draft of step k - 1, at position
# n_past + k, paired with the MTP block's own output of that step.  Uses workspace 0 (its
# logits are overwritten).  Call mtp_draft_end after the last step.
# Returns eax = the draft, xmm0 = its probability among the tokens the draft head covers.
# Clobbers all caller-saved registers.
mtp_draft:
    PUSH x30
    PUSH rbx
    PUSH rbp
    PUSH r12
    PUSH r13
    PUSH r14
    mov r14, rsi
    adrp t0, mtp_tok
    str edi, [t0, :lo12:mtp_tok]
    cbz r14, 3f
    cmp r14, #1
    b.ne 4f
    adrp t0, mtp_h                  // keep the true hidden state while the chain runs
    ldr rsi, [t0, :lo12:mtp_h]
    adrp t0, mtp_hs
    ldr rdi, [t0, :lo12:mtp_hs]
    mov ecx, #HCD
    REP_MOVSD
4:  adrp t0, ws_base                // the block's output of the previous step
    ldr rsi, [t0, :lo12:ws_base]
    add rsi, rsi, #O_R
    adrp t0, mtp_h
    ldr rdi, [t0, :lo12:mtp_h]
    mov ecx, #HCD
    REP_MOVSD
    adrp t1, n_past
    ldr t0, [t1, :lo12:n_past]
    add t0, t0, r14
    adrp t2, n_past
    str t0, [t2, :lo12:n_past]
    adrp t0, mtp_tok
    ldr edi, [t0, :lo12:mtp_tok]
3:  adrp t0, mtp_tok
    str edi, [t0, :lo12:mtp_tok]
    LA rax, mtp_tok
    adrp t0, bt_tok
    str rax, [t0, :lo12:bt_tok]
    mov t0, #1
    adrp t1, bt
    str t0, [t1, :lo12:bt]
    bl lay_solo
    // PROF_ON P_PLE
    mrs t0, cntvct_el0
    mov eax, t0w
    lsr rdx, t0, #32
    lsl rdx, rdx, #32
    orr rax, rax, rdx
    adrp t1, prof+8*P_PLE
    ldr t0, [t1, :lo12:prof+8*P_PLE]
    sub t0, t0, rax
    adrp t2, prof+8*P_PLE
    str t0, [t2, :lo12:prof+8*P_PLE]
    mov r13d, #40
    bl set_block
    bl mtp_input
    // LT rdi, X_HAN
    adrp t0, cur_lt
    ldr rdi, [t0, :lo12:cur_lt]
    ldr rdi, [rdi]
    // LT rsi, X_HAD
    adrp t0, cur_lt
    ldr rsi, [t0, :lo12:cur_lt]
    ldr rsi, [rsi, #(X_HAD*8)]
    // LT rdx, X_HAU
    adrp t0, cur_lt
    ldr rdx, [t0, :lo12:cur_lt]
    ldr rdx, [rdx, #(X_HAU*8)]
    bl hc_mix
    bl full_attn
    bl hc_combine
    mov t0, #1
    adrp t1, cur_sub
    str t0, [t1, :lo12:cur_sub]
    // LT rdi, X_HFN
    adrp t0, cur_lt
    ldr rdi, [t0, :lo12:cur_lt]
    ldr rdi, [rdi, #(X_HFN*8)]
    // LT rsi, X_HFD
    adrp t0, cur_lt
    ldr rsi, [t0, :lo12:cur_lt]
    ldr rsi, [rsi, #(X_HFD*8)]
    // LT rdx, X_HFU
    adrp t0, cur_lt
    ldr rdx, [t0, :lo12:cur_lt]
    ldr rdx, [rdx, #(X_HFU*8)]
    bl hc_mix
    bl ffn
    bl hc_combine
    // LT rdi, X_NHCN
    adrp t0, cur_lt
    ldr rdi, [t0, :lo12:cur_lt]
    ldr rdi, [rdi, #(X_NHCN*8)]
    // LT rsi, X_NHCD
    adrp t0, cur_lt
    ldr rsi, [t0, :lo12:cur_lt]
    ldr rsi, [rsi, #(X_NHCD*8)]
    // LT rdx, X_NHCU
    adrp t0, cur_lt
    ldr rdx, [t0, :lo12:cur_lt]
    ldr rdx, [rdx, #(X_NHCU*8)]
    bl hc_mix
    // PROF_ON P_MATVEC  // draft head: mtp_rows tokens of the vocabulary only
    mrs t0, cntvct_el0
    mov eax, t0w
    lsr rdx, t0, #32
    lsl rdx, rdx, #32
    orr rax, rax, rdx
    adrp t1, prof+8*P_MATVEC
    ldr t0, [t1, :lo12:prof+8*P_MATVEC]
    sub t0, t0, rax
    adrp t2, prof+8*P_MATVEC
    str t0, [t2, :lo12:prof+8*P_MATVEC]
    bl s1_head                      // (first stage) the product, the best row and its probability
    b.hs .Ls1_done                  // carry set: no first stage, the whole head
    adrp t0, ws_base
    ldr rsi, [t0, :lo12:ws_base]
    add rsi, rsi, #98304
    add rsi, rsi, #1056
    mov edi, #0
    bl mv_act
    adrp t0, mtp_tens
    ldr rdi, [t0, :lo12:mtp_tens]
    mov esi, #0
    adrp t0, mtp_rows
    ldr rdx, [t0, :lo12:mtp_rows]
    bl mv_seg
    mov edi, #0
    adrp t0, ws_base
    ldr rsi, [t0, :lo12:ws_base]
    add rsi, rsi, #659456
    add rsi, rsi, #3112
    bl mv_pair
    bl mv_run
    // PROF_OFF P_MATVEC
    mrs t0, cntvct_el0
    mov eax, t0w
    lsr rdx, t0, #32
    lsl rdx, rdx, #32
    orr rax, rax, rdx
    adrp t1, prof+8*P_MATVEC
    ldr t0, [t1, :lo12:prof+8*P_MATVEC]
    add t0, t0, rax
    adrp t2, prof+8*P_MATVEC
    str t0, [t2, :lo12:prof+8*P_MATVEC]
    adrp t0, ws_base
    ldr rsi, [t0, :lo12:ws_base]
    add rsi, rsi, #659456
    add rsi, rsi, #3112
    adrp t0, mtp_rows
    ldr rcx, [t0, :lo12:mtp_rows]
    ldr s0, [rsi]
    mov edx, #0
    mov eax, #1
1:  ldr s1, [rsi, rax, lsl #2]
    fcmp s1, s0
    b.le 2f
    mov v0.16b, v1.16b
    mov edx, eax
2:  add rax, rax, #1
    cmp rax, rcx
    b.lo 1b
    adrp t0, mtp_ids                // row -> token id
    ldr rax, [t0, :lo12:mtp_ids]
    ldr ebx, [rax, rdx, lsl #2]
    dup v6.4s, v0.s[0]              // probability: 1 / sum exp(l - max)
    mov v22.16b, v6.16b
    movi v5.4s, #0
    movi v21.4s, #0
    mov eax, #0
5:  add t0, rsi, rax, lsl #2
    ldp q0, q16, [t0]
    fsub v0.4s, v0.4s, v6.4s
    fsub v16.4s, v16.4s, v22.4s
    bl vexp8
    fadd v5.4s, v5.4s, v0.4s
    fadd v21.4s, v21.4s, v16.4s
    add rax, rax, #8
    cmp rax, rcx
    b.lo 5b
    mov v0.16b, v21.16b
    fadd v5.4s, v5.4s, v0.4s
    faddp v5.4s, v5.4s, v5.4s
    faddp v5.4s, v5.4s, v5.4s
    adrp t0, f_one
    ldr s0, [t0, :lo12:f_one]
    fdiv s0, s0, s5
    adrp t0, mtp_p
    str s0, [t0, :lo12:mtp_p]
.Ls1_done:
    adrp t1, n_past
    ldr t0, [t1, :lo12:n_past]
    sub t0, t0, r14
    adrp t2, n_past
    str t0, [t2, :lo12:n_past]
    // PROF_OFF P_PLE
    mrs t0, cntvct_el0
    mov eax, t0w
    lsr rdx, t0, #32
    lsl rdx, rdx, #32
    orr rax, rax, rdx
    adrp t1, prof+8*P_PLE
    ldr t0, [t1, :lo12:prof+8*P_PLE]
    add t0, t0, rax
    adrp t2, prof+8*P_PLE
    str t0, [t2, :lo12:prof+8*P_PLE]
    mov rax, rbx
    adrp t0, mtp_p
    ldr s0, [t0, :lo12:mtp_p]
    POP r14
    POP r13
    POP r12
    POP rbp
    POP rbx
    POP x30
    ret

# After the last draft step of a round: put back the hidden state a chain replaced.
# rdi = number of steps that ran.  Clobbers rcx, rsi, rdi.
mtp_draft_end:
    cmp rdi, #2
    b.lo 1f
    adrp t0, mtp_hs
    ldr rsi, [t0, :lo12:mtp_hs]
    adrp t0, mtp_h
    ldr rdi, [t0, :lo12:mtp_h]
    mov ecx, #HCD
    REP_MOVSD
1:  ret

# Run a batch of tokens at positions n_past .. n_past + count - 1 through the trunk.
# Leaves logits (head_last 0: all, 1: last, or the last few when zzwith.s asks, 2: none) in the token's
# workspace (ws_base + t * WS_SIZE + O_logits) and
# the state after token t in state set t + 1; nothing is committed (see fwd_commit);
# a batch of more than 16 tokens keeps its last state, and the one zzpart.s asks for.
# rdi = token ids (u32), rsi = count (1 .. TMAX).  Clobbers all caller-saved registers.
fwd_batch:
    PUSH x30
    PUSH rbx
    PUSH rbp
    PUSH r12
    PUSH r13
    cbz rsi, .Lbatch
    cmp rsi, #TMAX
    b.hi .Lbatch
    adrp t0, bt_tok
    str rdi, [t0, :lo12:bt_tok]
    adrp t0, bt
    str rsi, [t0, :lo12:bt]
    adrp t0, ws0
    ldr rax, [t0, :lo12:ws0]
    adrp t0, ws_base
    str rax, [t0, :lo12:ws_base]
    bl pf_lay                       // call lay_solo: and the state behind a prompt (zzpart.s)
.Lfb_run:
    LA t0, djf_pend                 // (delta_fix: set by lin_attn for this pass)
    str xzr, [t0]
    adrp t0, mv_jobno               // the products are numbered from here (blas.s, mv_run)
    str xzr, [t0, :lo12:mv_jobno]
    // PROF_ON P_TOTAL
    mrs t0, cntvct_el0
    mov eax, t0w
    lsr rdx, t0, #32
    lsl rdx, rdx, #32
    orr rax, rax, rdx
    adrp t1, prof+8*P_TOTAL
    ldr t0, [t1, :lo12:prof+8*P_TOTAL]
    sub t0, t0, rax
    adrp t2, prof+8*P_TOTAL
    str t0, [t2, :lo12:prof+8*P_TOTAL]
    // SEC 6
    mov t0, #6
    LA t1, prof_sec
    str t0, [t1]
    mov t0, #-1
    adrp t1, cur_il
    str t0, [t1, :lo12:cur_il]
    adrp t0, cur_sub
    str xzr, [t0, :lo12:cur_sub]
    LA rdi, embed_tok               // per token, on the threads: the rows come from the file
    bl tok_par
    b 1f
1:  mov r13d, #0
1:  bl set_block
    cmp r13, #1
    b.ne 2f
    // PROF_ON P_PLE
    mrs t0, cntvct_el0
    mov eax, t0w
    lsr rdx, t0, #32
    lsl rdx, rdx, #32
    orr rax, rax, rdx
    adrp t1, prof+8*P_PLE
    ldr t0, [t1, :lo12:prof+8*P_PLE]
    sub t0, t0, rax
    adrp t2, prof+8*P_PLE
    str t0, [t2, :lo12:prof+8*P_PLE]
    // SEC P_PLE
    mov t0, #P_PLE
    LA t1, prof_sec
    str t0, [t1]
    bl ple_inject
    // PROF_OFF P_PLE
    mrs t0, cntvct_el0
    mov eax, t0w
    lsr rdx, t0, #32
    lsl rdx, rdx, #32
    orr rax, rax, rdx
    adrp t1, prof+8*P_PLE
    ldr t0, [t1, :lo12:prof+8*P_PLE]
    add t0, t0, rax
    adrp t2, prof+8*P_PLE
    str t0, [t2, :lo12:prof+8*P_PLE]
    // SEC 6
    mov t0, #6
    LA t1, prof_sec
    str t0, [t1]
2:
    // PROF_ON P_HC
    mrs t0, cntvct_el0
    mov eax, t0w
    lsr rdx, t0, #32
    lsl rdx, rdx, #32
    orr rax, rax, rdx
    adrp t1, prof+8*P_HC
    ldr t0, [t1, :lo12:prof+8*P_HC]
    sub t0, t0, rax
    adrp t2, prof+8*P_HC
    str t0, [t2, :lo12:prof+8*P_HC]
    // SEC P_HC
    LA t0, prof_sec
    str xzr, [t0]
    // LT rdi, X_HAN
    adrp t0, cur_lt
    ldr rdi, [t0, :lo12:cur_lt]
    ldr rdi, [rdi]
    // LT rsi, X_HAD
    adrp t0, cur_lt
    ldr rsi, [t0, :lo12:cur_lt]
    ldr rsi, [rsi, #(X_HAD*8)]
    // LT rdx, X_HAU
    adrp t0, cur_lt
    ldr rdx, [t0, :lo12:cur_lt]
    ldr rdx, [rdx, #(X_HAU*8)]
    bl hc_mix
    // PROF_OFF P_HC
    mrs t0, cntvct_el0
    mov eax, t0w
    lsr rdx, t0, #32
    lsl rdx, rdx, #32
    orr rax, rax, rdx
    adrp t1, prof+8*P_HC
    ldr t0, [t1, :lo12:prof+8*P_HC]
    add t0, t0, rax
    adrp t2, prof+8*P_HC
    str t0, [t2, :lo12:prof+8*P_HC]
    // SEC 6
    mov t0, #6
    LA t1, prof_sec
    str t0, [t1]
    mov eax, r13d
    and eax, eax, #3
    cmp eax, #3
    b.eq 3f
    // PROF_ON P_LIN
    mrs t0, cntvct_el0
    mov eax, t0w
    lsr rdx, t0, #32
    lsl rdx, rdx, #32
    orr rax, rax, rdx
    adrp t1, prof+8*P_LIN
    ldr t0, [t1, :lo12:prof+8*P_LIN]
    sub t0, t0, rax
    adrp t2, prof+8*P_LIN
    str t0, [t2, :lo12:prof+8*P_LIN]
    // SEC P_LIN
    mov t0, #P_LIN
    LA t1, prof_sec
    str t0, [t1]
    bl lin_attn
    // PROF_OFF P_LIN
    mrs t0, cntvct_el0
    mov eax, t0w
    lsr rdx, t0, #32
    lsl rdx, rdx, #32
    orr rax, rax, rdx
    adrp t1, prof+8*P_LIN
    ldr t0, [t1, :lo12:prof+8*P_LIN]
    add t0, t0, rax
    adrp t2, prof+8*P_LIN
    str t0, [t2, :lo12:prof+8*P_LIN]
    // SEC 6
    mov t0, #6
    LA t1, prof_sec
    str t0, [t1]
    b 4f
3:
    // PROF_ON P_ATT
    mrs t0, cntvct_el0
    mov eax, t0w
    lsr rdx, t0, #32
    lsl rdx, rdx, #32
    orr rax, rax, rdx
    adrp t1, prof+8*P_ATT
    ldr t0, [t1, :lo12:prof+8*P_ATT]
    sub t0, t0, rax
    adrp t2, prof+8*P_ATT
    str t0, [t2, :lo12:prof+8*P_ATT]
    // SEC P_ATT
    mov t0, #P_ATT
    LA t1, prof_sec
    str t0, [t1]
    bl full_attn
    // PROF_OFF P_ATT
    mrs t0, cntvct_el0
    mov eax, t0w
    lsr rdx, t0, #32
    lsl rdx, rdx, #32
    orr rax, rax, rdx
    adrp t1, prof+8*P_ATT
    ldr t0, [t1, :lo12:prof+8*P_ATT]
    add t0, t0, rax
    adrp t2, prof+8*P_ATT
    str t0, [t2, :lo12:prof+8*P_ATT]
    // SEC 6
    mov t0, #6
    LA t1, prof_sec
    str t0, [t1]
4:  bl hc_combine
    mov t0, #1
    adrp t1, cur_sub
    str t0, [t1, :lo12:cur_sub]
    // PROF_ON P_HC
    mrs t0, cntvct_el0
    mov eax, t0w
    lsr rdx, t0, #32
    lsl rdx, rdx, #32
    orr rax, rax, rdx
    adrp t1, prof+8*P_HC
    ldr t0, [t1, :lo12:prof+8*P_HC]
    sub t0, t0, rax
    adrp t2, prof+8*P_HC
    str t0, [t2, :lo12:prof+8*P_HC]
    // SEC P_HC
    LA t0, prof_sec
    str xzr, [t0]
    // LT rdi, X_HFN
    adrp t0, cur_lt
    ldr rdi, [t0, :lo12:cur_lt]
    ldr rdi, [rdi, #(X_HFN*8)]
    // LT rsi, X_HFD
    adrp t0, cur_lt
    ldr rsi, [t0, :lo12:cur_lt]
    ldr rsi, [rsi, #(X_HFD*8)]
    // LT rdx, X_HFU
    adrp t0, cur_lt
    ldr rdx, [t0, :lo12:cur_lt]
    ldr rdx, [rdx, #(X_HFU*8)]
    bl hc_mix
    // PROF_OFF P_HC
    mrs t0, cntvct_el0
    mov eax, t0w
    lsr rdx, t0, #32
    lsl rdx, rdx, #32
    orr rax, rax, rdx
    adrp t1, prof+8*P_HC
    ldr t0, [t1, :lo12:prof+8*P_HC]
    add t0, t0, rax
    adrp t2, prof+8*P_HC
    str t0, [t2, :lo12:prof+8*P_HC]
    // SEC 6
    mov t0, #6
    LA t1, prof_sec
    str t0, [t1]
    // PROF_ON P_FFN
    mrs t0, cntvct_el0
    mov eax, t0w
    lsr rdx, t0, #32
    lsl rdx, rdx, #32
    orr rax, rax, rdx
    adrp t1, prof+8*P_FFN
    ldr t0, [t1, :lo12:prof+8*P_FFN]
    sub t0, t0, rax
    adrp t2, prof+8*P_FFN
    str t0, [t2, :lo12:prof+8*P_FFN]
    // SEC P_FFN
    mov t0, #P_FFN
    LA t1, prof_sec
    str t0, [t1]
    bl ffn
    // PROF_OFF P_FFN
    mrs t0, cntvct_el0
    mov eax, t0w
    lsr rdx, t0, #32
    lsl rdx, rdx, #32
    orr rax, rax, rdx
    adrp t1, prof+8*P_FFN
    ldr t0, [t1, :lo12:prof+8*P_FFN]
    add t0, t0, rax
    adrp t2, prof+8*P_FFN
    str t0, [t2, :lo12:prof+8*P_FFN]
    // SEC 6
    mov t0, #6
    LA t1, prof_sec
    str t0, [t1]
    bl hc_combine
    add r13, r13, #1
    cmp r13, #N_LAYER
    b.lo 1b
    // PROF_ON P_HEAD
    mrs t0, cntvct_el0
    mov eax, t0w
    lsr rdx, t0, #32
    lsl rdx, rdx, #32
    orr rax, rax, rdx
    adrp t1, prof+8*P_HEAD
    ldr t0, [t1, :lo12:prof+8*P_HEAD]
    sub t0, t0, rax
    adrp t2, prof+8*P_HEAD
    str t0, [t2, :lo12:prof+8*P_HEAD]
    // SEC P_HEAD
    mov t0, #P_HEAD
    LA t1, prof_sec
    str t0, [t1]
    mov t0, #N_LAYER                // head
    adrp t1, cur_il
    str t0, [t1, :lo12:cur_il]
    adrp t0, cur_sub
    str xzr, [t0, :lo12:cur_sub]
    adrp t1, head_last
    ldr t0, [t1, :lo12:head_last]
    cbz t0, 5f
    adrp t1, head_last
    ldr t0, [t1, :lo12:head_last]
    cmp t0, #2
    b.eq 6f                         // MTP consumes hidden states, not the main logits
    adrp t0, bt                     // logits only for the last token: a batch of one
    ldr rax, [t0, :lo12:bt]
    adrp t0, bt_save
    str rax, [t0, :lo12:bt_save]
    sub rax, rax, #1
    bl pf_shift                     // imul rax, rax, WS_SIZE: or the last few tokens (zzwith.s)
    adrp t1, ws_base
    ldr t0, [t1, :lo12:ws_base]
    add t0, t0, rax
    adrp t2, ws_base
    str t0, [t2, :lo12:ws_base]
    adrp t0, ws_shift
    str rax, [t0, :lo12:ws_shift]
    bl pf_bt                        // mov qword ptr [rip+bt], 1: or as many as pf_shift left
5:  adrp t0, g_tab+16
    ldr rdi, [t0, :lo12:g_tab+16]
    adrp t0, g_tab+24
    ldr rsi, [t0, :lo12:g_tab+24]
    adrp t0, g_tab+32
    ldr rdx, [t0, :lo12:g_tab+32]
    bl hc_mix
    adrp t0, g_tab+8
    ldr rdi, [t0, :lo12:g_tab+8]
    movz esi, #0x8420
    movk esi, #0x1, lsl #16
    movz edx, #0x1c28
    movk edx, #0xa, lsl #16
    mov ecx, #0
    bl prod_dense
    // TLOOP
    mov r12d, #0
    adrp t0, ws_base
    ldr rbp, [t0, :lo12:ws_base]
77: LA rdi, d_logits
    add rsi, rbp, #659456
    add rsi, rsi, #3112
    adrp t0, n_vocab
    ldr rdx, [t0, :lo12:n_vocab]
    mov rcx, r12
    bl dump_vec
    // TNEXT
    add rbp, rbp, #1712128
    add r12, r12, #1
    adrp t1, bt
    ldr t0, [t1, :lo12:bt]
    cmp r12, t0
    b.lo 77b
    adrp t1, head_last
    ldr t0, [t1, :lo12:head_last]
    cbz t0, 6f
    adrp t0, ws_shift
    ldr rax, [t0, :lo12:ws_shift]
    adrp t1, ws_base
    ldr t0, [t1, :lo12:ws_base]
    sub t0, t0, rax
    adrp t2, ws_base
    str t0, [t2, :lo12:ws_base]
    adrp t0, bt_save
    ldr rax, [t0, :lo12:bt_save]
    adrp t0, bt
    str rax, [t0, :lo12:bt]
6:
    // PROF_OFF P_HEAD
    mrs t0, cntvct_el0
    mov eax, t0w
    lsr rdx, t0, #32
    lsl rdx, rdx, #32
    orr rax, rax, rdx
    adrp t1, prof+8*P_HEAD
    ldr t0, [t1, :lo12:prof+8*P_HEAD]
    add t0, t0, rax
    adrp t2, prof+8*P_HEAD
    str t0, [t2, :lo12:prof+8*P_HEAD]
    // SEC 6
    mov t0, #6
    LA t1, prof_sec
    str t0, [t1]
    // PROF_OFF P_TOTAL
    mrs t0, cntvct_el0
    mov eax, t0w
    lsr rdx, t0, #32
    lsl rdx, rdx, #32
    orr rax, rax, rdx
    adrp t1, prof+8*P_TOTAL
    ldr t0, [t1, :lo12:prof+8*P_TOTAL]
    add t0, t0, rax
    adrp t2, prof+8*P_TOTAL
    str t0, [t2, :lo12:prof+8*P_TOTAL]
    adrp t1, fb_two
    ldr t0, [t1, :lo12:fb_two]
    cbz t0, 61f
    adrp t0, fb_two                 // two sequences: each gets its part of the batch
    str xzr, [t0, :lo12:fb_two]
    adrp t0, fb_na
    ldr rax, [t0, :lo12:fb_na]
    adrp t0, bt
    str rax, [t0, :lo12:bt]
    adrp t0, fb_nb
    ldr rcx, [t0, :lo12:fb_nb]
    adrp t0, mcx1+(bt-mcx)
    str rcx, [t0, :lo12:mcx1+(bt-mcx)]
    LA rdx, bt_ids
    add rdx, rdx, rax, lsl #2
    adrp t0, mcx1+(bt_tok-mcx)
    str rdx, [t0, :lo12:mcx1+(bt_tok-mcx)]
    movz t0, #0x2000
    movk t0, #0x1a, lsl #16
    mul rax, rax, t0
    adrp t1, ws0
    ldr t0, [t1, :lo12:ws0]
    add rax, rax, t0
    adrp t0, mcx1+(ws_base-mcx)
    str rax, [t0, :lo12:mcx1+(ws_base-mcx)]
61: POP r13
    POP r12
    POP rbp
    POP rbx
    POP x30
    ret

# A pass for two sequences: rsi tokens (ids at rdi) of the sequence in mcx and rcx tokens
# (ids at rdx) of the one in mcx1, each 1 .. N_SETS - 1.  Every token is computed as
# fwd_batch computes it for its sequence alone.  Afterwards each sequence has its part:
# the logits of its tokens from its ws_base on, its states in its sets; commit each with
# fwd_commit while it is the sequence in mcx (model_swap).
# Clobbers all caller-saved registers.
fwd_batch2:
    PUSH x30
    PUSH rbx
    PUSH rbp
    PUSH r12
    PUSH r13
    cbz rsi, .Lbatch
    cbz rcx, .Lbatch
    cmp rsi, #(N_SETS-1)
    b.hi .Lbatch
    cmp rcx, #(N_SETS-1)
    b.hi .Lbatch
    adrp t0, fb_na
    str rsi, [t0, :lo12:fb_na]
    adrp t0, fb_nb
    str rcx, [t0, :lo12:fb_nb]
    LA r8, bt_ids
    mov eax, #0
1:  ldr r9d, [rdi, rax, lsl #2]
    str r9d, [r8, rax, lsl #2]
    add rax, rax, #1
    cmp rax, rsi
    b.lo 1b
    add r8, r8, rsi, lsl #2
    mov eax, #0
2:  ldr r9d, [rdx, rax, lsl #2]
    str r9d, [r8, rax, lsl #2]
    add rax, rax, #1
    cmp rax, rcx
    b.lo 2b
    LA rax, bt_ids
    adrp t0, bt_tok
    str rax, [t0, :lo12:bt_tok]
    add rax, rsi, rcx
    adrp t0, bt
    str rax, [t0, :lo12:bt]
    adrp t0, ws0
    ldr rax, [t0, :lo12:ws0]
    adrp t0, ws_base
    str rax, [t0, :lo12:ws_base]
    adrp t0, bt_big
    str xzr, [t0, :lo12:bt_big]
    LA r9, mcx
    mov r8d, #0
    adrp t0, fb_na
    ldr rdx, [t0, :lo12:fb_na]
    bl lay_seg
    LA r9, mcx1
    adrp t0, fb_na
    ldr r8, [t0, :lo12:fb_na]
    adrp t0, fb_nb
    ldr rdx, [t0, :lo12:fb_nb]
    bl lay_seg
    mov t0, #1
    adrp t1, fb_two
    str t0, [t1, :lo12:fb_two]
    b .Lfb_run

# The layout of a batch.  lay_seg: the rdx tokens from index r8 of the batch on are the
# next tokens of the sequence r9 (mcx or mcx1): token j of them reads set j and writes
# set j + 1 of the sequence (two sets in turn when there are more than N_SETS - 1; then
# the whole batch is committed, or the part of it that pf_lay of zzpart.s keeps the state
# of).  lay_solo: the batch is bt tokens of the sequence in mcx.
# Clobber rax, rcx, rdx, r8, r9, r10, r11.
lay_solo:
    LA r9, mcx
    mov r8d, #0
    adrp t0, bt
    ldr rdx, [t0, :lo12:bt]
    mov eax, #0
    cmp rdx, #(N_SETS-1)
    cset t0w, hi
    bfi rax, t0, #0, #8
    adrp t0, bt_big
    str rax, [t0, :lo12:bt_big]
lay_seg:
    mov ecx, #0
1:  cmp rcx, rdx
    b.hs 9f
    mov rax, rcx
    add r11, rcx, #1
    cmp rdx, #(N_SETS-1)
    b.ls 2f
    and eax, eax, #1
    and r11d, r11d, #1
2:  ldr rax, [r9, rax, lsl #3]
    ldr r11, [r9, r11, lsl #3]
    LA r10, tk_rd
    add r10, r10, r8, lsl #3
    str rax, [r10, rcx, lsl #3]
    LA r10, tk_wr
    add r10, r10, r8, lsl #3
    str r11, [r10, rcx, lsl #3]
    ldr rax, [r9, #1448]
    add rax, rax, rcx
    LA r10, tk_pos
    add r10, r10, r8, lsl #3
    str rax, [r10, rcx, lsl #3]
    LA r10, tk_s0
    add r10, r10, r8, lsl #3
    str r8, [r10, rcx, lsl #3]
    add rax, r8, rdx
    LA r10, tk_e
    add r10, r10, r8, lsl #3
    str rax, [r10, rcx, lsl #3]
    LA r10, tk_cx
    add r10, r10, r8, lsl #3
    str r9, [r10, rcx, lsl #3]
    add rcx, rcx, #1
    b 1b
9:  ret

# The sequence in mcx1 becomes the one the routines work on, and the other way round.
# Clobbers rax, rsi, rdi.
model_swap:
    LA rsi, mcx
    LA rdi, mcx1
    LA rax, mcx_end
1:  ldp q0, q16, [rsi]
    ldp q1, q17, [rdi]
    stp q0, q16, [rdi]
    stp q1, q17, [rsi]
    add rsi, rsi, #32
    add rdi, rdi, #32
    cmp rsi, rax
    b.lo 1b
    ret
.Ltok:
    LA rsi, e_tok
    POP x30
    b die
.Lbatch:
    LA rsi, e_batch
    POP x30
    b die

# Copy the committed state that cannot be rebuilt from the caches (conv windows, delta-net
# states, PLE history, pending raw indexer keys, the two last token ids) to rdi
# (state_size bytes).  The K / V caches and pooled keys are indexed by position and stay.
# Clobbers all caller-saved registers (set_copy works on all threads).
state_save:
    PUSH x30
    adrp t0, sets
    ldr rsi, [t0, :lo12:sets]
    bl set_copy                     // (zpark.s) SET_SIZE bytes, in the place of mov ecx, SET_SIZE/8
    mov ecx, #0                     // and rep movsq
    mov edx, #3
1:  LA rax, st_r
    ldr rsi, [rax, rdx, lsl #3]
    mov ecx, #(32*128*4/8)
    REP_MOVSQ
    add edx, edx, #4
    cmp edx, #N_LAYER
    b.lo 1b
    LA rax, st_r
    ldr rsi, [rax, #(40*8)]
    mov ecx, #(32*128*4/8)
    REP_MOVSQ
    adrp t0, mtp_h
    ldr rsi, [t0, :lo12:mtp_h]
    mov ecx, #(HCD*4/8)
    REP_MOVSQ
    adrp t0, prev1
    ldr rax, [t0, :lo12:prev1]
    str rax, [rdi]
    adrp t0, prev2
    ldr rax, [t0, :lo12:prev2]
    str rax, [rdi, #8]
    POP x30
    ret

# The reverse of state_save: rsi = saved state.  The caller sets the position (n_past).
# Clobbers all caller-saved registers.
state_restore:
    PUSH x30
    adrp t0, sets
    ldr rdi, [t0, :lo12:sets]
    bl set_copy                     // as in state_save
    mov ecx, #0
    mov edx, #3
1:  LA rax, st_r
    ldr rdi, [rax, rdx, lsl #3]
    mov ecx, #(32*128*4/8)
    REP_MOVSQ
    add edx, edx, #4
    cmp edx, #N_LAYER
    b.lo 1b
    LA rax, st_r
    ldr rdi, [rax, #(40*8)]
    mov ecx, #(32*128*4/8)
    REP_MOVSQ
    adrp t0, mtp_h
    ldr rdi, [t0, :lo12:mtp_h]
    mov ecx, #(HCD*4/8)
    REP_MOVSQ
    ldr rax, [rsi]
    adrp t0, prev1
    str rax, [t0, :lo12:prev1]
    ldr rax, [rsi, #8]
    adrp t0, prev2
    str rax, [t0, :lo12:prev2]
    POP x30
    ret

# The caches indexed by position (K and V of the ten full-attention blocks and of the MTP
# block, and their pooled indexer keys) of the first rdx positions: ctx_save copies them
# to rdi, ctx_load back from rsi; there they lie packed, block after block.  With
# state_save / state_restore this is all a sequence of rdx tokens has in the model.
# ctx_size: bytes of the copy for MAX_CTX positions.
# Clobber rax, rcx, rdx, rsi, rdi, r8, r9, r10.
.equ CTX_BLK, 2*MAX_CTX*1024 + (MAX_CTX/4)*512
.section .rodata
ctx_size:
    .quad 11*CTX_BLK
.text
ctx_save:
    PUSH x30
    mov r10d, #0
    mov r9, rdi
    b 1f
ctx_load:
    PUSH x30
    mov r10d, #1
    mov r9, rsi
1:  mov r8d, #3
2:  LA rax, st_a
    ldr rax, [rax, r8, lsl #3]
    mov rcx, rdx
    lsl rcx, rcx, #10
    bl 9f
    LA rax, st_b
    ldr rax, [rax, r8, lsl #3]
    mov rcx, rdx
    lsl rcx, rcx, #10
    bl 9f
    LA rax, st_p
    ldr rax, [rax, r8, lsl #3]
    add rcx, rdx, #3
    lsr rcx, rcx, #2
    lsl rcx, rcx, #9
    bl 9f
    cmp r8d, #40
    b.eq 3f
    add r8d, r8d, #4
    cmp r8d, #N_LAYER
    b.lo 2b
    mov r8d, #40
    b 2b
3:  POP x30
    ret
9:  PUSH x30
                                    // rcx bytes between the cache at rax and the copy at r9
    cbnz r10d, 8f
    mov rsi, rax
    mov rdi, r9
    b 7f
8:  mov rsi, r9
    mov rdi, rax
7:  add r9, r9, rcx
    PUSH r8
    PUSH r9
    PUSH r10
    PUSH rdx
    bl par_copy
    POP rdx
    POP r10
    POP r9
    POP r8
    POP x30
    ret

# rcx bytes from rsi to rdi (not overlapping), on all threads in pieces of 128 KiB when
# there are 1 MiB or more: the caches and checkpoints of a conversation that is left or
# comes back are 2 to 5 GB, a second and a half for one thread (D58).
# Clobbers all caller-saved registers.
par_copy:
    cmp rcx, #1048576
    b.hs 1f
    REP_MOVSB
    ret
1:  LA t0, pc_dst
    str rdi, [t0]
    LA t0, pc_src
    str rsi, [t0]
    LA t0, pc_len
    str rcx, [t0]
    add rax, rcx, #126976
    add rax, rax, #4095
    lsr rax, rax, #17               // pieces
    mov rsi, rax
    lsr rsi, rsi, #1
    LA t0, pc_half
    str rsi, [t0]
    mov rdx, rax
    sub rdx, rdx, rsi
    LA rdi, pc_job
    mov ecx, #1
    b pool_rows
# rdi = node (pieces pc_half node ..), rsi = first, rdx = end.
pc_job:
    LA t1, pc_half
    ldr t0, [t1]
    mul rdi, rdi, t0
    add rsi, rsi, rdi
    add rdx, rdx, rdi
    mov r8, rsi
    mov r9, rdx
1:  mov rax, r8
    lsl rax, rax, #17
    LA t0, pc_len
    ldr rcx, [t0]
    sub rcx, rcx, rax
    mov r10d, #(1 << 17)
    cmp rcx, r10
    csel rcx, r10, rcx, hi
    LA t0, pc_src
    ldr rsi, [t0]
    add rsi, rsi, rax
    LA t0, pc_dst
    ldr rdi, [t0]
    add rdi, rdi, rax
    REP_MOVSB
    add r8, r8, #1
    cmp r8, r9
    b.lo 1b
    ret

# For tests: a checksum of the pooled indexer keys of all complete pools of the sequence,
# in the ten attention blocks and the MTP block -> rax.  Clobbers rcx, rdx, rsi, r8, r9.
state_hash:
    mov eax, #0
    mov r8d, #3
1:  LA rcx, st_p
    ldr rsi, [rcx, r8, lsl #3]
    adrp t0, n_past
    ldr rcx, [t0, :lo12:n_past]
    lsr rcx, rcx, #2
    lsl rcx, rcx, #7                // 128 values per pool
    cmp rcx, #0
    b.eq 3f
2:  ldr edx, [rsi]
    ror rax, rax, #59
    eor rax, rax, rdx
    add rsi, rsi, #4
    subs rcx, rcx, #1
    b.ne 2b
3:  cmp r8d, #40
    b.eq 4f
    add r8d, r8d, #4
    cmp r8d, #N_LAYER
    b.lo 1b
    mov r8d, #40
    b 1b
4:  ret

# Back to an empty sequence: position 0, zero state.  Clobbers rax, rcx, rdi.
model_reset:
    adrp t0, sets
    ldr rdi, [t0, :lo12:sets]
    mov eax, #0
    movz ecx, #0x3000
    movk ecx, #0x7e, lsl #16
    REP_STOSQ
    adrp t0, mtp_h
    ldr rdi, [t0, :lo12:mtp_h]
    mov ecx, #(HCD*4/8)
    REP_STOSQ
    adrp t0, n_past
    str xzr, [t0, :lo12:n_past]
    mov t0, #-1
    adrp t1, prev1
    str t0, [t1, :lo12:prev1]
    mov t0, #-1
    adrp t1, prev2
    str t0, [t1, :lo12:prev2]
    ret

# Accept the first rdi tokens of the last batch (1 .. its count; all of them when the batch
# had more than 16 tokens): their state becomes the committed state, the position advances.
# Clobbers rax, rcx, rdx, r8, and the vector registers when delta_fix runs.
fwd_commit:
    PUSH x30
    LA t1, djf_pend
    ldr t0, [t1]
    cbnz t0, .Ldjf
.Lfc:
    mov rax, rdi                    // the set that holds the accepted state (see lay_seg)
    adrp t1, bt
    ldr t0, [t1, :lo12:bt]
    cmp t0, #(N_SETS-1)
    b.ls 1f
    adrp t1, bt
    ldr t0, [t1, :lo12:bt]
    cmp rdi, t0
    b.ne .Lcommit
    and eax, eax, #1
1:  LA rcx, sets
    ldr rdx, [rcx, rax, lsl #3]
    ldr r8, [rcx]
    str rdx, [rcx]
    str r8, [rcx, rax, lsl #3]
    adrp t0, bt_tok
    ldr rax, [t0, :lo12:bt_tok]
    add t0, rax, rdi, lsl #2
    ldr edx, [t0, #-4]
    adrp t0, prev1
    ldr rcx, [t0, :lo12:prev1]
    cmp rdi, #2
    b.lo 4f
    add t0, rax, rdi, lsl #2
    ldr ecx, [t0, #-8]
4:  adrp t0, prev2
    str rcx, [t0, :lo12:prev2]
    adrp t0, prev1
    str rdx, [t0, :lo12:prev1]
    adrp t1, n_past
    ldr t0, [t1, :lo12:n_past]
    add t0, t0, rdi
    adrp t2, n_past
    str t0, [t2, :lo12:n_past]
    POP x30
    ret
.Lcommit:
    LA rsi, e_commit
    POP x30
    b die

# Deferred commit of the delta-rule state.  A batch of one sequence with up to 16 tokens (a
# token and its drafts) writes only the last version of every row of the delta-net state,
# not one per token: most of them would never be read.  It keeps the inputs of each
# token's update (djf_save); when fewer tokens are accepted, fwd_commit computes the
# accepted version from the first token's set with the same instructions in the same
# order as delta_job_b, so it is the version delta_job_b would have written, bit for bit.
.Ldjf:
    LA t0, djf_pend
    str xzr, [t0]
    cbz rdi, .Lfc
    LA t1, djf_bt
    ldr t0, [t1]
    cmp rdi, t0
    b.hs .Lfc                       // all accepted: the last version is the one
    PUSH rdi
    PUSH rsi
    PUSH r9
    PUSH r10
    PUSH r11
    // PROF_ON P_TOTAL
    mrs t0, cntvct_el0
    mov eax, t0w
    lsr rdx, t0, #32
    lsl rdx, rdx, #32
    orr rax, rax, rdx
    adrp t1, prof+8*P_TOTAL
    ldr t0, [t1, :lo12:prof+8*P_TOTAL]
    sub t0, t0, rax
    adrp t2, prof+8*P_TOTAL
    str t0, [t2, :lo12:prof+8*P_TOTAL]
    LA t0, djf_m
    str rdi, [t0]
    LA rcx, sets
    ldr rax, [rcx]
    LA t0, djf_src
    str rax, [t0]
    ldr rax, [rcx, rdi, lsl #3]
    LA t0, djf_dst
    str rax, [t0]
    LA rdi, delta_fix
    mov esi, #(16*DJB_S)
    mov edx, #(16*DJB_S)
    mov ecx, #1
    bl pool_rows
    // PROF_OFF P_TOTAL
    mrs t0, cntvct_el0
    mov eax, t0w
    lsr rdx, t0, #32
    lsl rdx, rdx, #32
    orr rax, rax, rdx
    adrp t1, prof+8*P_TOTAL
    ldr t0, [t1, :lo12:prof+8*P_TOTAL]
    add t0, t0, rax
    adrp t2, prof+8*P_TOTAL
    str t0, [t2, :lo12:prof+8*P_TOTAL]
    POP r11
    POP r10
    POP r9
    POP rsi
    POP rdi
    b .Lfc

.equ DJF_TOK, 32768                 // djf_buf: per linear block and token: v (32 heads),
.equ DJF_K, 16384                   // k (16 heads), decay and beta (32 each)
.equ DJF_DEC, 24576
.equ DJF_BETA, 24576+128
.equ DJF_BLK, 16*DJF_TOK

# The inputs of token rcx's update for head r12 in the current linear block, from the
# workspace rdi.  Clobbers rax, rcx, rdx, rsi, ymm0.
djf_save:
    PUSH x30
    lsl rcx, rcx, #15
    adrp t0, cur_lidx
    ldr rax, [t0, :lo12:cur_lidx]
    lsl rax, rax, #19
    add rcx, rcx, rax
    LA rax, djf_buf
    add rax, rax, rcx               // the token's part of the buffer
    add t0, rdi, r12, lsl #2
    add t1, t0, #163840
    ldr s0, [t1, #1584]
    add t0, rax, r12, lsl #2
    add t1, t0, #24576
    str s0, [t1]
    add t0, rdi, r12, lsl #2
    add t1, t0, #163840
    ldr s0, [t1, #1328]
    add t0, rax, r12, lsl #2
    add t1, t0, #24576
    str s0, [t1, #128]
    mov rcx, r12
    lsl rcx, rcx, #9
    add rsi, rdi, rcx               // v of the head
    add rsi, rsi, #180224
    add rsi, rsi, #1712
    add rdx, rax, rcx
    PUSH rcx
    bl djb_cp
    POP rcx
    cmp r12, #16
    b.hs 1f
    add rsi, rdi, rcx               // k: of the heads of node 0, which cover all 16
    add rsi, rsi, #172032
    add rsi, rsi, #1712
    add rdx, rax, rcx
    add rdx, rdx, #16384
    bl djb_cp
1:  POP x30
    ret

# Row job: the version of the delta-net state after the first djf_m tokens of the last
# batch, from the state of its first token (djf_src) into djf_dst, for every linear block.
# Parts as in delta_job_b: rdi = node, rsi = first part, rdx = end part.
.equ DJF_ROW, 0
.equ DJF_SP, 512
.equ DJF_U, 520
.equ DJF_FRAME, 576
delta_fix:
    PUSH rbx
    PUSH rbp
    PUSH r12
    PUSH r13
    PUSH r14
    PUSH r15
    mov rax, sp
    sub sp, sp, #640
    mov t0, sp
    and sp, t0, #-64
    str rax, [sp, #DJF_SP]
    lsl rdi, rdi, #(4+DJB_SL)
    add rsi, rsi, rdi
    str rsi, [sp, #DJF_U]
    add rbp, rdx, rdi
10: ldr rax, [sp, #DJF_U]           // a part: head r12, rows rbx .. + 128 / DJB_S
    mov r12, rax
    lsr r12, r12, #DJB_SL
    and eax, eax, #(DJB_S-1)
    lsl eax, eax, #(7-DJB_SL)
    mov rbx, rax
    mov r14d, #0                    // linear block
11: mov rax, r14
    movz t0, #0x8000
    movk t0, #0x21, lsl #16
    mul rax, rax, t0
    add rax, rax, #98304
    mov rdx, r12
    lsl rdx, rdx, #16
    add rax, rax, rdx
    mov rdx, rbx
    lsl rdx, rdx, #9
    add rax, rax, rdx
    LA t0, djf_src
    ldr r13, [t0]
    add r13, r13, rax
    LA t0, djf_dst
    ldr r9, [t0]
    add r9, r9, rax
    mov r8, r14
    lsl r8, r8, #19
    LA rax, djf_buf
    add r8, r8, rax                 // the block's inputs
    mov r10, rbx                    // rows of the part
20: mov rsi, r13                    // the row in the first token's set, in the accepted one's
    mov rdi, r9
    mov r11d, #0                    // token
21: mov rax, r11
    lsl rax, rax, #15
    add rax, rax, r8                // its inputs
    mov rcx, r12
    and ecx, ecx, #15
    lsl ecx, ecx, #9
    add r15, rax, rcx
    add r15, r15, #16384
    add t0, rax, r12, lsl #2
    add t1, t0, #24576
    ld1r {v7.4s}, [t1]
    mov v23.16b, v7.16b
    movi v0.4s, #0
    movi v16.4s, #0
    movi v1.4s, #0
    movi v17.4s, #0
    mov ecx, #0
22: add t0, r13, rcx
    ldp q2, q18, [t0]
    add t0, r15, rcx
    ldp q31, q30, [t0]
    fmul v2.4s, v2.4s, v31.4s
    fmul v18.4s, v18.4s, v30.4s
    fadd v0.4s, v0.4s, v2.4s
    fadd v16.4s, v16.4s, v18.4s
    add t0, r13, rcx
    ldp q3, q19, [t0, #32]
    add t0, r15, rcx
    ldp q31, q30, [t0, #32]
    fmul v3.4s, v3.4s, v31.4s
    fmul v19.4s, v19.4s, v30.4s
    fadd v1.4s, v1.4s, v3.4s
    fadd v17.4s, v17.4s, v19.4s
    add ecx, ecx, #64
    cmp ecx, #512
    b.lo 22b
    fadd v0.4s, v0.4s, v1.4s
    fadd v16.4s, v16.4s, v17.4s
    mov v1.16b, v16.16b
    fadd v0.4s, v0.4s, v1.4s
    faddp v0.4s, v0.4s, v0.4s
    faddp v0.4s, v0.4s, v0.4s
    fmul s0, s0, s7                 // decay * dot(M_j, k)
    mov rcx, r12
    lsl rcx, rcx, #9
    add rcx, rcx, rax
    ldr s1, [rcx, r10, lsl #2]      // v of the head, row r10
    fsub s1, s1, s0
    add t0, rax, r12, lsl #2
    add t1, t0, #24576
    ldr s31, [t1, #128]
    fmul s1, s1, s31
    dup v1.4s, v1.s[0]
    mov v22.16b, v1.16b             // delta
    mov v6.16b, v1.16b
    add rax, r11, #1
    LA t1, djf_m
    ldr t0, [t1]
    cmp rax, t0
    b.eq 25f
    mov ecx, #0                     // a version that is not kept: to the stack
23: add t0, r13, rcx
    ldp q31, q30, [t0]
    fmul v2.4s, v7.4s, v31.4s
    fmul v18.4s, v23.4s, v30.4s
    add t0, r15, rcx
    ldp q31, q30, [t0]
    fmul v3.4s, v6.4s, v31.4s
    fmul v19.4s, v22.4s, v30.4s
    fadd v2.4s, v2.4s, v3.4s
    fadd v18.4s, v18.4s, v19.4s
    add t0, sp, rcx
    stp q2, q18, [t0]
    add t0, r13, rcx
    ldp q31, q30, [t0, #32]
    fmul v4.4s, v7.4s, v31.4s
    fmul v20.4s, v23.4s, v30.4s
    add t0, r15, rcx
    ldp q31, q30, [t0, #32]
    fmul v5.4s, v6.4s, v31.4s
    fmul v21.4s, v22.4s, v30.4s
    fadd v4.4s, v4.4s, v5.4s
    fadd v20.4s, v20.4s, v21.4s
    add t0, sp, rcx
    stp q4, q20, [t0, #32]
    add ecx, ecx, #64
    cmp ecx, #512
    b.lo 23b
    mov r13, sp
    add r11, r11, #1
    b 21b
25: mov ecx, #0                     // the accepted version: past the caches
    tst r9, #31
    b.ne 27f
26: add t0, r13, rcx
    ldp q31, q30, [t0]
    fmul v2.4s, v7.4s, v31.4s
    fmul v18.4s, v23.4s, v30.4s
    add t0, r15, rcx
    ldp q31, q30, [t0]
    fmul v3.4s, v6.4s, v31.4s
    fmul v19.4s, v22.4s, v30.4s
    fadd v2.4s, v2.4s, v3.4s
    fadd v18.4s, v18.4s, v19.4s
    add t0, r9, rcx
    stp q2, q18, [t0]
    add t0, r13, rcx
    ldp q31, q30, [t0, #32]
    fmul v4.4s, v7.4s, v31.4s
    fmul v20.4s, v23.4s, v30.4s
    add t0, r15, rcx
    ldp q31, q30, [t0, #32]
    fmul v5.4s, v6.4s, v31.4s
    fmul v21.4s, v22.4s, v30.4s
    fadd v4.4s, v4.4s, v5.4s
    fadd v20.4s, v20.4s, v21.4s
    add t0, r9, rcx
    stp q4, q20, [t0, #32]
    add ecx, ecx, #64
    cmp ecx, #512
    b.lo 26b
    b 28f
27: add t0, r13, rcx
    ldp q31, q30, [t0]
    fmul v2.4s, v7.4s, v31.4s
    fmul v18.4s, v23.4s, v30.4s
    add t0, r15, rcx
    ldp q31, q30, [t0]
    fmul v3.4s, v6.4s, v31.4s
    fmul v19.4s, v22.4s, v30.4s
    fadd v2.4s, v2.4s, v3.4s
    fadd v18.4s, v18.4s, v19.4s
    add t0, r9, rcx
    stp q2, q18, [t0]
    add t0, r13, rcx
    ldp q31, q30, [t0, #32]
    fmul v4.4s, v7.4s, v31.4s
    fmul v20.4s, v23.4s, v30.4s
    add t0, r15, rcx
    ldp q31, q30, [t0, #32]
    fmul v5.4s, v6.4s, v31.4s
    fmul v21.4s, v22.4s, v30.4s
    fadd v4.4s, v4.4s, v5.4s
    fadd v20.4s, v20.4s, v21.4s
    add t0, r9, rcx
    stp q4, q20, [t0, #32]
    add ecx, ecx, #64
    cmp ecx, #512
    b.lo 27b
28: mov r9, rdi
    mov r13, rsi
    add r13, r13, #512              // the next row
    add r9, r9, #512
    add r10, r10, #1
    tst r10d, #(128/DJB_S-1)
    b.ne 20b
    add r14, r14, #1
    cmp r14, #30
    b.lo 11b
    ldr rax, [sp, #DJF_U]
    add rax, rax, #1
    str rax, [sp, #DJF_U]
    cmp rax, rbp
    b.lo 10b
    ldr t0, [sp, #DJF_SP]
    mov sp, t0
    POP r15
    POP r14
    POP r13
    POP r12
    POP rbp
    POP rbx
    ret

# The draft head with 4 bits a weight (D78).  Its rows only choose drafts, and the pass
# that checks a draft computes every position with the output layer as it is in the file,
# so the text does not depend on them.  When the output layer is Q6_K (6.56 bits a
# weight), mtp_head_init calls this on the gathered rows: each row is decoded and stored
# again as GT_N4 (an f16 scale for every 32 weights, then the weights in 4 bits), in place,
# and the head's entry is switched to that type: a draft step reads 76 MB of head instead
# of 110.  rbx = the output layer's entry, r12 = the bytes of one of its rows,
# mtp_tens = the head's entry.  Clobbers rax, rcx, rdx, rsi, rdi, r8-r11, xmm0-xmm15.
mtp_n4conv:
    PUSH x30
    ldr t0w, [rbx, #T_TYPE]
    cmp t0w, #GT_Q6_K
    b.ne 9f
    ldr t0, [rbx, #T_DIMS]          // (so that model_localize keeps it as GT_Q6KP)
    tst t0, #255
    b.ne 9f
    PUSH rbx
    PUSH r12
    PUSH r13
    PUSH r14
    PUSH r15
    ldr r15, [rbx, #T_DIMS]
    mov rbx, r15
    lsr rbx, rbx, #5
    mov t0, #18                     // bytes of a GT_N4 row
    mul rbx, rbx, t0
    mov r14d, #0
    adrp t0, mtp_tmp
    ldr r13, [t0, :lo12:mtp_tmp]
1:  mov rsi, r14                    // row r14 is read before anything is written over it:
    mul rsi, rsi, r12               // the rows get shorter
    add rsi, rsi, r13
    mov edi, #GT_Q6_K
    LA rdx, n4_f
    mov rcx, r15
    bl dequant
    mov rdi, r14
    mul rdi, rdi, rbx
    add rdi, rdi, r13
    LA rsi, n4_f
    mov rcx, r15
    bl n4_quant
    add r14, r14, #1
    adrp t1, mtp_rows
    ldr t0, [t1, :lo12:mtp_rows]
    cmp r14, t0
    b.lo 1b
    adrp t0, mtp_tens
    ldr rax, [t0, :lo12:mtp_tens]
    mov t0w, #GT_N4
    str t0w, [rax, #T_TYPE]
    mov t0, #1
    LA t1, mtp_n4
    str t0, [t1]
    POP r15
    POP r14
    POP r13
    POP r12
    POP rbx
9:  POP x30
    ret

# mtp_follow's row for token rax, with 4 bits, from the output layer as model_localize
# keeps it (GT_Q6KP): rdi = where it goes, rbx = the head's entry; r8 is kept.  Back to
# the loop of mtp_follow.
n4_follow:
    PUSH r8
    PUSH rdi
    adrp t0, g_tab+8
    ldr rdx, [t0, :lo12:g_tab+8]
    PUSH rax
    PUSH rdx
    ldr edi, [rdx, #T_TYPE]
    ldr rsi, [rdx, #T_DIMS]
    bl type_row_bytes
    POP rdx
    POP rsi
    mul rsi, rsi, rax
    ldr t0, [rdx, #T_DATA]
    add rsi, rsi, t0
    ldr edi, [rdx, #T_TYPE]
    LA rdx, n4_f
    ldr rcx, [rbx, #T_DIMS]
    cmp edi, #GT_Q6KP
    b.ne 1f
    bl q6kp_f32
    b 2f
1:  bl dequant                      // (not localized: as in the file)
2:  POP rdi
    LA rsi, n4_f
    ldr rcx, [rbx, #T_DIMS]
    bl n4_quant
    POP r8
    b .Lmf_next

# The values of a GT_Q6KP row (k_perm: the weights of sub-blocks 2g and 2g+1 woven word by
# word, K_WEAVE).  Each block is decoded by dequant with every scale 1 and d 1, which gives
# the woven integers, and the weave is undone with the real scales.  The same products as
# dequant of the file's block, so the same values.
# rsi = row, rdx = values (f32), rcx = their number (a multiple of 256).
# Clobbers rax, rcx, rdx, rsi, rdi, r8-r11, xmm0-xmm7.
q6kp_f32:
                                    // (the private form is that of the file here: qdotf.s)
    mov edi, #GT_Q6_K
    b dequant
n4_quant:
    mov r8, rcx
    lsr r8, r8, #5
    add r9, rdi, r8, lsl #1         // the values, after the scales
    mov r10d, #0
    LA t0, n4_abs
    ldr q5, [t0]
1:  ldr q0, [rsi]
    ldr q1, [rsi, #16]
    ldr q2, [rsi, #32]
    ldr q3, [rsi, #48]
    ldr q8, [rsi, #64]
    ldr q9, [rsi, #80]
    ldr q10, [rsi, #96]
    ldr q11, [rsi, #112]
    and v12.16b, v0.16b, v5.16b
    and v13.16b, v1.16b, v5.16b
    fcmgt v31.4s, v12.4s, v13.4s
    bif v12.16b, v13.16b, v31.16b
    and v13.16b, v2.16b, v5.16b
    fcmgt v31.4s, v12.4s, v13.4s
    bif v12.16b, v13.16b, v31.16b
    and v13.16b, v3.16b, v5.16b
    fcmgt v31.4s, v12.4s, v13.4s
    bif v12.16b, v13.16b, v31.16b
    and v13.16b, v8.16b, v5.16b
    fcmgt v31.4s, v12.4s, v13.4s
    bif v12.16b, v13.16b, v31.16b
    and v13.16b, v9.16b, v5.16b
    fcmgt v31.4s, v12.4s, v13.4s
    bif v12.16b, v13.16b, v31.16b
    and v13.16b, v10.16b, v5.16b
    fcmgt v31.4s, v12.4s, v13.4s
    bif v12.16b, v13.16b, v31.16b
    and v13.16b, v11.16b, v5.16b
    fcmgt v31.4s, v12.4s, v13.4s
    bif v12.16b, v13.16b, v31.16b
    ext v13.16b, v12.16b, v12.16b, #8
    fcmgt v31.4s, v12.4s, v13.4s
    bif v12.16b, v13.16b, v31.16b
    rev64 v13.4s, v12.4s
    fcmgt v31.4s, v12.4s, v13.4s    // max |x| in every lane
    bif v12.16b, v13.16b, v31.16b
    LA t0, n4_seven
    ldr q31, [t0]
    fdiv v13.4s, v12.4s, v31.4s
    fcvtn v14.4h, v13.4s
    umov eax, v14.h[0]
    strh eax, [rdi, r10, lsl #1]
    movi v14.4s, #0
    fcmeq v15.4s, v12.4s, v14.4s
    mvn v15.16b, v15.16b
    LA t0, n4_seven
    ldr q13, [t0]
    fdiv v13.4s, v13.4s, v12.4s
    and v13.16b, v13.16b, v15.16b   // 7 / max, or 0 for a block of zeros
    LA t0, n4_eight
    ldr q14, [t0]
    fmul v0.4s, v0.4s, v13.4s
    fmul v1.4s, v1.4s, v13.4s
    fmul v2.4s, v2.4s, v13.4s
    fmul v3.4s, v3.4s, v13.4s
    fmul v8.4s, v8.4s, v13.4s
    fmul v9.4s, v9.4s, v13.4s
    fmul v10.4s, v10.4s, v13.4s
    fmul v11.4s, v11.4s, v13.4s
    fcvtns v0.4s, v0.4s
    fcvtns v1.4s, v1.4s
    fcvtns v2.4s, v2.4s
    fcvtns v3.4s, v3.4s
    fcvtns v8.4s, v8.4s
    fcvtns v9.4s, v9.4s
    fcvtns v10.4s, v10.4s
    fcvtns v11.4s, v11.4s
    add v0.4s, v0.4s, v14.4s
    add v1.4s, v1.4s, v14.4s
    add v2.4s, v2.4s, v14.4s
    add v3.4s, v3.4s, v14.4s
    add v8.4s, v8.4s, v14.4s
    add v9.4s, v9.4s, v14.4s
    add v10.4s, v10.4s, v14.4s
    add v11.4s, v11.4s, v14.4s
    sqxtn v0.4h, v0.4s
    sqxtn2 v0.8h, v1.4s
    sqxtn v2.4h, v2.4s
    sqxtn2 v2.8h, v3.4s
    sqxtun v0.8b, v0.8h             // values 0 .. 15 of the block
    sqxtun2 v0.16b, v2.8h
    sqxtn v8.4h, v8.4s
    sqxtn2 v8.8h, v9.4s
    sqxtn v10.4h, v10.4s
    sqxtn2 v10.8h, v11.4s
    sqxtun v8.8b, v8.8h             // values 16 .. 31
    sqxtun2 v8.16b, v10.8h
    shl v8.8h, v8.8h, #4
    orr v0.16b, v0.16b, v8.16b      // value j in the low nibble, value j + 16 in the high
    str q0, [r9]
    add r9, r9, #16
    add rsi, rsi, #128
    add r10, r10, #1
    cmp r10, r8
    b.lo 1b
    ret
n4_abs:
    .long 0x7fffffff, 0x7fffffff, 0x7fffffff, 0x7fffffff
n4_seven:
    .float 7.0, 7.0, 7.0, 7.0
n4_eight:
    .long 8, 8, 8, 8

.section tabvars,"aw",@nobits
djf_pend:
    .space 8                        // the last batch wrote only its last delta-net version
djf_off:
    .space 8                        // 1: every version is written (tab_local's pass)
djf_bt:
    .space 8                        // its tokens
djf_m:
    .space 8                        // delta_fix: tokens accepted
djf_src:
    .space 8                        // their first token's set, the accepted one's
djf_dst:
    .space 8
djf_buf:
    .space 30*DJF_BLK
mtp_n4:
    .space 8                        // 1: the draft head is GT_N4
n4_f:
    .space 8192                     // one row's values as f32
.text

# Stop, naming the tensor r14, unless the tensor rax has the dimensions at rsi (4 quads,
# 0 = any).  Clobbers rcx, rdx.
.balign 4
dims_ok:
    mov ecx, #0
1:  ldr rdx, [rsi, rcx, lsl #3]
    cbz rdx, 2f
    add t1, rax, rcx, lsl #3
    ldr t0, [t1, #T_DIMS]
    cmp rdx, t0
    b.ne .Ldims
2:  add ecx, ecx, #1
    cmp ecx, #4
    b.lo 1b
    ret
    NAMED e_dims, ": inferasm: the tensor does not have the shape this engine is built for\n"
# dimensions of the tensors this engine is built for (0: checked elsewhere), in the order of
# gn_tab and sfx_tab; read by dims_ok (not aligned: aligning would move the code of this file)
gn_dims:
    .quad 2048, 0, 1, 1             // token_embd.weight
    .quad 2048, 0, 1, 1             // output.weight
    .quad 8192, 1, 1, 1             // output_hc_norm.weight
    .quad 8192, 256, 1, 1           // output_hc_down.weight
    .quad 256, 8192, 1, 1           // output_hc_up.weight
    .quad 128, 160003584, 1, 1      // per_layer_token_embd.weight
sfx_dims:
    .quad 8192, 1, 1, 1             // hc_attn_norm.weight
    .quad 8192, 260, 1, 1           // hc_attn_down_inject.weight
    .quad 256, 8192, 1, 1           // hc_attn_up.weight
    .quad 8192, 1, 1, 1             // hc_ffn_norm.weight
    .quad 8192, 260, 1, 1           // hc_ffn_down_inject.weight
    .quad 256, 8192, 1, 1           // hc_ffn_up.weight
    .quad 2048, 256, 1, 1           // ffn_gate_inp.weight
    .quad 2048, 1, 1, 1             // ffn_gate_inp_shexp.weight
    .quad 2048, 512, 256, 1         // ffn_gate_exps.weight
    .quad 2048, 512, 256, 1         // ffn_up_exps.weight
    .quad 512, 2048, 256, 1         // ffn_down_exps.weight
    .quad 2048, 512, 1, 1           // ffn_gate_shexp.weight
    .quad 2048, 512, 1, 1           // ffn_up_shexp.weight
    .quad 512, 2048, 1, 1           // ffn_down_shexp.weight
    .quad 2048, 12288, 1, 1         // attn_qkv_gate.weight
    .quad 4, 8192, 1, 1             // ssm_conv1d.weight
    .quad 32, 1, 1, 1               // ssm_dt.bias
    .quad 32, 1, 1, 1               // ssm_a
    .quad 2048, 64, 1, 1            // ssm_beta_alpha.weight
    .quad 128, 1, 1, 1              // ssm_norm.weight
    .quad 4096, 2048, 1, 1          // ssm_out.weight
    .quad 2048, 8192, 1, 1          // attn_q.weight
    .quad 2048, 512, 1, 1           // attn_k.weight
    .quad 2048, 512, 1, 1           // attn_v.weight
    .quad 4096, 2048, 1, 1          // attn_output.weight
    .quad 256, 1, 1, 1              // attn_q_norm.weight
    .quad 256, 1, 1, 1              // attn_k_norm.weight
    .quad 2048, 8192, 1, 1          // ple_key.weight
    .quad 2048, 2048, 1, 1          // ple_value.weight
    .quad 8192, 1, 1, 1             // ple_norm_key.weight
    .quad 8192, 1, 1, 1             // ple_norm_query.weight
    .quad 8192, 1, 1, 1             // ple_norm_conv.weight
    .quad 4, 8192, 1, 1             // ple_conv1d.weight
    .quad 2048, 512, 1, 1           // indexer.q_proj.weight
    .quad 2048, 128, 1, 1           // indexer.k_proj.weight
    .quad 128, 1, 1, 1              // indexer.q_norm.weight
    .quad 128, 1, 1, 1              // indexer.k_norm.weight
    .quad 4096, 2048, 1, 1          // nextn.eh_proj.weight
    .quad 2048, 1, 1, 1             // nextn.enorm.weight
    .quad 8192, 1, 1, 1             // nextn.hnorm.weight
    .quad 8192, 1, 1, 1             // nextn.hc_head_norm.weight
    .quad 8192, 256, 1, 1           // nextn.hc_head_down.weight
    .quad 256, 8192, 1, 1           // nextn.hc_head_up.weight

# ---- A first stage for the draft head ----
.equ S1_ROWS, 16384                 // rows of the first stage (a multiple of 8)
.equ S1_DYN, 2048                   // the last of them follow the prompts (a power of two)
.pushsection s1vars,"aw",@nobits
.globl s1_n, s1_x
s1_tens:
    .space 8                        // the first stage's entry in the tensor table, or 0
s1_ids:
    .space 8                        // -> u32 per row: its token
s1_bits:
    .space 8                        // -> one bit per token: the first stage holds it
s1_dynp:
    .space 8                        // s1_follow: the next of its rows
s1_n:
    .space 8                        // draft steps that computed the first stage
s1_x:
    .space 8                        // of them: went on to the whole head
.popsection
s1_name:
    .ascii "mtp.head1"
s1_lo:
    .float 0.2
s1_hi:
    .float 0.9
s1_m20:
    .float -20.0

# Behind mtp_n4conv: the first S1_ROWS rows of the head (the first of the -F list) again as a tensor of their own,
# which model_localize places half on each node.  Only for a head with 4 bits and -s gain.  Registers as mtp_n4conv.
.balign 4
s1_init:
    PUSH x30
    bl mtp_n4conv
    LA t1, mtp_n4
    ldr t0, [t1]
    cbz t0, 9f
    adrp t1, sp_mode                // only -s gain uses it
    ldr t0w, [t1, :lo12:sp_mode]
    cmp t0w, #2
    b.ne 9f
    adrp t1, mtp_rows
    ldr t0, [t1, :lo12:mtp_rows]
    cmp t0, #32768
    b.lo 9f
    LA t1, n_tensors
    ldr t0, [t1]
    cmp t0, #4096
    b.hs 9f
    PUSH rbx
    adrp t0, mtp_tens
    ldr rbx, [t0, :lo12:mtp_tens]
    mov edi, #(S1_ROWS*4)
    bl alloc
    LA t0, s1_ids
    str rax, [t0]
    mov rdi, rax
    adrp t0, mtp_ids
    ldr rsi, [t0, :lo12:mtp_ids]
    mov ecx, #S1_ROWS
    REP_MOVSD
    adrp t0, n_vocab
    ldr rdi, [t0, :lo12:n_vocab]
    add rdi, rdi, #63
    lsr rdi, rdi, #3
    bl alloc
    LA t0, s1_bits
    str rax, [t0]
    LA t0, s1_ids
    ldr rsi, [t0]
    mov ecx, #0
1:  ldr edx, [rsi, rcx, lsl #2]
    lsr t0, rdx, #6
    add t1, rax, t0, lsl #3
    ldr t2, [t1]
    mov t3, #1
    lsl t3, t3, rdx
    orr t2, t2, t3
    str t2, [t1]
    add ecx, ecx, #1
    cmp ecx, #16384
    b.lo 1b
    LA t0, n_tensors                // the entry is the head's with fewer rows: model_localize copies the rows
    ldr rax, [t0]
    mov rdi, rax
    lsl rdi, rdi, #T_SHIFT
    LA rcx, tensors
    add rdi, rdi, rcx
    add rax, rax, #1
    LA t0, n_tensors
    str rax, [t0]
    LA t0, s1_tens
    str rdi, [t0]
    mov rdx, rdi
    mov rsi, rbx
    mov ecx, #(1 << T_SHIFT)
    REP_MOVSB
    LA rax, s1_name
    str rax, [rdx]
    mov t0, #9
    str t0, [rdx, #T_NLEN]
    mov t0, #S1_ROWS
    str t0, [rdx, #(T_DIMS+8)]
    mov rdi, rdx
    mov rsi, rbx
    LA t0, s1_ids
    ldr rdx, [t0]
    bl lora_alias
    POP rbx
9:  POP x30
    ret

# In mtp_follow's loop: the first stage's last S1_DYN rows go, in turn, to the tokens of a prompt it does not hold.
# rax = the token, r12 = the bytes of a row.  Keeps rax, rbx, r8-r15 (the loop loads the others again); ends with the
# comparison the loop goes on with.
s1_follow:
    PUSH x30
    adrp t1, n_vocab
    ldr t0, [t1, :lo12:n_vocab]
    cmp rax, t0
    b.hs 9f
    LA t1, s1_tens
    ldr t0, [t1]
    cbz t0, 8f
    LA t0, s1_bits
    ldr rcx, [t0]
    lsr t0, rax, #6
    add t1, rcx, t0, lsl #3
    ldr t2, [t1]
    lsr t3, t2, rax
    and t3, t3, #1
    cmp xzr, t3
    mov t4, #1
    lsl t4, t4, rax
    orr t2, t2, t4
    str t2, [t1]
    b.lo 8f
    PUSH rax
    PUSH r8
    PUSH r9
    PUSH r10
    PUSH r11
    PUSH rbx
    LA t0, s1_tens
    ldr rbx, [t0]
    LA t0, s1_dynp
    ldr rdx, [t0]
    add rsi, rdx, #1
    and esi, esi, #(S1_DYN-1)
    LA t0, s1_dynp
    str rsi, [t0]
    add rdx, rdx, #12288
    add rdx, rdx, #2048
    LA t0, s1_ids
    ldr r9, [t0]
    ldr esi, [r9, rdx, lsl #2]      // the token that leaves
    lsr t0, rsi, #6
    add t1, rcx, t0, lsl #3
    ldr t2, [t1]
    mov t3, #1
    lsl t3, t3, rsi
    bic t2, t2, t3
    str t2, [t1]
    str eax, [r9, rdx, lsl #2]
    mov rdi, rdx
    mul rdi, rdi, r12
    ldr t0, [rbx, #T_DATA]
    add rdi, rdi, t0
    PUSH rdi                        // the row, with 4 bits, from the output layer as it is kept (n4_follow)
    adrp t0, g_tab+8
    ldr rdx, [t0, :lo12:g_tab+8]
    PUSH rax
    PUSH rdx
    ldr edi, [rdx, #T_TYPE]
    ldr rsi, [rdx, #T_DIMS]
    bl type_row_bytes
    POP rdx
    POP rsi
    mul rsi, rsi, rax
    ldr t0, [rdx, #T_DATA]
    add rsi, rsi, t0
    ldr edi, [rdx, #T_TYPE]
    LA rdx, n4_f
    ldr rcx, [rbx, #T_DIMS]
    cmp edi, #GT_Q6KP
    b.ne 1f
    bl q6kp_f32
    b 2f
1:  bl dequant
2:  POP rdi
    LA rsi, n4_f
    ldr rcx, [rbx, #T_DIMS]
    bl n4_quant
    POP rbx
    POP r11
    POP r10
    POP r9
    POP r8
    POP rax
8:  adrp t1, n_vocab
    ldr t0, [t1, :lo12:n_vocab]
    cmp rax, t0
9:  POP x30
    ret

# In mtp_draft, in place of the two instructions that begin the head's product.  With a first stage and greedy
# drafts: the product, the best row and its probability -> ebx = the draft's token, mtp_p = its probability among the
# rows computed, P_MATVEC stopped, and the return leads to the jump over the head's own product and loops.  Else the
# two instructions, and the return goes behind that jump: mtp_draft as it was.
s1_head:
    PUSH x30
    LA t1, s1_tens
    ldr t0, [t1]
    cbz t0, 5f
    adrp t0, smp_temp               // drawn drafts (gen.s: not 0 >= temperature) read all the head's rows
    ldr eax, [t0, :lo12:smp_temp]
    add ecx, eax, eax
    cbz ecx, 0f                     // +-0
    tbz eax, #31, 5f                // above 0, or not a number
    mov t0w, #0xff000000
    cmp ecx, t0w
    b.hi 5f                         // not a number
0:
                                    // step 0: the token the round starts with is the model's own:
    cbnz r14, 1f                    // it gets a row (in the head if it has none, in the first stage)
    LA rdi, mtp_tok
    mov esi, #1
    bl mtp_follow
1:  LA t0, s1_tens
    ldr rdi, [t0]
    bl mv_begin
    adrp t0, ws_base
    ldr rsi, [t0, :lo12:ws_base]
    add rsi, rsi, #98304
    add rsi, rsi, #1056
    mov edi, #0
    bl mv_act
    LA t0, s1_tens
    ldr rdi, [t0]
    mov esi, #0
    mov edx, #S1_ROWS
    bl mv_seg
    mov edi, #0
    adrp t0, ws_base
    ldr rsi, [t0, :lo12:ws_base]
    add rsi, rsi, #659456
    add rsi, rsi, #3112
    bl mv_pair
    bl mv_run
    adrp t0, ws_base
    ldr rsi, [t0, :lo12:ws_base]
    add rsi, rsi, #659456
    add rsi, rsi, #3112
    mov ecx, #S1_ROWS
    bl s1_tail
    LA t0, s1_ids
    ldr rax, [t0]
    ldr ebx, [rax, rdx, lsl #2]
    LA t1, s1_n
    ldr t0, [t1]
    add t0, t0, #1
    LA t2, s1_n
    str t0, [t2]
    adrp t0, mtp_p
    ldr s0, [t0, :lo12:mtp_p]
    LA t0, s1_hi
    ldr s31, [t0]
    fcmp s0, s31
    b.ge 6f
    LA t0, s1_lo
    ldr s31, [t0]
    fcmp s0, s31
    b.lt 6f
    LA t1, s1_x
    ldr t0, [t1]
    add t0, t0, #1
    LA t2, s1_x
    str t0, [t2]
    bl 7f
    sub sp, sp, #16                 // the whole head's draft gets a row in the first stage
    str ebx, [sp]
    mov rdi, sp
    mov esi, #1
    bl mtp_follow
    add sp, sp, #16
6:
    // PROF_OFF P_MATVEC
    mrs t0, cntvct_el0
    mov eax, t0w
    lsr rdx, t0, #32
    lsl rdx, rdx, #32
    orr rax, rax, rdx
    adrp t1, prof+8*P_MATVEC
    ldr t0, [t1, :lo12:prof+8*P_MATVEC]
    add t0, t0, rax
    adrp t2, prof+8*P_MATVEC
    str t0, [t2, :lo12:prof+8*P_MATVEC]
    cmp xzr, xzr
    POP x30
    ret
5:  adrp t0, mtp_tens               // the two instructions the call stands for
    ldr rdi, [t0, :lo12:mtp_tens]
    bl mv_begin
    cmn xzr, xzr
    POP x30
    ret
# The rest of the head behind the first stage's result: the head's rows from S1_ROWS - S1_DYN on (the rows before
# them are the first stage's fixed rows, whose results stand in the logits already) -> ebx, mtp_p over all rows.
7:  PUSH x30
    adrp t1, mv_jobno               // this product is not one of the pass's order (mv_run):
    ldr t0, [t1, :lo12:mv_jobno]
    PUSH t0
    mov t0, #4096                   // (WARM_JOBS of blas.s) nothing noted, nothing announced
    adrp t1, mv_jobno
    str t0, [t1, :lo12:mv_jobno]
    adrp t0, mtp_tens
    ldr rdi, [t0, :lo12:mtp_tens]
    bl mv_begin
    adrp t0, ws_base
    ldr rsi, [t0, :lo12:ws_base]
    add rsi, rsi, #98304
    add rsi, rsi, #1056
    mov edi, #0
    bl mv_act
    adrp t0, mtp_tens
    ldr rdi, [t0, :lo12:mtp_tens]
    mov esi, #(S1_ROWS-S1_DYN)
    adrp t0, mtp_rows
    ldr rdx, [t0, :lo12:mtp_rows]
    sub rdx, rdx, #12288
    sub rdx, rdx, #2048
    bl mv_seg
    mov edi, #0
    adrp t0, ws_base
    ldr rsi, [t0, :lo12:ws_base]
    add rsi, rsi, #716800
    add rsi, rsi, #3112
    bl mv_pair
    bl mv_run
    POP t0
    adrp t1, mv_jobno
    str t0, [t1, :lo12:mv_jobno]
    adrp t0, ws_base
    ldr rsi, [t0, :lo12:ws_base]
    add rsi, rsi, #659456
    add rsi, rsi, #3112
    adrp t0, mtp_rows
    ldr rcx, [t0, :lo12:mtp_rows]
    bl s1_tail
    adrp t0, mtp_ids
    ldr rax, [t0, :lo12:mtp_ids]
    ldr ebx, [rax, rdx, lsl #2]
    POP x30
    ret

# The largest of rcx logits at rsi (rcx a multiple of 8) -> edx = its first row, mtp_p = 1 / sum exp(l - max); the sum
# leaves out groups of eight that are all more than 20 below the largest (32,768 such rows add less than 7e-5 to a
# sum that is at least 1).  Clobbers rax, ymm0-ymm6 and what vexp8 does.
s1_tail:
    PUSH x30
    ldp q6, q22, [rsi]
    mov eax, #8
1:  cmp rax, rcx
    b.hs 2f
    add t0, rsi, rax, lsl #2
    ldp q30, q29, [t0]
    fcmgt v31.4s, v6.4s, v30.4s
    bif v6.16b, v30.16b, v31.16b
    fcmgt v31.4s, v22.4s, v29.4s
    bif v22.16b, v29.16b, v31.16b
    add rax, rax, #8
    b 1b
2:  mov v0.16b, v22.16b
    fcmgt v31.4s, v6.4s, v0.4s
    bif v6.16b, v0.16b, v31.16b
    ext v0.16b, v6.16b, v6.16b, #8
    fcmgt v31.4s, v6.4s, v0.4s
    bif v6.16b, v0.16b, v31.16b
    rev64 v0.4s, v6.4s
    fcmgt v31.4s, v6.4s, v0.4s
    bif v6.16b, v0.16b, v31.16b
    dup v6.4s, v6.s[0]
    mov v22.16b, v6.16b
    mov eax, #0
3:  add t0, rsi, rax, lsl #2
    ldp q31, q30, [t0]
    fcmeq v0.4s, v6.4s, v31.4s
    fcmeq v16.4s, v22.4s, v30.4s
    MOVMSK8 edx, v0, v16, v31, b31, t0
    cbnz edx, 4f
    add rax, rax, #8
    cmp rax, rcx
    b.lo 3b
    mov eax, #0                     // none equals it (a logit that is not a number): row 0
    mov edx, #1
4:  rbit t0w, edx
    clz edx, t0w
    add edx, edx, eax
    PUSH rdx
    LA t0, s1_m20
    ld1r {v4.4s}, [t0]
    mov v20.16b, v4.16b
    movi v5.4s, #0
    movi v21.4s, #0
    mov eax, #0
5:  add t0, rsi, rax, lsl #2
    ldp q0, q16, [t0]
    fsub v0.4s, v0.4s, v6.4s
    fsub v16.4s, v16.4s, v22.4s
    fcmgt v1.4s, v0.4s, v4.4s
    fcmgt v17.4s, v16.4s, v20.4s
    MOVMSK8 edx, v1, v17, v31, b31, t0
    cbz edx, 6f
    bl vexp8
    fadd v5.4s, v5.4s, v0.4s
    fadd v21.4s, v21.4s, v16.4s
6:  add rax, rax, #8
    cmp rax, rcx
    b.lo 5b
    mov v0.16b, v21.16b
    fadd v5.4s, v5.4s, v0.4s
    faddp v5.4s, v5.4s, v5.4s
    faddp v5.4s, v5.4s, v5.4s
    adrp t0, f_one
    ldr s0, [t0, :lo12:f_one]
    fdiv s0, s0, s5
    adrp t0, mtp_p
    str s0, [t0, :lo12:mtp_p]
    POP rdx
    POP x30
    ret
