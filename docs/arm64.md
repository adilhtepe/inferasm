# The AArch64 port

The engine is x86-64 assembly ([R1](standards.md#r1)) and no line of it assembles for
another processor. `a64/` is the same program for AArch64 (ARMv8.2, GNU as), file by file
and routine by routine. It was begun on 2026-12-24 for one ARM server; this page is its
plan and its record. It owns the milestones of the port (A1 to A9) as
[plan.md](plan.md) owns those of the engine.

**State: all nine milestones are done, and the port runs on an ARM processor.** `inferasm-a64` has every command,
option and endpoint of the x86 build: Qwen4-35B-A3B from the ids to the logits, to text with
drafts and to the server, decisions, embeddings, the chat server for models of [other
architectures](architecture.md#other-models), adapters, kept conversations. Until 2026-12-28 it had no more than the
products, the tokenizer and the pass of those other models; since [D117](decisions.md#d117)
most of its files are made from `src/` by a program. On 2026-12-29 every check without a model passed on the
machine described below, and Qwen3.5 with 2 and 9 billion weights gave the bytes of the x86 engine there
([with their speed](#models-on-an-arm-processor)). Qwen4-35B-A3B does not fit into the memory of that machine; since 2026-12-30 it has run
there from the disk, with the bytes of the x86 engine and [at half a token a second](#the-large-model-from-the-disk)
([What has been checked](#what-has-been-checked)).

## The machine it was begun for

As the system reported it on 2026-12-24 (`lscpu`, `/proc/meminfo`). Names and addresses
are deliberately not here.

| | |
|---|---|
| Processor | ARM Neoverse-N1, stepping r3p1 |
| Cores | 2, one hardware thread each, one memory node (a virtual machine at a cloud provider) |
| Memory | 11.6 GiB, no swap. On that day 9.4 GiB of it were held by other programs of the machine and 1.2 GiB were available |
| Disk | 193 GB, 177 GB free |
| System | Ubuntu 26.04.1 LTS, Linux 7.0.0-1017-oracle aarch64; transparent huge pages `madvise` |
| Tools | GNU assembler and linker 2.46, GNU Make 4.4.1, g++ 15.2.0, Python 3.14.4 |

Processor flags: `fp asimd evtstrm aes pmull sha1 sha2 crc32 atomics fphp asimdhp cpuid
asimdrdm lrcpc dcpop asimddp`.

What the port will use of them: `asimd` (128-bit vectors for floats and integers; there
are no wider ones), `asimddp` (the dot product of bytes, `sdot` / `udot`: the multiply of
the integer kernels in one instruction), `fphp` and `asimdhp` (half floats, for the block
scales of Q8_0 rows and the attention caches, where the server uses F16C) and `atomics`
(compare-and-swap for the claim words of the thread pool).

<a id="what-this-machine-cannot-do"></a>**What this machine cannot do, whatever the port becomes.** The model is 36 GB of files.
Left in the mapped file as on the laptop ([machines/laptop.md](machines/laptop.md)), the expert stacks are 20.4 GiB that a
pass picks rows from; the copy of the other weights is 2.3 GiB, the state sets 1.1 GB,
and each token of context adds 22 KB. With 11.6 GiB shared with other programs the
weights of a pass come from the disk, not from memory, and two cores read what the
server reads with 24. No model file was found on the machine. The port was asked for
(2026-12-24) in that knowledge: it makes the engine run on AArch64, and it will run
the model at a useful speed only on an ARM machine with the memory for it.
Slowly it does run: with the other programs stopped the copy and the state sets fit, and the engine reads the experts that are not in memory
from the file ([measured on 2026-12-30](#the-large-model-from-the-disk)). The estimate that stood here before, 15 to 25 seconds a
token, was too high by a factor of about seven: it took every expert of every token to come from the disk, but tokens that follow each other
pick many of the same ones, and those are still in the page cache.
What fits a machine like this one are the models of A9: one of a billion weights is about 1 GB in 8 bits.

## How the port is written

- **Same files, same routines, same order.** `a64/io.s` is `src/io.s`, `gguf_load` is
  `gguf_load`. Forty-nine files are made from those of `src/` by `tools/a64/port.py`
  ([below](#the-files-made-by-toolsa64portpy)): a change to `src/` reaches them by running it.
  The others are written by hand, and a change to `src/` is carried over where it was made:
  `io`, `util`, `gguf`, `math`, `math2`, `vec`, `dequant`, `tok`, `lora`, `qdot`, `qdotf`,
  `thread`, `page` and `pooltest`. What `src/` has in a file of its own only so that measured code
  keeps its place, these have where it belongs: `out_write` and `die_flush` of `src/zzio.s`
  are in `a64/io.s`, the routines of `src/ztok.s` in `a64/tok.s`.
- **The registers keep their x86 names.** `a64/defs.inc` gives fifteen AArch64 registers
  the names of the x86-64 registers they stand for (`rdi` is `x0`, `rax` is `x6`, `rbx`
  is `x19`, ...), so that the contract above every routine ("rdi = path -> rax =
  address, clobbers rcx, rdx") is the one of `src/`, word for word, and a routine can be
  read beside its original. `rdi rsi rdx r10 r8 r9` are `x0` to `x5`: the arguments of a
  system call are in the same registers on both machines. `t0` to `t7` (`x10` to `x17`)
  are scratch: what x86 does with a memory operand in one instruction takes a register
  here, and any call may change them.
- **What has no counterpart, and what stands for it:**

  | x86-64 | AArch64 |
  |---|---|
  | `call` / `ret` with the return address on the stack | `bl` / `ret` with it in `x30`; a routine that calls another keeps `x30` on the stack |
  | `push` / `pop`, 8 bytes | 16 bytes a register (`PUSH`, `POP`, or pairs with `stp` / `ldp`): the stack pointer must stay 16-byte aligned |
  | `syscall` with the number in `rax` | the macro `SYSCALL <number>`; other numbers, and `openat` for `open` |
  | flags after every arithmetic instruction | only after `adds`, `subs`, `cmp`, `cmn`, `tst`; `jc` after `mul` is a test of `umulh` (`MULHI`) |
  | `div` (faults on 0) | `udiv` and `msub` (0 gives 0: every divisor is checked or known before) |
  | `rep movsb`, `repe cmpsb` | byte loops |
  | 8- and 16-bit register names | `ldrb` / `strb` / `ldrh` / `strh`; `out_char` and `str_eq` leave `rax` whole |
  | comments after `#` | `//` after an instruction (`#` begins an immediate) |
  | `.word` (2 bytes), `.align` (in bytes) | `.hword`, `.balign`: here `.word` has 4 bytes and `.align` is a power of two |

- **Messages, exit statuses and output are those of `src/`,** byte for byte, so the
  checks of the engine are the checks of the port. Two things are its own: `env` names an ARM
  processor and one level of kernels, `neon`, which is also the only value `INFERASM_ISA` takes
  here; and `test-pool`, a command for the thread pool. Its build identity is over its own
  sources.
- **Floats.** The vectors are 128 bits wide (`v0` to `v7` stand for `xmm0` to `xmm7`;
  where `src/` uses the 256 bits of a `ymm` register, two of them: `v0` and `v16` for `ymm0`). Every operation is
  the one of `src/`, in its order, and none is fused into a multiply-add, although the
  processor could: a fused one rounds once instead of twice and gives other bits. So a
  value that is a number has the bits the x86 engine gives it (T-EXP and T-MATH ask for
  that). Where x86 picks one of two operands by a comparison (`vminss`, `vmaxss`: the
  second when either is a NaN), the port compares and selects too: `fminnm` and `fmaxnm`
  would answer otherwise for a signaling NaN. A NaN that an operation makes has another
  sign bit than on x86. Finite weights and activations make one only after an overflow
  (an infinity less an infinity), which the values of a model do not reach.
- **The thread pool is written anew.** `src/thread.s` is the most machine-bound file of
  the engine (written for the server's two memory nodes of twelve cores; since
  [D87](decisions.md#d87) `src/zenv.s` gives it the cpus of the machine it finds): shares and
  chunks tuned to the machine, threads without work fetching the weights of the next
  product, two helper threads for short calls, words laid out against one processor's
  prefetcher. It also takes for granted the
  order in which an x86 processor makes the stores of one thread visible to another,
  which an ARM processor does not keep. `a64/thread.s` has the same entry points with the
  same contracts on a plainer pool, in which every word that two threads read and write
  without a job between them is read with `ldar` and written with `stlr` or an atomic
  instruction; its head says how a job is announced and how rows are handed out. A row
  is the same whichever thread computes it, so the results do not depend on the pool.
- **Products.** `a64/blas.s` and `a64/qdot.s` follow their originals for what a product
  is (segments, activations, pairs, the row job, the float kernel) and leave out what
  `src/` does for its server between two products: the list for the idle threads, the
  timers per element type, the choice of chunks by the size of the job.
- **Integer kernels.** They form their sums of products with `sdot`: four bytes of
  weights and of the activation to one 32-bit sum, which is what `vpmaddubsw` and
  `vpmaddwd` leave in each of the four places of a vector in `src/`. The float
  operations on those sums are the ones of `src/` in its order, so a product has the
  bits it has there. The kernels for K-quant rows (`a64/qdotf.s`) are written anew: a
  block of 256 weights is unpacked once into sixteen registers, and then every
  activation of the segment is multiplied with it; the kernel for one activation is the
  kernel for several, called with one, so a batch has the bits of single products by
  construction. One difference from `src/` is known, in Q8_0 products: where `act_q8`
  writes -128 (the same bytes in both builds), `kern_q8` of `src/` multiplies a negative
  weight with it to a product of the wrong sign, |w| * -128, and `sdot` forms w * -128.
  `act_q8` writes -128 for a NaN, for an infinity, and for every value of a block of 32
  whose largest magnitude is above 0 and below 127 / FLT_MAX (about 3.7e-37): 127 / max
  overflows there. So the two builds differ for such blocks of finite values too; the
  results are below about 1e-33 in magnitude and neither is the product. (An
  independent review found the finite case: one row of weights -3 and +2 against
  activations of 1e-37 gives -8.06e-36 in `src/` and +1.61e-36 in the port, where the
  product is -1.6e-36. The K kernels have the same bits with such bytes. `dn_kq8` of `a64/zzdnmul.s`, the
  products of the dense decoders, differs in the same way.)
- **Private forms.** `model_localize` copies K rows as they are in the file: the kernels for
  the file's form unpack a block once for all activations, so there is no interleaved form.
  The rearranged Q8_0 rows and the rows of 6, 5 and 4 bits (`-q`) are those of `src/`, with
  kernels of their own (`kern_q8r`, `kern_n6`, `kern_n5`, `kern_n4` in `a64/qdot.s`).
- **Pages.** A page has 4,096 bytes on x86-64; a kernel for AArch64 may have pages of 16 or 64 KB. The ranges
  that `src/` gives back or asks for (`madvise`, `mincore`) go through `a64/page.s`, which fits
  them to the pages that the system names when the program starts.
- **Not carried over:** the padding (`.skip`) that keeps code where it was measured on
  the server; the threads that leave a crowded cpu, and with them `INFERASM_CPUS`
  ([D144](decisions.md#d144)): it was measured on none of these processors. A quota of the control group lowers the number of threads
  here too ([D187](decisions.md#d187)).
- **Cores of two kinds.** `a64/zenv.s` does not ask what kind of core a cpu is: each counts as a
  full one and gets a thread, the slow ones too. On a processor that has both, `taskset` with
  the fast cpus keeps the threads on them, and `-t` follows; `-t` alone takes the cpus of the
  lowest numbers, which are the slow ones on many of these processors. Not measured.

### The files made by tools/a64/port.py

`blas model gen fiber chat http json main zzchat zzdense zzdnlin zzdnmul zreq znum zserve zzwhole zzwith zpark
zhparam zenv zzsys zver zzname zzhook zzwake zzpart zzdnmoe zztool zzcall zzcoder zzllama zzmist zzmtool zzspm zzplain zzxcall zzrows zzpage zzfew zzlock zzquota zzinit zzdoor zzlong zzlogp zzzjread zzzjwalk zzzjserve zzzschema zzzseq zzzturn` and the two files they include, `zztpl.inc` and `zzzjinja.inc`.

    python3 tools/a64/port.py            write them
    python3 tools/a64/port.py --check    are they what it would write? (T-PORT, make check-port)
    python3 tools/a64/port.py --with PT_CHECK zzwith <file>    zzwith.s as T-PART's program has it

It reads the sources as the assembler does, with their constants, macros and conditions, and
follows the whole program (`flow.py`): which registers, which parts of them and which flags are
still read after an instruction, and what lies on the stack at each. From that `emit.py` writes
the AArch64 instructions that do the same, and no more of it than is read: an `add` becomes
`adds` only where a later instruction asks for its flags, a 32-bit result is not widened where
nobody looks at the upper half. The comments come along. A routine that is jumped to from code with `x30` on the stack
already is entered behind its `PUSH x30` (the label `.L<name>_in`), by a table of jumps as by a jump to its name
([D154](decisions.md#d154)); from another file, a jump takes `x30` off the stack first. Three things are for a person:

- **What has no counterpart** (a signal frame, the switch between fibers, `cpuid`, a kernel that
  is one long use of 256-bit registers) stands in `tools/a64/hand/<file>.s`, each passage under
  the lines of `src/` it stands for. When those lines change, the program stops there and says so.
- **What needs a look** is reported: a flag that the two processors set differently and that is
  read, a number outside of what an instruction can hold, two forms of the stack at one label.
  `tools/a64/seen.txt` has the reports that were looked at; a new one ends the run with status 1.
- **The result is read and checked like any other source.** It is in the repository, the
  assembler needs nothing but it, and the checks compare what it computes.

So a change to `src/` is: change it, run `port.py`, look at what it says and at the difference in
`a64/`, `make check-a64`. T-PORT is in `make check` and fails until that is done. So is T-A64READ,
which reads the result without an assembler ([D181](decisions.md#d181)): on a machine that is no ARM one it is all that is
known of a changed port until `make check-a64` has run. A file whose
counterpart is written by hand (`tests/port_check.py` names them) is carried over by hand; there T-PORT
sees only a constant of `src/defs.inc` that the counterpart has not. `a64/defs.inc` is written by hand too: a constant
that stays a name in a made file (in data, in another constant, in an address) and is not there stops `port.py`
([D179](decisions.md#d179)).

## Building and running

    make inferasm-a64          # the binary: static, no libc
    make check-a64          # the checks below

On an x86-64 machine the Makefile assembles with the cross binutils
(`binutils-aarch64-linux-gnu`) and runs the binary with `qemu-aarch64-static`
(`qemu-user-static`); on an AArch64 machine it uses `as` and `ld` and runs the binary as
it is. `build/a64/run` is the command the checks start. The sources are assembled for
ARMv8.2 with the dot product (`-march=armv8.2-a+dotprod`): the thread pool of A3 (b)
uses the atomic instructions of ARMv8.1, the integer kernels of A4 `sdot`.

`make check-a64` runs the checks of `make check-nomodel` that say something about the port.
Where the port must write what the x86 engine writes (T-EXP, T-MATH, T-LINEAR, T-KFILE,
T-LORA, T-LOSSY, T-TOKFILE, T-SPM, T-DENSE, T-DNGEN), it on an x86-64 machine builds that engine and runs it beside the port. On an AArch64
machine it cannot be built, and the checksums of its output that the Makefile records
stand for it. The x86 engine chooses its kernels when it starts
([D87](decisions.md#d87)): T-KFILE runs it with the kernels of every level the processor
has, and the port must write the bits of each. The checks with a part in assembly (T-HC, T-FEW,
T-QSA, T-KEEP, T-SCHEMA, T-WHOLE, T-LONG, T-SAMPLE, T-ACT, T-JSON, T-PROMPT, T-WAKE, T-LOCK, T-DAY, T-STUB) take the objects of the port, and `port.py --driver`
translates that part (`tests/objtools.py`).

With a model, any check runs on the port with `Q`: `make check-srv Q=build/a64/run`. `make check-a64` runs nothing of the
experts, the linear attention, the tables of the embedding and the draft head in `a64/model.s`: after a
change there, `make check-fwd check-batch check-decide Q=build/a64/run`. T-PART has a program of its own,
`build/a64/part/inferasm`, which `make check-part Q=build/a64/run` builds. Under
emulation a token of Qwen4-35B-A3B takes seconds, and limits of time in a check can fail there
that say nothing about the port: `CHECK_SLOW=30` multiplies them.

T-WAKE needs a file system whose pages the system lists (ext4, xfs, btrfs; not tmpfs, not ZFS) and says so
where it did not run.

## Milestones

| | What | Files of `src/` (lines on `main` at `84d3c8f`) | Checks | State |
|---|---|---|---|---|
| A1 | Output, helpers, the GGUF reader, `list` | `io.s` (107), `util.s` (135), `gguf.s` (387), the entry of `main.s`, the type tables of `blas.s` | T-GGUF for the 24 files read with `list`; T-LIST on files written by the test | **Done 2026-12-24**, under emulation |
| A2 | Dequantization of the eight element types, `expf`; `dequant`, `test-exp` | `dequant.s` (320), `math.s` (53) | T-DEQUANT on a file written by the test, bit for bit against gguf-py; T-EXP against NumPy, and the bits of the x86 engine | **Done 2026-12-24**, under emulation |
| A3 | (a) The functions built on `expf` and the vector helpers, with a command that writes their values, `test-math`, in both builds. (b) Threads, products, the float kernel; `-t`, `-b`, `test-linear`, `test-linear-at`. (c) Adapters; `--lora`, `--lora-scaled`, `test-lookup` | (a) `math2.s` (206), `vec.s` (247). (b) `thread.s` (830; not line by line, see below), `blas.s` (602), the row job and the float kernel of `qdot.s`. (c) `lora.s` (889), and what it needs of two files that come later: the number routines of `json.s` (A8) and the names of the tensors with `model_lora_kind` of `model.s` (A6) | (a) T-MATH against NumPy, and the bits of the x86 engine. (b) T-LINEAR on a file written by the test; T-POOL. (c) T-LORA, and the bits of the x86 engine | **Done 2026-12-24**, under emulation |
| A4 | (a) Quantizing an activation, the kernel for Q8_0 rows, the kernels for Q4_K, Q5_K and Q6_K rows in the form of the model file, the kernels for several activations, with `sdot`. (b) The private forms that `model_localize` writes (the K blocks with interleaved weights, the rearranged Q8_0 rows, the 6, 5 and 4-bit rows) and their kernels | (a) `act_q8`, `act_q8k`, `kern_q8`, `kern_float_m` and the path of `mv_rows` for several activations of `qdot.s`; the kernels for K rows in the file's form, which the port has in `a64/qdotf.s` (on the branch the port was begun on they were `src/qdotf.s`, 724 lines; on `main` they are `src/kfile.inc`; not line by line, see above). (b) the rest of `qdot.s` (3,275 in all) | (a) T-KFILE, with Q8_0 rows since this milestone: NumPy, a batch against single products, and the bits of the x86 engine. (b) the same on rows the port has localized | **Done**, under emulation: (a) 2026-12-24, (b) 2026-12-28 (K rows keep the form of the file, see above; T-LOSSY for the rows of `-q`) |
| A5 | The tokenizer; `tokenize` | `tok.s` (875); `unitab.inc` is used as it is in `src/` (data only) | T-TOKFILE, a check on a vocabulary the test writes, against a tokenizer in Python and the ids of the x86 engine; the three tokenizer files of T-GGUF. T-TOK (llama.cpp, the model's vocabulary) needs the model | **Done 2026-12-24**, under emulation; T-TOK 2026-12-28 |
| A6 | The forward pass | `model.s` (6,080) | T-FWD1, T-FWD5, T-FWD5F, T-FWD5B, T-BATCH; the 127 files of T-GGUF that are read with `fwd` (2 for shapes, 125 for the metadata: `model_init` then needs `hp_check` of `src/zhparam.s`) | **Done 2026-12-28** ([D117](decisions.md#d117)), under emulation |
| A7 | Generation, drafts, two requests at a time | `gen.s` (3,183), `fiber.s` (241) | T-SPEC | **Done 2026-12-28**, under emulation, with `gen` against the x86 engine and T-AGAIN; T-SPEC [was ended before its end](#what-has-been-checked); on the ARM machine it [passed, 2027-01-01](#t-spec-on-the-arm-machine) |
| A8 | JSON, chat, the server | `json.s` (855), `chat.s` (3,449), `http.s` (819), `main.s` (1,658; its entry is in A1) | T-CHAT, T-SRV, T-AGAIN | **Done 2026-12-28**, under emulation, but for T-SRV with the model, which [was ended before its end](#what-has-been-checked); the part of T-SRV that other models have [ran on the ARM machine, 2027-01-01](#t-srv-with-other-models), and what only the server of the large model has [passed there with short texts](#t-srv-short-texts) the same day; with decisions, embeddings and the chat server for the models of A9 (T-DECIDE, T-EMBED, T-DNCHAT, and T-DNDECIDE since [D120](decisions.md#d120)) |
| A9 | Models of the architectures `llama`, `qwen2` and `qwen3` ([Other models](architecture.md#other-models), [D106](decisions.md#d106)): `fwd`; `gen` since [D110](decisions.md#d110); and `qwen35` ([D123](decisions.md#d123)) | `zzdense.s` (added with this milestone; `dense.inc` is used as it is, data only), `zzdnmul.s`, `zzdnlin.s` | T-DENSE and T-DNGEN against NumPy, and the bits of the x86 engine | **Done 2026-12-27**, `gen` 2026-12-28, `qwen35` 2026-12-29, under emulation; `embed` and the chat server with A8 |

Not decided by a measurement, for want of an ARM machine with more than two cores: the chunks of the
row jobs, the length of the spin before a thread sleeps, the number of threads. (With two, both threads were
busy through a whole prompt: [D134](decisions.md#d134).) The timers count
ticks of the system's counter (`cntvct_el0`), so what `gen` and `fwd` print as `Mcycles` are
millions of ticks of it; the one place where a time decides something, the cost of a draft
(`ct_now` in `a64/gen.s`), is scaled to the unit of the first values it is compared with.

## What has been checked

2026-12-24, in a cloud container on x86-64, the binary run by `qemu-aarch64-static` 8.2.2,
assembled by GNU as 2.42:

- T-GGUF, the 24 of its 29 files that are read with `list`: each stopped with its message
  and exit status 1, the valid one listed. The other five need `tokenize` and `fwd`
  (three of them run since A5).
- T-LIST on two files written by the test (`tests/list_check.py`): ten tensors of every
  element type a file may hold, metadata of every value type with arrays, the first file
  with `general.alignment` 64 and the second without, both with headers that end where
  the two alignments give different offsets. The table is what gguf-py reads; the x86
  engine prints the same.
- They fail when a fault is put into `a64/gguf.s`: without the test for a key length
  that wraps, T-GGUF fails one file; without the step to the next aligned offset, T-LIST
  and T-GGUF fail; with `general.alignment` not stored, or not set back to 32 for the
  next file, T-LIST fails.

Milestone A2, the same day and place:

- T-DEQUANT on a file written by the test (`tests/dequant_file_check.py`): a tensor of
  each of the eight element types, 2,304 values of random blocks with any finite scale
  (zero, negative and subnormal among them). `dequant` writes the bits gguf-py's
  dequantizer gives, for the whole tensor and for a part; the x86 engine too.
- T-EXP (`tests/exp_check.py`): the 18,001 values of `test-exp` are within 7.4e-8 of
  NumPy's exponential (the limit is 1.5e-7), and they are the bits the x86 engine
  writes.
- They fail when a fault is put into `a64/`: the upper two bits of Q6_K from the wrong
  place and the upper nibble of IQ4_NL shifted by 3 (T-DEQUANT, half of the values);
  `expf` rounding its exponent down (T-EXP, the bound and the bits).

Milestone A3 (a), the same day and place:

- T-MATH (`tests/math_check.py`): `test-math` on three files: 805 values between -30 and
  30; 85 values up to 1e-3, where the eps of the norm decides its scale; 85 values up to
  +-100, beyond the bounds `expf` and `vexp8` hold their argument to. The thirteen
  results (sigmoid, SiLU, softplus, sine and cosine, their vector forms with the tails,
  `swiglu`, `vec_mul`, `vec_scale`, the RMS norm without and with weights and four at a
  time, rounding to half precision) are within their bounds of NumPy, 1.5e-7 at worst,
  and they are the bits the x86 engine writes, 13,549 values. Since [D100](decisions.md#d100)
  a fourth file has the angles of the rotation up to position 262,143, 38,639 values in all,
  the same bits under emulation.
- It fails on faults put into `a64/`: the upper half of `vexp8` taking the remainder of
  the lower, `softplusf` not raising its exponent, the norm leaving out a quarter of the
  squares. While it was written it failed on a real one: the loads of `rms_norm` went
  into a register that held one of its sums.

After a review of A2 (2026-12-24): `expf` and `vexp8` took the bounds of their argument
with `fminnm` / `fmaxnm` and gave another number than x86 for a signaling NaN. With the
comparison and selection they have now, both builds were given 92,312 arguments (every
kind of NaN, infinities, subnormals, random bit patterns, the neighbours of every
rounding tie, values between -100 and 100) through a driver outside the repository: no
value differs. T-MATH has a file with such arguments since 2027-01-01 ([D173](decisions.md#d173)); on the
ARM processor it gives the recorded bits ([the run of 2027-01-01](#the-checks-without-a-model-on-2027-01-01)).

After a review of A3 (a) (2026-12-24): T-MATH had only its first file, in which no
result depends on the eps of the norm or on the bounds of `vexp8`; the port passed
without either. The two other files are for that, and it fails without either now.
`sincos` of an angle past 1.4e19 (2^63 quarter turns; the engine's angles are far below)
differed, because the conversion to an integer overflows to the smallest one on x86 and
to the largest here: the port turns the largest into the smallest. Forty such angles
through `test-math`: the same bits in both builds. What the review could not tell apart
by any value: the terms of the series that lie below single precision (the first
coefficient of the logarithm, of the sine and of the cosine, the low part of pi/2); for
those the evidence is that the lines read the same.

Milestone A3 (b), the same day and place:

- T-LINEAR on a file written by the test (`tests/linear_check.py`): matrices of the three
  float types (rows whose length is no multiple of 16, a matrix of 4,096 rows for many
  chunks, a stack of three) and of the five quantized types. Every product of
  `test-linear` and `test-linear-at`, of a whole matrix and of a part, with 1 to 4
  threads and with 1 and 3 activations, is within 1e-5 of NumPy's on the weights as
  gguf-py dequantizes them; a batch equals single products bit for bit; and for the
  float types the port writes the bits of the x86 engine, with any number of threads.
  264 products. (The x86 engine multiplies the quantized types with a quantized
  activation, other arithmetic; the port will when it has the integer kernels.)
- The pool: the same product 360 times with 1 to 64 threads, each time 41 row jobs over
  2,000 rows: no run hung and every output was the same.
- T-LINEAR fails on faults put into `a64/`: the dot product leaving out a quarter of its
  sums; the second half of the threads ending where the first does.
- `pool_run`, `pool_pair` and `part_range`, which no command of the engine calls yet,
  were not checked then (T-POOL checks them now, see below). **Not checked:** the pool
  where it matters: the emulator runs on an x86 processor and keeps that
  processor's order of stores, so it cannot show a missing `ldar` or `stlr`. Only an ARM
  processor can, and a race there shows rarely.
- A whole matrix is not split between the two halves of the threads by these commands
  (its split is `model_localize`'s, which they do not run, in `src/` neither): all its
  rows are the second half's, and the first half takes them over. Both halves at work on
  their own rows is what the products of a part of a matrix check.

After a review of A3 (b) (2026-12-24), which read the pool against Arm's model of the
order of accesses and found no fault in it or in the products:

- A thread without a processor of its own number stayed on processor 0, the main
  thread's, which a worker starts with; four threads on the two cores of the machine
  above would have been three on one core. Such a thread may now run on any.
- T-LINEAR passes when no worker computes anything (the main thread does every row), and
  with two threads a worker took part in few of its products. **T-POOL** is for the pool:
  `inferasm-a64 test-pool` (`a64/pooltest.s`, a command `src/` has not) runs 300 row jobs,
  200 jobs of every thread, `pool_pair` and `part_range`, and stops when a row was not
  computed exactly once, a thread did not run a job exactly once, a call was lost or two
  shares do not follow one another; `tests/pool_check.py` runs it with 1 to 64 threads
  and asks that the work was shared (the pool counts the chunks of every thread). It
  fails when workers take no part, when a chunk is claimed by a plain store (no end:
  rows are computed twice), when a worker runs a job twice. On an ARM processor it is
  the check of the pool's order of accesses, as far as running it can be one.
- On an AArch64 machine T-LINEAR had nothing in place of the x86 engine's bits. The
  weights of the test are made without a random-number library now, and the checksum of
  the float types' outputs is recorded like those of T-EXP and T-MATH.
- **No saved check** ran a product of several segments then (the experts' products have many;
  `src/` has no command for one either): the rows before a segment, the split of later
  segments, their pairs. The review ran 2,000 such products of the port in a harness of
  its own, with up to 40 segments of three tensors and 1 to 7 threads: every row had the
  bits of the port's own dot product. T-DENSE runs them in both builds since it has models with
  experts ([D173](decisions.md#d173)).
- In both builds a row of F16 values whose length is no multiple of 8, or of BF16 values
  no multiple of 4, loses its last values in a product (the dequantizer converts whole
  groups). The model has no such row.

Milestone A3 (c), the same day and place:

- T-LORA (`tests/lora_check.py`, the test of the x86 engine, now for any number of
  binaries): adapters of F16, F32 and BF16 values and of ranks from 1 to 32 on a matrix,
  two scaled adapters on one matrix, a zero scale, the three matrices of a stack with a
  part of their rows, rows of the two lookup tables, the two convolution weights, and
  five adapters that must be refused. Every result of the port is NumPy's within the
  test's bound, and it is the result of the x86 engine bit for bit (the base matrices of
  the test are F32, which both builds multiply through the float kernel).
- Products of 2, 3 and 5 activations with two adapters on the matrix, and of 3 with one
  on a part of a stack: added to the test after an independent review showed that it
  ran no product of several activations, so that a fault in the projection of any
  activation but the first passed it. Each is NumPy's result and, bit for bit, the
  single products.
- It fails on faults put into `a64/lora.s`: two sums of the F16 dot product added in the
  other order (seen by the test's comparisons of bits, with NumPy it is within the
  bound), every matrix of a stack projected with the first one's A, alpha / rank not
  applied, every activation projected into the buffer of the first (seen only since the
  products of several activations are in the test).
- The review ran both builds on about 15,000 adapters and command lines it generated
  (valid and invalid files, scale texts, 1 to 16 threads, 1 to 5 activations): the same
  status, messages and bits, except the sign of a NaN (see above).
- Nine command lines with `--lora` and `--lora-scaled` that are incomplete, not numbers,
  not finite, or one adapter too many: the status of the x86 engine, and for the last
  its message; the others end with the usage text, which is the port's own.
- On an AArch64 machine T-LORA ran against NumPy only until 2027-01-01: its matrices came from
  NumPy's random numbers, so no checksum of the x86 engine's output was recorded, and a fused
  multiply-add outside the dot product passed there. Its numbers are made without a library now and the
  checksum is asked for ([D178](decisions.md#d178)); on such a machine it has not run yet.

Milestone A4 (a), the same day and place:

- T-KFILE (`tests/kfile_check.py`, now for any number of binaries and with Q8_0 rows):
  for each of Q4_K, Q5_K, Q6_K and Q8_0 a matrix, a matrix of 8,192 rows that is handed
  out in chunks and a stack of three, of blocks whose every byte is random; whole and in
  part, with 1, 2 and 4 threads and with 1 to 40 activations (Q8_0: 1, 2 and 5, as
  single products, since it has no kernel for several). Every product of the port is
  NumPy's on the weights as gguf-py dequantizes them and the activation quantized as
  the kernels define it, within 2e-5 of the sum of the magnitudes; a batch is the single
  products bit for bit; and every product has the bits of the x86 engine, with every
  thread count. 402 products a binary. The blocks are made without a random-number
  library, and the checksum of the x86 engine's outputs is recorded for an AArch64
  machine, as for T-LINEAR.
- It fails on faults put into `a64/`: a fifth bit of Q5_K read from the wrong byte, the
  offset term of Q6_K times 16, the min term added, the sums of every activation read
  from the first block, half of a Q8_0 block left out, the scale of an activation taken
  from 8 of 256 values, the activations after the 32nd dropped, and (since the review
  below) the sign of a block scale dropped, the float kernel for several activations
  never picked, the delta of an adapter left out after a kernel for several activations. A changed order of the
  last additions of a row is within the bound against NumPy; the comparison with the
  x86 engine's bits or their checksum sees it.
- `act_q8` and `act_q8k` of both builds, cut out of their files into two small programs
  (not a saved check): 1,200 inputs of 2,048 floats, among them blocks of zeros, NaN,
  infinities, random bit patterns, ties and subnormal numbers. The quantized values,
  scales and sums are the same bytes in both. The saved checks reach these routines
  only through the activations of `test-linear`, which have none of those values.
- T-LINEAR no longer multiplies quantized rows through the port's float kernel (they
  have integer kernels now, in both builds). It keeps the types that have none, F32,
  F16, BF16 and IQ4_NL, with rows of a multiple of 256 added (those of the three float
  types go through the float kernel for several activations); for every binary, with
  the bits of the x86 engine. Its checksum was recorded anew.
- An independent review of this milestone found no fault in the assembly. It called the
  routines of both builds from small programs of its own, with blocks, activations and
  products the commands cannot make: every weight position of the K types by one-hot
  activations, about 2,900 random and extreme blocks (any finite f16 scale, all bytes
  0xff, sums at their bounds), 7,680 inputs of the two quantizers, 540 products of 1 to
  3 segments with 1 to 70 activations, 1,188 products with adapters on float and
  quantized matrices, 1,080 of the float kernel for several activations with rows up to
  8,192. The bits were the same in both builds everywhere except the Q8_0 case above
  and the sign of a NaN after an overflow. None of that is a saved check.
- What the review found in the saved checks, and what was done:
  - T-LINEAR did not see whether the float kernel for several activations ran at all.
    It now asks for the note of `test-linear` exactly where the rows have no such
    kernel, and runs 33 activations on the rows of a multiple of 256. 188 products a
    binary.
  - The scales of T-KFILE's blocks were all positive: dropping the sign of a block
    scale passed. They have either sign now (llama.cpp writes negative ones), and one
    in sixteen is zero.
  - No saved check sent the adapters' delta through the path for several activations
    (T-LORA's rows have 64 elements). T-LORA now has a matrix of rows of 256 with two
    adapters and 2, 3 and 40 activations.
  - A kernel called with 33 activations instead of 32 passed: its 33rd sum lands in a
    part of the row job's frame that only a product of several segments reads. The
    limit and the size of the kernels' frame are one constant now (`KM_PAIRS`).
- **Not in a saved check:** a Q8_0 product for a block quantized to -128, where the builds differ. The paths of
  `act_q8` and `act_q8k` for a block of zeros, a NaN and an infinity, saturation and the order of
  the maximum are in T-ACT since 2027-01-01 ([D170](decisions.md#d170)), which passes on the ARM processor ([the run of 2027-01-01](#the-checks-without-a-model-on-2027-01-01)).
  Rows of up to 8,192 elements are in T-LINEAR and T-KFILE since the same day ([D173](decisions.md#d173)); the port
  gives their recorded bits there.

Milestone A5, the same day and place (the check as it stands after the reviews below):

- T-TOKFILE (`tests/tokfile_check.py`, new, for both builds; `make check-tokfile` runs
  it for the x86 engine in `make check`). It writes a file that holds only a tokenizer:
  the bytes in the byte-to-character encoding of the model's vocabulary, in a shuffled
  order and without three of them (0, which no argument can hold, `~` and 0xFE); the
  tokens of 400 merges it learns from a fixed text, without every seventh; whole words;
  the contractions in either case; runs of digits, which are never a piece; a repeated
  token; tokens of characters the encoding does not use, and with a sequence of it cut
  short; a token longer than the symbol table; characters of two, three and four bytes
  of every class that has them (no whitespace has four bytes) with a blank, a letter or
  `#` beside them as tokens; a merge list with a line that is no merge and a merge
  listed twice. 800 token strings, 452 lines of merges.
- Keys in it share a slot of the engine's hash tables. Two that are both there: tokens
  of equal length, and a token stored before its own beginning; merges with other left
  bytes, with other right bytes, with a longer right part and with a longer left part
  (the last two laid out so that a lookup that does not compare the lengths takes the
  rank of the wrong merge and gives other tokens). And one that is not there, in the
  slot of one that is, of its length and with its first and last byte: a word, a left
  part and a right part of a merge. A lookup that compares none of the bytes, or only
  the first, the last or both, finds it; one that compares any byte in which the two
  differ does not. One word that is not there differs from a token only in its first
  byte: such keys never have the same slot. The token stands in its own slot, which is
  the one after the slot of the word, and another token holds the slot of the word, so
  the lookup of the word goes on to it. No token is moved from its slot for this.
- 81 texts: contractions before a blank and between letters, white space, code,
  numbers, CJK, emoji, combining marks, characters of two, three and four bytes that
  end the text, long pieces without a break, six pieces longer than the 65,536 symbols
  of the merge table (two cut inside a character, one whose rest after the cut is a
  token, one that is a token itself), the keys above, and five of bytes that are no
  UTF-8.
- The 76 texts that are UTF-8 are also tokenized by a tokenizer in Python that is
  written from the expression of the pre-tokenizer and the definition of byte-level BPE,
  not from the engine's code; both builds give its ids. Pieces up to 1,500 bytes are
  merged by the definition as it stands, longer ones by the same rule with a heap, and
  the test compares the two on every short piece. Two rules in it are the engine's
  own: a piece that is a token is taken whole, and a piece of more than 65,536 bytes is
  merged in parts of that length. The five texts that are no UTF-8 have no such
  reference: they are compared between the builds, and through the checksum.
- The character classes are those of `src/unitab.inc`. For the characters of the texts
  their letter, mark and number bits agree with the Unicode database of Python
  (characters of category C above ASCII are left out), and above ASCII their whitespace
  bit with `str.isspace`.
- The checksum of the x86 engine's output is recorded for an AArch64 machine, and
  `make check-tokfile` asks the x86 engine for it too, so the five texts without a
  reference are held to something there as well.
- T-GGUF's three tokenizer files (too many tokens, tokens past the byte pool, too many
  merges) now run for the port: 27 of 29, each with its message and status 1. The other
  two need `fwd`.
- An independent review of this milestone found no difference between the port and the
  x86 engine: `a64/tok.s` read against `src/tok.s` branch by branch, and about 65,700
  runs of both (random bytes, every lead byte with 0 to 4 continuation bytes, overlong
  forms, the borders of all class ranges, vocabularies of up to 524,288 tokens and
  merges, pieces around and beyond 65,536 bytes, damaged files), the same output,
  message and status everywhere. None of that is a saved check. Two things it noted
  are the same in both builds: an empty array of tokens or of merges stops with "out of
  memory"; and a sequence of the right form is one character also where UTF-8 does not
  allow it (overlong forms, surrogates, values above U+10FFFF, a first byte above F7),
  which the comment above `cls_at` now says in both sources.
- What that review found in T-TOKFILE, and what was done. Each of these faults in
  `a64/tok.s` passed the check as it was committed first, and fails it now:
  - the contractions left out, one of them dropped, or their case not folded: every
    contraction stood before a blank or the end, where the next alternative gives the
    same piece. They stand between letters now, and each is a token;
  - a run of digits taken as one piece: no token or merge spanned two digits;
  - a lookup of a token or of a merge that gives up, or compares no lengths, where the
    entries differ in length, and a merge lookup that gives up at other right bytes: the
    keys that shared a slot differed in one way only;
  - the cut of an over-long piece one symbol early, and its rest started as a new
    piece (which the first version of this page called no change): the long texts had
    no merge at the cut;
  - a continuation byte read as a first byte; the first byte of four giving more or
    fewer bits; a sequence of the encoding read past the end of a vocabulary string, or
    without a look at its second byte; a mark not ending a run of other characters.
  `make check-tokfile` gave ten of the then 42 texts no reference (one binary, no
  checksum); five have none now, and the checksum is asked for.
- A second review, of those changes, confirmed their counts and the heap version of the
  merge rule (no difference from the definition on 4,000 random rank tables), and put
  more faults into `a64/tok.s`. These passed, and fail now:
  - a character that ends with the last byte of the text taken as cut short: no text
    ended in a character that decided its piece;
  - a lookup that compares none of the left or of the right bytes of a merge, or only
    the first byte of a key: the keys that shared a slot were all in the table;
  - a number of several bytes taken as one byte; only one CR / LF taken after a run of
    other characters; a contraction made of `'le`;
  - a sequence of two bytes that the encoding does not use read as one of it, the last
    token and the last merge of the file not stored (the tokens and the merge that
    would show it stood in no text); the look for a whole token after the cut of an
    over-long piece instead of before it;
  - sequences that UTF-8 does not allow refused: an overlong form, a surrogate, a
    value above U+10FFFF (each is a token with a letter after it now), and an overlong
    form of an ASCII letter given the class of that letter.
- A third review, of those changes, confirmed their counts again and found one
  statement of this page false: the two parts of merges that are not there did not
  have the last byte of the ones that are, so a lookup that compares only the last
  byte of a part, or the first and the last, passed. They have it now (a byte added to
  both keys of a slot leaves them in one slot). Further faults of its own that passed,
  and fail now: at most two or three CR / LF, or no CR, taken after a run of other
  characters; a number of four bytes taken as shorter; `'vr` and `'ld` as
  contractions; a sequence of three bytes in a vocabulary string read as one of the
  encoding; a first byte C0 or F5, a low surrogate, and an overlong form of
  three or four bytes of an ASCII letter, each read otherwise than the x86 engine
  reads it; a lookup of a token that leaves out the first byte.
- A fourth review, of those changes, confirmed the counts of this page against the
  test and found no fault in the engine and nothing broken. It found four statements
  of this page inexact, which are corrected here without a change to the check: the
  arrangement for the first byte of a token was described as a token moved from its
  slot; the number of tokens in a row for the last byte was given as 434; the count of
  runs that do not finish was given as fixed; and one fault that changes nothing was
  counted among those that cannot be reached. It also named three narrower faults that
  pass, which "Not checked" lists now.
- Faults put into `a64/tok.s`, the port run alone with the checksum: 217, the lists of
  the author and of the second and third review together (a few are in more than
  one). 169 fail the check: 143 against the tokenizer in Python alone, 20 through the
  checksum only (all in how bytes that are no UTF-8 and vocabulary strings cut short
  are read), and 6 did not finish in the 60 s given to a run here (stopped; the check
  itself stops a text after 120 s). How many do not finish depends on the load of the
  machine: in the run of the fourth review one of the six finished and failed against
  the tokenizer in Python, 144, 20 and 5 there. 48 pass:
  - 26 change nothing that can be written, by a reading of the code: masks and limits
    that keep the same bits or the same sequences; a letter or a mark counted among the
    characters that may not stand before a word (the next test takes it); a blank at
    the end of the text tested as a character; marks of unchanged symbols left set; the
    vector parts of the merge pass and of the search for the lowest rank taking a block
    more or fewer; the rank of the last symbol read (it is merged with nothing); a
    piece of exactly 65,536 bytes cut; the rank of a merge counted without the line
    that is none (the order stays); the hash without its last byte or without the
    value between its halves (the same for storing and for looking up); a length
    compared in 32 bits; a repeated token stored without a look for the first, or over
    it; a line without a blank stored as a merge with an empty right part, and a line
    split at its last blank (the encoding leaves no blank inside a part); the
    character of the encoding for byte 0 stored without the subtraction of 256 (the
    byte that is written is 0 all the same).
  - 5 cannot be reached through `tokenize`: the three checks of the end of the text (a
    zero byte follows the argument) and the two checks of the room for ids (no argument
    is long enough to fill it).
  - 1 is caught by T-GGUF, not here: the bound of the byte pool for tokens left out.
  - 16 are faults no saved check sees. 13 are lookups that compare only some of the
    bytes of a key: the last byte of a token left out; the first two bytes, the first
    half or every other byte of a token compared; the first or the last byte of a part
    of a merge left out, its first two bytes or every other byte compared; the sum of
    the lengths of the two parts compared instead of each. Three are bounds: the limits
    of 524,288 tokens and of as many merges taken one too low, and the bound of the
    byte pool for merges left out. See "Not checked".
- **Not checked then** (since [D180](decisions.md#d180) T-TOKFILE has the limits, the single bytes of a key and the
  three narrower faults, and the port passes it on the ARM machine ([the run of 2027-01-01](#the-checks-without-a-model-on-2027-01-01)); the texts that end without a zero byte are still open; one that fills the ids of
  `tokenize` cannot be given to it where pages have 4 KB, as on the machine at hand: Linux takes no argument of more than 32 pages, 131,071 bytes there
  (with pages of 64 KB it could be, and that is not checked); and the server's own bound of 262,152 ids is passed by the longest
  prompts of T-DNCHAT and T-JSERVE): T-TOK, the
  tokenizer against llama.cpp on the vocabulary of the model
  (it needs the model and a llama.cpp tree); a vocabulary of the model's size, or of
  exactly the 524,288 tokens and merges the tables hold (the first review ran that in
  both builds; a limit taken one too low passes every saved check); merges past the
  byte pool (T-GGUF has a file for tokens past it, none for merges); a text that fills
  the 1,048,576 ids of `tokenize`; a text that ends inside a sequence or inside a
  contraction with no zero byte after it (the argument of `tokenize` always has one, so
  the three checks of the end of the text in `cls_at` and `pretok_len` change nothing
  there; the texts of the server have none); most lookups that compare only some of
  the bytes of a key. Such a lookup passes whenever it still compares one byte in which
  the key that is there and the one that is not differ, and the keys of the test
  differ in several. Two keys of one length that differ in one byte never have the
  same slot, so a lookup that leaves out one byte shows only where the search for a
  key that is not there goes on, past other keys, to the slot of a key that differs
  from it in that byte. The test arranges that for the first byte of a token, with
  keys of five bytes: a lookup that leaves out the first byte only of keys of
  six bytes or more passes. For the last byte it would take 435 tokens in a row, and
  for the parts of a merge it is not arranged. Three more faults of the fourth review
  pass, each narrower than one that fails: the first bytes F6 and F7 refused (the test
  has F5 alone), values from 0x180000 refused (from 0x140000 fails), and at most five
  CR / LF taken after a run of other characters (at most four fails).

Since the merge into `main` (2026-12-24, [D89](decisions.md#d89)), on the laptop
([machines/laptop.md](machines/laptop.md)), the binary run by `qemu-aarch64-static`
11.1.4, assembled by GNU as 2.47:

- The port was written beside an x86 engine whose kernels for K rows in the file's form
  were `src/qdotf.s`. `main` has others for the same rows, `src/kfile.inc`, assembled
  for AVX, AVX2 and AVX-VNNI, and the file of the branch is not on `main`. T-KFILE now
  runs the x86 engine with the weights in the file's form (`INFERASM_MEM=file`: the stacks
  stay in the mapped file, the K matrices are copied as they are) and each of the three, and for the
  Q8_0 rows also as it is: 1,257 products of the x86 engine and 402 of the port. A
  product of K rows has the same bits in its four runs (the three levels and the port),
  one of unplaced Q8_0 rows in its two, and the checksum recorded on the branch
  (`A64_KFILE_BITS`) is unchanged. So the port's integer kernels write what four other
  implementations of them write.
- Where the x86 engine places Q8_0 rows as a model run does, it has a kernel for several
  activations for the large matrix and sums in another order than `kern_q8`: those
  products are compared with NumPy, with single products and among the levels, not with
  the port.
- `make check-a64` as a whole, with the x86 engine of `main` beside the port: passes.
  The branch's own tree passes it on the same machine with the same tools.

2026-12-25 ([D90](decisions.md#d90)), on the laptop with the same tools. Three changes of
`src/` were carried over; the records above are of the port before them:

- `a64/gguf.s`: a tensor with a dimension of 0 stops the program with a message. Before,
  both builds read such a file.
- `a64/io.s`, `a64/util.s`: standard output is written whole, or the run ends with
  `inferasm: cannot write to standard output` and exit status 1. A short write is continued
  and an interrupted one made again. The exception `src/` makes for the command `serve`
  is not here; the port has no server.
- `a64/tok.s`: a piece of more than 65,536 bytes is merged as one, not in parts, so the
  second of the two rules named under A5 is gone from the engine and from the tokenizer
  in Python. A vocabulary without a token for one of the 256 bytes is refused. An empty
  array of tokens or of merges stops with a message of its own, no longer with "out of
  memory".
- Not carried over: the reading of the options (above), and the comparison of the
  metadata with the engine's numbers, which belongs to `model_init` (A6).

`make check-a64` as a whole passes with these changes, beside the x86 engine:

- T-GGUF: 41 of its 148 files, the 35 that are read with `list` and the 6 with
  `tokenize`. The other 107 need `fwd`.
- T-TOKFILE: 86 texts, 81 of them with the tokenizer in Python as reference, the same ids
  in both builds; three vocabularies without a byte refused by both. Its vocabulary has
  all 256 bytes now and there are five more texts, so the recorded checksum
  (`A64_TOKFILE_BITS`) is new. The four other checksums are unchanged.
- T-LIST, T-DEQUANT, T-EXP, T-MATH, T-LINEAR (376 products), T-KFILE (1,659), T-POOL and
  T-LORA pass as before.
- T-IO, new: 25 of 25 cases.

2026-12-27 ([D106](decisions.md#d106)), milestone A9, on the development server under
`qemu-aarch64-static`:

- T-DENSE: eleven models, each with five pairs of batch size and thread count (one pair for the long one). The port writes the
  bits of the x86 engine in every vector of the dump and refuses the same files and command
  lines. The checksum of the logits (`A64_DENSE_BITS`) is the one the x86 engine writes with the kernels of
  every level on the laptop too.
- Faults put into `a64/dense.s`, each in a copy of its own, and what T-DENSE says is in [D106](decisions.md#d106).
- All twelve commands of `make check-a64` pass, run side by side.

2026-12-28 ([D110](decisions.md#d110)), text with these models, on the development server under
`qemu-aarch64-static`:

- T-DNGEN, new: four models, the tokens and the text of the x86 engine, which are those of the pass
  in NumPy; 9,000 tokens in one run; the same command lines refused.
- T-GGUF: 130 of its 257 files, the ones read with `list` and `tokenize`. The port looks at every entry
  of the two keys of the tokenizer, as `src/` does.
- T-DEQUANT with Q5_0 and Q5_1 and with files that end where their tensor ends, T-DENSE with two models
  of the two types, T-TOKFILE with the kind `llama-bpe`.
- Three real files (Qwen2.5 0.5B, Llama 3.2 1B, Qwen3 0.6B): the ids of `tokenize`, and six tokens and
  their text from `gen`, as the x86 engine gives them.
- All thirteen commands of `make check-a64` pass, run side by side.

2026-12-28 ([D115](decisions.md#d115)), the new products of the second pass, on the development server under
`qemu-aarch64-static`:

- `a64/dense.s` has the operations of `src/zzdnmul.s` in their order: Q5_0 and Q5_1 as Q8_0 rows, one sum of eight
  places for float rows, keys and values as half floats. It does not copy the other matrices.
- T-DENSE with seventeen models: the bits of the x86 engine, with a new checksum (`A64_DENSE_BITS`). In one of them
  activations of Q8_0 matrices are infinite; there the kernels of `a64/qdot.s` give NaN in other places than those of
  `src/`, so each build is held to itself.
- Two differences were found in review and put right: the maximum of the softmax passed a NaN on where that of `src/`
  does not, and rows whose blocks are no multiple of eight read scales that an earlier product had left.
- All thirteen commands of `make check-a64` pass, run side by side.

2026-12-28 ([D117](decisions.md#d117)), milestones A4 (b) and A6 to A8, on the development server under
`qemu-aarch64-static`. Without a model:

- `make check-a64` as a whole, on the sources of this step with [D115](decisions.md#d115) under them, and again on 2026-12-29 with
  [D116](decisions.md#d116) under them (build `0443336e27565553`): passed. T-GGUF
  with all 257 files, T-DENSE with 290 runs of both builds, T-ARGS 393, T-EMBED 142, T-DNCHAT 1,178, T-KEEP 7,374,
  every group of T-STUB. A third time on the final sources, with
  [D120](decisions.md#d120), [D123](decisions.md#d123) and [D121](decisions.md#d121) under them (build `1f7c4cc40c57ebe0`): passed, now with 26 models and
  420 runs in T-DENSE, T-EMBED 235, T-DNCHAT 1,404, T-DNDECIDE 1,457. `make check-nomodel` of the x86 engine on the same tree
  (build `f2c2af3b9f968b59`): passed as well. T-WAKE says there that it was not run: the server's file system does not show its pages.
- T-WAKE with the same objects on btrfs, on another x86-64 machine: six states of the memory, no failure. The emulator does not pass
  `madvise(MADV_WILLNEED)` on to the kernel, so the pages asked for are read from its trace of system calls.
- T-KEEP a second time with `page_size` set to 64 KB by hand: 7,374 comparisons.
- `a64/page.s` with pages of 4, 16 and 64 KB, 150 ranges at random: the 141 system calls that are due, with the
  addresses and lengths calculated in Python, and none for the ranges without a whole page.
- What `emit.py` writes for the instructions added last, on random passages of one to five instructions that run
  as x86-64 code on the processor and translated under the emulator, 250 passages a seed: the same
  registers and memory for all seeds. Fourteen faults put into the translator one by one were all seen. The two forms that
  [D123](decisions.md#d123) needed, the same way: twelve seeds, no difference, and a wrong lane is seen.
- Faults put in on purpose, each seen by the check that is there for it: a scale of a block of `-q` used
  twice and a scale rounded to the other side (T-LOSSY), a wrong bound in the logarithm of a decision (T-STUB), a
  source of `src/` that nobody carried over (T-PORT), a program with the identity of other
  sources (T-VERSION), a check left out of `check-a64` (T-MAKE).

With Qwen4-35B-A3B (UD-Q4_K_XL, the experts left in the file with `INFERASM_MEM=file`):

- `fwd` with 1, 5 and 48 tokens and batches of 64, 5 and 16: the logits have the bits of the x86 engine.
- T-FWD1, T-FWD5, T-FWD5F and T-FWD5B: within their bounds of llama.cpp. T-TOK: 34 of 34 texts.
- T-BATCH: 1, 5, 16, 48, 100 tokens and 64 + 36 give the same logits in one batch and one by one, also
  with `-P`.
- T-CHAT: 113 of 113.
- `gen` as the x86 engine writes it, with the same ids, the same drafts and the same checksum of the state: without
  drafts (12 tokens), `-s 3` (24), `-s gain` (32), `-s auto -b 16` (32), with the draft head and its file of
  ids (32), and `-q 4` (8); `gen2` with 12 tokens for each text.
- Twelve requests to a server of each build (`-s 3 -F`), one after the other: health, the list of models, chat
  with and without a stream, sampling with a seed, `logprobs`, a tool call, an answer as JSON, a stop string, a
  decision, two errors. The answers are the same but for ids and times.
- T-TWO (3 cases) and T-DECIDE (35) passed in the night to 2026-12-29 with the build `019caf53dc88d887`, before [D115](decisions.md#d115); both run again,
  see the last point.
- T-AGAIN with the build `1f7c4cc40c57ebe0`: 8 of 8, seven and fourteen short answers each with `-s 0`, `-s 3`, `-s auto` and `-s gain`
  (5 hours 33 minutes). No draft head was given to it, so its part with one was not run.
- **Not finished:** T-SPEC (`-n 24`, build `0443336e27565553`) was ended after 18.5 hours in the seventh of its eleven runs. It
  writes its result at the end, so it gave none. T-SRV (build `1f7c4cc40c57ebe0`) was ended after 37 of its cases, all passed. T-PART
  and T-ISA with the model, and T-DECIDE and T-TWO with the final build, were not begun. The owner ended the emulated runs on
  2026-12-29. T-ISA, T-TWO, T-DECIDE and T-PART have passed since,
  [on the ARM machine](#the-large-model-from-the-disk).

With Llama 3.2 3B Instruct (`Q4_K_M`, 2.0 GB, the widest rows this engine reads: 8,192 values), a file that a small
ARM machine can hold, 2026-12-29:

- `list`, `tokenize`, the logits of 16 positions, `gen` with 48 tokens for a Turkish and for a code prompt: the bytes of the
  x86 engine, but for the lines with times.
- Fourteen requests to a server of each build, with [D120](decisions.md#d120) in them (port `0c197ae92c4e9b50`): health, the list
  of models, chat with and without a stream, sampling with a seed, `logprobs`, an answer as JSON, a stop string, a conversation
  of three messages, two decisions with four questions of all three types, tools (refused for this architecture), two errors. The
  answers are the same but for ids and times, the logits and probabilities of the decisions to every digit.
- So that the x86 engine may be the measure: this file against llama.cpp ([D117](decisions.md#d117)).

With Karar-4B (`Q4_K_M`, 2.7 GB, the architecture `qwen35`: linear attention in three of four blocks), 2026-12-29, port
`1f7c4cc40c57ebe0`:

- `list`, `tokenize`, `fwd` with the vectors of every block (53.7 MB), `gen` with 32 tokens: the bytes of the x86 engine.
- The same fourteen requests to a server of each build, decisions and a conversation of three messages among them:
  the answers are the same but for ids and times, the probabilities and logits of the decisions to every digit.

With Qwen3.5-2B (`Q4_K_M`, 1.3 GB, `qwen35`), 2026-12-29, the same port: `list`, `tokenize`, `fwd` with the vectors of every
block (30.3 MB) and `gen` with 48 tokens give the bytes of the x86 engine.

**On an ARM processor**, 2026-12-29: the machine described [above](#the-machine-it-was-begun-for), two Neoverse-N1 cores, Linux
7.0 with pages of 4 KB, its other programs running beside. The port was built there with the assembler and linker of the machine;
the file is byte for byte the one the development server builds with the cross binutils (build `1f7c4cc40c57ebe0`).

- `make check-a64` as a whole: passed, in 8 minutes 23 seconds. T-GGUF 257 of 257, T-ARGS 393 of 393, T-DENSE 26 models and 210 runs,
  T-DNGEN 139, T-EMBED 235, T-DNCHAT 1,404, T-DNDECIDE 1,457, T-KEEP 7,374, every group of T-STUB. There is no x86 engine
  beside it there: T-EXP, T-MATH, T-LINEAR, T-KFILE, T-TOKFILE and T-LOSSY find the recorded checksums of its bits.
- T-WAKE: six states of the memory, no failure, on ext4. Under the emulator this could not be asked of the kernel. T-LOCK (2026-12-31): 70 checks, no failure, the limits of the memory among them; the seven settings with written files of a control group were not run, since that system does not let a user mount them.
- T-POOL, the check of the order of accesses in `a64/thread.s`: 1,200 runs in six minutes, 200 each with 1, 2, 3, 4, 8 and 48 threads, no failure.
- Left out there, as the checks say themselves: the interrupted write of T-IO and the server without `/dev/urandom` of T-STUB (no
  `strace`), and threads on two third-level caches in T-ARGS.

<a id="models-on-an-arm-processor"></a>**Models on an ARM processor**, the same day, the same machine and build, two threads. The service with a language model that runs
there was stopped for it, so that 7.7 GB were free. The outputs were compared with those of the x86 engine (AVX, on
the development server) by their checksums:

- Qwen3.5-2B (`Q4_K_M`, 1.3 GB): `list`, `tokenize`, `fwd` with the vectors of every block (30.3 MB), `gen` with 48 tokens: the same bytes.
- Qwen3.5-9B (`Q4_K_M`, 5.6 GB): the same commands (49.1 MB of vectors, 32 tokens) and the fourteen requests to a server, decisions among
  them: the same bytes, but for ids and times.

| Tokens a second, two cores | inferasm, prompt / answer | llama.cpp, prompt / answer | Memory of inferasm |
|---|---|---|---|
| Qwen3.5-2B, `Q4_K_M`, before [D134](decisions.md#d134) | 24 / 9 to 10 | **34.6** / 9.2 | 2.4 GiB |
| Qwen3.5-9B, `Q4_K_M`, before D134 | 4 to 5 / **2.7 to 3.2** | **7.5** / 1.7 | 7.3 GiB |

inferasm: a prompt of 531 tokens and 32 tokens of answer with `gen`, twice, the time to load taken off (1.5 s, and 46 s from the disk), and
with the 9B model the server's own figures. llama.cpp: `llama-bench -p 512 -n 32 -r 2` of its build on the machine (79e2e74), under the same limits. The
two measure alike, not the same. So the port wrote as fast as llama.cpp or faster, and read a prompt at 0.6 to 0.7 of its speed.
The kernels of the K rows were made faster after that:

<a id="the-large-model-from-the-disk"></a>**The large model from the disk**, 2026-12-30, the same machine, build `c80c1c050cee6849`
(commit a0b4043), Qwen4-35B-A3B in UD-Q4_K_XL (36 GB). The service with a language model and its reports were stopped for 41 minutes,
so that 7.7 GB were free. The same commands ran on the development server with the x86 engine of the same commit:

- `list`, `tokenize`, `fwd` with the vectors of every block for 1 token (12.6 MB) and for 19 (239 MB), the logits of 48 tokens in batches of 16
  (47.7 MB), `gen` with 4 tokens, a draft and the checksum of the state: the same bytes, but for the lines with times.
- Fourteen requests to a server of each build: health, the list of models, chat with and without a stream, sampling with a seed, `logprobs`, a
  tool call, an answer as JSON, a stop string, a conversation of three messages, two decisions with four questions of all three types, two
  errors. The answers are the same bytes, but for ids and times; the drafts too were made on the way, 66 of 90 accepted.
- T-ISA with the model: passed. This processor has one level of kernels and the machine's own choice leaves the experts in the file, so its
  part with the model compares two runs of one setting here; the comparison with the x86 engine above says more.

| From the disk, two cores | Time | Read from the disk | Memory |
|---|---|---|---|
| Load the model and one token | 69 s | 6.8 GB | 6.5 GiB |
| Load, a prompt of 19 tokens and 4 tokens of answer | 109 s | 10.7 GB | 6.9 GiB |
| Load and 48 tokens in batches of 16 | 139 s | 13.6 GB | 6.8 GiB |
| The server: prompts of 27 to 185 tokens | 0.4 to 0.8 tokens/s | | 7.1 GiB |
| The server: answers | 0.3 to 0.5 tokens/s | | 7.1 GiB |

The memory counts the pages of the mapped file that were in it. One run each. It shows that the port is right with this model, not
that the model is of use on such a machine.

<a id="the-night-to-2026-12-31"></a>In the night to 2026-12-31 the service was stopped again, for 7 hours 52 minutes, for three of the checks that emulation had
left open. Build `91625ee25845181f` (commit ecdf3b1), two threads, `CHECK_SLOW=12`:

| Check | Result | Time |
|---|---|---|
| T-TWO | passed, 3 of 3 cases | 1 h 57 min |
| T-DECIDE | passed, 35 of 35 | 1 h 16 min |
| T-PART, the first of its three servers (`pt_check`, `-s 3`) | 96 requests, 24 commits of a part of a batch, no state that differs; 867 of 996 drafts accepted, as with the x86 engine | 4 h |
| T-PART, the engine itself with `-s 3` (2026-12-31, by day) | the same 96 requests, and request by request the drafts of the first server: 867 of 996 accepted | 3 h 50 min |
| T-PART, the engine itself with `-s 0` (the same day) | the 96 answers are those of the other two servers: **T-PART passed**, no case failed | 7 h 2 min |

In T-DECIDE a decision with one question took 191 and 201 s, and 77 and 80 s with another text behind the same fixed part.

T-PART ran in a form of its own, which is not in the repository: `tests/part_check.py` with the result of each server written to a file, so that another
night can go on behind the last one that ended. What it asks and compares is unchanged; on the development server that form
passed as a whole with the x86 engine of the same commit. In the night the second server was ended after 11 of its requests, since it
could not end in time; it and the third ran on 2026-12-31 behind the kept result of the first, with the same build and the service
stopped for 10 hours 52 minutes. The third took nearly twice as long as the second. Without drafts every token of an answer is a pass of
its own, and nothing of a prompt under 256 tokens is taken from the one before it: the checkpoint at 128 tokens that the requests
with `-s 3` went back to is the one `pf_feed` takes before a last batch with drafts in it.

<a id="t-spec-on-the-arm-machine"></a>**T-SPEC, passed.** From 2026-12-31 to 2027-01-01 the service was stopped twice for T-SPEC
(`-n 24`, `-F`), with the same build: for 11 hours 49 minutes, until the limit of time that had been set ended it after 72 of its 77 runs, and
for 7 hours 5 minutes for the last five:

| Part of T-SPEC | Result | Time |
|---|---|---|
| the six shorter prompts, 66 runs | 60 of 60 comparisons passed: with every option the tokens and the state are those of `-s 0`, and drafts were accepted | 3 h 24 min |
| the prompt of more than 2,051 tokens, 11 runs | 10 of 10 comparisons passed, in the same way | 7 h 46 min for the first six, 71 to 82 minutes a run; 7 h 5 min for the last five, 80 to 91 |
| the last condition: on some prompt `-s gain` drafts differently from each of `-s 1`, `2`, `3`, `4` and `auto` | 5 of 5 | |

That is 75 cases, none failed. This too is a form of the check that keeps the result of every run, which is how the five could go on behind the 72.

<a id="t-srv-with-other-models"></a>**T-SRV with the models that fit**, 2027-01-01, the build of 6d34eaa (`249c7601e3111e2f`). T-SRV asks for the server of Qwen4-35B-A3B,
which this machine cannot hold in memory. Its mode `--other` ([testing.md](testing.md#what-the-suite-needs)) leaves out what the server of the other models does not
have and asks the rest: HTTP, JSON, streams, tools, reasoning, schemas, the kept conversation, requests that wait, hostile requests, `-L`, `-G`, SIGTERM.

| Model (`Q4_K_M`), options | Passed | Failed | Time |
|---|---|---|---|
| Qwen3.5-2B, beside the service, `INFERASM_MEM=file -c 1`, `CHECK_SLOW=6` | 116 | 3 | 59 min |
| Qwen3.5-9B, the service stopped, `INFERASM_MEM=copy -c 1`, `CHECK_SLOW=12` | 117 | 2 | 2 h 15 min |

The five that failed ask for an answer these models do not give:

- 2B: for a number out of 60 records it began to quote the records and met the limit of 16 tokens, twice, and answered 5 in place of 16 once. One of the two is the
  case of the follow-up in the cache: 1,095 of its 1,134 tokens did come from there.
- 9B: without reasoning it makes 17 times 23 to be 399; asked to read two files at once it makes one call, also where two are allowed, so the case of
  `parallel_tool_calls` has nothing to tell apart.

The six requests of these cases were sent to the x86 build of the same sources too, and its answers are the same, byte for byte: with the 2B against this build of the port,
with the 9B against the one in the service there (`c80c1c050cee6849`). So the cause is the models and not the port.

Not asked, since that server has none of it (`NOT HERE` in the output): the pinned checkpoint, going back four turns, an end changed twice, four requests
written at the same time, and the conversations in a file across a restart. They are asked with shorter texts below.

<a id="t-srv-short-texts"></a>**What only the server of the large model has, with short texts**, 2027-01-01. `tests/serve_large_check.py` asks these five with the
shortest texts that still show them, so that the machine can read Qwen4-35B-A3B from its disk meanwhile (the service with a language model stopped). The build is that
of 0548d42 (`8436991c0d352d54`), `-c 3`.

| Part | x86-64 (84d834376f4e938c, dl360p) | ARM |
|---|---|---|
| `keep`: a conversation comes back from the file of `-k` after SIGKILL and after SIGTERM | passed | **passed**, 17 minutes; 384 of 410 tokens from the file |
| `cache`: a request goes back four turns; the end of a request changes twice | passed | **passed**, 3 h 39 min; 2,674 of 2,700 tokens from the cache; 5,120 and 5,255 of 5,982 |
| `four`: four requests written at the same time, with the texts they give alone | passed | **passed**, 52 minutes; all four written at once from the 534th second to the 1,692nd |
| `pin`: a third conversation goes back to where the second parted from the first | passed | **passed**, 1 h 47 min; 1,209 of 1,244 tokens from the cache |

In `keep`, `cache` and `pin` every answer and every token count on ARM is that of x86-64, and the four texts of `four` are the same byte for byte. On x86-64 the model had room in memory, and the four parts took 5 minutes together.

`pin` was first a case of `cache` and failed there, on ARM and, asked the same way, on x86-64: 256 tokens from the cache where more than 512 were expected.
The cause was the test. The server pins the place where two conversations part only when they share at least 1,024 tokens (`PIN_MIN` in `chat.s`), and the shortened texts
shared 723. The part now has a longer shared text and checks first that it is long enough. The two cases that stay in
`cache` passed on ARM before that change; on x86-64 they give the same counts before and after it.

So **all five pass on ARM**, 6 h 35 min together, and nothing of T-SRV is left that was not asked there in some form. What was not done there is T-SRV as it
stands, with this model and its long texts: some 70,000 tokens to read and more than
7,000 to write. At the speeds of these parts (a prompt at 0.6 tokens a second, answers at 0.1 to 0.5) that is an estimated two days with the service stopped. Its bounds
on waits can be lengthened with `CHECK_SLOW`; whether every case then passes is not known.

<a id="the-kernels-of-the-k-rows"></a>**The kernels of the K rows** ([D134](decisions.md#d134)), 2026-12-30, the same machine, now beside the
service with a language model, the weights left in the file (`INFERASM_MEM=file`), five rounds of one after the other; the three that no
report of the service fell into:

| Qwen3.5-2B, `Q4_K_M`, tokens a second | Prompt | Answer |
|---|---|---|
| before | 22.0 to 22.9 | 8.0 to 10.0 |
| now | **29.1 to 30.8** | **10.1 to 10.7** |
| llama.cpp (`llama-bench -p 512 -n 32 -r 2`) | 31.3 to 33.5 | 7.8 to 9.3 |

The prompt: 531 tokens less one of 12, so loading is not in it. The 9B model, which does not fit beside the service, in T-SRV of 2027-01-01 with the service stopped:
a prompt at 6.1 tokens a second (12,342 tokens in 48 requests), an answer at 2.9.

Where the time went, by the processor's counters: over 90% in `a64/qdotf.s`. A block of 256 weights times one activation, in cycles,
with the data in the first cache: Q4_K 26.5 now, Q6_K 36.0. In a run, with the memory, Q4_K took 41 before and
about 30 now, Q6_K 63 and about 45; the kernels together take 27% less. What the processor does with single instructions (vectors of 128 bits, cycles for one of many): `sdot`, `add`, `uzp1`,
`fmul` 0.5; `smlal`, `smull` 1; `mla` and `mul` of 32-bit lanes, `scvtf` 2; `movi` with zero 0.3.

Tried and left out, each with the same bits:

- Running sums with the differences of the scales, which saves clearing a register for each sub-block: fewer instructions, more cycles; the clearing costs nearly
  nothing and the chain of `sdot` does.
- The scales multiplied by `sdot` too, on the two bytes of a 16-bit sum: 28.7 cycles instead of 26.3 for Q4_K, 39.2 instead of 35.8 for Q6_K.
- The end of one activation laid over the beginning of the next: 24.6 instead of 25.8, for a loop that nobody can read.

What llama.cpp does beyond this, rows interleaved so that one instruction serves several of them, adds the products in other groups, and the float
sums would no longer have the bits of the x86 engine. Both threads were busy through the whole prompt: with two cores there is nothing
to gain from the size of the chunks or the wait before a thread sleeps.

Later that day, with [D118](decisions.md#d118), [D119](decisions.md#d119), [D124](decisions.md#d124) and [D126](decisions.md#d126) in the port and the chat
template of the 2B file in the table: `make check-a64` passed there again (T-DENSE 45 models, T-DNCHAT 2,929, T-DNDECIDE 2,371). The 2B
model answered the fourteen requests as a server beside the other programs, the weights left in the file (`INFERASM_MEM=file`, `-c 1`): the bytes of
the x86 engine, 1.3 GiB of memory in all, 10 to 12 tokens a second, a prompt at 22 to 24.

2026-12-30, with the tokenizer SPM ([D140](decisions.md#d140)), the port built there: T-SPM 2,835 comparisons, T-TOKFILE with the recorded ids, T-DNGEN 260,
T-DNCHAT 7,994, T-DNTOOL 21,341 and T-DNDECIDE 4,553, all passed, beside the service and under a limit of 1.2 GB of memory. The other checks were not run
again with it.

Later that day, with the plain chat templates ([D143](decisions.md#d143)), the port built there again: T-DNCHAT 9,753, T-DNDECIDE 6,052 and
T-DNTOOL 21,341, all passed, under the same limits. T-STUB failed there by its limits of time, in the version before too: a unit held to one processor
is too slow for them.

<a id="the-checks-without-a-model-on-2027-01-01"></a>**2027-01-01, the checks without a model with [D160](decisions.md#d160) to [D190](decisions.md#d190).** No check of the port had run since D160, and it did not
build from D161 to [D179](decisions.md#d179). Now all 64 files assemble there without an error. The checks ran beside the service, with one processor at the
lowest priority and 1.2 GB of memory at most, and the service was not restarted. Passed:

| What | Checks |
|---|---|
| the bits of the x86 engine as recorded | T-EXP, T-MATH, T-LINEAR, T-LORA, T-KFILE, T-LOSSY, T-TOKFILE, T-DENSE (51 models, 427 runs) |
| against NumPy, Python or a definition | T-DEQUANT, T-ACT, T-HC, T-FEW, T-QSA, T-SAMPLE, T-SPM (2,838 comparisons), T-LONG, T-JSON, T-SCHEMA (235,652), T-PROMPT, T-DNGEN (365), T-DAY |
| files, threads, memory | T-GGUF (275 files), T-LIST, T-IO (21 cases, without the interrupted write), T-POOL, T-WHOLE, T-KEEP (12,334), T-WAKE |
| servers | T-EMBED (273), T-LOGP (35,303), T-JSERVE (23,285), T-DNTOOL (43,253), T-DNCHAT (11,847), T-DNDECIDE (6,597) |

- *T-INIT* did not run at first: it waited for a process with the name of `build/a64/run`, which is a script there. Since that is corrected it passes, without
  the cases in a PID namespace, which the machine does not let a user open.
- *T-STUB* as a whole failed in each of four runs, by one fault in three of them and five in the other, mostly in other places each time and all counts or limits of time.
  Its groups run side by side, which is too much for a unit held to one processor, as on 2026-12-30. Alone, the two that failed first
  (`queue_signs`, `gives_way_again`) passed six times of six, and the group of [D190](decisions.md#d190), `silent`, two of two. Run one at a time
  afterwards, every group passed, none failed.
- *With [D191](decisions.md#d191)*, built there the same day: its group `sends_on`, T-EMBED (277), T-VERSION, T-JINJA, T-Q8CONVERT and the part of
  T-ISA that needs no model pass.
- *T-ARGS* failed only because the check read the symbols of `build/a64/run` with `nm`, and on the port that file is a shell wrapper, not the binary it
  runs; read from the binary the wrapper names (as T-INIT is since [D189](decisions.md#d189)), it passes on both builds.
- *Not run there:* T-LOCK ends by saying that there is no memory to spare for it under this limit; nothing was run with the model of 36 GB.

**Not checked:** a missing `ldar` or `stlr` shows rarely, and two cores give it few occasions: that T-POOL and these runs pass makes such a
fault unlikely, it does not exclude it. Pages of 16 or 64 KB were not met. T-SRV with Qwen4-35B-A3B
and its own long texts has not run to its end on the port. Its cases have passed there in two parts, [with smaller models](#t-srv-with-other-models), but for the
wrong answers of those models, and [with short texts](#t-srv-short-texts); what the whole needs is in the plan ([plan.md](plan.md#needs-an-arm-machine)).
