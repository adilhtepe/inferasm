# Requests that wait: what http.s, chat.s and fiber.s gained for them after their code had
# its place.
#
#   rq_*        what is remembered of a request from its first start to its end, also while
#               it lies in the queue again because it gave way to a short one (feed_check)
#   ka_*        a stream gets its head and empty chunks while its prompt is read, so that a
#               client that waits a limited time for the next byte does not give up
#   sv_door     the same for the streams that lie in the queue
#   sv_reply    a stream that has its head is not given a second one, nor a status
#   sv_chat     a request whose client left while it was in the queue is not begun
#   sv_switch   a request that begins like the one another fiber reads waits for that
#               reading and goes on from a copy of it (the fork)
#   y_left, y_slice         how often a long prompt gives way, and after how long
#   sv_431, sv_noconn       a header without an end; an accept that goes on failing
#
# The file is linked behind the kernels (its name sorts behind zk_vnni.s), so that no code
# before it moves (docs/agent-engineering.md, Code placement).  The other files reach it
# through instructions of the same length; at every such place below stands what the code
# around it needs kept.  The variables are in zvars, behind .bss.
.include "defs.inc"

.equ KA_MS, 10000                   # a chunk every so many milliseconds while a prompt is read
                                    # or waits
.equ SV_MOST, MAX_CTX - 1024        # sv_fits: tokens a prompt may have at the most, for a promise
.equ KA_LONG, 24                    # so many times KA_MS a stream lies in the queue before it gets
                                    # chunks although its prompt might be too long (sv_door)
.equ Y_SLICE, 30000                 # ms of reading before a prompt that gave way does so again,
.equ Y_LONG, 60000                  # and from its last interruption but one on
.equ Y_STEP, 256                    # tokens that must be read between two of these (the server reads
                                    # some 40 a second when two requests read)
.equ AC_WAIT, 100                   # ms before accept is called again after an error,
.equ AC_NEW, 60000                  # and without an error before the next one is named again
.equ CK_STEP, 256                   # as in gen.s: gen_feed takes a checkpoint at its multiples
.equ SV_WAIT, 1024                  # tokens of reading a wait must save,
.equ SV_FORK, 512                   # and a copy of what another fiber holds
.equ SV_ST, 4                       # fb_state of a fiber that waits in sv_switch (fiber.s)

.section zvars,"aw",@nobits
.balign 8
.globl ka_ms
ka_ms:      .skip 8                 # not 0: in the place of KA_MS (tests/serve_stub.s)
rq_tab:     .skip RQ_N*RQ_SIZE      # one entry for every request buffer of http.s (defs.inc)
.globl sv_most, sv_fits
sv_most:    .skip 8                 # not 0: in the place of SV_MOST (tests/serve_stub.s)
ac_last:    .skip 8                 # now_ms of the last error of accept, 0 = none yet
sv_f:       .skip 8                 # sv_switch: the fiber that is looked at,
sv_best:    .skip 8                 # the furthest checkpoint another one has for this prompt,
sv_next:    .skip 8                 # the furthest of the others but that one,
sv_from:    .skip 8                 # and which has the first (run_idle, park_need: they do not touch these)

.text
    NAMED sv_m1, "inferasm: a request that waited was dropped, its client had left ("
sv_m2:      .asciz " bytes)\n"
    NAMED sv_m3, "inferasm: went on from "
sv_m4:      .asciz " tokens that were read for another request, after a wait of "
sv_m5:      .asciz " ms\n"
    NAMED sv_m6, "inferasm: cannot take a connection (error "
sv_m7:      .asciz " of accept); trying again until it can\n"
sv_data:    .asciz "data: "
sv_done:    .asciz "\n\ndata: [DONE]\n\n"
st_431:     .asciz "431 Request Header Fields Too Large"
j_431:      .asciz "{\"error\":{\"message\":\"the header of the request does not end within 16 MiB\",\"type\":\"invalid_request_error\"}}"
.balign 16
.globl rq_queued, sv_door, sv_reply, sv_431, sv_noconn
.globl y_left, y_slice
.globl rq_ent, rq_new, rq_free, rq_start, rq_save, rq_cached, ka_check, ka_head, sv_chat, sv_switch

# ---- what is remembered of a request ----

# -> rax = the entry of the request in the buffer req (rq_find: in the buffer rcx).  The
# buffers are made once (serve in http.s, PQ_N + 3 of them, which http.s compares with
# RQ_N), so every one has an entry from its first use on.  Clobbers rcx.
rq_ent:
    mov rcx, [rip+req]
rq_find:
    lea rax, [rip+rq_tab]
