# AArch64.  Written by tools/a64/port.py from src/zhparam.s: a change belongs there, or
# in tools/a64/hand/ (docs/arm64.md).  The registers have the names of a64/defs.inc.
#
# The numbers of the model that the engine has as constants of its source (SPEC.md 0.2,
# 7.1 and 10: widths, counts of heads, experts and blocks, which blocks have full
# attention, the constants of rope and of the PLE hash), against the metadata of the
# model file.  The forward pass computes with the constants whatever the file says, so a
# file that states another number would be run with the wrong one: model_init comes here
# first, and the program stops at the first key of hp_tab whose value differs, naming
# the key, what the file has and what the engine is built for (R4).
#
# A key that the file does not have is not checked: the file then states nothing that
# the engine contradicts, and its tensors still have to have the engine's shapes
# (model_init).  A number may have any integer type of GGUF; a float must be a float32
# and the architecture a string.  Not in the table: context_length (the engine has a
# limit of its own, MAX_CTX, below the model's), general.sampling.* and
# ple.image_token_id (not used for text, SPEC.md 13).
#
# The table is a second copy of the numbers: only the three tables of the PLE hash are
# the ones the forward pass uses.  A constant that is changed in model.s has to
# be changed here too: T-HPARAM compares the two.  That the forward pass has the right
# ones, T-FWD shows.
#
# The table names the keys, "qwen4exp." shortened to ".", and a key of the file is one of
# them when the whole name is the same.  What lies behind the code of the program is kept
# short, since the constants and variables of every file move by a page when that code
# reaches the next one (this file, ztok.s and zzio.s together did, D90).
#
# The tokenizer has two such keys, and a table of its own (hp_ttab) that tok_init has
# compared before it reads the vocabulary (hp_tok): a file of another tokenizer would load,
# and texts would become other tokens than the model was trained on.
#
# The code and its constants lie in a section of their own, which the linker puts behind
# .text: the name of this file sorts before zk_*.s, and in .text it would move their
# kernels (see zenv.s on where code may lie).  No variables: the message is built on the
# stack.
.include "defs.inc"

.equ N_BLK, 41                      // as in model.s: the blocks, the draft block (40) among them
.equ HPK_INT, 1                     // kinds of entries of hp_tab; from HPK_F32 on the entry
.equ HPK_BLK, 2                     // holds the place of the engine's value in hp_dat
.equ HPK_F32, 3
.equ HPK_STR, 4
.equ HPK_A8, 5
.equ HPK_A64, 6

# An entry of hp_tab: the kind, three bytes of the kind, the name of the key, 0.  A name
# that begins with "." stands for "qwen4exp" and that name.  A 0 ends the table.
.macro HP_ENT kind, key, b0, b1=0, b2=0
    .byte \kind, \b0, \b1, \b2
    .asciz "\key"
.endm
# A whole number below 2^24.
.macro HP_INT key, want
    HP_ENT HPK_INT, "\key", (\want)&255, ((\want)>>8)&255, (\want)>>16
.endm
# An array with a whole number below 256 for each of the N_BLK blocks: lin for a block
# with linear attention, att for one with full attention (block i with i mod 4 = 3, and
# the draft block: the rule of model_init).
.macro HP_BLK key, lin, att
    HP_ENT HPK_BLK, "\key", \lin, \att
.endm
# The other kinds: at is the engine's value in hp_dat.  HPK_F32: a float32.  HPK_STR: a
# zero-terminated string.  HPK_A8: an array of whole numbers below 256, their number in a
# byte and then the numbers.  HPK_A64: an array of whole numbers of 64 bits, their number
# in a byte and then the distance (32 bits) from there to the numbers (in model.s).
.macro HP_AT kind, key, at
    HP_ENT \kind, "\key", \at-hp_dat
.endm

# Append one of the texts of this file's messages.

.section zcode,"ax",@progbits
hp_head:
    .skip 27                        // the texts of SAY are counted from here.  The head itself, which
# names the program, is nm_hphead's (zzname.s): 27 bytes were its
# size under the first name, and they stay (D107)
hp_is:
    .asciz " = "
hp_for:
    .asciz ", this engine is built for "
hp_with:
    .asciz " with "
hp_vals:
    .asciz " values"
hp_type:
    .asciz " of GGUF type "
hp_noread:
    .asciz ", a type this engine does not read for it"
hp_nan:
    .asciz "no finite number"
