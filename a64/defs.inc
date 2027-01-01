# Shared constants of the AArch64 port.  Included by every source file of a64/.
#
# The port follows src/ routine by routine, so that a change there can be carried over
# line by line.  To keep the contracts of the routines word for word ("rdi = path ->
# rax = address"), the registers have the names of the x86-64 registers they stand for:
#
#   rdi rsi rdx r10 r8 r9   x0 .. x5    the argument registers of a Linux system call on
#                                       both machines, in the same order
#   rax rcx r11             x6 x7 x9
#   rbx rbp r12 .. r15      x19 .. x24  kept by every routine unless it says otherwise
#   t0 .. t7                x10 .. x17  scratch: what x86 does in one instruction with a
#                                       memory operand takes a register here.  Every call
#                                       may change them, and x8
#   sp, x30                             the stack pointer (16-byte aligned at all times)
#                                       and the return address, which a routine that
#                                       calls another keeps on the stack
#
# The 32-bit names (eax, r8d, t0w) are the low halves; writing one clears the upper half,
# as on x86.  There are no 8- and 16-bit names: bytes and words are loaded and stored
# with ldrb / strb / ldrh / strh.
rdi .req x0
rsi .req x1
rdx .req x2
r10 .req x3
r8  .req x4
r9  .req x5
rax .req x6
rcx .req x7
r11 .req x9
rbx .req x19
rbp .req x20
r12 .req x21
r13 .req x22
r14 .req x23
r15 .req x24
edi .req w0
esi .req w1
edx .req w2
r10d .req w3
r8d .req w4
r9d .req w5
eax .req w6
ecx .req w7
r11d .req w9
ebx .req w19
ebp .req w20
r12d .req w21
r13d .req w22
r14d .req w23
r15d .req w24
t0 .req x10
t1 .req x11
t2 .req x12
t3 .req x13
t4 .req x14
t5 .req x15
t6 .req x16
t7 .req x17
t0w .req w10
t1w .req w11
t2w .req w12
t3w .req w13
t4w .req w14
t5w .req w15
t6w .req w16
t7w .req w17

# System calls (asm-generic numbers).  There is no open, only openat, no poll, only ppoll,
# and so on: the macros SYS_OPEN .. below take their arguments as src/ has them.
.equ SYS_unlinkat, 35
.equ SYS_renameat, 38
.equ SYS_ftruncate, 46
.equ SYS_openat, 56
.equ SYS_close, 57
.equ SYS_read, 63
.equ SYS_write, 64
.equ SYS_ppoll, 73
.equ SYS_fstat, 80
.equ SYS_fsync, 82
.equ SYS_exit_thread, 93
.equ SYS_exit, 94           // exit_group: ends all threads
.equ SYS_futex, 98
.equ SYS_nanosleep, 101
.equ SYS_clock_gettime, 113
.equ SYS_setaffinity, 122   // sched_setaffinity
.equ SYS_getaffinity, 123
.equ SYS_tgkill, 131
.equ SYS_rt_sigaction, 134
.equ SYS_rt_sigreturn, 139
.equ SYS_getcpu, 168
.equ SYS_getpid, 172
.equ SYS_gettid, 178
.equ SYS_sysinfo, 179
.equ SYS_socket, 198
.equ SYS_bind, 200
.equ SYS_listen, 201
.equ SYS_accept, 202
.equ SYS_sendto, 206
.equ SYS_recvfrom, 207
.equ SYS_setsockopt, 208
.equ SYS_shutdown, 210
.equ SYS_munmap, 215
.equ SYS_clone, 220
.equ SYS_mmap, 222
.equ SYS_mprotect, 226
.equ SYS_mlock, 228
.equ SYS_munlockall, 231
.equ SYS_mincore, 232
.equ SYS_madvise, 233
.equ SYS_prctl, 167
.equ SYS_mbind, 235

# A text that names the program.  In the x86 engine such a text lies in a section of its own
# and leaves its old place as it was (src/defs.inc, D107); the port has no code that was
# measured where it lies, so here it is the text and nothing more.
.macro MSG_IN
.endm
.macro MSG_OUT times=1
.endm
.macro NAMED label, text, times=1
\label: .asciz "\text"
.endm

# The x86 `syscall` with rax = \nr: the arguments are where they are there (rdi, rsi, rdx,
# r10, r8, r9), rax = the result, and no other register of those named above changes.
# Changes x8 and t6.
.macro SYSCALL nr
    mov t6, x0
    mov x8, #\nr
    svc #0
    mov rax, x0
    mov x0, t6
