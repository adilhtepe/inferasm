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

.equ N_BLK, 41                      # as in model.s: the blocks, the draft block (40) among them
.equ HPK_INT, 1                     # kinds of entries of hp_tab; from HPK_F32 on the entry
.equ HPK_BLK, 2                     # holds the place of the engine's value in hp_dat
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
.macro SAY text
    mov al, \text-hp_head
    call hp_say
.endm

.section zcode,"ax",@progbits
hp_head:    .skip 27                # the texts of SAY are counted from here.  The head itself, which
                                    # names the program, is nm_hphead's (zzname.s): 27 bytes were its
                                    # size under the first name, and they stay (D107)
hp_is:      .asciz " = "
hp_for:     .asciz ", this engine is built for "
hp_with:    .asciz " with "
hp_vals:    .asciz " values"
hp_type:    .asciz " of GGUF type "
hp_noread:  .asciz ", a type this engine does not read for it"
hp_nan:     .asciz "no finite number"
hp_size:    .byte 1, 129, 2, 130, 4, 132, 0, 1, 0, 0, 8, 136   # bytes of the GGUF types 0 .. 11;
                                    # 128 more: signed; 0: no whole number (7 is bool)
hp_dat:
hp_arch:    .asciz "qwen4exp"
hp_eps:     .float 1.0e-6                       # f_eps of model.s
hp_base:    .float 1.0e7                        # f_theta of model.s is powf(1e7, -2/64)
hp_sect:    .byte 4, 11, 11, 10, 0              # SPEC.md 10
hp_lay:     .byte 1, 1                          # the PLE is in block 1
hp_tmod:    .asciz "gpt2"                       # byte-level BPE (tok.s)
hp_tpre:    .asciz "qwen4"                      # the expression of tok.s, whole words first
hp_mul:     .byte 3
            .long ple_mul - .
hp_off:     .byte 16
            .long ple_off - .
hp_voc:     .byte 16
            .long ple_voc - .

hp_tab:
    HP_AT  HPK_STR, "general.architecture", hp_arch
    HP_INT ".block_count", N_BLK
    HP_INT ".nextn_predict_layers", 1   # the draft block is the last block
    HP_INT ".embedding_length", 2048    # D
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
    HP_INT ".ple.eos_token_id", 248044  # PLE_EOS
    HP_AT  HPK_A64, ".ple.layer_multipliers", hp_mul
    HP_AT  HPK_A64, ".ple.head_offsets", hp_off
    HP_AT  HPK_A64, ".ple.head_vocab_sizes", hp_voc
    .byte 0
hp_ttab:
    HP_AT  HPK_STR, "tokenizer.ggml.model", hp_tmod
    HP_AT  HPK_STR, "tokenizer.ggml.pre", hp_tpre
    .byte 0
hp_ttab2:                               # of a file whose tokenizer.ggml.pre is in hp_pres
    HP_AT  HPK_STR, "tokenizer.ggml.model", hp_tmod
    .byte 0
hp_pres:                                # tokenizer.ggml.pre of the tokenizers of other models:
    .byte 5, TK_QWEN2                   # its length, the kind, the name
    .ascii "qwen2"
    .byte 16, TK_QWEN2                  # (DeepSeek-R1's distillations of Qwen) the same rules
    .ascii "deepseek-r1-qwen"
    .byte 6, TK_QWEN2                   # (Megrez)
    .ascii "megrez"
    .byte 9, TK_LLAMA
    .ascii "llama-bpe"
    .byte 6, TK_LLAMA                   # the same rules under two older names
    .ascii "llama3"
    .byte 8, TK_LLAMA
    .ascii "llama-v3"
    .byte 6, TK_TEKKEN
    .ascii "tekken"
    .byte 7, TK_TEKKEN                  # (Pixtral) the same rules
    .ascii "pixtral"
    .byte 9, TK_SMAUG
    .ascii "smaug-bpe"
    .byte 6, TK_REFACT
    .ascii "refact"
    .byte 6, TK_REFACT                  # (SmolLM2) the same rules
    .ascii "smollm"
    .byte 4, TK_SMAUG                   # (Granite 4.0) the same rules under another name
    .ascii "dbrx"
    .byte 6, TK_QWEN35
    .ascii "qwen35"
    .byte 15, TK_GPT2                   # (Granite 4.2) the expression of GPT-2
    .ascii "granite-docling"
    .byte 5, TK_GPT2                    # the same rules
    .ascii "gpt-2"
    .byte 8, TK_GPT2                    # (Trillion) and once more
    .ascii "trillion"
    .byte 8, TK_MINI                    # (MiniCPM5)
    .ascii "minicpm5"
    .byte 7, TK_FALCON
    .ascii "falcon3"
    .byte 10, TK_SEED
    .ascii "seed-coder"
    .byte 0
