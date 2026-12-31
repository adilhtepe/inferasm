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
.equ FB_OWN, 8                      # passes the generations run between two rounds of the prompts

.section zvars,"aw",@nobits
.balign 64
.globl fb_on, fb_most, fb_cur, fb_state, fb_at, fb_rsp, fb_n, fb_idbuf, fb_twin_b, fb_twin_d, fb_mc, fb_joint, bf
fb_zero:
fb_on:      .skip 8                 # there are several fibers (the server); else fwd_run is fwd_batch
fb_most:    .skip 8                 # how many, 2 .. FB_N; before fb_init the option -R, 0 = not given
fb_cur:     .skip 8                 # the fiber that runs
fb_state:   .skip FB_N*8            # of every fiber, 0 for the one that runs:
                                    # 0 = has no request,
                                    # 1 = waits for a pass, 2 = its pass was run for it,
                                    # 4 = waits for the prompt another one reads (sv_switch
                                    # in zserve.s; its fb_n is TMAX)
fb_at:      .skip FB_N*8            # the slot its statics lie in while it does not run,
fb_rsp:     .skip FB_N*8            # its stack pointer,
fb_n:       .skip FB_N*8            # the pass it waits for: tokens,
fb_idbuf:   .skip FB_N*16*4         # and their ids when they are few enough to share a pass
fb_twin_b:  .skip FB_N*8            # of every slot, 0 .. fb_most-2: the fbss that lies there,
fb_twin_d:  .skip FB_N*8            # the fdata,
fb_mc:      .skip FB_N*8            # and the block of the model (zzzseq.s)
fb_joint:   .skip 8                 # passes that carried several requests (since the program started)
fb_own:     .skip 8                 # passes of the generations since the last batch of a prompt
fb_due:     .skip 8                 # a bit for every prompt that has not had its batch in this round
bf:         .skip RQ_N*8            # http.s: request buffers not in use
            .skip 4096-(.-fb_zero)  # a whole page, as the other z files

.section zcode,"ax",@progbits
.globl fb_init, fb_pick, fb_gather, fb_busy, fb_free, fb_rest

# Make the fibers behind fiber 0, as many as -R says (FB_N without it, none for 1): the slot
# of each, its stack, and its buffers and sequence (the routines that made those of fiber 0
# run again, on its statics).  Their memory is used when they get a request, but for one
# state set each.  Call once, when fiber 0 is ready.  Clobbers all caller-saved registers.
fb_init:
    cmp qword ptr [rip+fb_most], 0
    jne 1f
    mov qword ptr [rip+fb_most], FB_N
1:  cmp qword ptr [rip+fb_most], 1
    je 9f
    push rbx
    push r12
    mov ebx, 1
2:  lea r12, [rbx-1]                # its slot
    lea rax, [rip+fb_at]
    mov [rax+rbx*8], r12
    lea rdi, [rip+__stop_fbss]
    lea rax, [rip+__start_fbss]
    sub rdi, rax
    call alloc
    lea rcx, [rip+fb_twin_b]
    mov [rcx+r12*8], rax
    lea rdi, [rip+__stop_fdata]
    lea rax, [rip+__start_fdata]
    sub rdi, rax
    push rdi
    call alloc
    lea rcx, [rip+fb_twin_d]
    mov [rcx+r12*8], rax
    pop rcx                         # the settings start as those of fiber 0
    mov rdi, rax
    lea rsi, [rip+__start_fdata]
    rep movsb
    mov rdi, r12
    call seq_slot
    lea rcx, [rip+fb_mc]
    mov [rcx+r12*8], rax
    mov edi, FB_STACK
    call alloc
    lea rax, [rax+FB_STACK-64]      # the frame fb_switch pops: six registers, then f1_main
    lea rcx, [rip+f1_main]
    mov [rax+48], rcx
    lea rcx, [rip+fb_rsp]
    mov [rcx+rbx*8], rax
    mov rdi, r12
    call fb_swap
    call chat_init
    call gen_init2
    mov rdi, r12
    call fb_swap
    inc ebx
    cmp rbx, [rip+fb_most]
    jb 2b
    mov qword ptr [rip+fb_on], 1
    pop r12
    pop rbx
9:  ret

