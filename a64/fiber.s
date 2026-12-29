# AArch64.  Written by tools/a64/port.py from src/fiber.s: a change belongs there, or
# in tools/a64/hand/ (docs/arm64.md).  The registers have the names of a64/defs.inc.
#
# inferasm - two requests at a time.
#
# The server computes on one thread of control, and everything a request has is in
# static memory: its connection and buffers (http.s, chat.s), its sequence with the
# checkpoints and the state of its drafts (gen.s), and what the sequence has in the model
# (mcx in model.s).  So that two requests can run, all of that exists twice and there are
# two fibers, each with a stack of its own.  The statics of the fiber that runs are in
# their place; those of the other lie in a copy (the twin), and fb_switch exchanges them
# together with the stacks.  A fiber gives way at one place only, fwd_run, where it needs
# a pass of the model: there the passes of both are merged when both generate
# (fwd_batch2), and taken in turn otherwise.
#
# Fiber 0 is the program as it starts: the loop of serve.  Fiber 1 (f1_main in http.s)
# takes a request from the queue when it is woken.  What must be per fiber is declared in
# the sections fbss and fdata of chat.s, gen.s and http.s; the linker gives their bounds.

.include "defs.inc"

.equ FB_STACK, 8 << 20
.equ FB_OWN, 8                      // passes of its own a generation runs before it lets a prompt go on

.bss
.balign 64
.globl fb_on, fb_state, fb_joint
.globl fb_cur, fb_n, fb_twin_b      // zserve.s
.lcomm fb_on, 8                     // there are two fibers (the server); else fwd_run is fwd_batch
.lcomm fb_cur, 8                    // the fiber that runs: 0 or 1
.lcomm fb_state, 16                 // of the fiber that does not run: 0 = has no request,
# 1 = waits for a pass, 2 = its pass was run for it,
# 4 = waits for the prompt the other reads (sv_switch
# in zserve.s; to fwd_run as 1, its fb_n is TMAX)
.lcomm fb_rsp, 16                   // its stack pointer
.lcomm fb_n, 16                     // the pass it waits for: tokens,
.lcomm fb_idbuf, 2*32*4             // and their ids when they are few enough to share a pass
.lcomm fb_twin_b, 8                 // the other fiber's fbss and fdata
.lcomm fb_twin_d, 8
.lcomm fb_own, 8                    // see FB_OWN
.lcomm fb_joint, 8                  // passes that carried two requests (since the program started)

.text
.globl fb_init, fb_switch, fwd_run, fb_feed_max

# Tokens a batch of a prompt may have -> rax: TMAX (128), or 32 while the other fiber has a
# request, which then waits for half as long for its next pass.  Clobbers rcx, rdx.
fb_feed_max:
    mov eax, #TMAX
    adrp t1, fb_on
    ldr t0, [t1, :lo12:fb_on]
    cbz t0, 9f
    adrp t0, fb_cur
    ldr rcx, [t0, :lo12:fb_cur]
    eor rcx, rcx, #1
    LA rdx, fb_state
    add t1, rdx, rcx, lsl #3        // (not for one that waits for this very prompt: state 4)
    ldrb t0w, [t1]
    tst t0w, #3
                                    // as long as the comparison with 0 it replaced
    b.eq 9f
    mov eax, #32
9:  ret