hp_kpre:    .asciz "tokenizer.ggml.pre"
hp_ktypes:  .asciz "tokenizer.ggml.token_type"

.globl hp_check, hp_tok

# From model_init (model.s), in the place of its "push rbx", "push r12", "push r13".
# Compares the metadata with hp_tab, then goes on at model_init_go with the three
# registers pushed.  Keeps the callee-saved registers; clobbers the others, as model_init
# does.
hp_check:
    push rbx                            # what the jump of model_init took the place of
    push r12
    push r13
    call dn_check                       # (zzdense.s) another architecture: does not return
    lea rsi, [rip+hp_tab]
    call hp_cmp
    call lossy_id                       # (zpark.s) -q enters the id of the weights
    call few_start                      # (zzfew.s) and -e and -E
    jmp model_init_go

# From tok_init (tok.s), in the place of its first call of find_kv, whose input rsi is:
# compares the metadata with hp_ttab, then goes on as find_kv -> rax.
# Clobbers rax, rcx, rdx, rdi, r8, r9.
hp_tok:
    push rsi
    lea rsi, [rip+hp_kpre]          # a tokenizer of another model: taken too, and tok.s is
    call find_kv                    # told which (tk_kind, ztok.s)
    test rax, rax
    jz 3f
    cmp dword ptr [rax+K_TYPE], 8
    jne 3f
    mov r8, [rax+K_VAL]             # length (u64), bytes
    lea rdi, [rip+hp_pres]
1:  movzx edx, byte ptr [rdi]
    test edx, edx
    jz 3f
    cmp rdx, [r8]
    jne 2f
    lea rsi, [r8+8]
    mov ecx, edx
    lea r9, [rdi+2]
    xchg rdi, r9
    repe cmpsb
    mov rdi, r9
    jne 2f
    movzx eax, byte ptr [rdi+1]
    mov [rip+tk_kind], rax
    call tk_marks
    lea rsi, [rip+hp_ttab2]
    jmp 4f
2:  lea rdi, [rdi+rdx+2]
    jmp 1b
3:  lea rsi, [rip+hp_ttab]
4:  call hp_cmp
    pop rsi
    jmp find_kv

# Where the file says of what kind its tokens are, for tk_whole (ztok.s) -> rax.
# Clobbers rsi, and as find_kv.
tk_marks:
    lea rsi, [rip+hp_ktypes]
    call find_kv
    test rax, rax
    jz 1f
    cmp dword ptr [rax+K_TYPE], 9   # an array of i32
    jne 1f
    mov rax, [rax+K_VAL]
    cmp dword ptr [rax], 5
    jne 1f
    mov rcx, [rax+4]
    mov [rip+tk_ntypes], rcx
    add rax, 12
    mov [rip+tk_types], rax
1:  ret

# rsi = hp_tab or hp_ttab.  Takes the metadata table of the loaded files (kvs, n_kvs of
# gguf.s): compares the value of every key in it that is in the table with the engine's
# and ends the program through die at the first that differs.  Keeps the callee-saved
# registers.
hp_cmp:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    push rsi                            # [rsp+256] = the table
    sub rsp, 256                        # the message: under 200 bytes
    lea rbx, [rip+kvs-(1<<K_SHIFT)]     # rbx = an entry of the metadata table
    mov r15, [rip+n_kvs]
    inc r15
.Lnext:
    add rbx, 1 << K_SHIFT
    dec r15
    jz .Lpass
    mov rcx, [rbx+K_KLEN]               # rsi, rcx = the key
    mov rsi, [rbx+K_KEY]
    cmp rcx, 9
    jb 1f
    mov rax, [rip+hp_arch]              # its first 8 bytes against "qwen4exp"
    cmp rax, [rsi]
    jne 1f
    cmp byte ptr [rsi+8], '.'
    jne 1f
    add rsi, 8                          # from the "." on, as the table has it
    sub rcx, 8
    jmp 2f
1:  test rcx, rcx
    jz .Lnext
    cmp byte ptr [rsi], '.'             # (no key of the table)
    je .Lnext
2:  mov rax, [rsp+256]                  # rax = an entry of the table
3:  cmp byte ptr [rax], 0
    je .Lnext                           # a key the engine has no number for
    lea r8, [rax+4]                     # its name
    xor edx, edx
4:  cmp rdx, rcx
    je 5f
    mov r9b, [rsi+rdx]
    test r9b, r9b                       # (a 0 in the key is not the end of the name)
    jz 6f
    cmp r9b, [r8+rdx]
    jne 6f
    inc rdx
    jmp 4b