1:  cmp [rax+RQ_KEY], rcx
    je 3f
    cmp qword ptr [rax+RQ_KEY], 0
    je 2f
    add rax, RQ_SIZE
    jmp 1b
2:  mov [rax+RQ_KEY], rcx
3:  ret

# In handle (http.s), in the place of the load of rsi before the read of a new request's
# bytes: -> rsi = req, and nothing is known of the request.  Keeps all registers but rcx
# (the system call that follows clobbers it): rax and rdi are arguments of that call.
rq_new:
    push rax
    call rq_ent
    mov qword ptr [rax+RQ_FLAG], 0
    mov qword ptr [rax+RQ_POS], 0
    pop rax
    mov rsi, [rip+req]
    ret

# In serve and f1_main (http.s), where the buffer of a request that has ended goes back to
# the free ones, in the place of the load of rdx: -> rdx = req, and its entry is empty.
# Keeps all other registers (rax and rcx are in use there).
rq_free:
    push rax
    push rcx
    call rq_ent
    mov qword ptr [rax+RQ_FLAG], 0
    pop rcx
    pop rax
    mov rdx, [rip+req]
    ret

# In chat_complete, in the place of the store of created: rax = the wall clock in seconds.
# A request that begins again keeps created and t_start of its first start: the chunks of
# one stream name one time, and the log line counts from there (so the time of its prompt
# has the pauses in it).  One that comes out of the queue for the first time keeps the time
# of its last chunk, or of its arrival, so that the next comes in time; and `created`, when
# a chunk that was sent there has named it.  Clobbers rax, rcx, rdx (nothing is held in a
# register there but rdi, which is saved in body, and the callee-saved ones).
rq_start:
    mov rdx, rax
    call rq_ent
    mov rcx, [rax+RQ_T0]
    bts qword ptr [rax+RQ_FLAG], RQB_BEGUN
    jc 1f
    mov rcx, [rip+t_start]
    mov [rax+RQ_T0], rcx
    bt qword ptr [rax+RQ_FLAG], RQB_HEAD
    jc 1f
    mov [rax+RQ_MADE], rdx
    bt qword ptr [rax+RQ_FLAG], RQB_QUEUED
    jc 1f
    mov [rax+RQ_SENT], rcx
1:  mov [rip+t_start], rcx
    mov rdx, [rax+RQ_MADE]
    mov [rip+created], rdx
    jmp rq_chance                   # its random numbers and its id (zreq.s)

# In chat_complete, in the place of the call that saved a request; n_shared has just been
# set.  A request is saved for -L once, and what it shared with a sequence when it was first
# matched stays its n_shared: later the sequence is what it computed itself.
# Keeps rbx, r12-r15 (as zr_save); clobbers the other registers.
rq_save:
    call rq_ent
    bts qword ptr [rax+RQ_FLAG], RQB_SAVED
    jc 1f
    mov rcx, [rip+n_shared]
    mov [rax+RQ_SHARED], rcx
    jmp zr_save
1:  mov rcx, [rax+RQ_SHARED]
    mov [rip+n_shared], rcx
    ret

# In chat_complete, in the place of the store of n_cached: rbx = the tokens the prompt goes
# on from.  What a request that begins again finds beyond its first number is its own work
# and not reported as cached.  Clobbers rax, rcx (neither is in use there; rbx and r12 are).
rq_cached:
    call rq_ent
    mov rcx, rbx
    bts qword ptr [rax+RQ_FLAG], RQB_MATCHED
    bts qword ptr [rax+RQ_FLAG], RQB_COUNTED
    jnc 1f
    cmp rcx, [rax+RQ_CACHED]
    cmova rcx, [rax+RQ_CACHED]
1:  mov [rax+RQ_CACHED], rcx
    mov [rip+n_cached], rcx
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
    push rax
    push rcx
    call rq_ent
    mov rdx, [rip+cur_y]
    btr qword ptr [rax+RQ_FLAG], RQB_MATCHED
    jnc 9f
    dec rdx
    mov rcx, [rip+seq_n]
    sub rcx, [rax+RQ_POS]
    jbe 9f                          # not beyond them: rdx stays as counted
    test rdx, rdx
    jnz 1f
    cmp rcx, Y_STEP
    jb 9f
    mov edx, 1
1:  add [rax+RQ_POS], rcx
9:  pop rcx
    pop rax
    ret

