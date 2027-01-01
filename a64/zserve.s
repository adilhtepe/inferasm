# AArch64.  Written by tools/a64/port.py from src/zserve.s: a change belongs there, or
# in tools/a64/hand/ (docs/arm64.md).  The registers have the names of a64/defs.inc.
#
# Requests that wait: what http.s, chat.s and fiber.s gained for them after their code had
# its place.
#
# rq_*        what is remembered of a request from its first start to its end, also while
# it lies in the queue again because it gave way to a short one (feed_check)
# ka_*        a stream gets its head and empty chunks while its prompt is read, so that a
# client that waits a limited time for the next byte does not give up
# sv_door     the same for the streams that lie in the queue
# sv_reply    a stream that has its head is not given a second one, nor a status
# sv_chat     a request whose client left while it was in the queue is not begun
# sv_switch   a request that begins like the one another fiber reads waits for that
# reading and goes on from a copy of it (the fork)
# y_left, y_slice         how often a long prompt gives way, and after how long
# sv_431, sv_noconn       a header without an end; an accept that goes on failing
#
# The file is linked behind the kernels (its name sorts behind zk_vnni.s), so that no code
# before it moves (docs/agent-engineering.md, Code placement).  The other files reach it
# through instructions of the same length; at every such place below stands what the code
# around it needs kept.  The variables are in zvars, behind .bss.
.include "defs.inc"

.equ KA_MS, 10000                   // a chunk every so many milliseconds while a prompt is read
# or waits
.equ SV_MOST, MAX_CTX - 1024        // sv_fits: tokens a prompt may have at the most, for a promise
.equ KA_LONG, 24                    // so many times KA_MS a stream lies in the queue before it gets
# chunks although its prompt might be too long (sv_door)
.equ Y_SLICE, 30000                 // ms of reading before a prompt that gave way does so again,
.equ Y_LONG, 60000                  // and from its last interruption but one on
.equ Y_STEP, 256                    // tokens that must be read between two of these (the server reads
# some 40 a second when two requests read)
.equ AC_WAIT, 100                   // ms before accept is called again after an error,
.equ AC_NEW, 60000                  // and without an error before the next one is named again
.equ CK_STEP, 256                   // as in gen.s: gen_feed takes a checkpoint at its multiples
.equ SV_WAIT, 1024                  // tokens of reading a wait must save,
.equ SV_FORK, 512                   // and a copy of what another fiber holds
.equ SV_ST, 4                       // fb_state of a fiber that waits in sv_switch (fiber.s)

.section zvars,"aw",@nobits
.balign 8
.globl ka_ms
ka_ms:
    .skip 8                         // not 0: in the place of KA_MS (tests/serve_stub.s)
rq_tab:
    .skip RQ_N*RQ_SIZE              // one entry for every request buffer of http.s (defs.inc)
.globl sv_most, sv_fits
sv_most:
    .skip 8                         // not 0: in the place of SV_MOST (tests/serve_stub.s)
ac_last:
    .skip 8                         // now_ms of the last error of accept, 0 = none yet
sv_f:
    .skip 8                         // sv_switch: the fiber that is looked at,
sv_best:
    .skip 8                         // the furthest checkpoint another one has for this prompt,
sv_next:
    .skip 8                         // the furthest of the others but that one,
sv_from:
    .skip 8                         // and which has the first (run_idle, park_need: they do not touch these)

.text
    NAMED sv_m1, "inferasm: a request that waited was dropped, its client had left ("
sv_m2:
    .asciz " bytes)\n"
    NAMED sv_m3, "inferasm: went on from "
sv_m4:
    .asciz " tokens that were read for another request, after a wait of "
sv_m5:
    .asciz " ms\n"
    NAMED sv_m6, "inferasm: cannot take a connection (error "
sv_m7:
    .asciz " of accept); trying again until it can\n"
sv_data:
    .asciz "data: "
sv_done:
    .asciz "\n\ndata: [DONE]\n\n"
st_431:
    .asciz "431 Request Header Fields Too Large"
j_431:
    .asciz "{\"error\":{\"message\":\"the header of the request does not end within 16 MiB\",\"type\":\"invalid_request_error\"}}"
.globl rq_queued, sv_door, sv_reply, sv_431, sv_noconn
.globl y_left, y_slice
.globl rq_ent, rq_new, rq_free, rq_start, rq_save, rq_cached, ka_check, ka_head, sv_chat, sv_switch

# ---- what is remembered of a request ----

# -> rax = the entry of the request in the buffer req (rq_find: in the buffer rcx).  The
# buffers are made once (serve in http.s, PQ_N + 3 of them, which http.s compares with
# RQ_N), so every one has an entry from its first use on.  Clobbers rcx.
.balign 4
rq_ent:
    adrp t0, req
    ldr rcx, [t0, :lo12:req]
rq_find:
    LA rax, rq_tab
1:  ldr t0, [rax]
    cmp t0, rcx
    b.eq 3f
    ldr t0, [rax]
    cbz t0, 2f
    add rax, rax, #RQ_SIZE
    b 1b
2:  str rcx, [rax]
3:  ret

