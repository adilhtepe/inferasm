# The part of T-KEEP in assembly (tests/keep_check.py builds it into a program of its own,
# with the objects of the engine): in main.o the call of expf from `inferasm test-exp` goes to
# keep_test, so the options of the command line are read as always; in gen.o the calls of
# the model (state_save, state_restore, ctx_save, ctx_load, model_reset) go to the stand-ins
# below, which keep one number each for the state and for the caches.  Not a part of the
# engine.
#
# keep_test reads orders from stdin, in 8-byte words, and writes what they are asked for to
# stderr (stdout has the engine's own messages):
#   1 n tag pe_pos ck_pos[16] ck_age[16] ids..   the current sequence: n ids (u32, filled to
#                 8 bytes); its state, caches, logits and checkpoints get values made from tag
#   2 n shared ids..     park_switch with a prompt
#   3                    gen_park
#   4                    park_write: keep_write, with room for its copy
#   5                    keep_read
#   6                    writes the places and the current sequence (see keep_check.py)
#   7 dirty              keep_dirty = dirty, then keep_stop
#   8 id                 gguf_id = id, then lossy_id; writes gguf_id
#   9                    state_save and state_restore of model.s; writes 1 when both copied
#                        every byte
#   10                   writes the first id in the memory of place 0 and of place N_PARK,
#                        whether a sequence is there or not
#   11 n ids..           corp_add with n ids: the n-gram tokens
#   12                   writes their number (corp_n), the ids and the table of their places
#                        (corp_tab, 1 << 20 numbers of 4 bytes)
#   13 n                 park_most = n: all places together may hold the caches of n tokens;
#                        from here on the stand-ins write and look at every page of them
#   14                   caches of the model's form for all eleven blocks that have some, then
#                        park_quit; writes of each of the 33 the word before and the one at
#                        KEEP_FULL positions, and the last one
#   15                   writes /proc/self/status, for the most memory this program had in use
#   16 a b               run_hw: the caches of the fiber that runs hold a tokens, the other's b; and
#                        the room for them
#   23                   from here on the second fiber runs, and the first one has a request
#   24 (state n hw) x 2  there are two more fibers, the third and the fourth: fb_state, the tokens of
#                        the sequence and run_hw of each
#   25                   writes run_hw of these two
#   17 n shared new ids..    max_new = new, then park_begin with a prompt
#   19 state n           there is another fiber, whose sequence has n tokens; fb_state of it = state
#   20                   as 14, but the caches are the other fiber's, and park_need for 200,000
#                        tokens in the place of park_quit
#   21 n shared new ids..    as 17, with marks in the caches as 14 writes them before and reads them after
#   22 n p shared new ids..  the other fiber's sequence is these n ids, with a checkpoint at p;
#                        max_new = new, then sv_switch with them as the prompt (it writes a line of its own to stderr)
#   18                   writes run_hw (as 16 takes it), park_hw of all places added up, and park_n of the spare one
.include "defs.inc"
.equ N_CK, 16
.equ STATE, 4096                    # state_size here
.equ VOCAB, 320000                  # n_vocab here
.bss
.lcomm k_in, 8
.lcomm k_end, 8
.lcomm k_ret, 8                     # what park_switch returned
.lcomm k_state, 8                   # the state of the model, one number
.lcomm k_ctx, 8                     # its caches, one number
.lcomm k_size, 8                    # the engine's state_size
.lcomm k_src, 8
.lcomm k_dst, 8
.lcomm k_text, 8192
.text
.globl keep_test, kt_state_save, kt_state_restore, kt_ctx_save, kt_ctx_load, kt_model_reset

keep_test:
    mov edi, 41                     # PR_SET_THP_DISABLE: order 15 is to count the pages that
    mov esi, 1                      # were used, not what huge ones round them up to
    xor edx, edx
    xor r10d, r10d
    xor r8d, r8d
    mov eax, 157                    # prctl
    syscall
    mov rax, [rip+state_size]
    mov [rip+k_size], rax
    mov qword ptr [rip+state_size], STATE
    mov qword ptr [rip+n_vocab], VOCAB
    mov edi, VOCAB*4
    call alloc
    mov [rip+pe_logits], rax
    call gen_init
    lea rax, [rip+mcx1]             # the sequence of the other fiber lies in slot 0
    mov [rip+mc_at], rax
    mov [rip+fb_mc], rax
    mov qword ptr [rip+fb_most], 2
    mov edi, 1 << 30
    call alloc
    mov [rip+k_in], rax
    mov rbx, rax
