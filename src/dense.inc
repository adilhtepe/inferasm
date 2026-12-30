# The dense decoders: which architectures there are, which metadata they have and which
# tensors.  Data only, read by src/zzdense.s and by a64/zzdense.s, so that the two builds
# cannot differ in what they accept (docs/architecture.md, Other models).  Comments behind
# a directive are written /* */, the form both assemblers read.
#
# All of them are one computation: RMS norm, attention with grouped keys and values and
# rotary positions, RMS norm, a feed-forward part with a SiLU gate, each added to the
# stream.  What differs is in the flags; a tensor that a file may have or not (the
# biases of q, k and v, an output matrix of its own) is taken where it is there.  With
# experts the feed-forward part is the weighted sum of a few of many, which a router
# chooses for every token.
#
# A file that defines DN_NUMBERS before it gets the numbers and none of the tables and texts.
#
# Nothing is passed over: a metadata key that is neither in dn_keys nor of a family in
# dn_fams, and a tensor that is not in dn_gtens or dn_ltens, stop the program.  A model of
# the same name that needs more than this computation has one or the other.

/* The flags, each as the number of its bit: a key or a tensor names the one it needs. */
.equ DB_HALVES, 0                   /* rope turns x[i] with x[i + d/2]; without it x[2i] with */
                                    /* x[2i+1] (the converter has reordered the rows for that) */
.equ DB_QKNORM, 1                   /* an RMS norm on every head of q and k */
.equ DB_FREQS, 2                    /* the file may have rope_freqs.weight */
.equ DB_NOROPE, 3                   /* every fourth block, from the one of index 3 on, turns nothing */
.equ DB_SCALES, 4                   /* the file may scale the scores, the embeddings, what a half */
                                    /* adds, and the logits */
.equ DB_MOE, 5                      /* the file may have experts, */
.equ DB_MOEREQ, 6                   /* or must; */
.equ DB_XWIDTH, 7                   /* their width has a key of its own; */
.equ DB_XSUM, 8                     /* the weights of the chosen ones are divided by their sum; */
.equ DB_SHARED, 9                   /* one more expert, with a gate, is there for every token */
.equ DB_EXPERTS, 10                 /* (not of the table: the file has experts) */
.equ DB_LIN, 11                     /* blocks with linear attention among the others, and a gate */
                                    /* behind the attention of those: src/zzdnlin.s */
.equ DB_YARN, 12                    /* the positions of a longer text than the model was first made for: */
                                    /* slow turns are slowed further, and q grows with the position */
.equ DN_HALVES, 1 << DB_HALVES
.equ DN_QKNORM, 1 << DB_QKNORM
.equ DN_FREQS, 1 << DB_FREQS
.equ DN_NOROPE, 1 << DB_NOROPE
.equ DN_SCALES, 1 << DB_SCALES
.equ DN_MOE, 1 << DB_MOE
.equ DN_MOEREQ, 1 << DB_MOE | 1 << DB_MOEREQ
.equ DN_XWIDTH, 1 << DB_XWIDTH
.equ DN_XSUM, 1 << DB_XSUM
.equ DN_SHARED, 1 << DB_SHARED
.equ DN_LIN, 1 << DB_LIN
.equ DN_YARN, 1 << DB_YARN

.equ DN_NAME, 24                    /* an entry of dn_archs: the name, zeros, the flags */
.equ DN_ASIZE, 32
.ifndef DN_NUMBERS
.balign 8
dn_archs:
.macro DN_ARCH name, flags
77: .ascii "\name"
    .skip DN_NAME-(.-77b)
    .long \flags, 0
.endm
    DN_ARCH "llama", DN_FREQS|DN_MOE|DN_XSUM
    DN_ARCH "mistral3", DN_YARN
    DN_ARCH "qwen2", DN_HALVES
    DN_ARCH "qwen3", DN_HALVES|DN_QKNORM
    DN_ARCH "smollm3", DN_NOROPE
    DN_ARCH "granite", DN_SCALES
    DN_ARCH "granitemoe", DN_SCALES|DN_MOEREQ|DN_XSUM
    DN_ARCH "qwen2moe", DN_HALVES|DN_MOEREQ|DN_XWIDTH|DN_SHARED
    DN_ARCH "qwen3moe", DN_HALVES|DN_QKNORM|DN_MOEREQ|DN_XWIDTH|DN_XSUM
