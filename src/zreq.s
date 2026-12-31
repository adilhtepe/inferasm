# What the server does for each request beside the answer itself, added after chat.s and
# gen.s had their places:
#
#   rq_chance   a request has random numbers and an id of its own
#   rb_id       a text of the protocol with that id in the middle
#   tg_nofit    a tool list that does not fit the table of the grammar is reported
#   rq_types    tools whose schema cannot be kept to are reported
#   tc_full, rq_end     a tool call whose text does not fit ends the answer, and the client
#               is told so
#   zr_save     -L: a request goes to two new files, or a line says why not
#
# The file is linked behind the kernels (docs/agent-engineering.md, Code placement).  The
# other files reach it through instructions of the same length; at every such place below
# stands what the code around it needs kept.  What is remembered of a request is in rq_tab
# (zserve.s), the constants of its entries are in defs.inc.
.include "defs.inc"

.equ ZR_LINE, 512                   # bytes for a line of numbers on stderr
.equ ZS_DIR, 4096                   # bytes for the name of the directory of -L: the system
                                    # takes no longer path
.equ ZS_TRIES, 1000                 # numbers tried for a name that is not taken
.equ ZS_FRAME, 16 + 64 + ZS_DIR + 96    # clock; the message and the path; number and error

.section zvars,"aw",@nobits
.balign 8
zr_state:   .skip 8                 # the state all random numbers of the server come from
zr_ready:   .skip 8                 # 1: it is set

.text
zr_dev:     .asciz "/dev/urandom"
    NAMED zr_m1, "inferasm: the tool list does not fit, the calls of this answer are not held to it: "
zr_m2:      .asciz " whole tools, "
zr_m3:      .asciz " parameters and "
zr_m4:      .asciz " bytes of names were in when it was full, "
zr_m5:      .asciz " tools were left\n"
    NAMED zr_t1, "inferasm: the calls of this answer are held to the types only, not to the schema, for "
zr_t2:      .asciz " of the tools (the first is tool "
zr_t3:      .asciz " of the parameters of the tools (the first is parameter "
zr_t4:      .asciz " of tool "
zr_t5:      .asciz "): "
zr_t6:      .asciz "\n"
    NAMED zr_m6, "inferasm: a tool call was cut after "
zr_m7:      .asciz " bytes, the answer ends there\n"
zr_m8:      .asciz " (error "
zr_m9:      .asciz ")\n"
.balign 16
.globl rq_chance, rq_name, rb_id, tg_nofit, rq_types, tc_full, rq_end, zr_save

# ---- random numbers and ids ----

# -> rax = 64 random bits, never the same twice in one run (splitmix64: a mix, one to one, of
# a sum that takes every value once).  Clobbers rcx.
zr_rand:
    cmp qword ptr [rip+zr_ready], 0
    jne 1f
    call zr_seed
1:  mov rax, 0x9e3779b97f4a7c15
    add rax, [rip+zr_state]
    mov [rip+zr_state], rax
    mov rcx, rax
    shr rcx, 30
    xor rax, rcx
    mov rcx, 0xbf58476d1ce4e5b9
    imul rax, rcx
    mov rcx, rax
    shr rcx, 27
    xor rax, rcx
    mov rcx, 0x94d049bb133111eb
    imul rax, rcx
    mov rcx, rax
    shr rcx, 31
    xor rax, rcx
    ret

# The first state, at the first request of a server: 8 bytes of /dev/urandom, which Linux and
# macOS have (getrandom is Linux's alone), on top of the clock, the processor's counter and
# the process id, which are all there is where it cannot be read.  Clobbers rax, rcx.
zr_seed:
    push rbx
    push rdx
    push rsi
    push rdi
    push r11
    sub rsp, 16
    mov eax, 228                    # clock_gettime
    xor edi, edi                    # CLOCK_REALTIME
    mov rsi, rsp
    syscall
    imul rbx, [rsp], 1000000000
    add rbx, [rsp+8]
    rdtsc
    shl rdx, 32
    or rax, rdx
    mov rcx, 0xd6e8feb86659fd93
    imul rax, rcx
    xor rbx, rax
    mov eax, 39                     # getpid
    syscall
    shl rax, 40
    xor rbx, rax
    mov eax, SYS_open
    lea rdi, [rip+zr_dev]
    mov esi, 0x80000                # O_RDONLY | O_CLOEXEC
    xor edx, edx
    syscall
    test rax, rax
    js 2f
    mov rdi, rax
    xor eax, eax                    # read
    mov rsi, rsp
    mov edx, 8
    syscall
    cmp rax, 8
    jne 1f
    xor rbx, [rsp]