1:  xor eax, eax                    # all of stdin
    xor edi, edi
    mov rsi, rbx
    mov edx, 1 << 20
    syscall
    test rax, rax
    js bad
    jz 2f
    add rbx, rax
    jmp 1b
2:  mov [rip+k_end], rbx
    mov rbx, [rip+k_in]             # rbx = the next word

next:
    cmp rbx, [rip+k_end]
    jae 9f
    mov rax, [rbx]
    add rbx, 8
    cmp rax, 1
    je set
    cmp rax, 2
    je switch
    cmp rax, 3
    jne 3f
    call gen_park
    jmp next
3:  cmp rax, 4
    jne 4f
    call park_write
    jmp next
4:  cmp rax, 5
    jne 5f
    call keep_read
    jmp next
5:  cmp rax, 6
    je dump
    cmp rax, 7
    je stop
    cmp rax, 8
    je ident
    cmp rax, 9
    je copies
    cmp rax, 10
    je touched
    cmp rax, 11
    je grams
    cmp rax, 12
    je gramdump
    cmp rax, 13
    je most
    cmp rax, 14
    je quit
    cmp rax, 15
    je memory
    cmp rax, 16
    je runs
    cmp rax, 17
    je begin
    cmp rax, 18
    je used
    cmp rax, 19
    je second
    cmp rax, 20
    je quit
    cmp rax, 21
    je quit
    cmp rax, 22
    je fork
    cmp rax, 23
    je other
    cmp rax, 24
    je further
    cmp rax, 25
    je further_used
bad:
    mov edi, 3
    mov eax, SYS_exit
    syscall
9:  call out_flush
    jmp exit_ok

set:
    mov r12, [rbx]                  # n
    mov r13, [rbx+8]                # tag
    mov rax, [rbx+16]
    mov [rip+pe_pos], rax
    mov [rip+seq_n], r12
    mov [rip+k_state], r13
    lea rax, [r13+1000000]
    mov [rip+k_ctx], rax
    lea rsi, [rbx+24]
    lea rdi, [rip+ck_pos]
    mov ecx, N_CK
    rep movsq
    lea rdi, [rip+ck_age]
    mov ecx, N_CK
    rep movsq
    lea rdi, [rip+seq]
    lea rcx, [r12+1]
    shr rcx, 1
    rep movsq
    mov rbx, rsi
    mov rdi, [rip+pe_logits]
    mov eax, r13d
    mov ecx, VOCAB
    rep stosd
    mov rdi, [rip+ck_mem]
    xor edx, edx
1:  lea rax, [r13+rdx+2000000]      # the state of checkpoint rdx
    mov ecx, STATE/8
    rep stosq
    inc edx
    cmp edx, N_CK
    jb 1b
    jmp next

switch:
    mov rdx, [rbx]
    mov rcx, [rbx+8]
    lea rsi, [rbx+16]
    lea rax, [rdx+1]
    shr rax, 1
    lea rbx, [rsi+rax*8]
    call park_switch
    mov [rip+k_ret], rax
    jmp next

begin:
    mov rdx, [rbx]
    mov rcx, [rbx+8]
    mov rax, [rbx+16]
    mov [rip+max_new], rax
    lea rsi, [rbx+24]
    lea rax, [rdx+1]
    shr rax, 1
    lea rbx, [rsi+rax*8]
    call park_begin
    mov [rip+k_ret], rax
    jmp next

second:
    call twin
    mov rax, [rbx]
    call at_other
    mov [rcx+rdx*8], rax
    mov rax, [rbx+8]
    mov [r15+seq_n], rax
    add rbx, 16
    jmp next
other:
    call twin
    mov qword ptr [rip+fb_cur], 1
    mov qword ptr [rip+fb_state], 1
    jmp next
at_other:                           # -> rcx = fb_state, rdx = the number of the fiber that does not run
    lea rcx, [rip+fb_state]
    mov rdx, [rip+fb_cur]
    xor edx, 1
    ret
twin:                               # -> r15: the twin's variable x lies at r15 + x
    cmp qword ptr [rip+fb_on], 0
    jne 1f
    lea rdi, [rip+__stop_fbss]
    lea rax, [rip+__start_fbss]
    sub rdi, rax
    call alloc
    mov [rip+fb_twin_b], rax
    mov qword ptr [rip+fb_on], 1
1:  mov r15, [rip+fb_twin_b]
    lea rax, [rip+__start_fbss]
    sub r15, rax
    ret

further:
    call twin                       # (sets fb_on)
    mov qword ptr [rip+fb_most], 4
    mov r12d, 2                     # the fiber; its slot is one less