.ifdef DN_HYBRID                    /* (zzdense.s sets it: there is zzdnlin.s) */
    DN_ARCH "qwen35", DN_HALVES|DN_QKNORM|DN_LIN
.endif
    .skip DN_ASIZE                  /* (the end: an empty name) */
.endif

# The numbers of a model, 8 bytes each in dn_v; 0 is "not in the file".
.equ V_NB, 0                        /* blocks */
.equ V_D, 1                         /* width of the stream */
.equ V_FF, 2                        /* width of the feed-forward part */
.equ V_H, 3                         /* heads */
.equ V_KV, 4                        /* heads of keys and values */
.equ V_KL, 5                        /* width of a head of q and k, */
.equ V_VL, 6                        /* and of v: the same */
.equ V_EPS, 7                       /* (f32) of the RMS norms */
.equ V_BASE, 8                      /* (f32) of rope */
.equ V_ROT, 9                       /* width that rope turns: a whole head, or with DN_LIN a part */
.equ V_CTX, 10                      /* tokens the model was trained for */
.equ V_VOC, 11
.equ V_POOL, 12                     /* how the vectors of the tokens become one of the text: 3 = the last one's */
.equ V_E, 13                        /* experts, */
.equ V_EU, 14                       /* those a token uses, */
.equ V_XF, 15                       /* their width, */
.equ V_SF, 16                       /* and that of the shared one */
.equ V_KQ, 17                       /* (f32) what the scores are multiplied with, */
.equ V_SE, 18                       /* (f32) the embeddings, */
.equ V_SR, 19                       /* (f32) and what a half adds; */
.equ V_SL, 20                       /* (f32) what the logits are divided by */
.equ V_CONV, 21                     /* with DN_LIN (the keys: zzdnlin.s): the inputs a convolution sees, */
.equ V_S, 22                        /* width of a head of the linear attention, */
.equ V_G, 23                        /* its heads of q and k, */
.equ V_T, 24                        /* those of v, */
.equ V_I, 25                        /* and the width of these together; */
.equ V_FULL, 26                     /* every how many blocks one has attention, */
.equ V_REC, 27                      /* or the address of a list, */
.equ V_SEC, 28                      /* and that of the sections of rope */
.equ V_YARN, 29                     /* with DN_YARN: 1 = the file asks for it; */
.equ V_YF, 30                       /* (f32) how many times longer the text may be */
.equ V_YO, 31                       /* than so many tokens; */
.equ V_YB, 32                       /* (f32) a pair that turns more often than this in those stays as it is, */
.equ V_YS, 33                       /* (f32) one that turns less often than this is slowed by all of V_YF; */
.equ V_YM, 34                       /* (f32) what takes the growth of the scores back, 1 = all of it; */
.equ V_TS, 35                       /* (f32) and what q grows by with the logarithm of the position */
.equ V_N, 36

.equ DK_INT, 1                      /* kinds of keys: a whole number, */
.equ DK_F32, 2                      /* a float32, */
.equ DK_OPT, 3                      /* a whole number, 0 as if it were not there, */
.equ DK_ZERO, 4                     /* one that has to be 0, */
.equ DK_NONE, 5                     /* a string that has to be "none", */
.equ DK_ANY, 6                      /* not read: it changes nothing in these architectures */
.equ DK_ARR, 7                      /* an array: its address in the file */
.equ DK_YARN, 8                     /* a string: "yarn" is 1, "none" as if it were not there */
.equ DK_F32Z, 9                     /* a float32, 0 as if it were not there */
.equ DN_KSIZE, 48                   /* an entry: kind, place in dn_v, 1 = required, the bit of the */
.macro DN_KEY name, kind, at=0, req=0, with=0   /* flag it needs (0: none), the name */
    .byte \kind, \at, \req, \with
77: .ascii "\name"
    .skip DN_KSIZE-4-(.-77b)
