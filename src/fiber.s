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

.intel_syntax noprefix
.include "defs.inc"

.bss
.balign 64
.lcomm fb_place, 352                # (the variables that stood here; keeps the place of what follows)

.text
.globl fb_switch, fb_swap, fwd_run, fb_feed_max
fb_text:

# Tokens a batch of a prompt may have -> rax: TMAX (128), or 32 while another fiber has a
# request, which then waits for a quarter as long for its next pass.  Clobbers rcx, rdx.
fb_feed_max:
    mov eax, TMAX
    xor ecx, ecx
    lea rdx, [rip+fb_state]         # (that of the fiber that runs is 0)
1:  test byte ptr [rdx+rcx*8], 3    # (not for one that waits for a prompt to be read: state 4)
    jnz 2f
    inc ecx
    cmp ecx, FB_N
    jb 1b
    ret
2:  mov eax, 32
    ret

# Exchange the statics in place, and the sequence in the model, with those in slot rdi.
# Clobbers rax, rcx, rdx, rsi, rdi, r8.
fb_swap:
    mov r8, rdi
    lea rax, [rip+fb_mc]
    mov rax, [rax+r8*8]
    mov [rip+mc_at], rax
    lea rsi, [rip+__start_fbss]
    lea rdx, [rip+__stop_fbss]
    lea rax, [rip+fb_twin_b]
    mov rdi, [rax+r8*8]
    call fb_xchg
    lea rsi, [rip+__start_fdata]
    lea rdx, [rip+__stop_fdata]
    lea rax, [rip+fb_twin_d]
    mov rdi, [rax+r8*8]
    call fb_xchg
    jmp model_swap
fb_xchg:
1:  lea rax, [rsi+32]
    cmp rax, rdx
    ja 2f
    vmovups ymm0, [rsi]
    vmovups ymm1, [rdi]
    vmovups [rdi], ymm0
    vmovups [rsi], ymm1
    add rsi, 32
    add rdi, 32
    jmp 1b
2:  cmp rsi, rdx
    jae 3f
    mov al, [rsi]
    mov cl, [rdi]
    mov [rdi], al
    mov [rsi], cl
    inc rsi
    inc rdi
    jmp 2b
3:  vzeroupper
    ret

# The fiber whose turn it is (fb_pick) runs; this call returns when it is this one's turn
# again, at once when it is now.  The caller has set its own entry of fb_state, and sets it
# to 0 afterwards.  Clobbers all caller-saved registers.
fb_switch:
    call fb_pick
    mov rcx, [rip+fb_cur]
    cmp rax, rcx
    je 9f
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    lea rdx, [rip+fb_rsp]
    mov [rdx+rcx*8], rsp
    mov rbx, rax
    mov [rip+fb_cur], rax
    lea rdx, [rip+fb_at]            # this one goes into the slot the other one leaves
    mov rdi, [rdx+rax*8]
    mov [rdx+rcx*8], rdi
    call fb_swap
    lea rdx, [rip+fb_rsp]
    mov rsp, [rdx+rbx*8]
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
9:  ret

# A pass for the running fiber: rdi = ids, rsi = count, as fwd_batch, and with the same
# result for the caller.  The fiber says what it needs and lets fb_pick choose.  When it
# comes back here, another fiber has run the pass for it (state 2), or it is its turn: then
# a pass of at most N_SETS - 1 tokens (generation) takes along those of all fibers that wait
# for such a one, and a batch of a prompt is computed alone.
# Clobbers all caller-saved registers.
fwd_run:
    cmp qword ptr [rip+fb_on], 0
    je fwd_batch
    push rbx
    push r12
    push r13
    push r14
    push r15                        # (keeps the stack as it was)
    mov r12, rdi
    mov r13, rsi
    mov r14, [rip+head_last]        # a setting of the caller that the other fibers change
    mov rbx, [rip+fb_cur]
    lea rax, [rip+fb_n]
    mov [rax+rbx*8], r13
    cmp r13, 16
    ja 2f
    mov rdi, rbx
    shl rdi, 6
    lea rax, [rip+fb_idbuf]
    add rdi, rax
    mov rsi, r12
    mov rcx, r13
    rep movsd
2:  lea rax, [rip+fb_state]
    mov qword ptr [rax+rbx*8], 1
    call fb_switch
    mov [rip+head_last], r14
    lea rax, [rip+fb_state]
    mov rcx, [rax+rbx*8]
    mov qword ptr [rax+rbx*8], 0
    cmp rcx, 2
    je 9f                           # the pass was run for this fiber
    mov rdi, r12
    mov rsi, r13
    cmp r13, 16
    ja 3f
    call fb_gather                  # the others that generate: their passes to fwd_join
    test rax, rax
    jz 3f
    mov qword ptr [rip+head_last], 0
    call fwd_join
    mov [rip+head_last], r14
    inc qword ptr [rip+fb_joint]
    jmp 9f
3:  call fwd_batch
9:  pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

    .skip 745 - (. - fb_text), 0xcc # keeps the code of the files behind this one where it was measured