1:  mov eax, 3                      # close
    syscall
2:  mov [rip+zr_state], rbx
    mov qword ptr [rip+zr_ready], 1
    add rsp, 16
    pop r11
    pop rdi
    pop rsi
    pop rdx
    pop rbx
    ret

# rq_start (zserve.s) ends here, so at every start of a request and before its settings are
# read.  Its random numbers begin at a place of their own (a "seed" then sets another): the
# state of the sampler is one per fiber, begins at a constant and would go on from the
# request before.  Its id is made at its first start and stays, so that the chunks of a
# stream that gave way have one.  Clobbers rax, rcx, rdx.
rq_chance:
    call zr_rand
    or rax, 1                       # (the sampler's state must not be 0)
    mov [rip+rng], rax
    call rq_ent
    mov rdx, rax

# The request with the entry rdx has an id from here on: a stream that hears of its request
# in the queue (sv_tell, zserve.s) gets it before the start.  Clobbers rax, rcx.
rq_name:
    bts qword ptr [rdx+RQ_FLAG], RQB_NAMED
    jc 1f
    call zr_rand
    mov [rdx+RQ_ID], rax
1:  ret

# In sse_begin and chat_complete, in the place of rb_cstr: rsi = two zero-terminated strings,
# one behind the other; between them goes the id of the request, 16 hexadecimal digits.
# Clobbers rax, rcx, rdx, rsi, rdi (what rb_u64 clobbers, which follows at every place).
rb_id:
    call rb_cstr                    # (leaves rsi at the zero)
    push rsi
    call rq_ent
    mov rdx, [rax+RQ_ID]
    mov rdi, [rip+rb_p]
    mov ecx, 16
1:  rol rdx, 4
    mov eax, edx
    and eax, 15
    cmp eax, 10
    lea esi, [rax+'0']
    lea eax, [rax+'a'-10]
    cmovb eax, esi
    mov [rdi], al
    inc rdi
    dec ecx
    jnz 1b
    mov [rip+rb_p], rdi
    pop rsi
    inc rsi
    jmp rb_cstr

# ---- lines of numbers on stderr ----

# The string rsi, or rax in decimal, to rdi, which moves on.  Clobbers rax, rcx, rdx, rsi.
zr_str:
1:  mov al, [rsi]
    test al, al
    jz 2f
    mov [rdi], al
    inc rsi
    inc rdi
    jmp 1b
2:  ret
.macro ZR_TEXT name
    lea rsi, [rip+\name]
    call zr_str
.endm

# The bytes from rsi to rdi to stderr.  Clobbers rax, rcx, rdx, rdi, r11.
zr_print:
    mov rdx, rdi
    sub rdx, rsi
    mov edi, 2
    mov eax, SYS_write
    syscall
    ret

# ---- tool lists and tool calls that do not fit ----

# tg_build (chat.s) jumps here from the places where the tool list does not fit the table of
# the grammar; rbx = the tool it is at.  tg_on is 0: the calls of this answer are not held to
# the list, as before.  A line with the numbers, once a request (one that gave way comes here
# again).  Ends as tg_build does, whose frame is on the stack.
tg_nofit:
    call rq_ent
    bts qword ptr [rax+RQ_FLAG], RQB_NOFIT
    jc 9f
    xor r12d, r12d                  # the tools from here on