.endm
.ifndef DN_NUMBERS
dn_keys:                            /* after "<architecture>." */
    DN_KEY "block_count", DK_INT, V_NB, 1
    DN_KEY "embedding_length", DK_INT, V_D, 1
    DN_KEY "feed_forward_length", DK_INT, V_FF, 1
    DN_KEY "attention.head_count", DK_INT, V_H, 1
    DN_KEY "attention.head_count_kv", DK_INT, V_KV
    DN_KEY "attention.key_length", DK_INT, V_KL
    DN_KEY "attention.value_length", DK_INT, V_VL
    DN_KEY "attention.layer_norm_rms_epsilon", DK_F32, V_EPS, 1
    DN_KEY "rope.freq_base", DK_F32, V_BASE
    DN_KEY "rope.dimension_count", DK_INT, V_ROT
    DN_KEY "context_length", DK_INT, V_CTX
    DN_KEY "vocab_size", DK_INT, V_VOC
    DN_KEY "pooling_type", DK_INT, V_POOL
    DN_KEY "expert_count", DK_INT, V_E, 1, DB_MOEREQ
    DN_KEY "expert_count", DK_OPT, V_E, 0, DB_MOE
    DN_KEY "expert_count", DK_ZERO
    DN_KEY "expert_used_count", DK_OPT, V_EU, 0, DB_MOE
    DN_KEY "expert_used_count", DK_ZERO
    DN_KEY "expert_feed_forward_length", DK_INT, V_XF, 1, DB_XWIDTH
    DN_KEY "expert_shared_feed_forward_length", DK_INT, V_SF, 0, DB_SHARED
    DN_KEY "attention.scale", DK_F32, V_KQ, 0, DB_SCALES
    DN_KEY "embedding_scale", DK_F32, V_SE, 0, DB_SCALES
    DN_KEY "residual_scale", DK_F32, V_SR, 0, DB_SCALES
    DN_KEY "logit_scale", DK_F32, V_SL, 1, DB_SCALES
    DN_KEY "rope.scaling.type", DK_YARN, V_YARN, 0, DB_YARN
    DN_KEY "rope.scaling.type", DK_NONE
    DN_KEY "rope.scaling.factor", DK_F32, V_YF, 0, DB_YARN
    DN_KEY "rope.scaling.original_context_length", DK_INT, V_YO, 0, DB_YARN
    DN_KEY "rope.scaling.yarn_beta_fast", DK_F32, V_YB, 0, DB_YARN
    DN_KEY "rope.scaling.yarn_beta_slow", DK_F32, V_YS, 0, DB_YARN
    DN_KEY "rope.scaling.yarn_log_multiplier", DK_F32Z, V_YM, 0, DB_YARN
    DN_KEY "attention.temperature_scale", DK_F32Z, V_TS, 0, DB_YARN
    DN_KEY "use_parallel_residual", DK_ANY  /* older converters wrote these two */
    DN_KEY "tensor_data_layout", DK_ANY
    .skip DN_KSIZE
.endif
# How the other keys of a file may begin: these say nothing of the computation.  Not every
# family is so: prism.hadamard.* asks for a transform before the products.  Two of split.*
# are read: with a file missing, a tensor that a model may lack would seem to be one it lacks.
.equ DN_FSIZE, 16
.macro DN_FAM name
77: .ascii "\name"
    .skip DN_FSIZE-(.-77b)
.endm
.ifndef DN_NUMBERS
dn_fams:
    DN_FAM "general."
    DN_FAM "tokenizer."
    DN_FAM "quantize."
    DN_FAM "split."
    DN_FAM "mradermacher."
    .skip DN_FSIZE
.endif

# The extents a tensor has, 8 bytes each in dn_dim.
.equ DM_1, 0
.equ DM_D, 1
.equ DM_V, 2                        /* tokens */
.equ DM_Q, 3                        /* all heads of q */
.equ DM_K, 4                        /* all heads of k */
.equ DM_H, 5                        /* one head */
.equ DM_R, 6                        /* pairs that rope turns */
.equ DM_F, 7
.equ DM_E, 8                        /* experts, */
.equ DM_X, 9                        /* their width, */
.equ DM_XS, 10                      /* that of the shared one; */
.equ DM_Q2, 11                       /* with DN_LIN: q and its gates, */
.equ DM_C, 12                        /* the channels of the convolution: q, k and v, */
.equ DM_I, 13                       /* all heads of v, */
.equ DM_T, 14                       /* their number, */
.equ DM_S, 15                       /* the width of one, */
.equ DM_4, 16                       /* and 4 */
.equ DM_N, 17
# An entry of dn_gtens and dn_ltens: place, 1 = required, the three extents, the bit of the flag that a
# model with this tensor has (0: any model), of the flag that it has not (0: none), the name.  A tensor
# of one extent is kept as f32 (the place holds the address of the values), a matrix or a stack of them as
# its table entry.
.equ DN_THEAD, 8
.equ DN_TSIZE, 40
.macro DN_TEN name, at, req, d0, d1=DM_1, d2=DM_1, with=0, wo=0
    .byte \at, \req, \d0, \d1, \d2, \with, \wo, 0