.endm
# open(rdi = path, read only): rax = the descriptor or a negative error number.  Leaves
# rsi = rdx = r10 = 0 (src/ sets the first two to 0 itself before the call).  Changes x8, t6.
.macro OPEN_RD
    mov t6, x0
    mov x1, x0
    mov x0, #-100           // AT_FDCWD
    mov x2, #0
    mov x3, #0
    mov x8, #SYS_openat
    svc #0
    mov rax, x0
    mov x0, t6
    mov x1, #0
.endm
# The system calls that take other arguments here: as with SYSCALL those of x86 are in their
# registers and stay there.  They change x8, t6, t7, and what `syscall` changes on x86, rcx and r11.
.macro SYS_AT nr                // rdi = path, rsi, rdx: the directory goes before them
    mov t6, x0
    mov t7, x1
    mov x9, x2
    mov x7, x3
    mov x3, x2
    mov x2, x1
    mov x1, x0
    mov x0, #-100               // AT_FDCWD
    mov x8, #\nr
    svc #0
    mov rax, x0
    mov x0, t6
    mov x1, t7
    mov x2, x9
    mov x3, x7
.endm
.macro SYS_OPEN                 // rdi = path, rsi = flags, rdx = mode
    SYS_AT SYS_openat
.endm
# madvise and mincore take whole pages of the system: a64/page.s.  Change x8, t6, t7, rcx, r11.
.macro SYS_MADVISE
    mov t7, x30
    bl page_madvise
    mov x30, t7
.endm
.macro SYS_MINCORE
    mov t7, x30
    bl page_mincore
    mov x30, t7
.endm
.macro SYS_UNLINK               // rdi = path
    mov t6, x0
    mov t7, x1
    mov x9, x2
    mov x1, x0
    mov x0, #-100
    mov x2, #0
    mov x8, #SYS_unlinkat
    svc #0
    mov rax, x0
    mov x0, t6
    mov x1, t7
    mov x2, x9
.endm
.macro SYS_RENAME               // rdi = from, rsi = to
    mov t6, x0
    mov t7, x1
    mov x9, x2
    mov x7, x3
    mov x3, x1
    mov x1, x0
    mov x0, #-100
    mov x2, #-100
    mov x8, #SYS_renameat
    svc #0
    mov rax, x0
    mov x0, t6
    mov x1, t7
    mov x2, x9
    mov x3, x7
.endm
.macro SYS_POLL                 // rdi = descriptors, rsi = their number, rdx = milliseconds or -1
    PUSH x2
    mov t6, x0
    mov t7, x4
    mov x7, x3
    sub sp, sp, #16
    mov x9, #1000
    sxtw x2, w2
    udiv x3, x2, x9
    msub x4, x3, x9, x2         // seconds, and nanoseconds
    mov w9, #16960
    movk w9, #15, lsl #16
    mul x4, x4, x9
    stp x3, x4, [sp]
    cmp x2, #0
    mov x2, sp
    csel x2, xzr, x2, lt        // (negative: no end)
    mov x3, #0
    mov x4, #0
    mov x8, #SYS_ppoll
    svc #0
    mov rax, x0
    mov x0, t6
    mov x4, t7
    mov x3, x7
    add sp, sp, #16
    POP x2
.endm
.macro SYS_TIME                 // time(0): rax = the seconds since 1970
    mov t6, x0
    mov t7, x1
    sub sp, sp, #16
    mov x0, #0                  // CLOCK_REALTIME
    mov x1, sp
    mov x8, #SYS_clock_gettime
    svc #0
    ldr rax, [sp], #16
    mov x0, t6
    mov x1, t7
.endm
# The address of a symbol.
.macro LA reg, sym
    adrp \reg, \sym
    add \reg, \reg, :lo12:\sym