5:  cmp byte ptr [r8+rdx], 0            # the key ends: does the name?
    je 3f
6:  cmp byte ptr [r8+rdx], 0            # to the next entry
    lea rdx, [rdx+1]
    jne 6b
    lea rax, [r8+rdx]
    jmp 3b
3:  mov r12d, [rax]
    movzx ebp, r12b                     # ebp = the kind
    shr r12d, 8                         # r12 = the engine's number, or where its value is
    cmp ebp, HPK_F32
    jb 4f
    lea rax, [rip+hp_dat]
    add r12, rax
4:  mov rdi, rsp                        # the message as far as the key
    call nm_hphead                      # the head (zzname.s), in the place of SAY hp_head:
    .byte 0x66, 0x90                    # 7 bytes as before
    mov rsi, [rbx+K_KEY]
    mov rcx, [rbx+K_KLEN]
    rep movsb
    mov ecx, [rbx+K_TYPE]               # ecx = the GGUF type of the value, rsi = the value
    mov rsi, [rbx+K_VAL]
    cmp ebp, HPK_INT
    je .Lint
    cmp ebp, HPK_F32
    je .Lf32
    cmp ebp, HPK_STR
    je .Lstr
    cmp ecx, 9                          # an array: the type of its elements (u32), their
    jne .Ltype                          # number (u64), the elements
    mov ecx, [rsi]
    mov r13, [rsi+4]
    add rsi, 12
    mov r14d, N_BLK                     # r14 = the number of elements the engine has
    cmp ebp, HPK_BLK
    je 5f
    movzx r14d, byte ptr [r12]
    inc r12
    cmp ebp, HPK_A64
    jne 5f
    movsxd rax, dword ptr [r12]
    add r12, rax                        # r12 = the engine's elements
5:  cmp r13, r14
    jne .Lcount
    xor r13d, r13d                      # r13 = element
.Lel:
    call hp_int
    jc .Ltype
    cmp ebp, HPK_A64
    je 8f
    cmp ebp, HPK_BLK
    jne 7f
    movzx edx, r12b                     # a block with linear attention
    lea r9d, [r13+1]
    test r9d, 3
    jz 6f
    cmp r13d, N_BLK-1
    jne 9f
6:  mov edx, r12d                       # one with full attention
    shr edx, 8
    jmp 9f
7:  movzx edx, byte ptr [r12+r13]
    jmp 9f
8:  mov rdx, [r12+r13*8]
9:  cmp rax, rdx
    jne .Lelem
    inc r13
    cmp r13, r14
    jb .Lel
    jmp .Lnext

.Lelem:                                 # element r13 is rax, the engine has rdx
    mov r12, rax
    mov r14, rdx
    mov al, '['
    stosb
    mov rax, r13
    call hp_dec
    mov al, ']'
    stosb
    jmp 1f
.Lint:
    call hp_int
    jc .Ltype
    cmp rax, r12
    je .Lnext
    mov r14, r12
    mov r12, rax
1:  lea rbp, [rip+hp_num]
.Lval:                                  # the file has r12, the engine r14; rbp = the routine
    SAY hp_is                           # that writes such a value
    mov rax, r12
    call rbp
.Lwant:
    SAY hp_for
    mov rax, r14
    call rbp
.Ldie:
    mov word ptr [rdi], 10              # a line feed and the end of the message
    mov rsi, rsp
    jmp die

.Lcount:                                # the array has r13 elements, the engine r14
    SAY hp_with
    mov rax, r13
    lea rbp, [rip+hp_dec]
    call rbp
    SAY hp_vals
    jmp .Lwant

.Ltype:                                 # the value, or the elements of the array, have the
    mov r13d, ecx                       # type ecx, which is not one the engine reads here
    SAY hp_type
    mov eax, r13d
    call hp_dec
    SAY hp_noread
    jmp .Ldie

.Lf32:
    cmp ecx, 6
    jne .Ltype
    mov r14d, [r12]
    mov r12d, [rsi]
    cmp r12d, r14d                      # the same bits
    je .Lnext
    lea rbp, [rip+hp_flt]
    jmp .Lval

.Lstr:
    cmp ecx, 8
    jne .Ltype
    mov r13, [rsi]                      # the length of the file's string (u64), its bytes
    lea r14, [rsi+8]
    xor ecx, ecx
1:  movzx eax, byte ptr [r12+rcx]       # a byte of the engine's, 0 at its end
    cmp rcx, r13
    jae 2f
    test eax, eax
    jz 3f
    cmp al, [r14+rcx]
    jne 3f
    inc rcx
    jmp 1b