# Make fiber 1: its twin memory, its stack, and its buffers and sequence (the routines that
# made those of fiber 0 run again, on its statics).  Call once, when fiber 0 is ready.
# Clobbers all caller-saved registers.
fb_init:
    PUSH x30
    LA rdi, __stop_fbss
    LA rax, __start_fbss
    sub rdi, rdi, rax
    bl alloc
    adrp t0, fb_twin_b
    str rax, [t0, :lo12:fb_twin_b]
    LA rdi, __stop_fdata
    LA rax, __start_fdata
    sub rdi, rdi, rax
    PUSH rdi
    bl alloc
    adrp t0, fb_twin_d
    str rax, [t0, :lo12:fb_twin_d]
    POP rcx                         // the settings start as those of fiber 0
    mov rdi, rax
    LA rsi, __start_fdata
    REP_MOVSB
    mov edi, #FB_STACK
    bl alloc
    add rax, rax, #8384512          // the frame fb_switch pops: six registers, then f1_main
    add rax, rax, #3968
    LA rcx, f1_main
    str rcx, [rax, #96]
    adrp t0, fb_rsp+8
    str rax, [t0, :lo12:fb_rsp+8]
    bl fb_swap
    bl chat_init
    bl gen_init2
    bl fb_swap
    mov t0, #1
    adrp t1, fb_on
    str t0, [t1, :lo12:fb_on]
    POP x30
    ret

# Exchange the statics of the two fibers.  Clobbers rax, rcx, rdx, rsi, rdi.
fb_swap:
    PUSH x30
    LA rsi, __start_fbss
    LA rdx, __stop_fbss
    adrp t0, fb_twin_b
    ldr rdi, [t0, :lo12:fb_twin_b]
    bl fb_xchg
    LA rsi, __start_fdata
    LA rdx, __stop_fdata
    adrp t0, fb_twin_d
    ldr rdi, [t0, :lo12:fb_twin_d]
    bl fb_xchg
    POP x30
    b model_swap
fb_xchg:
1:  add rax, rsi, #32
    cmp rax, rdx
    b.hi 2f
    ldp q0, q16, [rsi]
    ldp q1, q17, [rdi]
    stp q0, q16, [rdi]
    stp q1, q17, [rsi]
    add rsi, rsi, #32
    add rdi, rdi, #32
    b 1b
2:  cmp rsi, rdx
    b.hs 3f
    ldrb eax, [rsi]
    ldrb t0w, [rdi]
    bfi rcx, t0, #0, #8
    strb eax, [rdi]
    strb ecx, [rsi]
    add rsi, rsi, #1
    add rdi, rdi, #1
    b 2b
3:  ret

# The other fiber runs; this call returns when it switches back.  The caller has set its
# own entry of fb_state.  Clobbers all caller-saved registers.
fb_switch:
    PUSH x30
    PUSH rbx
    PUSH rbp
    PUSH r12
    PUSH r13
    PUSH r14
    PUSH r15
    adrp t0, fb_cur
    ldr rax, [t0, :lo12:fb_cur]
    LA rcx, fb_rsp
    mov t0, sp
    str t0, [rcx, rax, lsl #3]
    eor eax, eax, #1
    adrp t0, fb_cur
    str rax, [t0, :lo12:fb_cur]
    bl fb_swap
    adrp t0, fb_cur
    ldr rax, [t0, :lo12:fb_cur]
    LA rcx, fb_rsp
    ldr t0, [rcx, rax, lsl #3]
    mov sp, t0
    POP r15
    POP r14
    POP r13
    POP r12
    POP rbp
    POP rbx
    POP x30
    ret

# A pass for the running fiber: rdi = ids, rsi = count, as fwd_batch, and with the same
# result for the caller.  The rules, with "it" the other fiber:
# - its pass was run and it has not gone on: it goes on first (its logits are in the
# workspaces);
# - it has no request: this pass alone; but a request that waits in the queue is its
# to take, so it is woken first;
# - it waits for a pass too: one pass for both when each has at most N_SETS - 1 tokens
# (generation), and its part is left for it; else in turn: a prompt lets it on after
# every batch, a generation after FB_OWN passes of its own.
# Clobbers all caller-saved registers.
fwd_run:
    PUSH x30
    adrp t1, fb_on
    ldr t0, [t1, :lo12:fb_on]
    cbnz t0, 199f
    POP x30
    b fwd_batch
199:
    PUSH rbx
    PUSH r12
    PUSH r13
    PUSH r14
    PUSH r15
    mov r12, rdi
    mov r13, rsi
    adrp t0, head_last              // a setting of the caller that the other fiber changes
    ldr r14, [t0, :lo12:head_last]
    adrp t0, fb_cur
    ldr rbx, [t0, :lo12:fb_cur]
    mov r15d, #0                    // 1: the other fiber has just let this one on
1:  mov rcx, rbx
    eor rcx, rcx, #1
    LA rax, fb_state
    ldr rax, [rax, rcx, lsl #3]
    cmp rax, #2
    b.eq 5f
    cbnz rax, 2f
    adrp t1, pq_n
    ldr t0, [t1, :lo12:pq_n]
    cbnz t0, 5f
    b 4f
2:  cmp r13, #16                    // both wait for a pass
    b.hi 3f
    LA rax, fb_n
    ldr t0, [rax, rcx, lsl #3]
    cmp t0, #16
    b.hi 3f
    ldr r8, [rax, rcx, lsl #3]      // together
    LA rax, fb_state
    mov t0, #2
    str t0, [rax, rcx, lsl #3]
    lsl rcx, rcx, #7
    LA rdx, fb_idbuf
    add rdx, rdx, rcx
    mov rcx, r8
    mov rdi, r12
    mov rsi, r13
    adrp t0, head_last
    str xzr, [t0, :lo12:head_last]
    bl fwd_batch2
    adrp t0, head_last
    str r14, [t0, :lo12:head_last]
    adrp t1, fb_joint
    ldr t0, [t1, :lo12:fb_joint]
    add t0, t0, #1
    adrp t2, fb_joint
    str t0, [t2, :lo12:fb_joint]
    b 9f
3:
                                    // in turn: this one's turn when it was just let on
    cbnz r15, 4f
    cmp r13, #16
    b.hi 5f
    adrp t1, fb_own
    ldr t0, [t1, :lo12:fb_own]
    add t0, t0, #1
    adrp t2, fb_own
    str t0, [t2, :lo12:fb_own]
    adrp t1, fb_own
    ldr t0, [t1, :lo12:fb_own]
    cmp t0, #FB_OWN
    b.hs 5f
4:  adrp t0, head_last              // alone
    str r14, [t0, :lo12:head_last]
    mov rdi, r12
    mov rsi, r13
    bl fwd_batch
    b 9f
5:  adrp t0, fb_own                 // the other fiber goes on; this one waits for its pass
    str xzr, [t0, :lo12:fb_own]
    LA rax, fb_n
    str r13, [rax, rbx, lsl #3]
    cmp r13, #16
    b.hi 7f
    mov rdi, rbx
    lsl rdi, rdi, #7
    LA rax, fb_idbuf
    add rdi, rdi, rax
    mov ecx, #0
6:  ldr eax, [r12, rcx, lsl #2]
    str eax, [rdi, rcx, lsl #2]
    add rcx, rcx, #1
    cmp rcx, r13
    b.lo 6b
7:  LA rax, fb_state
    mov t0, #1
    str t0, [rax, rbx, lsl #3]
    bl fb_switch
    mov r15d, #1
    LA rax, fb_state
    ldr t0, [rax, rbx, lsl #3]
    cmp t0, #2
    str xzr, [rax, rbx, lsl #3]
    b.ne 1b
    adrp t0, head_last              // the pass was run for this fiber
    str r14, [t0, :lo12:head_last]
9:  POP r15
    POP r14
    POP r13
    POP r12
    POP rbx
    POP x30
    ret