hp_size:
    .byte 1, 129, 2, 130, 4, 132, 0, 1, 0, 0, 8, 136 // bytes of the GGUF types 0 .. 11;
# 128 more: signed; 0: no whole number (7 is bool)
.balign 4
hp_dat:
hp_arch:
    .asciz "qwen4exp"
hp_eps:
    .float 1.0e-6                   // f_eps of model.s
hp_base:
    .float 1.0e7                    // f_theta of model.s is powf(1e7, -2/64)
hp_sect:
    .byte 4, 11, 11, 10, 0          // SPEC.md 10
hp_lay:
    .byte 1, 1                      // the PLE is in block 1
hp_tmod:
    .asciz "gpt2"                   // byte-level BPE (tok.s)
hp_tpre:
    .asciz "qwen4"                  // the expression of tok.s, whole words first
hp_mul:
    .byte 3
    .long ple_mul - .
hp_off:
    .byte 16
    .long ple_off - .
hp_voc:
    .byte 16
    .long ple_voc - .

hp_tab:
    HP_AT  HPK_STR, "general.architecture", hp_arch
    HP_INT ".block_count", N_BLK
    HP_INT ".nextn_predict_layers", 1 // the draft block is the last block
    HP_INT ".embedding_length", 2048 // D
    HP_INT ".embedding_length_per_layer_input", 128
    HP_INT ".full_attention_interval", 4
    HP_INT ".expert_count", 256
    HP_INT ".expert_used_count", 8
    HP_INT ".expert_feed_forward_length", 512
    HP_INT ".expert_shared_feed_forward_length", 512
    HP_INT ".attention.head_count", 16
    HP_INT ".attention.head_count_kv", 2
    HP_INT ".attention.key_length", 256
    HP_INT ".attention.value_length", 256
    HP_AT  HPK_F32, ".attention.layer_norm_rms_epsilon", hp_eps
    HP_BLK ".attention.recurrent_layers", 1, 0
    HP_BLK ".attention.compress_ratios", 0, 4
    HP_INT ".attention.indexer.head_count", 4
    HP_INT ".attention.indexer.key_length", 128
    HP_INT ".attention.indexer.top_k", 2048
    HP_INT ".rope.dimension_count", 64
    HP_AT  HPK_A8, ".rope.dimension_sections", hp_sect
    HP_AT  HPK_F32, ".rope.freq_base", hp_base
    HP_INT ".ssm.conv_kernel", 4
    HP_INT ".ssm.state_size", 128
    HP_INT ".ssm.group_count", 16
    HP_INT ".ssm.time_step_rank", 32
    HP_INT ".ssm.inner_size", 4096
    HP_INT ".hyper_connection.count", 4
    HP_INT ".hyper_connection.low_rank", 256
    HP_AT  HPK_A8, ".ple.layers", hp_lay
    HP_INT ".ple.ngram_size", 3
    HP_INT ".ple.heads_per_ngram", 8
    HP_INT ".ple.conv_kernel", 4
    HP_INT ".ple.eos_token_id", 248044 // PLE_EOS
    HP_AT  HPK_A64, ".ple.layer_multipliers", hp_mul
    HP_AT  HPK_A64, ".ple.head_offsets", hp_off
    HP_AT  HPK_A64, ".ple.head_vocab_sizes", hp_voc
    .byte 0
hp_ttab:
    HP_AT  HPK_STR, "tokenizer.ggml.model", hp_tmod
    HP_AT  HPK_STR, "tokenizer.ggml.pre", hp_tpre
    .byte 0
hp_ttab2:
                                    // of a file whose tokenizer.ggml.pre is in hp_pres
    HP_AT  HPK_STR, "tokenizer.ggml.model", hp_tmod
    .byte 0
