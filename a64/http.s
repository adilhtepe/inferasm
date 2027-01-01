# AArch64.  Written by tools/a64/port.py from src/http.s: a change belongs there, or
# in tools/a64/hand/ (docs/arm64.md).  The registers have the names of a64/defs.inc.
#
# HTTP server: one request per connection.  Up to FB_N chat requests are computed at a time, one
# by each fiber (fiber.s, D35, D165); others wait in a queue, and a connection that comes while
# a request runs is read at once (side_door).
# GET  /health                 {"status":"ok"}
# GET  /v1/models              the one model
# POST /v1/chat/completions    chat.s
.include "defs.inc"

.equ REQ_MAX, 16 << 20              // chat.s sizes its buffers for this

.bss
.section fbss,"aw",@nobits          // per fiber, see fiber.s
.balign 64
.balign 8
req:
    .space 8                        // request bytes
.balign 8
req_len:
    .space 8
.balign 8
h_mode:
    .space 8                        // handle: 0 = read and answer, 1 = side door (a chat request
# is not run, rax = 1), 2 = the bytes are there (h_len)
.balign 8
h_len:
    .space 8                        // bytes of the request handle found to be a chat request
# The next three and pq_y let a long prompt give way to a short request (feed_check): the
# prompt that is processed on the first fiber stops (yielded = 1), goes back into the queue
# right behind the short request, and is run again, where it finds what it has done among
# the kept sequences (unless another one was kept meanwhile and took its place: below
# KEEP_SHORT tokens it is of the kind that gives way first, zpark.s; it is then read again).
.balign 8
cur_y:
    .space 8                        // how many times the request that runs may still give way
.balign 8
t_run:
    .space 8                        // now_ms when it started
.balign 8
yielded:
    .space 8                        // not 0: the request stopped to let another go first
.bss
.balign 64
.lcomm lfd, 8
.lcomm main_pid, 8
.lcomm main_tid, 8
.lcomm quit, 8                      // SIGTERM or SIGINT came: end after keeping the conversations
.equ PQ_N, 8                        // chat requests that can wait
.equ QUANTUM, 10000                 // initial prefill time slice, milliseconds
.equ Y_BUDGET, 8                    // interruptions of a prefill; one that gets on is given more (y_left)
.lcomm pq_fd, PQ_N*8                // the queue, the oldest first: connection,
.lcomm pq_buf, PQ_N*8               // request bytes,
.lcomm pq_len, PQ_N*8               // their number,
.lcomm pq_y, PQ_N*8                 // and its remaining yield budget
.lcomm pq_n, 8
.lcomm bf_gone, 88                  // (keeps the place of what follows; the request buffers: bf in zzzturn.s)
.lcomm bf_n, 8
.globl yielded, pq_n, cur_y, t_run
.globl req, h_mode, h_len, quit     // zserve.s
.globl pq_fd, pq_buf, bf_n, hbuf, side_door // zserve.s
.lcomm hbuf, 512

.section .rodata
h_get_health:
    .asciz "GET /health"
h_get_models1:
    .asciz "GET /v1/models"
h_get_models2:
    .asciz "GET /models"
h_post_chat1:
    .asciz "POST /v1/chat/completions"
h_post_chat2:
    .asciz "POST /chat/completions"
h_clen:
    .asciz "\ncontent-length:"
h_end:
    .asciz "\r\n\r\n"
h_http:
    .asciz "HTTP/1.1 "
h_hdr:
    .asciz "\r\nContent-Type: application/json\r\nAccess-Control-Allow-Origin: *\r\nConnection: close\r\nContent-Length: "
j_health:
    .asciz "{\"status\":\"ok\"}"
    MSG_IN
j_models:
    .asciz "{\"object\":\"list\",\"data\":[{\"id\":\"qwen4-35b-a3b\",\"object\":\"model\",\"created\":0,\"owned_by\":\"inferasm\"}]}"
    MSG_OUT
j_404:
    .asciz "{\"error\":{\"message\":\"no such route\",\"type\":\"invalid_request_error\"}}"
j_400:
    .asciz "{\"error\":{\"message\":\"the request body is not a valid JSON object\",\"type\":\"invalid_request_error\"}}"
st_404:
    .asciz "404 Not Found"
st_411:
    .asciz "411 Length Required"
st_413:
    .asciz "413 Content Too Large"
j_411:
    .asciz "{\"error\":{\"message\":\"a POST needs a Content-Length\",\"type\":\"invalid_request_error\"}}"
j_413:
    .asciz "{\"error\":{\"message\":\"the request is larger than 16 MiB\",\"type\":\"invalid_request_error\"}}"
    NAMED e_sock, "inferasm: cannot listen on that port\n"
    NAMED s_listen, "inferasm: listening on 127.0.0.1 port "

.text
.globl serve, sock_send, http_reply, client_check, feed_check
.globl route_is, h_post_chat2       // zzsys.s
.globl j_models                     // zzchat.s
.globl h_end, h_clen, h_get_health, h_get_models1, j_health, j_404, j_400, j_411, j_413 // zzdense.s
.globl st_404, st_411, st_413, find_nocase, sock_timeouts, s_listen, e_sock // zzdense.s