1:  inc r12
    mov rsi, rbx
    call js_next
    mov rbx, rax
    test rax, rax
    jnz 1b
    sub rsp, ZR_LINE
    mov rdi, rsp
    ZR_TEXT zr_m1
    mov rax, [rip+tg_nt]
    call fmt_u64
    ZR_TEXT zr_m2
    mov rax, [rip+tg_np]
    call fmt_u64
    ZR_TEXT zr_m3
    mov rax, [rip+tg_nn]
    call fmt_u64
    ZR_TEXT zr_m4
    mov rax, r12
    call fmt_u64
    ZR_TEXT zr_m5
    mov rsi, rsp
    call zr_print
    add rsp, ZR_LINE
9:  add rsp, 24
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

# When all tools of a request were looked at (jt_begin in zzcall.s, sa_params in zzzschema.s): those that are held to their
# types only, for their schema cannot be kept to.  A line with their number, and which is the first and why, once a request.
# The names are the client's and do not stand in it.  Clobbers all caller-saved registers.
rq_types:
    cmp qword ptr [rip+sa_down], 0
    je 9f
    call rq_ent
    bts qword ptr [rax+RQ_FLAG], RQB_TYPES
    jc 8f
    sub rsp, ZR_LINE
    mov rdi, rsp
    ZR_TEXT zr_t1
    mov rax, [rip+sa_down]
    call fmt_u64
    cmp qword ptr [rip+sa_datp], 0
    jne 1f
    ZR_TEXT zr_t2
    jmp 2f
1:  ZR_TEXT zr_t3
    mov rax, [rip+sa_datp]
    call fmt_u64
    ZR_TEXT zr_t4
2:  mov rax, [rip+sa_dat]
    call fmt_u64
    ZR_TEXT zr_t5
    mov rsi, [rip+sa_dwhy]
    call zr_str
    ZR_TEXT zr_t6
    mov rsi, rsp
    call zr_print
    add rsp, ZR_LINE
8:  mov qword ptr [rip+sa_down], 0
9:  ret

# take_token (chat.s) jumps here when a token does not fit the buffer for the text of a tool
# call.  The answer ends as behind a stop string: chat_complete closes the call with the
# text it has.  Clobbers all caller-saved registers, as take_token.
tc_full:
    mov qword ptr [rip+stop_hit], 1
    call rq_ent
    bts qword ptr [rax+RQ_FLAG], RQB_CUT
    sub rsp, ZR_LINE
    mov rdi, rsp
    ZR_TEXT zr_m6
    mov rax, [rip+cap_p]
    sub rax, [rip+cap]
    call fmt_u64
    ZR_TEXT zr_m7
    mov rsi, rsp
    call zr_print
    add rsp, ZR_LINE
    ret

# In chat_complete behind gen_done, where finish has its value: an answer that ended with a
# call that was cut has the finish_reason "length", not "tool_calls".  Clobbers rax, rcx.
rq_end:
    call rq_ent
    bt qword ptr [rax+RQ_FLAG], RQB_CUT
    jnc 1f
    lea rax, [rip+fr_length]
    mov [rip+finish], rax
1:  ret

# ---- -L ----

# The request document and the token ids of its prompt go to two new files of the directory
# req_dir, named by the wall clock in ms: <ms>.json as it came, and <ms>.ids, a u32
# (little-endian) for each token.  Where one of the two names is taken, both files get the
# next number that is free.  Nothing is overwritten, and there is no half of a pair: when
# one cannot be made or written to its end both are removed and a line on stderr names the
# file and the system's error number.  The answer goes on in every case.  Nothing happens
# without -L.  Keeps rbx, rbp, r12-r15; clobbers the other registers.
zr_save:
    cmp qword ptr [rip+req_dir], 0
    je 99f
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, ZS_FRAME
    mov eax, 228                    # clock_gettime
    xor edi, edi                    # CLOCK_REALTIME
    mov rsi, rsp
    syscall
    imul r15, [rsp], 1000
    mov rax, [rsp+8]
    xor edx, edx
    mov ecx, 1000000
    div rcx
    add r15, rax                    # r15 = the number
    lea rdi, [rsp+16]               # the message, and the path as its end
    lea rsi, [rip+e_reqsave]
    mov ecx, offset e_reqsave_n
    rep movsb
    mov rbp, rdi                    # rbp = the path
    lea rcx, [rdi+ZS_DIR]
    mov rsi, [rip+req_dir]
