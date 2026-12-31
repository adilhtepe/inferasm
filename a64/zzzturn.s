# AArch64.  Written by tools/a64/port.py from src/zzzturn.s: a change belongs there, or
# in tools/a64/hand/ (docs/arm64.md).  The registers have the names of a64/defs.inc.
#
# inferasm - whose turn it is among the requests that run (D165).
#
# fiber.s has the mechanism: a fiber for each request, their statics in slots, the switch.
# Here are the fibers' variables, how they are made, and the one rule that says who goes on
# (fb_pick), asked wherever a fiber gives way: it needs a pass (fwd_run), it waits for a
# prompt that another one reads (sv_switch in zserve.s), or it has no request (http.s).
#
# Linked in the section zcode (docs/agent-engineering.md, Code placement): nothing moves.
.include "defs.inc"

.equ FB_STACK, 8 << 20
.equ FB_OWN, 8                      // passes the generations run between two rounds of the prompts

.section zvars,"aw",@nobits
.balign 64
.globl fb_on, fb_most, fb_cur, fb_state, fb_at, fb_rsp, fb_n, fb_idbuf, fb_twin_b, fb_twin_d, fb_mc, fb_joint, bf
fb_zero:
fb_on:
    .skip 8                         // there are several fibers (the server); else fwd_run is fwd_batch
fb_most:
    .skip 8                         // how many, 2 .. FB_N; before fb_init the option -R, 0 = not given
fb_cur:
    .skip 8                         // the fiber that runs
fb_state:
    .skip FB_N*8                    // of every fiber, 0 for the one that runs:
# 0 = has no request,
# 1 = waits for a pass, 2 = its pass was run for it,
# 4 = waits for the prompt another one reads (sv_switch
# in zserve.s; its fb_n is TMAX)
fb_at:
    .skip FB_N*8                    // the slot its statics lie in while it does not run,
fb_rsp:
    .skip FB_N*8                    // its stack pointer,
fb_n:
    .skip FB_N*8                    // the pass it waits for: tokens,
fb_idbuf:
    .skip FB_N*16*4                 // and their ids when they are few enough to share a pass
fb_twin_b:
    .skip FB_N*8                    // of every slot, 0 .. fb_most-2: the fbss that lies there,
fb_twin_d:
    .skip FB_N*8                    // the fdata,
fb_mc:
    .skip FB_N*8                    // and the block of the model (zzzseq.s)
fb_joint:
    .skip 8                         // passes that carried several requests (since the program started)
fb_own:
    .skip 8                         // passes of the generations since the last batch of a prompt
fb_due:
    .skip 8                         // a bit for every prompt that has not had its batch in this round
bf:
    .skip RQ_N*8                    // http.s: request buffers not in use
    .skip 4096-(.-fb_zero)          // a whole page, as the other z files

.section zcode,"ax",@progbits
.globl fb_init, fb_pick, fb_gather, fb_busy, fb_free, fb_rest

# Make the fibers behind fiber 0, as many as -R says (FB_N without it, none for 1): the slot
# of each, its stack, and its buffers and sequence (the routines that made those of fiber 0
# run again, on its statics).  Their memory is used when they get a request, but for one
# state set each.  Call once, when fiber 0 is ready.  Clobbers all caller-saved registers.
fb_init:
    PUSH x30
    adrp t1, fb_most
    ldr t0, [t1, :lo12:fb_most]
    cbnz t0, 1f
    mov t0, #FB_N
    adrp t1, fb_most
    str t0, [t1, :lo12:fb_most]
1:  adrp t1, fb_most
    ldr t0, [t1, :lo12:fb_most]
    cmp t0, #1
    b.eq 9f
    PUSH rbx
    PUSH r12
    mov ebx, #1
