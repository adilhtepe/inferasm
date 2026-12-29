# AArch64.  Written by tools/a64/port.py from src/gen.s: a change belongs there, or
# in tools/a64/hand/ (docs/arm64.md).  The registers have the names of a64/defs.inc.
#
# Sequence state, prompt feeding and the sampler.
.include "defs.inc"

.equ TOPK_MAX, 256
.equ N_CK, 16                       // state checkpoints kept
.equ PARK_MIN, 256                  // a sequence is kept when a prompt would overwrite this many
# of its tokens or more (keeping costs a second or two, as
# much as processing 100 tokens)
.equ PK_IDS, 0                      // a kept sequence: its ids,
.equ PK_CKPOS, MAX_CTX*4            // its checkpoint tables,
.equ PK_CKAGE, PK_CKPOS + N_CK*8
.equ PK_STATE, PK_CKAGE + N_CK*8    // its committed state; then (pk_ck) the N_CK checkpoints
# and (pk_ctx) the caches indexed by position
.equ CK_STEP, 256                   // one every so many tokens while a prompt is fed
.equ CK_KEEP, 1                     // the most recent checkpoints, which always stay (ck_victim)
.equ CK_KEEPEND, 6                  // and the ends of the most recent prompts (ck_end)
.equ CK_PIN, 62                     // bit of a checkpoint's age: pinned, it does not give way (ck_pin)
.equ CK_END, 61                     // bit of a checkpoint's age: taken at the end of a prompt
.equ CK_MARKS, (1 << CK_PIN) | (1 << CK_END)
.equ PIN_NEAR, 1024                 // a pin this close before a new one serves both
.equ POL_SIZE, 24                   // bytes of a profile of policy_auto

.section fdata,"aw",@progbits       // per fiber, see fiber.s: the settings of a request
.balign 8
.globl smp_temp, smp_top_p, smp_min_p, smp_top_k, rng
smp_temp:
    .float 1.0                      // <= 0: greedy
smp_top_p:
    .float 0.95
smp_min_p:
    .float 0.0
smp_top_k:
    .long 20                        // 1 .. 256; other values mean 256
rng:
    .quad 0x9e3779b97f4a7c15
spec_on:
    .quad 1                         // speculative decoding with the MTP block
.globl ban_id, jc_on, jc_end1, jc_end2, jc_spec, jc_reset, jc_tok, tg_reset, tg_forced
ban_id:
    .quad -1                        // a token sample never gives, or -1
jc_on:
    .quad 0                         // the tokens sample gives form one JSON object (see jc_step)
jc_end1:
    .quad -1                        // the tokens that end an answer: allowed when the object is complete
jc_end2:
    .quad -1
jc_spec:
    .quad -1                        // ids from here on are special tokens: never part of the object
.globl sp_depth, sp_chain
sp_depth:
    .quad 3                         // most drafts per round (1 .. 3; -s 4: 4; -s auto: up to 8)
sp_chain:
    .float 0.95                     // a further draft only after one at least this probable
# (-s gain: gn_cp, the mark of a round that follows an earlier place)
sp_min:
    .float 0.55                     // a first draft below this probability is dropped
sp_min2:
    .float 0.45                     // a further draft below this probability is left out
sp_low:
    .float 0.40                     // running acceptance below this pauses drafting
sp_ema:
    .float 0.8                      // running share of rounds whose first draft was right
sp_hi:
    .float 0.80                     // a third and later draft only from this share on
sp_retry:
    .float 2.0                      // after a round that was not all accepted: a further draft only
# after one at least this probable (above 1: none, D42)
# (-s gain: gn_q, the share of the chain so far)
.globl sp_mode, sp_low
sp_mode:
    .long 0                         // 1: the values above follow sp_ema round by round (-s auto, D81)
# 2: the rule behind policy_auto decides the drafts (-s gain, D84)
sp_copy:
    .long 4                         // drafts of a new copy

.section .rodata
.balign 4
g_one:
    .float 1.0
g_09:
    .float 0.9
g_01:
    .float 0.1
g_06:
    .float 0.6
g_2m24:
    .float 5.9604644775390625e-8

.bss
.section fbss,"aw",@nobits          // per fiber, see fiber.s
.balign 64
.globl tg_on, tg_min, tg_par, tg_tab, tg_nt, tg_np, tg_nn
tg_on:
    .space 8                        // tool calls are sampled under the grammar (tg_feed)
tg_min:
    .space 8                        // the answer must have a call (tool_choice required or named)
tg_par:
    .space 8                        // further calls may follow the first
tg_tab:
    .space 8                        // the table of the tools (defs.inc, TG_*), allocated per fiber
tg_nt:
    .space 8                        // tools, parameters and bytes of names in it
tg_np:
    .space 8
tg_nn:
    .space 8
.balign 8
tg_st:
    .space TS_SIZE                  // the reader of the answer so far
tg_tmp:
    .space TS_SIZE                  // a copy to try a token on
.section tabvars,"aw",@nobits       // after .bss: nothing there moves
tg_fs:
    .space 32                       // tg_first: the bytes the reader takes next
tg_fs_on:
    .space 8                        // sample_from asks tg_fs first
tok_fb:
    .space 8                        // -> the first byte of every token
.globl smp_plain
smp_plain:
    .space 8                        // -G: the sampler asks about every token, one by one (for tests)
.section fbss,"aw",@nobits
.balign 8
pend_x:
    .space 8                        // a sampled token that is not processed yet, or -1
.balign 8
oq:
    .space 16*4                     // accepted, processed tokens to hand out
.balign 8
oq_n:
    .space 8
.balign 8
sp_rng:
    .space 8                        // copy of the random state for drawing drafts
.balign 8
sp_p:
    .space 8
.balign 8
sp_cool:
    .space 8                        // tokens left of a pause without drafts
.balign 8
sp_ok:
    .space 8                        // the last round accepted all its drafts
.balign 8
oq_i:
    .space 8
.balign 8
seq:
    .space (MAX_CTX+16)*4           // ids of the committed tokens
.balign 8
seq_n:
    .space 8
.balign 8
cur_logits:
    .space 8                        // logits after the last committed token, or 0
.balign 8
ck_pos:
    .space N_CK*8                   // position of every checkpoint, -1 = unused
.balign 8
ck_age:
    .space N_CK*8                   // counter value when it was taken
.balign 8
ck_mem:
    .space 8                        // N_CK saved states
.balign 8
park_resumed:
    .space 8                        // length of the kept sequence the last park_switch went back to, or 0
.balign 8
ng_tab:
    .space 8                        // copy drafts: the table, hash of 4 tokens -> index after their last
# occurrence, 1 << NG_BITS numbers of 4 bytes (gen_own in zzhook.s)
    .space 4088                     // (whole pages, as when the table lay here: what follows stays
# where it was within its page)
.balign 8
ng_done:
    .space 8                        // the sequence is in ng_tab up to here
.balign 8
cp_src:
    .space 8                        // a copy is running: index of the token the next one must equal; -1 = none
.balign 8
cp_len:
    .space 8                        // drafts of its last round
.balign 8
cp_base:
    .space 8                        // index the drafts of this round were copied from
.balign 8
cp_round:
    .space 8                        // the drafts of this round are copies
.balign 8
cp_corp:
    .space 8                        // the running copy reads there, not in the sequence
.balign 8
ext_ids:
    .space 64*4                     // tokens the caller expects next (chat.s: the frame of a tool call)
.balign 8
ext_n:
    .space 8                        // their number; taken once by gen_next
.balign 8
ext_round:
    .space 8                        // the drafts of this round are of that kind
.balign 8
feed_hook:
    .space 8                        // called before every batch of gen_feed, see there
.balign 8
jc_st:
    .space 56                       // state of the JSON reader after the tokens sampled so far
.balign 8
jc_chk:
    .space 8                        // sample_from asks jc_ok about every token it would take
gn_at:
    .space 8                        // -s gain: seq_n where the round after a checked round that held
# starts, or -1 (none: gen_begin sets that)
gn_from:
    .space 8                        // -s gain: seq_n at the start of the checked round
gn_run:
    .space 8                        // -s gain: tokens the copy has held for
gn_pl:
    .space 8                        // -s gain: the place (in the sequence) of the next round's first draft if the copy
# goes on
gn_k:
    .space 8                        // -s gain: drafts that followed the place before the chain left it
gn_d:
    .space 8                        // -s gain: of 256: the doubt in copy rounds (of the sequence) without draft steps
# (kept from request to request: it is what the copies so far were worth)
short_head:
    .space 4
runner_id:
    .space 4
runner_next:
    .space 4
pending_pair:
    .space 4
    .space 4096-64                  // (a page with them: what stands behind moves by a page, D84)
.bss
.balign 64
.globl seq, seq_n, cur_logits, spec_on, sp_drafts, sp_accepts
.lcomm sp_drafts, 8                 // drafts made, drafts accepted (since the program started)
.lcomm sp_accepts, 8
.lcomm ck_clock, 8
.lcomm park_was1, 5*8               // (the tables of the kept sequences lay here; they are in
.lcomm park_was2, 5*8               // zpark.s since there can be N_PARK of them, and these bytes
.lcomm park_was3, 5*8               // keep the variables behind them in their place)
.lcomm pk_ck, 8                     // offsets in a kept sequence, see PK_STATE
.lcomm pk_ctx, 8
.globl park_resumed, keep_path, keep_secs, keep_dirty, keep_idle, keep_ok, keep_poll
.lcomm keep_secs, 8                 // -K: the file is also written when the server was idle that long, 0 = not
.lcomm keep_dirty, 8                // a request ran since the file was written
.lcomm keep_idle, 8                 // this writing is one of an idle server: it gives way to a connection
.lcomm keep_ok, 8                   // the last keep_write wrote the file
.lcomm keep_abort, 8                // it gave way
.lcomm keep_poll, 8                 // routine that says whether a connection waits (rax != 0)
.lcomm keep_path, 8                 // -k: file the kept sequences are written to at the end, or 0
.lcomm keep_fd, 8
.lcomm keep_tmp, 1024
.equ CORP_BITS, 20
.lcomm corp, 8                      // the tokens generated so far, in all conversations (1 << CORP_BITS of them, then
.lcomm corp_n, 8                    // from the start again), and how many
.lcomm corp_tab, 8                  // hash of 4 tokens -> index after their last occurrence there
.globl ext_ids, ext_n
.globl feed_hook
.lcomm jc_tmp, 56                   // and a copy to try a token on
.lcomm cand_l, TOPK_MAX*4
.lcomm cand_i, TOPK_MAX*4
.lcomm cand_p, TOPK_MAX*4

.text
.globl gen_reset, gen_feed, sample, gen_init, ck_take, ck_pin, ck_end, gen_rewind, gen_begin, gen_next, park_switch
.globl keep_write, keep_read, gen_init2, gen_park
.globl ng_tab                       // zzhook.s
.globl pend_x, corp_add             // zzwhole.s
.globl oq, oq_n, oq_i, CK_STEP      // zzwith.s
.globl park_load, park_fill, keep_head, keep_io, keep_seq, parked_logits, PK_CKPOS, CK_MARKS // zpark.s
.globl pk_ctx, ck_pos, ck_age, ck_mem, N_CK, PARK_MIN // zserve.s

# Allocate the checkpoint memory.  Call once, after model_init.
# In-memory prompt logits per parking slot, never serialized (their positions: parked_pos
# in zpark.s; one slot more than N_PARK for park_leave).
.lcomm park_was4, 4*8
.lcomm parked_logits, 8
gen_init:
    PUSH x30
    adrp t1, n_vocab
    ldr t0, [t1, :lo12:n_vocab]
    mov t2, #(N_PARK*4+4)
    mul rdi, t0, t2
    bl alloc
    adrp t0, parked_logits
    str rax, [t0, :lo12:parked_logits]
    adrp t0, state_size
    ldr rdi, [t0, :lo12:state_size]
    lsl rdi, rdi, #4
    bl alloc
    adrp t0, ck_mem
    str rax, [t0, :lo12:ck_mem]
    mov edi, #((1 << CORP_BITS)*4+64)
    bl alloc
    adrp t0, corp
    str rax, [t0, :lo12:corp]
    mov edi, #((1 << CORP_BITS)*4)
    bl alloc
    adrp t0, corp_tab
    str rax, [t0, :lo12:corp_tab]
    adrp t0, state_size             // memory of the kept sequences (used as they grow)
    ldr rax, [t0, :lo12:state_size]
    add rax, rax, #1048576
    add rax, rax, #256
    adrp t0, pk_ck
    str rax, [t0, :lo12:pk_ck]
    adrp t0, state_size
    ldr rcx, [t0, :lo12:state_size]
    lsl rcx, rcx, #4
    add rax, rax, rcx
    adrp t0, pk_ctx
    str rax, [t0, :lo12:pk_ctx]
    PUSH rbx
    mov ebx, #0
