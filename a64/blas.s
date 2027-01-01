# AArch64.  Written by tools/a64/port.py from src/blas.s: a change belongs there, or
# in tools/a64/hand/ (docs/arm64.md).  The registers have the names of a64/defs.inc.
#
# Vector kernels and the matrix-vector product on quantized tensors.
.include "defs.inc"

.bss
.balign 32
.lcomm slot_x, N_SLOT*8             // f32 vector of every activation slot
.globl prof, prof2
.data
.balign 8
mv_small:
    .quad 1 << 18                   // bytes: below this one chunk per thread
node_split:
    .quad 128                       // of 256: rows of a matrix below mv_static that node 0 takes
mv_static:
    .quad 4 << 20                   // bytes: below this a fixed share per thread (pool_rows)
mv_big:
    .quad 1 << 19                   // bytes: from this on four chunks per thread (the last
# chunks of the threads end apart; smaller ones cut that wait)
.bss
.lcomm prof2, 32*24
.lcomm prof, 16*8                   // section timer, see defs.inc

# the value for warm_cnt), then four regions
.globl mv_jobno
.lcomm mv_jobno, 8                  // products since the start of the pass (set by the caller)
.globl t_split, mv_split, node_split, mv_static, seg_split
.lcomm t_split, MAX_TENSORS*8       // per tensor: rows of a matrix on node 0 (model_localize)
.lcomm mv_split, MAX_SEG*8          // per segment of the product: its rows on node 0

# tensor on each node, as warm_p has them

.section .rodata
    NAMED e_wide, "inferasm: a matrix row is longer than 8192 elements\n"
    NAMED e_seg, "inferasm: too many segments in one product\n"
# per ggml type: elements per block, bytes per block (0 = type not supported)
.balign 4
blk_elems:
    .long 1, 1, 0, 0, 0, 0, 32, 32, 32, 0, 0, 0, 256, 256, 256, 256, 256, 256, 0, 0, 32
    .long 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 32, 32, 32, 32
blk_bytes:
    .long 4, 2, 0, 0, 0, 0, 22, 24, 34, 0, 0, 0, 144, 176, 210, 144, 176, 210, 0, 0, 18
    .long 0, 0, 0, 0, 0, 0, 0, 0, 0, 2, 34, 26, 22, 18

.equ PAD_FLG, 174
.text
.globl blk_elems, blk_bytes
.globl dot_f32, type_row_bytes, linear, linear_at, mv_begin, mv_act, mv_seg, mv_pair, mv_run, warm_begin, warm_add, warm_publish

# xmm0 = sum of a[i]*b[i].  rsi = a, rdx = b, rcx = n.  Clobbers rax, rcx, rdx, rsi, ymm1-ymm3.
dot_f32:
    movi v0.4s, #0
    movi v16.4s, #0
    movi v1.4s, #0
    movi v17.4s, #0
    mov rax, rcx
    lsr rax, rax, #4
    cmp rax, #0
    b.eq 2f