77: .ascii "\name"
    .skip DN_TSIZE-DN_THEAD-(.-77b)
.endm
.equ G_EMBD, 0
.equ G_ONORM, 1
.equ G_OUT, 2                       /* without one: the matrix of the lookup */
.equ G_FREQ, 3                      /* what the frequencies of rope are divided by: from */
.equ DN_MINFREQ, 0x3a800000         /* 2^-10 on, so that an angle keeps its digits; and */
.equ DN_MINBASE, 0x3f800000         /* the base from 1 on (both as the bits of the f32) */
.equ DN_YB, 0x42000000              /* 32 and 1, what V_YB and V_YS are without a key */
.equ DN_YS, 0x3f800000
.equ G_N, 4
.ifndef DN_NUMBERS
dn_gtens:
    DN_TEN "token_embd.weight", G_EMBD, 1, DM_D, DM_V
    DN_TEN "output_norm.weight", G_ONORM, 1, DM_D
    DN_TEN "output.weight", G_OUT, 0, DM_D, DM_V
    DN_TEN "rope_freqs.weight", G_FREQ, 0, DM_R, with=DB_FREQS
    .skip DN_TSIZE
.endif
.equ L_AN, 0
.equ L_Q, 1
.equ L_K, 2
.equ L_V, 3
.equ L_O, 4
.equ L_QB, 5
.equ L_KB, 6
.equ L_VB, 7
.equ L_QN, 8
.equ L_KN, 9
.equ L_FN, 10
.equ L_FG, 11
.equ L_FU, 12
.equ L_FD, 13
.equ L_CK, 14                       /* not tensors: the caches of keys */
.equ L_CV, 15                       /* and values */
.equ L_XR, 16                       /* the router; with experts L_FG, L_FU and L_FD are stacks */
.equ L_SR, 17                       /* the shared expert: the weights of its gate, */
.equ L_SG, 18                       /* and its matrices */
.equ L_SU, 19
.equ L_SD, 20
.equ L_SHIFT, 8                     /* 32 places of 8 bytes a block */
.ifndef DN_NUMBERS
dn_ltens:                           /* after "blk.<block>." */
    DN_TEN "attn_norm.weight", L_AN, 1, DM_D
    DN_TEN "attn_q.weight", L_Q, 1, DM_D, DM_Q
    DN_TEN "attn_k.weight", L_K, 1, DM_D, DM_K
    DN_TEN "attn_v.weight", L_V, 1, DM_D, DM_K
    DN_TEN "attn_output.weight", L_O, 1, DM_Q, DM_D
    DN_TEN "attn_q.bias", L_QB, 0, DM_Q
    DN_TEN "attn_k.bias", L_KB, 0, DM_K
    DN_TEN "attn_v.bias", L_VB, 0, DM_K
    DN_TEN "attn_q_norm.weight", L_QN, 1, DM_H, with=DB_QKNORM
    DN_TEN "attn_k_norm.weight", L_KN, 1, DM_H, with=DB_QKNORM
    DN_TEN "ffn_norm.weight", L_FN, 1, DM_D
    DN_TEN "ffn_gate.weight", L_FG, 1, DM_D, DM_F, wo=DB_EXPERTS
    DN_TEN "ffn_up.weight", L_FU, 1, DM_D, DM_F, wo=DB_EXPERTS
    DN_TEN "ffn_down.weight", L_FD, 1, DM_F, DM_D, wo=DB_EXPERTS
    DN_TEN "ffn_gate_inp.weight", L_XR, 1, DM_D, DM_E, with=DB_EXPERTS
    DN_TEN "ffn_gate_exps.weight", L_FG, 1, DM_D, DM_X, DM_E, with=DB_EXPERTS
    DN_TEN "ffn_up_exps.weight", L_FU, 1, DM_D, DM_X, DM_E, with=DB_EXPERTS
    DN_TEN "ffn_down_exps.weight", L_FD, 1, DM_X, DM_D, DM_E, with=DB_EXPERTS
    DN_TEN "ffn_gate_inp_shexp.weight", L_SR, 1, DM_D, with=DB_SHARED
    DN_TEN "ffn_gate_shexp.weight", L_SG, 1, DM_D, DM_XS, with=DB_SHARED
    DN_TEN "ffn_up_shexp.weight", L_SU, 1, DM_D, DM_XS, with=DB_SHARED
    DN_TEN "ffn_down_shexp.weight", L_SD, 1, DM_XS, DM_D, with=DB_SHARED
    .skip DN_TSIZE
