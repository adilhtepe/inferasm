# AArch64.  Written by tools/a64/port.py from src/zzdoor.s: a change belongs there, or
# in tools/a64/hand/ (docs/arm64.md).  The registers have the names of a64/defs.inc.
#
# The door of both servers (http.s, zzdense.s): a connection waits here until its request is whole
# (D190).
#
# A server with one thread that reads a request as it comes waits for whoever sends it.  A connection
# that sent nothing, as browsers open them in advance, held an idle server for 30 seconds, one
# that sent a byte now and then for ever, and while answers were generated each such connection
# stopped all of them for a second.
#
# So up to DR_N connections have a place here, each with a buffer.  What has arrived is read without
# waiting, whenever the server looks for the next request, and only a request that is there as a whole
# goes on to handle, which finds it with its first read (door_read).  Whole is also what handle refuses by its
# header alone, a body that is too large or a POST without its length, and a header that fills the
# buffer.
#
# A connection is closed when 30 seconds pass without a byte, when the client ends it before its request
# is whole, and, where all places are taken and another one comes, when it has been here the longest
# and for a second at least.
#
# A refused request may still be on its way: too large, a POST without a length, a header without an end.
# A socket closed with bytes unread resets the connection, and the client loses the answer that says why
# (D191).  So door_close ends only the sending side of such a one and keeps it in a second table, where
# what comes is read and dropped until the client ends it, for 30 seconds at most and 5 without a byte.
.include "defs.inc"

.equ DR_N, 16
.equ DR_MAX, 16 << 20               // REQ_MAX of http.s, EM_REQ of zzdense.s
.equ DR_SILENT, 30000               // ms without a byte
.equ DR_LEAST, 1000                 // ms that a place is kept although others wait for one
.equ DR_BIG, 1 << 20                // a buffer that held more gives its memory back

.equ DR_FD, 0
.equ DR_BUF, 8
.equ DR_LEN, 16                     // bytes that are there
.equ DR_NEED, 24                    // and that make the request whole; 0: the end of its header is not there
.equ DR_IN, 32                      // now_ms when it came
.equ DR_LAST, 40                    // and when a byte did
.equ DR_MORE, 48                    // 1: more may come than handle is given
.equ DR_SIZE, 56

.equ DL_N, 16                       // refused connections that are read to their end
.equ DL_SILENT, 5000                // ms without a byte
.equ DL_MOST, 30000                 // ms in all
.equ DL_PART, 1 << 16               // bytes of one read,
.equ DL_READS, 16                   // and so many reads in one look; one of each connection at the least
.equ DL_FD, 0
.equ DL_IN, 8
.equ DL_LAST, 16
.equ DL_SIZE, 24

.section zvars,"aw",@nobits
.balign 8
dr_tab:
    .skip DR_N*DR_SIZE              // the connections, the oldest first; behind them the free buffers
dr_n:
    .skip 8
dr_lfd:
    .skip 8                         // the listening socket
dr_cur:
    .skip 8                         // the place whose request door_read hands over, and 1; 0: none
dr_late:
    .skip 8                         // the connection handed over last with DR_MORE, and 1; 0: none
dl_tab:
    .skip DL_N*DL_SIZE              // the refused ones, the oldest first
dl_n:
    .skip 8
    .skip 4096-(.-dr_tab)           // whole pages, as the other z files
dl_buf:
    .skip DL_PART                   // what nobody reads

.section zcode,"ax",@progbits
.globl door_open, door_serve, door_next, door_look, door_ready, door_idle, door_read, door_close

# In serve (http.s), in the place of the load of the line about the port, which it returns: rsi.
# Clobbers the caller-saved registers.
door_serve:
    PUSH x30
    adrp t0, lfd
    ldr rdi, [t0, :lo12:lfd]
    bl door_open
    LA rsi, s_listen
    POP x30
    ret

