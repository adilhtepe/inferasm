# Shared constants. Included by every source file.
.intel_syntax noprefix

# MACOS (the macOS build, see macos.s): the engine keeps its Linux system calls, and the
# instruction becomes a call of the layer that makes the macOS call for it.  The layer
# keeps every register a Linux system call keeps (all but rax, rcx and r11).
.ifdef MACOS
.macro syscall
    call os_call
.endm
.endif

# A text that names the program.  Until D107 the program was q4asm, and such a text lay
# among the constants or the code of its file.  The name of now is three bytes longer, and
# a longer text would have moved what lies behind it.  So the text lies in a section of its
# own, zmsg, which the linker puts behind the constants of all files, and in its old place
# stay as many bytes as it had before (0xcc: where the place is among code, T-PLACE reads
# them as padding):
#
#     MSG_IN
#   label: .ascii / .asciz ..., with the .equ of its length where there is one
#     MSG_OUT <how often the name stands in it; 1 if left out>
#
# NAMED label, "text" [, times] is the three for one .asciz without a quotation mark in it.
# A new text needs none of this: it has no old place.
.macro MSG_IN
    .pushsection zmsg, "a", @progbits
    .set .Lmsg_at, .
.endm
.macro MSG_OUT times=1
    .set .Lmsg_len, . - .Lmsg_at
    .popsection
    .skip .Lmsg_len - 3 * \times, 0xcc
.endm
.macro NAMED label, text, times=1
    MSG_IN
\label: .asciz "\text"
    MSG_OUT \times
.endm

.equ SYS_write, 1
.equ SYS_open, 2
.equ SYS_fstat, 5
.equ SYS_mmap, 9
.equ SYS_munmap, 11
.equ SYS_exit, 231          # exit_group: ends all threads

# Tensor table entry (64 bytes)
.equ T_NAME, 0          # pointer to the name bytes inside the mapped file
.equ T_NLEN, 8          # name length
.equ T_TYPE, 16         # ggml type id (u32)
.equ T_NDIM, 20         # number of dimensions (u32)
.equ T_DIMS, 24         # 4 x u64, unused dimensions are 1
.equ T_DATA, 56         # pointer to the tensor data
.equ T_SHIFT, 6
.equ MAX_TENSORS, 4096
.equ MAX_CTX, 262144     # tokens of context
.equ NG_BITS, 19         # the table of the copy drafts has 1 << NG_BITS places (gen.s), twice MAX_CTX
.ifdef BATCH_256          # (make BATCH=256, D192; more than CK_STEP of gen.s it cannot be)
.equ TMAX_L, 8
.else
.equ TMAX_L, 7
.endif
.equ TMAX, 1 << TMAX_L   # tokens per batch
.equ N_PARK, 16          # the most kept conversations -c allows (zpark.s)
.equ FB_N, 4             # the most requests the server computes at a time (fiber.s), option -R
.equ RQ_N, 13            # request buffers of the server: PQ_N of http.s + FB_N + 1
.equ RQ_KEY, 0           # an entry of rq_tab (zserve.s): the buffer of the request (req), 0 = none yet
.equ RQ_FLAG, 8          # bits, see below; 0 = the request in that buffer has not begun
.equ RQ_T0, 16           # t_start of its first start,
.equ RQ_MADE, 24         # created of its first start,
.equ RQ_CACHED, 32       # n_cached and
.equ RQ_SHARED, 40       # n_shared as they were when it was first matched,
.equ RQ_SENT, 48         # now_ms when the last chunk without text was sent (first: when it
                         # went into the queue, or RQ_T0 for one that did not)
.equ RQ_ID, 56           # the number of its id (zreq.s)
.equ RQ_BODY, 64         # its document, of one that went into the queue
.equ RQ_POS, 72          # how far its prompt was read when it last gave way (y_left)
.equ RQ_SIZE, 80
.equ RQB_BEGUN, 0        # RQ_T0, RQ_MADE and RQ_SENT are set
.equ RQB_SAVED, 1        # it was saved for -L, RQ_SHARED is set
.equ RQB_COUNTED, 2      # RQ_CACHED is set
.equ RQB_HEAD, 3         # the head of its response was sent (then RQ_MADE is set)
.equ RQB_NAMED, 4        # RQ_ID is set
.equ RQB_NOFIT, 5        # the line about its tool list was written
.equ RQB_CUT, 6          # a tool call of its answer was cut
.equ RQB_QUEUED, 7       # it went into the queue: RQ_BODY is set, and RQ_SENT
.equ RQB_STREAM, 8       # it is a stream that will get no error with a status
.equ RQB_MUTE, 9         # it was looked at in the queue: nothing is sent to it there
.equ RQB_LONG, 10        # it was looked at there: its prompt might be too long (sv_known)
.equ RQB_MATCHED, 11     # since it last began its prompt was matched: the sequence is its own (y_left)
.equ RQB_SYS, 12         # it is a decision (POST /v1/systemone, zzsys.s), not a chat request
.equ RQB_TYPES, 13       # the line about tools held to their types only was written
.equ N_SLOT, 8*TMAX+64   # activation slots of a product: the experts take token * 8 + rank
.equ MAX_SEG, 10*TMAX    # segments of a product: {first row ptr, rows, pairs, first pair ptr}
.equ MAX_PAIR, 20*TMAX   # activation / result pairs of a product: {y, q, d, bs}
.equ SEL_MAX, 2056       # cache cells one token attends to: 512 pools of 4, and the tail
.equ ATT_CH, 128         # cells per row of the attention score job
.equ ATT_NCH, 17         # such rows per token: SEL_MAX / ATT_CH, rounded up