# In feed_check (http.s): -> edx = the milliseconds a prompt that gave way reads before it
# does so again.  Clobbers nothing else.
y_slice:
    mov edx, Y_SLICE
    cmp qword ptr [rip+cur_y], 1
    jne 1f
    mov edx, Y_LONG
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
    call client_check
    test rax, rax
    jnz 9f
    cmp qword ptr [rip+f_stream], 0
    je 9f                           # rax = 0
    call now_ms
    mov rdx, rax
    call rq_ent
    or qword ptr [rax+RQ_FLAG], 1 << RQB_STREAM     # (for sv_door, should it give way)
    btr qword ptr [rax+RQ_FLAG], RQB_MUTE
    call ka_every
    mov r8, rdx
    sub r8, [rax+RQ_SENT]
    cmp r8, rcx
    jb 8f
    mov [rax+RQ_SENT], rdx
    bts qword ptr [rax+RQ_FLAG], RQB_HEAD
    jc 2f
    lea rsi, [rip+lit33]
    call rb_cstr
2:  call sse_begin
    xor esi, esi
    call sse_end
8:  mov rax, [rip+client_gone]
9:  ret

# -> rcx = the milliseconds between two chunks.  Clobbers nothing else.
ka_every:
    mov rcx, [rip+ka_ms]
    test rcx, rcx
    jnz 1f
    mov ecx, KA_MS
1:  ret

# In chat_complete, in the place of the call of rb_cstr that writes the head of a stream
# (rsi = lit33): nothing when the head was sent while the prompt was read.
# Clobbers rax, rcx, rsi, rdi (sse_begin follows, which takes nothing in a register).
ka_head:
    call rq_ent
    bt qword ptr [rax+RQ_FLAG], RQB_HEAD
    jnc rb_cstr
    ret

# ---- a stream in the queue ----

# In handle (http.s), in the place of the store of 1 in r14 (the request is a chat request
# and goes into the queue): r12 = its body, r13 = the length.  The zero that handle puts
# behind the body when the request runs is put there now, so that sv_known reads the same
# text.  -> r14 = 1.  Clobbers all caller-saved registers.
rq_queued:
    mov byte ptr [r12+r13], 0
    call now_ms
    mov rdx, rax
    call rq_ent
    mov [rax+RQ_SENT], rdx
    mov [rax+RQ_BODY], r12
    or qword ptr [rax+RQ_FLAG], 1 << RQB_QUEUED
    mov r14d, 1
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
    call side_door
    cmp qword ptr [rip+pq_n], 0
    je 9f
    push rbx
    push rbp
    push r12
    push r13
    call now_ms
    mov r12, rax
    xor ebx, ebx                    # its place in the queue
1:  lea rcx, [rip+pq_buf]
    mov rcx, [rcx+rbx*8]
    call rq_find
    mov rbp, rax
    bt qword ptr [rbp+RQ_FLAG], RQB_MUTE
    jc 5f
    call ka_every
    mov rax, r12
    sub rax, [rbp+RQ_SENT]
    cmp rax, rcx
    jb 5f
    bt qword ptr [rbp+RQ_FLAG], RQB_STREAM
    jc 3f
    bt qword ptr [rbp+RQ_FLAG], RQB_BEGUN
    jc 4f                           # it gave way and is none: ka_check would have said so
    bt qword ptr [rbp+RQ_FLAG], RQB_LONG
    jnc 2f
    imul rcx, rcx, KA_LONG
    cmp rax, rcx                    # (since it came: nothing was sent yet)
    jb 5f
    call sv_known2
    jmp 21f
2:  call sv_known
21: test eax, eax
    jz 4f
    js 41f
    bts qword ptr [rbp+RQ_FLAG], RQB_STREAM
3:  lea rcx, [rip+pq_fd]
    mov r13, [rcx+rbx*8]
    call sv_tell
    jmp 5f
4:  bts qword ptr [rbp+RQ_FLAG], RQB_MUTE
    jmp 5f
41: bts qword ptr [rbp+RQ_FLAG], RQB_LONG
5:  inc rbx
    cmp rbx, [rip+pq_n]
    jb 1b
    pop r13
    pop r12
    pop rbp
    pop rbx
9:  ret

# A chunk with an empty delta, the first behind the head, to the connection r13 of the
# request with the entry rbp; r12 = now_ms.  It must not wait for the client: only a
# connection that poll finds writable is written to (that is, with a third of its buffer
# free or more; the text has some 350 bytes), and without waiting.  A full one gets its
# chunk at a later look.  Should a part of the text be taken all the same, the rest could
# only follow by waiting: the connection is shut down, and its request dropped at its turn
# like one whose client left.  Any other failure is found then too.
# Clobbers all caller-saved registers.
sv_tell:
    sub rsp, 8
    mov [rsp], r13d
    mov dword ptr [rsp+4], 4        # POLLOUT
    mov eax, 7                      # poll, no wait
    mov rdi, rsp
    mov esi, 1
    xor edx, edx
    syscall
    mov ecx, [rsp+4]
    add rsp, 8
    cmp rax, 1
    jne 9f
    test ecx, 0x00040000            # revents: POLLOUT
    jz 9f
    test qword ptr [rbp+RQ_FLAG], (1 << RQB_BEGUN) | (1 << RQB_HEAD)
    jnz 1f
    mov eax, 201                    # time: rq_start keeps it
    xor edi, edi
    syscall
    mov [rbp+RQ_MADE], rax