.endif

# Limits.  A row of a product has at most 32,768 values: four of the slots that blas.s has
# for the activation of a token, 8,192 values each (dn_begin in zzdnmul.s).
# for the activation of a token, 8,192 values each (dn_begin in zzdnmul.s).
.equ DN_MAXE, 256                   /* experts */
.equ DN_MAXU, 8                     /* those a token uses, for each 8,192 of their width */
.equ DN_MAXB, 256                   /* blocks */
.equ DN_MAXW, 32768                 /* width of the stream, of the feed-forward part, of all heads */
.equ DN_MAXH, 256                   /* heads */
.equ DN_MAXHW, 512                  /* width of a head, a multiple of 16 */
.equ DN_MAXV, 1 << 20               /* tokens of the vocabulary */

.equ DM_ARCHLEN, 20
.equ DN_NEND, 12                    /* as many as the two lists and eos_token_id have */
.equ DN_MAXC, 1 << 20               /* the most tokens gen makes room for */
.ifndef DN_NUMBERS
dm_arch:    .asciz "general.architecture"
dm_blk:     .asciz "blk."
dm_none:    .asciz "none"
dm_yarn:    .asciz "yarn"
dm_split:   .asciz "split.count"
dm_total:   .asciz "split.tensors.count"
dm_fwd:     .asciz "fwd"
dm_gen:     .asciz "gen"
/* What generation reads of the tokenizer: the token before every text, and the ends of a text.  A file
   names one or two of these by their number; the others are found by their text, as in llama.cpp, whose
   list is longer: here are the names that the Llama 3, Qwen2 and Qwen3 files have. */
dm_kabos:   .asciz "tokenizer.ggml.add_bos_token"
dm_kbos:    .asciz "tokenizer.ggml.bos_token_id"
dm_keos:    .asciz "tokenizer.ggml.eos_token_id"
dm_kend:    .asciz "tokenizer.ggml.eot_token_id"
            .asciz "tokenizer.ggml.eom_token_id"
            .byte 0
dm_ends:    .asciz "<|eot_id|>"
            .asciz "<|eom_id|>"
            .asciz "<|end_of_text|>"
            .asciz "<|im_end|>"
            .asciz "<|endoftext|>"
            .asciz "</s>"
            .asciz "<|fim_pad|>"
            .asciz "<|repo_name|>"
            .asciz "<|file_sep|>"
            .byte 0
    NAMED dm_pre, "inferasm: "
dm_pos:     .asciz "pos "
dm_amax:    .asciz ": argmax "
dd_embd:    .asciz "embd"
dd_attn:    .asciz "attn_out"
dd_ffn:     .asciz "ffn_out"
dd_last:    .asciz "l_out"
dd_logits:  .asciz "logits"
de_key:     .asciz ": this metadata key is not one the engine knows for the architecture\n"
de_val:     .asciz ": missing from the metadata, or a value the engine does not compute with\n"
de_freq:    .asciz ": a value the engine does not compute with\n"
de_split:   .asciz ": not all files of a model that is split were given\n"
de_miss:    .asciz ": the model has no such tensor\n"
de_dims:    .asciz ": the tensor has another shape than the metadata say\n"
de_extra:   .asciz ": the engine does not use this tensor in the architecture\n"
    NAMED de_lora, "inferasm: adapters are not applied to a model of this architecture\n"
    NAMED de_ids, "inferasm: fwd takes token ids with commas between them\n"
    NAMED de_tok, "inferasm: a token id is not in the vocabulary\n"
    NAMED de_ctx, "inferasm: more tokens than the context_length of the model\n"
    NAMED de_dump, "inferasm: cannot write the dump file\n"
    NAMED de_none, "inferasm: the text has no token\n"
    NAMED de_bos, "inferasm: the model file puts a token before every text and names none of its vocabulary\n"
.balign 8
dc_ln2:     .double 0.6931471805599453
dc_iln2:    .double 1.4426950408889634
dc_sqrt2:   .double 1.4142135623730951
dc_2pi:     .double 6.283185307179586
dc_i2pi:    .double 0.15915494309189535
dc_base:    .float 10000.0          /* rope.freq_base where the file has none */
.endif
