# AArch64.  Written by tools/a64/port.py from src/zreq.s: a change belongs there, or
# in tools/a64/hand/ (docs/arm64.md).  The registers have the names of a64/defs.inc.
#
# What the server does for each request beside the answer itself, added after chat.s and
# gen.s had their places:
#
# rq_chance   a request has random numbers and an id of its own
# rb_id       a text of the protocol with that id in the middle
# tg_nofit    a tool list that does not fit the table of the grammar is reported
# rq_types    tools whose schema cannot be kept to are reported
# tc_full, rq_end     a tool call whose text does not fit ends the answer, and the client
# is told so
# zr_save     -L: a request goes to two new files, or a line says why not
#
# The file is linked behind the kernels (docs/agent-engineering.md, Code placement).  The
# other files reach it through instructions of the same length; at every such place below
# stands what the code around it needs kept.  What is remembered of a request is in rq_tab
# (zserve.s), the constants of its entries are in defs.inc.
.include "defs.inc"

.equ ZR_LINE, 512                   // bytes for a line of numbers on stderr
.equ ZS_DIR, 4096                   // bytes for the name of the directory of -L: the system
# takes no longer path
.equ ZS_TRIES, 1000                 // numbers tried for a name that is not taken
.equ ZS_FRAME, 16 + 64 + ZS_DIR + 96 // clock; the message and the path; number and error

.section zvars,"aw",@nobits
.balign 8
zr_state:
    .skip 8                         // the state all random numbers of the server come from
zr_ready:
    .skip 8                         // 1: it is set

.text
zr_dev:
    .asciz "/dev/urandom"
    NAMED zr_m1, "inferasm: the tool list does not fit, the calls of this answer are not held to it: "
zr_m2:
    .asciz " whole tools, "
zr_m3:
    .asciz " parameters and "
zr_m4:
    .asciz " bytes of names were in when it was full, "
zr_m5:
    .asciz " tools were left\n"
    NAMED zr_t1, "inferasm: the calls of this answer are held to the types only, not to the schema, for "
zr_t2:
    .asciz " of the tools (the first is tool "
zr_t3:
    .asciz " of the parameters of the tools (the first is parameter "
zr_t4:
    .asciz " of tool "
zr_t5:
    .asciz "): "
zr_t6:
    .asciz "\n"
    NAMED zr_m6, "inferasm: a tool call was cut after "
zr_m7:
    .asciz " bytes, the answer ends there\n"
zr_m8:
    .asciz " (error "
zr_m9:
    .asciz ")\n"
.globl rq_chance, rq_name, rb_id, tg_nofit, rq_types, tc_full, rq_end, zr_save

# ---- random numbers and ids ----

# -> rax = 64 random bits, never the same twice in one run (splitmix64: a mix, one to one, of
# a sum that takes every value once).  Clobbers rcx.
.balign 4
zr_rand:
    PUSH x30
    adrp t1, zr_ready
    ldr t0, [t1, :lo12:zr_ready]
    cbnz t0, 1f
    bl zr_seed
1:  movz rax, #0x7c15
    movk rax, #0x7f4a, lsl #16
    movk rax, #0x79b9, lsl #32
    movk rax, #0x9e37, lsl #48
    adrp t1, zr_state
    ldr t0, [t1, :lo12:zr_state]
    add rax, rax, t0
    adrp t0, zr_state
    str rax, [t0, :lo12:zr_state]
    mov rcx, rax
    lsr rcx, rcx, #30
    eor rax, rax, rcx
    movz rcx, #0xe5b9
    movk rcx, #0x1ce4, lsl #16
    movk rcx, #0x476d, lsl #32
    movk rcx, #0xbf58, lsl #48
    mul rax, rax, rcx
    mov rcx, rax
    lsr rcx, rcx, #27
    eor rax, rax, rcx
    movz rcx, #0x11eb
    movk rcx, #0x1331, lsl #16
    movk rcx, #0x49bb, lsl #32
    movk rcx, #0x94d0, lsl #48
    mul rax, rax, rcx
    mov rcx, rax
    lsr rcx, rcx, #31
    eor rax, rax, rcx
    POP x30
    ret

