# AArch64.  Written by tools/a64/port.py from src/zenv.s: a change belongs there, or
# in tools/a64/hand/ (docs/arm64.md).  The registers have the names of a64/defs.inc.
#
# The machine the program runs on, found when it starts, and what follows from it.
#
# Until this file every build was for one machine: main for a server with two Xeon E5-2697
# v2 (AVX, two memory nodes, memory for a private copy of all weights), the branch laptop
# for a Core Ultra 5 225H (AVX2, AVX-VNNI, 32 GB), the branch mbp2019 for a Core i5-8279U
# (AVX2, 8 GB).  Now one build asks the processor and the system and chooses:
#
# kernels   AVX: those of qdot.s, on the private forms of model_localize (as on main).
# AVX2, or AVX2 with AVX-VNNI: those of kfile.inc, on Q8_0 rows in the order of
# the file and on K blocks as the file holds them (as on the two branches).
# AVX-512 with VNNI (Zen 4 has it without AVX-VNNI): zk_zen4.s, on the same
# K blocks and on Q8_0 rows with the values of eight blocks in turn.
# weights   The private copy holds every matrix when memory, or what the control group may
# have of it (zzquota.s), is 1.5 times its size or more and the copy has a use (the private K forms of the AVX kernels; a place
# on the memory node that reads it).  Otherwise the expert stacks, nine tenths
# of the bytes, stay in the mapped file; an AVX machine then reads them with
# the AVX kernels of kfile.inc.  Where the model does not fit into memory, the
# experts a pass has chosen are read ahead (exp_ahead).
# threads   One for every core that is not a low-power core, but no more than the control group
# has time for (zzquota.s), unless -t says how many;
# thread i runs on the i-th cpu of an order that takes the cores of a memory
# node first and their second hardware threads last; half of them on each
# chiplet of a Ryzen that has two (env_ccd).
#
# INFERASM_ISA=avx|avx2|vnni|avx512 and INFERASM_MEM=copy|file in the environment take the choice of
# kernels and of the copy away from this file (a level the processor does not have is
# refused).  `inferasm env` prints what was found.  INFERASM_TEST=localize is for the checks:
# test-linear and test-linear-at then place the weights as a model run does, without the
# pass that ends model_localize, so that a file with a few tensors runs the kernels of the
# choice (tests/isa_check.py).  The three are taken under their names of before D107 too,
# Q4ASM_ISA, Q4ASM_MEM and Q4ASM_TEST (env_var, zzname.s).
#
# The file is linked last and is the entry point, so that no code of the files before it
# moves: how the kernels of qdot.s lie on the cache lines was found by measuring.  The
# other files reach it through calls and jumps that take the place of instructions of the
# same length (mv_begin and mv_act in blas.s, model_localize, loc_job and ffn in model.s,
# pin_self in thread.s).
.include "defs.inc"

.equ MAXCPU, 256                    // cpus the probe looks at
.equ MAXTHR, 48                     // MAX_THREADS of thread.s
.equ R_CPU, 0                       // a cpu of the probe (16 bytes): its number,
.equ R_NODE, 4                      // its memory node,
.equ R_KEY, 8                       // its core,
.equ R_CLASS, 12                    // 0: a core, 1: an efficiency core, 2: a low-power core,
.equ R_SIB, 13                      // 1: a second hardware thread of a core seen before
.equ R_L3, 14                       // its third-level cache (AMD; 0 on others)

# The variables lie in a section of their own, after those of the other files, and the
# strings in .text: .rodata, .data and .bss keep the sizes they had, so nothing in them
# moves within its page or its cache line either.
.section zvars,"aw",@nobits
.balign 16
env_xmask:
    .skip 16                        // what env_q8copy adds to a Q8_0 value: 128 with vpdpbusd
env_isa:
    .skip 8                         // the kernels: 0 AVX, 1 AVX2, 2 AVX2 and AVX-VNNI, 3 AVX-512
env_hw:
    .skip 8                         // the same for what the processor has
env_vnni:
    .skip 8                         // 1: the processor has AVX-VNNI (level 3 does not say so)
env_fisa:
    .skip 8                         // INFERASM_ISA: the level + 1, or 0
env_fmem:
    .skip 8                         // INFERASM_MEM: 1 file, 2 copy, or 0
env_test:
    .skip 8                         // INFERASM_TEST=localize
env_tl:
    .skip 8                         // 1: test-linear is placing the weights (env_find_tensor)
env_maxleaf:
    .skip 8
env_l7d:
    .skip 8                         // CPUID 7.0 edx (bit 15: cores of two kinds)
env_ram:
    .skip 8                         // bytes of memory, 0 = not known
env_nrec:
    .skip 8
env_nnode:
    .skip 8                         // 1, or 2: the cpus are on more than one memory node
env_na:
    .skip 8                         // cpus of the first group, 0 = threads are not pinned
env_nb:
    .skip 8                         // of the second group (the other memory nodes)
env_threads:
    .skip 8                         // threads without -t
env_done:
    .skip 8                         // env_policy has run