1:  mov rdx, rbp
    call rq_name                    # its id, which rq_start keeps too
    push qword ptr [rip+created]    # the running request's time and buffer: sse_begin takes
    push qword ptr [rip+req]        # the time and the id of the request it writes for from them
    mov rax, [rbp+RQ_MADE]
    mov [rip+created], rax
    mov rax, [rbp+RQ_KEY]
    mov [rip+req], rax
    call rb_reset
    bt qword ptr [rbp+RQ_FLAG], RQB_HEAD
    jc 2f
    lea rsi, [rip+lit33]
    call rb_cstr
2:  call sse_begin                  # as sse_begin and sse_end write it, without sending
    lea rsi, [rip+lit23]
    call rb_cstr
    lea rsi, [rip+lit24]
    call rb_cstr
    lea rsi, [rip+lit27]
    call rb_cstr
    pop qword ptr [rip+req]
    pop qword ptr [rip+created]
    mov eax, 44                     # sendto
    mov rdi, r13
    mov rsi, [rip+rbuf]
    mov rdx, [rip+rb_p]
    sub rdx, rsi
    mov r10d, 0x4040                # MSG_NOSIGNAL | MSG_DONTWAIT
    xor r8d, r8d
    xor r9d, r9d
    syscall
    cmp rax, rdx
    jne 3f
    bts qword ptr [rbp+RQ_FLAG], RQB_HEAD
    mov [rbp+RQ_SENT], r12
    jmp rb_reset
3:  cmp rax, -11                    # EAGAIN: not now
    je rb_reset
    bts qword ptr [rbp+RQ_FLAG], RQB_MUTE
    test rax, rax
    js rb_reset
    mov eax, 48                     # shutdown, SHUT_RDWR
    mov rdi, r13
    mov esi, 2
    syscall
    jmp rb_reset
9:  ret

# Is the request with the entry rbp, which has not begun, a stream that chat_complete will
# answer with one?  Its errors with a status, in the order in which it finds them: no valid
# JSON object (handle), no array "messages", a prompt that is too long.
# -> eax = 1 yes, 0 no, -1 not known, for the last of them.  sv_known2: the same without that
# one, so 1 or 0.  Clobbers rcx, rdx, rsi, rdi, r8, r9.
sv_known:
    mov rsi, [rbp+RQ_BODY]
    call l3_fits                    # sv_fits (first: it looks at no more than SV_MOST bytes), or less of it (zzllama.s)
    dec eax
    js 9f
sv_known2:
    mov rsi, [rbp+RQ_BODY]
    call sy_valid                   # js_valid; a decision is no stream (zzsys.s)
    cmp eax, 1
    jne 8f
    mov rsi, [rbp+RQ_BODY]
    call js_ws
    push rsi
    lea rdi, [rip+k_stream]
    call js_get
    pop rsi
    test rax, rax
    jz 8f
    cmp byte ptr [rax], 't'
    jne 8f
    push rsi
    call sb_given                   # a schema of the answer may be refused, which is seen when it is its turn
    pop rsi
    test rax, rax
    jnz 8f
    lea rdi, [rip+k_messages]
    call js_get
    test rax, rax
    jz 8f
    cmp byte ptr [rax], '['
    jne 8f
    mov eax, 1
9:  ret
8:  xor eax, eax
    ret

# Can the prompt of the document rsi not be too long, whatever is in it?  Its tokens are
# known only when it is rendered, and the buffers for that are the running request's.  But
# there are never more than what is counted here: a token has at least one byte, no byte
# of the document gives more than one of the prompt, and what the template adds (chat.s,
# render_prompt) is
# - up to 1,024 bytes once: the tools' text, the system line, a forced call;
# - behind every ',' and ':' that js_copy writes, a blank;
# - at most 31 bytes for an element of an array (a message, a tool call) or a parameter of
#   a call: each has a ',' or an opening bracket of its own before it, outside strings;
# - 35 bytes for a tool, which has such a character before it and its own '{': 64 are counted;
# - 27 bytes for a parameter of a call whose arguments came as a string: the two quotes
#   of its name each have a backslash before them there, as \" or as \u0022;
# - 3 bytes for an escape inside such a string, "\\u" without digits, which becomes \u0000.
# So bodies of about 200 KB of prose pass, and fewer KB of program text, which has more
# escaped quotes.  -> eax = 1 it fits, 0 not known; rdx = what was counted.  Clobbers rcx, rsi, rdi, r8.
sv_fits:
    mov r8, [rip+sv_most]
    test r8, r8
    jnz 1f
    mov r8d, SV_MOST