1:  ldp q2, q18, [rsi]
    ldp q31, q30, [rdx]
    fmul v2.4s, v2.4s, v31.4s
    fmul v18.4s, v18.4s, v30.4s
    fadd v0.4s, v0.4s, v2.4s
    fadd v16.4s, v16.4s, v18.4s
    ldp q3, q19, [rsi, #32]
    ldp q31, q30, [rdx, #32]
    fmul v3.4s, v3.4s, v31.4s
    fmul v19.4s, v19.4s, v30.4s
    fadd v1.4s, v1.4s, v3.4s
    fadd v17.4s, v17.4s, v19.4s
    add rsi, rsi, #64
    add rdx, rdx, #64
    subs rax, rax, #1
    b.ne 1b
2:  fadd v0.4s, v0.4s, v1.4s
    fadd v16.4s, v16.4s, v17.4s
    mov v1.16b, v16.16b
    fadd v0.4s, v0.4s, v1.4s
    faddp v0.4s, v0.4s, v0.4s
    faddp v0.4s, v0.4s, v0.4s
    ands rcx, rcx, #15
    b.eq 4f
3:  ldr s1, [rsi]
    ldr s31, [rdx]
    fmul s1, s1, s31
    fadd s0, s0, s1
    add rsi, rsi, #4
    add rdx, rdx, #4
    subs rcx, rcx, #1
    b.ne 3b
4:  ret

# edi = ggml type, rsi = elements in a row -> rax = bytes in a row.  Clobbers rcx, rdx.
type_row_bytes:
    LA rcx, blk_bytes
    ldr eax, [rcx, rdi, lsl #2]
    mul rax, rax, rsi
    LA rcx, blk_elems
    ldr ecx, [rcx, rdi, lsl #2]
    mov edx, #0
    udiv t0, rax, rcx
    msub rdx, t0, rcx, rax
    mov rax, t0
    ret

# y = W x for a whole 2-D tensor.  rdi = tensor entry [n_in, n_out], rsi = x (n_in), rdx = y (n_out).
# Clobbers all caller-saved registers.
linear:
    mov ecx, #0
    ldr r8, [rdi, #(T_DIMS+8)]
# fall through
# y[r] = dot(row(first + r), x), r = 0 .. count-1.  Rows are counted across all higher
# dimensions, so expert e of a [n_in, n_out, n_expert] tensor starts at row e * n_out.
# rdi = tensor entry, rsi = x, rdx = y, rcx = first row, r8 = row count.
# Clobbers all caller-saved registers.
linear_at:
    PUSH x30
    PUSH rbx
    PUSH r12
    PUSH r13
    PUSH r14
    PUSH r15
    mov r12, rdi
    mov r13, rsi
    mov r14, rdx
    mov rbx, r8
    mov r15, rcx
    // PROF_ON P_MATVEC
    mrs t0, cntvct_el0
    mov eax, t0w
    lsr rdx, t0, #32
    lsl rdx, rdx, #32
    orr rax, rax, rdx
    adrp t1, prof+8*P_MATVEC
    ldr t0, [t1, :lo12:prof+8*P_MATVEC]
    sub t0, t0, rax
    adrp t2, prof+8*P_MATVEC
    str t0, [t2, :lo12:prof+8*P_MATVEC]
    mov rdi, r12
    bl mv_begin
    mov rsi, r13
    mov edi, #0
    bl mv_act
    mov rdi, r12
    mov rsi, r15
    mov rdx, rbx
    bl mv_seg
    mov edi, #0
    mov rsi, r14
    bl mv_pair
    bl mv_run
    // PROF_OFF P_MATVEC
    mrs t0, cntvct_el0
    mov eax, t0w
    lsr rdx, t0, #32
    lsl rdx, rdx, #32
    orr rax, rax, rdx
    adrp t1, prof+8*P_MATVEC
    ldr t0, [t1, :lo12:prof+8*P_MATVEC]
    add t0, t0, rax
    adrp t2, prof+8*P_MATVEC
    str t0, [t2, :lo12:prof+8*P_MATVEC]
    POP r15
    POP r14
    POP r13
    POP r12
    POP rbx
    POP x30
    ret

# Start a product over rows of tensors shaped and typed like this one: picks the kernel.
# rdi = tensor entry.  Clobbers rax, rcx, rdx, rsi.
mv_begin:
    PUSH x30
    LA t0, lora_any
    str xzr, [t0]
    LA t0, mv_nseg
    str xzr, [t0]
    LA t0, mv_post
    str xzr, [t0]
    LA t0, mv_npair
    str xzr, [t0]
    LA t0, mv_total
    str xzr, [t0]
    LA t0, mv_total+8
    str xzr, [t0]
    ldr rsi, [rdi, #T_DIMS]
    LA t0, mv_nin
    str rsi, [t0]
    ldr eax, [rdi, #T_TYPE]
    LA t0, mv_type
    str rax, [t0]
    LA rdx, kern_float
    LA t0, mv_kern_m
    str xzr, [t0]
    tst rsi, #255
    b.ne 1f
    PUSH r8
    PUSH r9
    mov r8d, #0                     // the kernel for several activations, where there is one
    LA rcx, kern_q4k
    LA r9, kern_q4k_m
    cmp eax, #GT_Q4KP
    csel rdx, rcx, rdx, eq
    csel r8, r9, r8, eq
    LA rcx, kern_q5k
    LA r9, kern_q5k_m
    cmp eax, #GT_Q5KP
    csel rdx, rcx, rdx, eq
    csel r8, r9, r8, eq
    LA rcx, kern_q6k
    LA r9, kern_q6k_m
    cmp eax, #GT_Q6KP
    csel rdx, rcx, rdx, eq
    csel r8, r9, r8, eq
    LA r9, kern_q8r_w
    cmp eax, #GT_Q8R
    csel r8, r9, r8, eq
    LA r9, kern_float_m
    cmp eax, #GT_F32
    csel r8, r9, r8, eq
    cmp eax, #GT_F16
    csel r8, r9, r8, eq
    cmp eax, #GT_BF16
    csel r8, r9, r8, eq
    cmp eax, #GT_Q6KP
    b.ne .Lstore_multi
    LA t1, prof_sec
    ldr t0, [t1]
    cmp t0, #P_HEAD
    b.ne .Lstore_multi
    LA r8, kern_head_quad
.Lstore_multi:
    LA t0, mv_kern_m
    str r8, [t0]
    POP r9
    POP r8
    LA rcx, kern_q8r
    cmp eax, #GT_Q8R
    csel rdx, rcx, rdx, eq
    LA rcx, kern_n6
    cmp eax, #GT_N6
    csel rdx, rcx, rdx, eq
    LA rcx, kern_n5
    cmp eax, #GT_N5
    csel rdx, rcx, rdx, eq
    LA rcx, kern_n4
    cmp eax, #GT_N4
    csel rdx, rcx, rdx, eq
1:  tst rsi, #31
    b.ne 2f
    LA rcx, kern_q8
    cmp eax, #GT_Q8_0
    csel rdx, rcx, rdx, eq
2:  LA t0, mv_kern
    str rdx, [t0]
    cmp rsi, #8192
    b.hi 3f
    PUSH rdi
    mov edi, eax
    bl env_mv_fix                   // type_row_bytes, and the kernels of the machine (zenv.s)
    LA t0, mv_rb
    str rax, [t0]
    POP rdi
    POP x30
    ret
3:  LA rsi, e_wide
    POP x30
    b die

# act_q8 for the rows of GT_Q8R: the values in the order of those rows, four of each of
# four blocks in turn (value i of block k of a group at 16 * (i / 4) + 4 * k + i % 4).
# Registers as act_q8.
act_q8r:
    PUSH rdi
    PUSH rcx
    bl act_q8
    POP rcx
    POP rdi
.globl transpose_q8r
# The rcx values at rdi, in the order of act_q8, into that one.  Of the general registers it clobbers rcx, rdi.
    POP x30
transpose_q8r:
    lsr rcx, rcx, #7                // 128 values: the halves of the four blocks are the rows of
1:  ldr q0, [rdi]                   // two 4 x 4 matrices of four values each, which st4 transposes
    ldr q1, [rdi, #32]
    ldr q2, [rdi, #64]
    ldr q3, [rdi, #96]
    ldr q4, [rdi, #16]
    ldr q5, [rdi, #48]
    ldr q6, [rdi, #80]
    ldr q7, [rdi, #112]
    st4 {v0.4s, v1.4s, v2.4s, v3.4s}, [rdi], #64
    st4 {v4.4s, v5.4s, v6.4s, v7.4s}, [rdi], #64
    subs rcx, rcx, #1
    b.ne 1b
    ret
1:

# Prepare an activation for the kernel of the current product.
# rsi = x (f32, mv_nin elements), rdi = slot (0 .. 319).
# Clobbers rax, rcx, rdx, rsi, rdi, r8, r9, ymm0-ymm6.
mv_act:
    PUSH x30
    LA rax, slot_x
    str rsi, [rax, rdi, lsl #3]
    LA t0, mv_nin
    ldr rcx, [t0]
    LA t0, mv_kern
    ldr rax, [t0]
    LA rdx, kern_float
    cmp rax, rdx
    b.eq 2f
    mov rdx, rdi
    lsl rdx, rdx, #10
    LA r8, act_bs
    add r8, r8, rdx
    LA rax, act_d
    add rdx, rdx, rax
    lsl rdi, rdi, #13
    LA rax, act_q
    add rdi, rdi, rax
    LA t0, mv_kern
    ldr rax, [t0]
    LA r9, kern_q8
    cmp rax, r9
    b.ne 199f
    POP x30
    b act_q8
199:
    LA r9, kern_q8r
    cmp rax, r9
    b.eq act_q8r
    LA t1, mv_type
    ldr t0, [t1]
    cmp t0, #GT_N6
    b.lo 199f
    POP x30
    b act_q8
199:
    POP x30                         // (the kernels that are left read K blocks: act_q8kp for
    b env_act
# their private forms, or as zenv.s has it)
2:  POP x30
    ret

# Open a segment of the current product: rows first .. first + count - 1 of a tensor.
# rdi = tensor entry, rsi = first row, rdx = row count.  Clobbers rax, rcx, rsi.
mv_seg:
    PUSH x30
    LA t1, lora_count
    ldr t0, [t1]
    cbz t0, 1f
    PUSH rdi
    PUSH rsi
    PUSH rdx
    bl lora_segment
    POP rdx
    POP rsi
    POP rdi
1:  LA t0, mv_nseg
    ldr rax, [t0]
    cmp rax, #MAX_SEG
    b.hs 3f
    mov rcx, rax
    lsl rcx, rcx, #5
    add rax, rax, #1
    LA t0, mv_nseg
    str rax, [t0]
    LA rax, mv_segs
    add rcx, rcx, rax
    LA t1, mv_rb
    ldr t0, [t1]
    mul rsi, rsi, t0
    ldr t0, [rdi, #T_DATA]
    add rsi, rsi, t0
    str rsi, [rcx]
    str rdx, [rcx, #8]
    str xzr, [rcx, #16]
    LA t0, mv_npair
    ldr rax, [t0]
    lsl rax, rax, #5
    LA rsi, mv_pairs
    add rax, rax, rsi
    str rax, [rcx, #24]
    PUSH rcx
    bl seg_split
    POP rcx
    LA rsi, mv_segs
    sub rcx, rcx, rsi
    lsr rcx, rcx, #2
    LA rsi, mv_split
    str rax, [rsi, rcx]
    LA t1, mv_total
    ldr t0, [t1]
    add t0, t0, rax
    LA t2, mv_total
    str t0, [t2]
    neg rax, rax
    add rax, rax, rdx
    LA t1, mv_total+8
    ldr t0, [t1]
    add t0, t0, rax
    LA t2, mv_total+8
    str t0, [t2]
    POP x30
    ret

# Rows of a segment that node 0 takes: for a whole matrix what model_localize placed there,
# else half.  rdi = tensor entry, rdx = rows of the segment -> rax.  Clobbers rcx.
seg_split:
    mov rax, rdx
    lsr rax, rax, #1
    ldr t0, [rdi, #(T_DIMS+8)]
    cmp rdx, t0
    b.ne 1f
    mov rax, rdi
    LA rcx, tensors
    sub rax, rax, rcx
    lsr rax, rax, #T_SHIFT
    LA rcx, t_split
    ldr rax, [rcx, rax, lsl #3]
1:  ret
3:  LA rsi, e_seg
    POP x30
    b die

# Add an activation / result pair to the segment opened last:
# y[r] = row(first + r) . activation of the slot.  rdi = slot, rsi = y.
# Clobbers rax, rcx, rdx, r8.
mv_pair:
    PUSH x30
    LA t0, mv_npair
    ldr rax, [t0]
    cmp rax, #MAX_PAIR
    b.hs 3f
    mov rcx, rax
    lsl rcx, rcx, #5
    add rax, rax, #1
    LA t0, mv_npair
    str rax, [t0]
    LA rax, mv_pairs
    add rcx, rcx, rax
    str rsi, [rcx]
    mov rax, rdi
    lsl rax, rax, #13
    LA rdx, act_q
    add rax, rax, rdx
    LA t0, mv_kern
    ldr rdx, [t0]
    LA r8, kern_float
    cmp rdx, r8
    b.ne 1f
    LA rdx, slot_x
    ldr rax, [rdx, rdi, lsl #3]
1:  str rax, [rcx, #8]
    mov rax, rdi
    lsl rax, rax, #10
    LA rdx, act_d
    add rdx, rdx, rax
    str rdx, [rcx, #16]
    LA rdx, act_bs
    add rdx, rdx, rax
    str rdx, [rcx, #24]
    LA t0, mv_nseg
    ldr rax, [t0]
    lsl rax, rax, #5
    LA rdx, mv_segs-32
    add t1, rdx, rax
    ldr t0, [t1, #16]
    add t0, t0, #1
    add t2, rdx, rax
    str t0, [t2, #16]
    LA t1, lora_count
    ldr t0, [t1]
    cbz t0, 2f
    PUSH rsi
    PUSH rdi
    LA rax, slot_x
    ldr rdi, [rax, rdi, lsl #3]
    LA t0, mv_npair
    ldr rsi, [t0]
    sub rsi, rsi, #1
    bl lora_record
    POP rdi
    POP rsi
2:  POP x30
    ret
3:  LA rsi, e_seg
    POP x30
    b die

# A list of regions for the idle threads (thread.s): warm_begin, then warm_add per region,
# then warm_publish.  warm_add: rdi = tensor entry, rsi = first row, rdx = rows; the rows
# are split between the nodes as mv_seg splits them.  They clobber rax, rcx, rdx, rsi, r8,
# r9; a region past the 16th is dropped.
warm_begin:
                                    // (nothing here: see the head of thread.s)
warm_add:
warm_publish:
    ret

# Run the current product on all threads.  Clobbers all caller-saved registers.
# Also keeps cycles, bytes and calls per element type in prof2 (24 bytes per type).
mv_run:
    PUSH x30
    PUSH rbx
    LA t1, lora_any
    ldr t0, [t1]
    cbz t0, 4f
    bl lora_prepare
4:  adrp t1, mv_jobno
    ldr t0, [t1, :lo12:mv_jobno]
    add t0, t0, #1
    adrp t2, mv_jobno
    str t0, [t2, :lo12:mv_jobno]
    LA t0, mv_type
    ldr rbx, [t0]
    sub rax, rbx, #20               // the private types 32 .. 34 are counted in the slots of
    cmp rbx, #32                    // the file's K types, 12 .. 14: a run has the one kind or
    csel rbx, rax, rbx, hs          // the other of a K matrix (env_policy, zenv.s)
    mov t0, #24
    mul rbx, rbx, t0
    LA rax, prof2
    add rbx, rbx, rax
    LA t0, mv_total
    ldr rax, [t0]
    LA t1, mv_total+8
    ldr t0, [t1]
    add rax, rax, t0
    LA t1, mv_rb
    ldr t0, [t1]
    mul rax, rax, t0
    ldr t0, [rbx, #8]
    add t0, t0, rax
    str t0, [rbx, #8]
    ldr t0, [rbx, #16]
    add t0, t0, #1
    str t0, [rbx, #16]
    mrs t0, cntvct_el0
    mov eax, t0w
    lsr rdx, t0, #32
    lsl rdx, rdx, #32
    orr rax, rax, rdx
    ldr t0, [rbx]
    sub t0, t0, rax
    str t0, [rbx]
    LA t0, mv_total
    ldr rsi, [t0]
    LA t0, mv_total+8
    ldr rdx, [t0]
    add rax, rsi, rdx
    LA t0, pool_n
    ldr rcx, [t0]
    mov r8, rax                     // chunks per thread by the size of the job: small jobs
    LA t1, mv_rb                    // pay more for handing out chunks than they gain
    ldr t0, [t1]
    mul r8, r8, t0
    mov ecx, #0                     // (a fixed share needs a thread on either node)
    LA t1, pool_n
    ldr t0, [t1]
    cmp t0, #2
    b.lo 7f
    LA t0, mv_nseg                  // a product of a prompt batch (16 activations a segment
    ldr r9, [t0]
    lsl r9, r9, #4                  // or more): one chunk a thread, whole.  The parts of a
# fixed share are a few rows, and every part takes the
# activations of the batch through the caches again;
# the few of a round of drafts stay with the shares
    LA t1, mv_npair
    ldr t0, [t1]
    cmp t0, r9
    b.lo 70f
    LA t0, pool_n
    ldr rcx, [t0]
    b 2f
70: adrp t1, mv_static
    ldr t0, [t1, :lo12:mv_static]
    cmp r8, t0
    b.lo 1f
7:  LA t0, pool_n
    ldr rcx, [t0]
    adrp t1, mv_small
    ldr t0, [t1, :lo12:mv_small]
    cmp r8, t0
    b.lo 2f
    lsl rcx, rcx, #1
    adrp t1, mv_big
    ldr t0, [t1, :lo12:mv_big]
    cmp r8, t0
    b.lo 2f
    lsl rcx, rcx, #1
2:  PUSH rdx
    mov edx, #0
    udiv rax, rax, rcx
    POP rdx
    add rcx, rax, #1                // about four chunks per thread
    LA t0, mv_npair
    ldr rax, [t0]
    LA t1, mv_nseg
    ldr t0, [t1]
    cmp rax, t0
    b.eq 1f
    PUSH rdx                        // several activations per row: chunks that stay in L2
    mov eax, #98304
    mov edx, #0
    LA t1, mv_rb
    ldr t0, [t1]
    udiv rax, rax, t0
    POP rdx
    add rax, rax, #1
    cmp rcx, rax
    csel rcx, rax, rcx, hi
1:
                                    // chunks of a prompt batch (16 activations a segment or
    cbz rcx, 11f                    // more): guided, see dyn_worker
    LA t0, mv_nseg
    ldr r9, [t0]
    lsl r9, r9, #4
    LA t1, mv_npair
    ldr t0, [t1]
    cmp t0, r9
    b.lo 11f
    orr rcx, rcx, #0x100000000
11: LA rdi, mv_rows
    bl rows_out                     // pool_rows, by the machine (zzrows.s)
    mrs t0, cntvct_el0
    mov eax, t0w
    lsr rdx, t0, #32
    lsl rdx, rdx, #32
    orr rax, rax, rdx
    ldr t0, [rbx]
    add t0, t0, rax
    str t0, [rbx]
    POP rbx
    POP x30
    ret

.globl slot_x