env_sall:
    .skip 8                         // bytes of the private copy with every matrix
env_sexp:
    .skip 8                         // of them the expert stacks
env_expcopy:
    .skip 8                         // 1: the expert stacks are copied
env_kp:
    .skip 8                         // 1: K blocks get their private form (the kernels of qdot.s)
env_q8p:
    .skip 8                         // 1: Q8_0 rows in the order of the file (the kernels of kfile.inc)
.globl env_kf, env_isa              // zzdense.s
env_kf:
    .skip 8                         // the table of the kernels of kfile.inc in use, or 0
env_ahead:
    .skip 8                         // 1: exp_ahead runs, 2: when experts are not in memory
env_tstr:
    .skip 8                         // env_threads in decimal
env_mask0:
    .skip MAXCPU/8                  // the cpus the process may run on
env_cpu_a:
    .skip MAXCPU*2                  // the cpus of the first group in the order of the threads
env_cpu_b:
    .skip MAXCPU*2
env_rec:
    .skip MAXCPU*16

.text
v_isa:
    .asciz "Q4ASM_ISA="             // the names of before D107, where they lay: env_var (zzname.s)
v_mem:
    .asciz "Q4ASM_MEM="             // takes INFERASM_ and what follows the Q4ASM_ of these, and
v_test:
    .asciz "Q4ASM_TEST="            // these themselves
s_localize:
    .asciz "localize"
    NAMED e_test, "inferasm: INFERASM_TEST must be localize\n", 2
s_neon:
    .asciz "neon"
s_file:
    .asciz "file"
s_copy:
    .asciz "copy"
s_env:
    .asciz "env"
s_opt_t:
    .asciz "-t"
    NAMED e_cpu, "inferasm: this processor or system has no ARMv8.2 with atomics, half floats and the dot product\n"
    NAMED e_isa, "inferasm: INFERASM_ISA must be neon\n", 2
    NAMED e_mem, "inferasm: INFERASM_MEM must be copy or file\n", 2
r_proc:
    .asciz "processor: "
r_p0:
    .asciz "ARMv8.2 with the dot product"
r_kern:
    .asciz "\nkernels:   "
r_k0:
    .asciz "neon (qdot.s; qdotf.s for the K blocks if the experts stay in the file)"
r_mem:
    .asciz "\nmemory:    "
r_mib:
    .asciz " MiB"
r_unk:
    .asciz "not known"
    NAMED r_wall, "\nweights:   INFERASM_MEM=copy: every matrix in the private copy"
    NAMED r_wfile, "\nweights:   INFERASM_MEM=file: the expert stacks stay in the mapped file"
r_wauto:
    .asciz "\nweights:   decided when a model is loaded, by its size"
r_nodes:
    .asciz "\nnodes:     "
r_thr:
    .asciz "\nthreads:   "
r_cpus:
    .asciz "\ncpus:      "
r_bar:
    .asciz "| "
r_nopin:
    .asciz "threads are not pinned"

.globl env_isa
.globl env_ahead, env_sall, env_sexp, exp_ahead // zzwake.s
.globl env_after, env_eq, env_na, env_nb, env_nnode, env_cpu_a, env_cpu_b // zzroam.s
.globl env_policy, env_expcopy, env_fmem, env_ram, env_tl // zzdnmul.s
.globl env_start, env_mv_fix, env_act, env_loc_type, env_loc_pick, env_q8copy, env_pin, env_ffn
.globl env_find_tensor, env_tab_local, env_eq, env_after
.globl env_tstr                     // _start knows the -t that env_start put in front by this address

# The entry point.  rsp = argc, argv, 0, the environment, 0.  Does not return.
.equ HW_NEED, 1<<8|1<<10|1<<20      // atomics, half floats in vectors, the dot product
.balign 4
env_start:
    mov r15, sp
    bl init_signals                 // (zzinit.s: a container can stop it) before anything that takes time
    ldr rbx, [r15]                  // argc
    add r12, r15, rbx, lsl #3       // the environment
    add r12, r12, #16
    mov rsi, r12
    mov r13d, #0