# Metadata table entry (32 bytes)
.equ K_KEY, 0           # pointer to the key bytes
.equ K_KLEN, 8          # key length
.equ K_TYPE, 16         # gguf value type
.equ K_VAL, 24          # pointer to the value
.equ K_SHIFT, 5
# The kinds of tokenizers, by tokenizer.ggml.pre of the file (tk_kind)
.equ TK_QWEN4, 0         # "qwen4", or a file that names none
.equ TK_QWEN2, 1
.equ TK_LLAMA, 2         # "llama-bpe"
.equ TK_SMAUG, 3         # "smaug-bpe"
.equ TK_REFACT, 4        # "refact"
.equ TK_QWEN35, 5        # "qwen35"
.equ TK_GPT2, 6          # "granite-docling"
.equ TK_TEKKEN, 7        # "tekken"
.equ TK_MINI, 9          # "minicpm5"
.equ TK_SEED, 10         # "seed-coder"
.equ TK_FALCON, 11       # "falcon3"
.equ TK_SPM, 8           # "llama" in tokenizer.ggml.model (zzspm.s)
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
.equ GT_Q4KP, 15        # private: Q4_K, Q5_K, Q6_K blocks with the weights of every two
.equ GT_Q5KP, 16        # sub-blocks interleaved, see model_localize and the K kernels (in a
.equ GT_Q6KP, 17        # file these numbers are types the engine does not read)
.equ GT_IQ4_NL, 20
.equ GT_BF16, 30
.equ GT_Q8R, 31         # private: Q8_0 rows rearranged in memory, see model_localize
.equ GT_N6, 32          # private, lossy, off by default: Q8_0 rows stored with 6, 5 or 4 bits
.equ GT_N5, 33          # per value (option -q), see model_localize and kern_n*
.equ GT_N4, 34

# Section timer: cycles per category in `prof` (8 bytes each).  Clobbers rax, rdx.
.macro PROF_ON i
    rdtsc
    shl rdx, 32
    or rax, rdx
    sub [rip+prof+8*\i], rax
.endm
# The section of the forward pass that the job times of pool_rows are booked to.
.macro SEC i
    mov qword ptr [rip+prof_sec], \i
.endm
.macro PROF_OFF i
    rdtsc
    shl rdx, 32
    or rax, rdx
    add [rip+prof+8*\i], rax
.endm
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

# View a kernel or a post-op gets of one segment / activation pair of a product
.equ SEG_W, 0                       # kernel view of one segment / activation pair
.equ SEG_ROWS, 8
.equ SEG_Y, 16                      # result, one f32 per row
.equ SEG_Q, 24                      # activation: int8 (float kernel: the f32 vector)
.equ SEG_D, 32                      # activation scales
.equ SEG_BS, 40                     # activation sums per 16 (K-quant kernels)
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
.equ TS_ST, 0                       # the reader of tool calls (tg_feed): its state,
.equ TS_LP, 8                       # the next byte of a fixed text,
.equ TS_LN, 16                      # the state after that text,
.equ TS_TOOL, 24                    # the tool of the call,
.equ TS_SEEN, 32                    # its required parameters given so far (bits),
.equ TS_CALLS, 40                   # calls finished,
.equ TS_WS, 48                      # white-space bytes in a row,
.equ TS_NL, 56                      # the last was a line feed,
.equ TS_VPOS, 64                    # bytes of "\n</parameter>\n" matched,
.equ TS_MASK, 72                    # JSON types the value may have,
.equ TS_NLEN, 80                    # the name being written: its length,
.equ TS_JS, 88                      # a reader of JSON for the value (56 bytes, see jc_step),
.equ TS_NBUF, 144                   # and the address of a name of the table that begins so
.equ TS_SB, 152                     # and the state of the schema the arguments are held to (zzzschema.s)
.equ TS_NODE, 160                    # the node of the value of a parameter in XML, 0: it is held to its types,
.equ TS_NUL, 168                     # and how much of "null" that value is so far (-1: it is another text)
.equ TS_SIZE, 400                   # (256 bytes from TS_NBUF on: the name itself lay there)

