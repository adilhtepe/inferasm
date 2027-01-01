# Engineering rules

Accepted on 2026-12-07. Scope: everything under `src/`. IDs are stable; do not
renumber. Known deviations at the time of adoption are listed in [plan.md](plan.md).

<a id="r1"></a>**R1 - Pure assembly engine.** The engine is x86-64 assembly for GNU as in
Intel syntax, linked statically without libc; it talks to the kernel through system calls
only. Test and reference tools under `tests/` may be Python or C++. `a64/` is the same
engine for AArch64, under the same rule with that processor's assembly
([arm64.md](arm64.md)); the program under `gpu/` is not part of the engine.

<a id="r2"></a>**R2 - AVX and F16C only.** No AVX2, FMA or AVX-512 instructions. 256-bit
registers are for floating-point operations; integer vector work stays in 128-bit registers.
One exception since [D87](decisions.md#d87): the kernels of `src/kfile.inc` that
`src/zk_avx2.s` and `src/zk_vnni.s` assemble may use AVX2 and AVX-VNNI, and since
[D101](decisions.md#d101) those of `src/zk_zen4.s` AVX-512 with VNNI. The program runs
them only on a processor that reports those instructions (`src/zenv.s`), and they compute
what the AVX kernels compute, bit for bit on this model (test T-ISA; the exceptions,
which it does not meet, are in [usage.md](usage.md#the-machine)). Every other file keeps to the
rule, so the program still runs on a processor with AVX and F16C alone.

<a id="r3"></a>**R3 - Documented contracts.** Every routine exported with `.globl` states in
the comment above it its inputs, its outputs and the registers it clobbers. Routines that
preserve callee-saved registers say so. T-CLOBBER (`make check-clobber`,
[D175](decisions.md#d175)) compares the statement with the machine code for the general registers;
vector registers are stated by hand. A register that the caller may read afterwards is named as a
result: behind `->` (after a semicolon with what it is: "rdx = the bytes"), or as one that
"advances", "moves on", "grows" or "goes behind" something. A register that all routines
of a file move on is named once, in its head: "In this file r15 = ...". A routine that never returns
says so.

<a id="r4"></a>**R4 - Fail loudly.** A failure ends the program through `die` with a message
that starts with `inferasm: ` (`q4asm: ` until [D107](decisions.md#d107)). A routine must not return a wrong result silently: assumptions
about sizes, types and block multiples are checked where the data enters.

<a id="r5"></a>**R5 - Verified before use.** Every kernel and every layer is compared with
an independent oracle (gguf-py, NumPy, or the llama.cpp reference tool) before other code
depends on it. The check gets a stable test ID in the workflow guide.

<a id="r6"></a>**R6 - Comments.** English, ASCII only, short; formulas are written where the
code implements them.