1:  add rsi, rsi, #8                // what the system tells of the machine lies behind it
    ldr t0, [rsi, #-8]
    cbnz t0, 1b
11: ldr rax, [rsi]
    add rsi, rsi, #16
    cmp rax, #6                     // AT_PAGESZ: 4096, 16384 or 65536
    b.ne 12f
    ldr rcx, [rsi, #-8]
    LA t0, page_size
    str rcx, [t0]
12: cmp rax, #16                    // AT_HWCAP
    b.ne 13f
    ldr r13, [rsi, #-8]
13: cbnz rax, 11b
    movz t0w, #0x500
    movk t0w, #0x10, lsl #16
    and r13d, r13d, t0w
    movz t0w, #0x500
    movk t0w, #0x10, lsl #16
    cmp r13d, t0w
    b.ne .Lnocpu
2:  ldr rsi, [r12]
    cbz rsi, 5f
    add r12, r12, #8
    LA rdi, v_isa
    bl env_var                      // env_after, under either name of the program (zzname.s)
    cbz rax, 3f
    mov rsi, rax
    mov ecx, #1
    LA rdi, s_neon
    bl env_eq
    b.eq 21f
    LA rsi, e_isa
    b die
21: adrp t0, env_fisa
    str rcx, [t0, :lo12:env_fisa]
    b 2b
3:  LA rdi, v_test
    bl env_var                      // env_after, under either name of the program (zzname.s)
    cbz rax, 32f
    mov rsi, rax
    LA rdi, s_localize
    bl env_eq
    b.eq 33f
    LA rsi, e_test
    b die
33: mov t0, #1
    adrp t1, env_test
    str t0, [t1, :lo12:env_test]
    b 2b
32: ldr rsi, [r12, #-8]
    LA rdi, v_mem
    bl env_var
    cbz rax, 2b
    mov rsi, rax
    mov ecx, #1
    LA rdi, s_file
    bl env_eq
    b.eq 31f
    mov ecx, #2
    LA rdi, s_copy
    bl env_eq
    b.eq 31f
    LA rsi, e_mem
    b die
31: adrp t0, env_fmem
    str rcx, [t0, :lo12:env_fmem]
    b 2b
5:  sub sp, sp, #128                // memory: sysinfo, totalram at 32 in units of the dword at 104
    mov rdi, sp
    SYSCALL SYS_sysinfo
    cbnz rax, 8f                    // (a system that does not tell it: memory counts as short)
    ldr eax, [sp, #104]
    ldr t0, [sp, #32]
    mul rax, rax, t0
    adrp t0, env_ram
    str rax, [t0, :lo12:env_ram]
    bl env_limit                    // (zzquota.s: no more than the control group may have)
8:  add sp, sp, #128
    bl env_topo
    adrp t0, env_threads            // in decimal, for the option
    ldr rax, [t0, :lo12:env_threads]
    LA rdi, env_tstr
    cmp rax, #10
    b.lo 9f
    mov edx, #0
    mov ecx, #10
    udiv t0, rax, rcx
    msub rdx, t0, rcx, rax
    mov rax, t0
    add eax, eax, #'0'
    strb eax, [rdi], #1
    mov rax, rdx
9:  add t0w, eax, #'0'
    bfi rax, t0, #0, #8
    strb eax, [rdi], #1
    ldr rbx, [r15]
    cmp rbx, #2
    b.lo .Lgo                       // no command: _start prints the usage
    ldr rsi, [r15, #16]
    LA rdi, s_env
    bl ver_word                     // env_eq, but "version" ends there (zver.s)
    b.eq env_report
    ldr rsi, [r15, #16]
    LA rdi, s_opt_t
    bl env_eq
    b.eq .Lgo                       // -t is given
# The count of threads goes in front of the arguments as "-t n", where _start looks
# for it: a new argument vector below the one of the system.
    add rsi, r15, rbx, lsl #3
    add rsi, rsi, #16
    mov r8d, #0                     // entries of the environment
1:  ldr t0, [rsi, r8, lsl #3]
    cbz t0, 2f
    add r8, r8, #1
    b 1b
2:  add rax, rbx, r8
    add rax, rax, #8
    lsl rax, rax, #3
    mov rdi, r15
    sub rdi, rdi, rax
    and rdi, rdi, #0xfffffffffffffff0
    mov sp, rdi                     // (first: nothing is written below the stack pointer)
    add rax, rbx, #2
    str rax, [rdi], #8
    ldr rax, [r15, #8]
    str rax, [rdi], #8
    LA rax, s_opt_t
    str rax, [rdi], #8
    LA rax, env_tstr
    str rax, [rdi], #8
    add rsi, r15, #16               // the other arguments, 0, the environment, 0
    add rcx, rbx, r8
    add rcx, rcx, #1
    REP_MOVSQ
    mov eax, #0                     // and an empty auxiliary vector
    str rax, [rdi], #8
    str rax, [rdi], #8
    b _start
.Lgo:
    mov sp, r15
    b _start
.Lnocpu:
    LA rsi, e_cpu
    b die

# rsi = a string, rdi = a prefix -> rax = the string after the prefix, or 0.
# Clobbers rcx, rdx.
env_after:
    mov ecx, #0
1:  ldrb t0w, [rdi, rcx]
    bfi rdx, t0, #0, #8
    uxtb t0w, edx
    cbz t0w, 2f
    uxtb t0w, edx
    ldrb t1w, [rsi, rcx]
    cmp t0w, t1w
    b.ne 3f
    add rcx, rcx, #1
    b 1b
2:  add rax, rsi, rcx
    ret
3:  mov eax, #0
    ret

# rsi, rdi = two strings -> the zero flag: they are equal.  Clobbers rax, rdx.
env_eq:
    mov eax, #0
1:  ldrb t0w, [rsi, rax]
    bfi rdx, t0, #0, #8
    uxtb t0w, edx
    ldrb t1w, [rdi, rax]
    cmp t0w, t1w
    b.ne 2f
    add rax, rax, #1
    uxtb t0w, edx
    cmp t0w, #0
    b.ne 1b
2:  ret

# The cpus the process may run on, each asked on itself: its memory node (getcpu), its
# core (CPUID leaf 0xB: the x2APIC id without the bits of the hardware threads), whether it
# is an efficiency core (leaf 0x1A) and, if so, whether it has a third-level cache (leaf
# 4): the low-power cores of a Core Ultra have none.  From that the order of the threads
# (env_cpu_a, env_cpu_b) and their number.  Where the system has no call for the cpus of a
# process (macOS), threads are not pinned and their number is the cores of the package.
# Clobbers all caller-saved registers.
env_topo:
    PUSH x30
    PUSH rbx
    PUSH rbp
    PUSH r12
    PUSH r13
    PUSH r14
    PUSH r15
    sub sp, sp, #64                 // 0: a mask of one cpu, 32: cpu, 36: node
    mov edi, #0
    mov esi, #(MAXCPU/8)
    LA rdx, env_mask0
    SYSCALL SYS_getaffinity
    cmp rax, #0
    b.le .Lt_none
    mov r12d, #0                    // cpu
    mov r13d, #0                    // records
.Lt_cpu:
    LA rax, env_mask0
    lsr t0, r12, #6
    add t1, rax, t0, lsl #3
    ldr t2, [t1]
    lsr t3, t2, r12
    tbz t3, #0, .Lt_next
    mov eax, #0
    str rax, [sp]
    str rax, [sp, #8]
    str rax, [sp, #16]
    str rax, [sp, #24]
    lsr t0, r12, #6
    add t1, sp, t0, lsl #3
    ldr t2, [t1]
    mov t3, #1
    lsl t3, t3, r12
    orr t2, t2, t3
    str t2, [t1]
    mov edi, #0
    mov esi, #(MAXCPU/8)
    mov rdx, sp
    SYSCALL SYS_setaffinity
    cbnz rax, .Lt_next
    str wzr, [sp, #36]
    add rdi, sp, #32
    add rsi, sp, #36
    mov edx, #0
    SYSCALL SYS_getcpu
    LA rbp, env_rec
    mov rax, r13
    lsl rax, rax, #4
    add rbp, rbp, rax
    str r12d, [rbp]
    ldr eax, [sp, #36]
    str eax, [rbp, #R_NODE]
    mov eax, r12d
    str eax, [rbp, #R_KEY]          // every cpu counts as a core of its own, and as a full one
    strh wzr, [rbp, #R_CLASS]
    mov ecx, #0                     // a record before it with the same core?
5:  cmp rcx, r13
    b.hs 6f
    LA rax, env_rec
    mov rdx, rcx
    lsl rdx, rdx, #4
    add t0, rax, rdx
    ldr edi, [t0, #R_KEY]
    ldr t0w, [rbp, #R_KEY]
    cmp edi, t0w
    b.eq 51f
    add rcx, rcx, #1
    b 5b
51: mov t0w, #1
    strb t0w, [rbp, #R_SIB]
6:  add r13, r13, #1
.Lt_next:
    add r12, r12, #1
    cmp r12, #MAXCPU
    b.lo .Lt_cpu
    adrp t0, env_nrec
    str r13, [t0, :lo12:env_nrec]
    mov ecx, #0                     // Efficiency cores without a third-level cache are
    mov edx, #0                     // low-power cores only beside efficiency cores that
1:  cmp rcx, r13                    // have one.  Where no efficiency core has one, they
    b.hs 2f                         // are the efficiency cores of the machine.
    LA rax, env_rec
    mov rdi, rcx
    lsl rdi, rdi, #4
    add t1, rax, rdi
    ldrb t0w, [t1, #R_CLASS]
    cmp t0w, #1
    cset eax, eq
    orr edx, edx, eax
    add rcx, rcx, #1
    b 1b
2:  uxtb t0w, edx
    cbnz t0w, 4f
    mov ecx, #0
3:  cmp rcx, r13
    b.hs 4f
    LA rax, env_rec
    mov rdi, rcx
    lsl rdi, rdi, #4
    add t1, rax, rdi
    ldrb t0w, [t1, #R_CLASS]
    cmp t0w, #2
    b.ne 31f
    mov t0w, #1
    add t1, rax, rdi
    strb t0w, [t1, #R_CLASS]
31: add rcx, rcx, #1
    b 3b
4:  mov eax, #SYS_setaffinity       // the cpus as they were
    mov edi, #0
    mov esi, #(MAXCPU/8)
    LA rdx, env_mask0
    SYSCALL SYS_setaffinity
    cbz r13, .Lt_none
    mov r8d, #-1                    // the lowest node: the first group
    mov ecx, #0
1:  LA rax, env_rec
    mov rdx, rcx
    lsl rdx, rdx, #4
    add t0, rax, rdx
    ldr eax, [t0, #R_NODE]
    cmp eax, r8d
    csel r8d, eax, r8d, lo
    add rcx, rcx, #1
    cmp rcx, r13
    b.lo 1b
# Twelve passes over the records: group, then first or second hardware thread, then
# class.  A pass appends the cpus of its kind in their order.
    mov r9d, #0
    mov r10d, #0
    mov r11d, #0
    mov r14d, #0                    // the cores that count for the number of threads
.Lt_pass:
    mov ecx, #0
.Lt_rec:
    LA rax, env_rec
    mov rdx, rcx
    lsl rdx, rdx, #4
    add rax, rax, rdx
    mov edx, #0
    ldr t0w, [rax, #R_NODE]
    cmp t0w, r8d
    cset t0w, ne
    bfi edx, t0w, #0, #8
    mov t0w, #6
    mul edx, edx, t0w
    ldrb edi, [rax, #R_SIB]
    add edi, edi, edi, lsl #1
    add edx, edx, edi
    ldrb edi, [rax, #R_CLASS]
    add edx, edx, edi
    cmp edx, r9d
    b.ne 3f
    ldr edi, [rax]
    ldrb t0w, [rax, #R_SIB]
    cbnz t0w, 1f
    ldrb t0w, [rax, #R_CLASS]
    cmp t0w, #2
    b.hs 1f
    add r14, r14, #1
1:  cmp r9d, #6
    b.hs 2f
    LA rsi, env_cpu_a
    strh edi, [rsi, r10, lsl #1]
    add r10, r10, #1
    b 3f
2:  LA rsi, env_cpu_b
    strh edi, [rsi, r11, lsl #1]
    add r11, r11, #1
3:  add rcx, rcx, #1
    cmp rcx, r13
    b.lo .Lt_rec
    add r9d, r9d, #1
    cmp r9d, #12
    b.lo .Lt_pass
    adrp t0, env_na
    str r10, [t0, :lo12:env_na]
    adrp t0, env_nb
    str r11, [t0, :lo12:env_nb]
    mov eax, #1
    cmp r11, #0
    cset ecx, ne

    add eax, eax, ecx
    adrp t0, env_nnode
    str rax, [t0, :lo12:env_nnode]
    cmp r14, #0
    csel r14, r13, r14, eq          // (cannot be zero since class-2 cores are promoted
# above when no class-1 core exists; kept as a guard)
    b .Lt_thr
.Lt_none:
    adrp t0, env_na
    str xzr, [t0, :lo12:env_na]
    adrp t0, env_nb
    str xzr, [t0, :lo12:env_nb]
    mov t0, #1
    adrp t1, env_nnode
    str t0, [t1, :lo12:env_nnode]
    mov r14d, #4                    // (not known: four)
.Lt_thr:
    LA rax, gn_tau
    LA rdx, gn_sig
    LA t0, gn_taup
    str rax, [t0]
    LA t0, gn_sigp
    str rdx, [t0]
    mov eax, #MAXTHR
    cmp r14, rax
    csel r14, rax, r14, hi
    bl env_quota                    // r14: no more than the control group gives time for (zzquota.s)
    adrp t0, env_threads
    str r14, [t0, :lo12:env_threads]
    add sp, sp, #64
    POP r15
    POP r14
    POP r13
    POP r12
    POP rbp
    POP rbx
    POP x30
    ret

# The third-level cache of the cpu this runs on, into the record at rbp: the x2APIC id
# with zeros for the bits of the cpus that share the cache (AMD: leaf 0x8000001D).  r15d = 1: leaf
# 0xB is there.  Clobbers rax, rbx, rcx, rdx, r14.


# `inferasm env`: what was found.
env_report:
    LA rsi, r_proc
    bl out_cstr
    LA rsi, r_p0
    bl out_cstr
    LA rsi, r_kern
    bl out_cstr
    LA rsi, r_k0
    bl out_cstr
    LA rsi, r_mem
    bl out_cstr
    adrp t0, env_ram
    ldr rax, [t0, :lo12:env_ram]
    cbnz rax, 1f
    LA rsi, r_unk
    bl out_cstr
    b 2f
1:  lsr rax, rax, #20
    bl out_u64
    LA rsi, r_mib
    bl out_cstr
    bl limit_report
2:  LA rsi, r_wauto
    adrp t0, env_fmem
    ldr rax, [t0, :lo12:env_fmem]
    LA rdx, r_wfile
    cmp rax, #1
    csel rsi, rdx, rsi, eq
    LA rdx, r_wall
    cmp rax, #2
    csel rsi, rdx, rsi, eq
    bl out_cstr
    LA rsi, r_nodes
    bl out_cstr
    adrp t0, env_nnode
    ldr rax, [t0, :lo12:env_nnode]
    bl out_u64
    LA rsi, r_thr
    bl out_cstr
    adrp t0, env_threads
    ldr rax, [t0, :lo12:env_threads]
    bl out_u64
    bl quota_report
    LA rsi, r_cpus
    bl out_cstr
    adrp t1, env_na
    ldr t0, [t1, :lo12:env_na]
    cbnz t0, 3f
    LA rsi, r_nopin
    bl out_cstr
    b 6f
3:  mov ebx, #0
4:  adrp t1, env_na
    ldr t0, [t1, :lo12:env_na]
    cmp rbx, t0
    b.hs 5f
    LA rax, env_cpu_a
    ldrh eax, [rax, rbx, lsl #1]
    bl out_u64
    mov t0w, #' '
    bfi rax, t0, #0, #8
    bl out_char
    add rbx, rbx, #1
    b 4b
5:  adrp t1, env_nb
    ldr t0, [t1, :lo12:env_nb]
    cbz t0, 6f
    LA rsi, r_bar
    bl out_cstr
    mov ebx, #0
7:  adrp t1, env_nb
    ldr t0, [t1, :lo12:env_nb]
    cmp rbx, t0
    b.hs 6f
    LA rax, env_cpu_b
    ldrh eax, [rax, rbx, lsl #1]
    bl out_u64
    mov t0w, #' '
    bfi rax, t0, #0, #8
    bl out_char
    add rbx, rbx, #1
    b 7b
6:  mov t0w, #10
    bfi rax, t0, #0, #8
    bl out_char
    b ver_env                       // the build, then exit_ok (zver.s)

# In the place of pin_self (thread.s): the calling thread to the cpu of thread index rdi.
# The first half of the threads takes the cpus of the first group in their order, the
# second half those of the second group; with one group all threads take its cpus.
# Clobbers rax, rcx, rdx, rsi, rdi, r11.
env_pin:
    adrp t0, env_na
    ldr rcx, [t0, :lo12:env_na]
    cbz rcx, 9f
    LA rsi, env_cpu_a
    adrp t1, env_nb
    ldr t0, [t1, :lo12:env_nb]
    cbz t0, 1f
    LA t0, pool_n
    ldr rax, [t0]
    add rax, rax, #1
    lsr rax, rax, #1                // threads of the first group (pool_half)
    cmp rdi, rax
    b.lo 1f
    sub rdi, rdi, rax
    LA rsi, env_cpu_b
    adrp t0, env_nb
    ldr rcx, [t0, :lo12:env_nb]
1:  mov rax, rdi
    mov edx, #0
    udiv t0, rax, rcx
    msub rdx, t0, rcx, rax
    ldrh ecx, [rsi, rdx, lsl #1]
    sub sp, sp, #32
    mov eax, #0
    str rax, [sp]
    str rax, [sp, #8]
    str rax, [sp, #16]
    str rax, [sp, #24]
    lsr t0, rcx, #6
    add t1, sp, t0, lsl #3
    ldr t2, [t1]
    mov t3, #1
    lsl t3, t3, rcx
    orr t2, t2, t3
    str t2, [t1]
    mov edi, #0
    mov esi, #(MAXCPU/8)
    mov rdx, sp
    SYSCALL SYS_setaffinity
    add sp, sp, #32
9:  ret

# What the weights of the model call for, once its tensors are known: env_sall, env_sexp,
# and from them whether the expert stacks are copied, which K kernels run and whether the
# experts of a pass are read ahead.  Keeps every register.
.equ env_ahead_fits, 2              // (on one memory node)
env_policy:
    PUSH x30
    PUSH rax
    PUSH rbx
    PUSH rcx
    PUSH rdx
    PUSH rsi
    PUSH rdi
    PUSH r8
    PUSH r9
    PUSH r10
    mov r8d, #0
    mov r9d, #0
    mov r10d, #0
1:  LA t1, n_tensors
    ldr t0, [t1]
    cmp r10, t0
    b.hs 3f
    mov rbx, r10
    lsl rbx, rbx, #T_SHIFT
    LA rax, tensors
    add rbx, rbx, rax
    adrp t1, g_tab                  // the two lookup tables are not in the copy
    ldr t0, [t1, :lo12:g_tab]
    cmp rbx, t0
    b.eq 2f
    adrp t1, g_tab+40
    ldr t0, [t1, :lo12:g_tab+40]
    cmp rbx, t0
    b.eq 2f
    bl loc_type                     // (the private K forms have the bytes of the file's)
    mov edi, eax
    ldr rsi, [rbx, #T_DIMS]
    bl type_row_bytes
    ldr t0, [rbx, #(T_DIMS+8)]
    mul rax, rax, t0
    ldr t0, [rbx, #(T_DIMS+16)]
    mul rax, rax, t0
    ldr t0, [rbx, #(T_DIMS+24)]
    mul rax, rax, t0
    add r8, r8, rax
    ldr t0, [rbx, #(T_DIMS+16)]
    cmp t0, #1
    b.ls 2f
    add r9, r9, rax
2:  add r10, r10, #1
    b 1b
3:  adrp t0, env_sall
    str r8, [t0, :lo12:env_sall]
    adrp t0, env_sexp
    str r9, [t0, :lo12:env_sexp]
    adrp t0, env_fmem               // the expert stacks: as INFERASM_MEM says, else copied
    ldr rax, [t0, :lo12:env_fmem]
    subs rax, rax, #1               // when memory is 1.5 times the whole copy and the copy
    b.pl 4f                         // has a use
    mov eax, #0
    mov rcx, r8
    lsr rcx, rcx, #1
    add rcx, rcx, r8
    adrp t1, env_ram
    ldr t0, [t1, :lo12:env_ram]
    cmp t0, rcx
    b.lo 4f
    mov eax, #1                     // (the private forms of the K blocks)
4:  adrp t0, env_expcopy
    str rax, [t0, :lo12:env_expcopy]
    mov ecx, #0                     // the kernels
    LA rsi, kf_tab_neon             // qdot.s on the private forms when the experts are copied,
    cmp rax, #0                     // else its Q8_0 kernels and the K kernels of qdotf.s
    csel rcx, rsi, rcx, eq
    adrp t0, env_kp
    str rax, [t0, :lo12:env_kp]
    adrp t0, env_kf
    str rcx, [t0, :lo12:env_kf]
                                    // experts in the file and a model that does not fit
    cbnz rax, 7f                    // into memory beside 4 GiB for the rest: read ahead
    mov rcx, r8
    mov rax, #(4 << 30)
    add rcx, rcx, rax
    adrp t1, env_ram                // (1); one that fits is looked after (2, zzwake.s)
    ldr t0, [t1, :lo12:env_ram]
    cmp t0, rcx
    mov ecx, #1
    b.lo 61f
    adrp t1, env_nnode
    ldr t0, [t1, :lo12:env_nnode]
    cmp t0, #2
    csetm ecx, lo
    and ecx, ecx, #env_ahead_fits
61: adrp t0, env_ahead
    str rcx, [t0, :lo12:env_ahead]
7:  mov t0, #1
    adrp t1, env_done
    str t0, [t1, :lo12:env_done]
    POP r10
    POP r9
    POP r8
    POP rdi
    POP rsi
    POP rdx
    POP rcx
    POP rbx
    POP rax
    POP x30
    ret

# In the place of loc_type (model.s) for its callers: the type a tensor has after
# model_localize.  rbx = tensor entry -> eax.  Clobbers nothing else.  Where the kernels
# read K blocks as the file holds them, those keep the file's type.
env_loc_type:
    PUSH x30
.Lenv_loc_type_in:
    adrp t1, env_done
    ldr t0, [t1, :lo12:env_done]
    cbnz t0, 1f
    bl env_policy
1:  bl loc_type
    adrp t1, env_kp
    ldr t0, [t1, :lo12:env_kp]
    cbnz t0, 2f
    cmp eax, #GT_Q4KP
    b.lo 2f
    cmp eax, #GT_Q6KP
    b.hi 2f
    sub eax, eax, #(GT_Q4KP-GT_Q4_K)
2:  POP x30
    ret

# The same where model_localize sizes the copy: an expert stack that stays in the mapped
# file takes no place in it, and the loop goes on with the next tensor (loc_skip) without
# a return to the caller.  rbx = tensor entry -> eax; clobbers nothing else.
env_loc_pick:
    PUSH x30
    adrp t1, env_done
    ldr t0, [t1, :lo12:env_done]
    cbnz t0, 1f
    bl env_policy
1:  adrp t1, env_expcopy
    ldr t0, [t1, :lo12:env_expcopy]
    cbnz t0, .Lenv_loc_type_in
    ldr t0, [rbx, #(T_DIMS+16)]
    cmp t0, #1
    b.ls .Lenv_loc_type_in
    add sp, sp, #16
    b loc_skip

# From loc_job (model.s), where it copies Q8_0 rows: rsi = the rows in the file, rdi =
# their place, rdx = their number, [rsp+24] = the bytes of a row, rbx = tensor entry.
# For the kernels of qdot.s the code there goes on (loc_q8_main).  For those of kfile.inc
# a row is all its f16 block scales, then its values in the order of the file, each plus
# 128 with AVX-VNNI (lossless); for zk_zen4.s eight blocks in turn (zk_tr8).  Then on to loc_next.  r8 = the blocks of a row, as the
# two instructions it replaces leave it; clobbers rax, rcx, rdx, rsi, rdi, r11, xmm0-xmm2.
env_q8copy:
    ldr r8, [rbx, #T_DIMS]
    lsr r8, r8, #5
    b loc_q8_main

# From mv_begin (blas.s), in the place of its call of type_row_bytes (edi = the type of
# the rows, rsi = their elements; -> rax = the bytes of a row): the kernels of kfile.inc
# where they are in use.  Q8_0 rows in the order of the file take mv_type GT_Q8_0, so
# that mv_rows hands their activations out as for any other type; the timers of mv_run
# then count them as type 8, where the rows of qdot.s are type 31.
# Clobbers rax, rcx, rdx.
env_mv_fix:
    adrp t0, env_kf
    ldr rcx, [t0, :lo12:env_kf]
    cbz rcx, type_row_bytes
    cmp edi, #GT_Q8R
    b.ne 1f
    ldr rax, [rcx]
    cbz rax, type_row_bytes
    LA t0, mv_kern
    str rax, [t0]
    ldr rax, [rcx, #8]
    LA t0, mv_kern_m
    str rax, [t0]
    mov t0, #GT_Q8_0
    LA t1, mv_type
    str t0, [t1]
    b type_row_bytes
1:  sub eax, edi, #12
    cmp eax, #(GT_Q6_K-GT_Q4_K)
    b.hi type_row_bytes
    tst rsi, #255
    b.ne type_row_bytes
    add t0, rcx, rax, lsl #3
    ldr rdx, [t0, #16]
    LA t0, mv_kern
    str rdx, [t0]
    add t0, rcx, rax, lsl #3
    ldr rdx, [t0, #40]
    LA t0, mv_kern_m
    str rdx, [t0]
    b type_row_bytes

# From mv_act (blas.s), in the place of its jump to act_q8kp: the activation in the order
# the kernel of the product reads.  rax = mv_kern; the registers of act_q8 are set.
# Clobbers r9, and as act_q8kp.
env_act:
    adrp t0, env_kf
    ldr r9, [t0, :lo12:env_kf]
    cbz r9, act_q8kp

    LA t0, mv_type
    ldr r9, [t0]
    sub r9, r9, #GT_Q4_K
    cmp r9, #(GT_Q6_K-GT_Q4_K)
    b.ls act_q8k                    // K blocks as the file holds them
    b act_q8kp


# From test-linear and test-linear-at (main.s), in the place of their call of find_tensor
# (rsi = the name, [rbp+16] too), and from the end of model_localize in the place of its
# call of tab_local: INFERASM_TEST=localize.
# env_find_tensor: -> rax as find_tensor; clobbers what find_tensor clobbers, and every
# caller-saved register when it places the weights.  env_tab_local: clobbers what
# tab_local clobbers.  Other commands are not changed by the variable.
env_find_tensor:
    PUSH x30
    adrp t1, env_test
    ldr t0, [t1, :lo12:env_test]
    cbnz t0, 199f
    POP x30
    b find_tensor
199:
    mov t0, #1
    adrp t1, env_tl
    str t0, [t1, :lo12:env_tl]
    bl model_localize
    adrp t0, env_tl
    str xzr, [t0, :lo12:env_tl]
    ldr rsi, [rbp, #16]
    POP x30
    b find_tensor
# tab_local, and what -w asks for.  Clobbers all caller-saved registers.
env_tab_local:
    PUSH x30
    adrp t1, env_tl
    ldr t0, [t1, :lo12:env_tl]
    cbnz t0, 1f
    bl tab_local
    POP x30                         // (zzlock.s) option -w
    b lock_weights
1:  POP x30
    ret

# From ffn (model.s), in the place of the "mov rbp, [rip+ws_base]" of its loop over the
# tokens after the experts of the pass are counted.  -> rbp = ws_base.  Keeps rbx and
# r12 .. r15; clobbers the flags and, where it reads ahead, the other registers.
env_ffn:
    PUSH x30
    adrp t1, env_ahead
    ldr t0, [t1, :lo12:env_ahead]
    cbz t0, 1f
    bl wake_ffn                     // (zzwake.s; exp_ahead where the model does not fit)
1:  adrp t0, ws_base
    ldr rbp, [t0, :lo12:ws_base]
    POP x30
    ret

# A model that does not fit into memory: the expert stacks stay in the mapped file and
# most of what a token needs of them is not in memory.  Read by page faults, a thread
# waits for the disk a few pages at a time.  So as soon as the experts of a pass are
# chosen (ex_cnt), the system is told which parts of the three stacks will be read
# (madvise, MADV_WILLNEED): it reads them ahead, all at once and in large pieces, while
# the products of gate and up are set up and run.  Changes no result.
# Keeps rbx, rbp, r12 .. r15; clobbers the other registers.
exp_ahead:
    PUSH x30
    PUSH rbx
    PUSH r12
    PUSH r13
    PUSH r14
    mov r12d, #0                    // expert
1:  LA rax, ex_cnt
    ldr t0w, [rax, r12, lsl #2]
    cbz t0w, 4f
    mov r13d, #8                    // gate, up, down (constants of model.s: "offset", or
# the assembler reads the memory at that address)
2:  adrp t0, cur_lt
    ldr rbx, [t0, :lo12:cur_lt]
    ldr rbx, [rbx, r13, lsl #3]
    ldr edi, [rbx, #T_TYPE]
    ldr rsi, [rbx, #T_DIMS]
    bl type_row_bytes
    ldr t0, [rbx, #(T_DIMS+8)]      // bytes of one expert
    mul rax, rax, t0
    mov rdi, rax
    mul rdi, rdi, r12
    ldr t0, [rbx, #T_DATA]
    add rdi, rdi, t0
    add rsi, rdi, rax
    bl wk_ask
    add r13d, r13d, #1
    cmp r13d, #10
    b.ls 2b
4:  add r12d, r12d, #1
    cmp r12d, #256
    b.lo 1b
    POP r14
    POP r13
    POP r12
    POP rbx
    POP x30
    ret

# What AVX-512 added above fills a page, so that the kernels behind this file keep their
# places within a page (T-PLACE).