1:  adrp t0, pk_ctx
    ldr rdi, [t0, :lo12:pk_ctx]
    LA t1, ctx_size
    ldr t0, [t1]
    add rdi, rdi, t0
    bl park_alloc                   // (zpark.s) alloc for the places that -c allows
    LA rcx, park_mem
    str rax, [rcx, rbx, lsl #3]
    add ebx, ebx, #1
    cmp ebx, #(N_PARK+1)
    b.lo 1b
    POP rbx
# fall through
# The same for the second fiber (fiber.s), with its statics in place: its checkpoints.
    b .Lgen_init2_in
gen_init2:
    PUSH x30
.Lgen_init2_in:
    adrp t0, state_size
    ldr rdi, [t0, :lo12:state_size]
    lsl rdi, rdi, #4
    bl gen_own                      // alloc, and the table of the copy drafts (zzhook.s)
    adrp t0, ck_mem
    str rax, [t0, :lo12:ck_mem]
    b .Lgen_reset_in

# The end of a request of the second fiber: its sequence goes to the kept ones, where a
# later request finds it whichever fiber takes it, and the fiber has none.
# Clobbers all caller-saved registers.
gen_park:
    PUSH x30
    adrp t1, seq_n
    ldr t0, [t1, :lo12:seq_n]
    cmp t0, #PARK_MIN
    b.lo 1f
    mov rdi, #-1
    bl park_keep                    // (zpark.s)
1:  b .Lgen_reset_in

# Forget the sequence and its checkpoints.  Clobbers rax, rcx, rdi.
gen_reset:
    PUSH x30
.Lgen_reset_in:
    adrp t0, pe_pos
    str xzr, [t0, :lo12:pe_pos]
    bl model_reset
    adrp t0, ng_done
    str xzr, [t0, :lo12:ng_done]
    adrp t0, seq_n
    str xzr, [t0, :lo12:seq_n]
    adrp t0, cur_logits
    str xzr, [t0, :lo12:cur_logits]
    LA rdi, ck_pos
    mov rax, #-1
    mov ecx, #N_CK
    REP_STOSQ
    POP x30
    ret

# Save the committed state as a checkpoint at the current position: in the slot of this
# position (which keeps its pin), else a free one, else the one chosen by ck_victim.
# Clobbers all caller-saved registers (state_save).
ck_take:
    PUSH x30
    LA rsi, ck_pos
    LA rdi, ck_age
    adrp t0, seq_n
    ldr rax, [t0, :lo12:seq_n]
    mov r8d, #0                     // the pin of a checkpoint taken again in its place
    mov ecx, #0
1:  ldr t0, [rsi, rcx, lsl #3]
    cmp t0, rax
    b.eq 30f
    add ecx, ecx, #1
    cmp ecx, #N_CK
    b.lo 1b
    mov ecx, #0
2:  ldr t0, [rsi, rcx, lsl #3]
    cmn t0, #1
    b.eq 3f
    add ecx, ecx, #1
    cmp ecx, #N_CK
    b.lo 2b
    bl ck_victim
    mov r8d, #0
    b 3f
30: ldr r8, [rdi, rcx, lsl #3]
    lsr r8, r8, #CK_PIN
    and r8d, r8d, #1
    lsl r8, r8, #CK_PIN
3:  str rax, [rsi, rcx, lsl #3]
    adrp t0, ck_clock
    ldr rax, [t0, :lo12:ck_clock]
    add rax, rax, #1
    adrp t0, ck_clock
    str rax, [t0, :lo12:ck_clock]
    orr rax, rax, r8
    str rax, [rdi, rcx, lsl #3]
    adrp t0, state_size
    ldr rdi, [t0, :lo12:state_size]
    mul rdi, rdi, rcx
    adrp t1, ck_mem
    ldr t0, [t1, :lo12:ck_mem]
    add rdi, rdi, t0
    POP x30
    b state_save

# The checkpoint that gives way when all are in use -> ecx.  The CK_KEEP most recent ones
# stay, and the ends of the CK_KEEPEND most recent prompts: the next request most likely
# continues the last one, or parts at the end of an earlier turn (an agent framework
# that goes back a few turns, D52).  Of the others, the one whose loss leaves the
# smallest gap between the checkpoints before and after it: so the checkpoints spread
# over the whole sequence, and
# a new conversation that begins like an earlier long one (the same system prompt and
# tools) goes back to a checkpoint near the end of what they share, where dropping the
# oldest kept only the last 4,000 tokens of a long prompt (D49).  The latest checkpoint
# by position always stays, and so does a pinned one (ck_pin).  rsi = ck_pos, rdi =
# ck_age, all slots in use.
# Clobbers rdx, r8.
ck_victim:
    PUSH rbx
    PUSH r9
    PUSH r10
    PUSH r11
    PUSH r12
    PUSH r13
    mov r12, #-1                    // smallest gap so far
    mov edx, #0                     // its slot
    mov ecx, #0
1:  ldr r8, [rdi, rcx, lsl #3]      // newer checkpoints than this one, and newer prompt ends
                                    // (a pinned one stays, and is not counted)
    tbnz r8, #62, 8f
    and r8, r8, #0xdfffffffffffffff
    mov r9d, #0
    mov r13d, #0
    mov ebx, #0
2:  ldr r10, [rdi, rbx, lsl #3]
    tbnz r10, #62, 3f
    mov r11, r10
    and r11, r11, #0xdfffffffffffffff
    cmp r11, r8
    b.ls 3f
    add r9, r9, #1
    tbz r10, #61, 3f
    add r13, r13, #1
3:  add ebx, ebx, #1
    cmp ebx, #N_CK
    b.lo 2b
    cmp r9, #CK_KEEP
    b.lo 8f
    ldr t0, [rdi, rcx, lsl #3]
    tbz t0, #61, 31f
    cmp r13, #CK_KEEPEND
    b.lo 8f
31: ldr r8, [rsi, rcx, lsl #3]      // its neighbours by position
    mov r10d, #0                    // before it (or the start)
    mov r11, #-1                    // after it (or none)
    mov ebx, #0
4:  ldr r9, [rsi, rbx, lsl #3]
    cmp r9, r8
    b.hs 5f
    cmp r9, r10
    csel r10, r9, r10, hi
    b 6f
5:  b.eq 6f
    cmp r9, r11
    csel r11, r9, r11, lo
6:  add ebx, ebx, #1
    cmp ebx, #N_CK
    b.lo 4b
    cmn r11, #1
    b.eq 8f
    sub r11, r11, r10
    cmp r11, r12
    b.hs 8f
    mov r12, r11
    mov edx, ecx
8:  add ecx, ecx, #1
    cmp ecx, #N_CK
    b.lo 1b
    mov ecx, edx
    POP r13
    POP r12
    POP r11
    POP r10
    POP r9
    POP rbx
    ret

# ck_take, the checkpoint marked as the end of a prompt (ck_victim keeps the last
# CK_KEEPEND of them).  Clobbers all caller-saved registers.
ck_end:
    PUSH x30
    bl ck_take
    LA rsi, ck_pos
    LA rdi, ck_age
    adrp t0, seq_n
    ldr rax, [t0, :lo12:seq_n]
    mov ecx, #0
1:  ldr t0, [rsi, rcx, lsl #3]
    cmp t0, rax
    b.eq 2f
    add ecx, ecx, #1
    cmp ecx, #N_CK
    b.lo 1b
    POP x30
    ret
2:  ldr t0, [rdi, rcx, lsl #3]
    orr t0, t0, #(1 << CK_END)
    str t0, [rdi, rcx, lsl #3]
    POP x30
    ret

# Pin the checkpoint at the current position, which ck_take has just saved: ck_victim
# passes over it.  The server pins a point a little before where a new conversation parts
# from the one it shares its beginning with (the same system prompt and tools, then
# something of its own), so that the next new conversation goes back there instead of to
# a checkpoint thousands of tokens before it (D50).  One pin per sequence: a pin at or
# before this position and less than PIN_NEAR tokens before it stays, as it serves
# both; else it is let go.  Clobbers rax, rcx, rdx, rsi, rdi.
ck_pin:
    LA rsi, ck_pos
    LA rdi, ck_age
    adrp t0, seq_n
    ldr rax, [t0, :lo12:seq_n]
    mov ecx, #0
1:  ldr t0, [rdi, rcx, lsl #3]
    tbz t0, #62, 2f
    mov rdx, rax
    ldr t0, [rsi, rcx, lsl #3]
    sub rdx, rdx, t0
    cmp rdx, #PIN_NEAR              // unsigned: the pin is at or before here, and near
    b.lo 9f
    ldr t0, [rdi, rcx, lsl #3]
    and t0, t0, #0xbfffffffffffffff
    str t0, [rdi, rcx, lsl #3]
2:  add ecx, ecx, #1
    cmp ecx, #N_CK
    b.lo 1b
    mov ecx, #0
3:  ldr t0, [rsi, rcx, lsl #3]
    cmp t0, rax
    b.eq 4f
    add ecx, ecx, #1
    cmp ecx, #N_CK
    b.lo 3b
    ret
4:  ldr t0, [rdi, rcx, lsl #3]
    orr t0, t0, #(1 << CK_PIN)
    str t0, [rdi, rcx, lsl #3]
9:  ret

# Go back to the latest checkpoint at or before position rdi; later checkpoints are
# dropped.  Without one the sequence is reset.  Returns rax = the new length of the
# sequence.  Clobbers all caller-saved registers.
gen_rewind:
    PUSH x30
    LA rsi, ck_pos
    mov rax, #-1                    // best position
    mov edx, #0
    mov ecx, #0
1:  ldr r8, [rsi, rcx, lsl #3]
    cmn r8, #1
    b.eq 3f
    cmp r8, rdi
    b.ls 2f
    mov t0, #-1                     // beyond the point where the sequences part
    str t0, [rsi, rcx, lsl #3]
    b 3f
2:  cmn rax, #1
    b.eq 21f
    cmp r8, rax
    b.ls 3f
21: mov rax, r8
    mov edx, ecx
3:  add ecx, ecx, #1
    cmp ecx, #N_CK
    b.lo 1b
    cmn rax, #1
    b.ne 4f
    bl gen_reset
    mov eax, #0
    POP x30
    ret
4:  PUSH rax
    adrp t0, state_size
    ldr rsi, [t0, :lo12:state_size]
    mul rsi, rsi, rdx
    adrp t1, ck_mem
    ldr t0, [t1, :lo12:ck_mem]
    add rsi, rsi, t0
    bl state_restore
    POP rax
    adrp t0, seq_n
    str rax, [t0, :lo12:seq_n]
    adrp t0, n_past
    str rax, [t0, :lo12:n_past]
    adrp t0, cur_logits
    str xzr, [t0, :lo12:cur_logits]
    adrp t0, ng_done                // see ng_sync
    str xzr, [t0, :lo12:ng_done]
    POP x30
    ret

# ---- kept sequences ----
# A server that talks to several conversations in turn would process each prompt from the
# start again, because a prompt that does not continue the current sequence overwrites it.
# So up to n_park sequences (-c, zpark.s) are kept besides the current one, each with its
# ids, its committed state, its checkpoints and its part of the caches indexed by position:
# a copy of everything, and going back to it is a copy back, so the model computes exactly
# what it would have computed had the sequence never been left.

# Before a prompt is matched against the current sequence.  rsi = its ids, rdx = their
# number, rcx = the length of the part it shares with the current sequence.  If a kept
# sequence shares more, that one becomes the current sequence: -> rax = 1, and the caller
# matches again.  The current sequence is kept first when the prompt (or the sequence
# coming back) would overwrite PARK_MIN of its tokens or more; which kept one gives way,
# park_keep in zpark.s says.  -> rax = 0: the current sequence stays.  Clobbers all
# caller-saved registers.
park_switch:
    PUSH x30
    PUSH rbx
    PUSH r12
    PUSH r13
    mov r12, rcx
    adrp t0, park_resumed
    str xzr, [t0, :lo12:park_resumed]
    mov rbx, #-1                    // the kept sequence with the longest common part
    mov r13d, #0
    mov r8d, #0
1:  LA r9, park_n
    ldr r10, [r9, r8, lsl #3]
    cbz r10, 3f
    cmp r10, rdx
    csel r10, rdx, r10, hi
    LA r9, park_mem
    ldr r9, [r9, r8, lsl #3]
    mov r11d, #0
2:  cmp r11, r10
    b.hs 21f
    ldr edi, [rsi, r11, lsl #2]
    ldr t0w, [r9, r11, lsl #2]
    cmp edi, t0w
    b.ne 21f
    add r11, r11, #1
    b 2b
21: cmp r11, r13
    b.ls 3f
# Full continuation can use committed state. For a short shared prefix
# require a reachable checkpoint before copying a parked conversation.
    cmp r11, #1024
    b.hs .Lpark_usable
    LA rax, park_n
    ldr t0, [rax, r8, lsl #3]
    cmp r11, t0
    b.eq .Lpark_usable
    LA rax, parked_pos
    ldr t0, [rax, r8, lsl #3]
    cmp r11, t0
    b.eq .Lpark_usable
    mov ecx, #0
.Lpark_ck:
    add t0, r9, rcx, lsl #3
    add t1, t0, #1048576
    ldr rax, [t1]
    cmp rax, rdx
    b.hs .Lpark_next
    cmp rax, r11
    b.ls .Lpark_usable
.Lpark_next:
    add ecx, ecx, #1
    cmp ecx, #N_CK
    b.lo .Lpark_ck
    b 3f
.Lpark_usable:
    mov r13, r11
    mov rbx, r8
3:  add r8, r8, #1
    cmp r8, #N_PARK
    b.lo 1b
    cmp r13, r12
    b.hi 4f
    mov rbx, #-1                    // none shares more: the current sequence stays
4:  adrp t0, seq_n
    ldr rax, [t0, :lo12:seq_n]
    sub rax, rax, r12
    cmp rax, #PARK_MIN
    b.lo 5f
    mov rdi, rbx
    bl park_leave                   // (zpark.s) may change rbx: the sequence coming back moves
5:  mov eax, #0
    cmn rbx, #1
    b.eq 6f
    mov rdi, rbx
    bl park_back                    // (zpark.s) park_load, with room for it
    mov eax, #1
6:  POP r13
    POP r12
    POP rbx
    POP x30
    ret

# Not called any more: the choice of the place is made by park_keep in zpark.s, which goes
# on in park_fill.  The instructions up to .Lpark_fill stay so that those behind them do.
# (They kept the current sequence in a free place, else in the oldest one, never in place rdi.)
park_save:
    PUSH rbx
    PUSH r12
    PUSH r13
    mov r12, rdi
    mov rbx, #-1
    mov r8, #-1
    mov ecx, #0
1:  cmp rcx, r12
    b.eq 3f
    LA rax, park_n
    ldr t0, [rax, rcx, lsl #3]
    cbnz t0, 2f
    mov rbx, rcx
    b 4f
2:  LA rax, park_age
    ldr rdx, [rax, rcx, lsl #3]
    cmp rdx, r8
    b.hs 3f
    mov r8, rdx
    mov rbx, rcx
3:  add rcx, rcx, #1
    cmp rcx, #N_PARK
    b.lo 1b
4:
.Lpark_fill:
    cmp rbx, #N_PARK                // extra slot only used for disk snapshots
    b.hs .Lskip_pe_save
    adrp t0, pe_pos
    ldr rax, [t0, :lo12:pe_pos]
    LA rcx, parked_pos
    str rax, [rcx, rbx, lsl #3]
    cbz rax, .Lskip_pe_save
    adrp t0, n_vocab
    ldr rcx, [t0, :lo12:n_vocab]
    adrp t0, pe_logits
    ldr rsi, [t0, :lo12:pe_logits]
    lsl rdi, rbx, #2
    mul rdi, rdi, rcx
    adrp t1, parked_logits
    ldr t0, [t1, :lo12:parked_logits]
    add rdi, rdi, t0
    REP_MOVSD
.Lskip_pe_save:
    LA rax, park_mem
    ldr r13, [rax, rbx, lsl #3]
    LA rsi, seq
    mov rdi, r13
    adrp t0, seq_n
    ldr rcx, [t0, :lo12:seq_n]
    REP_MOVSD
    LA rsi, ck_pos
    add rdi, r13, #1048576
    mov ecx, #N_CK
    REP_MOVSQ
    LA rsi, ck_age
    add rdi, r13, #1048576
    add rdi, rdi, #128
    mov ecx, #N_CK
    REP_MOVSQ
    add rdi, r13, #1048576
    add rdi, rdi, #256
    bl state_save
    mov r12d, #0                    // the checkpoints in use
5:  LA rax, ck_pos
    ldr t0, [rax, r12, lsl #3]
    cmn t0, #1
    b.eq 6f
    adrp t0, state_size
    ldr rcx, [t0, :lo12:state_size]
    mov rsi, rcx
    mul rsi, rsi, r12
    mov rdi, rsi
    adrp t1, ck_mem
    ldr t0, [t1, :lo12:ck_mem]
    add rsi, rsi, t0
    add rdi, rdi, r13
    adrp t1, pk_ck
    ldr t0, [t1, :lo12:pk_ck]
    add rdi, rdi, t0
    bl par_copy
6:  add r12, r12, #1
    cmp r12, #N_CK
    b.lo 5b
    mov rdi, r13
    adrp t1, pk_ctx
    ldr t0, [t1, :lo12:pk_ctx]
    add rdi, rdi, t0
    adrp t0, seq_n
    ldr rdx, [t0, :lo12:seq_n]
    bl ctx_save
    adrp t0, seq_n
    ldr rax, [t0, :lo12:seq_n]
    LA rcx, park_n
    str rax, [rcx, rbx, lsl #3]
    adrp t0, ck_clock
    ldr rax, [t0, :lo12:ck_clock]
    add rax, rax, #1
    adrp t0, ck_clock
    str rax, [t0, :lo12:ck_clock]
    LA rcx, park_age
    str rax, [rcx, rbx, lsl #3]
    POP r13
    POP r12
    POP rbx
    POP x30
    ret

# A copy of the current sequence in place rdi, whatever was there.
# Clobbers all caller-saved registers.
park_fill:
    PUSH x30
    PUSH rbx
    PUSH r12
    PUSH r13
    mov rbx, rdi
    b .Lpark_fill

# The kept sequence in place rdi becomes the current one; its place is free afterwards.
# The logits of its end come back when they were kept with it (parked_pos).
# Clobbers all caller-saved registers.
park_load:
    PUSH x30
    PUSH rbx
    PUSH r12
    PUSH r13
    PUSH r14
    mov rbx, rdi
    LA rax, park_mem
    ldr r13, [rax, rbx, lsl #3]
    LA rax, park_n
    ldr r12, [rax, rbx, lsl #3]
    mov rsi, r13
    LA rdi, seq
    mov rcx, r12
    REP_MOVSD
    add rsi, r13, #1048576
    LA rdi, ck_pos
    mov ecx, #N_CK
    REP_MOVSQ
    add rsi, r13, #1048576
    add rsi, rsi, #128
    LA rdi, ck_age
    mov ecx, #N_CK
    REP_MOVSQ
    add rsi, r13, #1048576
    add rsi, rsi, #256
    bl state_restore
    mov r14d, #0
1:  LA rax, ck_pos
    ldr t0, [rax, r14, lsl #3]
    cmn t0, #1
    b.eq 2f
    adrp t0, state_size
    ldr rcx, [t0, :lo12:state_size]
    mov rdi, rcx
    mul rdi, rdi, r14
    mov rsi, rdi
    adrp t1, ck_mem
    ldr t0, [t1, :lo12:ck_mem]
    add rdi, rdi, t0
    add rsi, rsi, r13
    adrp t1, pk_ck
    ldr t0, [t1, :lo12:pk_ck]
    add rsi, rsi, t0
    bl par_copy
2:  add r14, r14, #1
    cmp r14, #N_CK
    b.lo 1b
    mov rsi, r13
    adrp t1, pk_ctx
    ldr t0, [t1, :lo12:pk_ctx]
    add rsi, rsi, t0
    mov rdx, r12
    bl ctx_load
    adrp t0, seq_n
    str r12, [t0, :lo12:seq_n]
    adrp t0, n_past
    str r12, [t0, :lo12:n_past]
    adrp t0, park_resumed
    str r12, [t0, :lo12:park_resumed]
    LA rcx, parked_pos
    ldr rax, [rcx, rbx, lsl #3]
    adrp t0, pe_pos
    str rax, [t0, :lo12:pe_pos]
    cbz rax, .Lskip_pe_load
    adrp t0, n_vocab
    ldr rcx, [t0, :lo12:n_vocab]
    adrp t0, pe_logits
    ldr rdi, [t0, :lo12:pe_logits]
    lsl rsi, rbx, #2
    mul rsi, rsi, rcx
    adrp t1, parked_logits
    ldr t0, [t1, :lo12:parked_logits]
    add rsi, rsi, t0
    REP_MOVSD
.Lskip_pe_load:
    adrp t0, cur_logits
    str xzr, [t0, :lo12:cur_logits]
    adrp t0, ng_done                // see ng_sync
    str xzr, [t0, :lo12:ng_done]
    LA rax, park_n
    str xzr, [rax, rbx, lsl #3]
    POP r14
    POP r13
    POP r12
    POP rbx
    POP x30
    ret

# ---- the kept sequences in a file ----
# With -k <file> the server writes its sequences (the current one and the kept ones) to
# that file when it is told to end, and reads them at the next start, so that a restart
# does not make every conversation process its prompt again.  The file starts with what
# the copies depend on (KEEP_VER, the sizes of the layout, an id of the model files);
# when one of them differs the file is not used.  Then per sequence: its length, its ids,
# the checkpoint tables and the committed state, the checkpoints in use, the caches of
# its positions, each as it lies in memory (see PK_IDS).
.equ KEEP_VER, 1                    // to be raised when a state means something else than before
.equ KEEP_CTX, 98304                // header fields 16 and 40: the context limit and the bytes of the
.equ KEEP_CTXB, 11*(2*KEEP_CTX*1024 + (KEEP_CTX/4)*512) // caches at that limit when the format was made
.section .rodata
keep_magic:
    .ascii "q4kept01"
keep_sfx:
    .asciz ".tmp"
    NAMED keep_m1, "inferasm: kept "
keep_m2:
    .asciz " conversations for the next start\n"
    NAMED keep_m3, "inferasm: read "
keep_m4:
    .asciz " kept conversations\n"
    NAMED keep_m5, "inferasm: the file of kept conversations does not fit this model or build and is not used\n"
    NAMED keep_m6, "inferasm: the kept conversations could not be written\n"
.text

# Read (r10 = 0) or write (r10 = 1) all rdx bytes at rsi through keep_fd.
# -> rax = 0, or -1 when that failed.  Clobbers rcx, rdx, rsi, rdi, r11.
keep_io:
1:  PUSH x30
.Lkeep_io_in:
    cbz rdx, 3f
    mov ecx, #0x40000000            // at most 1 GiB per call
    adrp t1, keep_idle
    ldr t0, [t1, :lo12:keep_idle]
    cbz t0, 11f
    PUSH rdx                        // an idle server writes 64 MiB at a time and stops when
    PUSH rsi                        // a connection waits
    adrp t1, keep_poll
    ldr t0, [t1, :lo12:keep_poll]
    blr t0
    POP rsi
    POP rdx
    cbz rax, 10f
    mov t0, #1
    adrp t1, keep_abort
    str t0, [t1, :lo12:keep_abort]
    b 2f
10: mov ecx, #0x4000000
11: PUSH rdx
    adrp t0, keep_fd
    ldr rdi, [t0, :lo12:keep_fd]
    cmp rdx, rcx
    csel rdx, rcx, rdx, hi
    cbnz r10, 12f
    mov eax, #0                     // read
    SYSCALL SYS_read
    b 13f
12: mov eax, #1                     // write
    SYSCALL SYS_write
13: POP rdx
    cmn rax, #4                     // EINTR
    b.eq .Lkeep_io_in
    cmp rax, #0
    b.le 2f
    add rsi, rsi, rax
    sub rdx, rdx, rax
    b .Lkeep_io_in
2:  mov rax, #-1
    POP x30
    ret
3:  mov eax, #0
    POP x30
    ret

# The 64 bytes at rdi: what a file must say to be read by this program on this model.
keep_head:
    LA t0, keep_magic
    ldr rax, [t0]
    str rax, [rdi]
    mov t0, #KEEP_VER
    str t0, [rdi, #8]
    mov t0, #KEEP_CTX               // the file depends on no context limit: the two numbers
    str t0, [rdi, #16]
    mov t0, #N_CK                   // files have carried stay, so that every build reads
    str t0, [rdi, #24]
    adrp t0, state_size             // every build's file (D82)
    ldr rax, [t0, :lo12:state_size]
    str rax, [rdi, #32]
    mov eax, #KEEP_CTXB
    str rax, [rdi, #40]
    LA t0, gguf_id
    ldr rax, [t0]
    str rax, [rdi, #48]
    str xzr, [rdi, #56]             // number of sequences
    ret

# The pieces of a kept sequence (r13 = its memory, r12 = its length) through
# keep_io with r10.  -> rax = 0 or -1.  Clobbers rcx, rdx, rsi, rdi, r11, r14.
keep_seq:
    PUSH x30
    mov rsi, r13
    lsl rdx, r12, #2
    add rdx, rdx, #7
    and rdx, rdx, #0xfffffffffffffff8
    bl keep_io
    cbnz rax, 9f
    add rsi, r13, #1048576
    adrp t0, state_size
    ldr rdx, [t0, :lo12:state_size]
    add rdx, rdx, #(2*N_CK*8)
    bl keep_io
    cbnz rax, 9f
    mov r14d, #0
1:  add t1, r13, r14, lsl #3
    add t2, t1, #1048576
    ldr t0, [t2]
    cmn t0, #1
    b.eq 2f
    adrp t0, state_size
    ldr rdx, [t0, :lo12:state_size]
    mov rsi, rdx
    mul rsi, rsi, r14
    add rsi, rsi, r13
    adrp t1, pk_ck
    ldr t0, [t1, :lo12:pk_ck]
    add rsi, rsi, t0
    bl keep_io
    cbnz rax, 9f
2:  add r14, r14, #1
    cmp r14, #N_CK
    b.lo 1b
    mov rsi, r13
    adrp t1, pk_ctx
    ldr t0, [t1, :lo12:pk_ctx]
    add rsi, rsi, t0
    add rdx, r12, #3                // bytes of the caches of r12 positions, as ctx_save packs them
    lsr rdx, rdx, #2
    lsl rdx, rdx, #9
    mov rax, r12
    lsl rax, rax, #11
    add rdx, rdx, rax
    mov t0, #11
    mul rdx, rdx, t0
    bl keep_io
9:  POP x30
    ret

# Write the sequences to the file of -k (to <file>.tmp, which then takes its name).
# Nothing without -k.  The kept sequences stay as they are: the current one is copied to
# the place after them and written as the newest.  keep_ok says whether the file was
# written.  Clobbers all caller-saved registers.
keep_write:
    PUSH x30
    adrp t0, keep_ok
    str xzr, [t0, :lo12:keep_ok]
    adrp t0, keep_abort
    str xzr, [t0, :lo12:keep_abort]
    adrp t1, keep_path
    ldr t0, [t1, :lo12:keep_path]
    cbz t0, 9f
    PUSH rbx
    PUSH r12
    PUSH r13
    PUSH r14
    PUSH r15
    sub sp, sp, #64
    LA rax, park_n+8
    str xzr, [rax, #(N_PARK*8-8)]   // (with +8 above, as long as it was)
    adrp t1, seq_n
    ldr t0, [t1, :lo12:seq_n]
    cmp t0, #PARK_MIN
    b.lo 1f
    mov edi, #N_PARK                // the current sequence is one of them
    bl park_fill
1:  adrp t0, keep_path              // <file>.tmp
    ldr rsi, [t0, :lo12:keep_path]
    LA rdi, keep_tmp
    mov ecx, #0
2:  ldrb t0w, [rsi, rcx]
    bfi rax, t0, #0, #8
    uxtb t0w, eax
    cbz t0w, 3f
    strb eax, [rdi, rcx]
    add rcx, rcx, #1
    cmp rcx, #1000
    b.lo 2b
    b 8f
3:  adrp t0, keep_sfx
    ldr eax, [t0, :lo12:keep_sfx]
    str eax, [rdi, rcx]
    add t0, rdi, rcx
    strb wzr, [t0, #4]
    mov esi, #0x241
    mov edx, #0600
    SYS_OPEN
    tbnz rax, #63, 8f
    adrp t0, keep_fd
    str rax, [t0, :lo12:keep_fd]
    mov rdi, sp
    bl keep_head
    mov r15d, #0                    // sequences, the oldest first
    mov ecx, #0
4:  LA rax, park_n
    ldr t0, [rax, rcx, lsl #3]
    cbz t0, 5f
    add r15, r15, #1
5:  add ecx, ecx, #1
    cmp ecx, #(N_PARK+1)
    b.lo 4b
    str r15, [sp, #56]
    mov rsi, sp
    mov edx, #64
    mov r10d, #1
    bl keep_io
    cbnz rax, 7f
    str r15, [sp]                   // left to write
    str xzr, [sp, #8]               // age of the one written last
41: ldr t0, [sp]
    cbz t0, 6f
    mov rbx, #-1                    // the oldest of those not written yet
    mov r8, #-1
    mov ecx, #0
42: LA rax, park_n
    ldr t0, [rax, rcx, lsl #3]
    cbz t0, 43f
    LA rax, park_age
    ldr rdx, [rax, rcx, lsl #3]
    ldr t0, [sp, #8]
    cmp rdx, t0
    b.ls 43f
    cmp rdx, r8
    b.hs 43f
    mov r8, rdx
    mov rbx, rcx
43: add rcx, rcx, #1
    cmp rcx, #(N_PARK+1)
    b.lo 42b
    str r8, [sp, #8]
    LA rax, park_mem
    ldr r13, [rax, rbx, lsl #3]
    LA rax, park_n
    ldr r12, [rax, rbx, lsl #3]
    str r12, [sp, #16]
    add rsi, sp, #16
    mov edx, #8
    mov r10d, #1
    bl keep_io
    cbnz rax, 7f
    mov r10d, #1
    bl keep_seq
    cbnz rax, 7f
    ldr t0, [sp]
    sub t0, t0, #1
    str t0, [sp]
    b 41b
6:  bl ng_save
    cbnz rax, 7f
    adrp t0, keep_fd
    ldr rdi, [t0, :lo12:keep_fd]
    SYSCALL SYS_close
    LA rdi, keep_tmp
    adrp t0, keep_path
    ldr rsi, [t0, :lo12:keep_path]
    SYS_RENAME
    tbnz rax, #63, 8f
    LA rsi, ng_saved
    bl ng_print
    mov t0, #1
    adrp t1, keep_ok
    str t0, [t1, :lo12:keep_ok]
    LA rsi, keep_m1
    bl out_cstr
    mov rax, r15
    bl out_u64
    LA rsi, keep_m2
    bl out_cstr
    bl out_flush
    b 81f
7:  mov eax, #3
    adrp t0, keep_fd
    ldr rdi, [t0, :lo12:keep_fd]
    SYSCALL SYS_close
    LA rdi, keep_tmp
    SYS_UNLINK
    adrp t1, keep_abort
    ldr t0, [t1, :lo12:keep_abort]
    cbnz t0, 81f
8:  LA rsi, keep_m6
    bl out_cstr
    bl out_flush
81: add sp, sp, #64
    POP r15
    POP r14
    POP r13
    POP r12
    POP rbx
9:  POP x30
    ret

# Read the file of -k, if there is one, into the places of the kept sequences.  A file that
# does not fit, or ends early, leaves none.  The file has the oldest sequence first; of one
# with more sequences than -c allows places, park_head (zpark.s) passes over the oldest.
# One whose ids or checkpoint tables no sequence has is left out by itself (park_seq there).
# Call after gen_init.
# Clobbers all caller-saved registers.
keep_read:
    PUSH x30
    adrp t1, keep_path
    ldr t0, [t1, :lo12:keep_path]
    cbz t0, 9f
    PUSH rbx
    PUSH r12
    PUSH r13
    PUSH r14
    PUSH r15
    sub sp, sp, #144
    adrp t0, keep_path
    ldr rdi, [t0, :lo12:keep_path]
    mov esi, #0
    mov edx, #0
    SYS_OPEN
    tbnz rax, #63, 8f               // no file: nothing to read
    adrp t0, keep_fd
    str rax, [t0, :lo12:keep_fd]
    mov rsi, sp
    mov edx, #64
    mov r10d, #0
    bl keep_io
    cbnz rax, 6f
    add rdi, sp, #64
    bl park_head                    // keep_head; afterwards the file goes on with n_park sequences at most
    mov ecx, #0
1:  ldr rax, [sp, rcx, lsl #3]
    add t1, sp, rcx, lsl #3
    ldr t0, [t1, #64]
    cmp rax, t0
    b.ne 6f
    add ecx, ecx, #1
    cmp ecx, #7
    b.lo 1b
    ldr r15, [sp, #56]
    cmp r15, #(N_PARK+1)
    b.hi 6f
    mov ebx, #0
2:  cmp rbx, r15
    b.hs 5f
    add rsi, sp, #128
    mov edx, #8
    mov r10d, #0
    bl keep_io
    cbnz rax, 6f
    ldr r12, [sp, #128]
    cbz r12, 6f
    cmp r12, #262144
    b.hi 6f
    mov rcx, rbx
    cmp rcx, #N_PARK
    b.lo 21f
    sub rcx, rcx, #N_PARK
21: LA rax, park_mem
    ldr r13, [rax, rcx, lsl #3]
    LA rax, park_n                  // not valid while it is read
    str xzr, [rax, rcx, lsl #3]
    mov r10d, #0
    bl park_seq                     // (zpark.s) keep_seq; r12 = 0 when its tables are none
    cbnz rax, 6f
    mov r14, rbx
    cmp r14, #N_PARK
    b.lo 22f
    sub r14, r14, #N_PARK
22: LA rax, park_n
    str r12, [rax, r14, lsl #3]
    mov ecx, #0                     // the clock of this program goes on after the ages read
3:  add t1, r13, rcx, lsl #3
    add t2, t1, #1048576
    ldr t0, [t2]
    cmn t0, #1
    b.eq 4f
    add t0, r13, rcx, lsl #3
    add t1, t0, #1048576
    ldr rax, [t1, #128]
    and rax, rax, #0xbfffffffffffffff
    and rax, rax, #0xdfffffffffffffff
    adrp t1, ck_clock
    ldr t0, [t1, :lo12:ck_clock]
    cmp rax, t0
    b.ls 4f
    adrp t0, ck_clock
    str rax, [t0, :lo12:ck_clock]
4:  add ecx, ecx, #1
    cmp ecx, #N_CK
    b.lo 3b
    adrp t0, ck_clock               // the file has the oldest sequence first
    ldr rax, [t0, :lo12:ck_clock]
    add rax, rax, #1
    adrp t0, ck_clock
    str rax, [t0, :lo12:ck_clock]
    LA rdx, park_age
    str rax, [rdx, r14, lsl #3]
    add rbx, rbx, #1
    b 2b
5:  bl ng_read
    cmp r15, #N_PARK
    b.ls 52f
    mov r15d, #N_PARK
52: LA rsi, keep_m3
    bl out_cstr
    mov rax, r15
    bl park_count                   // (zpark.s) out_u64, of the places that are taken
    LA rsi, keep_m4
    bl out_cstr
    bl out_flush
    b 7f
6:  LA rdi, park_n                  // not usable: no kept sequences
    mov eax, #0
    mov ecx, #N_PARK
    REP_STOSQ
    LA rsi, keep_m5
    bl out_cstr
    bl out_flush
7:  mov eax, #3
    adrp t0, keep_fd
    ldr rdi, [t0, :lo12:keep_fd]
    SYSCALL SYS_close
8:  add sp, sp, #144
    POP r15
    POP r14
    POP r13
    POP r12
    POP rbx
9:  POP x30
    ret

# Append tokens to the sequence and run them through the model.
# rsi = ids (u32), rdx = count -> rax = 0, or -1 when the context cannot hold them (then
# nothing is done), or 1 when feed_hook stopped it: that routine, when set, is called
# before every batch and a result other than 0 ends the feeding there; the sequence then
# holds the batches done so far.  Clobbers all caller-saved registers.
gen_feed:
    PUSH x30
    PUSH rbx
    PUSH r12
    PUSH r13
    mov r12, rsi
    mov r13, rdx
    adrp t0, seq_n
    ldr rax, [t0, :lo12:seq_n]
    add rax, rax, rdx
    cmp rax, #262144
    b.hi 9f
1:  cbz r13, 8f
    adrp t0, feed_hook
    ldr rax, [t0, :lo12:feed_hook]
    cbz rax, 11f
    blr rax
    cbnz rax, 7f
11: mov rbx, r13
    bl fb_feed_max                  // 128 tokens a batch, 32 while another request runs
    cmp rbx, rax
    b.ls 2f
    mov rbx, rax
2:  adrp t0, seq_n                  // do not run past the next checkpoint position
    ldr rax, [t0, :lo12:seq_n]
    and eax, eax, #(CK_STEP-1)
    neg rax, rax
    add rax, rax, #CK_STEP
    cmp rbx, rax
    csel rbx, rax, rbx, hi
    adrp t0, seq_n
    ldr rax, [t0, :lo12:seq_n]
    LA rdi, seq
    add rdi, rdi, rax, lsl #2
    PUSH rdi
    mov rsi, r12
    mov rcx, rbx
    REP_MOVSD
    POP rdi
    mov rsi, rbx
    bl pf_head                      // mov eax, 1: final chunk needs its last logit vector (or 2, zzwith.s)
    cmp r13, rbx
    b.eq .Lfeed_head
    add eax, eax, #1                // intermediate chunk only commits hidden state and KV
.Lfeed_head:
    adrp t0, head_last
    str rax, [t0, :lo12:head_last]
    bl fwd_run
    adrp t0, head_last
    str xzr, [t0, :lo12:head_last]
    bl mtp_fill
    mov rdi, rbx
    bl fwd_commit
    mov rdi, rbx
    bl mtp_commit
    adrp t1, seq_n
    ldr t0, [t1, :lo12:seq_n]
    add t0, t0, rbx
    adrp t2, seq_n
    str t0, [t2, :lo12:seq_n]
    adrp t1, seq_n
    ldr t0, [t1, :lo12:seq_n]
    tst t0, #(CK_STEP-1)
    b.ne 3f
    cmp r13, rbx                    // only while more of the prompt follows
    b.eq 3f
    bl ck_take
3:  mov eax, #0                     // no stale logits on a disconnect between chunks
    cmp r13, rbx
    b.ne .Lfeed_store
    sub rax, rbx, #1
    adrp t1, ws_size
    ldr t0, [t1, :lo12:ws_size]
    mul rax, rax, t0
    adrp t1, ws_base
    ldr t0, [t1, :lo12:ws_base]
    add rax, rax, t0
    adrp t1, o_logits
    ldr t0, [t1, :lo12:o_logits]
    add rax, rax, t0
.Lfeed_store:
    adrp t0, cur_logits
    str rax, [t0, :lo12:cur_logits]
    add r12, r12, rbx, lsl #2
    sub r13, r13, rbx
    b 1b
8:  mov eax, #0
    POP r13
    POP r12
    POP rbx
    POP x30
    ret
7:  mov eax, #1
    POP r13
    POP r12
    POP rbx
    POP x30
    ret
9:  mov rax, #-1
    POP r13
    POP r12
    POP rbx
    POP x30
    ret

# Slot of ng_tab for the four tokens that end at index rcx of the sequence -> rax.
# rsi = seq.  Clobbers nothing else.
ng_slot:
    add t0, rsi, rcx, lsl #2
    ldr eax, [t0, #-12]
    movz t0w, #0x79b1
    movk t0w, #0x9e37, lsl #16
    mul eax, eax, t0w
    add t1, rsi, rcx, lsl #2
    ldr t0w, [t1, #-8]
    eor eax, eax, t0w
    movz t0w, #0xca6b
    movk t0w, #0x85eb, lsl #16
    mul eax, eax, t0w
    add t1, rsi, rcx, lsl #2
    ldr t0w, [t1, #-4]
    eor eax, eax, t0w
    movz t0w, #0xae35
    movk t0w, #0xc2b2, lsl #16
    mul eax, eax, t0w
    ldr t0w, [rsi, rcx, lsl #2]
    eor eax, eax, t0w
    movz t0w, #0xeb2f
    movk t0w, #0x27d4, lsl #16
    mul eax, eax, t0w
    lsr eax, eax, #(32-NG_BITS)
    ret

# Enter the committed tokens that are not in ng_tab yet.  After the sequence was cut back
# (gen_rewind, gen_reset set ng_done to 0) all of it is entered again: entries of the part
# that is gone stay (ng_find checks what it reads) and would hide earlier places of the
# same tokens.  Clobbers rax, rcx, rdx, rsi, rdi, r8.
ng_sync:
    PUSH x30
    adrp t0, ng_done
    ldr rcx, [t0, :lo12:ng_done]
    adrp t0, seq_n
    ldr rdx, [t0, :lo12:seq_n]
    cmp rcx, rdx
    b.ls 0f
    mov ecx, #0
0:  cmp rcx, #3
    b.hs 1f
    mov ecx, #3
1:  LA rsi, seq
    adrp t0, ng_tab
    ldr rdi, [t0, :lo12:ng_tab]
2:  cmp rcx, rdx
    b.hs 3f
    bl ng_slot
    add r8d, ecx, #1
    str r8d, [rdi, rax, lsl #2]
    add rcx, rcx, #1
    b 2b
3:  adrp t0, ng_done
    str rdx, [t0, :lo12:ng_done]
    POP x30
    ret

# Where did the last three committed tokens and the token at seq[seq_n] occur before?
# -> rax = index of the token that followed them, or 0.  Clobbers rcx, rdx, rsi, rdi.
ng_find:
    adrp t0, seq_n
    ldr rcx, [t0, :lo12:seq_n]
    mov eax, #0
    cmp rcx, #3
    b.lo 9f
    LA rsi, seq
    bl ng_slot
    adrp t0, ng_tab
    ldr rdi, [t0, :lo12:ng_tab]
    ldr eax, [rdi, rax, lsl #2]
    cmp rax, #4
    b.lo 8f
    cmp rax, rcx
    b.hs 8f
    add t0, rsi, rax, lsl #2        // the entry may be of another text: compare
    ldr edx, [t0, #-16]
    add t1, rsi, rcx, lsl #2
    ldr t0w, [t1, #-12]
    cmp edx, t0w
    b.ne 8f
    add t0, rsi, rax, lsl #2
    ldr edx, [t0, #-12]
    add t1, rsi, rcx, lsl #2
    ldr t0w, [t1, #-8]
    cmp edx, t0w
    b.ne 8f
    add t0, rsi, rax, lsl #2
    ldr edx, [t0, #-8]
    add t1, rsi, rcx, lsl #2
    ldr t0w, [t1, #-4]
    cmp edx, t0w
    b.ne 8f
    add t0, rsi, rax, lsl #2
    ldr edx, [t0, #-4]
    ldr t0w, [rsi, rcx, lsl #2]
    cmp edx, t0w
    b.eq 9f
8:  mov eax, #0
9:  POP x30
    ret

# ---- the corpus ----
# A conversation often produces what another one produced: an agent that runs the same
# task again in a new session, an answer that is asked for again.  The copy drafts above
# find text of the sequence only, so every generated token also goes to one long list, and
# when the sequence has no place to copy from, the list is asked.  As with every draft, a
# wrong one costs time and never changes the text.

# Slot of corp_tab for the four tokens that end at index rcx of the tokens at rsi -> rax.
corp_slot:
    add t0, rsi, rcx, lsl #2
    ldr eax, [t0, #-12]
    movz t0w, #0x79b1
    movk t0w, #0x9e37, lsl #16
    mul eax, eax, t0w
    add t1, rsi, rcx, lsl #2
    ldr t0w, [t1, #-8]
    eor eax, eax, t0w
    movz t0w, #0xca6b
    movk t0w, #0x85eb, lsl #16
    mul eax, eax, t0w
    add t1, rsi, rcx, lsl #2
    ldr t0w, [t1, #-4]
    eor eax, eax, t0w
    movz t0w, #0xae35
    movk t0w, #0xc2b2, lsl #16
    mul eax, eax, t0w
    ldr t0w, [rsi, rcx, lsl #2]
    eor eax, eax, t0w
    movz t0w, #0xeb2f
    movk t0w, #0x27d4, lsl #16
    mul eax, eax, t0w
    lsr eax, eax, #(32-CORP_BITS)
    ret

# Append the rcx tokens at rsi.  A full list starts again; entries of corp_tab for what is
# overwritten stay (corp_find checks what it reads).
# Clobbers rax, rcx, rdx, rsi, rdi, r8, r9.
corp_add:
    PUSH x30
    adrp t0, corp
    ldr rdi, [t0, :lo12:corp]
    adrp t0, corp_n
    ldr rdx, [t0, :lo12:corp_n]
    add rax, rdx, rcx
    cmp rax, #1048576
    b.ls 1f
    mov edx, #0
1:  cbz rcx, 4f
2:  ldr eax, [rsi]
    str eax, [rdi, rdx, lsl #2]
    cmp rdx, #3
    b.lo 3f
    mov r8, rsi
    mov r9, rcx
    mov rsi, rdi
    mov rcx, rdx
    bl corp_slot
    adrp t0, corp_tab
    ldr rsi, [t0, :lo12:corp_tab]
    add ecx, edx, #1
    str ecx, [rsi, rax, lsl #2]
    mov rsi, r8
    mov rcx, r9
3:  add rdx, rdx, #1
    add rsi, rsi, #4
    subs rcx, rcx, #1
    b.ne 2b
4:  adrp t0, corp_n
    str rdx, [t0, :lo12:corp_n]
    POP x30
    ret

# Where in the corpus did the last three committed tokens and the token at seq[seq_n]
# occur?  -> rax = index there of the token that followed them, or 0.
# Clobbers rcx, rdx, rsi, rdi.
corp_find:
    PUSH x30
    adrp t0, seq_n
    ldr rcx, [t0, :lo12:seq_n]
    mov eax, #0
    cmp rcx, #3
    b.lo 9f
    LA rsi, seq
    bl corp_slot
    adrp t0, corp_tab
    ldr rdi, [t0, :lo12:corp_tab]
    ldr eax, [rdi, rax, lsl #2]
    cmp rax, #4
    b.lo 8f
    adrp t1, corp_n
    ldr t0, [t1, :lo12:corp_n]
    cmp rax, t0
    b.hs 8f
    adrp t0, corp
    ldr rdi, [t0, :lo12:corp]
    add t0, rdi, rax, lsl #2
    ldr edx, [t0, #-16]
    add t1, rsi, rcx, lsl #2
    ldr t0w, [t1, #-12]
    cmp edx, t0w
    b.ne 8f
    add t0, rdi, rax, lsl #2
    ldr edx, [t0, #-12]
    add t1, rsi, rcx, lsl #2
    ldr t0w, [t1, #-8]
    cmp edx, t0w
    b.ne 8f
    add t0, rdi, rax, lsl #2
    ldr edx, [t0, #-8]
    add t1, rsi, rcx, lsl #2
    ldr t0w, [t1, #-4]
    cmp edx, t0w
    b.ne 8f
    add t0, rdi, rax, lsl #2
    ldr edx, [t0, #-4]
    ldr t0w, [rsi, rcx, lsl #2]
    cmp edx, t0w
    b.eq 9f
8:  mov eax, #0
9:  POP x30
    ret

# Copy up to rcx tokens of the sequence (of the corpus when cp_corp is set) from index rdi
# on as drafts behind the token at rbp; stops at the end of the sequence (the corpus) and
# in front of an end token (r14, r15).  -> rax = drafts written.  Clobbers rdx, rsi, r8.
cp_fill:
    LA rsi, seq
    adrp t0, seq_n
    ldr rdx, [t0, :lo12:seq_n]
    adrp t1, cp_corp
    ldr t0, [t1, :lo12:cp_corp]
    cbz t0, 0f
    adrp t0, corp
    ldr rsi, [t0, :lo12:corp]
    adrp t0, corp_n
    ldr rdx, [t0, :lo12:corp_n]
0:  mov eax, #0
1:  cmp rax, rcx
    b.hs 2f
    add r8, rdi, rax
    cmp r8, rdx
    b.hs 2f
    ldr r8d, [rsi, r8, lsl #2]
    cmp r8, r14
    b.eq 2f
    cmp r8, r15
    b.eq 2f
    add t0, rbp, rax, lsl #2
    str r8d, [t0, #4]
    add rax, rax, #1
    b 1b
2:  ret

# Start of a generation: nothing sampled ahead.  With -s auto the running acceptance
# starts again, so that a request does not inherit the profile of the one before; with
# -s gain no copy is counted on from the request before (the doubt gn_d stays).  The answer
# the fiber wrote before is kept, if it was short (am_begin, zzwhole.s), and the tokens of this
# one that were verified with its prompt are the first to be handed out (pf_begin, zzwith.s).
# Opt-in only. Other sampling modes keep the original gain thresholds.
.pushsection .bss
.globl gn_code
.balign 4
gn_code:
    .zero 4
.popsection
.pushsection fbss,"aw",@nobits
.balign 4
code_active:
    .zero 4
.popsection
.pushsection .rodata
.balign 4
code_accept:
    .float 1.15
code_continue:
    .float 0.78
.popsection
gen_begin:
    PUSH x30
    LA rsi, ct_prior
    LA rdi, ct_verify
    mov ecx, #11
    REP_MOVSD
    adrp t0, code_active
    str wzr, [t0, :lo12:code_active]
    adrp t1, gn_code
    ldr t0w, [t1, :lo12:gn_code]
    cbz t0w, .Lprofile_ready
    LA t1, lora_count
    ldr t0, [t1]
    cbz t0, .Lprofile_ready
    adrp t1, smp_temp
    ldr t0w, [t1, :lo12:smp_temp]
    cbnz t0w, .Lprofile_ready
    mov t0w, #1
    adrp t1, code_active
    str t0w, [t1, :lo12:code_active]
.Lprofile_ready:
    adrp t1, sp_mode
    ldr t0w, [t1, :lo12:sp_mode]
    cbz t0w, 1f
    movz t0w, #0xcccd               // 0.8
    movk t0w, #0x3f4c, lsl #16
    adrp t1, sp_ema
    str t0w, [t1, :lo12:sp_ema]
    adrp t0, sp_ok
    str xzr, [t0, :lo12:sp_ok]
    adrp t0, sp_cool
    str xzr, [t0, :lo12:sp_cool]
    mov t0, #-1
    adrp t1, gn_at
    str t0, [t1, :lo12:gn_at]
    adrp t0, gn_run
    str xzr, [t0, :lo12:gn_run]
1:  mov t0, #-1
    adrp t1, cp_src
    str t0, [t1, :lo12:cp_src]
    bl am_begin                     // mov qword ptr [rip+pend_x], -1; and the answer before is kept (zzwhole.s)
    adrp t0, oq_n
    str xzr, [t0, :lo12:oq_n]
    bl pf_begin                     // mov qword ptr [rip+oq_i], 0; and what came with the prompt (zzwith.s)
    POP x30
    ret
# In place of the call of ng_find at 50 of gen_next (ebx = the round's token, r13d = the first
# draft).  -s gain: ng_tab has the latest place of four tokens, and where a text has the same
# four at several places a new lookup would leave the copy a checked round has just followed.
# So when the round starts where a checked round that held ended (gn_at), and the copy went on
# through the round's token and goes on with the first draft, the round follows from that
# round's place (gn_pl): on to 504.  Otherwise, and with the other options, ng_find.
# (It stands in the pad of D81, so that nothing else moves.)
gn_find:
    PUSH x30
    adrp t1, sp_mode
    ldr t0w, [t1, :lo12:sp_mode]
    cmp t0w, #2
    b.ne 9f
    adrp t0, seq_n
    ldr rax, [t0, :lo12:seq_n]
    adrp t1, gn_at
    ldr t0, [t1, :lo12:gn_at]
    cmp rax, t0
    b.ne 9f
    adrp t0, gn_pl                  // a place of the sequence: gn_80 notes no other
    ldr rax, [t0, :lo12:gn_pl]
    adrp t1, seq_n
    ldr t0, [t1, :lo12:seq_n]
    cmp rax, t0
    b.hs 9f
    LA rcx, seq
    add t1, rcx, rax, lsl #2
    ldr t0w, [t1, #-4]
    cmp t0w, ebx
    b.ne 9f
    ldr t0w, [rcx, rax, lsl #2]
    cmp t0w, r13d
    b.ne 9f
    add sp, sp, #16                 // not back to 50 (cp_corp is 0 from there)
    b .Lgn_504
9:  b ng_find

# The next token of the sequence -> rax; -1 when the context is full.  rdi = first end
# token id, rsi = second end token id: an end token is returned without being processed.
# With spec_on, drafts are verified together with the token.  Drafts of the MTP block: up
# to sp_depth of them, a further one only when the draft before it is at least sp_chain
# probable and it is itself at least sp_min2 probable; when the last round did not accept
# all its drafts, the draft before it must also be at least sp_retry probable (by default
# that is never).  With sp_mode these values are taken from policy_auto before every
# round, by the running share of rounds whose first draft was right, and the tokens that
# are committed go to mtp_follow, as a prompt's do.
# With sp_mode 2 (-s gain) the rule behind policy_auto decides the drafts instead: gn_504
# (for a place of the sequence; for one of the corpus it returns) and gn_hook, called at
# 504 and 501, and gn_find, called at 50, when it has the copy's own place, drop their
# return address and go on at the .Lgn_ labels below; gn_cpr and gn_80 return.
# Expected tokens: when the caller has put tokens it expects into ext_ids and the token is
# the first of them, the others (up to 15) are the drafts of the round.  When it has not,
# a short answer the server gave before that begins like this one comes the same way
# (am_look, zzwhole.s).
# Copy drafts: when the last four tokens occurred before in the sequence (or, if not there,
# in the corpus of what was generated before) and the MTP
# block's draft is the token that followed them there, the sp_copy (4) tokens that
# followed are the drafts; while every draft of a round is accepted the copy goes on with
# twice as many and one, at most 15 a round.
# Each draft the target's own sample agrees with is a token that cost no pass of its own;
# the tokens are those of plain sampling, because a batch computes each position exactly
# as a single pass does.  Clobbers all caller-saved registers.
gen_next:
    PUSH x30
    PUSH rbx
    PUSH rbp
    PUSH r12
    PUSH r13
    PUSH r14
    PUSH r15
    mov r14, rdi
    mov r15, rsi
    adrp t0, oq_i
    ldr rax, [t0, :lo12:oq_i]
    adrp t1, oq_n
    ldr t0, [t1, :lo12:oq_n]
    cmp rax, t0
    b.hs 1f
    LA rcx, oq
    ldr eax, [rcx, rax, lsl #2]
    adrp t1, oq_i
    ldr t0, [t1, :lo12:oq_i]
    add t0, t0, #1
    adrp t2, oq_i
    str t0, [t2, :lo12:oq_i]
    b 9f
1:  adrp t0, pend_x
    ldr rbx, [t0, :lo12:pend_x]
    mov t0, #-1
    adrp t1, pend_x
    str t0, [t1, :lo12:pend_x]
    cmn rbx, #1
    b.ne 2f
    bl sample
    mov ebx, eax
2:  mov rax, rbx
    cmp rbx, r14
    b.eq 9f
    cmp rbx, r15
    b.eq 9f
    adrp t0, seq_n
    ldr rax, [t0, :lo12:seq_n]
    add rax, rax, #17
    cmp rax, #262144
    b.hi 3f
    adrp t1, spec_on
    ldr t0, [t1, :lo12:spec_on]
    cbz t0, 3f
    adrp t0, ct_count
    str xzr, [t0, :lo12:ct_count]
    adrp t0, ct_draft
    str xzr, [t0, :lo12:ct_draft]
    adrp t0, cp_round
    str xzr, [t0, :lo12:cp_round]
    adrp t0, ext_round
    str xzr, [t0, :lo12:ext_round]
    bl ng_sync
    bl am_look                      // mov rcx, [rip+ext_n]; or a kept answer that begins like this one (zzwhole.s)
    adrp t0, ext_n                  // first of them: the others are the drafts
    str xzr, [t0, :lo12:ext_n]
    cmp rcx, #2
    b.lo 22f
    LA rsi, ext_ids
    ldr t0w, [rsi]
    cmp t0w, ebx
    b.ne 22f
    mov t0, #-1
    adrp t1, cp_src
    str t0, [t1, :lo12:cp_src]
    adrp t0, seq_n
    ldr rax, [t0, :lo12:seq_n]
    LA rbp, seq
    add rbp, rbp, rax, lsl #2
    str ebx, [rbp]
    sub rcx, rcx, #1
    cmp rcx, #15
    b.ls 23f
    mov ecx, #15
23: mov r12, rcx
    mov eax, #0
24: add t0, rsi, rax, lsl #2
    ldr edx, [t0, #4]
    add t0, rbp, rax, lsl #2
    str edx, [t0, #4]
    add rax, rax, #1
    cmp rax, r12
    b.lo 24b
    adrp t1, sp_drafts
    ldr t0, [t1, :lo12:sp_drafts]
    add t0, t0, r12
    adrp t2, sp_drafts
    str t0, [t2, :lo12:sp_drafts]
    mov t0, #1
    adrp t1, ext_round
    str t0, [t1, :lo12:ext_round]
    b 60f
22: adrp t0, cp_src                 // a copy is running and the token continues it?
    ldr rax, [t0, :lo12:cp_src]
    cmn rax, #1
    b.eq 21f
    mov t0, #-1
    adrp t1, cp_src
    str t0, [t1, :lo12:cp_src]
    LA rcx, seq
    adrp t1, cp_corp
    ldr t0, [t1, :lo12:cp_corp]
    cbz t0, 220f
    adrp t0, corp
    ldr rcx, [t0, :lo12:corp]
220:
    ldr t0w, [rcx, rax, lsl #2]
    cmp t0w, ebx
    b.ne 21f
    adrp t0, seq_n                  // the batch is built in place
    ldr rcx, [t0, :lo12:seq_n]
    LA rbp, seq
    add rbp, rbp, rcx, lsl #2
    str ebx, [rbp]
    add rdi, rax, #1
    adrp t0, cp_base
    str rdi, [t0, :lo12:cp_base]
    adrp t0, cp_len
    ldr rcx, [t0, :lo12:cp_len]
    lsl rcx, rcx, #1
    add rcx, rcx, #1
    cmp rcx, #15
    b.ls 20f
    mov ecx, #15
20: bl cp_fill
    cbz rax, 21f
    mov r12, rax
    adrp t1, sp_drafts
    ldr t0, [t1, :lo12:sp_drafts]
    add t0, t0, rax
    adrp t2, sp_drafts
    str t0, [t2, :lo12:sp_drafts]
    mov t0, #1
    adrp t1, cp_round
    str t0, [t1, :lo12:cp_round]
    b 60f
21: adrp t1, sp_cool                // drafts kept failing: a pause without them
    ldr t0, [t1, :lo12:sp_cool]
    cbz t0, 4f
    adrp t1, sp_cool
    ldr t0, [t1, :lo12:sp_cool]
    sub t0, t0, #1
    adrp t2, sp_cool
    str t0, [t2, :lo12:sp_cool]
.Lgn_plain:
                                    // (gn_hook: no draft is worth its position)
3:  sub sp, sp, #16                 // plain: process the token.  Not through feed_hook:
    str ebx, [sp]                   // a token that is handed out must be in the sequence,
    adrp t0, feed_hook              // and the draft above may have used the workspace the
    ldr rax, [t0, :lo12:feed_hook]
    str rax, [sp, #8]               // logits of the last position were in.
    adrp t0, feed_hook
    str xzr, [t0, :lo12:feed_hook]
    mov rsi, sp
    mov edx, #1
    bl ct_now
    adrp t0, ct_start
    str rax, [t0, :lo12:ct_start]
    bl gen_feed
    PUSH rax
    bl ct_now
    adrp t1, ct_start
    ldr t0, [t1, :lo12:ct_start]
    sub rax, rax, t0
    adrp t0, ct_time
    str rax, [t0, :lo12:ct_time]
    adrp t0, ct_n
    str xzr, [t0, :lo12:ct_n]
    adrp t0, ct_k
    str xzr, [t0, :lo12:ct_k]
    bl ct_record
    POP rax
    ldr rcx, [sp, #8]
    adrp t0, feed_hook
    str rcx, [t0, :lo12:feed_hook]
    add sp, sp, #16
    cmn rax, #1
    b.eq 9f
    adrp t0, seq_n
    ldr rcx, [t0, :lo12:seq_n]
    LA rsi, seq
    add rsi, rsi, rcx, lsl #2
    sub rsi, rsi, #4
    mov ecx, #1
    bl am_add                       // corp_add, and the answer is noted (zzwhole.s)
    adrp t1, sp_mode
    ldr t0w, [t1, :lo12:sp_mode]
    cbz t0w, 31f
    adrp t0, seq_n                  // the draft head follows the answer too
    ldr rax, [t0, :lo12:seq_n]
    LA rdi, seq
    add rdi, rdi, rax, lsl #2
    sub rdi, rdi, #4
    mov esi, #1
    bl mtp_follow
31: mov rax, rbx
    b 9f
4:  adrp t0, seq_n                  // the batch is built in place: token, then drafts
    ldr rax, [t0, :lo12:seq_n]
    LA rbp, seq
    add rbp, rbp, rax, lsl #2
    str ebx, [rbp]
    mov r12d, #0                    // drafts made
    adrp t1, sp_mode
    ldr t0w, [t1, :lo12:sp_mode]
    cbz t0w, 41f
    LA rsi, policy_auto+8           // the profile of this round, by the running acceptance
    adrp t0, sp_ema
    ldr s0, [t0, :lo12:sp_ema]
    LA t0, policy_auto
    ldr s31, [t0]
    fcmp s0, s31
    b.lt 40f
    add rsi, rsi, #POL_SIZE
    LA t0, policy_auto+4
    ldr s31, [t0]
    fcmp s0, s31
    b.lt 40f
    add rsi, rsi, #POL_SIZE
40: ldr eax, [rsi]
    adrp t0, sp_min
    str eax, [t0, :lo12:sp_min]
    ldr eax, [rsi, #4]
    adrp t0, sp_min2
    str eax, [t0, :lo12:sp_min2]
    ldr eax, [rsi, #8]
    adrp t0, sp_chain
    str eax, [t0, :lo12:sp_chain]
    ldr eax, [rsi, #12]
    adrp t0, sp_hi
    str eax, [t0, :lo12:sp_hi]
    ldr eax, [rsi, #16]
    adrp t0, sp_retry
    str eax, [t0, :lo12:sp_retry]
    ldr eax, [rsi, #20]
    adrp t0, sp_depth
    str rax, [t0, :lo12:sp_depth]
41: mov edi, ebx
    adrp t0, rng                    // the drafts are drawn with the random numbers the
    ldr rax, [t0, :lo12:rng]
    adrp t0, sp_rng                 // target will use at their positions: close
    str rax, [t0, :lo12:sp_rng]
.Lgn_step:
                                    // (gn_hook: a further draft step, edi = the draft before it)
5:  mov rsi, r12                    // distributions then give the same token
    bl ct_now
    adrp t0, ct_start
    str rax, [t0, :lo12:ct_start]
    bl mtp_draft
    PUSH rax
    bl ct_now
    adrp t1, ct_start
    ldr t0, [t1, :lo12:ct_start]
    sub rax, rax, t0
    adrp t1, ct_draft
    ldr t0, [t1, :lo12:ct_draft]
    add t0, t0, rax
    adrp t2, ct_draft
    str t0, [t2, :lo12:ct_draft]
    adrp t1, ct_count
    ldr t0, [t1, :lo12:ct_count]
    add t0, t0, #1
    adrp t2, ct_count
    str t0, [t2, :lo12:ct_count]
    POP rax
    adrp t0, sp_p
    str s0, [t0, :lo12:sp_p]
    movi v1.4s, #0
    adrp t0, smp_temp
    ldr s31, [t0, :lo12:smp_temp]
    fcmp s1, s31
    b.ge 50f                        // greedy: the most likely token
    adrp t0, ws_base
    ldr rsi, [t0, :lo12:ws_base]
    adrp t1, o_logits
    ldr t0, [t1, :lo12:o_logits]
    add rsi, rsi, t0
    adrp t0, mtp_rows
    ldr rcx, [t0, :lo12:mtp_rows]
    LA rdx, sp_rng
    bl sample_from
                                    // row of the draft head -> token id
    adrp t0, mtp_ids
    ldr rcx, [t0, :lo12:mtp_ids]
    ldr eax, [rcx, rax, lsl #2]
50: cbnz r12, 501f
    mov r13d, eax                   // the first draft: does a copy start with it?
    adrp t0, cp_corp
    str xzr, [t0, :lo12:cp_corp]
    bl gn_find                      // ng_find; -s gain may go on to 504 from there
    cbz rax, 503f
    LA rcx, seq
    ldr t0w, [rcx, rax, lsl #2]
    cmp t0w, r13d
    b.eq 504f
503:
    bl corp_find                    // not in this sequence: in what was generated before?
    cbz rax, 500f
    adrp t0, corp
    ldr rcx, [t0, :lo12:corp]
    ldr t0w, [rcx, rax, lsl #2]
    cmp t0w, r13d
    b.ne 500f
    mov t0, #1
    adrp t1, cp_corp
    str t0, [t1, :lo12:cp_corp]
.Lgn_504:
                                    // (gn_find: the round follows the copy of the round before)
504:
    bl gn_504                       // mov [rip+cp_base], rax; -s gain: on to 500 from there (sequence places)
    mov rdi, rax
    adrp t0, sp_copy
    ldr ecx, [t0, :lo12:sp_copy]
    bl cp_fill
    cbz rax, 500f
    mov r12, rax
    adrp t1, sp_drafts
    ldr t0, [t1, :lo12:sp_drafts]
    add t0, t0, rax
    adrp t2, sp_drafts
    str t0, [t2, :lo12:sp_drafts]
    mov t0, #1
    adrp t1, cp_round
    str t0, [t1, :lo12:cp_round]
    b 60f
.Lgn_500:
                                    // (gn_504: the head drafts the round of a copy)
500:
    mov eax, r13d
501:
    bl gn_hook                      // vmovss xmm0, [rip+sp_p]; -s gain goes its own way from there
    cbnz r12, 502f
    adrp t0, sp_min                 // a flat first draft is not worth a wider pass
    ldr s31, [t0, :lo12:sp_min]
    fcmp s0, s31
    b.lt 3b
    b 51f
502:
    adrp t0, sp_min2                // nor is a flat further one: the round goes on with
    ldr s31, [t0, :lo12:sp_min2]
    fcmp s0, s31
    b.ge 51f                        // the drafts before it
.Lgn_excl:
                                    // (gn_hook: the pass without the draft computed last)
    add rdi, r12, #1
    bl mtp_draft_end
    b 60f
51: add t0, rbp, r12, lsl #2
    str eax, [t0, #4]
    add r12, r12, #1
    adrp t1, sp_drafts
    ldr t0, [t1, :lo12:sp_drafts]
    add t0, t0, #1
    adrp t2, sp_drafts
    str t0, [t2, :lo12:sp_drafts]
    adrp t1, sp_depth
    ldr t0, [t1, :lo12:sp_depth]
    cmp r12, t0
    b.hs 6f
    cmp r12, #2                     // a third and later draft only while first drafts are
    b.lo 52f                        // mostly right
    adrp t0, sp_ema
    ldr s1, [t0, :lo12:sp_ema]
    adrp t0, sp_hi
    ldr s31, [t0, :lo12:sp_hi]
    fcmp s1, s31
    b.lt 6f
52: adrp t1, sp_ok                  // after a round that was not all accepted: only after a
    ldr t0, [t1, :lo12:sp_ok]
    cbnz t0, 53f                    // draft at least sp_retry probable
    adrp t0, sp_retry
    ldr s31, [t0, :lo12:sp_retry]
    fcmp s0, s31
    b.lt 6f
53: adrp t0, sp_chain
    ldr s31, [t0, :lo12:sp_chain]
    fcmp s0, s31
    b.lt 6f
    mov edi, eax
    b 5b
.Lgn_pass:
                                    // (gn_hook: the pass with the drafts so far)
6:  mov rdi, r12
    bl mtp_draft_end
60: bl ct_now
    adrp t0, ct_start
    str rax, [t0, :lo12:ct_start]
    mov rdi, rbp
    add rsi, r12, #1
    bl fwd_run
    bl mtp_fill
    adrp t0, oq_n
    str xzr, [t0, :lo12:oq_n]
    adrp t0, oq_i
    str xzr, [t0, :lo12:oq_i]
    mov r13d, #0                    // drafts accepted
7:  mov rax, r13
    adrp t1, ws_size
    ldr t0, [t1, :lo12:ws_size]
    mul rax, rax, t0
    adrp t1, ws_base
    ldr t0, [t1, :lo12:ws_base]
    add rax, rax, t0
    adrp t1, o_logits
    ldr t0, [t1, :lo12:o_logits]
    add rax, rax, t0
    adrp t0, cur_logits             // logits after token r13 of the batch
    str rax, [t0, :lo12:cur_logits]
    cmp r13, r12
    b.hs 8f                         // every draft was right: these logits are the next ones
    bl sample
    add t1, rbp, r13, lsl #2
    ldr t0w, [t1, #4]
    cmp eax, t0w
    b.ne 71f
    cmp rax, r14
    b.eq 71f
    cmp rax, r15
    b.eq 71f
    LA rcx, oq
    str eax, [rcx, r13, lsl #2]
    add r13, r13, #1
    adrp t0, oq_n
    str r13, [t0, :lo12:oq_n]
    adrp t1, sp_accepts
    ldr t0, [t1, :lo12:sp_accepts]
    add t0, t0, #1
    adrp t2, sp_accepts
    str t0, [t2, :lo12:sp_accepts]
    b 7b
71: adrp t0, pend_x                 // sampled already: the token of the next round
    str rax, [t0, :lo12:pend_x]
    adrp t0, cur_logits
    str xzr, [t0, :lo12:cur_logits]
8:  bl ct_now
    adrp t1, ct_start
    ldr t0, [t1, :lo12:ct_start]
    sub rax, rax, t0
    adrp t0, ct_time
    str rax, [t0, :lo12:ct_time]
    adrp t0, ct_n
    str r12, [t0, :lo12:ct_n]
    adrp t0, ct_k
    str r13, [t0, :lo12:ct_k]
    bl ct_record
    adrp t1, ext_round
    ldr t0, [t1, :lo12:ext_round]
    cbnz t0, 82f
    bl gn_cpr                       // cmp qword ptr [rip+cp_round], 0; and for -s gain
    b.eq 80f
    cmp r13, r12                    // a copy goes on while all of its drafts are accepted
    b.ne 82f
    adrp t0, cp_base
    ldr rax, [t0, :lo12:cp_base]
    add rax, rax, r12
    adrp t0, cp_src
    str rax, [t0, :lo12:cp_src]
    adrp t0, cp_len
    str r12, [t0, :lo12:cp_len]
    b 82f
80: bl gn_80                        // the four instructions that set sp_ok, and what -s gain notes
    adrp t0, sp_ema                 // running share of rounds whose first draft was right
    ldr s0, [t0, :lo12:sp_ema]
    adrp t0, g_09
    ldr s31, [t0, :lo12:g_09]
    fmul s0, s0, s31
    cbz r13, 81f
    adrp t0, g_01
    ldr s31, [t0, :lo12:g_01]
    fadd s0, s0, s31
81: adrp t0, sp_ema
    str s0, [t0, :lo12:sp_ema]
    adrp t0, sp_low
    ldr s31, [t0, :lo12:sp_low]
    fcmp s0, s31
    b.ge 82f
    mov t0, #24
    adrp t1, sp_cool
    str t0, [t1, :lo12:sp_cool]
    adrp t0, g_06
    ldr s0, [t0, :lo12:g_06]
    adrp t0, sp_ema
    str s0, [t0, :lo12:sp_ema]
82: mov rsi, rbp                    // what is committed goes to the corpus
    add rcx, r13, #1
    bl am_add                       // corp_add, and the answer is noted (zzwhole.s)
    add rdi, r13, #1
    bl fwd_commit
    add rdi, r13, #1
    bl mtp_commit
    add rax, r13, #1
    adrp t1, seq_n
    ldr t0, [t1, :lo12:seq_n]
    add t0, t0, rax
    adrp t2, seq_n
    str t0, [t2, :lo12:seq_n]
    adrp t1, sp_mode
    ldr t0w, [t1, :lo12:sp_mode]
    cbz t0w, 83f
    mov rdi, rbp                    // the draft head follows what was accepted, not what
    mov rsi, rax                    // was only drafted
    bl mtp_follow
83: mov rax, rbx
9:  POP r15
    POP r14
    POP r13
    POP r12
    POP rbp
    POP rbx
    POP x30
    ret

# Next token from cur_logits: top-k, top-p, min-p, temperature, then a random draw (the
# order of llama.cpp); the largest logit when the temperature is not positive.
# Returns eax.  Clobbers all caller-saved registers.
sample:
    PUSH x30
    adrp t0, cur_logits
    ldr rsi, [t0, :lo12:cur_logits]
    adrp t0, n_vocab
    ldr rcx, [t0, :lo12:n_vocab]
    LA rdx, rng
    adrp t0, ban_id                 // a token the caller does not want (chat.s: tool_choice
    ldr rax, [t0, :lo12:ban_id]
    cmp rax, rcx                    // "none" and the token that opens a tool call)
    b.hs 0f
    mov t0w, #0xff800000            // -inf
    str t0w, [rsi, rax, lsl #2]
0:  adrp t0, jc_on
    ldr rax, [t0, :lo12:jc_on]
    adrp t1, tg_on
    ldr t0, [t1, :lo12:tg_on]
    orr rax, rax, t0
    cmp rax, #0
    b.eq .Lsample_from_in
    sub sp, sp, #16                 // a JSON object is asked for: only tokens that continue
    adrp t1, tg_on                  // it, and the reader takes the one that is chosen
    ldr t0, [t1, :lo12:tg_on]
    cbz t0, 1f
    adrp t1, tg_st+TS_ST            // TG_CONTENT: free text
    ldr t0, [t1, :lo12:tg_st+TS_ST]
    cbz t0, 1f
    LA t1, smp_plain
    ldr t0, [t1]
    cbnz t0, 1f
    PUSH rsi                        // inside a tool call: the first bytes the reader takes
    PUSH rcx
    PUSH rdx
    bl tg_first
    POP rdx
    POP rcx
    POP rsi
    mov t0, #1
    LA t1, tg_fs_on
    str t0, [t1]
1:  mov t0, #1
    adrp t1, jc_chk
    str t0, [t1, :lo12:jc_chk]
    bl sample_from
    adrp t0, jc_chk
    str xzr, [t0, :lo12:jc_chk]
    LA t0, tg_fs_on
    str xzr, [t0]
    str rax, [sp]
    mov edi, eax
    bl jc_take
    ldr rax, [sp]
    add sp, sp, #16
    POP x30
    ret

# ---- a JSON object as the answer ----
# With response_format the answer must be one JSON object.  Every token sample gives is the
# next token of the answer, in order (also the ones that verify drafts), so a reader of
# JSON follows them: jc_st is its state after the tokens so far.  A token is allowed when
# the reader accepts all its bytes from that state; the tokens that end an answer are
# allowed when the object is complete, and then only they.  The sampler asks about a token
# only when it would take it (jc_ok), so few tokens are tried per choice.
#
# The state (r8): +0 mode, +8 count (hex digits or bytes of a character still to come),
# +16 depth, +24 the open containers (bit 0 = the innermost, 1 = object), +32 the string
# is a key, +40 rest of a literal, +48 white-space bytes in a row.
.equ JM_TOP, 0                      // before the object: '{'
.equ JM_VALUE, 1                    // a value must come
.equ JM_ARR0, 2                     // after '[': a value or ']'
.equ JM_OBJ0, 3                     // after '{': a key or '}'
.equ JM_KEY, 4                      // after ',' in an object: a key
.equ JM_COLON, 5                    // after a key: ':'
.equ JM_AFTER, 6                    // after a value: ',' or the end of the container
.equ JM_STR, 7
.equ JM_ESC, 8
.equ JM_HEX, 9
.equ JM_UTF, 10
.equ JM_MINUS, 11
.equ JM_ZERO, 12
.equ JM_INT, 13
.equ JM_DOT, 14
.equ JM_FRAC, 15
.equ JM_E, 16
.equ JM_ESIGN, 17
.equ JM_EXP, 18
.equ JM_LIT, 19
.equ JM_DONE, 20
.equ JC_DEPTH, 32
.equ JC_WS, 32                      // at most so many white-space bytes in a row between the parts
.section .rodata
.balign 4
jc_tab:
    .long .Lj_top - jc_tab, .Lj_value - jc_tab, .Lj_arr0 - jc_tab, .Lj_obj0 - jc_tab
    .long .Lj_key - jc_tab, .Lj_colon - jc_tab, .Lj_after - jc_tab, .Lj_str - jc_tab
    .long .Lj_esc - jc_tab, .Lj_hex - jc_tab, .Lj_utf - jc_tab, .Lj_minus - jc_tab
    .long .Lj_zero - jc_tab, .Lj_int - jc_tab, .Lj_dot - jc_tab, .Lj_frac - jc_tab
    .long .Lj_e - jc_tab, .Lj_esign - jc_tab, .Lj_exp - jc_tab, .Lj_lit - jc_tab
    .long .Lj_bad - jc_tab
jc_true:
    .asciz "rue"
jc_false:
    .asciz "alse"
jc_null:
    .asciz "ull"
.text

# The reader at r8 takes the byte al.  -> carry set when the byte cannot come here.
# Clobbers rcx, rdx.
jc_step:
    PUSH x30
    ldr rcx, [r8]
    LA rdx, jc_tab
    ldrsw rcx, [rdx, rcx, lsl #2]
    add rcx, rcx, rdx
    br rcx
.Lj_ws:
                                    // white space between the parts: ZF set, counted
    PUSH x30
    uxtb t0w, eax
    cmp t0w, #' '
    b.eq 1f
    uxtb t0w, eax
    cmp t0w, #10
    b.eq 1f
    uxtb t0w, eax
    cmp t0w, #9
    b.eq 1f
    uxtb t0w, eax
    cmp t0w, #13
    b.eq 1f
    str xzr, [r8, #48]
    orr ecx, ecx, #1                // ZF clear
    cmp ecx, #0
    POP x30
    ret
1:  ldr t0, [r8, #48]
    add t0, t0, #1
    str t0, [r8, #48]
    ldr t0, [r8, #48]
    cmp t0, #JC_WS
    b.hi 2f
    uxtb t0w, eax                   // ZF set
    uxtb t1w, eax
    cmp t0w, t1w
    POP x30
    ret
2:  add sp, sp, #16                 // too much of it: the byte is refused
.Lj_bad:
    cmn xzr, xzr
    POP x30
    ret
.Lj_good:
    cmp xzr, xzr
    POP x30
    ret
.Lj_top:
                                    // the answer begins with the object
    uxtb t0w, eax
    cmp t0w, #'{'
    b.ne .Lj_bad
    b .Lj_open_obj
.Lj_arr0:
    bl .Lj_ws
    b.eq .Lj_good
    uxtb t0w, eax
    cmp t0w, #']'
    b.eq .Lj_close_arr
    b .Lj_val
.Lj_value:
    bl .Lj_ws
    b.eq .Lj_good
.Lj_val:
    uxtb t0w, eax
    cmp t0w, #'{'
    b.eq .Lj_open_obj
    uxtb t0w, eax
    cmp t0w, #'['
    b.eq .Lj_open_arr
    uxtb t0w, eax
    cmp t0w, #'"'
    b.ne 1f
    str xzr, [r8, #32]
    mov t0, #JM_STR
    str t0, [r8]
    b .Lj_good
1:  uxtb t0w, eax
    cmp t0w, #'-'
    b.ne 2f
    mov t0, #JM_MINUS
    str t0, [r8]
    b .Lj_good
2:  uxtb t0w, eax
    cmp t0w, #'0'
    b.ne 3f
    mov t0, #JM_ZERO
    str t0, [r8]
    b .Lj_good
3:  sub ecx, eax, #49
    uxtb t0w, ecx
    cmp t0w, #8
    b.hi 4f
    mov t0, #JM_INT
    str t0, [r8]
    b .Lj_good
4:  LA rcx, jc_true
    uxtb t0w, eax
    cmp t0w, #'t'
    b.eq 5f
    LA rcx, jc_false
    uxtb t0w, eax
    cmp t0w, #'f'
    b.eq 5f
    LA rcx, jc_null
    uxtb t0w, eax
    cmp t0w, #'n'
    b.ne .Lj_bad
5:  str rcx, [r8, #40]
    mov t0, #JM_LIT
    str t0, [r8]
    b .Lj_good
.Lj_open_obj:
    mov ecx, #1
    mov t0, #JM_OBJ0
    str t0, [r8]
    b 1f
.Lj_open_arr:
    mov ecx, #0
    mov t0, #JM_ARR0
    str t0, [r8]
1:  ldr t0, [r8, #16]
    cmp t0, #JC_DEPTH
    b.hs .Lj_bad
    ldr t0, [r8, #16]
    add t0, t0, #1
    str t0, [r8, #16]
    ldr rdx, [r8, #24]
    add rdx, rdx, rdx
    orr rdx, rdx, rcx
    str rdx, [r8, #24]
    b .Lj_good
.Lj_close_obj:
    mov ecx, #1
    b 1f
.Lj_close_arr:
    mov ecx, #0
1:  ldr t0, [r8, #16]
    cbz t0, .Lj_bad
    ldr rdx, [r8, #24]
    and edx, edx, #1
    cmp edx, ecx
    b.ne .Lj_bad
    ldr t0, [r8, #24]
    lsr t0, t0, #1
    str t0, [r8, #24]
    mov t0, #JM_AFTER
    str t0, [r8]
    ldr t0, [r8, #16]
    subs t0, t0, #1
    str t0, [r8, #16]
    b.ne .Lj_good
    mov t0, #JM_DONE
    str t0, [r8]
    b .Lj_good
.Lj_obj0:
    bl .Lj_ws
    b.eq .Lj_good
    uxtb t0w, eax
    cmp t0w, #'}'
    b.eq .Lj_close_obj
    b 1f
.Lj_key:
    bl .Lj_ws
    b.eq .Lj_good
1:  uxtb t0w, eax
    cmp t0w, #'"'
    b.ne .Lj_bad
    mov t0, #1
    str t0, [r8, #32]
    mov t0, #JM_STR
    str t0, [r8]
    b .Lj_good
.Lj_colon:
    bl .Lj_ws
    b.eq .Lj_good
    uxtb t0w, eax
    cmp t0w, #':'
    b.ne .Lj_bad
    mov t0, #JM_VALUE
    str t0, [r8]
    b .Lj_good
.Lj_after:
    bl .Lj_ws
    b.eq .Lj_good
.Lj_aft:
    uxtb t0w, eax
    cmp t0w, #'}'
    b.eq .Lj_close_obj
    uxtb t0w, eax
    cmp t0w, #']'
    b.eq .Lj_close_arr
    uxtb t0w, eax
    cmp t0w, #','
    b.ne .Lj_bad
    mov t0, #JM_VALUE
    str t0, [r8]
    ldr t0, [r8, #24]
    tbz t0, #0, .Lj_good
    mov t0, #JM_KEY
    str t0, [r8]
    b .Lj_good
.Lj_str:
    uxtb t0w, eax
    cmp t0w, #'"'
    b.ne 1f
    mov t0, #JM_AFTER
    str t0, [r8]
    ldr t0, [r8, #32]
    cbz t0, .Lj_good
    mov t0, #JM_COLON
    str t0, [r8]
    b .Lj_good
1:  uxtb t0w, eax
    cmp t0w, #0x5c
    b.ne 2f
    mov t0, #JM_ESC
    str t0, [r8]
    b .Lj_good
2:  uxtb t0w, eax
    cmp t0w, #0x20
    b.lo .Lj_bad
    uxtb t0w, eax
    cmp t0w, #0x80
    b.lo .Lj_good
    mov ecx, #1                     // a character of several bytes
    uxtb t0w, eax
    cmp t0w, #0xc2
    b.lo .Lj_bad
    uxtb t0w, eax
    cmp t0w, #0xe0
    b.lo 3f
    mov ecx, #2
    uxtb t0w, eax
    cmp t0w, #0xf0
    b.lo 3f
    mov ecx, #3
    uxtb t0w, eax
    cmp t0w, #0xf4
    b.hi .Lj_bad
3:  str rcx, [r8, #8]
    mov t0, #JM_UTF
    str t0, [r8]
    b .Lj_good
.Lj_utf:
    bfi rcx, rax, #0, #8
    and t0w, ecx, #0xc0
    bfi rcx, t0, #0, #8
    uxtb t0w, ecx
    cmp t0w, #0x80
    b.ne .Lj_bad
    ldr t0, [r8, #8]
    subs t0, t0, #1
    str t0, [r8, #8]
    b.ne .Lj_good
    mov t0, #JM_STR
    str t0, [r8]
    b .Lj_good
.Lj_esc:
    mov t0, #JM_STR
    str t0, [r8]
    uxtb t0w, eax
    cmp t0w, #'"'
    b.eq .Lj_good
    uxtb t0w, eax
    cmp t0w, #0x5c
    b.eq .Lj_good
    uxtb t0w, eax
    cmp t0w, #'/'
    b.eq .Lj_good
    uxtb t0w, eax
    cmp t0w, #'b'
    b.eq .Lj_good
    uxtb t0w, eax
    cmp t0w, #'f'
    b.eq .Lj_good
    uxtb t0w, eax
    cmp t0w, #'n'
    b.eq .Lj_good
    uxtb t0w, eax
    cmp t0w, #'r'
    b.eq .Lj_good
    uxtb t0w, eax
    cmp t0w, #'t'
    b.eq .Lj_good
    uxtb t0w, eax
    cmp t0w, #'u'
    b.ne .Lj_bad
    mov t0, #4
    str t0, [r8, #8]
    mov t0, #JM_HEX
    str t0, [r8]
    b .Lj_good
.Lj_hex:
    sub ecx, eax, #48
    uxtb t0w, ecx
    cmp t0w, #9
    b.ls 1f
    bfi rcx, rax, #0, #8
    orr t0w, ecx, #0x20
    bfi rcx, t0, #0, #8
    sub t0w, ecx, #'a'
    bfi rcx, t0, #0, #8
    uxtb t0w, ecx
    cmp t0w, #5
    b.hi .Lj_bad
1:  ldr t0, [r8, #8]
    subs t0, t0, #1
    str t0, [r8, #8]
    b.ne .Lj_good
    mov t0, #JM_STR
    str t0, [r8]
    b .Lj_good
.Lj_minus:
    uxtb t0w, eax
    cmp t0w, #'0'
    b.ne 1f
    mov t0, #JM_ZERO
    str t0, [r8]
    b .Lj_good
1:  sub ecx, eax, #49
    uxtb t0w, ecx
    cmp t0w, #8
    b.hi .Lj_bad
    mov t0, #JM_INT
    str t0, [r8]
    b .Lj_good
.Lj_int:
    sub ecx, eax, #48
    uxtb t0w, ecx
    cmp t0w, #9
    b.ls .Lj_good
.Lj_zero:
    uxtb t0w, eax
    cmp t0w, #'.'
    b.ne .Lj_frac_e
    mov t0, #JM_DOT
    str t0, [r8]
    b .Lj_good
.Lj_dot:
    sub ecx, eax, #48
    uxtb t0w, ecx
    cmp t0w, #9
    b.hi .Lj_bad
    mov t0, #JM_FRAC
    str t0, [r8]
    b .Lj_good
.Lj_frac:
    sub ecx, eax, #48
    uxtb t0w, ecx
    cmp t0w, #9
    b.ls .Lj_good
.Lj_frac_e:
    bfi rcx, rax, #0, #8
    orr t0w, ecx, #0x20
    bfi rcx, t0, #0, #8
    uxtb t0w, ecx
    cmp t0w, #'e'
    b.ne .Lj_num_end
    mov t0, #JM_E
    str t0, [r8]
    b .Lj_good
.Lj_e:
    uxtb t0w, eax
    cmp t0w, #'+'
    b.eq 1f
    uxtb t0w, eax
    cmp t0w, #'-'
    b.ne .Lj_esign
1:  mov t0, #JM_ESIGN
    str t0, [r8]
    b .Lj_good
.Lj_esign:
    sub ecx, eax, #48
    uxtb t0w, ecx
    cmp t0w, #9
    b.hi .Lj_bad
    mov t0, #JM_EXP
    str t0, [r8]
    b .Lj_good
.Lj_exp:
    sub ecx, eax, #48
    uxtb t0w, ecx
    cmp t0w, #9
    b.ls .Lj_good
.Lj_num_end:
                                    // the number is over: the byte is what comes after a value
    mov t0, #JM_AFTER
    str t0, [r8]
    str xzr, [r8, #48]
    b .Lj_after
.Lj_lit:
    ldr rcx, [r8, #40]
    uxtb t0w, eax
    ldrb t1w, [rcx]
    cmp t0w, t1w
    b.ne .Lj_bad
    add rcx, rcx, #1
    str rcx, [r8, #40]
    ldrb t0w, [rcx]
    cbnz t0w, .Lj_good
    mov t0, #JM_AFTER
    str t0, [r8]
    b .Lj_good

# The reader before the first token of an answer.
jc_reset:
    LA rdi, jc_st
    mov eax, #0
    mov ecx, #7
    REP_STOSQ
    ret

# May token edi come next?  -> eax = 1 yes, 0 no.  Clobbers rcx, rdx, rsi, rdi, r8, r9.
jc_tok:
    PUSH x30
    mov eax, edi
    adrp t1, jc_end1
    ldr t0, [t1, :lo12:jc_end1]
    cmp rax, t0
    b.eq 1f
    adrp t1, jc_end2
    ldr t0, [t1, :lo12:jc_end2]
    cmp rax, t0
    b.ne 2f
1:  mov eax, #0                     // the end of the answer: when the object is complete
    adrp t1, jc_st
    ldr t0, [t1, :lo12:jc_st]
    cmp t0, #JM_DONE
    cset t0w, eq
    bfi eax, t0w, #0, #8
    POP x30
    ret
2:  adrp t1, jc_spec
    ldr t0, [t1, :lo12:jc_spec]
    cmp rax, t0
    b.hs 8f
    adrp t1, jc_st
    ldr t0, [t1, :lo12:jc_st]
    cmp t0, #JM_DONE
    b.eq 8f
    LA rsi, jc_st
    LA rdi, jc_tmp
    mov ecx, #7
    REP_MOVSQ
    mov edi, eax
    bl tok_piece
    cbz rdx, 8f
    mov rsi, rax
    add r9, rax, rdx
    LA r8, jc_tmp
3:  ldrb t0w, [rsi]
    bfi rax, t0, #0, #8
    bl jc_step
    b.lo 8f
    add rsi, rsi, #1
    cmp rsi, r9
    b.lo 3b
    mov eax, #1
    POP x30
    ret
8:  mov eax, #0
    POP x30
    ret

# The same question for the sampler: token eax -> ZF set when it may not come.
# Changes no register.
jc_ok:
    PUSH x30
    PUSH rax
    PUSH rcx
    PUSH rdx
    PUSH rsi
    PUSH rdi
    PUSH r8
    PUSH r9
    PUSH r10
    PUSH r11
    mov edi, eax
    adrp t1, tg_on
    ldr t0, [t1, :lo12:tg_on]
    cbnz t0, 1f
    bl dnc_tok                      // jc_tok, and more for another model (zzchat.s)
    b 2f
1:  bl tg_tok
2:  cmp eax, #0
    POP r11
    POP r10
    POP r9
    POP r8
    POP rdi
    POP rsi
    POP rdx
    POP rcx
    POP rax
    POP x30
    ret

# Token edi was chosen: the reader takes its bytes.  Clobbers rax, rcx, rdx, rsi, rdi, r8, r9.
jc_take:
    PUSH x30
    adrp t1, tg_on
    ldr t0, [t1, :lo12:tg_on]
    cbnz t0, tg_take
    mov eax, edi
    adrp t1, jc_spec
    ldr t0, [t1, :lo12:jc_spec]
    cmp rax, t0
    b.hs 9f
    bl tok_piece
    cbz rdx, 9f
    mov rsi, rax
    add r9, rax, rdx
    LA r8, jc_st
1:  ldrb t0w, [rsi]
    bfi rax, t0, #0, #8
    bl jc_step
    b.lo 9f
    add rsi, rsi, #1
    cmp rsi, r9
    b.lo 1b
9:  POP x30
    ret

# ---- tool calls under the grammar of llama.cpp ----
# With tools in the request and tool_choice not "none", llama.cpp's server samples under a
# grammar built from the tool list (common/parsers/qwen3-coder.cpp): a call is
# <tool_call> "\n<function=" NAME ">\n" ARG* "</function>\n" </tool_call>
# ARG = "<parameter=" PARAM ">\n" VALUE "\n</parameter>\n"
# with NAME one of the tools, the required parameters of the tool first, each once and in
# any order, then any of the optional ones; VALUE is any text when the parameter's schema
# allows a string, else one JSON value of a type the schema allows.  Before the first call
# the answer is free text; after a call only white space and (when further calls may
# follow) another call; with tool_choice "required" or a named function the answer cannot
# end without a call.  The same here: tg_feed is that grammar as a reader of the tokens,
# and the sampler asks it, as it asks the reader of JSON (jc_ok, jc_take).  Where
# llama.cpp checks a JSON value against the whole schema, this checks its type only.
.equ TG_CONTENT, 0                  // states of the reader
.equ TG_LIT, 1                      // a fixed text, then the state TS_LN
.equ TG_FNAME, 2                    // the name of the tool
.equ TG_ARGS, 3                     // '<' of a parameter or of the end of the function
.equ TG_ARGS2, 4                    // 'p' or '/' after it
.equ TG_PNAME, 5                    // the name of a parameter
.equ TG_VSTR, 6                     // a value that is text, to "\n</parameter>\n"
.equ TG_VJSON, 7                    // a value that is JSON
.equ TG_VTAIL, 8                    // white space after it, then "</parameter>\n"
.equ TG_ETC, 9                      // the token </tool_call>
.equ TG_AFTER, 10                   // after a call
.section .rodata
.balign 4
tg_jt:
    .long .Lg_good - tg_jt, .Lg_lit - tg_jt, .Lg_fname - tg_jt, .Lg_args - tg_jt
    .long .Lg_args2 - tg_jt, .Lg_pname - tg_jt, .Lg_vstr - tg_jt, .Lg_vjson - tg_jt
    .long .Lg_vtail - tg_jt, .Lg_bad - tg_jt, .Lg_after - tg_jt
tg_l_fn:
    .asciz "\n<function="
tg_l_nl:
    .asciz "\n"
tg_l_par:
    .asciz "arameter="
tg_l_efn:
    .asciz "function>\n"
tg_l_epar:
    .asciz "/parameter>\n"
tg_vend:
    .asciz "\n</parameter>\n"
.text

# The reader before the first token of an answer.  Clobbers rax, rcx, rdi.
tg_reset:
    LA rdi, tg_st
    mov eax, #0
    mov ecx, #(TS_SIZE/8)
    REP_STOSQ
    mov t0, #-1
    adrp t1, tg_st+TS_TOOL
    str t0, [t1, :lo12:tg_st+TS_TOOL]
    ret

# tool_choice "required" or a function's name: the prompt already opens the call (chat.s,
# force_tool), with "<tool_call>" (edi = 1) or with the line that names the function as
# well (edi = 2; the table then holds that tool only).  Clobbers rax.
tg_forced:
    adrp t1, tg_on
    ldr t0, [t1, :lo12:tg_on]
    cbz t0, 9f
    cmp edi, #2
    b.eq 2f
    LA rax, tg_l_fn
    adrp t0, tg_st+TS_LP
    str rax, [t0, :lo12:tg_st+TS_LP]
    mov t0, #TG_FNAME
    adrp t1, tg_st+TS_LN
    str t0, [t1, :lo12:tg_st+TS_LN]
    mov t0, #TG_LIT
    adrp t1, tg_st+TS_ST
    str t0, [t1, :lo12:tg_st+TS_ST]
    adrp t0, tg_st+TS_NLEN
    str xzr, [t0, :lo12:tg_st+TS_NLEN]
    ret
2:  adrp t0, tg_st+TS_TOOL
    str xzr, [t0, :lo12:tg_st+TS_TOOL]
    adrp t0, tg_st+TS_SEEN
    str xzr, [t0, :lo12:tg_st+TS_SEEN]
    mov t0, #TG_ARGS
    adrp t1, tg_st+TS_ST
    str t0, [t1, :lo12:tg_st+TS_ST]
9:  ret

# The bytes the reader takes next, as a set of 256 bits (tg_fs): a token whose first byte
# is not among them cannot come.  Built for the state the reader is in, before a token is
# sampled inside a tool call; the first time also tok_fb, the first byte of every token
# (0 for a token without bytes, which the reader refuses anyway).
# Clobbers all caller-saved registers.
tg_first:
    PUSH x30
    PUSH rbx
    PUSH r12
    LA t1, tok_fb
    ldr t0, [t1]
    cbnz t0, 2f
    adrp t0, n_vocab
    ldr rdi, [t0, :lo12:n_vocab]
    bl alloc
    LA t0, tok_fb
    str rax, [t0]
    mov r12, rax
    mov ebx, #0
1:  mov rdi, rbx
    bl tok_piece
    mov ecx, #0
    cbz rdx, 11f
    ldrb ecx, [rax]
11: strb ecx, [r12, rbx]
    add rbx, rbx, #1
    adrp t1, n_vocab
    ldr t0, [t1, :lo12:n_vocab]
    cmp rbx, t0
    b.lo 1b
2:  movi v0.4s, #0
    LA t0, tg_fs
    str q0, [t0]
    LA t0, tg_fs+16
    str q0, [t0]
    mov ebx, #0
3:  LA rsi, tg_st
    LA rdi, tg_tmp
    mov ecx, #(TS_SIZE/8)
    REP_MOVSQ
    LA r8, tg_tmp
    bfi rax, rbx, #0, #8
    bl tg_byte
    b.lo 4f
    LA t2, tg_fs
    lsr t0, rbx, #5
    add t1, t2, t0, lsl #2
    ldr t3w, [t1]
    mov t4w, #1
    lsl t4w, t4w, ebx
    orr t3w, t3w, t4w
    str t3w, [t1]
4:  add ebx, ebx, #1
    cmp ebx, #256
    b.lo 3b
    POP r12
    POP rbx
    POP x30
    ret

# May token edi come next?  -> eax = 1 yes, 0 no.  Clobbers rcx, rdx, rsi, rdi, r8, r9,
# r10, r11.
tg_tok:
    PUSH x30
    adrp t1, tg_st+TS_ST
    ldr t0, [t1, :lo12:tg_st+TS_ST]
    cbnz t0, 1f
    mov eax, edi                    // free text: only the tokens that change something
    adrp t1, jc_end1
    ldr t0, [t1, :lo12:jc_end1]
    cmp rax, t0
    b.eq 1f
    adrp t1, jc_end2
    ldr t0, [t1, :lo12:jc_end2]
    cmp rax, t0
    b.eq 1f
    adrp t1, id_tc
    ldr t0w, [t1, :lo12:id_tc]
    cmp edi, t0w
    b.eq 1f
    adrp t1, id_etc
    ldr t0w, [t1, :lo12:id_etc]
    cmp edi, t0w
    b.eq 1f
    mov eax, #1
    POP x30
    ret
1:  PUSH rdi
    LA rsi, tg_st
    LA rdi, tg_tmp
    mov ecx, #(TS_SIZE/8)
    REP_MOVSQ
    POP rdi
    LA r8, tg_tmp
    bl tg_feed
    cset eax, hs
    POP x30
    ret

# Token edi was chosen: the reader takes it.  Clobbers rax, rcx, rdx, rsi, rdi, r8 - r11.
tg_take:
    LA r8, tg_st
    b .Ltg_feed_in

# The reader at r8 takes token edi -> carry set when the token cannot come here (the
# reader is then in no defined state).  Clobbers rax, rcx, rdx, rsi, rdi, r9, r10, r11.
tg_feed:
    PUSH x30
.Ltg_feed_in:
    PUSH rbx
    PUSH r12
    mov ebx, edi
    mov rax, rbx
    adrp t1, jc_end1
    ldr t0, [t1, :lo12:jc_end1]
    cmp rax, t0
    b.eq 50f
    adrp t1, jc_end2
    ldr t0, [t1, :lo12:jc_end2]
    cmp rax, t0
    b.eq 50f
    adrp t1, id_tc
    ldr t0w, [t1, :lo12:id_tc]
    cmp ebx, t0w
    b.eq 60f
    adrp t1, id_etc
    ldr t0w, [t1, :lo12:id_etc]
    cmp ebx, t0w
    b.eq 70f
    ldr t0, [r8]
    cbz t0, 90f                     // free text: any other token
    adrp t1, jc_spec
    ldr t0, [t1, :lo12:jc_spec]
    cmp rbx, t0
    b.hs 91f                        // in a call: no other special token
    mov edi, ebx
    bl tok_piece
    cbz rdx, 91f
    mov r12, rax
    add r9, rax, rdx
1:  ldrb t0w, [r12]
    bfi rax, t0, #0, #8
    bl tg_byte
    b.lo 91f
    add r12, r12, #1
    cmp r12, r9
    b.lo 1b
    b 90f
50: ldr rax, [r8]                   // the end of the answer: after a call, or in free text
    cmp rax, #TG_AFTER              // when no call is required
    b.eq 90f
    cbnz rax, 91f
    adrp t1, tg_min
    ldr t0, [t1, :lo12:tg_min]
    cbz t0, 90f
    b 91f
60: ldr rax, [r8]                   // <tool_call>: in free text, or after a call when
                                    // further calls may follow
    cbz rax, 61f
    cmp rax, #TG_AFTER
    b.ne 91f
    adrp t1, tg_par
    ldr t0, [t1, :lo12:tg_par]
    cbz t0, 91f
61: LA rax, tg_l_fn
    str rax, [r8, #TS_LP]
    mov t0, #TG_FNAME
    str t0, [r8, #TS_LN]
    mov t0, #TG_LIT
    str t0, [r8]
    str xzr, [r8, #TS_NLEN]
    b 90f
70: ldr t0, [r8]                    // </tool_call>: where the function ended
    cmp t0, #TG_ETC
    b.ne 91f
    ldr t0, [r8, #TS_CALLS]
    add t0, t0, #1
    str t0, [r8, #TS_CALLS]
    mov t0, #TG_AFTER
    str t0, [r8]
    str xzr, [r8, #TS_WS]
90: cmp xzr, xzr
    POP r12
    POP rbx
    POP x30
    ret
91: cmn xzr, xzr
    POP r12
    POP rbx
    POP x30
    ret

# The reader at r8 takes the byte al -> carry set when it cannot come here.  Keeps r8, r9,
# r12, rbx.  Clobbers rax, rcx, rdx, rsi, rdi, r10, r11.
tg_byte:
    PUSH x30
    uxtb r11d, eax
    ldr rcx, [r8]
    LA rdx, tg_jt
    ldrsw rcx, [rdx, rcx, lsl #2]
    add rcx, rcx, rdx
    br rcx
.Lg_good:
    cmp xzr, xzr
    POP x30
    ret
.Lg_bad:
    cmn xzr, xzr
    POP x30
    ret
.Lg_lit:
    ldr rcx, [r8, #TS_LP]
    ldrb t0w, [rcx]
    cmp r11d, t0w
    b.ne .Lg_bad
    add rcx, rcx, #1
    str rcx, [r8, #TS_LP]
    ldrb t0w, [rcx]
    cbnz t0w, .Lg_good
    ldr rcx, [r8, #TS_LN]
    str rcx, [r8]
    b .Lg_good
.Lg_fname:
    cmp r11d, #'>'
    b.ne 1f
    PUSH r11
    mov r11, #-1
    bl tg_tool_scan                 // a tool of exactly this name?
    POP r11
    tbz rax, #63, 5f
1:  bl tg_tool_scan                 // a tool whose name goes on with this byte?
    tbnz rax, #63, .Lg_bad
    b .Lg_append
5:  str rax, [r8, #TS_TOOL]
    str xzr, [r8, #TS_SEEN]
    LA rcx, tg_l_nl
    str rcx, [r8, #TS_LP]
    mov t0, #TG_ARGS
    str t0, [r8, #TS_LN]
    mov t0, #TG_LIT
    str t0, [r8]
    b .Lg_good
.Lg_append:
                                    // the byte to the name so far: rsi = the name in the
    ldr rcx, [r8, #TS_NLEN]         // table that begins with both (tg_cmp)
    cmp rcx, #511                   // (none is as long, see tg_build)
    b.hs .Lg_bad
    str rsi, [r8, #TS_NBUF]
    ldr t0, [r8, #TS_NLEN]
    add t0, t0, #1
    str t0, [r8, #TS_NLEN]
    b .Lg_good
.Lg_args:
    cmp r11d, #'<'
    b.ne .Lg_bad
    mov t0, #TG_ARGS2
    str t0, [r8]
    b .Lg_good
.Lg_args2:
    cmp r11d, #'p'
    b.ne 1f
    LA rcx, tg_l_par
    str rcx, [r8, #TS_LP]
    mov t0, #TG_PNAME
    str t0, [r8, #TS_LN]
    mov t0, #TG_LIT
    str t0, [r8]
    str xzr, [r8, #TS_NLEN]
    b .Lg_good
1:  cmp r11d, #'/'                  // the end of the function: when every required
    b.ne .Lg_bad                    // parameter is there
    bl tg_tool_ent
    ldr rcx, [rax, #16]
    ldr t0, [r8, #TS_SEEN]
    cmp rcx, t0
    b.ne .Lg_bad
    LA rcx, tg_l_efn
    str rcx, [r8, #TS_LP]
    mov t0, #TG_ETC
    str t0, [r8, #TS_LN]
    mov t0, #TG_LIT
    str t0, [r8]
    b .Lg_good
.Lg_pname:
    cmp r11d, #'>'
    b.ne 1f
    PUSH r11
    mov r11, #-1
    bl tg_par_scan
    POP r11
    tbz rax, #63, 5f
1:  bl tg_par_scan
    tbnz rax, #63, .Lg_bad
    b .Lg_append
5:  adrp t0, tg_tab                 // parameter rax: its types, and whether it is one of
    ldr r10, [t0, :lo12:tg_tab]
    mov rcx, rax                    // the required ones
    lsl rcx, rcx, #4
    add rcx, rcx, r10
    ldr edx, [rcx, #(TG_POFF+8)]
    str rdx, [r8, #TS_MASK]
    ldr t0w, [rcx, #(TG_POFF+12)]
    cbz t0w, 6f
    PUSH rax
    bl tg_tool_ent
    POP rcx
    ldr edx, [rax, #8]
    sub rcx, rcx, rdx               // its place among the tool's parameters
    mov edx, #1
    lsl rdx, rdx, rcx
    ldr t0, [r8, #TS_SEEN]
    orr t0, t0, rdx
    str t0, [r8, #TS_SEEN]
6:  str xzr, [r8, #TS_VPOS]
    mov eax, #0
    str rax, [r8, #TS_JS]
    str rax, [r8, #(TS_JS+8)]
    str rax, [r8, #(TS_JS+16)]
    str rax, [r8, #(TS_JS+24)]
    str rax, [r8, #(TS_JS+32)]
    str rax, [r8, #(TS_JS+40)]
    str rax, [r8, #(TS_JS+48)]
    mov t0, #JM_VALUE
    str t0, [r8, #TS_JS]
    LA rcx, tg_l_nl
    str rcx, [r8, #TS_LP]
    mov t0, #TG_LIT
    str t0, [r8]
    mov t0, #TG_VSTR
    str t0, [r8, #TS_LN]
    ldr t0, [r8, #TS_MASK]
    tbnz t0, #6, .Lg_good
    mov t0, #TG_VJSON
    str t0, [r8, #TS_LN]
    b .Lg_good
.Lg_vstr:
                                    // any byte; "\n</parameter>\n" ends the value
    ldr rcx, [r8, #TS_VPOS]
    LA rdx, tg_vend
    ldrb t0w, [rdx, rcx]
    cmp r11d, t0w
    b.ne 1f
    add rcx, rcx, #1
    str rcx, [r8, #TS_VPOS]
    ldrb t0w, [rdx, rcx]
    cbnz t0w, .Lg_good
    mov t0, #TG_ARGS
    str t0, [r8]
    b .Lg_good
1:  mov ecx, #0                     // ("\n" occurs in it only at the start and the end)
    cmp r11d, #10
    b.ne 2f
    mov ecx, #1
2:  str rcx, [r8, #TS_VPOS]
    b .Lg_good
.Lg_vjson:
    ldr t0, [r8, #(TS_JS+16)]
    cbnz t0, 5f                     // inside an object or array: the reader of JSON
    ldr rax, [r8, #TS_JS]
    cmp rax, #JM_VALUE
    b.ne 2f
    cmp r11d, #' '                  // before the value: white space (the reader counts it),
    b.eq 5f                         // then the first byte must be of an allowed type
    cmp r11d, #10
    b.eq 5f
    cmp r11d, #9
    b.eq 5f
    cmp r11d, #13
    b.eq 5f
    mov edx, #0
    mov ecx, #2
    cmp r11d, #'{'
    csel edx, ecx, edx, eq
    mov ecx, #4
    cmp r11d, #'['
    csel edx, ecx, edx, eq
    mov ecx, #8
    cmp r11d, #'-'
    csel edx, ecx, edx, eq
    sub eax, r11d, #48
    cmp eax, #9
    csel edx, ecx, edx, ls
    mov ecx, #16
    cmp r11d, #'t'
    csel edx, ecx, edx, eq
    cmp r11d, #'f'
    csel edx, ecx, edx, eq
    mov ecx, #32
    cmp r11d, #'n'
    csel edx, ecx, edx, eq
    ldr t0, [r8, #TS_MASK]
    tst rdx, t0
    b.eq .Lg_bad
    b 5f
2:  cmp rax, #JM_ZERO               // a number of the top level that may end here:
    b.eq 3f                         // does this byte go on with it?
    cmp rax, #JM_INT
    b.eq 3f
    cmp rax, #JM_FRAC
    b.eq 3f
    cmp rax, #JM_EXP
    b.ne 5f
3:  sub ecx, r11d, #48
    cmp ecx, #9
    b.hi 31f
    cmp rax, #JM_ZERO
    b.ne 5f
    b 4f
31: cmp r11d, #'.'
    b.ne 32f
    cmp rax, #JM_FRAC
    b.hs 4f
    b 5f
32: bfi rcx, r11, #0, #8
    orr t0w, ecx, #0x20
    bfi rcx, t0, #0, #8
    uxtb t0w, ecx
    cmp t0w, #'e'
    b.ne 4f
    cmp rax, #JM_EXP
    b.ne 5f
4:  mov t0, #TG_VTAIL               // the number ended before this byte
    str t0, [r8]
    str xzr, [r8, #TS_WS]
    str xzr, [r8, #TS_NL]
    b .Lg_vtail
5:  PUSH r8
    add r8, r8, #TS_JS
    bfi rax, r11, #0, #8
    bl jc_step
    POP r8
    b.lo .Lg_bad
    ldr t0, [r8, #(TS_JS+16)]
    cbnz t0, .Lg_good
    ldr rax, [r8, #TS_JS]           // a complete value at the top level
    cmp rax, #JM_AFTER
    b.eq 6f
    cmp rax, #JM_DONE
    b.ne .Lg_good
6:  mov t0, #TG_VTAIL
    str t0, [r8]
    str xzr, [r8, #TS_WS]
    str xzr, [r8, #TS_NL]
    b .Lg_good
.Lg_vtail:
    cmp r11d, #'<'
    b.ne 1f
    ldr t0, [r8, #TS_NL]            // "</parameter>\n" after a "\n"
    cbz t0, .Lg_bad
    LA rcx, tg_l_epar
    str rcx, [r8, #TS_LP]
    mov t0, #TG_ARGS
    str t0, [r8, #TS_LN]
    mov t0, #TG_LIT
    str t0, [r8]
    b .Lg_good
1:  mov ecx, #0
    cmp r11d, #10
    b.ne 2f
    mov ecx, #1
    b 3f
2:  cmp r11d, #' '
    b.eq 3f
    cmp r11d, #9
    b.eq 3f
    cmp r11d, #13
    b.ne .Lg_bad
3:  str rcx, [r8, #TS_NL]
.Lg_ws:
    ldr t0, [r8, #TS_WS]
    add t0, t0, #1
    str t0, [r8, #TS_WS]
    ldr t0, [r8, #TS_WS]
    cmp t0, #JC_WS
    b.hi .Lg_bad
    b .Lg_good
.Lg_after:
                                    // after a call: white space
    cmp r11d, #' '
    b.eq .Lg_ws
    cmp r11d, #10
    b.eq .Lg_ws
    cmp r11d, #9
    b.eq .Lg_ws
    cmp r11d, #13
    b.eq .Lg_ws
    b .Lg_bad

# The entry of the tool of the call -> rax.  Clobbers rdx.
tg_tool_ent:
    ldr rax, [r8, #TS_TOOL]
    lsl rax, rax, #5
    adrp t1, tg_tab
    ldr t0, [t1, :lo12:tg_tab]
    add rax, rax, t0
    ret

# The first tool whose name matches the name so far (TS_NBUF) -> rax, or -1: r11 = -1,
# a name equal to it; else a name that goes on with the byte r11.  rsi = that name.
# Clobbers rcx, rdx, rsi, rdi, r10.
tg_tool_scan:
    PUSH x30
    PUSH rbx
    adrp t0, tg_tab
    ldr r10, [t0, :lo12:tg_tab]
    mov ebx, #0
1:  adrp t1, tg_nt
    ldr t0, [t1, :lo12:tg_nt]
    cmp rbx, t0
    b.hs 8f
    mov rax, rbx
    lsl rax, rax, #5
    add t0, r10, rax
    ldr edx, [t0, #4]
    ldr esi, [r10, rax]
    add rsi, r10, rsi
    add rsi, rsi, #40960
    bl tg_cmp
    b.eq 9f
    add rbx, rbx, #1
    b 1b
8:  mov rbx, #-1
9:  mov rax, rbx
    POP rbx
    POP x30
    ret

# The same for the parameters of the tool of the call that may come now: the required
# ones not given yet, or, once all are there, the optional ones.
tg_par_scan:
    PUSH x30
    PUSH rbx
    PUSH r12
    PUSH r13
    bl tg_tool_ent
    mov r12, rax
    ldr ebx, [r12, #8]              // first parameter
    ldr r13d, [r12, #12]
    add r13, r13, rbx               // end
    adrp t0, tg_tab
    ldr r10, [t0, :lo12:tg_tab]
1:  cmp rbx, r13
    b.hs 8f
    mov rax, rbx
    lsl rax, rax, #4
    add rax, rax, r10
    ldr rcx, [r12, #16]
    ldr t0, [r8, #TS_SEEN]
    cmp rcx, t0
    b.eq 2f
    ldr t0w, [rax, #(TG_POFF+12)]   // required ones are missing: only those, once each
    cbz t0w, 7f
    mov ecx, ebx
    ldr t0w, [r12, #8]
    sub ecx, ecx, t0w
    ldr rdx, [r8, #TS_SEEN]
    lsr rdx, rdx, rcx
    tbnz edx, #0, 7f
    b 3f
2:  ldr t0w, [rax, #(TG_POFF+12)]   // all there: the optional ones
    cbnz t0w, 7f
3:  ldr edx, [rax, #(TG_POFF+4)]
    ldr esi, [rax, #TG_POFF]
    add rsi, r10, rsi
    add rsi, rsi, #40960
    bl tg_cmp
    b.eq 9f
7:  add rbx, rbx, #1
    b 1b
8:  mov rbx, #-1
9:  mov rax, rbx
    POP r13
    POP r12
    POP rbx
    POP x30
    ret

# rsi = a name, rdx = its length -> ZF set when it matches the name so far (see
# tg_tool_scan).  Clobbers rax, rcx, rdi.
tg_cmp:
    ldr rcx, [r8, #TS_NLEN]
    cmn r11, #1
    b.ne 1f
    cmp rdx, rcx
    b.ne 9f
    b 2f
1:  cmp rdx, rcx
    b.ls 8f
    uxtb t0w, r11d
    ldrb t1w, [rsi, rcx]
    cmp t0w, t1w
    b.ne 9f
2:  ldr rdi, [r8, #TS_NBUF]
3:  cbz rcx, 7f
    sub rcx, rcx, #1
    ldrb eax, [rdi, rcx]
    ldrb t0w, [rsi, rcx]
    cmp eax, t0w
    b.ne 9f
    b 3b
7:  uxtb t0w, eax
    uxtb t1w, eax
    cmp t0w, t1w
    ret
8:  cmp sp, #0                      // ZF clear
9:  ret

# The same choice from any logits: rsi = logits, rcx = their number, rdx = address of the
# random state to use and advance (one step per call; untouched when greedy).
sample_from:
    PUSH x30
.Lsample_from_in:
    PUSH rbx
    PUSH r12
    PUSH r13
    mov r13, rdx
    movi v0.4s, #0
    adrp t0, smp_temp
    ldr s31, [t0, :lo12:smp_temp]
    fcmp s0, s31
    b.lt 3f
    ldr s0, [rsi]                   // greedy
    mov edx, #0
    mov eax, #1
    adrp t1, jc_chk
    ldr t0, [t1, :lo12:jc_chk]
    cbz t0, 1f
    mov eax, #0xff800000            // with a constraint: the largest logit among the tokens
    fmov s0, eax                    // that are allowed
    mov eax, #0
1:  LA t1, smp_plain                // eight at a time while none is larger (the scan
    ldr t0, [t1]
    cbnz t0, 22f                    // of 248,320 logits one by one was a million cycles a
    add r8, rax, #8                 // token); the one that is larger goes the old way,
# which asks a constraint only then
    cmp r8, rcx
    b.hi 22f
    dup v2.4s, v0.s[0]
    mov v18.16b, v2.16b
21: add t0, rsi, rax, lsl #2
    ldp q1, q17, [t0]
    fcmgt v1.4s, v1.4s, v2.4s
    fcmgt v17.4s, v17.4s, v18.4s
    MOVMSK8 r9d, v1, v17, v31, b31, t0
    cbnz r9d, 22f
    mov rax, r8
    add r8, r8, #8
    cmp r8, rcx
    b.ls 21b
    cmp rax, rcx
    b.hs 23f
22: ldr s1, [rsi, rax, lsl #2]
    fcmp s1, s0
    b.le 2f
    adrp t1, jc_chk
    ldr t0, [t1, :lo12:jc_chk]
    cbz t0, 20f
    LA t1, tg_fs_on                 // inside a tool call: the first byte first (see below)
    ldr t0, [t1]
    cbz t0, 24f
    adrp t1, jc_spec
    ldr t0, [t1, :lo12:jc_spec]
    cmp rax, t0
    b.hs 24f
    LA t0, tok_fb
    ldr r8, [t0]
    ldrb r8d, [r8, rax]
    LA t2, tg_fs
    lsr t0, r8, #5
    add t1, t2, t0, lsl #2
    ldr t3w, [t1]
    lsr t4w, t3w, r8d
    tbz t4w, #0, 2f
24: bl jc_ok
    b.eq 2f
20: mov v0.16b, v1.16b
    mov edx, eax
2:  add rax, rax, #1
    cmp rax, rcx
    b.lo 1b
23: mov eax, edx
    b 19f
3:  adrp t0, smp_top_k              // the k largest logits, sorted downwards
    ldr r8d, [t0, :lo12:smp_top_k]
    sub eax, r8d, #1
    cmp eax, #TOPK_MAX
    b.lo 4f
    mov r8d, #TOPK_MAX
4:  LA r9, cand_l
    LA r10, cand_i
    mov r11d, #0                    // candidates so far
    mov eax, #0
5:  cmp r11d, r8d                   // with k candidates: eight at a time while none is
    b.lo 56f                        // above the smallest of them (a constraint is asked
    LA t1, smp_plain                // only about a token that is)
    ldr t0, [t1]
    cbnz t0, 52f
    add rdx, rax, #8
    cmp rdx, rcx
    b.hi 52f
    add t0, r9, r8, lsl #2
    sub t1, t0, #4
    ld1r {v1.4s}, [t1]
    mov v17.16b, v1.16b
53: add t0, rsi, rax, lsl #2
    ldp q0, q16, [t0]
    fcmgt v0.4s, v0.4s, v1.4s
    fcmgt v16.4s, v16.4s, v17.4s
    MOVMSK8 ebx, v0, v16, v31, b31, t0
    cbnz ebx, 52f
    mov rax, rdx
    add rdx, rdx, #8
    cmp rdx, rcx
    b.ls 53b
    cmp rax, rcx
    b.hs 54f
    b 52f
56: LA t1, tg_fs_on                 // fewer than k so far, inside a tool call: sixteen
    ldr t0, [t1]
    cbz t0, 52f                     // tokens at a time while the first byte of none is in
    add rdx, rax, #16               // the set (where fewer than k tokens may come at all,
    adrp t1, jc_spec                // the whole vocabulary is gone through like this)
    ldr t0, [t1, :lo12:jc_spec]
    cmp rdx, t0
    b.hi 52f
    cmp rdx, rcx
    b.hi 52f
    LA t0, tok_fb
    ldr rbx, [t0]
    ldr q0, [rbx, rax]
    ushr v1.8h, v0.8h, #3           // byte b: bit b & 7 of byte b >> 3 of the set
    LA t0, fb_0f
    ldr q31, [t0]
    and v1.16b, v1.16b, v31.16b
    LA t0, tg_fs
    ldr q2, [t0]
    tbl v2.16b, {v2.16b}, v1.16b
    LA t0, tg_fs+16
    ldr q3, [t0]
    tbl v3.16b, {v3.16b}, v1.16b
    cmlt v31.16b, v0.16b, #0
    bit v2.16b, v3.16b, v31.16b
    LA t0, fb_07
    ldr q31, [t0]
    and v1.16b, v0.16b, v31.16b
    LA t0, fb_bit
    ldr q3, [t0]
    tbl v3.16b, {v3.16b}, v1.16b
    and v31.16b, v2.16b, v3.16b
    umaxv s31, v31.4s
    fmov t0w, s31
    cmp t0w, #0
    b.ne 52f
    mov rax, rdx
    cmp rax, rcx
    b.lo 56b
    b 54f
52: ldr s0, [rsi, rax, lsl #2]
    cmp r11d, r8d
    b.lo 50f
    add t0, r9, r8, lsl #2
    ldr s31, [t0, #-4]
    fcmp s0, s31
    b.le 9f
50: adrp t1, jc_chk
    ldr t0, [t1, :lo12:jc_chk]
    cbz t0, 51f
    LA t1, tg_fs_on                 // inside a tool call few tokens may come, the list of
    ldr t0, [t1]
    cbz t0, 55f                     // candidates never fills, and every token of the
    adrp t1, jc_spec                // vocabulary was put to the reader (20 million cycles a
    ldr t0, [t1, :lo12:jc_spec]
    cmp rax, t0
    b.hs 55f                        // token): first its first byte against the set of tg_first
    LA t0, tok_fb
    ldr rdx, [t0]
    ldrb edx, [rdx, rax]
    LA t2, tg_fs
    lsr t0, rdx, #5
    add t1, t2, t0, lsl #2
    ldr t3w, [t1]
    lsr t4w, t3w, edx
    tbz t4w, #0, 9f
55: bl jc_ok                        // a constraint: only tokens that are allowed become candidates
    b.eq 9f
51: cmp r11d, r8d
    b.lo 6f
    sub edx, r8d, #1
    b 7f
6:  mov edx, r11d
    add r11d, r11d, #1
7:
                                    // insertion from the end
    cbz edx, 8f
    add t0, r9, rdx, lsl #2
    ldr s1, [t0, #-4]
    fcmp s1, s0
    b.ge 8f
    str s1, [r9, rdx, lsl #2]
    add t0, r10, rdx, lsl #2
    ldr ebx, [t0, #-4]
    str ebx, [r10, rdx, lsl #2]
    sub edx, edx, #1
    b 7b
8:  str s0, [r9, rdx, lsl #2]
    str eax, [r10, rdx, lsl #2]
9:  add rax, rax, #1
    cmp rax, rcx
    b.lo 5b
54: mov r12d, r11d                  // r12 = candidates kept
    LA rbx, cand_p                  // probabilities at temperature 1
    movi v5.4s, #0
    mov ecx, #0
10: ldr s0, [r9, rcx, lsl #2]
    ldr s31, [r9]
    fsub s0, s0, s31
    bl expf
    str s0, [rbx, rcx, lsl #2]
    fadd s5, s5, s0
    add ecx, ecx, #1
    cmp ecx, r12d
    b.lo 10b
    movi v4.4s, #0                  // top-p: shortest prefix with enough mass
    adrp t0, smp_top_p
    ldr s31, [t0, :lo12:smp_top_p]
    fmul s6, s5, s31
    mov ecx, #0
11: ldr s31, [rbx, rcx, lsl #2]
    fadd s4, s4, s31
    add ecx, ecx, #1
    fcmp s4, s6
    b.ge 12f
    cmp ecx, r12d
    b.lo 11b
12: mov r12d, ecx
    ldr s6, [rbx]                   // min-p: relative to the most likely token
    adrp t0, smp_min_p
    ldr s31, [t0, :lo12:smp_min_p]
    fmul s6, s6, s31
    mov ecx, #1
13: cmp ecx, r12d
    b.hs 14f
    ldr s0, [rbx, rcx, lsl #2]
    fcmp s0, s6
    b.lt 14f
    add ecx, ecx, #1
    b 13b
14: mov r12d, ecx
    movi v5.4s, #0                  // weights at the temperature
    mov ecx, #0
15: ldr s0, [r9, rcx, lsl #2]
    ldr s31, [r9]
    fsub s0, s0, s31
    adrp t0, smp_temp
    ldr s31, [t0, :lo12:smp_temp]
    fdiv s0, s0, s31
    bl expf
    str s0, [rbx, rcx, lsl #2]
    fadd s5, s5, s0
    add ecx, ecx, #1
    cmp ecx, r12d
    b.lo 15b
    ldr rax, [r13]                  // xorshift64*
    mov rdx, rax
    lsr rdx, rdx, #12
    eor rax, rax, rdx
    mov rdx, rax
    lsl rdx, rdx, #25
    eor rax, rax, rdx
    mov rdx, rax
    lsr rdx, rdx, #27
    eor rax, rax, rdx
    str rax, [r13]
    movz rdx, #0xdd1d
    movk rdx, #0x4f6c, lsl #16
    movk rdx, #0xf491, lsl #32
    movk rdx, #0x2545, lsl #48
    mul rax, rax, rdx
    lsr rax, rax, #40
    scvtf s0, rax
    adrp t0, g_2m24                 // uniform in [0, 1)
    ldr s31, [t0, :lo12:g_2m24]
    fmul s0, s0, s31
    fmul s0, s0, s5
    mov ecx, #0
16: ldr s31, [rbx, rcx, lsl #2]
    fsub s0, s0, s31
    movi v1.4s, #0
    fcmp s0, s1
    b.lt 17f
    add ecx, ecx, #1
    cmp ecx, r12d
    b.lo 16b
    sub ecx, ecx, #1
17: ldr eax, [r10, rcx, lsl #2]
19: POP r13
    POP r12
    POP rbx
    POP x30
    ret
.text
fb_0f:
    .fill 16, 1, 0x0f               // for the scan by first bytes in sample_from; here, not in
fb_07:
    .fill 16, 1, 0x07               // .rodata, so that nothing there moves
fb_bit:
    .byte 1, 2, 4, 8, 16, 32, 64, 128, 1, 2, 4, 8, 16, 32, 64, 128

# -s 4: up to four drafts a round, a further one after a round that was not all accepted
# when the draft before it is at least 0.95 probable, a new copy with two drafts (D81).
# Call once, before the fibers are made.  Keeps all registers.
.globl sp_four
.balign 4
sp_four:
    mov t0, #4
    adrp t1, sp_depth
    str t0, [t1, :lo12:sp_depth]
    movz t0w, #0x51ec               // 0.72
    movk t0w, #0x3f38, lsl #16
    adrp t1, sp_min
    str t0w, [t1, :lo12:sp_min]
    movz t0w, #0x147b               // 0.68
    movk t0w, #0x3f2e, lsl #16
    adrp t1, sp_min2
    str t0w, [t1, :lo12:sp_min2]
    movz t0w, #0x6666               // 0.90
    movk t0w, #0x3f66, lsl #16
    adrp t1, sp_chain
    str t0w, [t1, :lo12:sp_chain]
    movz t0w, #0x6666               // 0.65
    movk t0w, #0x3f26, lsl #16
    adrp t1, sp_hi
    str t0w, [t1, :lo12:sp_hi]
    movz t0w, #0x3333               // 0.95
    movk t0w, #0x3f73, lsl #16
    adrp t1, sp_retry
    str t0w, [t1, :lo12:sp_retry]
    mov t0w, #2
    adrp t1, sp_copy
    str t0w, [t1, :lo12:sp_copy]
    ret

# -s auto (D81): the two shares of rounds with a right first draft at which the profile
# changes, then the three profiles from the lowest share up.  A profile: sp_min, sp_min2,
# sp_chain, sp_hi, sp_retry, sp_depth.  The values were measured on the server the engine
# was written for, with the draft block and the head list it runs with there.  Here, not
# in .rodata, so that nothing there moves.
policy_auto:
    .float 0.70, 0.84
    .float 0.65, 0.58, 0.90, 0.62, 0.95
    .long 4
    .float 0.50, 0.50, 0.78, 0.55, 0.82
    .long 8
    .float 0.54, 0.50, 0.72, 0.55, 0.74
    .long 8
# -s gain (D84).  A draft joins the round while the share of chains like the one up to it
# that are right, times what a token costs on average, is at least what its position adds
# to the pass; a further step is computed while that can still be expected.  The draft
# head's own probability is too sure of itself (of drafts it gives 0.90 to 0.95, 76% are
# right as first drafts and 65% as second), so the share comes from a table by the depth
# and the probability, counted on 32 prompts with eight drafts at every position, at
# temperature 0 and with the default sampling (16,552 positions).  The costs are those
# measured on the server: a pass with 0 .. 8 drafts 124, 150.5, 177, 216, 256, 288, 332,
# 369, 414 million cycles, a draft step 6.2, a token worth 80, and three of four further
# drafts right.
# A copy of a place in the sequence (found at 50) is not taken as it stands (one of what
# was written before, the corpus, found at 503, is: asked again, a request is a copy from
# its fourth token on, and there the draft head leaves it about three rounds in four,
# D84): the head drafts the round, a draft that
# is the earlier place's token counts as right with at least gn_same, and while the two
# agree the round goes on to 15 drafts.  Once the copy has held for GN_TOK tokens over
# such rounds, the next round copies without draft steps as the other options do, as long
# as gn_d says that such rounds paid lately: a whole one halves it, one the copy ended in
# moves it a quarter of the way to 256.  A round behind a checked round that held follows
# from that round's place while the round's token and the first draft are what stands
# there (gn_find, behind gen_begin), not from the latest place of its last four tokens.
# The state (gn_at .. gn_d) is the fiber's: two requests at once have one each.  (gn_ is
# this rule here; model.s has a gn_tab and gn_dims of its own.)
# gn_hook: in place of the load of sp_p at 501 of gen_next: eax = the draft, r12 = drafts
# so far.
.equ GN_MAGIC, 0x43504721           // gn_cp: the round follows an earlier place (+1: it did until the
# chain left it); no probability in sp_chain has these bits
.equ GN_DOUBT, 77                   // of 256: copies go on without draft steps while gn_d is at most this
.equ GN_TOK, 16                     // tokens a copy has to hold for before it goes on without draft steps
.balign 4
gn_hook:
    PUSH x30
    adrp t0, sp_p
    ldr s0, [t0, :lo12:sp_p]
    adrp t1, sp_mode
    ldr t0w, [t1, :lo12:sp_mode]
    cmp t0w, #2
    b.eq 1f
    POP x30
    ret
1:  add sp, sp, #16                 // not back to 501
    LA rdx, gn_edge
    mov ecx, #0
2:  ldr s31, [rdx, rcx, lsl #2]
    fcmp s0, s31
    b.lt 3f
    add ecx, ecx, #1
    cmp ecx, #12
    b.lo 2b
3:  mov rdx, r12                    // the table's row: depth 1, 2, 3, 4 and more
    cmp rdx, #3
    b.ls 4f
    mov edx, #3
4:  mov t0w, #13
    mul edx, edx, t0w
    add edx, edx, ecx
    LA t0, gn_calp
    ldr rcx, [t0]
    adrp t1, code_active
    ldr t0w, [t1, :lo12:code_active]
    cbz t0w, .Lprior_cal
    LA rcx, code_cal
.Lprior_cal:
    ldr s1, [rcx, rdx, lsl #2]      // the share of such drafts that are right
    LA t1, gn_cp
    ldr t0w, [t1]
    movz t2w, #0x4721
    movk t2w, #0x4350, lsl #16
    cmp t0w, t2w
    b.ne 45f
    adrp t0, cp_base                // an earlier place is followed: has it the same token here?
    ldr rdx, [t0, :lo12:cp_base]
    add rdx, rdx, r12
    LA rcx, seq
    adrp t1, seq_n
    ldr t0, [t1, :lo12:seq_n]
    cmp rdx, t0
    b.hs 44f
    ldr t0w, [rcx, rdx, lsl #2]
    cmp t0w, eax
    b.ne 44f
    LA t0, gn_same
    ldr s31, [t0]
    fcmp s1, s31
    fcsel s1, s1, s31, gt
    b 45f
44: movz t0w, #0x4722               // no: the chain goes on by itself;
    movk t0w, #0x4350, lsl #16
    LA t1, gn_cp
    str t0w, [t1]
    adrp t0, gn_k                   // the place was followed for r12 drafts
    str r12, [t0, :lo12:gn_k]
45: cbz r12, 5f
    LA t0, gn_q                     // and of the chain up to it
    ldr s31, [t0]
    fmul s1, s1, s31
5:  LA t0, gn_taup
    ldr rcx, [t0]
    ldr s2, [rcx, r12, lsl #2]
    adrp t1, code_active
    ldr t0w, [t1, :lo12:code_active]
    cbz t0w, .Laccept_test
    adrp t0, code_accept
    ldr s31, [t0, :lo12:code_accept]
    fmul s2, s2, s31
.Laccept_test:
    fcmp s1, s2
    b.ge 6f
                                    // not worth its position
    cbz r12, .Lgn_plain
    b .Lgn_excl
6:  LA t0, gn_q
    str s1, [t0]
    add t0, rbp, r12, lsl #2
    str eax, [t0, #4]
    add r12, r12, #1
    adrp t1, sp_drafts
    ldr t0, [t1, :lo12:sp_drafts]
    add t0, t0, #1
    adrp t2, sp_drafts
    str t0, [t2, :lo12:sp_drafts]
    cmp r12, #15
    b.hs .Lgn_pass
    LA t1, gn_cp
    ldr t0w, [t1]
    movz t2w, #0x4721
    movk t2w, #0x4350, lsl #16
    cmp t0w, t2w
    b.eq 7f                         // while the earlier place agrees, the next step is worth it
    cmp r12, #8                     // (to 15 drafts, as a copy has; by itself a chain has 8)
    b.hs .Lgn_pass
    LA t0, gn_sigp
    ldr rcx, [t0]
    add t0, rcx, r12, lsl #2
    ldr s2, [t0, #-4]
    adrp t1, code_active
    ldr t0w, [t1, :lo12:code_active]
    cbz t0w, .Lcontinue_test
    adrp t0, code_continue
    ldr s31, [t0, :lo12:code_continue]
    fmul s2, s2, s31
    adrp t1, gn_code
    ldr t0w, [t1, :lo12:gn_code]
    cmp t0w, #2
    b.ne .Lcontinue_test
    LA rcx, ct_verify
    add t0, rcx, r12, lsl #2
    ldr s3, [t0, #4]
    ldr s31, [rcx, r12, lsl #2]
    fsub s3, s3, s31
    adrp t0, ct_step
    ldr s31, [t0, :lo12:ct_step]
    fadd s3, s3, s31
    adrp t0, ct_unit
    ldr s31, [t0, :lo12:ct_unit]
    fdiv s3, s3, s31
    adrp t0, ct_lo
    ldr s31, [t0, :lo12:ct_lo]
    fcmp s3, s31
    fcsel s3, s3, s31, gt
    adrp t0, ct_hi
    ldr s31, [t0, :lo12:ct_hi]
    fcmp s3, s31
    fcsel s3, s3, s31, mi
    fsub s3, s3, s2
    adrp t0, ct_blend
    ldr s31, [t0, :lo12:ct_blend]
    fmul s3, s3, s31
    fadd s2, s2, s3
.Lcontinue_test:
    fcmp s1, s2
    b.lt .Lgn_pass
7:  mov edi, eax
    b .Lgn_step
gn_504:
                                    // in place of the store at 504: rax = the earlier place
    PUSH x30
    adrp t0, cp_base
    str rax, [t0, :lo12:cp_base]
    adrp t1, sp_mode
    ldr t0w, [t1, :lo12:sp_mode]
    cmp t0w, #2
    b.eq 1f
0:  POP x30
    ret
1:  adrp t1, cp_corp                // what was written before is copied as the other options copy
    ldr t0, [t1, :lo12:cp_corp]
    cbnz t0, 0b
    movz t0w, #0x4721
    movk t0w, #0x4350, lsl #16
    LA t1, gn_cp
    str t0w, [t1]
    adrp t0, seq_n
    ldr rcx, [t0, :lo12:seq_n]
    adrp t0, gn_from
    str rcx, [t0, :lo12:gn_from]
    adrp t1, gn_at
    ldr t0, [t1, :lo12:gn_at]
    cmp rcx, t0
    b.ne 3f
    adrp t1, gn_pl                  // right behind a checked round that held: from the next place?
    ldr t0, [t1, :lo12:gn_pl]
    cmp rax, t0
    b.eq 2f
3:  bl gn_end                       // no: the count starts anew
2:  add sp, sp, #16
    b .Lgn_500
gn_80:
                                    // in place of the four instructions at 80
    PUSH x30
    mov eax, #0
    cmp r13, r12
    cset t0w, eq
    bfi rax, t0, #0, #8
    adrp t0, sp_ok
    str rax, [t0, :lo12:sp_ok]
    adrp t1, sp_mode
    ldr t0w, [t1, :lo12:sp_mode]
    cmp t0w, #2
    b.ne 9f
    mov rcx, r12                    // the drafts that followed the earlier place: all of them,
    LA t0, gn_cp
    ldr eax, [t0]
    movz t0w, #0x4721
    movk t0w, #0x4350, lsl #16
    cmp eax, t0w
    b.eq 1f
    movz t0w, #0x4722               // or those before the head's chain left it
    movk t0w, #0x4350, lsl #16
    cmp eax, t0w
    b.ne 8f
    adrp t0, gn_k
    ldr rcx, [t0, :lo12:gn_k]
1:  LA t0, gn_cp
    str wzr, [t0]
    cmp r13, rcx                    // exactly these were accepted: the copy holds (one more: the
    b.ne 8f                         // chain's own draft was right, and the copy is over)
    adrp t0, gn_from
    ldr rax, [t0, :lo12:gn_from]
    add rax, rax, rcx
    add rax, rax, #1
    adrp t0, gn_at                  // the next round starts there,
    str rax, [t0, :lo12:gn_at]
    adrp t0, cp_base
    ldr rax, [t0, :lo12:cp_base]
    add rax, rax, rcx
    add rax, rax, #1
    adrp t0, gn_pl                  // with a first draft from this place if the copy goes on
    str rax, [t0, :lo12:gn_pl]
    adrp t0, gn_run
    ldr rax, [t0, :lo12:gn_run]
    add rax, rax, rcx               // tokens it has held for
    add rax, rax, #1
    cmp rax, #(GN_TOK+15)           // long enough, and 15 more: it has lasted through what would
    b.lo 2f                         // have been a round without draft steps (the next 15 count anew)
    sub rax, rax, #15
    adrp t1, gn_d
    ldr t0, [t1, :lo12:gn_d]
    lsr t0, t0, #1
    adrp t2, gn_d
    str t0, [t2, :lo12:gn_d]
2:  adrp t0, gn_run
    str rax, [t0, :lo12:gn_run]
    cmp rax, #GN_TOK
    b.lo 9f
    adrp t1, gn_d
    ldr t0, [t1, :lo12:gn_d]
    cmp t0, #GN_DOUBT
    b.hi 9f                         // long enough, but such rounds did not pay lately
    adrp t0, cp_len                 // the next round copies from the place without draft steps
    str rax, [t0, :lo12:cp_len]
    adrp t1, cp_base
    ldr t0, [t1, :lo12:cp_base]
    add rcx, rcx, t0
    adrp t0, cp_src
    str rcx, [t0, :lo12:cp_src]
    adrp t0, gn_run                 // (counted by its own rounds from here)
    str xzr, [t0, :lo12:gn_run]
9:  POP x30
    ret
8:  bl gn_end
    mov t0, #-1
    adrp t1, gn_at
    str t0, [t1, :lo12:gn_at]
    POP x30
    ret
gn_end:
                                    // a copy is over (or there was none): one long enough for a
    adrp t0, gn_run                 // round without draft steps ended inside what would have been one
    ldr rax, [t0, :lo12:gn_run]
    adrp t0, gn_run
    str xzr, [t0, :lo12:gn_run]
    cmp rax, #GN_TOK
    b.lo 9f
gn_bad:
                                    // a quarter of the way to 256
    adrp t0, gn_d
    ldr rax, [t0, :lo12:gn_d]
    mov ecx, #256
    sub rcx, rcx, rax
    lsr rcx, rcx, #2
    add rax, rax, rcx
    adrp t0, gn_d
    str rax, [t0, :lo12:gn_d]
9:  ret
gn_cpr:
                                    // in place of the test of cp_round before 80: of a copy round
    PUSH x30
    adrp t1, sp_mode                // without draft steps -s gain notes whether it was accepted whole
    ldr t0w, [t1, :lo12:sp_mode]
    cmp t0w, #2
    b.ne 1f
    adrp t1, cp_round
    ldr t0, [t1, :lo12:cp_round]
    cbz t0, 1f
    adrp t1, cp_corp                // (not of what was written before)
    ldr t0, [t1, :lo12:cp_corp]
    cbnz t0, 1f
    cmp r13, r12
    b.ne 2f
    adrp t1, gn_d
    ldr t0, [t1, :lo12:gn_d]
    lsr t0, t0, #1
    adrp t2, gn_d
    str t0, [t2, :lo12:gn_d]
    b 1f
2:  bl gn_bad
1:  adrp t1, cp_round
    ldr t0, [t1, :lo12:cp_round]
    cmp t0, #0
    POP x30
    ret
gn_same:
    .float 0.97
.set gn_cp, sp_chain                // set at 504 for one round (sp_chain is loaded anew for each)
gn_edge:
    .float 0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 0.7, 0.8, 0.9, 0.95, 0.98, 0.995
.pushsection calvars,"aw",@nobits   // after tabvars: nothing there moves
.globl gn_calp, gn_cal, gn_tau, gn_sig, gn_taup, gn_sigp
gn_calp:
    .space 8                        // -> the table: gn_cal (load_files), or the one a draft block file brings (mtp_merge)
gn_taup:
    .space 8                        // -> gn_tau and gn_sig, or those env_topo (zenv.s) has for the machine
gn_sigp:
    .space 8
.popsection
gn_cal:
    .float 0.006, 0.085, 0.151, 0.186, 0.290, 0.388, 0.441, 0.515, 0.631, 0.751, 0.827, 0.893, 0.985
    .float 0.032, 0.046, 0.095, 0.193, 0.243, 0.357, 0.390, 0.496, 0.555, 0.672, 0.750, 0.839, 0.976
    .float 0.052, 0.052, 0.093, 0.142, 0.245, 0.302, 0.421, 0.455, 0.521, 0.640, 0.738, 0.830, 0.968
    .float 0.004, 0.073, 0.103, 0.146, 0.218, 0.309, 0.346, 0.424, 0.528, 0.620, 0.704, 0.776, 0.954
gn_tau:
    .float 0.420, 0.405, 0.488, 0.500, 0.400, 0.550, 0.463, 0.563 // position n + 1: what it adds / 80
    .float 0.500, 0.315, 0.315, 0.315, 0.315, 0.315, 0.315 // 9 .. 15: checked rounds only
# (from the passes of 9 and 15: 455, 605)
gn_sig:
    .float 0.610, 0.753, 0.770, 0.637, 0.837, 0.720, 0.853 // after n drafts: (the next
# position + a step) / 60
.set gn_q, sp_retry                 // the chain's share: sp_retry is free in this mode

.pushsection .rodata
.balign 16
code_cal:
    .float 0.09600000, 0.15300000, 0.26199999, 0.33300000, 0.46426176, 0.57464828, 0.62261494, 0.69926702, 0.76956475, 0.86478053, 0.92170351, 0.95920630, 0.99503850
    .float 0.09200000, 0.18099999, 0.24300000, 0.33600000, 0.46681337, 0.54026619, 0.60962463, 0.68367454, 0.78073599, 0.86000810, 0.91735877, 0.96178414, 0.99503850
    .float 0.09400000, 0.16500001, 0.27300000, 0.35900000, 0.48373153, 0.53779785, 0.59906441, 0.70173646, 0.79638468, 0.86382294, 0.92389796, 0.96706902, 0.99503850
    .float 0.08200000, 0.15800001, 0.26199999, 0.35900000, 0.50467479, 0.55831267, 0.62667416, 0.70420815, 0.80960961, 0.87444756, 0.93057707, 0.97256061, 0.99503850
.popsection

.pushsection fbss,"aw",@nobits
.balign 8
ct_start:
    .zero 8
ct_n:
    .zero 8
ct_k:
    .zero 8
ct_time:
    .zero 8
ct_draft:
    .zero 8
ct_count:
    .zero 8
.popsection
.text
.balign 4
ct_now:
    isb                             // the instructions before it are done, as after lfence
    mrs t0, cntvct_el0
    mrs t1, cntfrq_el0
    movz t2, #0xbb00, lsl #16        // 2,700,000,000 << 16
    movk t2, #0xa0ee, lsl #32
    udiv t1, t2, t1                 // cycles of 2.7 GHz a tick, 16 bits after the point
    mul t2, t0, t1
    umulh t0, t0, t1
    extr rax, t0, t2, #16
    ret
# Per-request TSC moving means. V[n] verifies the anchor plus n drafts.
# Compare marginal cost (V[n+1]-V[n]+draft) to time per committed token.
.pushsection fbss,"aw",@nobits
.balign 8
ct_verify:
    .zero 36
ct_step:
    .zero 4
ct_unit:
    .zero 4
.popsection
.pushsection .rodata
.balign 4
ct_prior:
    .float 124200000,145800000,164700000,199800000,234900000,261900000,299700000,324000000,364500000
    .float 4455000,55350000
ct_rate:
    .float 0.125
ct_lo:
    .float 0.36
ct_hi:
    .float 0.85
ct_blend:
    .float 0.50
.popsection
.text
ct_record:
    adrp t1, code_active
    ldr t0w, [t1, :lo12:code_active]
    cbz t0w, .Lct_ret
    adrp t0, ct_n
    ldr rax, [t0, :lo12:ct_n]
    cmp rax, #8
    b.hi .Lct_ret
    LA rdx, ct_verify
    movi v0.4s, #0
    adrp t1, ct_time
    ldr t0, [t1, :lo12:ct_time]
    scvtf s1, t0
    ldr s2, [rdx, rax, lsl #2]
    fadd s3, s2, s2
    fcmp s1, s3
    b.gt .Lct_ret
    fsub s3, s1, s2
    adrp t0, ct_rate
    ldr s31, [t0, :lo12:ct_rate]
    fmul s3, s3, s31
    fadd s3, s3, s2
    str s3, [rdx, rax, lsl #2]
    adrp t0, ct_count
    ldr rax, [t0, :lo12:ct_count]
    cbz rax, .Lct_ret
    adrp t1, ct_draft
    ldr t0, [t1, :lo12:ct_draft]
    scvtf s2, t0
    scvtf s3, rax
    fdiv s3, s2, s3
    adrp t0, ct_step
    ldr s4, [t0, :lo12:ct_step]
    fsub s3, s3, s4
    adrp t0, ct_rate
    ldr s31, [t0, :lo12:ct_rate]
    fmul s3, s3, s31
    fadd s3, s3, s4
    adrp t0, ct_step
    str s3, [t0, :lo12:ct_step]
    adrp t0, ct_k
    ldr rax, [t0, :lo12:ct_k]
    add rax, rax, #1
    scvtf s3, rax
    fadd s1, s1, s2
    fdiv s1, s1, s3
    adrp t0, ct_unit
    ldr s2, [t0, :lo12:ct_unit]
    fsub s1, s1, s2
    adrp t0, ct_rate
    ldr s31, [t0, :lo12:ct_rate]
    fmul s1, s1, s31
    fadd s1, s1, s2
    adrp t0, ct_unit
    str s1, [t0, :lo12:ct_unit]
.Lct_ret:
    ret

# Optional trailer of the existing private -k snapshot. Persist committed
# token ids only. Rebuild the four-token index instead of trusting offsets.
.pushsection .rodata
ng_tag:
    .ascii "q4ng0001"
    NAMED ng_saved, "inferasm: saved n-gram tokens: "
    NAMED ng_loaded, "inferasm: loaded n-gram tokens: "
    NAMED ng_bad, "inferasm: ignored invalid n-gram trailer\n"
ng_lf:
    .asciz "\n"
.popsection
.text
# rsi = ids, rcx = count. Return a rolling checksum, CF on invalid id.
ng_sum:
    movz eax, #0x9dc5
    movk eax, #0x811c, lsl #16
1:  cbz rcx, 2f
    ldr edx, [rsi]
    adrp t1, n_vocab
    ldr t0, [t1, :lo12:n_vocab]
    cmp rdx, t0
    b.hs 3f
    eor eax, eax, edx
    movz t0w, #0x193
    movk t0w, #0x100, lsl #16
    mul eax, eax, t0w
    add rsi, rsi, #4
    sub rcx, rcx, #1
    b 1b
2:  cmp xzr, xzr
    ret
3:  cmn xzr, xzr
    ret
ng_save:
    PUSH x30
    sub sp, sp, #32
    LA t0, ng_tag
    ldr rax, [t0]
    str rax, [sp]
    adrp t0, corp_n
    ldr rcx, [t0, :lo12:corp_n]
    str rcx, [sp, #8]
    adrp t0, corp
    ldr rsi, [t0, :lo12:corp]
    bl ng_sum
    b.lo 1f
    str rax, [sp, #16]
    mov rsi, sp
    mov edx, #24
    mov r10d, #1
    bl keep_io
    cbnz rax, 1f
    adrp t0, corp
    ldr rsi, [t0, :lo12:corp]
    ldr rdx, [sp, #8]
    lsl rdx, rdx, #2
    mov r10d, #1
    bl keep_io
    add sp, sp, #32
    POP x30
    ret
1:  mov rax, #-1
    add sp, sp, #32
    POP x30
    ret
ng_read:
    PUSH x30
    sub sp, sp, #32
    mov rsi, sp
    mov edx, #8
    mov r10d, #0
    bl keep_io
    cbnz rax, 9f                    // legacy file ends after the last sequence
    LA t0, ng_tag
    ldr rax, [t0]
    ldr t0, [sp]
    cmp t0, rax
    b.ne 8f
    add rsi, sp, #8
    mov edx, #16
    mov r10d, #0
    bl keep_io
    cbnz rax, 8f
    ldr rdx, [sp, #8]
    cmp rdx, #1048576
    b.hi 8f
    lsl rdx, rdx, #2
    adrp t0, corp
    ldr rsi, [t0, :lo12:corp]
    mov r10d, #0
    bl keep_io
    cbnz rax, 8f
    adrp t0, corp
    ldr rsi, [t0, :lo12:corp]
    ldr rcx, [sp, #8]
    bl ng_sum
    b.lo 8f
    ldr t0, [sp, #16]
    cmp rax, t0
    b.ne 8f
    adrp t0, corp
    ldr rsi, [t0, :lo12:corp]
    ldr rcx, [sp, #8]
    bl corp_add
    LA rsi, ng_loaded
    bl ng_print
    b 9f
8:  LA rsi, ng_bad
    bl out_cstr
    bl out_flush
9:  add sp, sp, #32
    POP x30
    ret
ng_print:
    PUSH x30
    bl out_cstr
    adrp t0, corp_n
    ldr rax, [t0, :lo12:corp_n]
    bl out_u64
    LA rsi, ng_lf
    bl out_cstr
    POP x30
    b out_flush
