# AArch64.  Written by tools/a64/port.py from src/fiber.s: a change belongs there, or
# in tools/a64/hand/ (docs/arm64.md).  The registers have the names of a64/defs.inc.
#
# inferasm - up to FB_N requests at a time.
#
# The server computes on one thread of control, and everything a request has is in
# static memory: its connection and buffers (http.s, chat.s), its sequence with the
# checkpoints and the state of its drafts (gen.s), and what the sequence has in the model
# (mcx in model.s).  So that several requests can run, all of that exists once for each and
# there are as many fibers, each with a stack of its own.  The statics of the fiber that
# runs are in their place; those of every other lie in a slot, and fb_switch exchanges the
# ones in place with the ones in the slot of the fiber that goes on, together with the
# stacks.  A fiber gives way at one place only, fwd_run, where it needs a pass of the model:
# there the passes of all that generate are merged (fwd_join), and prompts are taken in turn.
# Who goes on is decided in one place too, fb_pick (zzzturn.s).
#
# Fiber 0 is the program as it starts: the loop of serve.  The others (f1_main in http.s)
# take requests from the queue when they are woken.  What must be per fiber is declared in
# the sections fbss and fdata of chat.s, gen.s and http.s; the linker gives their bounds.
# Making the fibers, and the variables: zzzturn.s.

.include "defs.inc"

.bss
.balign 64
.lcomm fb_place, 352                // (the variables that stood here; keeps the place of what follows)

.text
.globl fb_switch, fb_swap, fwd_run, fb_feed_max
fb_text:

# Tokens a batch of a prompt may have -> rax: TMAX (128), or 32 while another fiber has a
# request, which then waits for a quarter as long for its next pass.  Clobbers rcx, rdx.
fb_feed_max:
    mov eax, #TMAX
    mov ecx, #0
    LA rdx, fb_state                // (that of the fiber that runs is 0)
1:  add t1, rdx, rcx, lsl #3        // (not for one that waits for a prompt to be read: state 4)
    ldrb t0w, [t1]
    tst t0w, #3
    b.ne 2f
    add ecx, ecx, #1
    cmp ecx, #FB_N
    b.lo 1b
    ret
2:  mov eax, #32
    ret

# Exchange the statics in place, and the sequence in the model, with those in slot rdi.
# Clobbers rax, rcx, rdx, rsi, rdi, r8.
fb_swap:
    PUSH x30
    mov r8, rdi
    LA rax, fb_mc
    ldr rax, [rax, r8, lsl #3]
    adrp t0, mc_at
    str rax, [t0, :lo12:mc_at]
    LA rsi, __start_fbss
    LA rdx, __stop_fbss
    LA rax, fb_twin_b
    ldr rdi, [rax, r8, lsl #3]
    bl fb_xchg
    LA rsi, __start_fdata
    LA rdx, __stop_fdata
    LA rax, fb_twin_d
    ldr rdi, [rax, r8, lsl #3]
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

# The fiber whose turn it is (fb_pick) runs; this call returns when it is this one's turn
# again, at once when it is now.  The caller has set its own entry of fb_state, and sets it
# to 0 afterwards.  Clobbers all caller-saved registers.
fb_switch:
    PUSH x30
    bl fb_pick
    adrp t0, fb_cur
    ldr rcx, [t0, :lo12:fb_cur]
    cmp rax, rcx
    b.eq 9f
    PUSH rbx
    PUSH rbp
    PUSH r12
    PUSH r13
    PUSH r14
    PUSH r15
    LA rdx, fb_rsp
    mov t0, sp
    str t0, [rdx, rcx, lsl #3]
    mov rbx, rax
    adrp t0, fb_cur
    str rax, [t0, :lo12:fb_cur]
    LA rdx, fb_at                   // this one goes into the slot the other one leaves
    ldr rdi, [rdx, rax, lsl #3]
    str rdi, [rdx, rcx, lsl #3]
    bl fb_swap
    LA rdx, fb_rsp
    ldr t0, [rdx, rbx, lsl #3]
    mov sp, t0
    POP r15
    POP r14
    POP r13
    POP r12
    POP rbp
    POP rbx
9:  POP x30
    ret

# A pass for the running fiber: rdi = ids, rsi = count, as fwd_batch, and with the same
# result for the caller.  The fiber says what it needs and lets fb_pick choose.  When it
# comes back here, another fiber has run the pass for it (state 2), or it is its turn: then
# a pass of at most N_SETS - 1 tokens (generation) takes along those of all fibers that wait
# for such a one, and a batch of a prompt is computed alone.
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
    PUSH r15                        // (keeps the stack as it was)
    mov r12, rdi
    mov r13, rsi
    adrp t0, head_last              // a setting of the caller that the other fibers change
    ldr r14, [t0, :lo12:head_last]
    adrp t0, fb_cur
    ldr rbx, [t0, :lo12:fb_cur]
    LA rax, fb_n
    str r13, [rax, rbx, lsl #3]
    cmp r13, #16
    b.hi 2f
    mov rdi, rbx
    lsl rdi, rdi, #6
    LA rax, fb_idbuf
    add rdi, rdi, rax
    mov rsi, r12
    mov rcx, r13
    REP_MOVSD
2:  LA rax, fb_state
    mov t0, #1
    str t0, [rax, rbx, lsl #3]
    bl fb_switch
    adrp t0, head_last
    str r14, [t0, :lo12:head_last]
    LA rax, fb_state
    ldr rcx, [rax, rbx, lsl #3]
    str xzr, [rax, rbx, lsl #3]
    cmp rcx, #2
    b.eq 9f                         // the pass was run for this fiber
    mov rdi, r12
    mov rsi, r13
    cmp r13, #16
    b.hi 3f
    bl fb_gather                    // the others that generate: their passes to fwd_join
    cbz rax, 3f
    adrp t0, head_last
    str xzr, [t0, :lo12:head_last]
    bl fwd_join
    adrp t0, head_last
    str r14, [t0, :lo12:head_last]
    adrp t1, fb_joint
    ldr t0, [t1, :lo12:fb_joint]
    add t0, t0, #1
    adrp t2, fb_joint
    str t0, [t2, :lo12:fb_joint]
    b 9f
3:  bl fwd_batch
9:  POP r15
    POP r14
    POP r13
    POP r12
    POP rbx
    POP x30
    ret