1:  mov edx, 1024
    xor edi, edi                    # 1: inside a string
2:  cmp rdx, r8
    ja 8f
    movzx eax, byte ptr [rsi]
    test al, al
    jz 9f
    inc rsi
    inc rdx
    cmp al, '\\'
    je 5f
    cmp al, '"'
    je 6f
    cmp al, ':'
    je 4f
    cmp al, ','
    je 3f
    cmp al, '['
    je 3f
    cmp al, '{'
    jne 2b
3:  test edi, edi
    jnz 4f
    add rdx, 31
4:  inc rdx
    jmp 2b
5:  cmp byte ptr [rsi], 0           # an escape: the character behind it is no quote or end
    je 9f
    cmp byte ptr [rsi], '"'
    je 51f
    cmp byte ptr [rsi], 'u'
    je 51f
    cmp byte ptr [rsi], '\\'
    jne 52f
    add rdx, 3
    jmp 52f
51: add rdx, 14
52: inc rsi
    inc rdx
    jmp 2b
6:  xor edi, 1
    jmp 2b
8:  xor eax, eax
    ret
9:  mov eax, 1
    ret

# In http_reply (http.s), in the place of the load of rdi: -> rdi = hbuf.  A request that
# has had the head of a stream cannot be given a status any more: what the response buffer
# holds, an error, goes out as an event of the stream, and the stream ends.  sv_known and
# the order of chat_complete are there so that this does not happen; it keeps the protocol
# if they ever miss a case.  Then it does not return to http_reply but to its caller.
# Clobbers all other caller-saved registers.
sv_reply:
    call rq_ent
    lea rdi, [rip+hbuf]
    bt qword ptr [rax+RQ_FLAG], RQB_HEAD
    jc 1f
    ret
1:  lea rsi, [rip+sv_data]
    mov edx, 6
    call sock_send
    mov rsi, [rip+rbuf]
    mov rdx, [rip+rb_p]
    sub rdx, rsi
    call sock_send
    call rb_reset
    lea rsi, [rip+sv_done]
    mov edx, 16
    call sock_send
    add rsp, 8                      # out of http_reply, which has saved rbx
    pop rbx
    ret

# ---- a header without an end, an accept that fails ----

# In handle (http.s), where its jump to the end was, when the buffer is full and the header
# has not ended: status 431, and the end of handle with the result 0.
sv_431:
    call rb_reset
    lea rsi, [rip+j_431]
    call rb_cstr
    lea rdi, [rip+st_431]
    call http_reply
    xor eax, eax
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

# In serve (http.s), in the place of the load of bf_n, when accept gave no connection: rax =
# its error.  -> rax = bf_n.  A signal, or a client that left before it was taken, passes.
# Any other error can last (no file descriptor or no memory is left) and is there again at
# once, with the connection still waiting: a pause, so that the loop does not take a
# processor for itself, and one line for all errors that follow each other.
# Clobbers all other caller-saved registers.
sv_noconn:
    cmp qword ptr [rip+quit], 0
    jne 9f
    cmp rax, -4                     # EINTR
    je 9f
    cmp rax, -103                   # ECONNABORTED (53 on macOS, a number accept never gives
    je 9f                           # on Linux)
    cmp rax, -53
    je 9f
    push rax
    call now_ms
    pop rdx
    mov rcx, [rip+ac_last]
    mov [rip+ac_last], rax
    test rcx, rcx
    jz 1f
    sub rax, rcx
    cmp rax, AC_NEW
    jb 2f
1:  push rdx
    call rb_reset
    lea rsi, [rip+sv_m6]
    call rb_cstr
    pop rax
    neg rax
    call rb_u64
    lea rsi, [rip+sv_m7]
    call sv_log
2:  mov eax, 7                      # poll with nothing to look at: a pause, which a signal ends
    xor edi, edi
    xor esi, esi
    mov edx, AC_WAIT
    syscall
9:  mov rax, [rip+bf_n]
    ret

# ---- a request whose client has left ----

