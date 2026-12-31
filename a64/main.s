# AArch64.  Written by tools/a64/port.py from src/main.s: a change belongs there, or
# in tools/a64/hand/ (docs/arm64.md).  The registers have the names of a64/defs.inc.
#
# inferasm entry point.
# inferasm list <files...>                     print the tensor table
# inferasm dequant <tensor> <max> <files...>   write the first <max> elements as raw f32
# inferasm test-linear <tensor> <files...>     write W x as raw f32, x[i] = ((37 i) mod 101 - 50) / 50
# inferasm fwd <dump|-> <ids> <files...>     run the tokens (comma-separated ids) through the
# model, print the argmax of the logits per position;
# with a dump file, write the intermediate vectors
# inferasm fwd-route <dump|-> <ids> <experts> <files...>
# test hook: as fwd, with the experts of every block
# taken from a file (tests/fwd_route.py)
# inferasm test-exp                            write exp(x) as raw f32 for x = -90, -89.99, .. 90
# inferasm test-math <file>                    the functions of math2.s and vec.s on the floats of a file
# `env` and `version` are zenv.s and zver.s; the numbers of the commands are looked at in znum.s first.
.include "defs.inc"

.section .rodata
    MSG_IN
s_usage:
    .ascii "usage: inferasm [-t <threads>] [--lora <adapter.gguf> ...] <command>; commands:\n       inferasm list <model.gguf> [<second split file>]\n"
    .ascii "       inferasm dequant <tensor> <max elements> <model.gguf> [<second split file>]\n"
    .ascii "       inferasm fwd <dump file or -> <id,id,...> <model.gguf> [<second split file>]\n"
    .ascii "       inferasm test-linear <tensor> <model.gguf> [<second split file>]\n"
    .ascii "       inferasm [--lora-scaled <adapter.gguf> <scale>] <command>\n"
    .asciz "       inferasm test-exp\n"
    MSG_OUT 7
s_lora:
    .asciz "--lora"
s_lora_scaled:
    .asciz "--lora-scaled"
s_list:
    .asciz "list"
s_dequant:
    .asciz "dequant"
s_tlinear:
    .asciz "test-linear"
s_tlinear_at:
    .asciz "test-linear-at"
s_tlookup:
    .asciz "test-lookup"
s_texp:
    .asciz "test-exp"
s_tpool:
    .asciz "test-pool"
s_benchmv:
    .asciz "bench-mv"
pn0:
    .asciz "Mcycles: hc "
pn1:
    .asciz " lin "
pn2:
    .asciz " att "
pn3:
    .asciz " ffn "
pn4:
    .asciz " head "
pn5:
    .asciz " ple "
pn6:
    .asciz " (matvec "
pn7:
    .asciz ") total "
.balign 8
pn8:
    .asciz " in-jobs "
pn9:
    .asciz " waiting-for-others "
prof_names:
    .quad pn0, pn1, pn2, pn3, pn4, pn5, pn6, pn7, pn8, pn9
s_type:
    .asciz "type "
s_mcyc:
    .asciz ": Mcycles "
s_mb:
    .asciz " MB "
s_calls:
    .asciz " calls "
s_tokenize:
    .asciz "tokenize"
s_serve:
    .asciz "serve"
s_gen:
    .asciz "gen"
    NAMED s_mtp1, "inferasm: draft block from "
s_nl:
    .asciz "\n"
    NAMED e_mtp_missing, "inferasm: the file of -M lacks a tensor of the draft block (blk.40)\n"
    NAMED e_mtp_shape, "inferasm: a tensor of the draft block in the file of -M has another shape\n"
s_gen2:
    .asciz "gen2"
s_gen2s:
    .asciz "gen2s"
s_seqa:
    .asciz "A: "
s_seqb:
    .asciz "B: "
s_render:
    .asciz "render"
s_toolcall:
    .asciz "toolcall"
s_state:
    .asciz "state "
s_secjobs:
    .asciz "in jobs (hc lin att ffn head ple rest): "
s_drafts:
    .asciz "drafts "
s_accepted:
    .asciz " accepted "
s_fwd:
    .asciz "fwd"
s_fwdr:
    .asciz "fwd-route"
s_pos:
    .asciz "pos "
s_argmax:
    .asciz ": argmax "
.balign 4
f_50:
    .float 50.0
f_step:
    .float 0.01
f_m90:
    .float -90.0
    NAMED e_notensor, "inferasm: no tensor of that name\n"
# The constants of the test commands that came with D89 stand here, at the end, and the
# constants of this file fill a whole page more than they did before: the constants of
# the files behind it lie where they lay in their pages (docs/agent-engineering.md).
# What is added to them comes out of the .skip that ends them.
    NAMED s_usage_tm, "       inferasm test-math <file of f32>\n"
s_tmath:
    .asciz "test-math"
    MSG_IN
s_nomulti:
    .ascii "inferasm: these rows have no kernel for several activations\n"
.equ s_nomulti_n, . - s_nomulti
    MSG_OUT
# The usage text is written in three pieces: s_usage, these lines, and the line of
# test-math, which stays its last.  Every command and every option of docs/usage.md is
# named (tests/args_check.py compares).
    MSG_IN
s_usage_2:
    .ascii "       inferasm env (without options)\n"
    .ascii "       inferasm version (without options)\n"
    .ascii "       inferasm serve <port> <model.gguf> [<second split file>]\n"
    .ascii "       inferasm tokenize <text> <model.gguf> [<second split file>]\n"
    .ascii "       inferasm gen <new tokens> <text> <model.gguf> [<second split file>]\n"
    .ascii "       inferasm gen2 <new tokens> <text A> <text B> <model.gguf> [<second split file>]\n"
    .ascii "       inferasm gen2s <new tokens> <text A> <text B> <model.gguf> [<second split file>]\n"
    .ascii "       inferasm fwd-route <dump file or -> <id,id,...> <file of experts> <model.gguf> [<second split file>]\n"
    .ascii "       inferasm render <request file> <model.gguf> [<second split file>]\n"
    .ascii "       inferasm toolcall <request file> <text file> <model.gguf> [<second split file>]\n"
    .ascii "       inferasm bench-mv <tensor> <rounds> <model.gguf> [<second split file>]\n"
    .ascii "       inferasm test-linear-at <tensor> <first row> <rows> <model.gguf> [<second split file>]\n"
    .ascii "       inferasm test-lookup <tensor> <row> <model.gguf> [<second split file>]\n"
    .ascii "       inferasm [-b <tokens per batch, 1 to 128>] [-s <drafts per round, auto, gain, code or hermes>] [-q <6, 5 or 4>] [-e <experts a token, 1 to 8>] [-E <1 to 64>] [-l] <command>\n"
    .ascii "       inferasm [-k <file>] [-c <kept conversations, 1 to 16>] [-K <seconds>] [-M <draft block.gguf>] [-F <file of token ids>] [-L <directory>] <command>\n"
    .asciz "       inferasm [-P] [-w] [-G] <command>; the options in any order, each once (--lora, --lora-scaled: eight in all)\n"
    MSG_OUT 16
    NAMED e_port, "inferasm: the port of serve must be a number from 1 to 65535\n"
# The options of two characters, as _start reads them.  An entry: the name, the kind, for
# a number its lowest and its highest value, the variable the option sets (0: the count of
# threads, which stays in a register).  The place in the table is the option's bit in the
# set of those read; -t is the first.
.equ O_NAME, 0
.equ O_KIND, 2
.equ O_MIN, 3
.equ O_MAX, 4
.equ O_VAR, 8
.equ O_SIZE, 16
.equ OK_FLAG, 0                     // no value: the variable becomes 1
.equ OK_PATH, 1                     // a word: the variable gets its address
.equ OK_NUM, 2                      // a number from O_MIN to O_MAX: the variable gets it
.equ OK_SPEC, 3                     // -s: a number, auto, gain, code or hermes
.equ O_T, 0
.macro option name, kind, min, max, var
    .ascii "\name"
    .byte \kind, \min
    .long \max
    .quad \var