# In handle (http.s), in the place of the load of rsi before the read of a new request's
# bytes: -> rsi = req, and nothing is known of the request.  Keeps all registers but rcx
# (the system call that follows clobbers it): rax and rdi are arguments of that call.
rq_new:
    PUSH x30
    PUSH rax
    bl rq_ent
    str xzr, [rax, #RQ_FLAG]
    str xzr, [rax, #RQ_POS]
    POP rax
    adrp t0, req
    ldr rsi, [t0, :lo12:req]
    POP x30
    ret

# In serve and f1_main (http.s), where the buffer of a request that has ended goes back to
# the free ones, in the place of the load of rdx: -> rdx = req, and its entry is empty.
# Keeps all other registers (rax and rcx are in use there).
rq_free:
    PUSH x30
    PUSH rax
    PUSH rcx
    bl rq_ent
    str xzr, [rax, #RQ_FLAG]
    POP rcx
    POP rax
    adrp t0, req
    ldr rdx, [t0, :lo12:req]
    POP x30
    ret

# In chat_complete, in the place of the store of created: rax = the wall clock in seconds.
# A request that begins again keeps created and t_start of its first start: the chunks of
# one stream name one time, and the log line counts from there (so the time of its prompt
# has the pauses in it).  One that comes out of the queue for the first time keeps the time
# of its last chunk, or of its arrival, so that the next comes in time; and `created`, when
# a chunk that was sent there has named it.  Clobbers rax, rcx, rdx (nothing is held in a
# register there but rdi, which is saved in body, and the callee-saved ones).
rq_start:
    PUSH x30
    mov rdx, rax
    bl rq_ent
    ldr rcx, [rax, #RQ_T0]
    ldr t0, [rax, #RQ_FLAG]
    ubfx t1, t0, #RQB_BEGUN, #1
    cmp xzr, t1
    orr t0, t0, #(1 << RQB_BEGUN)
    str t0, [rax, #RQ_FLAG]
    b.lo 1f
    adrp t0, t_start
    ldr rcx, [t0, :lo12:t_start]
    str rcx, [rax, #RQ_T0]
    ldr t0, [rax, #RQ_FLAG]
    tbnz t0, #3, 1f
    str rdx, [rax, #RQ_MADE]
    ldr t0, [rax, #RQ_FLAG]
    tbnz t0, #7, 1f
    str rcx, [rax, #RQ_SENT]
1:  adrp t0, t_start
    str rcx, [t0, :lo12:t_start]
    ldr rdx, [rax, #RQ_MADE]
    adrp t0, created
    str rdx, [t0, :lo12:created]
    POP x30                         // its random numbers and its id (zreq.s)
    b rq_chance

# In chat_complete, in the place of the call that saved a request; n_shared has just been
# set.  A request is saved for -L once, and what it shared with a sequence when it was first
# matched stays its n_shared: later the sequence is what it computed itself.
# Keeps rbx, r12-r15 (as zr_save); clobbers the other registers.
rq_save:
    PUSH x30
    bl rq_ent
    ldr t0, [rax, #RQ_FLAG]
    ubfx t1, t0, #RQB_SAVED, #1
    cmp xzr, t1
    orr t0, t0, #(1 << RQB_SAVED)
    str t0, [rax, #RQ_FLAG]
    b.lo 1f
    adrp t0, n_shared
    ldr rcx, [t0, :lo12:n_shared]
    str rcx, [rax, #RQ_SHARED]
    POP x30
    b zr_save
1:  ldr rcx, [rax, #RQ_SHARED]
    adrp t0, n_shared
    str rcx, [t0, :lo12:n_shared]
    POP x30
    ret

# In chat_complete, in the place of the store of n_cached: rbx = the tokens the prompt goes
# on from.  What a request that begins again finds beyond its first number is its own work
# and not reported as cached.  Clobbers rax, rcx (neither is in use there; rbx and r12 are).
rq_cached:
    PUSH x30
    bl rq_ent
    mov rcx, rbx
    ldr t0, [rax, #RQ_FLAG]
    orr t0, t0, #(1 << RQB_MATCHED)
    str t0, [rax, #RQ_FLAG]
    ldr t0, [rax, #RQ_FLAG]
    ubfx t1, t0, #RQB_COUNTED, #1
    cmp xzr, t1
    orr t0, t0, #(1 << RQB_COUNTED)
    str t0, [rax, #RQ_FLAG]
    b.hs 1f
    ldr t0, [rax, #RQ_CACHED]
    cmp rcx, t0
    ldr t0, [rax, #RQ_CACHED]
    csel rcx, t0, rcx, hi
1:  str rcx, [rax, #RQ_CACHED]
    adrp t0, n_cached
    str rcx, [t0, :lo12:n_cached]
    POP x30
    ret

# ---- a long prompt that gives way ----

# In serve (http.s), where a request that gave way goes back into the queue: -> rdx = how many
# times it may do so again.  One less than before; but from the last one on it stays at one as
# long as every slice has read Y_STEP tokens beyond all slices before it.  So a prompt that takes an
# hour lets short requests pass until its end, and one that does not get on (its sequence was
# not kept, and it began again) ends by not giving way: there are at the most MAX_CTX / Y_STEP
# further slices.  A request that gave way while it waited (sv_switch), before it was matched, has
# read nothing and lost nothing, and the sequence there is another one's: that is not
# counted.  Its waits end with the reading of another fiber.  Keeps all other registers.
y_left:
    PUSH x30
    PUSH rax
    PUSH rcx
    bl rq_ent
    adrp t0, cur_y
    ldr rdx, [t0, :lo12:cur_y]
    ldr t0, [rax, #RQ_FLAG]
    ubfx t1, t0, #RQB_MATCHED, #1
    cmp xzr, t1
    and t0, t0, #0xfffffffffffff7ff
    str t0, [rax, #RQ_FLAG]
    b.hs 9f
    sub rdx, rdx, #1
    adrp t0, seq_n
    ldr rcx, [t0, :lo12:seq_n]
    ldr t0, [rax, #RQ_POS]
    subs rcx, rcx, t0
    b.ls 9f                         // not beyond them: rdx stays as counted
    cbnz rdx, 1f
    cmp rcx, #Y_STEP
    b.lo 9f
    mov edx, #1
1:  ldr t0, [rax, #RQ_POS]
    add t0, t0, rcx
    str t0, [rax, #RQ_POS]
9:  POP rcx
    POP rax
    POP x30
    ret

# In feed_check (http.s): -> edx = the milliseconds a prompt that gave way reads before it
# does so again.  Clobbers nothing else.
y_slice:
    mov edx, #Y_SLICE
    adrp t1, cur_y
    ldr t0, [t1, :lo12:cur_y]
    cmp t0, #1
    b.ne 1f
    mov edx, #Y_LONG
1:  ret

# ---- a stream while its prompt is read ----

# In feed_check (http.s), in the place of its call of client_check, so before every batch of
# a prompt and in every round of a wait (sv_switch): client_check, and for a stream that
# got nothing for KA_MS a chunk with an empty delta, the first behind the head of the
# response.  Feeding begins behind the last error with a status of its own (chat_complete:
# no messages, a prompt that is too long), so no other head can be due.
# -> rax = client_gone as it is after the sending.  Clobbers all caller-saved registers, as
# client_check does but for rax; the response buffer is empty before and after.
ka_check:
    PUSH x30
    bl client_check
    cbnz rax, 9f
    adrp t1, f_stream
    ldr t0, [t1, :lo12:f_stream]
    cbz t0, 9f                      // rax = 0
    bl now_ms
    mov rdx, rax
    bl rq_ent
    ldr t0, [rax, #RQ_FLAG]         // (for sv_door, should it give way)
    orr t0, t0, #(1 << RQB_STREAM)
    str t0, [rax, #RQ_FLAG]
    ldr t0, [rax, #RQ_FLAG]
    and t0, t0, #0xfffffffffffffdff
    str t0, [rax, #RQ_FLAG]
    bl ka_every
    mov r8, rdx
    ldr t0, [rax, #RQ_SENT]
    sub r8, r8, t0
    cmp r8, rcx
    b.lo 8f
    str rdx, [rax, #RQ_SENT]
    ldr t0, [rax, #RQ_FLAG]
    ubfx t1, t0, #RQB_HEAD, #1
    cmp xzr, t1
    orr t0, t0, #(1 << RQB_HEAD)
    str t0, [rax, #RQ_FLAG]
    b.lo 2f
    LA rsi, lit33
    bl rb_cstr
2:  bl sse_begin
    mov esi, #0
    bl sse_end
8:  adrp t0, client_gone
    ldr rax, [t0, :lo12:client_gone]
9:  POP x30
    ret

# -> rcx = the milliseconds between two chunks.  Clobbers nothing else.
ka_every:
    adrp t0, ka_ms
    ldr rcx, [t0, :lo12:ka_ms]
    cbnz rcx, 1f
    mov ecx, #KA_MS
1:  ret

# In chat_complete, in the place of the call of rb_cstr that writes the head of a stream
# (rsi = lit33): nothing when the head was sent while the prompt was read.
# Clobbers rax, rcx, rsi, rdi (sse_begin follows, which takes nothing in a register).
ka_head:
    PUSH x30
    bl rq_ent
    ldr t0, [rax, #RQ_FLAG]
    ubfx t1, t0, #RQB_HEAD, #1
    cmp xzr, t1
    b.lo 199f
    POP x30
    b rb_cstr
199:
    POP x30
    ret

# ---- a stream in the queue ----

# In handle (http.s), in the place of the store of 1 in r14 (the request is a chat request
# and goes into the queue): r12 = its body, r13 = the length.  The zero that handle puts
# behind the body when the request runs is put there now, so that sv_known reads the same
# text.  -> r14 = 1.  Clobbers all caller-saved registers.
rq_queued:
    PUSH x30
    strb wzr, [r12, r13]
    bl now_ms
    mov rdx, rax
    bl rq_ent
    str rdx, [rax, #RQ_SENT]
    str r12, [rax, #RQ_BODY]
    ldr t0, [rax, #RQ_FLAG]
    orr t0, t0, #(1 << RQB_QUEUED)
    str t0, [rax, #RQ_FLAG]
    mov r14d, #1
    POP x30
    ret

# In client_check (http.s), in the place of its call of side_door, so before every batch of
# a prompt, after every token of an answer and in every round of a wait: side_door, and
# then what ka_check does, for the streams in the queue: those that have not begun and
# those that gave way.  A request that has not begun is looked at when its first chunk is
# due (sv_known), once: what may still be refused gets nothing, and its status later.
# Except where the only doubt is the length of its prompt, as with every conversation of some
# hundred KB: such a stream gets its chunks from KA_LONG intervals (240 s) on.  Clients have been
# seen to give up after 300 s without a byte (D92), and one that is gone has no use for a status.
# Should its prompt be too long, the refusal is an event of the stream (sv_reply).
# The sequences, the settings and the connection of the request that runs are not touched;
# its response buffer is used and is empty before and after, as for side_door.
# Clobbers all caller-saved registers.
sv_door:
    PUSH x30
    bl side_door
    adrp t1, pq_n
    ldr t0, [t1, :lo12:pq_n]
    cbz t0, 9f
    PUSH rbx
    PUSH rbp
    PUSH r12
    PUSH r13
    bl now_ms
    mov r12, rax
    mov ebx, #0                     // its place in the queue
1:  LA rcx, pq_buf
    ldr rcx, [rcx, rbx, lsl #3]
    bl rq_find
    mov rbp, rax
    ldr t0, [rbp, #RQ_FLAG]
    tbnz t0, #9, 5f
    bl ka_every
    mov rax, r12
    ldr t0, [rbp, #RQ_SENT]
    sub rax, rax, t0
    cmp rax, rcx
    b.lo 5f
    ldr t0, [rbp, #RQ_FLAG]
    tbnz t0, #8, 3f
    ldr t0, [rbp, #RQ_FLAG]
    tbnz t0, #0, 4f                 // it gave way and is none: ka_check would have said so
    ldr t0, [rbp, #RQ_FLAG]
    tbz t0, #10, 2f
    mov t0, #KA_LONG
    mul rcx, rcx, t0
    cmp rax, rcx                    // (since it came: nothing was sent yet)
    b.lo 5f
    bl sv_known2
    b 21f
2:  bl sv_known
21: cmp eax, #0
    b.eq 4f
    b.mi 41f
    ldr t0, [rbp, #RQ_FLAG]
    orr t0, t0, #(1 << RQB_STREAM)
    str t0, [rbp, #RQ_FLAG]
3:  LA rcx, pq_fd
    ldr r13, [rcx, rbx, lsl #3]
    bl sv_tell
    b 5f
4:  ldr t0, [rbp, #RQ_FLAG]
    orr t0, t0, #(1 << RQB_MUTE)
    str t0, [rbp, #RQ_FLAG]
    b 5f
41: ldr t0, [rbp, #RQ_FLAG]
    orr t0, t0, #(1 << RQB_LONG)
    str t0, [rbp, #RQ_FLAG]
5:  add rbx, rbx, #1
    adrp t1, pq_n
    ldr t0, [t1, :lo12:pq_n]
    cmp rbx, t0
    b.lo 1b
    POP r13
    POP r12
    POP rbp
    POP rbx
9:  POP x30
    ret

# A chunk with an empty delta, the first behind the head, to the connection r13 of the
# request with the entry rbp; r12 = now_ms.  It must not wait for the client: only a
# connection that poll finds writable is written to (that is, with a third of its buffer
# free or more; the text has some 350 bytes), and without waiting.  A full one gets its
# chunk at a later look.  Should a part of the text be taken all the same, the rest could
# only follow by waiting: the connection is shut down, and its request dropped at its turn
# like one whose client left.  Any other failure is found then too.
# Clobbers all caller-saved registers.
sv_tell:
    PUSH x30
    sub sp, sp, #16
    str r13d, [sp]
    mov t0w, #4                     // POLLOUT
    str t0w, [sp, #4]
    mov rdi, sp
    mov esi, #1
    mov edx, #0
    SYS_POLL
    ldr ecx, [sp, #4]
    add sp, sp, #16
    cmp rax, #1
    b.ne 9f
                                    // revents: POLLOUT
    tbz ecx, #18, 9f
    ldr t0, [rbp, #RQ_FLAG]
    mov t1, #((1 << RQB_BEGUN) | (1 << RQB_HEAD))
    tst t0, t1
    b.ne 1f
    mov edi, #0
    SYS_TIME
    str rax, [rbp, #RQ_MADE]
1:  mov rdx, rbp
    bl rq_name                      // its id, which rq_start keeps too
    adrp t1, created                // the running request's time and buffer: sse_begin takes
    ldr t0, [t1, :lo12:created]
    PUSH t0
    adrp t1, req                    // the time and the id of the request it writes for from them
    ldr t0, [t1, :lo12:req]
    PUSH t0
    ldr rax, [rbp, #RQ_MADE]
    adrp t0, created
    str rax, [t0, :lo12:created]
    ldr rax, [rbp]
    adrp t0, req
    str rax, [t0, :lo12:req]
    bl rb_reset
    ldr t0, [rbp, #RQ_FLAG]
    tbnz t0, #3, 2f
    LA rsi, lit33
    bl rb_cstr
2:  bl sse_begin                    // as sse_begin and sse_end write it, without sending
    LA rsi, lit23
    bl rb_cstr
    LA rsi, lit24
    bl rb_cstr
    LA rsi, lit27
    bl rb_cstr
    POP t0
    adrp t1, req
    str t0, [t1, :lo12:req]
    POP t0
    adrp t1, created
    str t0, [t1, :lo12:created]
    mov rdi, r13
    adrp t0, rbuf
    ldr rsi, [t0, :lo12:rbuf]
    adrp t0, rb_p
    ldr rdx, [t0, :lo12:rb_p]
    sub rdx, rdx, rsi
    mov r10d, #0x4040               // MSG_NOSIGNAL | MSG_DONTWAIT
    mov r8d, #0
    mov r9d, #0
    SYSCALL SYS_sendto
    cmp rax, rdx
    b.ne 3f
    ldr t0, [rbp, #RQ_FLAG]
    orr t0, t0, #(1 << RQB_HEAD)
    str t0, [rbp, #RQ_FLAG]
    str r12, [rbp, #RQ_SENT]
    POP x30
    b rb_reset
3:  cmn rax, #11                    // EAGAIN: not now
    b.ne 199f
    POP x30
    b rb_reset
199:
    ldr t0, [rbp, #RQ_FLAG]
    orr t0, t0, #(1 << RQB_MUTE)
    str t0, [rbp, #RQ_FLAG]
    cmp rax, #0
    b.pl 199f
    POP x30
    b rb_reset
199:
    mov rdi, r13
    mov esi, #2
    SYSCALL SYS_shutdown
    POP x30
    b rb_reset
9:  POP x30
    ret

# Is the request with the entry rbp, which has not begun, a stream that chat_complete will
# answer with one?  Its errors with a status, in the order in which it finds them: no valid
# JSON object (handle), no array "messages", a prompt that is too long.
# -> eax = 1 yes, 0 no, -1 not known, for the last of them.  sv_known2: the same without that
# one, so 1 or 0.  Clobbers rcx, rdx, rsi, rdi, r8, r9.
sv_known:
    PUSH x30
    ldr rsi, [rbp, #RQ_BODY]
    bl l3_fits                      // sv_fits (first: it looks at no more than SV_MOST bytes), or less of it (zzllama.s)
    subs eax, eax, #1
    b.mi 9f
    b .Lsv_known2_in
sv_known2:
    PUSH x30
.Lsv_known2_in:
    ldr rsi, [rbp, #RQ_BODY]
    bl sy_valid                     // js_valid; a decision is no stream (zzsys.s)
    cmp eax, #1
    b.ne 8f
    ldr rsi, [rbp, #RQ_BODY]
    bl js_ws
    PUSH rsi
    LA rdi, k_stream
    bl js_get
    POP rsi
    cbz rax, 8f
    ldrb t0w, [rax]
    cmp t0w, #'t'
    b.ne 8f
    PUSH rsi
    bl sb_given                     // a schema of the answer may be refused, which is seen when it is its turn
    POP rsi
    cbnz rax, 8f
    LA rdi, k_messages
    bl js_get
    cbz rax, 8f
    ldrb t0w, [rax]
    cmp t0w, #'['
    b.ne 8f
    mov eax, #1
9:  POP x30
    ret
8:  mov eax, #0
    POP x30
    ret

# Can the prompt of the document rsi not be too long, whatever is in it?  Its tokens are
# known only when it is rendered, and the buffers for that are the running request's.  But
# there are never more than what is counted here: a token has at least one byte, no byte
# of the document gives more than one of the prompt, and what the template adds (chat.s,
# render_prompt) is
# - up to 1,024 bytes once: the tools' text, the system line, a forced call;
# - behind every ',' and ':' that js_copy writes, a blank;
# - at most 31 bytes for an element of an array (a message, a tool call) or a parameter of
# a call: each has a ',' or an opening bracket of its own before it, outside strings;
# - 35 bytes for a tool, which has such a character before it and its own '{': 64 are counted;
# - 27 bytes for a parameter of a call whose arguments came as a string: the two quotes
# of its name each have a backslash before them there, as \" or as \u0022;
# - 3 bytes for an escape inside such a string, "\\u" without digits, which becomes \u0000.
# So bodies of about 200 KB of prose pass, and fewer KB of program text, which has more
# escaped quotes.  -> eax = 1 it fits, 0 not known; rdx = what was counted.  Clobbers rcx, rsi, rdi, r8.
sv_fits:
    adrp t0, sv_most
    ldr r8, [t0, :lo12:sv_most]
    cbnz r8, 1f
    mov r8d, #SV_MOST
1:  mov edx, #1024
    mov edi, #0                     // 1: inside a string
2:  cmp rdx, r8
    b.hi 8f
    ldrb eax, [rsi]
    cbz eax, 9f
    add rsi, rsi, #1
    add rdx, rdx, #1
    cmp eax, #'\\'
    b.eq 5f
    cmp eax, #'"'
    b.eq 6f
    cmp eax, #':'
    b.eq 4f
    cmp eax, #','
    b.eq 3f
    cmp eax, #'['
    b.eq 3f
    cmp eax, #'{'
    b.ne 2b
3:  cbnz edi, 4f
    add rdx, rdx, #31
4:  add rdx, rdx, #1
    b 2b
5:  ldrb t0w, [rsi]                 // an escape: the character behind it is no quote or end
    cbz t0w, 9f
    ldrb t0w, [rsi]
    cmp t0w, #'"'
    b.eq 51f
    ldrb t0w, [rsi]
    cmp t0w, #'u'
    b.eq 51f
    ldrb t0w, [rsi]
    cmp t0w, #'\\'
    b.ne 52f
    add rdx, rdx, #3
    b 52f
51: add rdx, rdx, #14
52: add rsi, rsi, #1
    add rdx, rdx, #1
    b 2b
6:  eor edi, edi, #1
    b 2b
8:  mov eax, #0
    ret
9:  mov eax, #1
    ret

# In http_reply (http.s), in the place of the load of rdi: -> rdi = hbuf.  A request that
# has had the head of a stream cannot be given a status any more: what the response buffer
# holds, an error, goes out as an event of the stream, and the stream ends.  sv_known and
# the order of chat_complete are there so that this does not happen; it keeps the protocol
# if they ever miss a case.  Then it does not return to http_reply but to its caller.
# Clobbers all other caller-saved registers.
sv_reply:
    PUSH x30
    bl rq_ent
    LA rdi, hbuf
    ldr t0, [rax, #RQ_FLAG]
    tbnz t0, #3, 1f
    POP x30
    ret
1:  LA rsi, sv_data
    mov edx, #6
    bl sock_send
    adrp t0, rbuf
    ldr rsi, [t0, :lo12:rbuf]
    adrp t0, rb_p
    ldr rdx, [t0, :lo12:rb_p]
    sub rdx, rdx, rsi
    bl sock_send
    bl rb_reset
    LA rsi, sv_done
    mov edx, #16
    bl sock_send
    add sp, sp, #16                 // out of http_reply, which has saved rbx
    POP rbx
    POP x30
    ret

# ---- a header without an end, an accept that fails ----

# In handle (http.s), where its jump to the end was, when the buffer is full and the header
# has not ended: status 431, and the end of handle with the result 0.
sv_431:
    bl rb_reset
    LA rsi, j_431
    bl rb_cstr
    LA rdi, st_431
    bl http_reply
    mov eax, #0
    POP r14
    POP r13
    POP r12
    POP rbx
    POP x30
    ret

# In serve (http.s), in the place of the load of bf_n, when accept gave no connection: rax =
# its error.  -> rax = bf_n.  A signal, or a client that left before it was taken, passes.
# Any other error can last (no file descriptor or no memory is left) and is there again at
# once, with the connection still waiting: a pause, so that the loop does not take a
# processor for itself, and one line for all errors that follow each other.
# Clobbers all other caller-saved registers.
sv_noconn:
    PUSH x30
    adrp t1, quit
    ldr t0, [t1, :lo12:quit]
    cbnz t0, 9f
    cmn rax, #4                     // EINTR
    b.eq 9f
    cmn rax, #103                   // ECONNABORTED (53 on macOS, a number accept never gives
    b.eq 9f                         // on Linux)
    cmn rax, #53
    b.eq 9f
    PUSH rax
    bl now_ms
    POP rdx
    adrp t0, ac_last
    ldr rcx, [t0, :lo12:ac_last]
    adrp t0, ac_last
    str rax, [t0, :lo12:ac_last]
    cbz rcx, 1f
    sub rax, rax, rcx
    mov t0, #AC_NEW
    cmp rax, t0
    b.lo 2f
1:  PUSH rdx
    bl rb_reset
    LA rsi, sv_m6
    bl rb_cstr
    POP rax
    neg rax, rax
    bl rb_u64
    LA rsi, sv_m7
    bl sv_log
2:  mov eax, #7                     // poll with nothing to look at: a pause, which a signal ends
    mov edi, #0
    mov esi, #0
    mov edx, #AC_WAIT
    SYS_POLL
9:  adrp t0, bf_n
    ldr rax, [t0, :lo12:bf_n]
    POP x30
    ret

# ---- a request whose client has left ----

# In handle (http.s), in the place of its call of chat_complete: rdi = the document.  A
# request that comes out of the queue (h_mode 2) is not begun when its client has left or
# the server is to end: rendering it, and going to the sequence it continues, would cost
# time and could cost a kept conversation.  The same for one that gave way and whose client
# left before its next turn: what it had read is among the kept sequences, and this line is
# its only one on stderr.  The caller frees the buffer (rq_free).  Clobbers all caller-saved registers, as chat_complete.
sv_chat:
    PUSH x30
    adrp t1, h_mode
    ldr t0, [t1, :lo12:h_mode]
    cmp t0, #2
    b.eq 199f                       // chat_complete, or a decision (zzsys.s)
    POP x30
    b sy_enter
199:
    PUSH rdi
    bl client_check
    POP rdi
    cbnz rax, 199f
    POP x30
    b sy_enter
199:
    adrp t1, quit
    ldr t0, [t1, :lo12:quit]
    cbnz t0, 1f
    bl rb_reset
    LA rsi, sv_m1
    bl rb_cstr
    adrp t0, h_len
    ldr rax, [t0, :lo12:h_len]
    bl rb_u64
    LA rsi, sv_m2
    bl sv_log
1:  POP x30
    ret

# The response buffer and the text rsi behind it to stderr; the buffer is empty afterwards.
# Clobbers rax, rcx, rdx, rsi, rdi, r11.
sv_log:
    PUSH x30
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

# ---- requests with the same beginning ----

# The address of a variable of another fiber (its fbss lies in a slot, fiber.s): r15 = what
# sv_side gives for that fiber.

# rcx = a fiber that does not run -> r15 for OTHER.  Clobbers rax.
sv_side:
    LA rax, fb_at
    ldr r15, [rax, rcx, lsl #3]
    LA rax, fb_twin_b
    ldr r15, [rax, r15, lsl #3]
    LA rax, __start_fbss
    sub r15, r15, rax
    ret

# The fiber rcx -> r15 for it, r9 = the tokens its sequence has, r10 = how many of them the
# prompt (r12 = its ids, r13 = their number) begins with, and rsi = r12
# (sv_switch goes on with it).  Clobbers rax, rcx, rdx, rdi.
sv_there:
    PUSH x30
    bl sv_side
    // OTHER rax, seq_n
    LA rax, seq_n
    add rax, rax, r15
    ldr r9, [rax]
    mov rdx, r9
    cmp rdx, r13
    csel rdx, r13, rdx, hi
    // OTHER rdi, seq
    LA rdi, seq
    add rdi, rdi, r15
    mov rsi, r12
    mov ecx, #0
    bl sv_common
    mov r10, rcx
    POP x30
    ret

# The first index from rcx on, below rdx, where the ids at rsi and rdi differ -> rcx; rdx
# when there is none (rcx when rcx >= rdx).  Clobbers rax.
sv_common:
1:  cmp rcx, rdx
    b.hs 2f
    ldr eax, [rsi, rcx, lsl #2]
    ldr t0w, [rdi, rcx, lsl #2]
    cmp eax, t0w
    b.ne 2f
    add rcx, rcx, #1
    b 1b
2:  ret

# In chat_complete, in the place of its call of park_switch, with the same arguments (rsi =
# the ids of the prompt, rdx = their number, rcx = what it shares with the current
# sequence) and results (-> rax = 1: the current sequence is another one, match again).
#
# park_switch sees the current sequence of its own fiber and the kept ones.  Here the
# sequences of the other fibers are looked at too.  In this order:
# - one reads a prompt that begins like this one, and will pass a checkpoint this prompt can
# go on from, SV_WAIT tokens or more behind all that is there for this prompt, in the sequences
# of the fibers besides the reader too: wait.
# Nothing is saved, loaded or changed before or during the wait, so the kept sequences
# and the own one stay as they are.  After every batch of the reader everything is
# looked at again, so whatever happened meanwhile (the reader was cut and its sequence
# kept, it gave way, it ended) is met by the same rules.  This fiber never waits for one
# that waits: only state 1 or 2 is a reader.  The wait ends, because the reader either
# goes on to the checkpoint or stops reading.
# - one has a checkpoint within the common part, SV_FORK tokens or more behind all that is
# there (of several the one that is furthest): a copy of its sequence up to there becomes the current one, and the current one
# is kept first where park_switch would keep it.  -> 1.  When chat_complete comes back,
# the prompt shares more with the current sequence than with any kept one, so that
# park_switch has nothing to do and no second copy is made.
# - else: park_switch (by way of park_begin in zpark.s, which makes room for the prompt).
# While it waits, a request does what one does that reads: before every look feed_check
# (the client left; it gives way to a short request, on the first fiber; the chunks of
# ka_check).  When that ends the request, this routine does not return but leaves
# chat_complete the way .Lgone there does.
# Clobbers all caller-saved registers.
sv_switch:
    PUSH x30
    adrp t1, fb_on
    ldr t0, [t1, :lo12:fb_on]
    cbnz t0, 199f
    POP x30
    b park_begin
199:
    PUSH rbx
    PUSH rbp
    PUSH r12
    PUSH r13
    PUSH r14
    PUSH r15
    mov r12, rsi
    mov r13, rdx
    mov r14, rcx
    mov ebp, #0                     // now_ms when the wait began, 0 = no wait
.Lsv_look:
    mov rbx, r14                    // the longest part that is there for this prompt: of the own
    mov r8d, #0                     // sequence, of the kept ones
1:  LA rax, park_n
    ldr rdx, [rax, r8, lsl #3]
    cmp rdx, r13
    csel rdx, r13, rdx, hi
    LA rax, park_mem
    ldr rdi, [rax, r8, lsl #3]      // (the ids come first: PK_IDS = 0)
    mov rsi, r12
    mov ecx, #0
    bl sv_common
    cmp rcx, rbx
    csel rbx, rcx, rbx, hi
    add r8, r8, #1
    cmp r8, #N_PARK
    b.lo 1b
    adrp t0, sv_best                // the last checkpoint within the common part that another
    str xzr, [t0, :lo12:sv_best]
    adrp t0, sv_next                // fiber has: of all, of all but that fiber
    str xzr, [t0, :lo12:sv_next]
    mov t0, #-1
    adrp t1, sv_from
    str t0, [t1, :lo12:sv_from]
    adrp t0, sv_f
    str xzr, [t0, :lo12:sv_f]
11: adrp t0, sv_f
    ldr rcx, [t0, :lo12:sv_f]
    adrp t1, fb_cur
    ldr t0, [t1, :lo12:fb_cur]
    cmp rcx, t0
    b.eq 14f
    bl sv_there
    sub rax, r13, #1                // (one token of this prompt or more is left to read)
    cmp r10, rax
    csel r10, rax, r10, hi
    // OTHER rsi, ck_pos
    LA rsi, ck_pos
    add rsi, rsi, r15
    mov edx, #0
    mov ecx, #0
12: ldr rax, [rsi, rcx, lsl #3]
    cmp rax, r10                    // (-1, unused, is above every position)
    b.hi 13f
    cmp rax, rdx
    csel rdx, rax, rdx, hi
13: add rcx, rcx, #1
    cmp rcx, #16
    b.lo 12b
    adrp t0, sv_best
    ldr rax, [t0, :lo12:sv_best]
    cmp rdx, rax
    b.ls 131f
    adrp t0, sv_best
    str rdx, [t0, :lo12:sv_best]
    adrp t0, sv_f
    ldr rdx, [t0, :lo12:sv_f]
    adrp t0, sv_from
    str rdx, [t0, :lo12:sv_from]
    mov rdx, rax
131:
    adrp t1, sv_next
    ldr t0, [t1, :lo12:sv_next]
    cmp rdx, t0
    b.ls 14f
    adrp t0, sv_next
    str rdx, [t0, :lo12:sv_next]
14: adrp t1, sv_f
    ldr t0, [t1, :lo12:sv_f]
    add t0, t0, #1
    adrp t2, sv_f
    str t0, [t2, :lo12:sv_f]
    adrp t0, sv_f
    ldr rax, [t0, :lo12:sv_f]
    adrp t1, fb_most
    ldr t0, [t1, :lo12:fb_most]
    cmp rax, t0
    b.lo 11b

    adrp t0, sv_f                   // does one read what is worth a wait?
    str xzr, [t0, :lo12:sv_f]
15: adrp t0, sv_f
    ldr rcx, [t0, :lo12:sv_f]
    adrp t1, fb_cur
    ldr t0, [t1, :lo12:fb_cur]
    cmp rcx, t0
    b.eq 3f
    LA rax, fb_state
    ldr rax, [rax, rcx, lsl #3]
    sub rax, rax, #1
    cmp rax, #1
    b.hi 3f                         // neither 1 nor 2: it has no request, or it waits itself
    bl sv_there
    cmp r10, r9                     // does it read, and what it has is all in this prompt?
    b.ne 3f
    // OTHER rax, n_ids
    LA rax, n_ids
    add rax, rax, r15
    ldr r11, [rax]
    cmp r9, r11
    b.hs 3f                         // its prompt is read
    mov rdx, r11
    cmp rdx, r13
    csel rdx, r13, rdx, hi
    // OTHER rdi, ids
    LA rdi, ids
    add rdi, rdi, r15
    ldr rdi, [rdi]
    mov rcx, r10
    bl sv_common                    // rcx = what the two prompts share
    sub r11, r11, #1                // its last checkpoint in there: at a multiple of CK_STEP,
    cmp rcx, r11                    // with more of its prompt behind it, and one token of this
    csel rcx, r11, rcx, hi          // prompt or more left to read
    sub rax, r13, #1
    cmp rcx, rax
    csel rcx, rax, rcx, hi
    and rcx, rcx, #0xffffffffffffff00
    cmp r9, rcx
    b.hs 3f                         // it is past it
    adrp t0, sv_best                // what is there without it
    ldr rdx, [t0, :lo12:sv_best]
    adrp t0, sv_f
    ldr rax, [t0, :lo12:sv_f]
    adrp t1, sv_from
    ldr t0, [t1, :lo12:sv_from]
    cmp rax, t0
    adrp t1, sv_next
    ldr t0, [t1, :lo12:sv_next]
    csel rdx, t0, rdx, eq
    cmp rdx, rbx
    csel rdx, rbx, rdx, lo
    cmp rdx, r9
    b.hi 3f                         // that is ahead of it
    add rax, rdx, #SV_WAIT
    cmp rcx, rax
    b.lo 3f
                                    // wait: the other fibers go on
    cbnz rbp, 2f
    bl now_ms
    mov rbp, rax
2:  adrp t0, fb_cur
    ldr rcx, [t0, :lo12:fb_cur]
    LA rax, fb_n                    // no pass of another is merged with this fiber's
    mov t0, #TMAX
    str t0, [rax, rcx, lsl #3]
    LA rax, fb_state
    mov t0, #SV_ST
    str t0, [rax, rcx, lsl #3]
    bl fb_switch
    adrp t0, fb_cur
    ldr rcx, [t0, :lo12:fb_cur]
    LA rax, fb_state
    str xzr, [rax, rcx, lsl #3]
    adrp t0, head_last              // (another's setting: one variable for all)
    str xzr, [t0, :lo12:head_last]
    bl feed_check
    cbz rax, .Lsv_look
    POP r15                         // the request ends here, or gave way
    POP r14
    POP r13
    POP r12
    POP rbp
    POP rbx
    add sp, sp, #16                 // not back into chat_complete, but out of it
    adrp t1, yielded
    ldr t0, [t1, :lo12:yielded]
    cbnz t0, 22f                    // it runs again: no log line yet
    bl now_ms
    adrp t0, t_prompt
    str rax, [t0, :lo12:t_prompt]
    bl rq_ent                       // the counts of its first start, 0 when it was not matched yet
    mov ecx, #0
    ldr t0, [rax, #RQ_FLAG]
    ubfx t1, t0, #RQB_COUNTED, #1
    cmp xzr, t1
    ldr t0, [rax, #RQ_CACHED]
    csel rcx, t0, rcx, lo
    adrp t0, n_cached
    str rcx, [t0, :lo12:n_cached]
    mov ecx, #0
    ldr t0, [rax, #RQ_FLAG]
    ubfx t1, t0, #RQB_SAVED, #1
    cmp xzr, t1
    ldr t0, [rax, #RQ_SHARED]
    csel rcx, t0, rcx, lo
    adrp t0, n_shared
    str rcx, [t0, :lo12:n_shared]
    bl log_request
22: POP r15                         // what chat_complete saved
    POP r14
    POP r13
    POP r12
    POP rbx
    POP x30
    ret

3:  adrp t1, sv_f
    ldr t0, [t1, :lo12:sv_f]
    add t0, t0, #1
    adrp t2, sv_f
    str t0, [t2, :lo12:sv_f]
    adrp t0, sv_f
    ldr rax, [t0, :lo12:sv_f]
    adrp t1, fb_most
    ldr t0, [t1, :lo12:fb_most]
    cmp rax, t0
    b.lo 15b
                                    // no wait, or its end: a slice of reading begins here
    cbz rbp, 31f                    // (feed_check), or a request whose wait was long would give
    bl now_ms                       // way again before it has read anything
    adrp t0, t_run
    str rax, [t0, :lo12:t_run]
31: adrp t0, sv_best
    ldr rdx, [t0, :lo12:sv_best]
    add rax, rbx, #SV_FORK
    cmp rdx, rax
    b.hs .Lsv_fork
    mov rsi, r12
    mov rdx, r13
    mov rcx, r14
    POP r15
    POP r14
    POP r13
    POP r12
    POP rbp
    POP rbx
    POP x30
    b park_begin

# The first rdx tokens of the sequence of fiber sv_from, where it has a checkpoint, become the
# current sequence.  Read are its ids, its checkpoints up to there and its caches below
# that position, none of which a pass that is under way changes; not its present state.
# So this is what gen_rewind to that checkpoint would leave of it.
.Lsv_fork:
    mov rbx, rdx
    adrp t0, sv_from
    ldr rcx, [t0, :lo12:sv_from]
    bl sv_side
    bl run_seen                     // (zpark.s) what the caches of this fiber hold
    adrp t0, seq_n                  // the current sequence is kept first (see park_switch)
    ldr rax, [t0, :lo12:seq_n]
    sub rax, rax, r14
    cmp rax, #256
    b.lo 1f
    bl park_keep
1:  mov rdx, r13                    // and there is room for the prompt and its answer in this
    mov ecx, #0                     // fiber's caches, of which nothing is in use any more
    bl park_ahead
    // OTHER rsi, seq
    LA rsi, seq
    add rsi, rsi, r15
    LA rdi, seq
    mov rcx, rbx
    REP_MOVSD
    mov r12d, #0
2:
    // OTHER rax, ck_pos
    LA rax, ck_pos
    add rax, rax, r15
    ldr rax, [rax, r12, lsl #3]
    cmp rax, rbx                    // beyond it, or unused (-1)
    b.ls 3f
    mov rax, #-1
3:  LA rcx, ck_pos
    str rax, [rcx, r12, lsl #3]
    cmn rax, #1
    b.eq 4f
    // OTHER rax, ck_age  // with the marks: the end of a prompt, a pin
    LA rax, ck_age
    add rax, rax, r15
    ldr rax, [rax, r12, lsl #3]
    LA rcx, ck_age
    str rax, [rcx, r12, lsl #3]
    adrp t0, state_size
    ldr rcx, [t0, :lo12:state_size]
    mov rax, rcx
    mul rax, rax, r12
    // OTHER rsi, ck_mem
    LA rsi, ck_mem
    add rsi, rsi, r15
    ldr rsi, [rsi]
    add rsi, rsi, rax
    adrp t0, ck_mem
    ldr rdi, [t0, :lo12:ck_mem]
    add rdi, rdi, rax
    bl par_copy
4:  add r12, r12, #1
    cmp r12, #16
    b.lo 2b
    mov edi, #N_PARK                // room for them in the spare place
    mov rsi, rbx
    mov r10, #-1
    bl park_room
    mov ecx, #N_PARK                // the caches, by way of the place that holds the current
    LA rax, park_mem                // sequence while the file of -k is written (keep_write
    ldr r12, [rax, rcx, lsl #3]     // fills it anew every time).  Without -k its memory is
# used only here and by park_leave (zpark.s): the caches
# of rbx positions, and kept
    adrp t1, pk_ctx
    ldr t0, [t1, :lo12:pk_ctx]
    add r12, r12, t0
    adrp t0, sv_from
    ldr rcx, [t0, :lo12:sv_from]
    LA rax, fb_at
    ldr rcx, [rax, rcx, lsl #3]
    LA rax, fb_mc
    ldr rax, [rax, rcx, lsl #3]
    adrp t0, mc_at
    str rax, [t0, :lo12:mc_at]
    bl model_swap
    mov rdi, r12
    mov rdx, rbx
    bl ctx_save
    bl model_swap
    mov rsi, r12
    mov rdx, rbx
    bl ctx_load
    adrp t0, pe_pos                 // the kept logits belong to the sequence that was there
    str xzr, [t0, :lo12:pe_pos]
    mov rdi, rbx
    bl gen_rewind
    bl rb_reset
    LA rsi, sv_m3
    bl rb_cstr
    mov rax, rbx
    bl rb_u64
    LA rsi, sv_m4
    bl rb_cstr
    mov eax, #0
    cbz rbp, 5f
    bl now_ms
    sub rax, rax, rbp
5:  bl rb_u64
    LA rsi, sv_m5
    bl sv_log
    adrp t0, park_resumed
    str xzr, [t0, :lo12:park_resumed]
    mov eax, #1
    POP r15
    POP r14
    POP r13
    POP r12
    POP rbp
    POP rbx
    POP x30
    ret