1:  mov al, [rsi]
    test al, al
    jz 2f
    cmp rdi, rcx
    jae 8f
    mov [rdi], al
    inc rsi
    inc rdi
    jmp 1b
2:  mov byte ptr [rdi], '/'
    inc rdi
    mov r12, rdi                    # r12 = where the number goes
    mov r14d, ZS_TRIES
3:  mov rdi, r12
    mov rax, r15
    call fmt_u64
    mov r13, rdi                    # r13 = where the name goes on
    call zs_json
    call zs_new
    test rax, rax
    js 5f
    mov rbx, rax                    # rbx = the first file
    call zs_ids
    call zs_new
    test rax, rax
    js 4f
    push rax
    mov rsi, [rip+body]
    call cstr_len
    mov rdi, rbx
    call zs_fill
    pop rdi
    mov rbx, rax                    # rbx = 0, or the error
    mov rsi, [rip+ids]
    mov rdx, [rip+n_ids]
    shl rdx, 2
    call zs_fill
    test rbx, rbx                   # (the name on the line is that of the file that failed)
    js 6f
    mov rbx, rax
    test rax, rax
    jns 9f
    call zs_json
    call zs_unlink
    call zs_ids
    call zs_unlink
    jmp 7f
6:  call zs_ids
    call zs_unlink
    call zs_json
    call zs_unlink
    jmp 7f
4:  xchg rbx, rax                   # the second cannot be made: the first goes
    mov rdi, rax
    mov eax, 3                      # close
    syscall
    call zs_json
    call zs_unlink
    call zs_ids
    mov rax, rbx
5:  mov rbx, rax
    cmp rax, -17                    # EEXIST
    jne 7f
    inc r15
    dec r14d
    jnz 3b
7:  mov rdi, r13                    # the line: rbx = the error
71: cmp byte ptr [rdi], 0
    je 72f
    inc rdi
    jmp 71b
8:  mov rbx, -36                    # ENAMETOOLONG
72: ZR_TEXT zr_m8
    mov rax, rbx
    neg rax
    call fmt_u64
    ZR_TEXT zr_m9
    lea rsi, [rsp+16]
    call zr_print
9:  add rsp, ZS_FRAME
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
99: ret

# The end of the path at rbp, from r13 on.
zs_json:
    mov dword ptr [r13], 0x6f736a2e # ".json"
    mov word ptr [r13+4], 0x006e
    ret
zs_ids:
    mov dword ptr [r13], 0x7364692e # ".ids"
    mov byte ptr [r13+4], 0
    ret

# The file rbp, which must not exist, for writing, mode 0600 -> rax = its number or an error.
# Clobbers rcx, rdx, rsi, rdi, r11.
zs_new:
    mov eax, SYS_open
    mov rdi, rbp
    mov esi, 0x800c1                # O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC
    mov edx, 0x180
    syscall
    ret

zs_unlink:
    mov eax, 87                     # unlink
    mov rdi, rbp
    syscall
    ret

# Write rdx bytes at rsi to the file edi and close it -> rax = 0, or the first error.
# Clobbers rcx, rdx, rsi, rdi, r8, r11.
zs_fill:
    xor r8d, r8d
1:  test rdx, rdx
    jz 3f
    mov eax, SYS_write
    syscall
    cmp rax, -4                     # EINTR: again
    je 1b
    test rax, rax
    jz 2f
    js 21f
    add rsi, rax
    sub rdx, rax
    jmp 1b
2:  mov eax, -5                     # nothing written, and no error: EIO
    cdqe
21: mov r8, rax
3:  mov eax, 3                      # close: some file systems tell of a full disk here
    syscall
    cmp rax, -4
    je 4f
    test rax, rax
    jns 4f
    test r8, r8
    cmovz r8, rax
4:  mov rax, r8
    ret