1:  lea rdi, [r12-1]
    lea rax, [rip+fb_at]
    mov [rax+r12*8], rdi
    call seq_slot
    lea rcx, [rip+fb_mc]
    mov [rcx+r12*8-8], rax
    lea rdi, [rip+__stop_fbss]
    lea rax, [rip+__start_fbss]
    sub rdi, rax
    call alloc
    lea rcx, [rip+fb_twin_b]
    mov [rcx+r12*8-8], rax
    lea rcx, [rip+__start_fbss]
    sub rax, rcx
    mov rdx, [rbx+8]
    mov [rax+seq_n], rdx
    mov rdx, [rbx]
    lea rcx, [rip+fb_state]
    mov [rcx+r12*8], rdx
    mov rdx, [rbx+16]
    lea rcx, [rip+run_hw]
    mov [rcx+r12*8], rdx
    add rbx, 24
    inc r12d
    cmp r12d, 4
    jb 1b
    jmp next
further_used:
    mov rax, [rip+run_hw+16]
    call put_rax
    mov rax, [rip+run_hw+24]
    call put_rax
    jmp next

fork:
    call twin
    mov r12, [rbx]                  # n
    mov r13, [rbx+8]                # p
    mov r14, [rbx+16]               # shared
    mov rax, [rbx+24]
    mov [rip+max_new], rax
    add rbx, 32
    mov [r15+seq_n], r12
    lea rdi, [r15+seq]
    mov rsi, rbx
    mov rcx, r12
    rep movsd
    lea rdi, [r15+ck_pos]
    mov rax, -1
    mov ecx, N_CK
    rep stosq
    mov [r15+ck_pos], r13
    mov qword ptr [r15+ck_age], 1
    mov edi, STATE
    call alloc
    mov [r15+ck_mem], rax
    mov edi, 1 << 16                # (the line of the log is made there)
    call alloc
    mov [rip+rbuf], rax
    mov [rip+rb_p], rax
    mov rsi, rbx
    mov rdx, r12
    mov rcx, r14
    lea rax, [r12+1]
    shr rax, 1
    lea rbx, [rbx+rax*8]
    call sv_switch
    mov [rip+k_ret], rax
    jmp next

runs:
    call at_other
    lea rcx, [rip+run_hw]
    mov rax, [rbx+8]
    mov [rcx+rdx*8], rax
    xor edx, 1
    mov rax, [rbx]
    mov [rcx+rdx*8], rax
    add rbx, 16
    xor esi, esi                    # as the other one would when it begins
    mov r10, -1
    call park_need
    jmp next

used:
    mov rax, [rip+fb_cur]
    lea rcx, [rip+run_hw]
    mov rax, [rcx+rax*8]
    call put_rax
    call at_other
    lea rcx, [rip+run_hw]
    mov rax, [rcx+rdx*8]
    call put_rax
    lea rcx, [rip+park_hw]
    xor eax, eax
    xor edx, edx
1:  add rax, [rcx+rdx*8]
    inc edx
    cmp edx, N_PARK+1
    jb 1b
    call put_rax
    mov rax, [rip+park_n+N_PARK*8]
    call put_rax
    jmp next

stop:
    mov rax, [rbx]
    add rbx, 8
    mov [rip+keep_dirty], rax
    call keep_stop
    jmp next

ident:
    mov rax, [rbx]
    add rbx, 8
    mov [rip+gguf_id], rax
    call lossy_id
    lea rsi, [rip+gguf_id]
    mov edx, 8
    call put
    jmp next

most:
    mov rax, [rbx]
    add rbx, 8
    mov [rip+park_most], rax
    jmp next

.equ FULL, 131072                   # KEEP_FULL of zpark.s
quit:
    mov r15, rax
    lea r12, [rip+quits]
1:  mov edi, MAX_CTX*1024
    call alloc
    mov rcx, [r12]
    mov [rcx], rax
    mov rdx, [r12+8]                # its bytes for FULL positions
    mov qword ptr [rax+rdx-8], 1
    mov qword ptr [rax+rdx], 2
    imul rdx, rdx, MAX_CTX/FULL
    mov qword ptr [rax+rdx-8], 3
    add r12, 16
    lea rax, [rip+quits_end]
    cmp r12, rax
    jb 1b
    cmp r15, 20
    je 3f
    cmp r15, 21
    je 5f
    call park_quit
    jmp 4f
