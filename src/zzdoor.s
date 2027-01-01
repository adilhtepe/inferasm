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
.include "defs.inc"

.equ DR_N, 16
.equ DR_MAX, 16 << 20               # REQ_MAX of http.s, EM_REQ of zzdense.s
.equ DR_SILENT, 30000               # ms without a byte
.equ DR_LEAST, 1000                 # ms that a place is kept although others wait for one
.equ DR_BIG, 1 << 20                # a buffer that held more gives its memory back

.equ DR_FD, 0
.equ DR_BUF, 8
.equ DR_LEN, 16                     # bytes that are there
.equ DR_NEED, 24                    # and that make the request whole; 0: the end of its header is not there
.equ DR_IN, 32                      # now_ms when it came
.equ DR_LAST, 40                    # and when a byte did
.equ DR_SIZE, 48

.section zvars,"aw",@nobits
.balign 8
dr_tab:     .skip DR_N*DR_SIZE      # the connections, the oldest first; behind them the free buffers
dr_n:       .skip 8
dr_lfd:     .skip 8                 # the listening socket
dr_cur:     .skip 8                 # the place whose request door_read hands over, and 1; 0: none
            .skip 4096-(.-dr_tab)   # whole pages, as the other z files

.section zcode,"ax",@progbits
.balign 16
.globl door_open, door_serve, door_next, door_look, door_ready, door_idle, door_read

# In serve (http.s), in the place of the load of the line about the port, which it returns: rsi.
# Clobbers the caller-saved registers.
door_serve:
    mov rdi, [rip+lfd]
    call door_open
    lea rsi, [rip+s_listen]
    ret

# The buffers, and rdi = the listening socket.  Their memory is used as far as requests reach.
# Clobbers the caller-saved registers.
door_open:
    push rbx
    mov [rip+dr_lfd], rdi
    xor ebx, ebx
1:  mov edi, DR_MAX
    call alloc
    imul rcx, rbx, DR_SIZE
    lea rdx, [rip+dr_tab]
    mov [rdx+rcx+DR_BUF], rax
    inc rbx
    cmp rbx, DR_N
    jb 1b
    pop rbx
    ret

# The next connection whose request is whole -> rax, or an error of accept or of a signal (< 0).  Waits.
# Clobbers the caller-saved registers.
door_next:
1:  mov edi, -1
    call door_round
    cmp rax, -11
    je 1b
    ret

# The same without waiting -> rax; -11: there is none.  Clobbers the caller-saved registers.
door_look:
    xor edi, edi
    jmp door_round

# In the place of conn_waits (http.s): is there one, or an error?  -> rax != 0.
# Clobbers rcx, rdx, rsi, rdi, r11.
door_ready:
    push r8
    push r9
    push r10
    xor edi, edi
    call door_round
    add rax, 11
    pop r10
    pop r9
    pop r8
    ret

# In serve, with -K: -> rax = 0: for keep_secs no request came, whatever bytes did.  Clobbers the
# caller-saved registers.
door_idle:
    push rbx
    call now_ms
    imul rbx, [rip+keep_secs], 1000
    add rbx, rax                    # until then
1:  call now_ms
    mov rdi, rbx
    sub rdi, rax
    jle 2f
    call door_round
    cmp rax, -11
    je 1b
    mov eax, 1
    pop rbx
    ret
2:  xor eax, eax
    pop rbx
    ret

# In handle and em_handle, in the place of a read of rdx bytes at most from the connection rdi to rsi
# -> rax.  Clobbers the caller-saved registers.
door_read:
    cmp qword ptr [rip+dr_cur], 0
    jne 1f
    xor eax, eax                    # (all of a request came with the first; for what may come behind it)
    syscall
    ret
1:  push rbx
    push rbp
    mov rbx, [rip+dr_cur]
    dec rbx
    call dr_ent
    mov rcx, [rbp+DR_LEN]
    cmp rcx, rdx
    cmova rcx, rdx
    push rcx
    mov rdi, rsi
    mov rsi, [rbp+DR_BUF]
    rep movsb
    call dr_free
    pop rax
    pop rbp
    pop rbx
    ret