# The first state, at the first request of a server: 8 bytes of /dev/urandom, which Linux and
# macOS have (getrandom is Linux's alone), on top of the clock, the processor's counter and
# the process id, which are all there is where it cannot be read.  Clobbers rax, rcx.
zr_seed:
    PUSH rbx
    PUSH rdx
    PUSH rsi
    PUSH rdi
    PUSH r11
    sub sp, sp, #16
    mov edi, #0                     // CLOCK_REALTIME
    mov rsi, sp
    SYSCALL SYS_clock_gettime
    ldr t0, [sp]
    movz t1, #0xca00
    movk t1, #0x3b9a, lsl #16
    mul rbx, t0, t1
    ldr t0, [sp, #8]
    add rbx, rbx, t0
    mrs t0, cntvct_el0
    mov eax, t0w
    lsr rdx, t0, #32
    lsl rdx, rdx, #32
    orr rax, rax, rdx
    movz rcx, #0xfd93
    movk rcx, #0x6659, lsl #16
    movk rcx, #0xfeb8, lsl #32
    movk rcx, #0xd6e8, lsl #48
    mul rax, rax, rcx
    eor rbx, rbx, rax
    SYSCALL SYS_getpid
    lsl rax, rax, #40
    eor rbx, rbx, rax
    LA rdi, zr_dev
    mov esi, #0x80000               // O_RDONLY | O_CLOEXEC
    mov edx, #0
    SYS_OPEN
    tbnz rax, #63, 2f
    mov rdi, rax
    mov eax, #0                     // read
    mov rsi, sp
    mov edx, #8
    SYSCALL SYS_read
    cmp rax, #8
    b.ne 1f
    ldr t0, [sp]
    eor rbx, rbx, t0
1:  mov eax, #3                     // close
    SYSCALL SYS_close
2:  adrp t0, zr_state
    str rbx, [t0, :lo12:zr_state]
    mov t0, #1
    adrp t1, zr_ready
    str t0, [t1, :lo12:zr_ready]
    add sp, sp, #16
    POP r11
    POP rdi
    POP rsi
    POP rdx
    POP rbx
    ret

# rq_start (zserve.s) ends here, so at every start of a request and before its settings are
# read.  Its random numbers begin at a place of their own (a "seed" then sets another): the
# state of the sampler is one per fiber, begins at a constant and would go on from the
# request before.  Its id is made at its first start and stays, so that the chunks of a
# stream that gave way have one.  Clobbers rax, rcx, rdx.
rq_chance:
    PUSH x30
    bl zr_rand
    orr rax, rax, #1                // (the sampler's state must not be 0)
    adrp t0, rng
    str rax, [t0, :lo12:rng]
    bl rq_ent
    mov rdx, rax

# The request with the entry rdx has an id from here on: a stream that hears of its request
# in the queue (sv_tell, zserve.s) gets it before the start.  Clobbers rax, rcx.
    b .Lrq_name_in
rq_name:
    PUSH x30
.Lrq_name_in:
    ldr t0, [rdx, #RQ_FLAG]
    ubfx t1, t0, #RQB_NAMED, #1
    cmp xzr, t1
    orr t0, t0, #(1 << RQB_NAMED)
    str t0, [rdx, #RQ_FLAG]
    b.lo 1f
    bl zr_rand
    str rax, [rdx, #RQ_ID]
1:  POP x30
    ret

# In sse_begin and chat_complete, in the place of rb_cstr: rsi = two zero-terminated strings,
# one behind the other; between them goes the id of the request, 16 hexadecimal digits.
# Clobbers rax, rcx, rdx, rsi, rdi (what rb_u64 clobbers, which follows at every place).
rb_id:
    PUSH x30
    bl rb_cstr                      // (leaves rsi at the zero)
    PUSH rsi
    bl rq_ent
    ldr rdx, [rax, #RQ_ID]
    adrp t0, rb_p
    ldr rdi, [t0, :lo12:rb_p]
    mov ecx, #16
1:  ror rdx, rdx, #60
    mov eax, edx
    and eax, eax, #15
    cmp eax, #10
    add esi, eax, #'0'
    add eax, eax, #('a'-10)
    csel eax, esi, eax, lo
    strb eax, [rdi]
    add rdi, rdi, #1
    subs ecx, ecx, #1
    b.ne 1b
    adrp t0, rb_p
    str rdi, [t0, :lo12:rb_p]
    POP rsi
    add rsi, rsi, #1
    POP x30
    b rb_cstr

# ---- lines of numbers on stderr ----

# The string rsi, or rax in decimal, to rdi, which moves on.  Clobbers rax, rcx, rdx, rsi.
zr_str:
1:  ldrb eax, [rsi]
    cbz eax, 2f
    strb eax, [rdi]
    add rsi, rsi, #1
    add rdi, rdi, #1
    b 1b
2:  ret

# The bytes from rsi to rdi to stderr.  Clobbers rax, rcx, rdx, rdi, r11.
zr_print:
    mov rdx, rdi
    sub rdx, rdx, rsi
    mov edi, #2
    SYSCALL SYS_write
    ret

# ---- tool lists and tool calls that do not fit ----

# tg_build (chat.s) jumps here from the places where the tool list does not fit the table of
# the grammar; rbx = the tool it is at.  tg_on is 0: the calls of this answer are not held to
# the list, as before.  A line with the numbers, once a request (one that gave way comes here
# again).  Ends as tg_build does, whose frame is on the stack.
tg_nofit:
    bl rq_ent
    ldr t0, [rax, #RQ_FLAG]
    ubfx t1, t0, #RQB_NOFIT, #1
    cmp xzr, t1
    orr t0, t0, #(1 << RQB_NOFIT)
    str t0, [rax, #RQ_FLAG]
    b.lo 9f
    mov r12d, #0                    // the tools from here on
1:  add r12, r12, #1
    mov rsi, rbx
    bl js_next
    mov rbx, rax
    cbnz rax, 1b
    sub sp, sp, #512
    mov rdi, sp
    // ZR_TEXT zr_m1
    LA rsi, zr_m1
    bl zr_str
    adrp t0, tg_nt
    ldr rax, [t0, :lo12:tg_nt]
    bl fmt_u64
    // ZR_TEXT zr_m2
    LA rsi, zr_m2
    bl zr_str
    adrp t0, tg_np
    ldr rax, [t0, :lo12:tg_np]
    bl fmt_u64
    // ZR_TEXT zr_m3
    LA rsi, zr_m3
    bl zr_str
    adrp t0, tg_nn
    ldr rax, [t0, :lo12:tg_nn]
    bl fmt_u64
    // ZR_TEXT zr_m4
    LA rsi, zr_m4
    bl zr_str
    mov rax, r12
    bl fmt_u64
    // ZR_TEXT zr_m5
    LA rsi, zr_m5
    bl zr_str
    mov rsi, sp
    bl zr_print
    add sp, sp, #512
9:  add sp, sp, #32
    POP r15
    POP r14
    POP r13
    POP r12
    POP rbp
    POP rbx
    POP x30
    ret

# When all tools of a request were looked at (jt_begin in zzcall.s, sa_params in zzzschema.s): those that are held to their
# types only, for their schema cannot be kept to.  A line with their number, and which is the first and why, once a request.
# The names are the client's and do not stand in it.  Clobbers all caller-saved registers.
rq_types:
    PUSH x30
    adrp t1, sa_down
    ldr t0, [t1, :lo12:sa_down]
    cbz t0, 9f
    bl rq_ent
    ldr t0, [rax, #RQ_FLAG]
    ubfx t1, t0, #13, #1
    cmp xzr, t1
    orr t0, t0, #0x2000
    str t0, [rax, #RQ_FLAG]
    b.lo 8f
    sub sp, sp, #512
    mov rdi, sp
    // ZR_TEXT zr_t1
    LA rsi, zr_t1
    bl zr_str
    adrp t0, sa_down
    ldr rax, [t0, :lo12:sa_down]
    bl fmt_u64
    adrp t1, sa_datp
    ldr t0, [t1, :lo12:sa_datp]
    cbnz t0, 1f
    // ZR_TEXT zr_t2
    LA rsi, zr_t2
    bl zr_str
    b 2f
1:
    // ZR_TEXT zr_t3
    LA rsi, zr_t3
    bl zr_str
    adrp t0, sa_datp
    ldr rax, [t0, :lo12:sa_datp]
    bl fmt_u64
    // ZR_TEXT zr_t4
    LA rsi, zr_t4
    bl zr_str
2:  adrp t0, sa_dat
    ldr rax, [t0, :lo12:sa_dat]
    bl fmt_u64
    // ZR_TEXT zr_t5
    LA rsi, zr_t5
    bl zr_str
    adrp t0, sa_dwhy
    ldr rsi, [t0, :lo12:sa_dwhy]
    bl zr_str
    // ZR_TEXT zr_t6
    LA rsi, zr_t6
    bl zr_str
    mov rsi, sp
    bl zr_print
    add sp, sp, #512
8:  adrp t0, sa_down
    str xzr, [t0, :lo12:sa_down]
9:  POP x30
    ret

# take_token (chat.s) jumps here when a token does not fit the buffer for the text of a tool
# call.  The answer ends as behind a stop string: chat_complete closes the call with the
# text it has.  Clobbers all caller-saved registers, as take_token.
tc_full:
    PUSH x30
    mov t0, #1
    adrp t1, stop_hit
    str t0, [t1, :lo12:stop_hit]
    bl rq_ent
    ldr t0, [rax, #RQ_FLAG]
    orr t0, t0, #(1 << RQB_CUT)
    str t0, [rax, #RQ_FLAG]
    sub sp, sp, #512
    mov rdi, sp
    // ZR_TEXT zr_m6
    LA rsi, zr_m6
    bl zr_str
    adrp t0, cap_p
    ldr rax, [t0, :lo12:cap_p]
    adrp t1, cap
    ldr t0, [t1, :lo12:cap]
    sub rax, rax, t0
    bl fmt_u64
    // ZR_TEXT zr_m7
    LA rsi, zr_m7
    bl zr_str
    mov rsi, sp
    bl zr_print
    add sp, sp, #512
    POP x30
    ret

# In chat_complete behind gen_done, where finish has its value: an answer that ended with a
# call that was cut has the finish_reason "length", not "tool_calls".  Clobbers rax, rcx.
rq_end:
    PUSH x30
    bl rq_ent
    ldr t0, [rax, #RQ_FLAG]
    tbz t0, #6, 1f
    LA rax, fr_length
    adrp t0, finish
    str rax, [t0, :lo12:finish]
1:  POP x30
    ret

# ---- -L ----

# The request document and the token ids of its prompt go to two new files of the directory
# req_dir, named by the wall clock in ms: <ms>.json as it came, and <ms>.ids, a u32
# (little-endian) for each token.  Where one of the two names is taken, both files get the
# next number that is free.  Nothing is overwritten, and there is no half of a pair: when
# one cannot be made or written to its end both are removed and a line on stderr names the
# file and the system's error number.  The answer goes on in every case.  Nothing happens
# without -L.  Keeps rbx, rbp, r12-r15; clobbers the other registers.
zr_save:
    PUSH x30
    adrp t1, req_dir
    ldr t0, [t1, :lo12:req_dir]
    cbz t0, 99f
    PUSH rbx
    PUSH rbp
    PUSH r12
    PUSH r13
    PUSH r14
    PUSH r15
    sub sp, sp, #4096
    sub sp, sp, #176
    mov edi, #0                     // CLOCK_REALTIME
    mov rsi, sp
    SYSCALL SYS_clock_gettime
    ldr t0, [sp]
    mov t1, #1000
    mul r15, t0, t1
    ldr rax, [sp, #8]
    mov edx, #0
    movz ecx, #0x4240
    movk ecx, #0xf, lsl #16
    udiv rax, rax, rcx
    add r15, r15, rax               // r15 = the number
    add rdi, sp, #16                // the message, and the path as its end
    LA rsi, e_reqsave
    mov ecx, #37
    REP_MOVSB
    mov rbp, rdi                    // rbp = the path
    add rcx, rdi, #4096
    adrp t0, req_dir
    ldr rsi, [t0, :lo12:req_dir]
1:  ldrb eax, [rsi]
    cbz eax, 2f
    cmp rdi, rcx
    b.hs 8f
    strb eax, [rdi]
    add rsi, rsi, #1
    add rdi, rdi, #1
    b 1b
2:  mov t0w, #'/'
    strb t0w, [rdi]
    add rdi, rdi, #1
    mov r12, rdi                    // r12 = where the number goes
    mov r14d, #ZS_TRIES
3:  mov rdi, r12
    mov rax, r15
    bl fmt_u64
    mov r13, rdi                    // r13 = where the name goes on
    bl zs_json
    bl zs_new
    tbnz rax, #63, 5f
    mov rbx, rax                    // rbx = the first file
    bl zs_ids
    bl zs_new
    tbnz rax, #63, 4f
    PUSH rax
    adrp t0, body
    ldr rsi, [t0, :lo12:body]
    bl cstr_len
    mov rdi, rbx
    bl zs_fill
    POP rdi
    mov rbx, rax                    // rbx = 0, or the error
    adrp t0, ids
    ldr rsi, [t0, :lo12:ids]
    adrp t0, n_ids
    ldr rdx, [t0, :lo12:n_ids]
    lsl rdx, rdx, #2
    bl zs_fill
                                    // (the name on the line is that of the file that failed)
    tbnz rbx, #63, 6f
    mov rbx, rax
    tbz rax, #63, 9f
    bl zs_json
    bl zs_unlink
    bl zs_ids
    bl zs_unlink
    b 7f
6:  bl zs_ids
    bl zs_unlink
    bl zs_json
    bl zs_unlink
    b 7f
4:  mov t0, rbx                     // the second cannot be made: the first goes
    mov rbx, rax
    mov rax, t0
    mov rdi, rax
    SYSCALL SYS_close
    bl zs_json
    bl zs_unlink
    bl zs_ids
    mov rax, rbx
5:  mov rbx, rax
    cmn rax, #17                    // EEXIST
    b.ne 7f
    add r15, r15, #1
    subs r14d, r14d, #1
    b.ne 3b
7:  mov rdi, r13                    // the line: rbx = the error
71: ldrb t0w, [rdi]
    cbz t0w, 72f
    add rdi, rdi, #1
    b 71b
8:  mov rbx, #-36                   // ENAMETOOLONG
72:
    // ZR_TEXT zr_m8
    LA rsi, zr_m8
    bl zr_str
    mov rax, rbx
    neg rax, rax
    bl fmt_u64
    // ZR_TEXT zr_m9
    LA rsi, zr_m9
    bl zr_str
    add rsi, sp, #16
    bl zr_print
9:  add sp, sp, #4096
    add sp, sp, #176
    POP r15
    POP r14
    POP r13
    POP r12
    POP rbp
    POP rbx
99: POP x30
    ret

# The end of the path at rbp, from r13 on.
zs_json:
    movz t0w, #0x6a2e               // ".json"
    movk t0w, #0x6f73, lsl #16
    str t0w, [r13]
    mov t0w, #0x006e
    strh t0w, [r13, #4]
    ret
zs_ids:
    movz t0w, #0x692e               // ".ids"
    movk t0w, #0x7364, lsl #16
    str t0w, [r13]
    strb wzr, [r13, #4]
    ret

# The file rbp, which must not exist, for writing, mode 0600 -> rax = its number or an error.
# Clobbers rcx, rdx, rsi, rdi, r11.
zs_new:
    mov eax, #2
    mov rdi, rbp
    movz esi, #0xc1                 // O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC
    movk esi, #0x8, lsl #16
    mov edx, #0x180
    SYS_OPEN
    ret

zs_unlink:
    mov eax, #87                    // unlink
    mov rdi, rbp
    SYS_UNLINK
    ret

# Write rdx bytes at rsi to the file edi and close it -> rax = 0, or the first error.
# Clobbers rcx, rdx, rsi, rdi, r8, r11.
zs_fill:
    mov r8d, #0
1:  cbz rdx, 3f
    SYSCALL SYS_write
    cmn rax, #4                     // EINTR: again
    b.eq 1b
    cmp rax, #0
    b.eq 2f
    b.mi 21f
    add rsi, rsi, rax
    sub rdx, rdx, rax
    b 1b
2:  mov eax, #-5                    // nothing written, and no error: EIO
    sxtw rax, eax
21: mov r8, rax
3:  mov eax, #3                     // close: some file systems tell of a full disk here
    SYSCALL SYS_close
    cmn rax, #4
    b.eq 4f
    tbz rax, #63, 4f
    cmp r8, #0
    csel r8, rax, r8, eq
4:  mov rax, r8
    ret