# Send rdx bytes at rsi to the client; a failure marks the client as gone.
# Clobbers rax, rcx, rdx, rsi, rdi, r8, r9, r10, r11.
sock_send:
1:  cbz rdx, 2f
    adrp t1, client_gone
    ldr t0, [t1, :lo12:client_gone]
    cbnz t0, 2f
    adrp t0, cfd
    ldr rdi, [t0, :lo12:cfd]
    mov r10d, #0x4000               // MSG_NOSIGNAL
    mov r8d, #0
    mov r9d, #0
    SYSCALL SYS_sendto
    cmp rax, #0
    b.le 3f
    add rsi, rsi, rax
    sub rdx, rdx, rax
    b 1b
2:  ret
3:  mov t0, #1
    adrp t1, client_gone
    str t0, [t1, :lo12:client_gone]
    ret

# Has the client closed its connection (the next read would give the end of the stream,
# or an error)?  Then it is marked as gone.  -> rax = client_gone.
# Clobbers rcx, rdx, rsi, rdi, r8, r9, r10, r11.
client_check:
    PUSH x30
    bl sv_door                      // side_door, then the streams that wait hear of it (zserve.s)
    adrp t1, quit                   // the server is to end: the request ends like one whose
    ldr t0, [t1, :lo12:quit]
    cbz t0, 0f                      // client left
    mov t0, #1
    adrp t1, client_gone
    str t0, [t1, :lo12:client_gone]
0:  adrp t1, client_gone
    ldr t0, [t1, :lo12:client_gone]
    cbnz t0, 1f
    sub sp, sp, #16
    adrp t0, cfd
    ldr rdi, [t0, :lo12:cfd]
    mov rsi, sp
    mov edx, #1
    mov r10d, #0x42
    mov r8d, #0
    mov r9d, #0
    SYSCALL SYS_recvfrom
    add sp, sp, #16
    cmp rax, #0
    b.gt 2f
    cmn rax, #11                    // EAGAIN: nothing to read, still there
    b.eq 1f
    mov t0, #1
    adrp t1, client_gone
    str t0, [t1, :lo12:client_gone]
1:  adrp t0, client_gone
    ldr rax, [t0, :lo12:client_gone]
    POP x30
    ret
2:  sub sp, sp, #256                // further bytes: read and drop them, so that the end
    adrp t0, cfd
    ldr rdi, [t0, :lo12:cfd]
    mov rsi, sp
    mov edx, #256
    mov r10d, #0x40                 // MSG_DONTWAIT
    mov r8d, #0
    mov r9d, #0
    SYSCALL SYS_recvfrom
    add sp, sp, #256
    b 1b

# Send a complete JSON response whose body is the response buffer.  rdi = status text.
# Clobbers all caller-saved registers.
http_reply:
    PUSH x30
    PUSH rbx
    mov rbx, rdi
    bl sv_reply                     // lea rdi, [rip+hbuf]; no second head for a stream (zserve.s)
    LA rsi, h_http
    bl 9f
    mov rsi, rbx
    bl 9f
    LA rsi, h_hdr
    bl 9f
    adrp t0, rb_p
    ldr rax, [t0, :lo12:rb_p]
    adrp t1, rbuf
    ldr t0, [t1, :lo12:rbuf]
    sub rax, rax, t0
    bl fmt_u64
    movz t0w, #0xa0d
    movk t0w, #0xa0d, lsl #16
    str t0w, [rdi]
    add rdi, rdi, #4
    LA rsi, hbuf
    mov rdx, rdi
    sub rdx, rdx, rsi
    bl sock_send
    adrp t0, rbuf
    ldr rsi, [t0, :lo12:rbuf]
    adrp t0, rb_p
    ldr rdx, [t0, :lo12:rb_p]
    sub rdx, rdx, rsi
    bl sock_send
    bl rb_reset
    POP rbx
    POP x30
    ret
9:  ldrb eax, [rsi]                 // copy a zero-terminated string to rdi
    cbz eax, 10f
    strb eax, [rdi]
    add rsi, rsi, #1
    add rdi, rdi, #1
    b 9b
10: ret

# ZF set when the text at rsi starts with the zero-terminated string rdi, followed by a
# blank or '?'.  Clobbers rax, rcx.
route_is:
    mov ecx, #0
1:  ldrb t0w, [rdi, rcx]
    bfi rax, t0, #0, #8
    uxtb t0w, eax
    cbz t0w, 2f
    uxtb t0w, eax
    ldrb t1w, [rsi, rcx]
    cmp t0w, t1w
    b.ne 3f
    add rcx, rcx, #1
    b 1b
2:  ldrb t0w, [rsi, rcx]
    bfi rax, t0, #0, #8
    uxtb t0w, eax
    cmp t0w, #' '
    b.eq 3f
    uxtb t0w, eax
    cmp t0w, #'?'
3:  ret

# Listen on 127.0.0.1 and serve forever.  rdi = port.
serve:
    PUSH x30
    PUSH rbx
    PUSH r12
    PUSH r13
    mov r12, rdi
    mov ebx, #0                     // request buffers: one per place in the queue, one for