# One look at all connections, which waits edi ms at the most (-1: as long as it takes) for
# something to come -> rax = a connection whose request is whole (dr_cur: for door_read), -11: none
# yet, else the error of poll or accept.
# Clobbers the caller-saved registers.
door_round:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    sub rsp, (DR_N+1)*8
    movsxd r12, edi
    call dr_whole
    cmp rax, -11
    jne 9f
    xor ebx, ebx
    cmp qword ptr [rip+dr_n], 0
    je 4f
    call now_ms
    mov r13, rax
1:  cmp rbx, [rip+dr_n]
    jae 3f
    call dr_ent
    mov rcx, [rbp+DR_LAST]
    sub rcx, r13
    add rcx, DR_SILENT              # what is left of its time; none: what has come is read first,
    jns 2f                          # for nobody looks here while the queue is full
    xor ecx, ecx
2:  call dr_least
    mov eax, [rbp+DR_FD]
    mov [rsp+rbx*8], eax
    mov dword ptr [rsp+rbx*8+4], 1  # POLLIN
    inc rbx
    jmp 1b
3:  cmp rbx, DR_N                   # no place: another connection is looked at when the oldest may go
    jb 4f
    mov rcx, [rip+dr_tab+DR_IN]
    sub rcx, r13
    add rcx, DR_LEAST
    jle 4f
    call dr_least
    mov eax, -1                     # (poll passes over it)
    jmp 5f
4:  mov rax, [rip+dr_lfd]
5:  mov [rsp+rbx*8], eax
    mov dword ptr [rsp+rbx*8+4], 1
    mov eax, 7                      # poll
    mov rdi, rsp
    lea rsi, [rbx+1]
    mov edx, r12d
    syscall
    test rax, rax
    js 9f
    movzx r14d, word ptr [rsp+rbx*8+6]  # of the listening socket
    call now_ms
    mov r13, rax
61: dec rbx                         # from the last on: one that goes moves only those behind it
    js 7f
    cmp word ptr [rsp+rbx*8+6], 0
    je 61b
    call dr_fill
    jmp 61b
7:  xor ebx, ebx                    # those that still have sent nothing for so long
72: cmp rbx, [rip+dr_n]
    jae 74f
    call dr_ent
    mov rax, r13
    sub rax, [rbp+DR_LAST]
    cmp rax, DR_SILENT
    jge 73f
    inc rbx
    jmp 72b
73: call dr_drop
    jmp 72b
74: call dr_whole
    cmp rax, -11
    jne 9f
    test r14d, r14d
    jz 9f
    mov eax, 43                     # accept
    mov rdi, [rip+dr_lfd]
    xor esi, esi
    xor edx, edx
    syscall
    test rax, rax
    js 9f
    mov r14, rax
    cmp qword ptr [rip+dr_n], DR_N
    jb 71f
    xor ebx, ebx
    call dr_drop
71: mov rbx, [rip+dr_n]
    call dr_ent
    mov [rbp+DR_FD], r14
    mov qword ptr [rbp+DR_LEN], 0
    mov qword ptr [rbp+DR_NEED], 0
    mov [rbp+DR_IN], r13
    mov [rbp+DR_LAST], r13
    inc qword ptr [rip+dr_n]
    call dr_fill                    # most send all they have at once
    call dr_whole
9:  add rsp, (DR_N+1)*8
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

# The less of r12 and rcx, both ms -> r12; r12 < 0 is without an end.  Clobbers nothing else.
dr_least:
    test r12, r12
    js 1f
    cmp rcx, r12
    jge 2f
1:  mov r12, rcx
2:  ret

# The place rbx -> rbp.  Clobbers nothing else.
dr_ent:
    push rax
    imul rbp, rbx, DR_SIZE
    lea rax, [rip+dr_tab]
    add rbp, rax
    pop rax
    ret

# The oldest connection whose request is whole -> rax, and dr_cur; -11: there is none.  Clobbers rcx, rdx.
dr_whole:
    lea rdx, [rip+dr_tab]
    xor ecx, ecx
