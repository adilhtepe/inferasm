# Project workflow guide

Scope: this repository, the inferasm program. Until 2026-12-28 both were named q4asm
([D107](decisions.md#d107)); records of before keep that name.
Purpose: find the current project authorities. This map grants no execution permissions.

## What inferasm is

An inference engine for one model, Qwen4-35B-A3B (GGUF, architecture `qwen4exp`; `fwd` also runs three simpler architectures), written
from scratch in x86-64 assembly: GNU as, Intel syntax, Linux, static, no libc. It is a
standalone command-line program. It was written for and measured on one server; since
[D87](decisions.md#d87) the same build finds the processor, the cores and the memory of
the machine it starts on and chooses its kernels, threads and the form of its weights
(`src/zenv.s`), and a second target builds it for macOS. It shares nothing with a llama.cpp installation on the same
machine, and work here must not stop, restart or reconfigure other services of that machine.
The rules and the layout of the development server are in
[machines/dl360p.md](machines/dl360p.md).

Goal, in order (decided 2026-12-07): first produce the same tokens as llama.cpp;
after that, reach the speed of llama.cpp on the same model and machine.

Status and next steps: [plan.md](plan.md).

## Sources

| Concern | Read when / scope | Authoritative source |
|---|---|---|
| Instructions | Every task | [CLAUDE.md](../CLAUDE.md) |
| Model mathematics (requirements for the forward pass) | Any work on layers, state, sampling | [SPEC.md](../SPEC.md); its section 14 lists what is uncertain |
| Milestones and open items | Planning; choosing the next task | [plan.md](plan.md) |
| Engineering rules R1-R6 | Any change under `src/` | [standards.md](standards.md) |
| Decisions | Before changing toolchain, kernel design, goals, version control | [decisions.md](decisions.md) |
| Code map | Finding a routine | [Code map](#code-map) below |
| Build | Building; cwd: the directory that holds the Makefile | [Makefile](../Makefile) |
| Commands, options, server routes | Running the program | [usage.md](usage.md) |
| Checks and test identities | Verifying a change | [Verification](#verification) below |
| Environment | Running anything | [Environment](#environment) below |
| Performance findings of the first version | History of the speed work (milestone M7) | [reviews/perf-review-2026-12-07.md](reviews/perf-review-2026-12-07.md) |
| Overviews for readers (no requirements, no numbers of their own) | Introducing the project; keep them in step when the sources above change | [README.md](../README.md) and its Turkish translation [README.tr.md](../README.tr.md), changed in the same commit (the one page of the repository that is not in English), and the web page made from both, [index.html](index.html) and [tr/index.html](tr/index.html): `python3 tools/webpage.py` writes it again after a README has changed and stops when the READMEs no longer say what it repeats, [architecture.md](architecture.md), [model.md](model.md), [hardware.md](hardware.md), [performance.md](performance.md), [testing.md](testing.md); figures: `tools/figures.py` writes `docs/img/` |
| The development server | Running or measuring there | [machines/dl360p.md](machines/dl360p.md) (hardware, system, paths, services, rules), [`deploy/dl360p/`](../deploy/dl360p/) |
| The macOS build | Any work on `src/macos.s`, `tools/elf2macho.py`, `tests/darwin_emu.s`, or code under `MACOS` | [machines/mbp2019.md](machines/mbp2019.md) |
| The laptop, and the GPU program | Running or measuring there; any work on `gpu/` | [machines/laptop.md](machines/laptop.md) |
| What the program finds on a machine and chooses | Any work on `src/zenv.s`, `src/kfile.inc`, or on a place in another file that calls into them | [hardware.md](hardware.md#running-it-on-another-machine), [D87](decisions.md#d87) |
| The AArch64 port | Any work under `a64/`; choosing its next milestone | [arm64.md](arm64.md) (the machine it was begun for, conventions, milestones A1 to A9, what is checked) |

## Code map

| File | Owns |
|---|---|
| `src/defs.inc` | Syntax mode, system call numbers, table layouts (`T_*`, `K_*`), ggml type ids (`GT_*`), limits (`MAX_CTX`), the section timer macros, the kernel view (`SEG_*`), the table of a request's tools (`TG_*`) and the state of the reader of tool calls (`TS_*`); with `MACOS`, the macro that makes every `syscall` a call of `os_call`; `MSG_IN`, `MSG_OUT` and `NAMED`, which put a text that names the program into the section `zmsg` and leave its old place as it was ([Environment](#environment)) |
| `src/main.s` | `_start`, the options ([usage.md](usage.md) lists them; `_start` reads them in any order, those of one letter from a table, `opt_tab`), command dispatch and the commands but `env`: `serve`, `gen`, `gen2`, `gen2s`, `fwd`, `fwd-route`, `tokenize`, `render`, `toolcall`, `list`, `dequant`, the test commands (`test-linear`, `test-linear-at`, `test-lookup`, `test-exp`, `test-math`) and the single-tensor benchmark `bench-mv`; loading the model files and the draft block of `-M` (`load_files`, `mtp_merge`), and from there the adapters (`lora_load` of `src/lora.s`) |
| `src/gguf.s` | Maps a GGUF file; fills the tensor table and the metadata table; stops on a file that is damaged (lengths, offsets and sizes past the end, types, a dimension of 0) |
| `src/dequant.s` | Dequantization to f32 for F32, F16, BF16, Q8_0, Q4_K, Q5_K, Q6_K, IQ4_NL |
| `src/fiber.s` | Two fibers for two requests at a time: the twin of the per-request statics (sections `fbss`, `fdata` of `chat.s`, `gen.s`, `http.s`), `fb_switch`, and `fwd_run`, which merges the passes of both |
| `src/thread.s` | Worker threads (raw `clone`, pinned), `pool_run` (every thread once), `pool_rows` (row jobs per NUMA node with stealing), `pool_pair` (short calls shared with two helper threads, [D24](decisions.md#d24)), what an idle thread prefetches ([D22](decisions.md#d22)) |
| `src/lora.s` | GGUF adapter validation, mapped float weights, low-rank activation projection, per-pair row deltas, embedding lookup and convolution materialization |
| `src/blas.s` | Products: `mv_begin` / `mv_act` / `mv_seg` / `mv_pair` / `mv_run`, `linear`, `dot_f32`, per-type timing |
| `src/qdot.s` | Activation quantization, the row job `mv_rows`, integer kernels (Q8_0 rearranged, Q4_K, Q5_K, Q6_K) and the f32 fallback kernel |
| `src/math.s`, `src/math2.s` | `expf`, `vexp8`, `sigmoidf`, `siluf`, `softplusf`, `sincos` |
| `src/vec.s` | RMS norm, element-wise silu / sigmoid / scale / swiglu, whole-tensor dequantization, half-precision rounding |
| `src/model.s` | Tensor lookup per block, weight placement (`model_localize`), workspaces and state sets, the batched forward pass (`fwd_batch`, `fwd_commit`), the indexer and sparse attention, the draft block and the draft head (`mtp_fill`, `mtp_draft`, `mtp_head_init`), dump records, the forced-expert test hook |
| `src/tok.s`, `src/unitab.inc` | Tokenizer: tables from the model file, pre-tokenizer, BPE; Unicode classes (generated data). Parts of it are in `src/ztok.s` |
| `src/gen.s` | Committed token sequence, `gen_feed`, checkpoints, kept sequences and their file (`park_switch`, `keep_write`, [D25](decisions.md#d25)), a step of generation with its drafts (`gen_next`: those of the draft block, the tokens the caller expects (`ext_ids`, the frame of a tool call), copies from the sequence and from the corpus of what was generated before; the rule of `-s gain` in the `gn_` routines, `gn_hook` among them; a short answer the server gave before, through three calls into `src/zzwhole.s`), the sampler, the readers that hold an answer to a JSON object (`jc_step`) or to the grammar of tool calls (`tg_feed`) |
| `src/json.s` | JSON reading and writing |
| `src/chat.s` | Chat template, request parameters, prefix reuse, generation loop, tool calls, streaming |
| `src/http.s` | Socket, request reading, routes |
| `src/util.s`, `src/io.s` | Strings, numbers, lookup, memory, file mapping; buffered output, `die`, `exit_ok`. Every write to standard output ends in `out_write` of `src/zzio.s` |
| `src/zenv.s` | The entry point `env_start`: the processor's instructions, the cpus with their cores and memory nodes, the memory; from them the kernels, the default of `-t`, the cpu of every thread (`env_pin`), whether the expert stacks are copied and which form the weights get (`env_policy`), read-ahead of the chosen experts (`exp_ahead`, when: `src/zzwake.s`); `inferasm env`. Linked last, as every `z*.s` file: no code before it moves |
| `src/zhparam.s` | `hp_check`, where `model_init` begins: the numbers the engine has as constants (widths, counts of heads, experts and blocks, which blocks have full attention, the constants of rope and of the PLE; 38 keys) against the metadata of the loaded file. The program stops at the first that differs. `hp_tok`, called by `tok_init`, does the same for the two keys that name the kind of the tokenizer. A key the file does not have is not checked. Its code lies in a section of its own, `zcode`, behind `.text` |
| `src/znum.s` | `cmd_nums`: the numbers of every command, by the rule of the options, before a file is opened. A command with a new number needs an entry in `num_tab` |
| `src/zpark.s` | The kept conversations: which one gives way (`park_keep`, `park_leave`), the bound on their memory (`park_room`, `park_limit`) and the room for what the running requests need (`park_begin`, `park_back`, `park_need`), how many there are (`-c`, `n_park`) and their tables, the oldest of a file with too many passed over (`park_head`), one of a file with impossible ids or checkpoints left out (`park_seq`), no writing at the end when no request ran (`keep_stop`), `-q` in the id of the file (`lossy_id`), the large copy of `state_save` and `state_restore` on all threads (`set_copy`). Only the places below `n_park` and the spare one have memory: keep a conversation with `park_keep`, not with `park_save` of `gen.s`, which is there for the places of the code behind it |
| `src/zreq.s` | What the server does for a request beside its answer: the id and the random numbers of a request (`rq_chance`, `rb_id`), the lines and the end for a tool list or a tool call that does not fit (`tg_nofit`, `tc_full`, `rq_end`), the files of `-L` (`zr_save`). `chat.s` and `zserve.s` reach it through instructions of the same length |
| `src/zserve.s` | Requests that wait: the table of what is known of a request from its first start (`rq_*`), the head and the empty chunks of a stream while its prompt is read (`ka_check`, `ka_head`) and while it lies in the queue (`sv_door`; what `render_prompt` adds to a prompt, and every new refusal of `chat_complete`, must be known to `sv_fits` and `sv_known`), no second head (`sv_reply`), status 431, the pause after an error of `accept`, the drop of a queued request whose client left (`sv_chat`), the wait for the other fiber's reading and the copy of its sequence (`sv_switch`), how often a long prompt gives way (`y_left`, `y_slice`). `chat.s` and `http.s` reach it through instructions of the same length. `RQ_N` in `defs.inc` must equal `PQ_N + 3` of `http.s`, which the assembler checks |
| `src/ztok.s` | What `src/tok.s` gained after its code had its place: the messages for an empty array of tokens or merges, the check that each of the 256 bytes is a token (`tok_ready`), the tables for a piece of more than 65,536 bytes (`tok_long`, `tok_short`). Since [D109](decisions.md#d109) and [D110](decisions.md#d110) also the tokenizers of other models, `qwen2` and `llama-bpe`: `tk_kind`, which `hp_tok` sets, `tk_cls` (called by `pretok_len` in the place of `cls_at`: a mark is no letter), `tk_whole` (called by `bpe_piece` in the place of its first `tok_find`: with `qwen2` a piece that is a token is merged like any other) and `tk_len` (called by `tok_encode` in the place of `pretok_len`: with `llama-bpe` up to three digits are one piece) |
| `src/zzblk.s` | The dequantizers of Q5_0 and Q5_1, which `dequant` reaches with its last jump (`dq_more`). The port has them in `a64/dequant.s` |
| `src/zver.s` | Which build the program is: `version`, the last line of `env`, the line of the server behind the one about the port. It includes `build/build-id.inc`, which the Makefile writes (`BUILD_ID`) when a source, their order or `LDFLAGS` has changed. `deploy/install` finds the text `inferasm build` in the bytes of a program (`q4asm build` in one of before D107) |
| `src/dense.inc`, `src/zzdense.s` | The forward pass of `llama`, `qwen2` and `qwen3` models ([Other models](architecture.md#other-models)). `dense.inc` is data: the architectures, their metadata keys, their tensors, the limits, the beginnings that other keys may have, and the messages, read by `a64/dense.s` too, so its comments behind a directive are `/* */`. `zzdense.s` is the code: `dn_check` (called by `hp_check`; it runs the command itself and does not return when it knows the architecture), `dn_params` and `dn_find` (what the file must have), `dn_batch` (the pass), `dn_record` (the dump). A change to one of the two passes is made in both, and `A64_DENSE_BITS` changes with the bits Since [D109](decisions.md#d109) `zzdense.s` also has the embeddings: `dn_embed` (the command `embed`), `em_run` (the vector of a text: the output norm at the end token, scaled to 1, no logits), `em_serve` with `em_handle` and `em_answer` (a server of its own for an embedding model: `/health`, `/v1/models`, `/v1/embeddings`, one request at a time), and since [D110](decisions.md#d110) text: `dn_gen` (the command `gen`), `dn_first` (the token before a text), `dn_ends` (the tokens that end one), `dn_last` and `dn_best` (the logits of the last token, the largest of them) |
| `src/zzhook.s` | `hc_order` (called by `hc_mix`: the order of the activation that the kernel reads) and `pq_wait` (called by `feed_check`: is there a request that needs the long prompt to give way), and `gen_own` (called by `gen_init2`: the table of the copy drafts, which must not lie in `fbss`, since `fb_swap` exchanges all of that at every turn), in a file behind the kernels so that nothing measured moves |
| `src/zzio.s` | `out_write`, the write to standard output: a short write is continued, an interrupted one made again, any other failure ends the program with a message; the command `serve` goes on without the bytes (`out_serves`). `die_flush`, the flush of `die`. `zzname.s`, `zzsys.s`, `zzwake.s` and `zzwhole.s` are linked behind it. The variables of a new `z*.s` file are taken out of the padding at its end (`.skip` in `zvars`), so that `.data` keeps its place in a page |
| `src/zzname.s` | The program's two names ([D107](decisions.md#d107)): `env_var` (called by `env_start` in the place of `env_after`: a variable of the environment as `INFERASM_...` or as `Q4ASM_...`, the name of now first), `nm_gainkey` (called by `mtp_merge`: the key of the table of `-s gain` as `inferasm.gain.cal` or `q4asm.gain.cal`), `nm_hphead` (called by `hp_check`: the head of its messages). Linked last but for `zzsys.s` and `zzwhole.s`, and all of it in the section `zcode` |
| `src/zzsys.s` | Decisions from the probabilities of the options ([D108](decisions.md#d108)): `POST /v1/systemone` and the command `decide`. `sy_complete` reads the questions of a request and runs each through `chat_complete`, which four of its calls leave for this file when the request is a decision (`RQB_SYS`): `sy_msgs` (no `messages` needed), `sy_render` (the prompt), `sy_pin` (a checkpoint where the text begins), `sy_stop` (out of `chat_complete` behind the prompt). `sy_answer` forms the answer from the logits of the answer symbols, `sy_keep` keeps the fixed part of the prompt among the kept sequences. `sy_route`, `sy_valid` and `sy_enter` are the route (called by `handle`, `sv_known2`, `sv_chat`), `sy_cmd` and `sy_usage` the command (`src/main.s`). Its code is in the section `zcode`, behind that of every other file but `zzwhole.s`; while a decision runs, `rbp` points to what the driver knows of it It also sends the command `embed` on its way (`sy_cmd`) and answers `POST /v1/embeddings` of the language-model server with status 501 (`sy_lost`, `sy_lost2`, called in the path of an unknown route). |
| `src/zzwake.s` | A model that has left the memory while the server was idle ([D111](decisions.md#d111)): `wake_ffn` (called by `env_ffn`) looks with `mincore` whether the experts of a pass and the private copy are in memory, and if not has them asked for and starts up to two threads beside the pool that ask for the rest (`wake_start`, `wake_main`); `wk_ask`, the `madvise` calls in pieces of 128 KiB, also for `exp_ahead`. Not in the macOS build but for `wk_ask` |
| `src/zzwhole.s` | A short answer as the drafts of one round ([D112](decisions.md#d112)): the answers of 2 to 16 tokens the server gave, 32 of them, each with a count and with counts of what followed what (`am_tab`, `am_succ`, `am_succ2`). `am_begin` (called by `gen_begin` in the place of its store to `pend_x`: the answer the fiber wrote before is kept), `am_add` (called by `gen_next` in the place of `corp_add`: the tokens of the answer are noted) and `am_look` (called by `gen_next` in the place of its load of `ext_n`: when the answer so far and the round's token begin a kept answer, the rest of it is in `ext_ids`). What a fiber is writing is kept by `fb_cur`; the kept answers are the server's. Linked last of all, its code in the section `zcode` |
| `src/kfile.inc`, `src/zk_avx.s`, `src/zk_avx2.s`, `src/zk_vnni.s`, `src/zk_zen4.s` | Kernels for the weights in the layout of the file: Q8_0 rows and K blocks with AVX2 and with AVX-VNNI, K blocks with AVX. One source, assembled three times; `zk_zen4.s` (AVX-512 with VNNI) takes only macros from it and has Q8_0 and K kernels of its own, which since [D111](decisions.md#d111) take four activations together; each object exports the table of its kernels |
| `src/macos.s` | Only with `MACOS`: `os_call`, the macOS system call for each Linux call of the engine; thread start and signal trampoline; the memory of the machine (`os_sysinfo`: `hw.memsize`). Its code is padded to a whole page ([Environment](#environment)) |
| `tools/elf2macho.py` | The linked ELF file as a static Mach-O executable |
| `tools/q8_convert.py` | Converts the BF16 matrices of a model file to Q8_0 (`plan`, `write`, `verify`): an overlay that is given to the engine before the model, or a whole file. The lists of names it converts are `MEASURED` and `OTHERS` in it |
| `deploy/install` | The installer of the service. It repeats from the engine the size of a state set, the header and identity of the file of `-k`, and the rule for copying weights, and from `tools/q8_convert.py` which BF16 matrices it converts. Change them together (T-INSTALL compares the first two with `src/`; the other two only with hand-worked cases) |
| `deploy/mbp2019/` | The kit for the MacBook ([its page](../deploy/mbp2019/README.md)). `install.sh` is for bash 3.2 and the BSD tools of macOS 10.14. After a change run `try.sh` on the development server, with a bash 3.2; it is no part of `make check`. `install.sh` holds two checksums of what inferasm prints (`test-exp`, `list`): change them with the program |
| `tools/`, the others | `logo.py` writes the logo, `docs/img/logo/`; `webpage.py` writes the web page GitHub Pages serves, `docs/index.html` and `docs/tr/index.html`, with the numbers of the two READMEs (`docs/site.css` and `docs/site.js` are written by hand); `draft_ids.py` writes a token list for `-F` from texts (`data/draft-ids.txt` is such a list); `ids_text.py` shows the token ids the server saves with `-L` as text, `replay.py` sends the saved requests again for timings; `keep_sim.py` plays them through the rules for kept conversations and prints how many tokens each reads; `membw.c`, a program in C, measures what the memory of a machine delivers to threads that only read ([D12](decisions.md#d12)); `figures.py` draws `docs/img/`; `snap.sh` packs the sources ([Work and collaboration](#work-and-collaboration)) |
| `tests/darwin_emu.s` | A stand-in for the macOS kernel on Linux (the build `inferasm-macemu`). It answers the question for the memory with 8 GiB, those of the MacBook |
| `gpu/q4g.c`, `gpu/q4g.cl` | A program of its own, not part of inferasm: the forward pass on an integrated GPU through OpenCL (`make q4g`). `gpu/first/` is the record of an earlier design that was slower; it is not built |
| `a64/` | The AArch64 port, as far as it goes ([arm64.md](arm64.md)): the files have the names of those of `src/` they follow; `a64/defs.inc` names the registers. Three files are the port's own: `thread.s` (a plainer pool with the entry points of `src/thread.s`), `qdotf.s` (the kernels for K rows in the form of the file, which `src/` has in `kfile.inc`) and `pooltest.s` (`test-pool`, T-POOL). `make inferasm-a64`, `make check-a64` |
| `tests/` | The scripts of the checks under [Verification](#verification): `<name>_check.py` is T-`<NAME>`, but `serve_check.py` (T-SRV; `serve_run.py` starts the server for it), `fwd_check.py` (T-FWD*; `fwd_route.py` writes llama.cpp's choice of experts for `fwd-route`), `nll_check.py` (T-PPL), and `dequant_check.py` and `list_ref.py`, which are T-DEQUANT and T-LIST on the model's files (`dequant_file_check.py` and `list_check.py` on written files). `place.txt` is the list that `place_check.py` (T-PLACE) compares with. The llama.cpp reference tool `ref.cpp`. `tests/data/req_tools.json`, a request with tools that T-SRV sends. `gen_unitab.py` holds only the sentence that it regenerates `src/unitab.inc`: the code that wrote that file is not in the repository. Three scripts time requests through a running server ([performance.md](performance.md#measuring)): `bench_requests.py`, `bench_long.py` and `bench_live.py`, whose `selftest` is T-LIVE |

Data flow: `gguf_load` -> `tok_init`, `model_init`, `model_localize` -> (`serve`: request ->
`chat_complete` -> prompt tokens -> `gen_feed` -> `fwd_batch` per batch -> `sample` -> text
to the client).

## Verification

Rule: [R5](standards.md#r5). Expected values come from an independent oracle, never from
inferasm itself.

| Test ID | Checks | Oracle | State |
|---|---|---|---|
| T-LIST | `inferasm list` over both split files; and over two files the test writes (every element type, metadata of every value type, a second alignment) | gguf-py tensor table (`tests/list_ref.py`; `tests/list_check.py` for the written files) | The model's files: passed by hand, no saved command. The written files: `make check-list`, and `make check-a64` for the AArch64 port |
| T-DEQUANT | One tensor per quantization type, bit for bit: of the model's files, and of a file the test writes (all ten element types, random blocks, any finite scale; each also alone, to the last byte of its file) | gguf-py `dequantize` (`tests/dequant_check.py`; `tests/dequant_file_check.py` for the written file) | The model's files: passed by hand. The written file: `make check-dequant`, and `make check-a64` for the AArch64 port |
| T-LINEAR | `inferasm test-linear` on selected tensors of the model; and on a file the test writes: matrices of the types that go through the float kernel (F32, F16, BF16, IQ4_NL), whole and in part, 1 to 4 threads, 1, 3 and 33 activations | NumPy product on gguf-py weights, within 1e-5 of the sum of the magnitudes (`tests/linear_check.py` for the written file; K tensors that go through the integer kernels of `src/kfile.inc` give the results of a quantized activation: T-KFILE checks them) | The model's tensors: passed once, checker not saved. The written file: `make check-linear`; `make check-a64` runs it for the AArch64 port too and asks for the bits of the x86 engine (on an AArch64 machine: for their recorded checksum) |
| T-EXP | `inferasm test-exp`: 18,001 values, each within 1.5e-7 of the exponential, relatively | NumPy `exp` in double precision, with the engine's two bounds on the argument (`tests/exp_check.py`) | `make check-exp`; `make check-a64` also asks the AArch64 port for the bits of the x86 engine |
| T-POOL | AArch64 port only: `inferasm-a64 test-pool` with 1 to 64 threads: 300 row jobs, 200 jobs of every thread, `pool_pair`, `part_range` | Every row exactly once, every thread exactly once a job, the shares in a row; and more than one thread at work (`a64/pooltest.s`, `tests/pool_check.py`) | `make check-a64` |
| T-MATH | `inferasm test-math` on 805 values between -30 and 30, 85 up to 1e-3 and 85 up to +-100, and the 32 angles of the rotation at 56 positions up to 262,143: `sigmoidf`, `siluf`, `softplusf`, `sincos`, `vec_silu`, `vec_sigmoid`, `swiglu`, `vec_mul`, `vec_scale`, `rms_norm` without and with weights, `rms_norm4`, `f16_round` | NumPy in double precision, each within about twice the error found (`tests/math_check.py`) | `make check-math`; `make check-a64` also asks the AArch64 port for the bits of the x86 engine |
| T-FWD1 | One token: intermediate vectors of all 40 blocks and the logits | llama.cpp node dumps (`build/ref1`) | `make check-fwd` |
| T-FWD5 | Five tokens with the experts forced to llama.cpp's choice: the mapped vectors, state, logits | llama.cpp node dumps (`build/ref5`) | `make check-fwd` |
| T-FWD5F | Five tokens, free expert choice: argmax of the logits | llama.cpp logits (`build/ref5`) | `make check-fwd` |
| T-FWD5B | As T-FWD5, the five tokens in one batch | llama.cpp node dumps (`build/ref5`) | `make check-fwd` |
| T-TOK | Tokenizer on 34 texts (Turkish, code, white space, numbers, CJK, emoji, long pieces without a break, three of them beyond 65,536 bytes) | llama.cpp tokenizer (`build/ref ... tokens`) | `make check-tok` |
| T-TOKFILE | Tokenizer on a vocabulary the test writes (the 256 bytes, learned merges, whole words, contractions, runs of digits, keys that share a hash slot, in the table and not, characters of every class and length) and 86 texts, among them pieces of up to 131,000 bytes with merges over the 65,536th and bytes that are no UTF-8; the same in a file whose tokenizer is `qwen2` and in one whose tokenizer is `llama-bpe`, with four texts more of marks and numbers: 29 and 9 of the 85 that are UTF-8 have other tokens; the same vocabulary without the first byte, without `~` and without the last must be refused | A tokenizer in Python written from the pre-tokenizer's expression and the definition of BPE (`tests/tokfile_check.py`), for the 81 texts that are UTF-8; for the five that are not, and for all, the recorded checksum of the x86 engine's ids | `make check-tokfile` (x86 engine, with the checksum); `make check-a64` runs it for the AArch64 port beside the x86 engine (on an AArch64 machine: against the checksum alone) |
| T-Q8CONVERT | `tools/q8_convert.py` on a model the test writes, as one file and as two split files, with alignments of 32, 64 and 128: the converted blocks (exact halves, zeros, scales at the ends of half precision), everything else unchanged, the keys of the overlay, and an overlay written with the keys of before D107, which `verify` takes; the engine's `list`, `dequant` and `test-linear` with the overlay before the model, behind it and with the whole file; the messages about metadata and the draft block of `-M` with an overlay; `verify` on files with one fault each; what `write` refuses, without leaving a file | A calculation of the rule in exact fractions, gguf-py's quantizer and reader, a GGUF reader in the test, NumPy for the products (`tests/q8convert_check.py`) | `make check-q8convert`; no model needed. Not covered: a run of the model with an overlay |
| T-CHAT | `inferasm render`: the prompt of 33 requests, some in three JSON spellings; `inferasm toolcall`: which of 67 parameter values become JSON | The chat template of the model file rendered by jinja2; hand-written expectations from llama.cpp's rule ([D11](decisions.md#d11)) | `make check-chat` |
| T-SPEC | Greedy generation with 1, 2, 3 and 4 drafts per round, with `-s auto` and with `-s gain` against none, seven prompts, one beyond 2051 tokens: tokens, logits of a later position, pooled keys; each prompt again with the draft head on the rows of `data/draft-ids.txt` (`-F`) and, where `MTP` is set, with the draft block of that file (`-M`) and with a table of `-s gain` put into copies of it, under the key's name of now and of before D107 | inferasm without drafts (which T-FWD* tie to llama.cpp) | `make check-spec` (`tests/spec_check.py`) |
| T-TWO | Two sequences in one pass, three pairs of prompts: `gen2` (the prompts and then the generation in passes for both sequences) and `gen2s` (a pass for each sequence in turn) print the same ids and the same checksums of both states | The ids of `-s 0 gen` for each prompt (`tests/two_check.py`) | `make check-two` |
| T-BATCH | The logits of 48 tokens run one at a time, 5 at a time, 16 at a time and all at once are the same bit for bit (kernels for several activations, state sets); so are those of 100 tokens run one at a time, as a batch of 64 and one of 36, and as one batch; and those of the 48 tokens run 16 at a time with the lookup tables copied (`-P`) | inferasm one token at a time (which T-FWD* tie to llama.cpp) | `make check-batch` |
| T-PPL | Perplexity of a 2600-token text and agreement on the most likely token | llama.cpp with batches of 8 and of 256 (`build/ref ... argmax`) | By hand: `tests/nll_check.py`, result in [plan.md](plan.md); not in `make check` (it writes a 2.6 GB dump) |
| T-SRV | The server over HTTP: routes, stream against non-stream, limits, seeds, UTF-8, tool calls, reasoning on request, cache and checkpoints, and about 45 malformed or hostile requests after which the server must still answer | The protocol and the answers expected from the model | `make check-srv` |
| T-AGAIN | A request asked again of a server with each of `-s 0`, `-s 3`, `-s auto` and `-s gain`: the same answer both times and as without drafts, and the second answer mostly accepted drafts (the copy from what was generated before); that part is left out without `MTP`. Seven requests for a decision as a JSON object, three texts in the order a a a b b a c ([D112](decisions.md#d112)): the answers of `-s 0`, and with the draft options the second and the third answer to the first text in one round, every token but the first an accepted draft | inferasm without drafts (which T-FWD* tie to llama.cpp) | `make check-again` |
| T-DECIDE | The answers of the command `decide` and of `POST /v1/systemone` for three requests (the three kinds of question, thresholds, a text with the names of control tokens): the logits are those `fwd` computes for the tokens of the prompt, and probabilities, log-probabilities, confidence, score and the chosen option follow from them; the prompt has its three turns and no control token from a text; a server gives the command's answers and reads the text alone when a question comes again, also behind a chat request | `fwd` of the same build for the logits (which T-FWD* tie to llama.cpp); the rest computed in the test, in double precision | `make check-decide` |
| T-CTX | A conversation of about 250,000 tokens ([D100](decisions.md#d100)): one request with the project's documents and sources and four code words, in the first lines, behind positions 98,304 and 131,072 and near the end, and the question for all; the server, ended with SIGTERM and started again without drafts (`-s 0`), takes the prompt of the same request from the file of kept conversations, and from the kept places after a short question of another conversation; a prompt beyond the limit of the build gets status 400 from a server that goes on answering | The four code words the test wrote into the prompt; for the server started again, the answer of the first run (`tests/ctx_check.py`) | `make check-ctx` (51 minutes on 2026-12-27); not in `make check`. Result in [decisions.md](decisions.md#d100) |
| T-ARGS | 393 checks: 261 lines that must end with the usage text (no command or an unknown one, an option without its value or a command, twice, or with a value it does not take, a command with a word too few, a number of a command that is no whole number or that it cannot use), 45 that must end with a message of their own (a thread count of 0 or 49, a port of `serve` outside 1 to 65535, a ninth adapter, a model file that does not exist), 57 complete lines with the options in several orders, `env`, `version`, three of the usage text itself, and 25 with the variables of the environment under the program's name and under its name of before D107 (each alone, both at once in either order, names that are only like them beside a real one, values that are refused, and a command behind an option, where the environment lies further from the arguments); on an AMD processor with one memory node and two equal third-level caches, three more: the cpus of the threads with all cpus and with two uneven sets ([D102](decisions.md#d102)). Elsewhere it says that this was not tested | The usage text or the message and exit status 1, never a signal; for the complete lines exit status 0 and the size of the command's output; for the usage text the commands and options of [usage.md](usage.md), as two lists in the test (`tests/args_check.py`) | `make check-args` |
| T-GGUF | 257 model files: 100 for the reader, the tokenizer's tables and the tensor shapes (one valid, 99 with one fault each: lengths, counts, offsets and sizes past the end or wrapping, alignment, 60 tensor types that are not read, all but ten of the numbers below 66 among them, a dimension of 0, data outside the file, tokenizer sizes, empty arrays of tokens or merges, a vocabulary without a byte, tensor shapes), 64 whose metadata states another number, type or length than the engine is built for, 61 whose metadata must pass (20 of them with a foreign key that is almost one of the engine's), 32 with one or both of the keys that name the kind, or a key almost like one of the tokenizer, 20 of them another one than the engine's three (`qwen4`, `qwen2`, `llama-bpe`): the message and exit status 1, never a signal | The fault each file was written with (`tests/gguf_check.py`) | `make check-gguf`; `make check-a64` runs 130, all that are read with `list` and `tokenize` for the AArch64 port, which refuses another tokenizer with a message of its own |
| T-DENSE | The forward pass of `llama`, `qwen2` and `qwen3` models (`src/zzdense.s`, `a64/dense.s`, `src/dense.inc`) on thirteen models the test writes, with every dumped vector and the logits; the same bits for every batch size, thread count, level of kernels and build; files and command lines that must be refused | The definition in NumPy, f64 (`tests/dense_check.py`), with the rule of the activations from T-KFILE; the recorded checksum `A64_DENSE_BITS` | `make check-dense`; `make check-a64` |
| T-DNGEN | Text with these models (`dn_gen`, `dn_first`, `dn_ends`, [D110](decisions.md#d110)) on four small models the test writes and four texts: the tokens, the token before a text, the ends of a text, the text behind the ids, which come one by one, the first of tokens that are as likely as each other, 9,000 tokens in one run, the same bytes for every batch size, thread count, level of kernels and build; what must be refused | The definition of T-DENSE in NumPy, f64 (`tests/dngen_check.py`), a pass from the start for every token. By hand with a real model: `tests/dense_ref.py <inferasm> <build/ref> <file> <the same as floats>`, tokens, logits and text against llama.cpp | `make check-dngen`; `make check-a64`; `make check-macemu` |
| T-EMBED | Embeddings (`dn_embed`, `em_*` in `src/zzdense.s`, `sy_cmd` in `src/zzsys.s`, the tokenizer `qwen2` in `src/ztok.s`) on three models the test writes: the vector of `embed` for five texts, the same bytes for every batch size, thread count and level of kernels; a server with one of them (one text, a list, `base64`, `usage`, limits, requests that are no requests, what is refused); files that `embed` must refuse | The definition of T-DENSE in NumPy, f64 (`tests/embed_check.py`): the output norm at the end token, scaled to 1. By hand with the real model: `tests/embed_ref.py <inferasm> <llama-server> <port> <file> <bound>`, tokens and cosine against llama.cpp | `make check-embed`; `make check-macemu` |
| T-HPARAM | The 38 values of `hp_tab` (`src/zhparam.s`) against `src/model.s`, through the program: for each key a file with the value of `src/model.s`, which must pass, and one with another, which must be refused with that value as the engine's. A width that stands only in an instruction of the forward pass is not seen | Constants, tensor shapes, floats and workspace places read from `build/model.o`, four instructions of `src/model.s`, the architecture from `src/lora.s`, the sections of rope from SPEC.md (`tests/hparam_check.py`) | `make check-hparam` |
| T-KFILE | Products of Q4_K, Q5_K, Q6_K and Q8_0 rows read in the file's form (a matrix, one handed out in chunks, a stack of three), with 1 to 40 activations and 1, 2 and 4 threads, by the kernels of every level the processor has (`INFERASM_ISA`, with `INFERASM_MEM=file`: the stacks stay in the mapped file, the K matrices are copied as they are) and by the AArch64 port: the results, a batch against single products bit for bit, the same bits with every thread count, level and binary | NumPy on the weights as gguf-py dequantizes them, the activation quantized as `act_q8k` and `act_q8` define it (`tests/kfile_check.py`); the recorded checksum of the outputs | `make check-kfile`; `make check-a64` runs it for the port beside the x86 engine (on an AArch64 machine: against the checksum alone) |
| T-LORA | GGUF F16/F32/BF16 adapters, arbitrary ranks, stacked and scaled adapters, expert row ranges, embedding lookups, convolution weights, and invalid pairs against independent NumPy calculations | NumPy | `make check-lora`; `make check-a64` runs it for the AArch64 port and, on an x86-64 machine, beside the x86 engine, asking for the same bits |
| T-ISA | Every choice of kernels (`INFERASM_ISA`: avx, avx2, vnni, avx512, as far as the processor goes) and of the form of the weights (`INFERASM_MEM`: copy, file) gives the same products: a file with one matrix of each of Q8_0, Q4_K, Q5_K, Q6_K, four stacks of experts and a Q8_0 matrix whose rows are not whole blocks of 256; then the logits of 48 tokens of the model with the kernels of each level and the experts in the file | NumPy on the blocks decoded as the GGML formats define them, with the activation quantized as the engine does; among the choices and against the machine's own, the same bytes (a stack of Q8_0 experts: among the choices with the same copy) | `make check-isa` (`tests/isa_check.py`; it also asks that a level the processor lacks is refused); `make check-isa-file` runs the part on the written file alone, without the model |
| T-QSA | The block-sparse selection at far positions: `full_attn` with one block of made-up keys, single tokens and batches up to position 262,143 | NumPy: pooled keys and queries within a step of half precision, scores within 1e-6 of the largest, cosine and sine within 6e-8, the cells exactly; `make check-qsa` (`tests/qsa_check.py`, which links the objects of the engine with `tests/qsa_driver.s`); needs no model |
| T-HC | The hyper-connection mix (`hc_mix`), which normalizes and quantizes in one pass and does not go through `mv_act`: the down product, the inject values and the mixed stream, for one token and three, with every level of kernels the processor has; the same bytes among the levels | NumPy, within 1e-3 of the largest value; `make check-hc` (`tests/hc_check.py`, which links the objects of the engine with `tests/hc_driver.s`); needs no model |
| T-WAKE | What `src/zzwake.s` asks for in six states of the memory: `wake_ffn` for two blocks of a small model whose stacks lie in a file of 120 MB the check writes, in a program of its own; the registers it has to keep | The pages of the file in memory afterwards (`mincore`), what the helpers noted (`tests/wake_check.py`, `tests/wake_driver.s`). A file system that does not show it (tmpfs, ZFS) is named and passes. By hand with the model: `tests/wake_live.py`, in a scope of its own | `make check-wake` |
| T-STUB | Requests that wait at the server, and when it writes the file of kept conversations, and what `src/zreq.s` does, with a stub model; the last part also with the objects of `inferasm-macemu`; decisions (`POST /v1/systemone`): every kind of question, thresholds (also with a scripted model that tells the options apart), what is refused, the fixed part of a question kept and found again in turn with other questions, with chat requests, behind long texts and on the second fiber, and never at the cost of a conversation | Answers formed in Python (`tests/serve_stub_check.py`, which links the objects of the engine with `tests/serve_stub.s`) | `make check-serve-stub`; needs no model |
| T-KEEP | The kept conversations, the bound on their memory and their file, with the n-gram tokens at its end: `park_begin`, `park_ahead`, `park_back`, `park_room`, `park_quit`, `run_seen`, `park_switch`, `sv_switch` where it copies, `gen_park`, `park_write`, `keep_write`, `keep_read`, `keep_stop`, `lossy_id`, `state_save` and `state_restore`, called from a program linked with the engine's objects and stand-ins for the model | The rules and the format written again in Python (`tests/keep_check.py`, `tests/keep_driver.s`) | `make check-keep` |
| T-WHOLE | The kept short answers (`src/zzwhole.s`): `am_begin`, `am_add` and `am_look` called from a program linked with `build/zzwhole.o` alone, about 80,000 calls in four scripts (one answer again and again, two that alternate, each twice, at random, more answers than places, answers of one token and of more than 16, counts that reach 255, the two fibers in turn, tokens the caller expects): what `am_look` hands to `gen_next`, call by call; the registers each call has to keep; that `corp_add` gets the arguments of `am_add` | The rules as the comments of the file state them, written again in Python (`tests/whole_check.py`, `tests/whole_driver.s`); eleven models with one rule changed each must all differ from the program. Not seen: the three places in `gen.s` (T-AGAIN runs them with the model, T-STUB links them) | `make check-whole` |
| T-LIVE | `tests/bench_live.py`, the benchmark of requests that arrive while others run, against itself: its arithmetic, its request path against a stand-in for the server, its file of rows and its table | Values worked out by hand (percentiles, the interval of a mean, the figures of a run, the lines of the table from rows written by hand); for the arrivals, the same for a seed and exponential gaps at the rate; what the stand-in was written to send | `make check-live` (the script's `selftest`; no model) |
| T-PLACE | The code of the Linux build lies where it is recorded, for the 18 files that are not `z*.s` and not `src/main.s` and the four `zk_*.s` with kernels: the address of every code symbol (485), where the code of each file begins and how long it is, and in `src/blas.s`, `qdot.s`, `model.s`, `thread.s`, `gen.s`, `math.s`, `math2.s`, `vec.s`, `dequant.s` and the `zk_*.s` where the instructions that are not padding begin inside each symbol (324 symbols; of the 18 that hold data, the bytes); and the constants and variables have the sizes, file by file, and the places within a page that are recorded. Not seen: data that moves inside one file; the code of `src/main.s` and of the other `z*.s` files; code that moves between two symbols of a file outside those thirteen | The recorded list `tests/place.txt`, of the build of [D107](decisions.md#d107) linked under `LC_ALL=en_US.UTF-8`, binutils 2.47 (`tests/place_check.py`). A program linked in the order of the C locale passes when only `src/math.s` and `src/math2.s`, and `src/zk_avx.s` and `src/zk_avx2.s`, have changed places | `make check-place`; how the list is renewed is under [Environment](#environment) |
| T-VERSION | The identity a program names (`version`, `env`, its bytes) in the three builds; in a copy of the sources, the same program byte for byte, nothing assembled when nothing changed, another identity after a comment, a file more, a file less, a file replaced by one of an older time. The versions of `as` and `ld` are not in the identity | A second calculation from the sources in the order of the addresses in the program (`tests/version_check.py`) | `make check-version` |
| T-ABS | No instruction of any object of the build has a constant for the address of a memory operand: the name of a constant of another file, or of one defined behind the line, used without `offset` ([Environment](#environment)) | The objects themselves (`nm`, `objdump -dr`): an address that carries no relocation, or one relocated to a constant. The check first assembles six forms of the mistake and nine lines that are none and must tell them apart (`tests/abs_check.py`) | `make check-abs`, on the objects of the Linux build and of the two macOS builds |
| T-IO | Standard output arrives whole, or the run ends with a message and exit status 1: `test-exp` and `list` over four written files, to a pipe, to `/dev/full`, to a pipe whose reader is gone, to a pipe of one page with the program stopped and continued inside its write, and, where `strace` is installed, with writes that fail with EINTR; 25 cases, 21 without `strace`. To a pipe whose reader is gone it is started with SIGPIPE ignored: otherwise the signal ends it. No case for `serve`, which goes on without the bytes | The listing formed from what the test wrote; for `test-exp` the bytes of the plain run (`tests/io_check.py`) | `make check-io`; `make check-a64` for the AArch64 port |
| T-MACEMU | The macOS build's engine (`MACOS`) with `tests/darwin_emu.s` in the place of the kernel: the checks of this table that this machine can run, and the tokens and state checksum of `gen` | The same checks' oracles; for `gen`, the Linux build | Without the model, in `make check`: `make check-macemu` (T-ARGS, T-GGUF, T-LIST, T-DEQUANT, T-EXP, T-MATH, T-LINEAR, T-LORA, T-KFILE, T-TOKFILE, T-DENSE, T-DNGEN, T-EMBED, T-Q8CONVERT, T-ISA on the written file, T-IO). With the model, by hand: `make check-batch check-two Q=./inferasm-macemu`; T-SRV does not pass through it as it is written. State in [machines/mbp2019.md](machines/mbp2019.md) |
| T-MACHO | `inferasm-macos` is a Mach-O file the 10.14.6 kernel's loader rules accept: no header flag but NOUNDEFS, page zero, one readable and executable segment at the start of the file, page-aligned segments, the entry point in an executable segment, no dynamic linker; and it holds the segments of `build/mac/inferasm.elf` with their bytes | `llvm-objdump --macho --private-headers` and the rules in `mach_loader.c`; `nm` and `readelf -lW` of the ELF file (`tests/macho_check.py`) | `make check-macho`; it fails where `llvm-objdump` is not installed. State in [machines/mbp2019.md](machines/mbp2019.md) |
| T-MACENV | The `memory:` line of `inferasm env`: the Linux build prints the memory of the machine, the macOS build what the system answers it | The C library's `sysconf`; for `inferasm-macemu` the 8192 MiB that `tests/darwin_emu.s` answers (`tests/macenv_check.py`) | `make check-macenv` |
| T-INSTALL | `deploy/install`: choices, refusals that change nothing, installing, the way back after a server that fails, the units whole after an interruption; an installation of before D107 (the unit `q4asm.service`): named by `plan`, moved by `apply` with the options of its line, the same file of kept conversations and its directories untouched, back when the new server fails, `rollback` across the two names, an interruption at every step of the move and of the way back and `rollback` from what it leaves; a signal while the old service stops; units that cannot be brought back, lines and variables that cannot be carried, and a held lock of the installer of before D107, all refused with nothing changed; the build that `plan` and `status` name; the real program takes the options that are chosen | Values worked out by hand; stand-ins for systemctl (start limit, `daemon-reload`, units of a second directory, `enable` and `disable` only with a unit file, a stop that takes time and goes on without the one who asked), loginctl, journalctl and the engine; no systemd (`tests/install_check.py`) | `make check-install`, about a minute, four parts at a time |
| T-MAKE | The check targets of the Makefile against themselves: all phony; every one in `make check` but `check-ctx` and `check-a64`; `check` begins with `check-nomodel`, `need-model`, `need-refs`, `build/ref`; no check ignores a failure, runs nothing or runs `$(Q)` without depending on it; every `tests/*_check.py` is run by a target or named as left out; `check-nomodel` holds every check that needs neither the model nor the llama.cpp tree, and no other; those that are given the program run through `inferasm-macemu` too, but for T-HC, T-QSA, T-STUB, T-KEEP, T-WHOLE, T-MACENV, T-INSTALL and T-MAKE (T-HPARAM and T-VERSION name their programs themselves); `check-fwd` stops when a dump is missing; the recorded checksums of T-EXP, T-MATH and T-LINEAR are what the engine writes | make's own reading of the Makefile (`make -n`, `make -p`), a stand-in for the program, the checksums in the Makefile (`tests/make_check.py`) | `make check-make` |
| T-MAC | The program on the MacBook itself | The outputs of the Linux build for the same commands | Not run yet: steps in [machines/mbp2019.md](machines/mbp2019.md) |

Test IDs are stable: keep an ID when a test moves or is renamed, retire it explicitly, never
reuse it. They are separate from rule IDs (R*) and milestone IDs (M*).

`make check` runs `make check-nomodel` first, the checks that need neither the model nor
a llama.cpp tree: T-PLACE, T-VERSION, T-LIVE, T-ARGS, T-GGUF, T-HPARAM, T-LIST, T-DEQUANT and T-LINEAR on
written files, T-EXP, T-MATH, T-LORA, T-KFILE, T-TOKFILE, T-DENSE, T-DNGEN, T-EMBED, T-Q8CONVERT, the part of T-ISA on the
written file, T-HC, T-WAKE, T-QSA, T-STUB, T-KEEP, T-WHOLE, T-IO, T-ABS, T-MACHO, T-MACEMU for the checks without the model, T-MACENV,
T-INSTALL and T-MAKE. Then `need-model` and `need-refs` stop it when `MODEL` is not set or a dump of
`make refs` is missing. Then it runs T-ISA, T-TOK, T-CHAT, T-FWD*, T-BATCH, T-TWO, T-SPEC,
T-SRV, T-AGAIN and T-DECIDE. It fails on any mismatch (T-SRV
starts a server of its own on port 8197, `PORT=` changes it). No time of a whole run on a
quiet machine is on record for the suite as it is: the 25 minutes that stood here were
written on 2026-12-08, when `make check` ran T-TOK, T-CHAT, T-FWD*, T-BATCH, T-SPEC and
T-SRV only, and the one run with a time on record took 1 h 43 min beside other sessions'
work ([D84](decisions.md#d84), 2026-12-16). T-LIST,
T-DEQUANT and T-LINEAR on the model's own files are not in it; see [plan.md](plan.md). Neither is T-CTX
(`make check-ctx`, a conversation of about 250,000 tokens, about an hour): run it when
the context limit or anything sized by it changes.

Reference data: `tests/ref.cpp` built against the libraries of a llama.cpp tree that
implements the architecture (`make build/ref`, the tree is `W` of the Makefile) produces token ids, logits and every named intermediate tensor for a token list;
`make refs` writes `build/ref1` and `build/ref5` (it loads the model in llama.cpp, about
two minutes). `make check-fwd` runs T-FWD1, T-FWD5, T-FWD5B and T-FWD5F against them and stops with a message that names `make refs` when one of the two is missing. The other
reference tests take the location of gguf-py from `GGUF_PY` (the Makefile sets it to
`$(W)/gguf-py`).

Limit stated by the specification: bit-exact logits against llama.cpp are not reachable from
the mathematics alone (SPEC.md section 14, point 1). The acceptance criterion for the
forward pass is in [plan.md](plan.md).

## Environment

- Toolchain: GNU binutils (`as`, `ld`) on Linux x86-64. Processor level: AVX and F16C only
  ([R2](standards.md#r2)), but for the kernels of `src/zk_avx2.s`, `src/zk_vnni.s` and
  `src/zk_zen4.s`, which run only where the processor reports AVX2, AVX-VNNI or AVX-512
  with VNNI. (`src/zk_avx.s` assembles its K kernels within the rule, for an AVX machine
  whose experts stay in the file.) The checks also need `llvm-objdump` (LLVM), for
  T-MACHO.
- Constants of another file: in Intel syntax GNU as takes a name it does not know yet for
  an address. A constant (`.equ`) of another file, or of the same file but defined
  further down, that stands alone as an operand becomes a load from that address, not
  the number. Write `offset NAME`. T-ABS finds the mistake in the objects; it does so
  more surely when data that lies in `.text` has a named label behind it.
- Code placement: the kernels of `src/qdot.s` and the code around them were measured where
  they lay, to the byte, last at `74a29ad` ([D86](decisions.md#d86)). The commit after it,
  `d279755`, moved them without a measurement on record ([D89](decisions.md#d89)); what is
  kept from there to D90 is the layout of `d279755`, and since D89 to whole pages behind
  `src/main.s`. Since [D91](decisions.md#d91) it is the layout of the build the service ran
  from 2026-12-21 to 2026-12-26, whose kernels are others. A change for another machine goes into a `z*.s` file (linked
  last) and reaches the other files through instructions that replace instructions of the
  same length; `nm` of the build before and after shows that no symbol of `.text` moved,
  and that data moved by whole pages only. Where a file itself has to grow (the test
  commands of `src/main.s`, [D89](decisions.md#d89)), the `.skip` at the end of its code
  and of its constants makes the growth a whole page each: `nm` then shows that what lies
  before the file did not move, that what lies behind it moved by whole pages, and that
  only symbols of the file itself moved otherwise. Compare builds made under the same locale: the
  files are linked in the order `$(wildcard)` gives, which is the locale's (`math2.o`
  before `math.o` under `en_US.UTF-8`, after it under `C`), and the other order moves the
  code of `math.s`, `math2.s`, `zk_avx.s` and `zk_avx2.s`, and 110 constants by 16 bytes.
- A text that names the program (a message with `inferasm: ` in front, the usage text, a
  variable of the environment in a message) does not lie among the constants or the code of
  its file since [D107](decisions.md#d107): `NAMED label, "text"`, or `MSG_IN` and `MSG_OUT`
  around it (`src/defs.inc`), puts it into the section `zmsg`, which the linker places behind
  the constants of all files, and leaves in its old place as many bytes as it had when the
  name was q4asm: its length now, less three for each time the name stands in it. That is
  how the longer name moved no code, and moved the variables of the Linux build and of
  `inferasm-macos` by one whole page (those of `inferasm-macemu`, which never began on a page
  and are measured nowhere, by 0x1900 and 0x1920 bytes). A new text needs no place among the
  constants: write it into `zmsg` (`.pushsection zmsg, "a", @progbits`), or into the code of
  a `z*.s` file behind the kernels. Changing the words of an old text is free; changing how
  often the name stands in it changes the number given to `MSG_OUT` or `NAMED`.
- T-PLACE (`make check-place`, since [D90](decisions.md#d90)) makes the comparison of the
  code against `tests/place.txt`; `src/main.s` has its sizes in the Makefile
  (`MAIN_SIZES`, and `MAIN_SIZES_MAC` for the macOS builds, where a system call is 5 bytes
  and not 2). Of the constants and variables it compares the sizes, file by file, and the
  places within a page. The check also
  fails on changes the rule allows: a symbol that moves inside its file's own padding, a
  new label, an instruction of one of the files with kernels that begins elsewhere. Then renew
  the list, `python3 tests/place_check.py --write inferasm tests/place.txt`, on a build
  linked under `LC_ALL=en_US.UTF-8` (another order is refused). It prints what changed
  against the old list, and the commit says why.
- The name of a new `z*.s` file matters: it must sort behind `zk_zen4.s`, or the file is
  linked before kernels and moves them. That is why `src/zzio.s`
  has its name: linked in the place of a `zio.s` it moves the 48 code symbols of the
  three `zk_*.s` files by 192 bytes (tried 2026-12-25). `src/zhparam.s` sorts before
  them and has its code in the section `zcode`, which the linker puts behind `.text`.
  Code behind the kernels can still move data: when it passes the end of a page, the
  constants and variables of every file move by a page, as they did with D90.
- `src/macos.s` lies in the middle of the link and has code in the two macOS builds only.
  That code ends with `.org os_end0 + 4096`, a whole page behind where it ended before
  D90. New code of the layer goes between `os_end0` and that line. The code above
  `os_end0` must keep its size; nothing reports it when it does not.
- The macOS program is built on Linux with the same tools and Python 3
  (`make inferasm-macos`); nothing is built on the MacBook.
- The AArch64 port needs the cross binutils and `qemu-aarch64-static` on an x86-64
  machine ([arm64.md](arm64.md)).
- The model is two GGUF split files outside this directory; their location is passed on the
  command line (`MODEL` of the Makefile for the checks, set in `local.mk`).
- Measurements need a quiet machine: other programs compete for processors and memory
  bandwidth, and only alternating runs of two builds compare. One inferasm at a time. Do not
  drop the page cache of a machine that others use.
- `build/` holds objects, the reference tool and reference dumps; it is generated and can be
  rebuilt, but the dumps take a model load each.

## Work and collaboration

- Requirements owner: SPEC.md for mathematics, plan.md for milestones. No hosted tracker.
- Version control: this directory is its own git repository, `build/` excluded
  ([D4](decisions.md#d4)), branch `main`, published on GitHub since 2026-12-08
  ([D23](decisions.md#d23)). Commit every step that passes `make check` (decided 2026-12-08) and push it without asking (decided the same day); no pull requests. One branch, `main`: the branches of the machines were merged into it on 2026-12-24 ([D87](decisions.md#d87)). Commit trailers and documents
  name the tool as "Claude Code" only.
- Before an edit made by a script, run `tools/snap.sh <label>`: it packs the sources into
  `snapshots/`, so that work since the last commit survives a script that goes wrong.

## Workflow routing

Default for matching development tasks (chosen 2026-12-07):

| Requested outcome | Skill |
|---|---|
| Project setup or refresh | `agent-engineering:setup-project` |
| Plan only | `agent-engineering:plan-change` |
| Full implementation workflow | `agent-engineering:deliver-change` |
| Implement an accepted slice only | `agent-engineering:implement-change` |
| Verify only | `agent-engineering:verify-change` |
| Analyze a change | `agent-engineering:review-change` |
| Correct review findings | `agent-engineering:remediate-findings` |
| Authorized commit | `agent-engineering:publish-change` (commit and push of a step that passed `make check`; no pull requests) |

Skill selection authorizes nothing by itself: no commit, no test run during review, no
production change.

## Adoption record

Approach: Adopt our recommended baseline (selected 2026-12-07).
Workflow selection: Default for matching tasks (selected 2026-12-07).

| Practice | Disposition | Source or decision | Scope and rationale |
|---|---|---|---|
| Engineering rules R1-R6 | Accepted | [standards.md](standards.md) | All of `src/`; all six accepted |
| Independent-oracle verification | Established | Shared workflow contract; [R5](standards.md#r5) | Every kernel and layer |
| Stable test IDs (T-*) | Accepted | This guide, Verification | All checks; accepted with `make check` |
| `make check` as the single check command | Accepted | This guide, Verification | Requirement accepted; the target `check` is in the [Makefile](../Makefile) since 2026-12-08 |
| Requirements owners (SPEC.md, plan.md) | Accepted | Answer at setup | Mathematics and milestones |
| Decision record | Accepted | [decisions.md](decisions.md) | Significant trade-offs only |
| Own git repository | Accepted | [D4](decisions.md#d4), [D23](decisions.md#d23) | Created 2026-12-07; on GitHub since 2026-12-08 |
| Goal order: correctness, then llama.cpp speed | Accepted | [D3](decisions.md#d3) | Whole program |
| Default workflow routing | Accepted | This guide, Workflow routing | Development tasks in this directory |
| In-program timer and benchmark command | Accepted | perf-review PERF-004; [performance.md](performance.md#measuring) | Speed work only; both are in the program: the section timers that `gen`, `fwd` and `bench-mv` print, and the command `bench-mv` |

Documentation coverage: every baseline topic has a source above. Gap: no glossary (terms
are defined in SPEC.md where used). The two other gaps of the setup are closed: the build
line of the reference tool is the rule `build/ref` of the Makefile, and the check catalog
is the table under [Verification](#verification).