1:  mov edi, #REQ_MAX               // each running request, one for the side door (memory is
    bl alloc                        // used as far as a request reaches)
    LA rcx, bf
    str rax, [rcx, rbx, lsl #3]
    add ebx, ebx, #1
    cmp ebx, #RQ_N
    b.lo 1b
    mov t0, #RQ_N
    adrp t1, bf_n
    str t0, [t1, :lo12:bf_n]
    bl dnc_fibers                   // fb_init, the other fibers: several requests at a time (fiber.s);
# none with a model of another architecture (zzchat.s)
    sub sp, sp, #32                 // ignore SIGPIPE: a closed stderr must not end the server
    mov t0, #1                      // SIG_IGN
    str t0, [sp]
    str xzr, [sp, #8]
    str xzr, [sp, #16]
    str xzr, [sp, #24]
    mov edi, #13
    mov rsi, sp
    mov edx, #0
    mov r10d, #8
    SYSCALL SYS_rt_sigaction
    SYSCALL SYS_getpid
    adrp t0, main_pid
    str rax, [t0, :lo12:main_pid]
    SYSCALL SYS_gettid
    adrp t0, main_tid
    str rax, [t0, :lo12:main_tid]
    LA rax, on_term                 // SIGTERM, SIGINT: on_term, without SA_RESTART
    str rax, [sp]
    mov t0, #0x04000000             // SA_RESTORER
    str t0, [sp, #8]
    LA rax, sig_return
    str rax, [sp, #16]
    str xzr, [sp, #24]
    mov edi, #15
    mov rsi, sp
    mov edx, #0
    mov r10d, #8
    SYSCALL SYS_rt_sigaction
    mov edi, #2
    mov rsi, sp
    mov edx, #0
    mov r10d, #8
    SYSCALL SYS_rt_sigaction
    add sp, sp, #32
    mov edi, #2
    mov esi, #1
    mov edx, #0
    SYSCALL SYS_socket
    tbnz rax, #63, .Lsock
    adrp t0, lfd
    str rax, [t0, :lo12:lfd]
    sub sp, sp, #16
    mov t0w, #1
    str t0w, [sp]
    adrp t0, lfd
    ldr rdi, [t0, :lo12:lfd]
    mov esi, #1
    mov edx, #2
    mov r10, sp
    mov r8d, #4
    SYSCALL SYS_setsockopt
    mov t0w, #2                     // sockaddr_in: family, port, address
    strh t0w, [sp]
    mov eax, r12d
    rev16 eax, eax
    strh eax, [sp, #2]
    movz t0w, #0x7f
    movk t0w, #0x100, lsl #16
    str t0w, [sp, #4]
    str xzr, [sp, #8]
    adrp t0, lfd
    ldr rdi, [t0, :lo12:lfd]
    mov rsi, sp
    mov edx, #16
    SYSCALL SYS_bind
    add sp, sp, #16
    tbnz rax, #63, .Lsock
    adrp t0, lfd
    ldr rdi, [t0, :lo12:lfd]
    mov esi, #16
    SYSCALL SYS_listen
    tbnz rax, #63, .Lsock
    LA rax, conn_waits
    adrp t0, keep_poll
    str rax, [t0, :lo12:keep_poll]
    LA rsi, s_listen
    bl out_cstr
    mov rax, r12
    bl out_u64
    mov t0w, #10
    bfi rax, t0, #0, #8
    bl out_char
    bl ver_serve                    // the build on a line of its own, then out_flush (zver.s)
1:  adrp t1, quit
    ldr t0, [t1, :lo12:quit]
    cbnz t0, .Lquit
    adrp t1, pq_n
    ldr t0, [t1, :lo12:pq_n]
    cbnz t0, 10f
    bl fb_busy
    b.eq 10f
    bl fb_rest                      // nothing waits and other fibers have requests: they
    adrp t0, head_last
    str xzr, [t0, :lo12:head_last]
    b 1b
10: adrp t0, bf_n                   // a buffer for the next request
    ldr rax, [t0, :lo12:bf_n]
    sub rax, rax, #1
    adrp t0, bf_n
    str rax, [t0, :lo12:bf_n]
    LA rcx, bf
    ldr rax, [rcx, rax, lsl #3]
    adrp t0, req
    str rax, [t0, :lo12:req]
    adrp t1, pq_n
    ldr t0, [t1, :lo12:pq_n]
    cbz t0, 3f
    adrp t0, bf_n                   // the oldest waiting request: its buffer instead
    ldr rax, [t0, :lo12:bf_n]
    LA rcx, bf
    adrp t0, req
    ldr rdx, [t0, :lo12:req]
    str rdx, [rcx, rax, lsl #3]
    add rax, rax, #1
    adrp t0, bf_n
    str rax, [t0, :lo12:bf_n]
    adrp t0, pq_fd
    ldr rax, [t0, :lo12:pq_fd]
    adrp t0, cfd
    str rax, [t0, :lo12:cfd]
    adrp t0, pq_buf
    ldr rax, [t0, :lo12:pq_buf]
    adrp t0, req
    str rax, [t0, :lo12:req]
    adrp t0, pq_len
    ldr rax, [t0, :lo12:pq_len]
    adrp t0, h_len
    str rax, [t0, :lo12:h_len]
    adrp t0, pq_y
    ldr rax, [t0, :lo12:pq_y]
    adrp t0, cur_y
    str rax, [t0, :lo12:cur_y]
    adrp t0, pq_n
    ldr rcx, [t0, :lo12:pq_n]
    sub rcx, rcx, #1
    adrp t0, pq_n
    str rcx, [t0, :lo12:pq_n]
    mov eax, #0
2:  cmp rax, rcx                    // the others move up
    b.hs 21f
    LA rdx, pq_fd
    add t0, rdx, rax, lsl #3
    ldr rsi, [t0, #8]
    str rsi, [rdx, rax, lsl #3]
    LA rdx, pq_buf
    add t0, rdx, rax, lsl #3
    ldr rsi, [t0, #8]
    str rsi, [rdx, rax, lsl #3]
    LA rdx, pq_len
    add t0, rdx, rax, lsl #3
    ldr rsi, [t0, #8]
    str rsi, [rdx, rax, lsl #3]
    LA rdx, pq_y
    add t0, rdx, rax, lsl #3
    ldr rsi, [t0, #8]
    str rsi, [rdx, rax, lsl #3]
    add rax, rax, #1
    b 2b
21: mov t0, #2
    adrp t1, h_mode
    str t0, [t1, :lo12:h_mode]
    b 4f
3:  adrp t1, keep_secs
    ldr t0, [t1, :lo12:keep_secs]
    cbz t0, 30f
    adrp t1, keep_dirty
    ldr t0, [t1, :lo12:keep_dirty]
    cbz t0, 30f
    sub sp, sp, #16                 // -K: when nothing comes for that long, the conversations
    adrp t0, lfd                    // go to the file of -k, so that a server that is killed
    ldr rax, [t0, :lo12:lfd]
    str eax, [sp]                   // or crashes loses what came after, not everything
    mov t0w, #1                     // POLLIN
    str t0w, [sp, #4]
    mov rdi, sp
    mov esi, #1
    adrp t1, keep_secs
    ldr t0, [t1, :lo12:keep_secs]
    mov t2, #1000
    mul rdx, t0, t2
    SYS_POLL
    add sp, sp, #16
    cbnz rax, 30f                   // a connection, or a signal
    mov t0, #1
    adrp t1, keep_idle
    str t0, [t1, :lo12:keep_idle]
    bl park_write                   // (zpark.s) keep_write, after room was made for its copy
    adrp t0, keep_idle
    str xzr, [t0, :lo12:keep_idle]
    adrp t1, keep_ok
    ldr t0, [t1, :lo12:keep_ok]
    cbz t0, 30f                     // it gave way to a connection: again after the next request
    adrp t0, keep_dirty
    str xzr, [t0, :lo12:keep_dirty]
30: mov eax, #43                    // accept
    adrp t0, lfd
    ldr rdi, [t0, :lo12:lfd]
    mov esi, #0
    mov edx, #0
    SYSCALL SYS_accept
    tbz rax, #63, 31f
    bl sv_noconn                    // mov rax, [rip+bf_n]; an error that lasts: a pause (zserve.s)
    LA rcx, bf
    adrp t0, req
    ldr rdx, [t0, :lo12:req]
    str rdx, [rcx, rax, lsl #3]
    add rax, rax, #1
    adrp t0, bf_n
    str rax, [t0, :lo12:bf_n]
    b 1b
31: adrp t0, cfd
    str rax, [t0, :lo12:cfd]
    adrp t0, h_mode
    str xzr, [t0, :lo12:h_mode]
    mov t0, #Y_BUDGET
    adrp t1, cur_y
    str t0, [t1, :lo12:cur_y]
4:  adrp t0, client_gone
    str xzr, [t0, :lo12:client_gone]
    adrp t0, yielded
    str xzr, [t0, :lo12:yielded]
    adrp t0, cfd                    // 30 s to receive, 30 s for a send to make progress
    ldr rdi, [t0, :lo12:cfd]
    mov esi, #30
    bl sock_timeouts
    bl now_ms
    adrp t0, t_run
    str rax, [t0, :lo12:t_run]
    bl handle
    adrp t0, cur_logits             // the workspaces they lie in are the other fibers' too
    str xzr, [t0, :lo12:cur_logits]
    adrp t1, yielded
    ldr t0, [t1, :lo12:yielded]
    cbz t0, 5f
# feed_check made room. Resume immediately after the short request.
    adrp t0, pq_n
    ldr rax, [t0, :lo12:pq_n]
.Lq_open:
    cmp rax, #1
    b.ls .Lq_slot
    LA rcx, pq_fd
    add t0, rcx, rax, lsl #3
    ldr rdx, [t0, #-8]
    str rdx, [rcx, rax, lsl #3]
    LA rcx, pq_buf
    add t0, rcx, rax, lsl #3
    ldr rdx, [t0, #-8]
    str rdx, [rcx, rax, lsl #3]
    LA rcx, pq_len
    add t0, rcx, rax, lsl #3
    ldr rdx, [t0, #-8]
    str rdx, [rcx, rax, lsl #3]
    LA rcx, pq_y
    add t0, rcx, rax, lsl #3
    ldr rdx, [t0, #-8]
    str rdx, [rcx, rax, lsl #3]
    sub rax, rax, #1
    b .Lq_open
.Lq_slot:
    LA rcx, pq_fd
    adrp t0, cfd
    ldr rdx, [t0, :lo12:cfd]
    str rdx, [rcx, rax, lsl #3]
    LA rcx, pq_buf
    adrp t0, req
    ldr rdx, [t0, :lo12:req]
    str rdx, [rcx, rax, lsl #3]
    LA rcx, pq_len
    adrp t0, h_len
    ldr rdx, [t0, :lo12:h_len]
    str rdx, [rcx, rax, lsl #3]
    LA rcx, pq_y
    bl y_left                       // -> rdx = cur_y - 1, or 1 while its reading gets on (zserve.s)
    str rdx, [rcx, rax, lsl #3]
    adrp t1, pq_n
    ldr t0, [t1, :lo12:pq_n]
    add t0, t0, #1
    adrp t2, pq_n
    str t0, [t2, :lo12:pq_n]
    b 1b
5:  mov eax, #3                     // close
    adrp t0, cfd
    ldr rdi, [t0, :lo12:cfd]
    SYSCALL SYS_close
    adrp t0, bf_n
    ldr rax, [t0, :lo12:bf_n]
    LA rcx, bf
    bl rq_free                      // mov rdx, [rip+req]; the request is forgotten (zserve.s)
    str rdx, [rcx, rax, lsl #3]
    add rax, rax, #1
    adrp t0, bf_n
    str rax, [t0, :lo12:bf_n]
    b 1b
.Lquit:
    bl keep_stop                    // (zpark.s) keep_write, if a request ran since the last time
    POP x30
    b exit_ok
.Lsock:
    LA rsi, e_sock
    POP x30
    b die

# -> rax != 0 when a connection waits at the listening socket (or the socket was shut
# down, or a signal came).  Clobbers rcx, rdx, rsi, rdi, r11.
conn_waits:
    sub sp, sp, #16
    adrp t0, lfd
    ldr rax, [t0, :lo12:lfd]
    str eax, [sp]
    mov t0w, #1                     // POLLIN
    str t0w, [sp, #4]
    mov rdi, sp
    mov esi, #1
    mov edx, #0
    SYS_POLL
    add sp, sp, #16
    ret

# The other fibers (fiber.s): whenever one is woken it takes the requests that wait, one
# after the other, and gives way when there is none.  A conversation it has served goes
# to the kept ones (gen_park).  Never returns.
.globl f1_main
f1_main:
1:  PUSH x30
.Lf1_main_in:
    adrp t1, pq_n
    ldr t0, [t1, :lo12:pq_n]
    cbz t0, 8f
    adrp t0, pq_fd                  // the oldest waiting request
    ldr rax, [t0, :lo12:pq_fd]
    adrp t0, cfd
    str rax, [t0, :lo12:cfd]
    adrp t0, pq_buf
    ldr rax, [t0, :lo12:pq_buf]
    adrp t0, req
    str rax, [t0, :lo12:req]
    adrp t0, pq_len
    ldr rax, [t0, :lo12:pq_len]
    adrp t0, h_len
    str rax, [t0, :lo12:h_len]
    adrp t0, pq_n
    ldr rcx, [t0, :lo12:pq_n]
    sub rcx, rcx, #1
    adrp t0, pq_n
    str rcx, [t0, :lo12:pq_n]
    mov eax, #0
2:  cmp rax, rcx                    // the others move up
    b.hs 3f
    LA rdx, pq_fd
    add t0, rdx, rax, lsl #3
    ldr rsi, [t0, #8]
    str rsi, [rdx, rax, lsl #3]
    LA rdx, pq_buf
    add t0, rdx, rax, lsl #3
    ldr rsi, [t0, #8]
    str rsi, [rdx, rax, lsl #3]
    LA rdx, pq_len
    add t0, rdx, rax, lsl #3
    ldr rsi, [t0, #8]
    str rsi, [rdx, rax, lsl #3]
    LA rdx, pq_y
    add t0, rdx, rax, lsl #3
    ldr rsi, [t0, #8]
    str rsi, [rdx, rax, lsl #3]
    add rax, rax, #1
    b 2b
3:  mov t0, #2
    adrp t1, h_mode
    str t0, [t1, :lo12:h_mode]
    adrp t0, cur_y                  // these fibers do not give way
    str xzr, [t0, :lo12:cur_y]
    adrp t0, client_gone
    str xzr, [t0, :lo12:client_gone]
    adrp t0, yielded
    str xzr, [t0, :lo12:yielded]
    adrp t0, head_last
    str xzr, [t0, :lo12:head_last]
    adrp t0, cfd
    ldr rdi, [t0, :lo12:cfd]
    mov esi, #30
    bl sock_timeouts
    bl now_ms
    adrp t0, t_run
    str rax, [t0, :lo12:t_run]
    bl handle
    adrp t0, cfd
    ldr rdi, [t0, :lo12:cfd]
    SYSCALL SYS_close
    adrp t0, bf_n
    ldr rax, [t0, :lo12:bf_n]
    LA rcx, bf
    bl rq_free                      // mov rdx, [rip+req], as in serve
    str rdx, [rcx, rax, lsl #3]
    add rax, rax, #1
    adrp t0, bf_n
    str rax, [t0, :lo12:bf_n]
    bl park_quit                    // (zpark.s) gen_park, and memory of long caches given back
    b .Lf1_main_in
8:  bl fb_rest
    b .Lf1_main_in

# SIGTERM or SIGINT.  The kernel may hand it to any thread: a worker passes it on to the
# main thread.  There it sets quit and shuts the listening socket down, so that accept
# returns now and whenever it is called (the signal may come just before the call).
on_term:
    mov r8d, edi
    SYSCALL SYS_gettid
    adrp t1, main_tid
    ldr t0, [t1, :lo12:main_tid]
    cmp rax, t0
    b.eq 1f
    adrp t0, main_pid
    ldr rdi, [t0, :lo12:main_pid]
    adrp t0, main_tid
    ldr rsi, [t0, :lo12:main_tid]
    mov edx, r8d
    SYSCALL SYS_tgkill
    ret
1:  mov t0, #1
    adrp t1, quit
    str t0, [t1, :lo12:quit]
    adrp t0, lfd
    ldr rdi, [t0, :lo12:lfd]
    mov esi, #0
    SYSCALL SYS_shutdown
    ret
sig_return:
    mov eax, #15                    // rt_sigreturn
    SYSCALL SYS_rt_sigreturn

# Read one request from the client and answer it.
handle:
    PUSH x30
    PUSH rbx
    PUSH r12
    PUSH r13
    PUSH r14
    mov r14d, #0                    // result
    mov ebx, #0                     // bytes read
    mov r12d, #0                    // end of the header, once found
    mov r13, #-1                    // body length; -1 = the header gives none
    adrp t1, h_mode
    ldr t0, [t1, :lo12:h_mode]
    cmp t0, #2
    b.ne 1f
    adrp t0, h_len                  // a request that waited: its bytes are in the buffer
    ldr rbx, [t0, :lo12:h_len]
    adrp t0, req
    ldr rax, [t0, :lo12:req]
    b 10f
1:  mov rdx, #(REQ_MAX-1)
    subs rdx, rdx, rbx
    b.eq sv_431                     // a header without an end: refused (zserve.s), then as 9f
    adrp t0, cfd
    ldr rdi, [t0, :lo12:cfd]
    bl rq_new                       // rsi = [rip+req]; nothing is known of the request (zserve.s)
    add rsi, rsi, rbx
    mov eax, #0                     // read
    SYSCALL SYS_read
    cmp rax, #0
    b.le 9f
    add rbx, rbx, rax
    adrp t0, req
    ldr rax, [t0, :lo12:req]
10: strb wzr, [rax, rbx]
    cbnz r12, 3f
    mov rsi, rax
    add rdx, rax, rbx
    LA rdi, h_end
    bl mem_find
    cbz rax, 1b
    add r12, rax, #4
    adrp t0, req                    // Content-Length at the start of a header line, in
    ldr rsi, [t0, :lo12:req]
    mov rdx, r12                    // any letter case
    LA rdi, h_clen
    bl find_nocase
    cbz rax, 3f
    add rsi, rax, #16
2:  ldrb t0w, [rsi]
    cmp t0w, #' '
    b.eq 20f
    ldrb t0w, [rsi]
    cmp t0w, #9
    b.ne 21f
20: add rsi, rsi, #1
    b 2b
21: ldrb eax, [rsi]
    sub eax, eax, #'0'
    cmp eax, #9
    b.hi 3f                         // not a number: as if the header were not there
    mov r13d, #0
22: ldrb eax, [rsi]                 // the number, stopping once it is too large anyway
    sub eax, eax, #'0'
    cmp eax, #9
    b.hi 3f
    mov t0, #10
    mul r13, r13, t0
    add r13, r13, rax
    add rsi, rsi, #1
    mov t0, #REQ_MAX
    cmp r13, t0
    b.ls 22b
    bl rb_reset
    LA rsi, j_413
    bl rb_cstr
    LA rdi, st_413
    bl http_reply
    b 9f
3:  cmn r13, #1
    b.ne 31f
    adrp t0, req                    // no length: fine for a GET, not for a POST
    ldr rax, [t0, :lo12:req]
    ldr t0w, [rax]                  // "POST"
    movz t1w, #0x4f50
    movk t1w, #0x5453, lsl #16
    cmp t0w, t1w
    b.ne 32f
    bl rb_reset
    LA rsi, j_411
    bl rb_cstr
    LA rdi, st_411
    bl http_reply
    b 9f
32: mov r13d, #0
31: mov rax, r12
    adrp t1, req
    ldr t0, [t1, :lo12:req]
    sub rax, rax, t0
    add rax, rax, r13
    mov t0, #(REQ_MAX-1)
    cmp rax, t0
    b.hi 33f
    cmp rbx, rax
    b.lo 1b
    b 34f
33: bl rb_reset                     // header and body together do not fit
    LA rsi, j_413
    bl rb_cstr
    LA rdi, st_413
    bl http_reply
    b 9f
34: bl rb_reset
    adrp t0, req
    ldr rsi, [t0, :lo12:req]
    LA rdi, h_get_health
    bl route_is
    b.eq 4f
    LA rdi, h_get_models1
    bl route_is
    b.eq 5f
    LA rdi, h_get_models2
    bl route_is
    b.eq 5f
    LA rdi, h_post_chat1
    bl route_is
    b.eq 6f
    bl sy_route                     // lea rdi, [rip+h_post_chat2]; or the path of a decision (zzsys.s)
    bl route_is
    b.eq 6f
    bl sy_lost                      // lea rsi, [rip+j_404]; or what is said to a request for
    bl rb_cstr
    bl sy_lost2                     // lea rdi, [rip+st_404]; or its status
    bl http_reply
    b 9f
4:  LA rsi, j_health
    bl rb_cstr
    LA rdi, st_200
    bl http_reply
    b 9f
5:  bl dnc_models                   // lea rsi, [rip+j_models]; or that of zzchat.s
    bl rb_cstr
    LA rdi, st_200
    bl http_reply
    b 9f
6:  adrp t0, h_len
    str rbx, [t0, :lo12:h_len]
    adrp t1, h_mode
    ldr t0, [t1, :lo12:h_mode]
    cmp t0, #1
    b.ne 61f
    bl rq_queued                    // mov r14d, 1: side door, the request waits for its turn;
                                    // since when, and where its body is (zserve.s)
    b 9f
61: strb wzr, [r12, r13]            // the body ends where Content-Length says
    mov rsi, r12                    // the body must be one valid JSON object: what follows
    bl js_valid                     // reads it without checking again
    cmp eax, #1
    b.ne 7f
    mov rsi, r12
    bl js_ws
    mov rdi, rsi
    bl sv_chat                      // chat_complete, unless the client left in the queue (zserve.s)
    b 9f
7:  LA rsi, j_400
    bl rb_cstr
    LA rdi, st_400
    bl http_reply
9:  mov rax, r14
    POP r14
    POP r13
    POP r12
    POP rbx
    POP x30
    ret

# Receive and send timeouts of the connection rdi: rsi seconds.  Clobbers rax, rcx, rdx,
# rsi, r8, r10, r11.
sock_timeouts:
    sub sp, sp, #16
    str rsi, [sp]
    str xzr, [sp, #8]
    mov esi, #1
    mov edx, #20                    // SO_RCVTIMEO
    mov r10, sp
    mov r8d, #16
    SYSCALL SYS_setsockopt
    mov esi, #1
    mov edx, #21                    // SO_SNDTIMEO
    mov r10, sp
    mov r8d, #16
    SYSCALL SYS_setsockopt
    add sp, sp, #16
    ret

# While a request runs: is another connection waiting at the listening socket?  Then its
# request is read now (it has a second to arrive).  A GET and a request that is refused
# are answered at once; a chat request goes to the queue.  With a full queue connections
# stay with the system.  Keeps the running request's connection, buffer and state.
# Clobbers all caller-saved registers.
side_door:
    PUSH x30
    adrp t1, pq_n
    ldr t0, [t1, :lo12:pq_n]
    cmp t0, #PQ_N
    b.hs 9f
    sub sp, sp, #16
    adrp t0, lfd
    ldr rax, [t0, :lo12:lfd]
    str eax, [sp]
    mov t0w, #1                     // POLLIN
    str t0w, [sp, #4]
    mov rdi, sp
    mov esi, #1
    mov edx, #0
    SYS_POLL
    ldr ecx, [sp, #4]
    add sp, sp, #16
    cmp rax, #1
    b.ne 9f
                                    // revents: POLLIN
    tbz ecx, #16, 9f
    adrp t0, lfd
    ldr rdi, [t0, :lo12:lfd]
    mov esi, #0
    mov edx, #0
    SYSCALL SYS_accept
    tbnz rax, #63, 9f
    PUSH rbx
    PUSH r12
    PUSH r13
    PUSH r14
    mov rbx, rax
    mov rdi, rbx
    mov esi, #1
    bl sock_timeouts
    adrp t0, cfd                    // the running request's
    ldr r12, [t0, :lo12:cfd]
    adrp t0, req
    ldr r13, [t0, :lo12:req]
    adrp t0, client_gone
    ldr r14, [t0, :lo12:client_gone]
    adrp t0, bf_n
    ldr rax, [t0, :lo12:bf_n]
    sub rax, rax, #1
    adrp t0, bf_n
    str rax, [t0, :lo12:bf_n]
    LA rcx, bf
    ldr rax, [rcx, rax, lsl #3]
    adrp t0, req
    str rax, [t0, :lo12:req]
    adrp t0, cfd
    str rbx, [t0, :lo12:cfd]
    adrp t0, client_gone
    str xzr, [t0, :lo12:client_gone]
    adrp t1, h_mode
    ldr t0, [t1, :lo12:h_mode]
    PUSH t0
    adrp t1, h_len
    ldr t0, [t1, :lo12:h_len]
    PUSH t0
    mov t0, #1
    adrp t1, h_mode
    str t0, [t1, :lo12:h_mode]
    bl handle
    adrp t0, h_len
    ldr rdx, [t0, :lo12:h_len]
    POP t0
    adrp t1, h_len
    str t0, [t1, :lo12:h_len]
    POP t0
    adrp t1, h_mode
    str t0, [t1, :lo12:h_mode]
    cmp rax, #1
    b.ne 1f
    adrp t0, pq_n                   // a chat request: to the end of the queue
    ldr rax, [t0, :lo12:pq_n]
    LA rcx, pq_fd
    str rbx, [rcx, rax, lsl #3]
    LA rcx, pq_buf
    adrp t0, req
    ldr rsi, [t0, :lo12:req]
    str rsi, [rcx, rax, lsl #3]
    LA rcx, pq_len
    str rdx, [rcx, rax, lsl #3]
    LA rcx, pq_y
    mov t0, #Y_BUDGET
    str t0, [rcx, rax, lsl #3]
    add rax, rax, #1
    adrp t0, pq_n
    str rax, [t0, :lo12:pq_n]
    b 2f
1:  mov eax, #3                     // answered: close, the buffer is free again
    mov rdi, rbx
    SYSCALL SYS_close
    adrp t0, bf_n
    ldr rax, [t0, :lo12:bf_n]
    LA rcx, bf
    adrp t0, req
    ldr rsi, [t0, :lo12:req]
    str rsi, [rcx, rax, lsl #3]
    add rax, rax, #1
    adrp t0, bf_n
    str rax, [t0, :lo12:bf_n]
2:  adrp t0, cfd
    str r12, [t0, :lo12:cfd]
    adrp t0, req
    str r13, [t0, :lo12:req]
    adrp t0, client_gone
    str r14, [t0, :lo12:client_gone]
    POP r14
    POP r13
    POP r12
    POP rbx
9:  POP x30
    ret

# Only fiber zero may yield, Y_BUDGET times and then as y_left says. Move the first small
# queued request to the front. Keep the rest in order, with one free slot
# for the paused request. No fiber switch between selection and reinsertion.
# -> rax = 0: go on, else this one gives way (yielded = 1) or its client left.
# Clobbers all caller-saved registers.
feed_check:
    PUSH x30
    bl ka_check                     // client_check, and a stream hears of the request (zserve.s)
    cbnz rax, 9f
    adrp t1, cur_y
    ldr t0, [t1, :lo12:cur_y]
    cbz t0, 8f
    adrp t1, h_len
    ldr t0, [t1, :lo12:h_len]
    cmp t0, #65536
    b.lo 8f
    bl pq_wait                      // rcx = pq_n, 0 while another fiber is free (zzhook.s)
    cbz rcx, 8f
    cmp rcx, #PQ_N
    b.hs 8f
    bl now_ms
    adrp t1, t_run
    ldr t0, [t1, :lo12:t_run]
    sub rax, rax, t0
    mov edx, #QUANTUM
    adrp t1, cur_y
    ldr t0, [t1, :lo12:cur_y]
    cmp t0, #Y_BUDGET
    b.eq .Lq_time
    bl y_slice                      // -> edx: longer slices on resumption to bound overhead (zserve.s)
.Lq_time:
    cmp rax, rdx
    b.lo 8f
    mov ecx, #0
    LA rdi, pq_len
1:  ldr t0, [rdi, rcx, lsl #3]
    cmp t0, #32768
    b.ls 2f
    add rcx, rcx, #1
    adrp t1, pq_n
    ldr t0, [t1, :lo12:pq_n]
    cmp rcx, t0
    b.lo 1b
    b 8f
2:  cbz rcx, 3f
    LA rdi, pq_fd
    ldr rax, [rdi, rcx, lsl #3]
    add t0, rdi, rcx, lsl #3
    ldr rdx, [t0, #-8]
    add t0, rdi, rcx, lsl #3
    str rax, [t0, #-8]
    str rdx, [rdi, rcx, lsl #3]
    LA rdi, pq_buf
    ldr rax, [rdi, rcx, lsl #3]
    add t0, rdi, rcx, lsl #3
    ldr rdx, [t0, #-8]
    add t0, rdi, rcx, lsl #3
    str rax, [t0, #-8]
    str rdx, [rdi, rcx, lsl #3]
    LA rdi, pq_len
    ldr rax, [rdi, rcx, lsl #3]
    add t0, rdi, rcx, lsl #3
    ldr rdx, [t0, #-8]
    add t0, rdi, rcx, lsl #3
    str rax, [t0, #-8]
    str rdx, [rdi, rcx, lsl #3]
    LA rdi, pq_y
    ldr rax, [rdi, rcx, lsl #3]
    add t0, rdi, rcx, lsl #3
    ldr rdx, [t0, #-8]
    add t0, rdi, rcx, lsl #3
    str rax, [t0, #-8]
    str rdx, [rdi, rcx, lsl #3]
    sub rcx, rcx, #1
    b 2b
3:  mov t0, #1
    adrp t1, yielded
    str t0, [t1, :lo12:yielded]
    mov eax, #1
    POP x30
    ret
8:  mov eax, #0
9:  POP x30
    ret

# As mem_find, with ASCII letters compared without case (the needle is lower case) -> rax.
# Clobbers rcx, rsi, r8.
find_nocase:
1:  cmp rsi, rdx
    b.hs 4f
    mov ecx, #0
2:  ldrb t0w, [rdi, rcx]
    bfi r8, t0, #0, #8
    uxtb t0w, r8d
    cbz t0w, 3f
    add rax, rsi, rcx
    cmp rax, rdx
    b.hs 5f
    ldrb eax, [rsi, rcx]
    cmp eax, #'A'
    b.lo 21f
    cmp eax, #'Z'
    b.hi 21f
    orr eax, eax, #0x20
21: uxtb t0w, r8d
    uxtb t1w, eax
    cmp t0w, t1w
    b.ne 5f
    add rcx, rcx, #1
    b 2b
3:  mov rax, rsi
    ret
5:  add rsi, rsi, #1
    b 1b
4:  mov eax, #0
    ret