.endm
opt_tab:
    option "-t", OK_NUM, 0, 0xffffffff, 0 // threads (thread.s: 1 to 48)
    option "-b", OK_NUM, 1, TMAX, batch_n // tokens per batch: fwd collects their ids in batch_ids
    option "-s", OK_SPEC, 0, 0, 0   // speculative decoding
    option "-q", OK_NUM, 4, 6, lossy_bits // lossy, fewer bits for the Q8_0 tensors
    option "-l", OK_FLAG, 0, 0, dump_logits_only // dump files hold the logits only
    option "-k", OK_PATH, 0, 0, keep_path // the server's kept conversations outlive it
    option "-c", OK_NUM, 1, N_PARK, n_park // the most conversations kept besides the current one (zpark.s)
    option "-K", OK_NUM, 0, 2147483, keep_secs // and are written when it was idle that many seconds (http.s gives poll the time in milliseconds, 31 bits)
    option "-M", OK_PATH, 0, 0, mtp_path // the draft block (blk.40) from that file
    option "-F", OK_PATH, 0, 0, mtp_list // token ids the draft head covers first
    option "-L", OK_PATH, 0, 0, req_dir // every chat request is saved to that directory
    option "-P", OK_FLAG, 0, 0, tab_mem // the lookup tables in private memory too
    option "-w", OK_FLAG, 0, 0, lock_on // the weights stay in memory (zzlock.s)
    option "-G", OK_FLAG, 0, 0, smp_plain // the sampler without its short cuts (tests)
    option "-e", OK_NUM, 1, 8, few_e // lossy, fewer experts a token (zzfew.s)
    option "-E", OK_NUM, 1, 64, few_ref // and the experts their weights are divided by
.equ O_N, (. - opt_tab) / O_SIZE
    .skip 2294, 0

.bss
.lcomm batch_ids, TMAX*4
.globl batch_n                      // zzdense.s
.lcomm batch_n, 8
.lcomm test_first, 8
.lcomm test_count, 8

.bss
.lcomm mtp_path, 8                  // -M: file of the draft block, or 0
.globl mtp_list
.lcomm mtp_list, 8                  // -F: file of token ids for the draft head, or 0
.globl req_dir
.lcomm req_dir, 8                   // -L: directory each chat request is saved to, or 0
.text
.globl _start
_start:
    ldr rbx, [sp]                   // argc
    add rbp, sp, #8                 // argv
    cmp rbx, #2
    b.lo .Lusage
    mov t0, #1
    adrp t1, batch_n
    str t0, [t1, :lo12:batch_n]
    mov r14d, #24                   // threads: one per core of this server
    mov r13d, #0                    // the options read so far, a bit each