5:  mov rdx, [rbx]
    mov rcx, [rbx+8]
    mov rax, [rbx+16]
    mov [rip+max_new], rax
    lea rsi, [rbx+24]
    lea rax, [rdx+1]
    shr rax, 1
    lea rbx, [rsi+rax*8]
    call park_begin
    jmp 4f
3:  call model_swap
    mov esi, 200000
    mov r10, -1
    call park_need
    call model_swap
4:  lea r12, [rip+quits]
2:  mov rcx, [r12]
    mov r13, [rcx]
    mov r14, [r12+8]
    mov rax, [r13+r14-8]
    call put_rax
    mov rax, [r13+r14]
    call put_rax
    imul r14, r14, MAX_CTX/FULL
    mov rax, [r13+r14-8]
    call put_rax
    add r12, 16
    lea rax, [rip+quits_end]
    cmp r12, rax
    jb 2b
    jmp next
.balign 8
quits:
    .irp b, 3*8, 7*8, 11*8, 15*8, 19*8, 23*8, 27*8, 31*8, 35*8, 39*8, 40*8
    .quad st_a+\b, FULL*1024, st_b+\b, FULL*1024, st_p+\b, (FULL/4)*512
    .endr
quits_end:
s_status:   .asciz "/proc/self/status"
.balign 8

memory:
    lea rdi, [rip+s_status]
    xor esi, esi
    mov eax, 2                      # open
    syscall
    test eax, eax
    js bad
    mov edi, eax
    lea rsi, [rip+k_text]
    mov edx, 8192
    xor eax, eax
    syscall
    test rax, rax
    js bad
    mov rdx, rax
    lea rsi, [rip+k_text]
    call put
    jmp next

grams:
    mov rcx, [rbx]
    lea rsi, [rbx+8]
    lea rax, [rcx+1]
    shr rax, 1
    lea rbx, [rsi+rax*8]
    call corp_add
    jmp next
gramdump:
    lea rsi, [rip+corp_n]
    mov edx, 8
    call put
    mov rsi, [rip+corp]
    mov rdx, [rip+corp_n]
    shl rdx, 2
    call put
    mov rsi, [rip+corp_tab]
    mov edx, 4 << 20
    call put
    jmp next

touched:
    .irp p, 0, N_PARK*8
    mov rcx, [rip+park_mem+\p]
    mov eax, [rcx]
    call put_rax
    .endr
    jmp next

# n_park, then of the places 0 .. N_PARK: the lengths, the ages, the prompt ends, the first
# id and the first value of the logits; then of the current sequence: its length, prompt
# end, park_resumed, state, caches, the first value of its logits, what park_switch
# returned, keep_ok; ck_pos, ck_age, the first word of every checkpoint; the ids.
dump:
    lea rsi, [rip+n_park]
    mov edx, 8
    call put
    .irp t, park_n, park_age, parked_pos
    lea rsi, [rip+\t]
    mov edx, (N_PARK+1)*8
    call put
    .endr
    xor r12d, r12d
1:  xor eax, eax
    lea rcx, [rip+park_n]
    cmp qword ptr [rcx+r12*8], 0
    je 2f
    lea rcx, [rip+park_mem]
    mov rcx, [rcx+r12*8]
    mov eax, [rcx]
2:  call put_rax
    inc r12d
    cmp r12d, N_PARK+1
    jb 1b
    xor r12d, r12d
3:  imul rax, r12, VOCAB*4
    add rax, [rip+parked_logits]
    mov eax, [rax]
    call put_rax
    inc r12d
    cmp r12d, N_PARK+1
    jb 3b
    .irp t, seq_n, pe_pos, park_resumed, k_state, k_ctx
    mov rax, [rip+\t]
    call put_rax
    .endr
    mov rax, [rip+pe_logits]
    mov eax, [rax]
    call put_rax
    mov rax, [rip+k_ret]
    call put_rax
    mov rax, [rip+keep_ok]
    call put_rax
    .irp t, ck_pos, ck_age
    lea rsi, [rip+\t]
    mov edx, N_CK*8
    call put
    .endr
    xor r12d, r12d
4:  imul rax, r12, STATE
    add rax, [rip+ck_mem]
    mov rax, [rax+STATE-8]
    call put_rax
    inc r12d
    cmp r12d, N_CK
    jb 4b
    lea rsi, [rip+seq]
    mov rdx, [rip+seq_n]
    inc rdx
    and rdx, -2
    shl rdx, 2
    call put
    jmp next