.endm
# push and pop: 16 bytes a register, so that sp stays aligned.
.macro PUSH reg
    str \reg, [sp, #-16]!
.endm
.macro POP reg
    ldr \reg, [sp], #16
.endm
# rdx:rax = rax * \reg as x86 `mul`, for the tests of an overflow that follow it there
# (jc): \hi = the upper half, rax = the lower.
.macro MULHI hi, reg
    umulh \hi, rax, \reg
    mul rax, rax, \reg
.endm


# `rep movsb` and its relatives: rdi, rsi, rcx as on x86, before and after.  They change t6,
# t7, x8 and, but for those that compare, no flag.  Where source and destination overlap,
# the copy is the one that goes byte by byte (or element by element) upwards.
.macro REP_COPY es, ld, st, r   // elements of 1 << \es bytes
    sub t6, rdi, rsi            // 16 bytes at a time when no byte of them is written before
    lsr t6, t6, #4              // it is read
    cbz t6, 2001f
    lsr t6, rcx, #4-\es
    cbz t6, 2001f
    sub rcx, rcx, t6, lsl #4-\es
2000: ldp t7, x8, [rsi], #16
    stp t7, x8, [rdi], #16
    sub t6, t6, #1
    cbnz t6, 2000b
2001: cbz rcx, 2003f
2002: \ld \r, [rsi], #1<<\es
    \st \r, [rdi], #1<<\es
    sub rcx, rcx, #1
    cbnz rcx, 2002b
2003:
.endm
.macro REP_MOVSB
    REP_COPY 0, ldrb, strb, t7w
.endm
.macro REP_MOVSW
    REP_COPY 1, ldrh, strh, t7w
.endm
.macro REP_MOVSD
    REP_COPY 2, ldr, str, t7w
.endm
.macro REP_MOVSQ
    REP_COPY 3, ldr, str, t7
.endm
.macro REP_FILL es, st, r
    cbz rcx, 2003f
2002: \st \r, [rdi], #1<<\es
    sub rcx, rcx, #1
    cbnz rcx, 2002b
2003:
.endm
.macro REP_STOSB
    REP_FILL 0, strb, eax
.endm
.macro REP_STOSD
    REP_FILL 2, str, eax
.endm
.macro REP_STOSQ
    REP_FILL 3, str, rax
.endm
# `repe cmps`: until two elements differ or rcx is 0; the flags are those of the last two (of
# a cmp here), and as they were when rcx was 0 from the start.  t6, t7.
.macro REPE_CMP es, ld, a, b
    cbz rcx, 2003f
2002: \ld \a, [rsi], #1<<\es
    \ld \b, [rdi], #1<<\es
    sub rcx, rcx, #1
    cmp \a, \b
    b.ne 2003f
    cbnz rcx, 2002b
2003:
.endm
.macro REPE_CMPSB
    REPE_CMP 0, ldrb, t6w, t7w
.endm
.macro REPE_CMPSD
    REPE_CMP 2, ldr, t6w, t7w
.endm
.macro REPE_CMPSQ
    REPE_CMP 3, ldr, t6, t7
.endm

# vmovmskps: the signs of the 4 floats in \v, or of the 8 in \lo and \hi, as bits 0 .. of \r.
# \t = a vector register to use and \h or \b its 16- or 8-bit name, \g = a general one.
.macro MOVMSK4 r, v, t, h, g
    MOVMSK8 \r, \v, \v, \t, \h, \g
    and \r, \r, #15
.endm
.macro MOVMSK8 r, lo, hi, t, h, g
    uzp2 \t\().8h, \lo\().8h, \hi\().8h    // the upper halves of the eight
    ushr \t\().8h, \t\().8h, #15
    xtn \t\().8b, \t\().8h                // a byte of 0 or 1 each
    umov \g, \t\().d[0]
    movz x8, #0x0102, lsl #48             // byte k times 1 << k, added up in the top byte
    movk x8, #0x0408, lsl #32
    movk x8, #0x1020, lsl #16
    movk x8, #0x4080
    mul \g, \g, x8
    lsr \g, \g, #56
    mov \r, \g\()w
.endm
# cvtsd2si and its relatives: \op = fcvtzs or fcvtns, \r = the integer, \v = the float, \a, \b
# = two registers to use, as wide as \r.  A NaN and what does not fit give 0x80...0 on x86; here the
# instruction gives 0 for the one and the nearest integer for the other.  Changes the flags.
.macro F2I op, r, v, a, b
    \op \r, \v
    fcmp \v, \v
    movn \a, #0
    lsr \a, \a, #1                        // 0x7f...f
    mvn \b, \a
    ccmp \r, \a, #4, vc                  // equal: not a number, or too large (2^31 - 1 itself is no
    csel \r, \b, \r, eq                  // f32, 2^63 - 1 no f64)
.endm

# Tensor table entry (64 bytes)
.equ T_NAME, 0          // pointer to the name bytes inside the mapped file
.equ T_NLEN, 8          // name length
.equ T_TYPE, 16         // ggml type id (u32)
.equ T_NDIM, 20         // number of dimensions (u32)
.equ T_DIMS, 24         // 4 x u64, unused dimensions are 1
.equ T_DATA, 56         // pointer to the tensor data
.equ T_SHIFT, 6
.equ MAX_TENSORS, 4096
.equ MAX_CTX, 262144     // tokens of context
.equ NG_BITS, 19         // the table of the copy drafts has 1 << NG_BITS places (gen.s), twice MAX_CTX
.equ TMAX_L, 7
.equ TMAX, 1 << TMAX_L   // tokens per batch (src/defs.inc; the port is built for 128 only)
.equ N_PARK, 16          // the most kept conversations -c allows (zpark.s)
.equ FB_N, 4             // the most requests the server computes at a time (fiber.s), option -R
.equ RQ_N, 13            // request buffers of the server: PQ_N of http.s + FB_N + 1
.equ RQ_KEY, 0           // an entry of rq_tab (zserve.s): the buffer of the request (req), 0 = none yet
.equ RQ_FLAG, 8          // bits, see below; 0 = the request in that buffer has not begun
.equ RQ_T0, 16           // t_start of its first start,
.equ RQ_MADE, 24         // created of its first start,
.equ RQ_CACHED, 32       // n_cached and
.equ RQ_SHARED, 40       // n_shared as they were when it was first matched,
.equ RQ_SENT, 48         // now_ms when the last chunk without text was sent (first: when it
                         # went into the queue, or RQ_T0 for one that did not)
.equ RQ_ID, 56           // the number of its id (zreq.s)
.equ RQ_BODY, 64         // its document, of one that went into the queue
.equ RQ_POS, 72          // how far its prompt was read when it last gave way (y_left)
.equ RQ_SIZE, 80
.equ RQB_BEGUN, 0        // RQ_T0, RQ_MADE and RQ_SENT are set
.equ RQB_SAVED, 1        // it was saved for -L, RQ_SHARED is set
.equ RQB_COUNTED, 2      // RQ_CACHED is set
.equ RQB_HEAD, 3         // the head of its response was sent (then RQ_MADE is set)
.equ RQB_NAMED, 4        // RQ_ID is set
.equ RQB_NOFIT, 5        // the line about its tool list was written
.equ RQB_CUT, 6          // a tool call of its answer was cut
.equ RQB_QUEUED, 7       // it went into the queue: RQ_BODY is set, and RQ_SENT
.equ RQB_STREAM, 8       // it is a stream that will get no error with a status
.equ RQB_MUTE, 9         // it was looked at in the queue: nothing is sent to it there
.equ RQB_LONG, 10        // it was looked at there: its prompt might be too long (sv_known)
.equ RQB_MATCHED, 11     // since it last began its prompt was matched: the sequence is its own (y_left)
.equ RQB_SYS, 12         // it is a decision (POST /v1/systemone, zzsys.s), not a chat request
.equ N_SLOT, 8*TMAX+64   // activation slots of a product: the experts take token * 8 + rank
.equ MAX_SEG, 1280       // segments of a product: {first row ptr, rows, pairs, first pair ptr}
.equ KM_PAIRS, 32        // activations a kernel for several takes in one call (its frame)
.equ MAX_PAIR, 2560      // activation / result pairs of a product: {y, q, d, bs}
.equ SEL_MAX, 2056       // cache cells one token attends to: 512 pools of 4, and the tail
.equ ATT_CH, 128         // cells per row of the attention score job
.equ ATT_NCH, 17         // such rows per token: SEL_MAX / ATT_CH, rounded up

# Metadata table entry (32 bytes)
.equ K_KEY, 0           // pointer to the key bytes
.equ K_KLEN, 8          // key length
.equ K_TYPE, 16         // gguf value type
.equ K_VAL, 24          // pointer to the value
.equ K_SHIFT, 5
# The kinds of tokenizers, by tokenizer.ggml.pre of the file (tk_kind)
.equ TK_QWEN4, 0         // "qwen4", or a file that names none
.equ TK_QWEN2, 1
.equ TK_LLAMA, 2         // "llama-bpe"
.equ TK_SMAUG, 3         // "smaug-bpe"
.equ TK_REFACT, 4        // "refact"
.equ TK_QWEN35, 5        // "qwen35"
.equ TK_GPT2, 6          // "granite-docling"
.equ TK_TEKKEN, 7        // "tekken"
.equ TK_SPM, 8           // "llama" in tokenizer.ggml.model
.equ TK_MINI, 9          // "minicpm5"
.equ TK_SEED, 10         // "seed-coder"
.equ TK_FALCON, 11       // "falcon3"
.equ MAX_KVS, 1024

# ggml tensor types used by the model
.equ GT_F32, 0
.equ GT_F16, 1
.equ GT_Q5_0, 6
.equ GT_Q5_1, 7
.equ GT_Q8_0, 8
.equ GT_Q4_K, 12
.equ GT_Q5_K, 13
.equ GT_Q6_K, 14
.equ GT_Q4KP, 15        // private: Q4_K, Q5_K, Q6_K blocks with the weights of every two
.equ GT_Q5KP, 16        // sub-blocks interleaved, see model_localize and the K kernels (in a
.equ GT_Q6KP, 17        // file these numbers are types the engine does not read)
.equ GT_IQ4_NL, 20
.equ GT_BF16, 30
.equ GT_Q8R, 31         // private: Q8_0 rows rearranged in memory, see model_localize
.equ GT_N6, 32          // private, lossy, off by default: Q8_0 rows stored with 6, 5 or 4 bits
.equ GT_N5, 33          // per value (option -q), see model_localize and kern_n*
.equ GT_N4, 34

# View a kernel or a post-op gets of one segment / activation pair of a product
.equ SEG_W, 0                       // kernel view of one segment / activation pair
.equ SEG_ROWS, 8
.equ SEG_Y, 16                      // result, one f32 per row
.equ SEG_Q, 24                      // activation: int8 (float kernel: the f32 vector)
.equ SEG_D, 32                      // activation scales
.equ SEG_BS, 40                     // activation sums per 16 (K-quant kernels)
# The table of the tools of a request (chat.s tg_build, gen.s tg_feed): per tool 32 bytes
# (name offset u32, name length u32, first parameter u32, parameters u32, mask of the
# required ones u64), per parameter 16 bytes (name offset u32, length u32, JSON types u32,
# required u32), then the names, decoded.
.equ TG_TMAX, 256
.equ TG_PMAX, 2048
.equ TG_POFF, TG_TMAX*32
.equ TG_NOFF, TG_POFF + TG_PMAX*16
.equ TG_NMAX, 65536
.equ TG_BUF, TG_NOFF + TG_NMAX
.equ TS_ST, 0                       // the reader of tool calls (tg_feed): its state,
.equ TS_LP, 8                       // the next byte of a fixed text,
.equ TS_LN, 16                      // the state after that text,
.equ TS_TOOL, 24                    // the tool of the call,
.equ TS_SEEN, 32                    // its required parameters given so far (bits),
.equ TS_CALLS, 40                   // calls finished,
.equ TS_WS, 48                      // white-space bytes in a row,
.equ TS_NL, 56                      // the last was a line feed,
.equ TS_VPOS, 64                    // bytes of "\n</parameter>\n" matched,
.equ TS_MASK, 72                    // JSON types the value may have,
.equ TS_NLEN, 80                    // the name being written: its length,
.equ TS_JS, 88                      // a reader of JSON for the value (56 bytes, see jc_step),
.equ TS_NBUF, 144                   // and the address of a name of the table that begins so
.equ TS_SB, 152                      // and the state of the schema the arguments are held to (zzzschema.s)
.equ TS_NODE, 160                    // the node of the value of a parameter in XML, 0: it is held to its types,
.equ TS_NUL, 168                     // and how much of "null" that value is so far (-1: it is another text)
.equ TS_SIZE, 400                   // (256 bytes from TS_NBUF on: the name itself lay there)
                                    // (256 bytes from TS_NBUF on: the name itself lay there)

# The reader of JSON (jc_step of gen.s).
.equ JC_DEPTH, 32                   // containers that may be open inside each other

# Section timer: ticks of the system's counter per category in `prof` (8 bytes each).
.equ P_HC, 0
.equ P_LIN, 1
.equ P_ATT, 2
.equ P_FFN, 3
.equ P_HEAD, 4
.equ P_PLE, 5
.equ P_MATVEC, 6
.equ P_TOTAL, 7
.equ P_N, 8
.equ P_JOBS, 8
.equ P_WAIT, 9

# The place of -b in opt_tab (main.s), and so its bit in the set of the options read.
.equ O_B, 1