# The options stand before the command, in any order, each at most once; --lora and
# --lora-scaled as often as there are adapters.  The first word that is no option is
# the command.  An option always has a word after it (its value, or the command), so
# the word read next exists.  The options of two characters are those of opt_tab.
.Lopt:
    ldr rsi, [rbp, #8]
    ldrh eax, [rsi]
    LA rdi, opt_tab
    mov ecx, #0
1:  ldrh t0w, [rdi]
    cmp eax, t0w
    b.eq 2f
    add rdi, rdi, #O_SIZE
    add ecx, ecx, #1
    cmp ecx, #O_N
    b.lo 1b
    b .Lopt_lora
2:  ldrb t0w, [rsi, #2]             // a longer word that begins like an option is none
    cbnz t0w, .Lopt_lora
    lsr t0w, r13d, ecx              // an option a second time
    and t0w, t0w, #1
    cmp wzr, t0w
    mov t1w, #1
    lsl t1w, t1w, ecx
    orr r13d, r13d, t1w
    b.lo .Lusage
    ldr r8, [rdi, #O_VAR]
    ldrb edx, [rdi, #O_KIND]
    cbnz edx, 3f
    cmp rbx, #3                     // (a command has to follow)
    b.lo .Lusage
    mov t0, #1
    str t0, [r8]
    add rbp, rbp, #8
    sub rbx, rbx, #1
    b .Lopt
3:  cmp rbx, #4                     // (a value and a command have to follow)
    b.lo .Lusage
    add rbp, rbp, #16               // drop the option from the argument list
    sub rbx, rbx, #2
    ldr rsi, [rbp]                  // its value
    cmp edx, #OK_PATH
    b.ne 4f
    str rsi, [r8]
    b .Lopt
4:  cmp edx, #OK_SPEC
    b.eq .Lopt_s
    bl opt_num                      // a number within the limits of the entry
    b.lo .Lusage
    ldrb ecx, [rdi, #O_MIN]
    cmp rax, rcx
    b.lo .Lusage
    ldr ecx, [rdi, #O_MAX]
    cmp rax, rcx
    b.hi .Lusage
    cbz r8, 5f
    str rax, [r8]
    b .Lopt
5:  mov r14, rax                    // -t has no variable: pool_init gets the count, and says
    LA rax, env_tstr                // what a count may be.  The "-t n" that env_start puts in
    ldr t0, [rbp]                   // front of a line that does not begin with -t (zenv.s) is
    cmp t0, rax
    b.ne .Lopt                      // not an option of the line: the line may still have -t
    and r13d, r13d, #0xfffffffe
    b .Lopt
.Lopt_s:
                                    // -s, rsi = its value
    ldr t0w, [rsi]                  // "-s auto": the drafting thresholds follow the running
    movz t1w, #0x7561
    movk t1w, #0x6f74, lsl #16
    cmp t0w, t1w
    b.ne 32f                        // acceptance (gen.s, policy_auto)
    ldrb t0w, [rsi, #4]
    cbnz t0w, 32f
    mov t0w, #1
    adrp t1, sp_mode
    str t0w, [t1, :lo12:sp_mode]
    b .Lopt
32: ldr t0w, [rsi]                  // -s hermes, like code with a greedy chat default
    movz t1w, #0x6568
    movk t1w, #0x6d72, lsl #16
    cmp t0w, t1w
    b.ne .Lcheck_code
    ldrh t0w, [rsi, #4]
    mov t1w, #0x7365
    cmp t0w, t1w
    b.ne 36f
    ldrb t0w, [rsi, #6]
    cbnz t0w, 36f
    mov t0w, #2
    adrp t1, gn_code
    str t0w, [t1, :lo12:gn_code]
    b .Lgain_common
.Lcheck_code:
    ldr t0w, [rsi]                  // "-s code": LoRA greedy code generation
    movz t1w, #0x6f63
    movk t1w, #0x6564, lsl #16
    cmp t0w, t1w
    b.ne .Lgain_default
    ldrb t0w, [rsi, #4]
    cbnz t0w, 36f
    mov t0w, #1
    adrp t1, gn_code
    str t0w, [t1, :lo12:gn_code]
    b .Lgain_common
.Lgain_default:
    ldr t0w, [rsi]                  // "-s gain": drafts by what they are expected to gain (gen.s, gn_hook)
    movz t1w, #0x6167
    movk t1w, #0x6e69, lsl #16
    cmp t0w, t1w
    b.ne 36f
    ldrb t0w, [rsi, #4]
    cbnz t0w, 36f
.Lgain_common:
    mov t0w, #2
    adrp t1, sp_mode
    str t0w, [t1, :lo12:sp_mode]
    mov t0w, #0xbf800000            // no pause
    adrp t1, sp_low
    str t0w, [t1, :lo12:sp_low]
    b .Lopt
36: bl opt_num
    b.lo .Lusage
    adrp t0, spec_on                // "-s 0": no speculative decoding
    str rax, [t0, :lo12:spec_on]
    cbz rax, .Lopt
    cmp rax, #4                     // -s 4: four drafts with thresholds of their own
    b.ne 33f
    bl sp_four
    b .Lopt
33: cmp rax, #3
    b.ls 30f
    mov eax, #3
30: adrp t0, sp_depth               // -s N: at most N drafts per round
    str rax, [t0, :lo12:sp_depth]
    b .Lopt
.Lopt_lora:
    ldr rsi, [rbp, #8]
    LA rdi, s_lora
    bl str_eq
    b.ne 68f
    cmp rbx, #4
    b.lo .Lusage
    ldr rdi, [rbp, #16]
    mov eax, #0x3f800000
    fmov s0, eax
    bl lora_register
    add rbp, rbp, #16
    sub rbx, rbx, #2
    b .Lopt
68: ldr rsi, [rbp, #8]
    LA rdi, s_lora_scaled
    bl str_eq
    b.ne 67f
    cmp rbx, #5
    b.lo .Lusage
    ldr rsi, [rbp, #24]
    bl js_valid
    cmp eax, #3
    b.ne .Lusage
    ldr rsi, [rbp, #24]
    bl js_ws
    bl js_num
    fcvt s0, d0
    fmov eax, s0
    and eax, eax, #0x7fffffff
    mov t0w, #0x7f800000
    cmp eax, t0w
    b.hs .Lusage
    ldr rdi, [rbp, #16]
    bl lora_register
    add rbp, rbp, #24
    sub rbx, rbx, #3
    b .Lopt
67: mov rdi, r14
    bl pool_init
    ldr rsi, [rbp, #8]
    LA rdi, s_texp
    bl str_eq
    b.eq .Lcmd_texp
    ldr rsi, [rbp, #8]
    LA rdi, s_tpool
    bl str_eq
    b.eq pool_test
    cmp rbx, #3
    b.lo .Lusage
    bl cmd_nums                     // the numbers of the commands (znum.s): the usage text for
    b.lo .Lusage                    // a word that is none; they are read again below
    ldr rsi, [rbp, #8]
    LA rdi, s_list
    bl str_eq
    b.eq .Lcmd_list
    ldr rsi, [rbp, #8]
    LA rdi, s_dequant
    bl str_eq
    b.eq .Lcmd_dequant
    ldr rsi, [rbp, #8]
    LA rdi, s_tlinear
    bl str_eq
    b.eq .Lcmd_tlinear
    ldr rsi, [rbp, #8]
    LA rdi, s_tlinear_at
    bl str_eq
    b.eq .Lcmd_tlinear_at
    ldr rsi, [rbp, #8]
    LA rdi, s_tlookup
    bl str_eq
    b.eq .Lcmd_tlookup
    ldr rsi, [rbp, #8]
    LA rdi, s_tmath
    bl str_eq
    b.eq .Lcmd_tmath
    ldr rsi, [rbp, #8]
    LA rdi, s_benchmv
    bl str_eq
    b.eq .Lcmd_benchmv
    ldr rsi, [rbp, #8]
    LA rdi, s_fwd
    bl str_eq
    b.eq .Lcmd_fwd
    ldr rsi, [rbp, #8]
    LA rdi, s_fwdr
    bl str_eq
    b.eq .Lcmd_fwdr
    ldr rsi, [rbp, #8]
    LA rdi, s_tokenize
    bl str_eq
    b.eq .Lcmd_tokenize
    ldr rsi, [rbp, #8]
    LA rdi, s_serve
    bl str_eq
    b.eq .Lcmd_serve
    ldr rsi, [rbp, #8]
    LA rdi, s_gen2
    bl str_eq
    b.eq .Lcmd_gen2
    ldr rsi, [rbp, #8]
    LA rdi, s_gen2s
    bl str_eq
    b.eq .Lcmd_gen2s
    ldr rsi, [rbp, #8]
    LA rdi, s_gen
    bl str_eq
    b.eq .Lcmd_gen
    ldr rsi, [rbp, #8]
    LA rdi, s_render
    bl str_eq
    b.eq .Lcmd_render
    ldr rsi, [rbp, #8]
    bl sy_cmd                       // lea rdi, [rip+s_toolcall]; or the command decide (zzsys.s)
    bl str_eq
    b.eq .Lcmd_toolcall
.Lusage:
    bl out_flush
    LA rsi, s_usage                 // (the text stands in three pieces: see the end of the
    bl err_cstr                     // constants)
    LA rsi, s_usage_2
    bl err_cstr
    bl sy_usage                     // lea rsi, [rip+s_usage_tm], behind the line of decide (zzsys.s)
    b die
.Lport:
    LA rsi, e_port
    b die

# rsi = a word -> rax = the number it is, in decimal, and the carry flag clear; the carry
# flag set when the word is empty, has a character that is no digit, or is a number that
# does not fit in 64 bits.  Clobbers rcx, rdx, rsi.
.globl opt_num                      // (znum.s)
.globl load_files, read_text, s_toolcall, s_usage_tm, err_cstr // zzsys.s
opt_num:
    mov eax, #0
    ldrb t0w, [rsi]                 // (carry: the word is empty)
    cmp t0w, #1
    b.lo 3f
1:  ldrb ecx, [rsi]
    sub ecx, ecx, #'0'
    cmp ecx, #9
    b.hi 2f
    mov edx, #10
    umulh t0, rax, rdx
    mul rax, rax, rdx
    mov rdx, t0
    cmp xzr, t0
    b.lo 3f
    adds rax, rax, rcx
    cset t0, hs
    cmp xzr, t0
    b.lo 3f
    add rsi, rsi, #1
    b 1b
2:  ldrb t0w, [rsi]                 // the end of the word (no carry), or another character
    cmp t0w, #0
    b.eq 3f
    cmn xzr, xzr
3:  ret

.Lcmd_serve:
                                    // inferasm serve <port> <files...>
    cmp rbx, #4
    b.lo .Lusage
    ldr rsi, [rbp, #16]             // the port, before the files are loaded: 1 .. 65535 (the
    bl opt_num                      // socket address has 16 bits for it, and 0 would leave
    b.lo .Lport                     // the choice to the system)
    sub rax, rax, #1
    mov t0, #65535
    cmp rax, t0
    b.hs .Lport
    mov t0, #1                      // from here on lost output does not end the run (zzio.s)
    LA t1, out_serves
    str t0, [t1]
    mov r12d, #3
    bl load_files
    bl tok_init
    bl model_init
    bl model_localize
    bl chat_init
    bl gen_init
    bl keep_read
    ldr rsi, [rbp, #16]
    bl parse_u64                    // (checked above)
    mov rdi, rax
    bl serve

# The file rdi as zero-terminated text -> rax = address, rdx = length.
read_text:
    PUSH x30
    PUSH rbx
    PUSH r12
    bl map_file
    mov rbx, rax
    mov r12, rdx
    add rdi, rdx, #1
    bl alloc
    mov rdi, rax
    mov rsi, rbx
    mov rcx, r12
    REP_MOVSB
    mov rdx, r12
    POP r12
    POP rbx
    POP x30
    ret

.Lcmd_render:
                                    // inferasm render <request file> <files...>: the prompt of a
    cmp rbx, #4                     // chat request as text, special tokens by their names
    b.lo .Lusage
    mov r12d, #3
    bl load_files
    bl tok_init
    bl model_init
    bl chat_init
    ldr rdi, [rbp, #16]
    bl read_text
    mov rdi, rax
    bl chat_render
    mov r12, rax
    mov r13, rdx
1:  cmp r12, r13
    b.hs 3f
    ldrb eax, [r12]
    cmp eax, #0xff
    b.eq 2f
    bl out_char
    add r12, r12, #1
    b 1b
2:  ldr edi, [r12, #1]
    bl tok_piece
    mov rsi, rax
    bl write_all
    add r12, r12, #5
    b 1b
3:  bl out_flush
    b exit_ok

.Lcmd_toolcall:
                                    // inferasm toolcall <request file> <text file> <files...>:
    cmp rbx, #5                     // the tool_calls element for a tool-call text of the model
    b.lo .Lusage
    mov r12d, #4
    bl load_files
    bl tok_init
    bl model_init
    bl chat_init
    ldr rdi, [rbp, #24]
    bl read_text
    PUSH rax
    PUSH rdx
    ldr rdi, [rbp, #16]
    bl read_text
    mov rdi, rax
    POP rdx
    POP rsi
    bl chat_toolcall
    mov rsi, rax
    sub rdx, rdx, rax
    bl write_all
    mov t0w, #10
    bfi rax, t0, #0, #8
    bl out_char
    bl out_flush
    b exit_ok

.Lcmd_gen:
                                    // inferasm gen <n> <text> <files...>: greedy ids after a raw prompt
    cmp rbx, #5
    b.lo .Lusage
    mov r12d, #4
    bl load_files
    bl tok_init
    bl model_init
    bl model_localize
    bl gen_init
    mov edi, #(1 << 20)
    bl alloc
    mov r13, rax
    ldr rsi, [rbp, #24]
    mov edx, #0
1:  ldrb t0w, [rsi, rdx]
    cbz t0w, 2f
    add rdx, rdx, #1
    b 1b
2:  mov rdi, r13
    mov ecx, #(1 << 18)
    bl tok_encode
    PUSH rax
    mov rdi, r13                    // as the server does with a prompt (D57)
    mov rsi, rax
    bl mtp_follow
    POP rdx
    mov rsi, r13
    bl gen_feed
    cmn rax, #1
    b.eq .Lusage
    ldr rsi, [rbp, #16]
    bl parse_u64
    mov r14, rax
    adrp t0, seq_n                  // where the state checksum is taken: behind what a last
    ldr r15, [t0, :lo12:seq_n]
    add r15, r15, r14               // round of 15 accepted drafts leaves in the sequence
    add r15, r15, #16
    movi v0.4s, #0
    adrp t0, smp_temp               // greedy
    str s0, [t0, :lo12:smp_temp]
    bl gen_begin
3:  cbz r14, 4f
    mov rdi, #-2
    mov rsi, #-2
    bl gen_next
    cmn rax, #1
    b.eq 4f
    bl out_u64
    mov t0w, #' '
    bfi rax, t0, #0, #8
    bl out_char
    bl out_flush
    sub r14, r14, #1
    b 3b
4:  mov t0w, #10
    bfi rax, t0, #0, #8
    bl out_char
    LA rsi, s_drafts
    bl out_cstr
    adrp t0, sp_drafts
    ldr rax, [t0, :lo12:sp_drafts]
    bl out_u64
    LA rsi, s_accepted
    bl out_cstr
    adrp t0, sp_accepts
    ldr rax, [t0, :lo12:sp_accepts]
    bl out_u64
    mov t0w, #10
    bfi rax, t0, #0, #8
    bl out_char
# Plain steps up to a fixed length of the sequence, then a checksum of the logits
# there, which depend on the state the generation left, and of the pooled keys: two
# runs of the same text can be compared (T-SPEC).
    adrp t0, spec_on
    str xzr, [t0, :lo12:spec_on]
6:  adrp t1, seq_n
    ldr t0, [t1, :lo12:seq_n]
    cmp t0, r15
    b.hs 61f
    mov rdi, #-2
    mov rsi, #-2
    bl gen_next
    cmn rax, #1
    b.ne 6b
61: adrp t0, cur_logits
    ldr rsi, [t0, :lo12:cur_logits]
    mov eax, #0
    cbz rsi, 51f
    adrp t0, n_vocab
    ldr rcx, [t0, :lo12:n_vocab]
5:  ldr edx, [rsi]
    ror rax, rax, #59
    eor rax, rax, rdx
    add rsi, rsi, #4
    subs rcx, rcx, #1
    b.ne 5b
51: PUSH rax                        // and of the pooled keys the sparse attention selects from
    bl state_hash
    POP rdx
    ror rdx, rdx, #57
    eor rax, rax, rdx
    PUSH rax
    LA rsi, s_state
    bl out_cstr
    POP rax
    bl out_u64
    mov t0w, #10
    bfi rax, t0, #0, #8
    bl out_char
    b 7f

# inferasm gen2 <n> <text A> <text B> <files...>: two sequences in the model at once.  The
# prompts are processed together, 9 tokens of A and 5 of B a pass, then n greedy tokens of
# each are generated, one of each a pass (fwd_batch2).  gen2s does the same with a pass
# for each sequence.  Both print the ids and a checksum of each sequence's state: they
# must print the same, and the ids of `-s 0 gen` for each text (T-TWO).
.bss
.lcomm g2_a, 8                      // ids of the two prompts, their number, how many are processed
.lcomm g2_b, 8
.lcomm g2_na, 8
.lcomm g2_nb, 8
.lcomm g2_ia, 8
.lcomm g2_ib, 8
.lcomm g2_ta, 8                     // the next token of each
.lcomm g2_tb, 8
.lcomm g2_solo, 8
.lcomm g2_oa, 8                     // the generated ids
.lcomm g2_ob, 8
.lcomm g2_buf, 8
.text
.Lcmd_gen2s:
    mov t0, #1
    adrp t1, g2_solo
    str t0, [t1, :lo12:g2_solo]
.Lcmd_gen2:
    cmp rbx, #6
    b.lo .Lusage
    mov r12d, #5
    bl load_files
    bl tok_init
    bl model_init
    bl model_localize
    mov edi, #(1 << 20)
    bl alloc
    adrp t0, g2_a
    str rax, [t0, :lo12:g2_a]
    mov rdi, rax
    ldr rsi, [rbp, #24]
    bl .Lg2_enc
    adrp t0, g2_na
    str rax, [t0, :lo12:g2_na]
    mov edi, #(1 << 20)
    bl alloc
    adrp t0, g2_b
    str rax, [t0, :lo12:g2_b]
    mov rdi, rax
    ldr rsi, [rbp, #32]
    bl .Lg2_enc
    adrp t0, g2_nb
    str rax, [t0, :lo12:g2_nb]
    mov edi, #(1 << 20)
    bl alloc
    adrp t0, g2_oa
    str rax, [t0, :lo12:g2_oa]
    mov edi, #(1 << 20)
    bl alloc
    adrp t0, g2_ob
    str rax, [t0, :lo12:g2_ob]
    adrp t0, state_size
    ldr rdi, [t0, :lo12:state_size]
    bl alloc
    adrp t0, g2_buf
    str rax, [t0, :lo12:g2_buf]
    ldr rsi, [rbp, #16]
    bl parse_u64
    mov r14, rax                    // tokens to generate
    cmp r14, #131072
    b.hi .Lusage
1:  adrp t0, g2_na                  // the prompts
    ldr rsi, [t0, :lo12:g2_na]
    adrp t1, g2_ia
    ldr t0, [t1, :lo12:g2_ia]
    sub rsi, rsi, t0
    cmp rsi, #9
    b.ls 2f
    mov esi, #9
2:  adrp t0, g2_nb
    ldr rcx, [t0, :lo12:g2_nb]
    adrp t1, g2_ib
    ldr t0, [t1, :lo12:g2_ib]
    sub rcx, rcx, t0
    cmp rcx, #5
    b.ls 3f
    mov ecx, #5
3:  mov rax, rsi
    orr rax, rax, rcx
    cmp rax, #0
    b.eq 4f
    adrp t0, g2_ia
    ldr rdi, [t0, :lo12:g2_ia]
    adrp t1, g2_ia
    ldr t0, [t1, :lo12:g2_ia]
    add t0, t0, rsi
    adrp t2, g2_ia
    str t0, [t2, :lo12:g2_ia]
    lsl rdi, rdi, #2
    adrp t1, g2_a
    ldr t0, [t1, :lo12:g2_a]
    add rdi, rdi, t0
    adrp t0, g2_ib
    ldr rdx, [t0, :lo12:g2_ib]
    adrp t1, g2_ib
    ldr t0, [t1, :lo12:g2_ib]
    add t0, t0, rcx
    adrp t2, g2_ib
    str t0, [t2, :lo12:g2_ib]
    lsl rdx, rdx, #2
    adrp t1, g2_b
    ldr t0, [t1, :lo12:g2_b]
    add rdx, rdx, t0
    bl .Lg2_round
    b 1b
4:  mov r15d, #0                    // generation
5:  cmp r15, r14
    b.hs 6f
    adrp t0, g2_oa
    ldr rax, [t0, :lo12:g2_oa]
    adrp t0, g2_ta
    ldr ecx, [t0, :lo12:g2_ta]
    str ecx, [rax, r15, lsl #2]
    adrp t0, g2_ob
    ldr rax, [t0, :lo12:g2_ob]
    adrp t0, g2_tb
    ldr ecx, [t0, :lo12:g2_tb]
    str ecx, [rax, r15, lsl #2]
    LA rdi, g2_ta
    mov esi, #1
    LA rdx, g2_tb
    mov ecx, #1
    bl .Lg2_round
    add r15, r15, #1
    b 5b
6:  LA rsi, s_seqa
    adrp t0, g2_oa
    ldr r13, [t0, :lo12:g2_oa]
    bl .Lg2_line
    LA rsi, s_seqb
    adrp t0, g2_ob
    ldr r13, [t0, :lo12:g2_ob]
    bl .Lg2_line
    LA rsi, s_seqa
    bl .Lg2_state
    bl model_swap
    LA rsi, s_seqb
    bl .Lg2_state
    b exit_ok
.Lg2_enc:
                                    // rdi = buffer, rsi = text -> rax = its tokens
    mov edx, #0
1:  ldrb t0w, [rsi, rdx]
    cbz t0w, 2f
    add rdx, rdx, #1
    b 1b
2:  mov ecx, #(1 << 18)
    b tok_encode
.Lg2_line:
                                    // rsi = name, r13 = ids: the r14 ids on a line
    PUSH x30
    bl out_cstr
    mov r12d, #0
1:  cmp r12, r14
    b.hs 2f
    ldr eax, [r13, r12, lsl #2]
    bl out_u64
    mov t0w, #' '
    bfi rax, t0, #0, #8
    bl out_char
    add r12, r12, #1
    b 1b
2:  mov t0w, #10
    bfi rax, t0, #0, #8
    bl out_char
    POP x30
    b out_flush
.Lg2_state:
                                    // rsi = name: a checksum of the state of the sequence in the model
    PUSH x30
    bl out_cstr
    LA rsi, s_state
    bl out_cstr
    adrp t0, g2_buf
    ldr rdi, [t0, :lo12:g2_buf]
    bl state_save
    adrp t0, g2_buf
    ldr rsi, [t0, :lo12:g2_buf]
    adrp t0, state_size
    ldr rcx, [t0, :lo12:state_size]
    lsr rcx, rcx, #3
    mov eax, #0
1:  ror rax, rax, #59
    ldr t0, [rsi]
    eor rax, rax, t0
    add rsi, rsi, #8
    subs rcx, rcx, #1
    b.ne 1b
    PUSH rax
    bl state_hash
    POP rdx
    ror rdx, rdx, #57
    eor rax, rax, rdx
    bl out_u64
    mov t0w, #10
    bfi rax, t0, #0, #8
    bl out_char
    POP x30
    b out_flush
# A round: rsi tokens of A at rdi and rcx tokens of B at rdx (either number may be 0)
# through the model, together or (gen2s, or when one has none) one after the other; the
# most likely next token of each to g2_ta, g2_tb.
.Lg2_round:
    PUSH x30
    PUSH rbx
    PUSH r12
    PUSH r13
    PUSH r15
    mov r12, rsi
    mov r13, rcx
    mov rbx, rdx
    cbz r12, 3f
    cbz r13, 1f
    adrp t1, g2_solo
    ldr t0, [t1, :lo12:g2_solo]
    cbnz t0, 1f
    bl fwd_batch2
    bl .Lg2_take_a
    bl model_swap
    bl .Lg2_take_b
    bl model_swap
    b 9f
1:  mov rsi, r12
    bl fwd_batch
    bl .Lg2_take_a
3:  cbz r13, 9f
    bl model_swap
    mov rdi, rbx
    mov rsi, r13
    bl fwd_batch
    bl .Lg2_take_b
    bl model_swap
9:  POP r15
    POP r13
    POP r12
    POP rbx
    POP x30
    ret
.Lg2_take_a:
                                    // the next token after the r12 tokens of the sequence in the model
    PUSH x30
    mov r15, r12
    bl .Lg2_argmax
    PUSH rax                        // the commit reads the ids of the pass: the new token afterwards
    mov rdi, r12
    bl fwd_commit
    POP rax
    adrp t0, g2_ta
    str rax, [t0, :lo12:g2_ta]
    POP x30
    ret
.Lg2_take_b:
    PUSH x30
    mov r15, r13
    bl .Lg2_argmax
    PUSH rax                        // the commit reads the ids of the pass: the new token afterwards
    mov rdi, r13
    bl fwd_commit
    POP rax
    adrp t0, g2_tb
    str rax, [t0, :lo12:g2_tb]
    POP x30
    ret
.Lg2_argmax:
                                    // r15 = tokens of the sequence in the last pass -> rax
    sub rsi, r15, #1
    adrp t1, ws_size
    ldr t0, [t1, :lo12:ws_size]
    mul rsi, rsi, t0
    adrp t1, ws_base
    ldr t0, [t1, :lo12:ws_base]
    add rsi, rsi, t0
    adrp t1, o_logits
    ldr t0, [t1, :lo12:o_logits]
    add rsi, rsi, t0
    adrp t0, n_vocab
    ldr rcx, [t0, :lo12:n_vocab]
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
    mov eax, edx
    ret

.Lcmd_tokenize:
                                    // inferasm tokenize <text> <files...>: print the token ids
    cmp rbx, #4
    b.lo .Lusage
    mov r12d, #3
    bl load_files
    bl tok_init
    mov edi, #(4 << 20)
    bl alloc
    mov r13, rax
    ldr rsi, [rbp, #16]
    mov edx, #0
1:  ldrb t0w, [rsi, rdx]
    cbz t0w, 2f
    add rdx, rdx, #1
    b 1b
2:  mov rdi, r13
    mov ecx, #(1 << 20)
    bl tok_encode
    mov r14, rax
    mov r12d, #0
3:  cmp r12, r14
    b.hs 4f
    ldr eax, [r13, r12, lsl #2]
    bl out_u64
    mov t0w, #' '
    bfi rax, t0, #0, #8
    bl out_char
    add r12, r12, #1
    b 3b
4:  mov t0w, #10
    bfi rax, t0, #0, #8
    bl out_char
    b exit_ok

.Lcmd_fwdr:
    cmp rbx, #6
    b.lo .Lusage
    ldr rdi, [rbp, #32]
    bl route_load
    mov r12d, #5
    b 6f
.Lcmd_fwd:
    cmp rbx, #5
    b.lo .Lusage
    mov r12d, #4
6:  bl load_files
    bl model_init
    bl model_localize
    ldr rdi, [rbp, #16]
    ldrh t0w, [rdi]                 // "-" and the terminator: no dump file
    cmp t0w, #'-'
    b.eq 1f
    bl dump_open
1:  ldr r13, [rbp, #24]             // cursor in the id list
    mov r15d, #0                    // position
2:  mov r12d, #0                    // collect a batch of ids
3:  mov rsi, r13
    bl parse_u64
    cmp rsi, r13
    b.eq .Lusage
    mov r13, rsi
    LA rcx, batch_ids
    str eax, [rcx, r12, lsl #2]
    add r12, r12, #1
    ldrb t0w, [r13]
    cbz t0w, 4f
    ldrb t0w, [r13]
    cmp t0w, #','
    b.ne .Lusage                    // only digits and commas
    add r13, r13, #1
    adrp t1, batch_n
    ldr t0, [t1, :lo12:batch_n]
    cmp r12, t0
    b.lo 3b
4:  LA rdi, batch_ids
    mov rsi, r12
    bl fwd_batch
    mov r14d, #0                    // token of the batch
5:  mov rsi, r14
    adrp t1, ws_size
    ldr t0, [t1, :lo12:ws_size]
    mul rsi, rsi, t0
    adrp t1, ws_base
    ldr t0, [t1, :lo12:ws_base]
    add rsi, rsi, t0
    adrp t1, o_logits
    ldr t0, [t1, :lo12:o_logits]
    add rsi, rsi, t0
    adrp t0, n_vocab
    ldr rcx, [t0, :lo12:n_vocab]
    ldr s0, [rsi]
    mov edx, #0
    mov eax, #1
6:  cmp rax, rcx
    b.hs 8f
    ldr s1, [rsi, rax, lsl #2]
    fcmp s1, s0
    b.le 9f
    mov v0.16b, v1.16b
    mov rdx, rax
9:  add rax, rax, #1
    b 6b
8:  PUSH rdx
    LA rsi, s_pos
    bl out_cstr
    mov rax, r15
    bl out_u64
    LA rsi, s_argmax
    bl out_cstr
    POP rax
    bl out_u64
    mov t0w, #10
    bfi rax, t0, #0, #8
    bl out_char
    add r15, r15, #1
    add r14, r14, #1
    cmp r14, r12
    b.lo 5b
    bl out_flush
    mov rdi, r12
    bl fwd_commit
    ldrb t0w, [r13, #-1]
    cmp t0w, #','
    b.ne 7f
    ldrb t0w, [r13]
    cbnz t0w, 2b
7:
.Ltimers:
    mov r12d, #0                    // section timer, millions of cycles
8:  LA rax, prof_names
    ldr rsi, [rax, r12, lsl #3]
    bl out_cstr
    LA rax, prof
    ldr rax, [rax, r12, lsl #3]
    mov edx, #0
    movz ecx, #0x4240
    movk ecx, #0xf, lsl #16
    udiv t0, rax, rcx
    msub rdx, t0, rcx, rax
    mov rax, t0
    bl out_u64
    add r12, r12, #1
    cmp r12, #(P_N+2)
    b.lo 8b
    mov t0w, #10
    bfi rax, t0, #0, #8
    bl out_char
    LA rsi, s_secjobs               // of the sections, the part inside jobs
    bl out_cstr
    mov r12d, #0
81: LA rax, prof_sj
    ldr rax, [rax, r12, lsl #3]
    mov edx, #0
    movz ecx, #0x4240
    movk ecx, #0xf, lsl #16
    udiv t0, rax, rcx
    msub rdx, t0, rcx, rax
    mov rax, t0
    bl out_u64
    mov t0w, #' '
    bfi rax, t0, #0, #8
    bl out_char
    add r12, r12, #1
    cmp r12, #7
    b.lo 81b
    mov t0w, #10
    bfi rax, t0, #0, #8
    bl out_char
    mov r12d, #0                    // per element type: Mcycles, MB, calls
9:  mov t0, #24
    mul rax, r12, t0
    LA rcx, prof2
    add r13, rcx, rax
    ldr t0, [r13, #16]
    cbz t0, 10f
    LA rsi, s_type
    bl out_cstr
    mov rax, r12
    bl out_u64
    LA rsi, s_mcyc
    bl out_cstr
    ldr rax, [r13]
    mov edx, #0
    movz ecx, #0x4240
    movk ecx, #0xf, lsl #16
    udiv t0, rax, rcx
    msub rdx, t0, rcx, rax
    mov rax, t0
    bl out_u64
    LA rsi, s_mb
    bl out_cstr
    ldr rax, [r13, #8]
    lsr rax, rax, #20
    bl out_u64
    LA rsi, s_calls
    bl out_cstr
    ldr rax, [r13, #16]
    bl out_u64
    mov t0w, #10
    bfi rax, t0, #0, #8
    bl out_char
10: add r12, r12, #1
    cmp r12, #32
    b.lo 9b
    b exit_ok

.Lcmd_tlinear_at:
    cmp rbx, #6
    b.lo .Lusage
    ldr rsi, [rbp, #24]
    bl parse_u64
    adrp t0, test_first
    str rax, [t0, :lo12:test_first]
    ldr rsi, [rbp, #32]
    bl parse_u64
    cbz rax, .Lusage
    adrp t0, test_count
    str rax, [t0, :lo12:test_count]
    mov r12d, #5
    b .Ltest_linear
.Lcmd_tlinear:
    cmp rbx, #4
    b.lo .Lusage
    mov r12d, #3
.Ltest_linear:
    bl load_files
    ldr rsi, [rbp, #16]
    bl env_find_tensor              // find_tensor; with INFERASM_TEST=localize the weights are
# placed first, as a model run places them (zenv.s)
    cbz rax, .Lnotensor
    mov r13, rax
    adrp t0, test_count
    ldr rax, [t0, :lo12:test_count]
    cbnz rax, 3f
    ldr rax, [r13, #(T_DIMS+8)]
    adrp t0, test_count
    str rax, [t0, :lo12:test_count]
3:  adrp t0, test_first
    ldr rax, [t0, :lo12:test_first]
    mov edx, #0
    ldr t0, [r13, #(T_DIMS+8)]
    udiv t1, rax, t0
    msub rdx, t1, t0, rax
    mov rax, t1
    ldr t0, [r13, #(T_DIMS+16)]
    cmp rax, t0
    b.hs .Lusage
    adrp t1, test_count
    ldr t0, [t1, :lo12:test_count]
    adds rdx, rdx, t0
    b.hs .Lusage
    ldr t0, [r13, #(T_DIMS+8)]
    cmp rdx, t0
    b.hi .Lusage
    adrp t1, batch_n
    ldr t0, [t1, :lo12:batch_n]
    cmp t0, #1
    b.hi .Ltest_linear_b
    ldr rdi, [r13, #T_DIMS]
    lsl rdi, rdi, #2
    bl alloc
    mov r14, rax                    // x
    mov ecx, #0
1:  ldr t0, [r13, #T_DIMS]
    cmp rcx, t0
    b.hs 2f
    mov t0, #37
    mul rax, rcx, t0
    mov edx, #0
    mov esi, #101
    udiv t0, rax, rsi
    msub rdx, t0, rsi, rax
    mov rax, t0
    sub rdx, rdx, #50
    scvtf s0, rdx
    adrp t0, f_50
    ldr s31, [t0, :lo12:f_50]
    fdiv s0, s0, s31
    str s0, [r14, rcx, lsl #2]
    add rcx, rcx, #1
    b 1b
2:  adrp t0, test_count
    ldr rdi, [t0, :lo12:test_count]
    lsl rdi, rdi, #2
    bl alloc
    mov r15, rax                    // y
    mov rdi, r13
    mov rsi, r14
    mov rdx, r15
    adrp t0, test_first
    ldr rcx, [t0, :lo12:test_first]
    adrp t0, test_count
    ldr r8, [t0, :lo12:test_count]
    bl linear_at
    mov rsi, r15
    adrp t0, test_count
    ldr rdx, [t0, :lo12:test_count]
    lsl rdx, rdx, #2
    bl write_all
    b exit_ok

# test-linear and test-linear-at with -b N, N > 1: the same rows against N activations,
# activation k being x[i] = ((37 i + 11 k) mod 101 - 50) / (50 + 10 ((i / 256 + 3 k) mod 7)),
# so that the blocks of 256 and the activations differ in their scales.  First as one
# product with N pairs (the kernels for several activations), then as N products of one
# pair.  Writes the N results of the first, then the N of the second; a batch computes
# what a single pass does, so the two halves must be the same bit for bit (T-KFILE).
# Where the type of the rows has no kernel for several activations, the first product is
# N passes too, and a line on standard error says so.  r13 = the tensor.
.Ltest_linear_b:
    ldr rdi, [r13, #T_DIMS]
    adrp t1, batch_n
    ldr t0, [t1, :lo12:batch_n]
    mul rdi, rdi, t0
    lsl rdi, rdi, #2
    bl alloc
    mov r14, rax                    // x of every activation
    mov rdi, rax
    mov r12d, #0                    // k
1:  mov ecx, #0
2:  ldr t0, [r13, #T_DIMS]
    cmp rcx, t0
    b.hs 3f
    mov t0, #37
    mul rax, rcx, t0
    mov t0, #11
    mul rdx, r12, t0
    add rax, rax, rdx
    mov edx, #0
    mov esi, #101
    udiv t0, rax, rsi
    msub rdx, t0, rsi, rax
    sub rdx, rdx, #50
    scvtf s0, rdx
    mov rax, rcx
    lsr rax, rax, #8
    add rdx, r12, r12, lsl #1
    add rax, rax, rdx
    mov edx, #0
    mov esi, #7
    udiv t0, rax, rsi
    msub rdx, t0, rsi, rax
    mov rax, t0
    mov t0, #10
    mul rdx, rdx, t0
    add rdx, rdx, #50
    scvtf s1, rdx
    fdiv s0, s0, s1
    str s0, [rdi]
    add rdi, rdi, #4
    add rcx, rcx, #1
    b 2b
3:  add r12, r12, #1
    adrp t1, batch_n
    ldr t0, [t1, :lo12:batch_n]
    cmp r12, t0
    b.lo 1b
    adrp t0, test_count
    ldr rdi, [t0, :lo12:test_count]
    adrp t1, batch_n
    ldr t0, [t1, :lo12:batch_n]
    mul rdi, rdi, t0
    lsl rdi, rdi, #3
    bl alloc
    mov r15, rax                    // y: 2 N vectors
    mov rdi, r13
    bl mv_begin
    LA t1, mv_kern_m
    ldr t0, [t1]
    cbnz t0, 40f
    mov edi, #2
    LA rsi, s_nomulti
    mov edx, #s_nomulti_n
    SYSCALL SYS_write
40: mov r12d, #0
4:  ldr rsi, [r13, #T_DIMS]
    lsl rsi, rsi, #2
    mul rsi, rsi, r12
    add rsi, rsi, r14
    mov rdi, r12
    bl mv_act
    add r12, r12, #1
    adrp t1, batch_n
    ldr t0, [t1, :lo12:batch_n]
    cmp r12, t0
    b.lo 4b
    mov rdi, r13
    adrp t0, test_first
    ldr rsi, [t0, :lo12:test_first]
    adrp t0, test_count
    ldr rdx, [t0, :lo12:test_count]
    bl mv_seg
    mov r12d, #0
5:  adrp t0, test_count
    ldr rsi, [t0, :lo12:test_count]
    lsl rsi, rsi, #2
    mul rsi, rsi, r12
    add rsi, rsi, r15
    mov rdi, r12
    bl mv_pair
    add r12, r12, #1
    adrp t1, batch_n
    ldr t0, [t1, :lo12:batch_n]
    cmp r12, t0
    b.lo 5b
    bl mv_run
    mov r12d, #0                    // a product for every activation
6:  mov rdi, r13
    bl mv_begin
    ldr rsi, [r13, #T_DIMS]
    lsl rsi, rsi, #2
    mul rsi, rsi, r12
    add rsi, rsi, r14
    mov edi, #0
    bl mv_act
    mov rdi, r13
    adrp t0, test_first
    ldr rsi, [t0, :lo12:test_first]
    adrp t0, test_count
    ldr rdx, [t0, :lo12:test_count]
    bl mv_seg
    adrp t0, batch_n
    ldr rsi, [t0, :lo12:batch_n]
    add rsi, rsi, r12
    adrp t1, test_count
    ldr t0, [t1, :lo12:test_count]
    mul rsi, rsi, t0
    lsl rsi, rsi, #2
    add rsi, rsi, r15
    mov edi, #0
    bl mv_pair
    bl mv_run
    add r12, r12, #1
    adrp t1, batch_n
    ldr t0, [t1, :lo12:batch_n]
    cmp r12, t0
    b.lo 6b
    mov rsi, r15
    adrp t0, test_count
    ldr rdx, [t0, :lo12:test_count]
    adrp t1, batch_n
    ldr t0, [t1, :lo12:batch_n]
    mul rdx, rdx, t0
    lsl rdx, rdx, #3
    bl write_all
    b exit_ok

# test-lookup <tensor> <row> <files...>: dequantized embedding plus LoRA.
.Lcmd_tlookup:
    cmp rbx, #5
    b.lo .Lusage
    ldr rsi, [rbp, #24]
    bl parse_u64
    mov r14, rax
    mov r12d, #4
    bl load_files
    ldr rsi, [rbp, #16]
    bl find_tensor
    cbz rax, .Lnotensor
    mov r13, rax
    ldr t0, [r13, #(T_DIMS+8)]
    cmp r14, t0
    b.hs .Lusage
    ldr rdi, [r13, #T_DIMS]
    lsl rdi, rdi, #2
    bl alloc
    mov r15, rax
    ldr edi, [r13, #T_TYPE]
    ldr rsi, [r13, #T_DIMS]
    bl type_row_bytes
    mul rax, rax, r14
    ldr rsi, [r13, #T_DATA]
    add rsi, rsi, rax
    ldr edi, [r13, #T_TYPE]
    mov rdx, r15
    ldr rcx, [r13, #T_DIMS]
    bl dequant
    mov rdi, r13
    mov rsi, r14
    mov rdx, r15
    bl lora_lookup
    mov rsi, r15
    ldr rdx, [r13, #T_DIMS]
    lsl rdx, rdx, #2
    bl write_all
    b exit_ok

# inferasm [-b N] bench-mv <tensor> <n> <files...>: the product of one tensor n times, placed
# and stored as the server has it, then the timers (bytes and cycles per element type).
# With -b N the product has N activations, as a segment has in a batch of N tokens.
.Lcmd_benchmv:
    cmp rbx, #5
    b.lo .Lusage
    mov r12d, #4
    bl load_files
    bl model_init
    bl model_localize
    ldr rsi, [rbp, #16]
    bl find_tensor
    cbz rax, .Lnotensor
    mov r13, rax
    ldr rdi, [r13, #T_DIMS]
    lsl rdi, rdi, #2
    bl alloc
    mov r14, rax                    // x
    mov ecx, #0
1:  ldr t0, [r13, #T_DIMS]
    cmp rcx, t0
    b.hs 2f
    mov t0, #37
    mul rax, rcx, t0
    mov edx, #0
    mov esi, #101
    udiv t0, rax, rsi
    msub rdx, t0, rsi, rax
    mov rax, t0
    sub rdx, rdx, #50
    scvtf s0, rdx
    adrp t0, f_50
    ldr s31, [t0, :lo12:f_50]
    fdiv s0, s0, s31
    str s0, [r14, rcx, lsl #2]
    add rcx, rcx, #1
    b 1b
2:  ldr rdi, [r13, #(T_DIMS+8)]
    lsl rdi, rdi, #2
    adrp t1, batch_n
    ldr t0, [t1, :lo12:batch_n]
    mul rdi, rdi, t0
    bl alloc
    mov r15, rax                    // y, one vector per activation
    ldr rsi, [rbp, #24]
    bl parse_u64
    mov r12, rax
3:  mov ebx, #0                     // every tensor of the same shape and type, so that the
4:  LA t1, n_tensors                // weights of a round do not stay in the caches
    ldr t0, [t1]
    cmp rbx, t0
    b.hs 6f
    mov rdi, rbx
    lsl rdi, rdi, #T_SHIFT
    LA rax, tensors
    add rdi, rdi, rax
    ldr rax, [r13, #T_DIMS]
    ldr t0, [rdi, #T_DIMS]
    cmp rax, t0
    b.ne 5f
    ldr rax, [r13, #(T_DIMS+8)]
    ldr t0, [rdi, #(T_DIMS+8)]
    cmp rax, t0
    b.ne 5f
    ldr rax, [r13, #(T_DIMS+16)]
    ldr t0, [rdi, #(T_DIMS+16)]
    cmp rax, t0
    b.ne 5f
    ldr eax, [r13, #T_TYPE]
    ldr t0w, [rdi, #T_TYPE]
    cmp eax, t0w
    b.ne 5f
    PUSH r12
    PUSH r13
    mov r13, rdi
    bl mv_begin
    mov r12d, #0
7:  mov rdi, r12
    mov rsi, r14
    bl mv_act
    add r12, r12, #1
    adrp t1, batch_n
    ldr t0, [t1, :lo12:batch_n]
    cmp r12, t0
    b.lo 7b
    mov rdi, r13
    mov esi, #0
    ldr rdx, [r13, #(T_DIMS+8)]
    bl mv_seg
    mov r12d, #0
8:  ldr rsi, [r13, #(T_DIMS+8)]
    lsl rsi, rsi, #2
    mul rsi, rsi, r12
    add rsi, rsi, r15
    mov rdi, r12
    bl mv_pair
    add r12, r12, #1
    adrp t1, batch_n
    ldr t0, [t1, :lo12:batch_n]
    cmp r12, t0
    b.lo 8b
    bl mv_run
    POP r13
    POP r12
5:  add rbx, rbx, #1
    b 4b
6:  subs r12, r12, #1
    b.ne 3b
    b .Ltimers

.Lcmd_texp:
    movz edi, #0x1944
    movk edi, #0x1, lsl #16
    bl alloc
    mov r15, rax
    mov r12d, #0
1:  scvtf s0, r12d
    adrp t0, f_step
    ldr s31, [t0, :lo12:f_step]
    fmul s0, s0, s31
    adrp t0, f_m90
    ldr s31, [t0, :lo12:f_m90]
    fadd s0, s0, s31
    bl expf
    str s0, [r15, r12, lsl #2]
    add r12d, r12d, #1
    mov t0w, #18001
    cmp r12d, t0w
    b.lo 1b
    mov rsi, r15
    movz edx, #0x1944
    movk edx, #0x1, lsl #16
    bl write_all
    b exit_ok

# inferasm test-math <file>: the functions of math2.s and vec.s on the N floats x of a file
# (N at least 40), for a check against an oracle (T-MATH).  M = N rounded down to a multiple
# of 8, Q = N / 4 rounded down to one.  Writes, as raw f32 and in this order:
# sigmoidf(x[i]), siluf(x[i]), softplusf(x[i])     N values each
# sincos(|x[i]|)                                   N pairs: sin, cos
# vec_silu, vec_sigmoid of x; swiglu(x, x)         N values each
# vec_mul(x, x)                                    M values
# vec_scale of x by x[0]                           N values
# rms_norm of x[0 .. M) without weights            M values, then the scale it returns
# rms_norm of x[0 .. M) with the weights x         M values, then the scale
# rms_norm4 of x[0 .. 4Q) with the weights x       4 Q values
# f16_round of x[0 .. M)                           M values
# The norms take eps = 1e-6.
.Lcmd_tmath:
    cmp rbx, #3
    b.lo .Lusage
    ldr rdi, [rbp, #16]
    bl map_file
    mov r12, rax                    // x
    mov r13, rdx
    lsr r13, r13, #2                // N
    cmp r13, #40
    b.lo .Lusage
    lsl rdi, r13, #3
    add rdi, rdi, #64
    bl alloc
    mov r14, rax                    // the results of one function
    LA r15, sigmoidf
    bl tm_scalar
    LA r15, siluf
    bl tm_scalar
    LA r15, softplusf
    bl tm_scalar
    mov ebx, #0
1:  ldr s0, [r12, rbx, lsl #2]
    LA t0, tm_abs
    ldr q31, [t0]
    and v0.16b, v0.16b, v31.16b
    bl sincos
    add t0, r14, rbx, lsl #3
    str s0, [t0]
    add t0, r14, rbx, lsl #3
    str s1, [t0, #4]
    add rbx, rbx, #1
    cmp rbx, r13
    b.lo 1b
    lsl rdx, r13, #3
    bl tm_out
    bl tm_copy
    mov rsi, r14
    mov rcx, r13
    bl vec_silu
    lsl rdx, r13, #2
    bl tm_out
    bl tm_copy
    mov rsi, r14
    mov rcx, r13
    bl vec_sigmoid
    lsl rdx, r13, #2
    bl tm_out
    bl tm_copy
    mov rsi, r14
    mov rdx, r12
    mov rcx, r13
    bl swiglu
    lsl rdx, r13, #2
    bl tm_out
    mov rbp, r13
    and rbp, rbp, #0xfffffffffffffff8 // M
    bl tm_copy
    mov rsi, r14
    mov rdx, r12
    mov rcx, rbp
    bl vec_mul
    lsl rdx, rbp, #2
    bl tm_out
    bl tm_copy
    ldr s0, [r12]
    mov rsi, r14
    mov rcx, r13
    bl vec_scale
    lsl rdx, r13, #2
    bl tm_out
    mov rsi, r12
    mov rdx, r14
    mov rcx, rbp
    mov r8d, #0
    LA t0, tm_eps
    ldr s0, [t0]
    bl rms_norm
    str s0, [r14, rbp, lsl #2]
    lsl rdx, rbp, #2
    add rdx, rdx, #4
    bl tm_out
    mov rsi, r12
    mov rdx, r14
    mov rcx, rbp
    mov r8, r12
    LA t0, tm_eps
    ldr s0, [t0]
    bl rms_norm
    str s0, [r14, rbp, lsl #2]
    lsl rdx, rbp, #2
    add rdx, rdx, #4
    bl tm_out
    mov rbx, r13
    lsr rbx, rbx, #2
    and rbx, rbx, #0xfffffffffffffff8 // Q
    mov rsi, r12
    mov rdx, r14
    mov rcx, rbx
    mov r8, r12
    LA t0, tm_eps
    ldr s0, [t0]
    bl rms_norm4
    mov rdx, rbx
    lsl rdx, rdx, #4
    bl tm_out
    bl tm_copy
    mov rsi, r14
    mov rcx, rbp
    bl f16_round
    lsl rdx, rbp, #2
    bl tm_out
    b exit_ok
# r15 = a function of xmm0: its value for every x, written.  Clobbers what it clobbers, rbx.
tm_scalar:
    PUSH x30
    mov ebx, #0
1:  ldr s0, [r12, rbx, lsl #2]
    blr r15
    str s0, [r14, rbx, lsl #2]
    add rbx, rbx, #1
    cmp rbx, r13
    b.lo 1b
    lsl rdx, r13, #2
    POP x30
tm_out:
                                    // write rdx bytes of the results
    mov rsi, r14
    b write_all
tm_copy:
                                    // x to where the results go
    mov rdi, r14
    mov rsi, r12
    mov rcx, r13
    b vec_copy
tm_abs:
    .long 0x7fffffff, 0, 0, 0
tm_eps:
    .float 1.0e-6

.balign 4
.Lcmd_list:
    mov t0, #1
    LA t1, opt_list
    str t0, [t1]
    mov r12d, #2
    bl load_files
    b exit_ok

.Lcmd_dequant:
    cmp rbx, #5
    b.lo .Lusage
    mov r12d, #4
    bl load_files
    ldr rsi, [rbp, #16]
    bl find_tensor
    cbz rax, .Lnotensor
    mov r13, rax                    // table entry
    ldr rsi, [rbp, #24]
    bl parse_u64
    mov r14, rax
    mov rdi, r13
    bl tensor_count
    cmp r14, rax
    csel r14, rax, r14, hi
    and r14, r14, #0xffffffffffffff00 // whole blocks only
    lsl rdi, r14, #2
    bl alloc
    mov r15, rax
    ldr edi, [r13, #T_TYPE]
    ldr rsi, [r13, #T_DATA]
    mov rdx, r15
    mov rcx, r14
    bl dequant
    mov rsi, r15
    lsl rdx, r14, #2
    bl write_all
    b exit_ok
.Lnotensor:
    LA rsi, e_notensor
    b die

# Load argv[r12 .. argc-1] as model files.
load_files:
1:  PUSH x30
.Lload_files_in:
    cmp r12, rbx
    b.hs 2f
    ldr rdi, [rbp, r12, lsl #3]
    bl gguf_load
    add r12, r12, #1
    b .Lload_files_in
2:  LA rax, gn_cal                  // the table of -s gain, unless the file of -M brings one
    LA t0, gn_calp
    str rax, [t0]
    adrp t1, mtp_path
    ldr t0, [t1, :lo12:mtp_path]
    cbz t0, 3f
    bl mtp_merge
3:  POP x30
    b lora_load

.pushsection calstr,"a",@progbits   // after .rodata: nothing there moves
s_mtp2:
    .asciz "inferasm: the draft block's file brings the table of -s gain\n"
.popsection
# -M: load the file, then every tensor of the main files whose name begins with "blk.40."
# takes the place, type and data of the one of that name in the file (same shape); the
# rest of the file (its other tensors, its metadata but the table of -s gain) is dropped.  The draft block decides
# only which tokens are proposed: the text is what the main model gives.
mtp_merge:
    PUSH x30
    PUSH rbx
    PUSH rbp
    PUSH r12
    PUSH r13
    PUSH r14
    PUSH r15
    LA t0, n_tensors                // the main files' tensors and metadata
    ldr r14, [t0]
    LA t0, n_kvs
    ldr r15, [t0]
    adrp t0, mtp_path
    ldr rdi, [t0, :lo12:mtp_path]
    bl gguf_load
    mov ebp, #0                     // replaced
    mov r12d, #0                    // a tensor of the main files
1:  cmp r12, r14
    b.hs 8f
    mov rbx, r12
    lsl rbx, rbx, #T_SHIFT
    LA rax, tensors
    add rbx, rbx, rax
    bl mtp_is40
    b.ne 7f
    mov r13, r14                    // the one of that name in the file
3:  LA t1, n_tensors
    ldr t0, [t1]
    cmp r13, t0
    b.hs .Lmtp_missing
    mov rdi, r13
    lsl rdi, rdi, #T_SHIFT
    LA rax, tensors
    add rdi, rdi, rax
    ldr rcx, [rbx, #T_NLEN]
    ldr t0, [rdi, #T_NLEN]
    cmp rcx, t0
    b.ne 5f
    ldr rsi, [rbx]
    ldr rdx, [rdi]
4:  subs rcx, rcx, #1
    b.mi 6f
    ldrb t0w, [rsi, rcx]
    bfi rax, t0, #0, #8
    uxtb t0w, eax
    ldrb t1w, [rdx, rcx]
    cmp t0w, t1w
    b.eq 4b
5:  add r13, r13, #1
    b 3b
6:  mov ecx, #4                     // same shape, then its type and data
61: add t0, rbx, rcx, lsl #3
    ldr rax, [t0, #(T_DIMS-8)]
    add t1, rdi, rcx, lsl #3
    ldr t0, [t1, #(T_DIMS-8)]
    cmp rax, t0
    b.ne .Lmtp_shape
    subs ecx, ecx, #1
    b.ne 61b
    ldr eax, [rdi, #T_TYPE]
    str eax, [rbx, #T_TYPE]
    ldr rax, [rdi, #T_DATA]
    str rax, [rbx, #T_DATA]
    add rbp, rbp, #1
7:  add r12, r12, #1
    b 1b
8:  mov r13d, #0                    // the table of -s gain that belongs to this block, when this
    mov rax, r15                    // file (not the main ones) has the key inferasm.gain.cal:
    lsl rax, rax, #K_SHIFT          // 4 x 13 floats, as gn_cal of gen.s
    LA rcx, kvs
    add rax, rax, rcx
    LA t0, n_kvs
    ldr r8, [t0]
    sub r8, r8, r15
82: cbz r8, 81f
    bl nm_gainkey                   // the key under either name of the program (zzname.s)
    b.eq 84f
    b 83f
83: add rax, rax, #(1 << K_SHIFT)
    sub r8, r8, #1
    b 82b
84: ldr t0, [rax, #K_TYPE]          // an array (the first key of that name decides)
    cmp t0, #9
    b.ne 81f
    ldr rax, [rax, #K_VAL]
    ldr t0w, [rax]                  // of float32
    cmp t0w, #6
    b.ne 81f
    ldr t0, [rax, #4]
    cmp t0, #52
    b.ne 81f
    add rax, rax, #12
    LA t0, gn_calp                  // (the file stays mapped)
    str rax, [t0]
    add r13, r13, #1
81: LA t0, n_tensors
    str r14, [t0]
    LA t0, n_kvs
    str r15, [t0]
                                    // the file must have replaced something
    cbz rbp, .Lmtp_missing
    LA rsi, s_mtp1                  // to stderr: stdout of gen begins with the token ids
    bl err_cstr
    adrp t0, mtp_path
    ldr rsi, [t0, :lo12:mtp_path]
    bl err_cstr
    LA rsi, s_nl
    bl err_cstr
    cbz r13, 9f
    LA rsi, s_mtp2
    bl err_cstr
9:  POP r15
    POP r14
    POP r13
    POP r12
    POP rbp
    POP rbx
    POP x30
    ret
.Lmtp_missing:
    LA rsi, e_mtp_missing
    POP x30
    b die
.Lmtp_shape:
    LA rsi, e_mtp_shape
    POP x30
    b die
# Write the zero-terminated string at rsi to stderr.  Clobbers rax, rcx, rdx, rdi, r11.
err_cstr:
    mov edx, #0
1:  ldrb t0w, [rsi, rdx]
    cbz t0w, 2f
    add rdx, rdx, #1
    b 1b
2:  mov eax, #SYS_write
    mov edi, #2
    SYSCALL SYS_write
    ret
# ZF set when the name of tensor rbx begins with "blk.40.".  Clobbers rax, rcx, rsi, rdi.
mtp_is40:
    ldr t0, [rbx, #T_NLEN]
    cmp t0, #7
    b.lo 1f
    ldr rsi, [rbx]
    ldr rax, [rsi]
    mov rcx, #0x00ffffffffffffff    // "blk.40." in the low seven bytes
    and rax, rax, rcx
    movz rcx, #0x6c62
    movk rcx, #0x2e6b, lsl #16
    movk rcx, #0x3034, lsl #32
    movk rcx, #0x2e, lsl #48
    cmp rax, rcx
    ret
1:  cmp sp, #0                      // ZF clear
    ret
.text
# Keeps the code of the files after this one a whole page (so a multiple of 256 bytes) from
# where it lay before the test commands above grew (D89); the Makefile checks the size.  In
# the macOS builds a system call takes 5 bytes and not 2, and this file has one less than
# it had then, so there the padding is 3 bytes longer.