hp_pres:
                                    // tokenizer.ggml.pre of the tokenizers of other models:
    .byte 5, TK_QWEN2               // its length, the kind, the name
    .ascii "qwen2"
    .byte 16, TK_QWEN2              // (DeepSeek-R1's distillations of Qwen) the same rules
    .ascii "deepseek-r1-qwen"
    .byte 6, TK_QWEN2               // (Megrez)
    .ascii "megrez"
    .byte 9, TK_LLAMA
    .ascii "llama-bpe"
    .byte 6, TK_LLAMA               // the same rules under two older names
    .ascii "llama3"
    .byte 8, TK_LLAMA
    .ascii "llama-v3"
    .byte 6, TK_TEKKEN
    .ascii "tekken"
    .byte 7, TK_TEKKEN              // (Pixtral) the same rules
    .ascii "pixtral"
    .byte 9, TK_SMAUG
    .ascii "smaug-bpe"
    .byte 6, TK_REFACT
    .ascii "refact"
    .byte 6, TK_REFACT              // (SmolLM2) the same rules
    .ascii "smollm"
    .byte 4, TK_SMAUG               // (Granite 4.0) the same rules under another name
    .ascii "dbrx"
    .byte 6, TK_QWEN35
    .ascii "qwen35"
    .byte 15, TK_GPT2               // (Granite 4.2) the expression of GPT-2
    .ascii "granite-docling"
    .byte 5, TK_GPT2                // the same rules
    .ascii "gpt-2"
    .byte 8, TK_GPT2                // (Trillion) and once more
    .ascii "trillion"
    .byte 8, TK_MINI                // (MiniCPM5)
    .ascii "minicpm5"
    .byte 7, TK_FALCON
    .ascii "falcon3"
    .byte 10, TK_SEED
    .ascii "seed-coder"
    .byte 0
hp_kpre:
    .asciz "tokenizer.ggml.pre"
hp_ktypes:
    .asciz "tokenizer.ggml.token_type"

.globl hp_check, hp_tok

# From model_init (model.s), in the place of its "push rbx", "push r12", "push r13".
# Compares the metadata with hp_tab, then goes on at model_init_go with the three
# registers pushed.  Keeps the callee-saved registers; clobbers the others, as model_init
# does.
.balign 4
hp_check:
    PUSH x30
    PUSH rbx                        // what the jump of model_init took the place of
    PUSH r12
    PUSH r13
    bl dn_check                     // (zzdense.s) another architecture: does not return
    LA rsi, hp_tab
    bl hp_cmp
    bl lossy_id                     // (zpark.s) -q enters the id of the weights
    bl few_start                    // (zzfew.s) and -e and -E
    b model_init_go