# The states of the reader of JSON (gen.s jc_step; 56 bytes: the state, a count, the depth, a bit for each
# container, whether the string is a key, the rest of a word, white space in a row).
.equ JM_TOP, 0                      # before the object: '{'
.equ JM_VALUE, 1                    # a value must come
.equ JM_ARR0, 2                     # after '[': a value or ']'
.equ JM_OBJ0, 3                     # after '{': a key or '}'
.equ JM_KEY, 4                      # after ',' in an object: a key
.equ JM_COLON, 5                    # after a key: ':'
.equ JM_AFTER, 6                    # after a value: ',' or the end of the container
.equ JM_STR, 7
.equ JM_ESC, 8
.equ JM_HEX, 9
.equ JM_UTF, 10
.equ JM_MINUS, 11
.equ JM_ZERO, 12
.equ JM_INT, 13
.equ JM_DOT, 14
.equ JM_FRAC, 15
.equ JM_E, 16
.equ JM_ESIGN, 17
.equ JM_EXP, 18
.equ JM_LIT, 19
.equ JM_DONE, 20
.equ JC_DEPTH, 32
.equ JC_WS, 32                      # at most so many white-space bytes in a row between the parts
# Those of the reader of tool calls (gen.s tg_feed), and of that of calls in JSON (zzcall.s).
.equ TG_CONTENT, 0                  # states of the reader
.equ TG_LIT, 1                      # a fixed text, then the state TS_LN
.equ TG_FNAME, 2                    # the name of the tool
.equ TG_ARGS, 3                     # '<' of a parameter or of the end of the function
.equ TG_ARGS2, 4                    # 'p' or '/' after it
.equ TG_PNAME, 5                    # the name of a parameter
.equ TG_VSTR, 6                     # a value that is text, to "\n</parameter>\n"
.equ TG_VJSON, 7                    # a value that is JSON
.equ TG_VTAIL, 8                    # white space after it, then "</parameter>\n"
.equ TG_ETC, 9                      # the token </tool_call>
.equ TG_AFTER, 10                   # after a call
.equ JT_OPEN, 11                    # behind <tool_call>: white space, then '{'
.equ JT_IN, 12                      # in the object
.equ JT_TAIL, 13                    # behind it: white space, then the token </tool_call>
.equ JT_START, 14                   # before an answer that may be a call without a mark (Llama 3's): TS_LN 1 in the states
                                    # behind it, as long as the text may still be any other
                                    # Those of Mistral's calls (zzmtool.s):
.equ JT_NAME, 15                    # the name of the tool, behind the mark
.equ JT_MARK, 16                    # the letters of [ARGS] or [CALL_ID]
.equ JT_ID, 17                      # the id
.equ JT_ARR, 18                     # Nemo's: before the bracket that opens the array,
.equ JT_NEXT, 19                    # and behind one of its calls
                                    # Those of the calls of MiMo and MiniCPM5 (zzxcall.s):
.equ XC_WORD, 20                    # a fixed text, then the state TS_LN
.equ XC_LEAD, 21                    # white space, then a fixed text
.equ XC_NAME, 22                    # the name of the tool
.equ XC_ARGS, 23                    # white space, then a parameter or the end of the function
.equ XC_TAG, 24                     # which of the two, behind '<'
.equ XC_KEY, 25                     # the name of a parameter
.equ XC_VSTR, 26                    # a value that is text, to the text TS_NBUF
.equ XC_JSON, 27                    # a value that is JSON
                                    # Those of the header of a call in a channel (zzzjserve.s, hy_feed):
.equ HC_NEXT, 28                    # behind "<|end|>" of a call: the token <|start|>
.equ HC_ROLE, 29                    # blanks, then a fixed text
.equ HC_FN, 30                      # the fixed text, then the state TS_LN
.equ HC_NAME, 31                    # the name of the tool
.equ HC_CHAN, 32                    # behind <|channel|>: blanks, then "commentary" or "analysis"
.equ HC_REST, 33                    # what else a header says ("json"), up to <|message|>
.equ HC_ASK, 34                     # behind the role of a further call, or its channel: a blank and "to=functions."
.equ JT_ANY, 24                     # in the entry of a tool: the types of what other keys give, 0: none may come

# The place of -b in opt_tab (main.s), and so its bit in the set of the options read.
.equ O_B, 1