# Which fiber goes on -> rax; the one that runs has set its entry of fb_state and may be the
# answer.  In this order:
# - one whose pass was run and that has not gone on: its logits are in the workspaces, which
#   the next pass writes over;
# - one without a request while one waits in the queue: it takes the oldest;
# - the prompts (a batch of more than 16 tokens, or state 4) go in rounds, a batch for each,
#   and between two rounds the generations have FB_OWN passes, each for all of them.  A round
#   begins at once when they had those already: a request that comes while others generate is
#   read without delay;
# - nobody has a request: fiber 0, which waits for a connection.
# Clobbers rcx, rdx, rsi, rdi, r8, r9.
fb_pick:
    lea rdx, [rip+fb_state]
    mov r8, [rip+fb_cur]
    mov r9, [rip+fb_most]
    xor eax, eax
1:  cmp qword ptr [rdx+rax*8], 2
    je 9f
    inc eax
    cmp rax, r9
    jb 1b
    cmp qword ptr [rip+pq_n], 0
    je 3f
    call fb_free
    jz 9f
3:  xor esi, esi                    # the prompts, a bit each
    xor edi, edi                    # the generations
    lea rcx, [rip+fb_n]
    xor eax, eax
4:  cmp qword ptr [rdx+rax*8], 0
    je 6f
    cmp qword ptr [rcx+rax*8], 16
    ja 5f
    bts rdi, rax
    jmp 6f
5:  bts rsi, rax
6:  inc eax
    cmp rax, r9
    jb 4b
    and [rip+fb_due], rsi
    jnz 8f
    test rdi, rdi
    jz 7f
    test rsi, rsi
    jz 61f
    cmp qword ptr [rip+fb_own], FB_OWN
    jae 7f
61: inc qword ptr [rip+fb_own]      # a pass of the generations: this fiber runs it when it is one
    mov rax, r8
    bt rdi, r8
    jc 9f
    bsf rax, rdi
    ret
7:  xor eax, eax
    test rsi, rsi
    jz 9f
    mov [rip+fb_due], rsi           # a round of the prompts
8:  mov rcx, [rip+fb_due]
    bsf rax, rcx
    btr rcx, rax
    mov [rip+fb_due], rcx
    mov qword ptr [rip+fb_own], 0
9:  ret

# The passes of the other fibers that generate (state 1, at most 16 tokens) to the table of
# fwd_join, and their state becomes 2.  -> rax = how many.  Clobbers rcx, rdx, r8, r9, r10, r11.
fb_gather:
    xor eax, eax
    xor ecx, ecx
    lea r8, [rip+fb_state]          # (that of the fiber that runs is 0)
1:  cmp qword ptr [r8+rcx*8], 1
    jne 2f
    lea r9, [rip+fb_n]
    mov r10, [r9+rcx*8]
    cmp r10, 16
    ja 2f
    mov qword ptr [r8+rcx*8], 2
    lea r9, [rip+fj_cnt]
    mov [r9+rax*8], r10
    mov r10, rcx
    shl r10, 6
    lea r9, [rip+fb_idbuf]
    add r10, r9
    lea r9, [rip+fj_ids]
    mov [r9+rax*8], r10
    lea r9, [rip+fb_at]
    mov r10, [r9+rcx*8]
    lea r9, [rip+fb_mc]
    mov r10, [r9+r10*8]
    lea r9, [rip+fj_mc]
    mov [r9+rax*8], r10
    inc eax
2:  inc ecx
    cmp rcx, [rip+fb_most]
    jb 1b
    mov [rip+fj_n], rax
    ret

# Does a fiber besides the one that runs have a request?  -> ZF set: none.  Clobbers nothing else.
fb_busy:
    push rax
    push rcx
    lea rax, [rip+fb_state]
    xor ecx, ecx
1:  cmp qword ptr [rax+rcx*8], 0
    jne 2f
    inc ecx
    cmp ecx, FB_N
    jb 1b
    cmp ecx, ecx                    # ZF set
2:  pop rcx
    pop rax
    ret

# A fiber besides the one that runs that has no request -> ZF set, rax = its number; ZF
# clear: every one has a request.  Clobbers nothing else.
fb_free:
    push rcx
    lea rcx, [rip+fb_state]
    xor eax, eax
1:  cmp rax, [rip+fb_cur]
    je 2f
    cmp qword ptr [rcx+rax*8], 0
    je 3f
2:  inc eax
    cmp rax, [rip+fb_most]
    jb 1b
    test rsp, rsp                   # ZF clear
3:  pop rcx
    ret

# The fiber that runs has no request, and none waits: another one goes on (http.s).
# Clobbers all caller-saved registers.
fb_rest:
    mov rcx, [rip+fb_cur]
    lea rax, [rip+fb_state]
    mov qword ptr [rax+rcx*8], 0
    jmp fb_switch