# From tok_init (tok.s), in the place of its first call of find_kv, whose input rsi is:
# compares the metadata with hp_ttab, then goes on as find_kv -> rax.
# Clobbers rax, rcx, rdx, rdi, r8, r9.
hp_tok:
    PUSH x30
    PUSH rsi
    LA rsi, hp_kpre                 // a tokenizer of another model: taken too, and tok.s is
    bl find_kv                      // told which (tk_kind, ztok.s)
    cbz rax, 3f
    ldr t0w, [rax, #K_TYPE]
    cmp t0w, #8
    b.ne 3f
    ldr r8, [rax, #K_VAL]           // length (u64), bytes
    LA rdi, hp_pres
1:  ldrb edx, [rdi]
    cbz edx, 3f
    ldr t0, [r8]
    cmp rdx, t0
    b.ne 2f
    add rsi, r8, #8
    mov ecx, edx
    add r9, rdi, #2
    mov t0, rdi
    mov rdi, r9
    mov r9, t0
    REPE_CMPSB
    mov rdi, r9
    b.ne 2f
    ldrb eax, [rdi, #1]
    LA t0, tk_kind
    str rax, [t0]
    bl tk_marks
    LA rsi, hp_ttab2
    b 4f
2:  add rdi, rdi, rdx
    add rdi, rdi, #2
    b 1b
3:  LA rsi, hp_ttab
4:  bl hp_cmp
    POP rsi
    POP x30
    b find_kv

# Where the file says of what kind its tokens are, for tk_whole (ztok.s) -> rax.
# Clobbers rsi, and as find_kv.
tk_marks:
    PUSH x30
    LA rsi, hp_ktypes
    bl find_kv
    cbz rax, 1f
    ldr t0w, [rax, #K_TYPE]         // an array of i32
    cmp t0w, #9
    b.ne 1f
    ldr rax, [rax, #K_VAL]
    ldr t0w, [rax]
    cmp t0w, #5
    b.ne 1f
    ldr rcx, [rax, #4]
    LA t0, tk_ntypes
    str rcx, [t0]
    add rax, rax, #12
    LA t0, tk_types
    str rax, [t0]
1:  POP x30
    ret

# rsi = hp_tab or hp_ttab.  Takes the metadata table of the loaded files (kvs, n_kvs of
# gguf.s): compares the value of every key in it that is in the table with the engine's
# and ends the program through die at the first that differs.  Keeps the callee-saved
# registers.
hp_cmp:
    PUSH x30
    PUSH rbx
    PUSH rbp
    PUSH r12
    PUSH r13
    PUSH r14
    PUSH r15
    PUSH rsi                        // [rsp+256] = the table
    sub sp, sp, #256                // the message: under 200 bytes
    LA rbx, kvs-(1<<K_SHIFT)        // rbx = an entry of the metadata table
    LA t0, n_kvs
    ldr r15, [t0]
    add r15, r15, #1
.Lnext:
    add rbx, rbx, #(1 << K_SHIFT)
    subs r15, r15, #1
    b.eq .Lpass
    ldr rcx, [rbx, #K_KLEN]         // rsi, rcx = the key
    ldr rsi, [rbx]
    cmp rcx, #9
    b.lo 1f
    LA t0, hp_arch                  // its first 8 bytes against "qwen4exp"
    ldr rax, [t0]
    ldr t0, [rsi]
    cmp rax, t0
    b.ne 1f
    ldrb t0w, [rsi, #8]
    cmp t0w, #'.'
    b.ne 1f
    add rsi, rsi, #8                // from the "." on, as the table has it
    sub rcx, rcx, #8
    b 2f
1:  cbz rcx, .Lnext
    ldrb t0w, [rsi]                 // (no key of the table)
    cmp t0w, #'.'
    b.eq .Lnext
2:  ldr rax, [sp, #256]             // rax = an entry of the table
3:  ldrb t0w, [rax]
    cbz t0w, .Lnext                 // a key the engine has no number for
    add r8, rax, #4                 // its name
    mov edx, #0
4:  cmp rdx, rcx
    b.eq 5f
    ldrb t0w, [rsi, rdx]
    bfi r9, t0, #0, #8
    uxtb t0w, r9d                   // (a 0 in the key is not the end of the name)
    cbz t0w, 6f
    uxtb t0w, r9d
    ldrb t1w, [r8, rdx]
    cmp t0w, t1w
    b.ne 6f
    add rdx, rdx, #1
    b 4b
5:  ldrb t0w, [r8, rdx]             // the key ends: does the name?
    cbz t0w, 3f
6:  ldrb t0w, [r8, rdx]             // to the next entry
    cmp t0w, #0
    add rdx, rdx, #1
    b.ne 6b
    add rax, r8, rdx
    b 3b
3:  ldr r12d, [rax]
    uxtb ebp, r12d                  // ebp = the kind
    lsr r12d, r12d, #8              // r12 = the engine's number, or where its value is
    cmp ebp, #HPK_F32
    b.lo 4f
    LA rax, hp_dat
    add r12, r12, rax
4:  mov rdi, sp                     // the message as far as the key
    bl nm_hphead                    // the head (zzname.s), in the place of SAY hp_head:
    ldr rsi, [rbx]
    ldr rcx, [rbx, #K_KLEN]
    REP_MOVSB
    ldr ecx, [rbx, #K_TYPE]         // ecx = the GGUF type of the value, rsi = the value
    ldr rsi, [rbx, #K_VAL]
    cmp ebp, #HPK_INT
    b.eq .Lint
    cmp ebp, #HPK_F32
    b.eq .Lf32
    cmp ebp, #HPK_STR
    b.eq .Lstr
    cmp ecx, #9                     // an array: the type of its elements (u32), their
    b.ne .Ltype                     // number (u64), the elements
    ldr ecx, [rsi]
    ldr r13, [rsi, #4]
    add rsi, rsi, #12
    mov r14d, #N_BLK                // r14 = the number of elements the engine has
    cmp ebp, #HPK_BLK
    b.eq 5f
    ldrb r14d, [r12]
    add r12, r12, #1
    cmp ebp, #HPK_A64
    b.ne 5f
    ldrsw rax, [r12]
    add r12, r12, rax               // r12 = the engine's elements
5:  cmp r13, r14
    b.ne .Lcount
    mov r13d, #0                    // r13 = element
.Lel:
    bl hp_int
    b.lo .Ltype
    cmp ebp, #HPK_A64
    b.eq 8f
    cmp ebp, #HPK_BLK
    b.ne 7f
    uxtb edx, r12d                  // a block with linear attention
    add r9d, r13d, #1
    tst r9d, #3
    b.eq 6f
    cmp r13d, #(N_BLK-1)
    b.ne 9f
6:  mov edx, r12d                   // one with full attention
    lsr edx, edx, #8
    b 9f
7:  ldrb edx, [r12, r13]
    b 9f
8:  ldr rdx, [r12, r13, lsl #3]
9:  cmp rax, rdx
    b.ne .Lelem
    add r13, r13, #1
    cmp r13, r14
    b.lo .Lel
    b .Lnext

.Lelem:
                                    // element r13 is rax, the engine has rdx
    mov r12, rax
    mov r14, rdx
    mov eax, #'['
    strb eax, [rdi], #1
    mov rax, r13
    bl hp_dec
    mov eax, #']'
    strb eax, [rdi], #1
    b 1f
.Lint:
    bl hp_int
    b.lo .Ltype
    cmp rax, r12
    b.eq .Lnext
    mov r14, r12
    mov r12, rax
1:  LA rbp, hp_num
.Lval:
                                    // the file has r12, the engine r14; rbp = the routine
    // SAY hp_is  // that writes such a value
    mov eax, #27
    bl hp_say
    mov rax, r12
    blr rbp
.Lwant:
    // SAY hp_for
    mov eax, #31
    bl hp_say
    mov rax, r14
    blr rbp
.Ldie:
    mov t0w, #10                    // a line feed and the end of the message
    strh t0w, [rdi]
    mov rsi, sp
    POP x30
    b die

.Lcount:
                                    // the array has r13 elements, the engine r14
    // SAY hp_with
    mov eax, #59
    bl hp_say
    mov rax, r13
    LA rbp, hp_dec
    blr rbp
    // SAY hp_vals
    mov eax, #66
    bl hp_say
    b .Lwant

.Ltype:
                                    // the value, or the elements of the array, have the
    mov r13d, ecx                   // type ecx, which is not one the engine reads here
    // SAY hp_type
    mov eax, #74
    bl hp_say
    mov eax, r13d
    bl hp_dec
    // SAY hp_noread
    mov eax, #89
    bl hp_say
    b .Ldie

.Lf32:
    cmp ecx, #6
    b.ne .Ltype
    ldr r14d, [r12]
    ldr r12d, [rsi]
    cmp r12d, r14d                  // the same bits
    b.eq .Lnext
    LA rbp, hp_flt
    b .Lval

.Lstr:
    cmp ecx, #8
    b.ne .Ltype
    ldr r13, [rsi]                  // the length of the file's string (u64), its bytes
    add r14, rsi, #8
    mov ecx, #0
1:  ldrb eax, [r12, rcx]            // a byte of the engine's, 0 at its end
    cmp rcx, r13
    b.hs 2f
    cbz eax, 3f
    ldrb t0w, [r14, rcx]
    cmp eax, t0w
    b.ne 3f
    add rcx, rcx, #1
    b 1b
2:
                                    // both end here
    cbz eax, .Lnext
3:
    // SAY hp_is
    mov eax, #27
    bl hp_say
    mov ecx, #48                    // of the file's string at most 48 bytes, and "?" for
    cmp r13, rcx                    // a byte that is no printable ASCII
    csel r13, rcx, r13, hi
    cbz r13, 6f
4:  ldrb t0w, [r14]
    bfi rax, t0, #0, #8
    add r14, r14, #1
    sub edx, eax, #32
    uxtb t0w, edx
    cmp t0w, #95
    b.lo 5f
    mov t0w, #'?'
    bfi rax, t0, #0, #8
5:  strb eax, [rdi], #1
    subs r13, r13, #1
    b.ne 4b
6:
    // SAY hp_for
    mov eax, #31
    bl hp_say
    mov rsi, r12
    bl hp_cat
    b .Ldie

.Lpass:
    add sp, sp, #272
    POP r15
    POP r14
    POP r13
    POP r12
    POP rbp
    POP rbx
    POP x30
    ret

# Append at rdi the zero-terminated text rsi, for hp_say the text of this file that
# begins al bytes behind hp_head.  -> rdi = at the 0 it wrote, rsi = behind the 0 of the
# text.  Clobbers rax (hp_cat: al only).
hp_say:
    LA rsi, hp_head
    add rsi, rsi, rax
.globl hp_cat                       // nm_hphead (zzname.s)
# The same with rsi given -> rdi, rsi.  Clobbers rax.
hp_cat:
    ldrb t0w, [rsi], #1
    bfi rax, t0, #0, #8
    strb eax, [rdi], #1
    uxtb t0w, eax
    cbnz t0w, hp_cat
    sub rdi, rdi, #1
    ret

# rax = a number -> its decimal digits at rdi, rdi = behind them.  hp_sdec takes the
# number as a signed one and writes "-" before a negative one; hp_num does so if r8d is
# not 0 (hp_int).  Clobbers rax, rcx, rdx, rsi.
hp_num:
    PUSH x30
    cbnz r8d, 199f
    POP x30
    b hp_dec
199:
hp_sdec:
    cmp rax, #0
    b.mi 199f
    POP x30
    b hp_dec
199:
    mov t0w, #'-'
    strb t0w, [rdi]
    add rdi, rdi, #1
    neg rax, rax
    POP x30
hp_dec:
    sub sp, sp, #32                 // the digits, the last one first: 20 at most
    mov ecx, #10
    mov esi, #0
1:  mov edx, #0
    udiv t0, rax, rcx
    msub rdx, t0, rcx, rax
    mov rax, t0
    add edx, edx, #'0'
    strb edx, [sp, rsi]
    add esi, esi, #1
    cbnz rax, 1b
2:  add t0, sp, rsi
    ldrb eax, [t0, #-1]
    strb eax, [rdi], #1
    subs esi, esi, #1
    b.ne 2b
    add sp, sp, #32
    ret

# rsi = a value of the GGUF type ecx -> rax = the number in 64 bits, rsi = behind the
# value, r8d = 1: the type is signed, CF clear; CF set and nothing read: the type is no
# whole number.  Keeps rcx; clobbers rdx, r9.
hp_int:
    cmp ecx, #11
    b.hi 3f
    LA rdx, hp_size
    ldrb edx, [rdx, rcx]
    mov r8d, #0
    mov eax, #0
    ubfx t0w, edx, #7, #1
    cmp wzr, t0w
    and edx, edx, #0xffffff7f
    b.hs 1f
    add r8d, r8d, #1
    add t0, rsi, rdx                // the sign in every bit
    ldrsb rax, [t0, #-1]
    asr rax, rax, #7
1:  cbz edx, 3f
    add rsi, rsi, rdx
    mov r9, rsi
2:  sub r9, r9, #1                  // byte by byte from the highest, so that nothing
    lsl rax, rax, #8                // behind the value is read
    ldrb t0w, [r9]
    bfi rax, t0, #0, #8
    subs edx, edx, #1
    b.ne 2b
    cmp xzr, xzr
    ret
3:  cmn xzr, xzr
    ret

# eax = the bits of a float32 -> its value at rdi as d.dddddddde and the power of ten
# (nine digits tell any two float32 apart), or 0, rdi = behind it.
# Clobbers rax, rcx, rdx, rsi, r9, xmm0 - xmm3.
hp_flt:
    PUSH x30
    mov edx, eax
    ubfx t0w, edx, #31, #1          // the sign goes out
    lsl edx, edx, #1
    cmp wzr, t0w
    b.hs 1f
    mov t0w, #'-'
    strb t0w, [rdi]
    add rdi, rdi, #1
1:  cbnz edx, 2f
    mov t0w, #'0'
    bfi rax, t0, #0, #8
    strb eax, [rdi], #1
    POP x30
    ret
2:  mov t0w, #0xff000000
    cmp edx, t0w
    b.lo 3f
    mov eax, #131
    POP x30
    b hp_say
3:  lsr edx, edx, #1
    fmov s0, edx
    fcvt d0, s0
    mov ecx, #10
    scvtf d1, ecx                   // 10
    movz eax, #0xe100
    movk eax, #0x5f5, lsl #16
    scvtf d2, eax                   // 1e8
    fmul d3, d2, d1                 // 1e9
    mov r9d, #8                     // r9d = the power of ten
4:  fcmp d0, d3                     // x * 10^(8 - r9d) into 1e8 <= .. < 1e9
    b.lt 5f
    fdiv d0, d0, d1
    add r9d, r9d, #1
    b 4b
5:  fcmp d0, d2
    b.ge 6f
    fmul d0, d0, d1
    sub r9d, r9d, #1
    b 5b
6:  F2I fcvtns, rax, d0, t0, t1     // the nine digits as a whole number, rounded
    movz t0w, #0xca00
    movk t0w, #0x3b9a, lsl #16
    cmp eax, t0w
    b.lo 7f
    movz eax, #0xe100
    movk eax, #0x5f5, lsl #16
    add r9d, r9d, #1
7:  add rdi, rdi, #1                // the digits one place on, then the first before
    bl hp_dec                       // the point
    ldrb eax, [rdi, #-9]
    strb eax, [rdi, #-10]
    mov t0w, #'.'
    strb t0w, [rdi, #-9]
    mov eax, #'e'
    strb eax, [rdi], #1
    sxtw rax, r9d
    b hp_sdec