# The buffers, and rdi = the listening socket.  Their memory is used as far as requests reach.
# Clobbers the caller-saved registers.
door_open:
    PUSH x30
    PUSH rbx
    adrp t0, dr_lfd
    str rdi, [t0, :lo12:dr_lfd]
    mov ebx, #0
1:  mov edi, #DR_MAX
    bl alloc
    mov t0, #DR_SIZE
    mul rcx, rbx, t0
    LA rdx, dr_tab
    add t0, rdx, rcx
    str rax, [t0, #DR_BUF]
    add rbx, rbx, #1
    cmp rbx, #DR_N
    b.lo 1b
    POP rbx
    POP x30
    ret

# The next connection whose request is whole -> rax, or an error of accept or of a signal (< 0).  Waits.
# Clobbers the caller-saved registers.
door_next:
1:  PUSH x30
.Ldoor_next_in:
    mov edi, #-1
    bl door_round
    cmn rax, #11
    b.eq .Ldoor_next_in
    POP x30
    ret

# The same without waiting -> rax; -11: there is none.  Clobbers the caller-saved registers.
door_look:
    mov edi, #0
    b door_round

# In the place of conn_waits (http.s): is there one, or an error?  -> rax != 0.
# Clobbers rcx, rdx, rsi, rdi, r11.
door_ready:
    PUSH x30
    PUSH r8
    PUSH r9
    PUSH r10
    mov edi, #0
    bl door_round
    add rax, rax, #11
    POP r10
    POP r9
    POP r8
    POP x30
    ret

# In serve, with -K: -> rax = 0: for keep_secs no request came, whatever bytes did.  Clobbers the
# caller-saved registers.
door_idle:
    PUSH x30
    PUSH rbx
    bl now_ms
    adrp t1, keep_secs
    ldr t0, [t1, :lo12:keep_secs]
    mov t2, #1000
    mul rbx, t0, t2
    add rbx, rbx, rax               // until then
1:  bl now_ms
    mov rdi, rbx
    subs rdi, rdi, rax
    b.le 2f
    bl door_round
    cmn rax, #11
    b.eq 1b
    mov eax, #1
    POP rbx
    POP x30
    ret
2:  mov eax, #0
    POP rbx
    POP x30
    ret

# In handle and em_handle, in the place of a read of rdx bytes at most from the connection rdi to rsi
# -> rax.  Clobbers the caller-saved registers.
door_read:
    PUSH x30
    adrp t1, dr_cur
    ldr t0, [t1, :lo12:dr_cur]
    cbnz t0, 1f
    mov eax, #0                     // (all of a request came with the first; for what may come behind it)
    SYSCALL SYS_read
    POP x30
    ret
1:  PUSH rbx
    PUSH rbp
    adrp t0, dr_cur
    ldr rbx, [t0, :lo12:dr_cur]
    sub rbx, rbx, #1
    bl dr_ent
    ldr rcx, [rbp, #DR_LEN]
    cmp rcx, rdx
    csel rcx, rdx, rcx, hi
    PUSH rcx
    mov rdi, rsi
    ldr rsi, [rbp, #DR_BUF]
    REP_MOVSB
    mov eax, #0
    ldr t0, [rbp, #DR_MORE]
    cbz t0, 2f
    ldr rax, [rbp]
    add rax, rax, #1
2:  adrp t0, dr_late                // for door_close: handle refuses it at once; no other is left from before
    str rax, [t0, :lo12:dr_late]
    bl dr_free
    POP rax
    POP rbp
    POP rbx
    POP x30
    ret

# In the place of a close in serve and the server of embeddings: the connection rdi is answered.
# Clobbers the caller-saved registers.
door_close:
    PUSH x30
    PUSH rbx
    mov rbx, rdi
    add rax, rdi, #1
    adrp t1, dr_late
    ldr t0, [t1, :lo12:dr_late]
    cmp rax, t0
    b.ne 2f
    adrp t0, dr_late
    str xzr, [t0, :lo12:dr_late]
    adrp t1, dl_n
    ldr t0, [t1, :lo12:dl_n]
    cmp t0, #DL_N
    b.lo 1f
    mov edi, #0                     // no place: the oldest goes
    bl dl_drop
1:  mov eax, #48                    // shutdown, SHUT_WR: the client sees the end of the answer
    mov rdi, rbx
    mov esi, #1
    SYSCALL SYS_shutdown
    tbnz rax, #63, 2f
    bl now_ms
    adrp t1, dl_n
    ldr t0, [t1, :lo12:dl_n]
    mov t2, #DL_SIZE
    mul rdx, t0, t2
    LA rcx, dl_tab
    add rdx, rdx, rcx
    str rbx, [rdx]
    str rax, [rdx, #DL_IN]
    str rax, [rdx, #DL_LAST]
    adrp t1, dl_n
    ldr t0, [t1, :lo12:dl_n]
    add t0, t0, #1
    adrp t2, dl_n
    str t0, [t2, :lo12:dl_n]
    POP rbx
    POP x30
    ret
2:  mov eax, #3                     // close
    mov rdi, rbx
    SYSCALL SYS_close
    POP rbx
    POP x30
    ret

# One look at all connections, which waits edi ms at the most (-1: as long as it takes) for
# something to come -> rax = a connection whose request is whole (dr_cur: for door_read), -11: none
# yet, else the error of poll or accept.
# Clobbers the caller-saved registers.
door_round:
    PUSH x30
    PUSH rbx
    PUSH rbp
    PUSH r12
    PUSH r13
    PUSH r14
    sub sp, sp, #272
    sxtw r12, edi
    bl dr_whole
    cmn rax, #11
    b.ne 9f
    mov ebx, #0
    adrp t0, dr_n
    ldr rax, [t0, :lo12:dr_n]
    adrp t1, dl_n
    ldr t0, [t1, :lo12:dl_n]
    orr rax, rax, t0
    cmp rax, #0
    b.eq 4f
    bl now_ms
    mov r13, rax
1:  adrp t1, dr_n
    ldr t0, [t1, :lo12:dr_n]
    cmp rbx, t0
    b.hs 3f
    bl dr_ent
    ldr rcx, [rbp, #DR_LAST]
    sub rcx, rcx, r13
    mov t0, #DR_SILENT              // what is left of its time; none: what has come is read first,
    adds rcx, rcx, t0
    b.pl 2f                         // for nobody looks here while the queue is full
    mov ecx, #0
2:  bl dr_least
    ldr eax, [rbp]
    add t0, sp, rbx, lsl #3
    str eax, [t0]
    mov t0w, #1                     // POLLIN
    add t1, sp, rbx, lsl #3
    str t0w, [t1, #4]
    add rbx, rbx, #1
    b 1b
3:  cmp rbx, #DR_N                  // no place: another connection is looked at when the oldest may go
    b.lo 4f
    adrp t0, dr_tab+DR_IN
    ldr rcx, [t0, :lo12:dr_tab+DR_IN]
    sub rcx, rcx, r13
    adds rcx, rcx, #DR_LEAST
    b.le 4f
    bl dr_least
    mov eax, #-1                    // (poll passes over it)
    b 5f
4:  adrp t0, dr_lfd
    ldr rax, [t0, :lo12:dr_lfd]
5:  add t0, sp, rbx, lsl #3
    str eax, [t0]
    mov t0w, #1
    add t1, sp, rbx, lsl #3
    str t0w, [t1, #4]
    add rdi, sp, rbx, lsl #3        // behind it the refused ones
    add rdi, rdi, #8
    LA rdx, dl_tab
    mov esi, #0
51: adrp t1, dl_n
    ldr t0, [t1, :lo12:dl_n]
    cmp rsi, t0
    b.hs 52f
    ldr eax, [rdx]
    add t0, rdi, rsi, lsl #3
    str eax, [t0]
    mov t0w, #1
    add t1, rdi, rsi, lsl #3
    str t0w, [t1, #4]
    mov rax, r13
    bl dl_left
    bl dr_least
    add rdx, rdx, #DL_SIZE
    add rsi, rsi, #1
    b 51b
52: add rsi, rbx, rsi
    add rsi, rsi, #1
    mov rdi, sp
    mov edx, r12d
    SYS_POLL
    tbnz rax, #63, 9f
    add t0, sp, rbx, lsl #3         // of the listening socket
    ldrh r14d, [t0, #6]
    bl now_ms
    mov r13, rax
    bl dl_read
61: subs rbx, rbx, #1               // from the last on: one that goes moves only those behind it
    b.mi 7f
    add t1, sp, rbx, lsl #3
    ldrh t0w, [t1, #6]
    cbz t0w, 61b
    bl dr_fill
    b 61b
7:  mov ebx, #0                     // those that still have sent nothing for so long
72: adrp t1, dr_n
    ldr t0, [t1, :lo12:dr_n]
    cmp rbx, t0
    b.hs 74f
    bl dr_ent
    mov rax, r13
    ldr t0, [rbp, #DR_LAST]
    sub rax, rax, t0
    mov t0, #DR_SILENT
    cmp rax, t0
    b.ge 73f
    add rbx, rbx, #1
    b 72b
73: bl dr_drop
    b 72b
74: bl dr_whole
    cmn rax, #11
    b.ne 9f
    cbz r14d, 9f
    adrp t0, dr_lfd
    ldr rdi, [t0, :lo12:dr_lfd]
    mov esi, #0
    mov edx, #0
    SYSCALL SYS_accept
    tbnz rax, #63, 9f
    mov r14, rax
    adrp t1, dr_n
    ldr t0, [t1, :lo12:dr_n]
    cmp t0, #DR_N
    b.lo 71f
    mov ebx, #0
    bl dr_drop
71: adrp t0, dr_n
    ldr rbx, [t0, :lo12:dr_n]
    bl dr_ent
    str r14, [rbp]
    str xzr, [rbp, #DR_LEN]
    str xzr, [rbp, #DR_NEED]
    str xzr, [rbp, #DR_MORE]
    str r13, [rbp, #DR_IN]
    str r13, [rbp, #DR_LAST]
    adrp t1, dr_n
    ldr t0, [t1, :lo12:dr_n]
    add t0, t0, #1
    adrp t2, dr_n
    str t0, [t2, :lo12:dr_n]
    bl dr_fill                      // most send all they have at once
    bl dr_whole
9:  add sp, sp, #272
    POP r14
    POP r13
    POP r12
    POP rbp
    POP rbx
    POP x30
    ret

# The less of r12 and rcx, both ms -> r12; r12 < 0 is without an end.  Clobbers nothing else.
dr_least:
    tbnz r12, #63, 1f
    cmp rcx, r12
    b.ge 2f
1:  mov r12, rcx
2:  ret

# What is left at the time rax, in ms, of the refused connection whose entry is at rdx -> rcx, 0 or more.
# Clobbers nothing else.
dl_left:
    PUSH r8
    ldr rcx, [rdx, #DL_LAST]
    add rcx, rcx, #4096
    add rcx, rcx, #904
    ldr r8, [rdx, #DL_IN]
    add r8, r8, #28672
    add r8, r8, #1328
    cmp rcx, r8
    csel rcx, r8, rcx, gt
    mov r8d, #0
    subs rcx, rcx, rax
    csel rcx, r8, rcx, mi
    POP r8
    ret

# What has come from the refused connections is dropped, and those go that have ended or had their time;
# r13 = now.  Clobbers the caller-saved registers.
dl_read:
    PUSH x30
    PUSH rbx
    PUSH r12
    PUSH r14
    adrp t0, dl_n
    ldr rbx, [t0, :lo12:dl_n]
    mov r14d, #DL_READS
1:  subs rbx, rbx, #1               // from the last on, as in door_round
    b.mi 9f
    mov t0, #DL_SIZE
    mul r12, rbx, t0
    LA rax, dl_tab
    add r12, r12, rax
2:  mov eax, #45                    // recvfrom
    ldr rdi, [r12]
    LA rsi, dl_buf
    mov edx, #DL_PART
    mov r10d, #0x40                 // MSG_DONTWAIT
    mov r8d, #0
    mov r9d, #0
    SYSCALL SYS_recvfrom
    cmp rax, #0
    b.gt 3f
    cmn rax, #11                    // EAGAIN
    b.ne 4f
    b 31f
3:  str r13, [r12, #DL_LAST]
    subs r14d, r14d, #1
    b.gt 2b
31: mov rdx, r12
    mov rax, r13
    bl dl_left
    cbnz rcx, 1b
4:  mov rdi, rbx
    bl dl_drop
    b 1b
9:  POP r14
    POP r12
    POP rbx
    POP x30
    ret

# The refused connection at the place rdi is closed, those behind it move up.  Clobbers the
# caller-saved registers.
dl_drop:
    PUSH rbx
    mov rbx, rdi
    mov t0, #DL_SIZE
    mul rdx, rdi, t0
    LA rax, dl_tab
    ldr rdi, [rax, rdx]
    SYSCALL SYS_close
    adrp t1, dl_n
    ldr t0, [t1, :lo12:dl_n]
    sub t0, t0, #1
    adrp t2, dl_n
    str t0, [t2, :lo12:dl_n]
    adrp t0, dl_n
    ldr rcx, [t0, :lo12:dl_n]
    sub rcx, rcx, rbx
    mov t0, #DL_SIZE
    mul rcx, rcx, t0
    mov t0, #DL_SIZE
    mul rdi, rbx, t0
    LA rax, dl_tab
    add rdi, rdi, rax
    add rsi, rdi, #DL_SIZE
    REP_MOVSB
    POP rbx
    ret

# The place rbx -> rbp.  Clobbers nothing else.
dr_ent:
    PUSH rax
    mov t0, #DR_SIZE
    mul rbp, rbx, t0
    LA rax, dr_tab
    add rbp, rbp, rax
    POP rax
    ret

# The oldest connection whose request is whole -> rax, and dr_cur; -11: there is none.  Clobbers rcx, rdx.
dr_whole:
    LA rdx, dr_tab
    mov ecx, #0
1:  adrp t1, dr_n
    ldr t0, [t1, :lo12:dr_n]
    cmp rcx, t0
    b.hs 3f
    add rcx, rcx, #1
    ldr rax, [rdx, #DR_NEED]
    cbz rax, 2f
    ldr t0, [rdx, #DR_LEN]
    cmp t0, rax
    b.lo 2f
    adrp t0, dr_cur
    str rcx, [t0, :lo12:dr_cur]
    ldr rax, [rdx]
    ret
2:  add rdx, rdx, #DR_SIZE
    b 1b
3:  mov rax, #-11
    ret

# What has come from the connection at the place rbx, r13 = now.  One that has ended, or fails, goes.
# Clobbers the caller-saved registers and rbp.
dr_fill:
    PUSH x30
    PUSH r14
1:  bl dr_ent
    ldr rdi, [rbp]
    ldr rsi, [rbp, #DR_BUF]
    ldr t0, [rbp, #DR_LEN]
    add rsi, rsi, t0
    mov edx, #(DR_MAX-1)
    ldr t0, [rbp, #DR_LEN]
    sub rdx, rdx, t0
    mov r10d, #0x40                 // MSG_DONTWAIT
    mov r8d, #0
    mov r9d, #0
    SYSCALL SYS_recvfrom
    cmp rax, #0
    b.gt 2f
    cmn rax, #11                    // EAGAIN
    b.eq 9f
    bl dr_drop
    b 9f
2:  ldr r14, [rbp, #DR_LEN]
    ldr t0, [rbp, #DR_LEN]
    add t0, t0, rax
    str t0, [rbp, #DR_LEN]
    str r13, [rbp, #DR_LAST]
    ldr t0, [rbp, #DR_NEED]
    cbnz t0, 7f
    mov ecx, #0                     // the end of the header, from three bytes before the new ones
    subs r14, r14, #3
    csel r14, rcx, r14, mi
    ldr rsi, [rbp, #DR_BUF]
    mov rdx, rsi
    ldr t0, [rbp, #DR_LEN]
    add rdx, rdx, t0
    add rsi, rsi, r14
    LA rdi, h_end
    bl mem_find
    cbnz rax, 3f
    ldr t0, [rbp, #DR_LEN]
    mov t1, #(DR_MAX-1)
    cmp t0, t1
    b.lo 1b
    mov t0, #1                      // none in all of the buffer
    str t0, [rbp, #DR_NEED]
    mov t0, #1
    str t0, [rbp, #DR_MORE]
    b 9f
3:  add r14, rax, #4                // its length, as handle reads it
    ldr rsi, [rbp, #DR_BUF]
    mov rdx, r14
    LA rdi, h_clen
    bl find_nocase
    mov ecx, #0
    mov r8d, #0                     // 1: there is a number
    cbz rax, 6f
    add rsi, rax, #16
4:  ldrb t0w, [rsi]
    cmp t0w, #' '
    b.eq 41f
    ldrb t0w, [rsi]
    cmp t0w, #9
    b.ne 5f
41: add rsi, rsi, #1
    b 4b
5:  ldrb eax, [rsi]
    sub eax, eax, #'0'
    cmp eax, #9
    b.hi 6f
    mov t0, #10
    mul rcx, rcx, t0
    add rcx, rcx, rax
    mov r8d, #1
    add rsi, rsi, #1
    mov t0, #DR_MAX
    cmp rcx, t0
    b.ls 5b
6:  ldr t0, [rbp, #DR_BUF]
    sub r14, r14, t0
    add rcx, rcx, r14
    cbz r8d, 61f
    mov t0, #(DR_MAX-1)
    cmp rcx, t0
    b.ls 63f
    mov rcx, r14                    // too large: handle says so by the header
    b 62f
61: ldr rax, [rbp, #DR_BUF]         // no length: a POST is refused, and its body may come
    ldr t0w, [rax]                  // "POST"
    movz t1w, #0x4f50
    movk t1w, #0x5453, lsl #16
    cmp t0w, t1w
    b.ne 63f
62: mov t0, #1
    str t0, [rbp, #DR_MORE]
63: str rcx, [rbp, #DR_NEED]
7:  ldr rax, [rbp, #DR_NEED]
    ldr t0, [rbp, #DR_LEN]
    cmp t0, rax
    b.lo 1b
9:  POP r14
    POP x30
    ret

# The connection at the place rbx is closed; dr_free: its place is free, those behind it move up.
# Clobbers the caller-saved registers and rbp.
dr_drop:
    PUSH x30
    bl dr_ent
    ldr rdi, [rbp]
    SYSCALL SYS_close
    b .Ldr_free_in
dr_free:
    PUSH x30
.Ldr_free_in:
    bl dr_ent
    ldr rdi, [rbp, #DR_BUF]
    PUSH rdi
    ldr t0, [rbp, #DR_LEN]
    cmp t0, #1048576
    b.ls 1f
    mov esi, #DR_MAX
    mov edx, #4
    SYS_MADVISE
1:  adrp t0, dr_cur
    str xzr, [t0, :lo12:dr_cur]
    adrp t1, dr_n
    ldr t0, [t1, :lo12:dr_n]
    sub t0, t0, #1
    adrp t2, dr_n
    str t0, [t2, :lo12:dr_n]
    adrp t0, dr_n
    ldr rcx, [t0, :lo12:dr_n]
    sub rcx, rcx, rbx
    mov t0, #DR_SIZE
    mul rcx, rcx, t0
    mov rdi, rbp
    add rsi, rbp, #DR_SIZE
    REP_MOVSB
    POP rax                         // (rdi = the place that is free now)
    str rax, [rdi, #DR_BUF]
    POP x30
    ret