# In handle (http.s), in the place of its call of chat_complete: rdi = the document.  A
# request that comes out of the queue (h_mode 2) is not begun when its client has left or
# the server is to end: rendering it, and going to the sequence it continues, would cost
# time and could cost a kept conversation.  The same for one that gave way and whose client
# left before its next turn: what it had read is among the kept sequences, and this line is
# its only one on stderr.  The caller frees the buffer (rq_free).  Clobbers all caller-saved registers, as chat_complete.
sv_chat:
    cmp qword ptr [rip+h_mode], 2
    jne sy_enter                    # chat_complete, or a decision (zzsys.s)
    push rdi
    call client_check
    pop rdi
    test rax, rax
    jz sy_enter
    cmp qword ptr [rip+quit], 0
    jne 1f
    call rb_reset
    lea rsi, [rip+sv_m1]
    call rb_cstr
    mov rax, [rip+h_len]
    call rb_u64
    lea rsi, [rip+sv_m2]
    call sv_log
1:  ret

# The response buffer and the text rsi behind it to stderr; the buffer is empty afterwards.
# Clobbers rax, rcx, rdx, rsi, rdi, r11.
sv_log:
    call rb_cstr
    mov eax, SYS_write
    mov edi, 2
    mov rsi, [rip+rbuf]
    mov rdx, [rip+rb_p]
    sub rdx, rsi
    syscall
    jmp rb_reset

# ---- requests with the same beginning ----

# The address of a variable of another fiber (its fbss lies in a slot, fiber.s): r15 = what
# sv_side gives for that fiber.
.macro OTHER reg, name
    lea \reg, [rip+\name]
    add \reg, r15
.endm

# rcx = a fiber that does not run -> r15 for OTHER.  Clobbers rax.
sv_side:
    lea rax, [rip+fb_at]
    mov r15, [rax+rcx*8]
    lea rax, [rip+fb_twin_b]
    mov r15, [rax+r15*8]
    lea rax, [rip+__start_fbss]
    sub r15, rax
    ret

# The fiber rcx -> r15 for it, r9 = the tokens its sequence has, r10 = how many of them the
# prompt (r12 = its ids, r13 = their number) begins with, and rsi = r12
# (sv_switch goes on with it).  Clobbers rax, rcx, rdx, rdi.
sv_there:
    call sv_side
    OTHER rax, seq_n
    mov r9, [rax]
    mov rdx, r9
    cmp rdx, r13
    cmova rdx, r13
    OTHER rdi, seq
    mov rsi, r12
    xor ecx, ecx
    call sv_common
    mov r10, rcx
    ret

# The first index from rcx on, below rdx, where the ids at rsi and rdi differ -> rcx; rdx
# when there is none (rcx when rcx >= rdx).  Clobbers rax.
sv_common:
1:  cmp rcx, rdx
    jae 2f
    mov eax, [rsi+rcx*4]
    cmp eax, [rdi+rcx*4]
    jne 2f
    inc rcx
    jmp 1b
2:  ret

# In chat_complete, in the place of its call of park_switch, with the same arguments (rsi =
# the ids of the prompt, rdx = their number, rcx = what it shares with the current
# sequence) and results (-> rax = 1: the current sequence is another one, match again).
#
# park_switch sees the current sequence of its own fiber and the kept ones.  Here the
# sequences of the other fibers are looked at too.  In this order:
# - one reads a prompt that begins like this one, and will pass a checkpoint this prompt can
#   go on from, SV_WAIT tokens or more behind all that is there for this prompt, in the sequences
#   of the fibers besides the reader too: wait.
#   Nothing is saved, loaded or changed before or during the wait, so the kept sequences
#   and the own one stay as they are.  After every batch of the reader everything is
#   looked at again, so whatever happened meanwhile (the reader was cut and its sequence
#   kept, it gave way, it ended) is met by the same rules.  This fiber never waits for one
#   that waits: only state 1 or 2 is a reader.  The wait ends, because the reader either
#   goes on to the checkpoint or stops reading.
# - one has a checkpoint within the common part, SV_FORK tokens or more behind all that is
#   there (of several the one that is furthest): a copy of its sequence up to there becomes the current one, and the current one
#   is kept first where park_switch would keep it.  -> 1.  When chat_complete comes back,
#   the prompt shares more with the current sequence than with any kept one, so that
#   park_switch has nothing to do and no second copy is made.
# - else: park_switch (by way of park_begin in zpark.s, which makes room for the prompt).
# While it waits, a request does what one does that reads: before every look feed_check
# (the client left; it gives way to a short request, on the first fiber; the chunks of
# ka_check).  When that ends the request, this routine does not return but leaves
# chat_complete the way .Lgone there does.
# Clobbers all caller-saved registers.
sv_switch:
    cmp qword ptr [rip+fb_on], 0
    je park_begin
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    mov r12, rsi
    mov r13, rdx
    mov r14, rcx
    xor ebp, ebp                    # now_ms when the wait began, 0 = no wait