2:  sub r12, rbx, #1                // its slot
    LA rax, fb_at
    str r12, [rax, rbx, lsl #3]
    LA rdi, __stop_fbss
    LA rax, __start_fbss
    sub rdi, rdi, rax
    bl alloc
    LA rcx, fb_twin_b
    str rax, [rcx, r12, lsl #3]
    LA rdi, __stop_fdata
    LA rax, __start_fdata
    sub rdi, rdi, rax
    PUSH rdi
    bl alloc
    LA rcx, fb_twin_d
    str rax, [rcx, r12, lsl #3]
    POP rcx                         // the settings start as those of fiber 0
    mov rdi, rax
    LA rsi, __start_fdata
    REP_MOVSB
    mov rdi, r12
    bl seq_slot
    LA rcx, fb_mc
    str rax, [rcx, r12, lsl #3]
    mov edi, #FB_STACK
    bl alloc
    add rax, rax, #8384512          // the frame fb_switch pops: six registers, then f1_main
    add rax, rax, #3968
    LA rcx, f1_main
    str rcx, [rax, #96]
    LA rcx, fb_rsp
    str rax, [rcx, rbx, lsl #3]
    mov rdi, r12
    bl fb_swap
    bl chat_init
    bl gen_init2
    mov rdi, r12
    bl fb_swap
    add ebx, ebx, #1
    adrp t1, fb_most
    ldr t0, [t1, :lo12:fb_most]
    cmp rbx, t0
    b.lo 2b
    mov t0, #1
    adrp t1, fb_on
    str t0, [t1, :lo12:fb_on]
    POP r12
    POP rbx
9:  POP x30
    ret

# Which fiber goes on -> rax; the one that runs has set its entry of fb_state and may be the
# answer.  In this order:
# - one whose pass was run and that has not gone on: its logits are in the workspaces, which
# the next pass writes over;
# - one without a request while one waits in the queue: it takes the oldest;
# - the prompts (a batch of more than 16 tokens, or state 4) go in rounds, a batch for each,
# and between two rounds the generations have FB_OWN passes, each for all of them.  A round
# begins at once when they had those already: a request that comes while others generate is
# read without delay;
# - nobody has a request: fiber 0, which waits for a connection.
# Clobbers rcx, rdx, rsi, rdi, r8, r9.
fb_pick:
    PUSH x30
    LA rdx, fb_state
    adrp t0, fb_cur
    ldr r8, [t0, :lo12:fb_cur]
    adrp t0, fb_most
    ldr r9, [t0, :lo12:fb_most]
    mov eax, #0
1:  ldr t0, [rdx, rax, lsl #3]
    cmp t0, #2
    b.eq 9f
    add eax, eax, #1
    cmp rax, r9
    b.lo 1b
    adrp t1, pq_n
    ldr t0, [t1, :lo12:pq_n]
    cbz t0, 3f
    bl fb_free
    b.eq 9f
3:  mov esi, #0                     // the prompts, a bit each
    mov edi, #0                     // the generations
    LA rcx, fb_n
    mov eax, #0
4:  ldr t0, [rdx, rax, lsl #3]
    cbz t0, 6f
    ldr t0, [rcx, rax, lsl #3]
    cmp t0, #16
    b.hi 5f
    mov t0, #1
    lsl t0, t0, rax
    orr rdi, rdi, t0
    b 6f
5:  mov t0, #1
    lsl t0, t0, rax
    orr rsi, rsi, t0
6:  add eax, eax, #1
    cmp rax, r9
    b.lo 4b
    adrp t1, fb_due
    ldr t0, [t1, :lo12:fb_due]
    ands t0, t0, rsi
    adrp t2, fb_due
    str t0, [t2, :lo12:fb_due]
    b.ne 8f
    cbz rdi, 7f
    cbz rsi, 61f
    adrp t1, fb_own
    ldr t0, [t1, :lo12:fb_own]
    cmp t0, #FB_OWN
    b.hs 7f
61: adrp t1, fb_own                 // a pass of the generations: this fiber runs it when it is one
    ldr t0, [t1, :lo12:fb_own]
    add t0, t0, #1
    adrp t2, fb_own
    str t0, [t2, :lo12:fb_own]
    mov rax, r8
    lsr t0, rdi, r8
    tbnz t0, #0, 9f
    rbit t0, rdi
    clz rax, t0
    POP x30
    ret
7:  mov eax, #0
    cbz rsi, 9f
    adrp t0, fb_due                 // a round of the prompts
    str rsi, [t0, :lo12:fb_due]
8:  adrp t0, fb_due
    ldr rcx, [t0, :lo12:fb_due]
    rbit t0, rcx
    clz rax, t0
    mov t0, #1
    lsl t0, t0, rax
    bic rcx, rcx, t0
    adrp t0, fb_due
    str rcx, [t0, :lo12:fb_due]
    adrp t0, fb_own
    str xzr, [t0, :lo12:fb_own]
9:  POP x30
    ret

# The passes of the other fibers that generate (state 1, at most 16 tokens) to the table of
# fwd_join, and their state becomes 2.  -> rax = how many.  Clobbers rcx, rdx, r8, r9, r10, r11.
fb_gather:
    mov eax, #0
    mov ecx, #0
    LA r8, fb_state                 // (that of the fiber that runs is 0)
1:  ldr t0, [r8, rcx, lsl #3]
    cmp t0, #1
    b.ne 2f
    LA r9, fb_n
    ldr r10, [r9, rcx, lsl #3]
    cmp r10, #16
    b.hi 2f
    mov t0, #2
    str t0, [r8, rcx, lsl #3]
    LA r9, fj_cnt
    str r10, [r9, rax, lsl #3]
    mov r10, rcx
    lsl r10, r10, #6
    LA r9, fb_idbuf
    add r10, r10, r9
    LA r9, fj_ids
    str r10, [r9, rax, lsl #3]
    LA r9, fb_at
    ldr r10, [r9, rcx, lsl #3]
    LA r9, fb_mc
    ldr r10, [r9, r10, lsl #3]
    LA r9, fj_mc
    str r10, [r9, rax, lsl #3]
    add eax, eax, #1
2:  add ecx, ecx, #1
    adrp t1, fb_most
    ldr t0, [t1, :lo12:fb_most]
    cmp rcx, t0
    b.lo 1b
    adrp t0, fj_n
    str rax, [t0, :lo12:fj_n]
    ret

# Does a fiber besides the one that runs have a request?  -> ZF set: none.  Clobbers nothing else.
fb_busy:
    PUSH rax
    PUSH rcx
    LA rax, fb_state
    mov ecx, #0
1:  ldr t0, [rax, rcx, lsl #3]
    cmp t0, #0
    b.ne 2f
    add ecx, ecx, #1
    cmp ecx, #FB_N
    b.lo 1b
    cmp ecx, ecx                    // ZF set
2:  POP rcx
    POP rax
    ret

# A fiber besides the one that runs that has no request -> ZF set, rax = its number; ZF
# clear: every one has a request.  Clobbers nothing else.
fb_free:
    PUSH rcx
    LA rcx, fb_state
    mov eax, #0
1:  adrp t1, fb_cur
    ldr t0, [t1, :lo12:fb_cur]
    cmp rax, t0
    b.eq 2f
    ldr t0, [rcx, rax, lsl #3]
    cmp t0, #0
    b.eq 3f
2:  add eax, eax, #1
    adrp t1, fb_most
    ldr t0, [t1, :lo12:fb_most]
    cmp rax, t0
    b.lo 1b
    cmp sp, #0                      // ZF clear
3:  POP rcx
    ret

# The fiber that runs has no request, and none waits: another one goes on (http.s).
# Clobbers all caller-saved registers.
fb_rest:
    adrp t0, fb_cur
    ldr rcx, [t0, :lo12:fb_cur]
    LA rax, fb_state
    str xzr, [rax, rcx, lsl #3]
    b fb_switch