# state_save lays one behind the other: the state set, the raw indexer keys of the blocks
# 3, 7, .. 39 and 40, the hidden state, the two ids.  Here all of these lie one behind the
# other in the model too, so the saved state must be a copy of one piece of memory.
copies:
    mov rdi, [rip+k_size]
    call alloc
    mov [rip+k_src], rax
    mov [rip+sets], rax
    mov rcx, rax
    add rcx, offset SET_SIZE
    lea rdx, [rip+st_r]
    mov r8d, 3
1:  mov [rdx+r8*8], rcx
    add rcx, 32*128*4
    add r8d, 4
    cmp r8d, 40
    jb 1b
    mov [rdx+40*8], rcx
    add rcx, 32*128*4
    mov [rip+mtp_h], rcx
    mov rdi, [rip+k_size]
    call alloc
    mov [rip+k_dst], rax
    call pattern
    mov rdi, [rip+k_src]
    add rdi, [rip+k_size]
    mov rax, [rdi-16]
    mov [rip+prev1], rax
    mov rax, [rdi-8]
    mov [rip+prev2], rax
    mov rdi, [rip+k_dst]
    call state_save
    call same
    jne 8f
    mov rdi, [rip+k_src]            # and back, over zeros
    mov rcx, [rip+k_size]
    shr rcx, 3
    xor eax, eax
    rep stosq
    mov [rip+prev1], rax
    mov [rip+prev2], rax
    mov rsi, [rip+k_dst]
    call state_restore
    mov rdi, [rip+k_src]
    add rdi, [rip+k_size]
    mov rax, [rip+prev1]
    mov [rdi-16], rax
    mov rax, [rip+prev2]
    mov [rdi-8], rax
    call same
    jne 8f
    call pattern                    # (that the copy was not of zeros)
    call same
    jne 8f
    mov eax, 1
    call put_rax
    jmp next
8:  xor eax, eax
    call put_rax
    jmp next
pattern:                            # k_src gets other numbers in every word
    mov rdi, [rip+k_src]
    mov rcx, [rip+k_size]
    shr rcx, 3
    mov rax, 0x9e3779b97f4a7c15
    mov rdx, rax
1:  mov [rdi], rax
    add rax, rdx
    add rdi, 8
    dec rcx
    jnz 1b
    ret
same:                               # ZF: k_dst = k_src
    mov rsi, [rip+k_src]
    mov rdi, [rip+k_dst]
    mov rcx, [rip+k_size]
    shr rcx, 3
    repe cmpsq
    ret

put_rax:                            # rax to stderr
    push rax
    mov rsi, rsp
    mov edx, 8
    call put
    pop rax
    ret
put:                                # rdx bytes at rsi to stderr
    test rdx, rdx
    jz 2f
    mov eax, SYS_write
    mov edi, 2
    syscall
    test rax, rax
    jle bad
    add rsi, rax
    sub rdx, rax
    jmp put
2:  ret

# The stand-ins for the model.
kt_state_save:                      # to rdi, STATE bytes
    mov rax, [rip+k_state]
    mov ecx, STATE/8
    rep stosq
    ret
kt_state_restore:                   # from rsi: every word must be the same number
    mov rax, [rsi]
    xor ecx, ecx
1:  cmp [rsi+rcx*8], rax
    jne bad
    inc ecx
    cmp ecx, STATE/8
    jb 1b
    mov [rip+k_state], rax
    ret
kt_bytes:                           # -> rcx = the bytes ctx_save packs for rdx positions
    lea rcx, [rdx+3]
    shr rcx, 2
    shl rcx, 9
    mov rax, rdx
    shl rax, 11
    add rcx, rax
    imul rcx, rcx, 11
    ret
kt_ctx_save:                        # to rdi: the first and the last word of them, or one a page
    call kt_bytes
    mov rax, [rip+k_ctx]
    mov [rdi], rax
    mov [rdi+rcx-8], rax
    cmp qword ptr [rip+park_most], 0
    je 2f
    add rcx, rdi
1:  mov [rdi], rax
    add rdi, 4096
    cmp rdi, rcx
    jb 1b
2:  ret
kt_ctx_load:
    call kt_bytes
    mov rax, [rsi]
    cmp [rsi+rcx-8], rax
    jne bad
    mov [rip+k_ctx], rax
    cmp qword ptr [rip+park_most], 0
    je 2f
    add rcx, rsi
1:  cmp [rsi], rax                  # (none of its pages was given back)
    jne bad
    add rsi, 4096
    cmp rsi, rcx
    jb 1b
2:  ret
kt_model_reset:
    mov qword ptr [rip+k_state], 0
    mov qword ptr [rip+k_ctx], 0
    ret