.Lsv_look:
    mov rbx, r14                    # the longest part that is there for this prompt: of the own
    xor r8d, r8d                    # sequence, of the kept ones
1:  lea rax, [rip+park_n]
    mov rdx, [rax+r8*8]
    cmp rdx, r13
    cmova rdx, r13
    lea rax, [rip+park_mem]
    mov rdi, [rax+r8*8]             # (the ids come first: PK_IDS = 0)
    mov rsi, r12
    xor ecx, ecx
    call sv_common
    cmp rcx, rbx
    cmova rbx, rcx
    inc r8
    cmp r8, offset N_PARK
    jb 1b
    mov qword ptr [rip+sv_best], 0  # the last checkpoint within the common part that another
    mov qword ptr [rip+sv_next], 0  # fiber has: of all, of all but that fiber
    mov qword ptr [rip+sv_from], -1
    mov qword ptr [rip+sv_f], 0
11: mov rcx, [rip+sv_f]
    cmp rcx, [rip+fb_cur]
    je 14f
    call sv_there
    lea rax, [r13-1]                # (one token of this prompt or more is left to read)
    cmp r10, rax
    cmova r10, rax
    OTHER rsi, ck_pos
    xor edx, edx
    xor ecx, ecx
12: mov rax, [rsi+rcx*8]
    cmp rax, r10                    # (-1, unused, is above every position)
    ja 13f
    cmp rax, rdx
    cmova rdx, rax
13: inc rcx
    cmp rcx, offset N_CK
    jb 12b
    mov rax, [rip+sv_best]
    cmp rdx, rax
    jbe 131f
    mov [rip+sv_best], rdx
    mov rdx, [rip+sv_f]
    mov [rip+sv_from], rdx
    mov rdx, rax
131: cmp rdx, [rip+sv_next]
    jbe 14f
    mov [rip+sv_next], rdx
14: inc qword ptr [rip+sv_f]
    mov rax, [rip+sv_f]
    cmp rax, [rip+fb_most]
    jb 11b

    mov qword ptr [rip+sv_f], 0     # does one read what is worth a wait?
15: mov rcx, [rip+sv_f]
    cmp rcx, [rip+fb_cur]
    je 3f
    lea rax, [rip+fb_state]
    mov rax, [rax+rcx*8]
    dec rax
    cmp rax, 1
    ja 3f                           # neither 1 nor 2: it has no request, or it waits itself
    call sv_there
    cmp r10, r9                     # does it read, and what it has is all in this prompt?
    jne 3f
    OTHER rax, n_ids
    mov r11, [rax]
    cmp r9, r11
    jae 3f                          # its prompt is read
    mov rdx, r11
    cmp rdx, r13
    cmova rdx, r13
    OTHER rdi, ids
    mov rdi, [rdi]
    mov rcx, r10
    call sv_common                  # rcx = what the two prompts share
    dec r11                         # its last checkpoint in there: at a multiple of CK_STEP,
    cmp rcx, r11                    # with more of its prompt behind it, and one token of this
    cmova rcx, r11                  # prompt or more left to read
    lea rax, [r13-1]
    cmp rcx, rax
    cmova rcx, rax
    and rcx, -CK_STEP
    cmp r9, rcx
    jae 3f                          # it is past it
    mov rdx, [rip+sv_best]          # what is there without it
    mov rax, [rip+sv_f]
    cmp rax, [rip+sv_from]
    cmove rdx, [rip+sv_next]
    cmp rdx, rbx
    cmovb rdx, rbx
    cmp rdx, r9
    ja 3f                           # that is ahead of it
    lea rax, [rdx+SV_WAIT]
    cmp rcx, rax
    jb 3f
    test rbp, rbp                   # wait: the other fibers go on
    jnz 2f
    call now_ms
    mov rbp, rax
2:  mov rcx, [rip+fb_cur]
    lea rax, [rip+fb_n]             # no pass of another is merged with this fiber's
    mov qword ptr [rax+rcx*8], TMAX
    lea rax, [rip+fb_state]
    mov qword ptr [rax+rcx*8], SV_ST
    call fb_switch
    mov rcx, [rip+fb_cur]
    lea rax, [rip+fb_state]
    mov qword ptr [rax+rcx*8], 0
    mov qword ptr [rip+head_last], 0    # (another's setting: one variable for all)
    call feed_check
    test rax, rax
    jz .Lsv_look
    pop r15                         # the request ends here, or gave way
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    add rsp, 8                      # not back into chat_complete, but out of it
    cmp qword ptr [rip+yielded], 0
    jne 22f                         # it runs again: no log line yet
    call now_ms
    mov [rip+t_prompt], rax
    call rq_ent                     # the counts of its first start, 0 when it was not matched yet
    xor ecx, ecx
    bt qword ptr [rax+RQ_FLAG], RQB_COUNTED
    cmovc rcx, [rax+RQ_CACHED]
    mov [rip+n_cached], rcx
    mov ecx, 0
    bt qword ptr [rax+RQ_FLAG], RQB_SAVED
    cmovc rcx, [rax+RQ_SHARED]
    mov [rip+n_shared], rcx
    call log_request