1:  cmp rcx, [rip+dr_n]
    jae 3f
    inc rcx
    mov rax, [rdx+DR_NEED]
    test rax, rax
    jz 2f
    cmp [rdx+DR_LEN], rax
    jb 2f
    mov [rip+dr_cur], rcx
    mov rax, [rdx+DR_FD]
    ret
2:  add rdx, DR_SIZE
    jmp 1b
3:  mov rax, -11
    ret

# What has come from the connection at the place rbx, r13 = now.  One that has ended, or fails, goes.
# Clobbers the caller-saved registers and rbp.
dr_fill:
    push r14
1:  call dr_ent
    mov eax, 45                     # recvfrom
    mov rdi, [rbp+DR_FD]
    mov rsi, [rbp+DR_BUF]
    add rsi, [rbp+DR_LEN]
    mov edx, DR_MAX-1
    sub rdx, [rbp+DR_LEN]
    mov r10d, 0x40                  # MSG_DONTWAIT
    xor r8d, r8d
    xor r9d, r9d
    syscall
    test rax, rax
    jg 2f
    cmp rax, -11                    # EAGAIN
    je 9f
    call dr_drop
    jmp 9f
2:  mov r14, [rbp+DR_LEN]
    add [rbp+DR_LEN], rax
    mov [rbp+DR_LAST], r13
    cmp qword ptr [rbp+DR_NEED], 0
    jne 7f
    xor ecx, ecx                    # the end of the header, from three bytes before the new ones
    sub r14, 3
    cmovs r14, rcx
    mov rsi, [rbp+DR_BUF]
    mov rdx, rsi
    add rdx, [rbp+DR_LEN]
    add rsi, r14
    lea rdi, [rip+h_end]
    call mem_find
    test rax, rax
    jnz 3f
    cmp qword ptr [rbp+DR_LEN], DR_MAX-1
    jb 1b
    mov qword ptr [rbp+DR_NEED], 1  # none in all of the buffer
    jmp 9f
3:  lea r14, [rax+4]                # its length, as handle reads it
    mov rsi, [rbp+DR_BUF]
    mov rdx, r14
    lea rdi, [rip+h_clen]
    call find_nocase
    xor ecx, ecx
    test rax, rax
    jz 6f
    lea rsi, [rax+16]
4:  cmp byte ptr [rsi], ' '
    je 41f
    cmp byte ptr [rsi], 9
    jne 5f
41: inc rsi
    jmp 4b
5:  movzx eax, byte ptr [rsi]
    sub eax, '0'
    cmp eax, 9
    ja 6f
    imul rcx, rcx, 10
    add rcx, rax
    inc rsi
    cmp rcx, DR_MAX
    jbe 5b
6:  sub r14, [rbp+DR_BUF]
    add rcx, r14
    cmp rcx, DR_MAX-1
    cmova rcx, r14                  # too large: handle says so by the header
    mov [rbp+DR_NEED], rcx
7:  mov rax, [rbp+DR_NEED]
    cmp [rbp+DR_LEN], rax
    jb 1b
9:  pop r14
    ret

# The connection at the place rbx is closed; dr_free: its place is free, those behind it move up.
# Clobbers the caller-saved registers and rbp.
dr_drop:
    call dr_ent
    mov eax, 3                      # close
    mov rdi, [rbp+DR_FD]
    syscall
dr_free:
    call dr_ent
    mov rdi, [rbp+DR_BUF]
    push rdi
    cmp qword ptr [rbp+DR_LEN], DR_BIG
    jbe 1f
    mov eax, 28                     # madvise, MADV_DONTNEED
    mov esi, DR_MAX
    mov edx, 4
    syscall
1:  mov qword ptr [rip+dr_cur], 0
    dec qword ptr [rip+dr_n]
    mov rcx, [rip+dr_n]
    sub rcx, rbx
    imul rcx, rcx, DR_SIZE
    mov rdi, rbp
    lea rsi, [rbp+DR_SIZE]
    rep movsb
    pop rax                         # (rdi = the place that is free now)
    mov [rdi+DR_BUF], rax
    ret