2:  test eax, eax                       # both end here
    jz .Lnext
3:  SAY hp_is
    mov ecx, 48                         # of the file's string at most 48 bytes, and "?" for
    cmp r13, rcx                        # a byte that is no printable ASCII
    cmova r13, rcx
    test r13, r13
    jz 6f
4:  mov al, [r14]
    inc r14
    lea edx, [rax-32]
    cmp dl, 95
    jb 5f
    mov al, '?'
5:  stosb
    dec r13
    jnz 4b
6:  SAY hp_for
    mov rsi, r12
    call hp_cat
    jmp .Ldie

.Lpass:
    add rsp, 256+8
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

# Append at rdi the zero-terminated text rsi, for hp_say the text of this file that
# begins al bytes behind hp_head.  -> rdi = at the 0 it wrote, rsi = behind the 0 of the
# text.  Clobbers rax (hp_cat: al only).
hp_say:
    movzx eax, al
    lea rsi, [rip+hp_head]
    add rsi, rax
.globl hp_cat                       # nm_hphead (zzname.s)
# The same with rsi given -> rdi, rsi.  Clobbers rax.
hp_cat:
    lodsb
    stosb
    test al, al
    jnz hp_cat
    dec rdi
    ret

# rax = a number -> its decimal digits at rdi, rdi = behind them.  hp_sdec takes the
# number as a signed one and writes "-" before a negative one; hp_num does so if r8d is
# not 0 (hp_int).  Clobbers rax, rcx, rdx, rsi.
hp_num:
    test r8d, r8d
    jz hp_dec
hp_sdec:
    test rax, rax
    jns hp_dec
    mov byte ptr [rdi], '-'
    inc rdi
    neg rax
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

# rsi = a value of the GGUF type ecx -> rax = the number in 64 bits, rsi = behind the
# value, r8d = 1: the type is signed, CF clear; CF set and nothing read: the type is no
# whole number.  Keeps rcx; clobbers rdx, r9.
hp_int:
    cmp ecx, 11
    ja 3f
    lea rdx, [rip+hp_size]
    movzx edx, byte ptr [rdx+rcx]
    xor r8d, r8d
    xor eax, eax
    btr edx, 7
    jnc 1f
    inc r8d
    movsx rax, byte ptr [rsi+rdx-1]     # the sign in every bit
    sar rax, 7
1:  test edx, edx
    jz 3f
    add rsi, rdx
    mov r9, rsi
2:  dec r9                              # byte by byte from the highest, so that nothing
    shl rax, 8                          # behind the value is read
    mov al, [r9]
    dec edx
    jnz 2b
    clc
    ret
3:  stc
    ret

# eax = the bits of a float32 -> its value at rdi as d.dddddddde and the power of ten
# (nine digits tell any two float32 apart), or 0, rdi = behind it.
# Clobbers rax, rcx, rdx, rsi, r9, xmm0 - xmm3.
hp_flt:
    mov edx, eax
    shl edx, 1                          # the sign goes out
    jnc 1f
    mov byte ptr [rdi], '-'
    lea rdi, [rdi+1]
1:  jnz 2f
    mov al, '0'
    stosb
    ret
2:  cmp edx, 0xff000000
    jb 3f
    mov al, hp_nan-hp_head
    jmp hp_say
3:  shr edx, 1
    vmovd xmm0, edx
    vcvtss2sd xmm0, xmm0, xmm0
    mov ecx, 10
    vcvtsi2sd xmm1, xmm1, ecx           # 10
    mov eax, 100000000
    vcvtsi2sd xmm2, xmm2, eax           # 1e8
    vmulsd xmm3, xmm2, xmm1             # 1e9
    mov r9d, 8                          # r9d = the power of ten
4:  vucomisd xmm0, xmm3                 # x * 10^(8 - r9d) into 1e8 <= .. < 1e9
    jb 5f
    vdivsd xmm0, xmm0, xmm1
    inc r9d
    jmp 4b
5:  vucomisd xmm0, xmm2
    jae 6f
    vmulsd xmm0, xmm0, xmm1
    dec r9d
    jmp 5b
6:  vcvtsd2si rax, xmm0                 # the nine digits as a whole number, rounded
    cmp eax, 1000000000
    jb 7f
    mov eax, 100000000
    inc r9d
7:  inc rdi                             # the digits one place on, then the first before
    call hp_dec                         # the point
    mov al, [rdi-9]
    mov [rdi-10], al
    mov byte ptr [rdi-9], '.'
    mov al, 'e'
    stosb
    movsxd rax, r9d
    jmp hp_sdec