22: pop r15                         # what chat_complete saved
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

3:  inc qword ptr [rip+sv_f]
    mov rax, [rip+sv_f]
    cmp rax, [rip+fb_most]
    jb 15b
    test rbp, rbp                   # no wait, or its end: a slice of reading begins here
    jz 31f                          # (feed_check), or a request whose wait was long would give
    call now_ms                     # way again before it has read anything
    mov [rip+t_run], rax
31: mov rdx, [rip+sv_best]
    lea rax, [rbx+SV_FORK]
    cmp rdx, rax
    jae .Lsv_fork
    mov rsi, r12
    mov rdx, r13
    mov rcx, r14
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    jmp park_begin

# The first rdx tokens of the sequence of fiber sv_from, where it has a checkpoint, become the
# current sequence.  Read are its ids, its checkpoints up to there and its caches below
# that position, none of which a pass that is under way changes; not its present state.
# So this is what gen_rewind to that checkpoint would leave of it.
.Lsv_fork:
    mov rbx, rdx
    mov rcx, [rip+sv_from]
    call sv_side
    call run_seen                   # (zpark.s) what the caches of this fiber hold
    mov rax, [rip+seq_n]            # the current sequence is kept first (see park_switch)
    sub rax, r14
    cmp rax, offset PARK_MIN
    jb 1f
    call park_keep
1:  mov rdx, r13                    # and there is room for the prompt and its answer in this
    xor ecx, ecx                    # fiber's caches, of which nothing is in use any more
    call park_ahead
    OTHER rsi, seq
    lea rdi, [rip+seq]
    mov rcx, rbx
    rep movsd
    xor r12d, r12d
2:  OTHER rax, ck_pos
    mov rax, [rax+r12*8]
    cmp rax, rbx                    # beyond it, or unused (-1)
    jbe 3f
    mov rax, -1
3:  lea rcx, [rip+ck_pos]
    mov [rcx+r12*8], rax
    cmp rax, -1
    je 4f
    OTHER rax, ck_age               # with the marks: the end of a prompt, a pin
    mov rax, [rax+r12*8]
    lea rcx, [rip+ck_age]
    mov [rcx+r12*8], rax
    mov rcx, [rip+state_size]
    mov rax, rcx
    imul rax, r12
    OTHER rsi, ck_mem
    mov rsi, [rsi]
    add rsi, rax
    mov rdi, [rip+ck_mem]
    add rdi, rax
    call par_copy
4:  inc r12
    cmp r12, offset N_CK
    jb 2b
    mov edi, offset N_PARK          # room for them in the spare place
    mov rsi, rbx
    mov r10, -1
    call park_room
    mov ecx, offset N_PARK          # the caches, by way of the place that holds the current
    lea rax, [rip+park_mem]         # sequence while the file of -k is written (keep_write
    mov r12, [rax+rcx*8]            # fills it anew every time).  Without -k its memory is
                                    # used only here and by park_leave (zpark.s): the caches
                                    # of rbx positions, and kept
    add r12, [rip+pk_ctx]
    mov rcx, [rip+sv_from]
    lea rax, [rip+fb_at]
    mov rcx, [rax+rcx*8]
    lea rax, [rip+fb_mc]
    mov rax, [rax+rcx*8]
    mov [rip+mc_at], rax
    call model_swap
    mov rdi, r12
    mov rdx, rbx
    call ctx_save
    call model_swap
    mov rsi, r12
    mov rdx, rbx
    call ctx_load
    mov qword ptr [rip+pe_pos], 0   # the kept logits belong to the sequence that was there
    mov rdi, rbx
    call gen_rewind
    call rb_reset
    lea rsi, [rip+sv_m3]
    call rb_cstr
    mov rax, rbx
    call rb_u64
    lea rsi, [rip+sv_m4]
    call rb_cstr
    xor eax, eax
    test rbp, rbp
    jz 5f
    call now_ms
    sub rax, rbp
5:  call rb_u64
    lea rsi, [rip+sv_m5]
    call sv_log
    mov qword ptr [rip+park_resumed], 0
    mov eax, 1
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret
