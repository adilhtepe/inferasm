<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/img/logo/logo-dark.svg">
  <img src="docs/img/logo/logo-light.svg" alt="inferasm: a chip with pins for legs" height="128">
</picture>

**English** · [Türkçe](README.tr.md) · [Web page](https://adilhtepe.github.io/inferasm/)

# inferasm

**A language model server written entirely in x86-64 assembly: no libraries, no libc, one
static binary of 748 KB.**

inferasm runs Qwen4-35B-A3B, a mixture-of-experts model with 35 billion parameters, on the
processor alone, and serves it through an OpenAI-compatible API. It was written for a
two-socket Xeon server from 2013. There it generated text 1.4 to 2 times as fast as
llama.cpp with the same model file, measured back to back on 2026-12-07, with the same
quality of text, and it has become faster since.

- **Chat.** `/v1/chat/completions` with streaming, tool calls, JSON answers, reasoning on
  request and the usual sampling parameters. Two requests at a time, more in a queue, a
  context of 262,144 tokens.
- **Speculative decoding** with the model's own draft block and with copies from the context.
  The text is exactly that of plain decoding.
- **Kept conversations.** A request that continues an earlier conversation pays only for its
  new tokens; with `-k` in a file, also after a restart of the server.
- **Decisions.** A text, a question and its options in; a probability for every option out,
  from one reading of the prompt and without generating text; with the language model or a
  small one.
- **Embeddings** with a model trained for them, Qwen3-Embedding-0.6B: whole or shortened
  vectors, of texts or token ids; an instruction that many texts share is read once.
- **Small models of other families**, `llama`, `mistral3`, `qwen2`, `qwen3`, `qwen35`, `smollm3` and `granite`, and those
  with experts, `qwen2moe`, `qwen3moe` and `granitemoe`: text on the command line, and answers
  in the same chat server for the files whose chat template it knows, those of SmolLM3 and
  Granite 3.0 to 4.2 among them.
- **LoRA adapters** in GGUF form, up to eight at once.
- **One build for every x86-64 Linux machine with AVX and F16C.** The program finds the
  processor, the cores and the memory when it starts, and takes the kernels that fit, up to
  AVX-512.

![From a chat request to the two processor sockets](docs/img/overview.svg)

Until 2026-12-28 the program was named q4asm ([D107](docs/decisions.md#d107)). Records of
before that day keep the old name, and what an installation or a file gave the program under
it is still taken ([docs/usage.md](docs/usage.md)).

**On this page:** [Why it exists](#why-it-exists) · [Results](#results) ·
[Quick start](#quick-start) · [How it works](#how-it-works) · [Machines](#machines) ·
[Tests](#tests) · [Status and limits](#status-and-limits) ·
[Repository layout](#repository-layout) · [Documentation](#documentation)

## Why it exists

As the owner of an HP ProLiant DL360p Gen8 server, I wanted an engine written for exactly
this model and exactly this hardware, in assembly from the first instruction to the last,
fast above all, with an endpoint that an agent framework can connect to, and without giving
up quality ([D7](docs/decisions.md#d7)). A general engine has to serve every model on every
processor. This one may assume everything: the shapes of the matrices, the number of cores,
which half of which matrix lies on which socket, how wide a cache line pair is.

Other machines came later, and simpler models have begun to. The server's own path through
the code stayed as it was measured.

## Results

All numbers of this section are from that server: 2 x Xeon E5-2697 v2 (24 cores, AVX without
AVX2) with 128 GB of DDR3-1600, 24 threads, temperature 0, through the HTTP endpoint.

![Generation speed: inferasm and llama.cpp](docs/img/speed.svg)

| Request (generation, tokens per second) | llama.cpp server | inferasm | inferasm `-s auto` |
|---|---|---|---|
| A 430-token file written again with one name changed | 23.3 | 71.4 | 72.2 |
| New code | 16.3 | 36.9 | 40.1 |
| Turkish prose | 15.4 | 29.5 | 30.2 |
| English prose | | 29.8 | 29.6 |
| A task the server did before, in a new conversation | | 42.7 | 43.7 |
| The next answer in a conversation of 65,000 to 72,000 tokens | | 43.1 | 43.7 |
| Prompt processing | 32 to 46 | 72 to 104 | |

- **The two programs were not measured on the same day.** llama.cpp, with its own speculative
  decoding, ran on 2026-12-07; the inferasm columns are the server's own timers of 2026-12-14.
  Back to back on 2026-12-07 inferasm made 44.6, 26.3 and 22.1 tokens per second on the first
  three requests ([docs/plan.md](docs/plan.md)).
- **The inferasm columns ran with three options** the quick start below leaves out: Qwen's
  updated draft block, a file of its own (`-M`), the token list `data/draft-ids.txt` (`-F`),
  and the model's lookup tables in memory (`-P`). Without them the drafts are right less
  often, and new text can wait for the disk ([docs/usage.md](docs/usage.md)).
- **`-s auto`** lets the drafting thresholds follow the text
  ([D81](docs/decisions.md#d81)). A later rule, `-s gain`, weighs what a draft costs against
  how often such drafts are right: new code another 6% faster
  ([D84](docs/decisions.md#d84)). On eight fixed prompts a draft block trained on this machine
  added 5 to 7% on code and 7 to 8% on Turkish over the downloaded one; on eight longer ones
  code was level ([D85](docs/decisions.md#d85)). Its weights are not in this repository. The
  table is without both.

**Quality.** The products use the same integer arithmetic on the same quantized weights as
llama.cpp. On a text of 2,600 tokens the perplexity lies inside or next to the range of
llama.cpp's own results with two batch sizes, and inferasm agrees with llama.cpp on the most
likely token about as often as llama.cpp agrees with itself (95.6% and 96.9% against 95.5%
and 98.0%, in two parts of the text).

**The ceiling.** One pass of the model reads 2.9 GB of weights, and the memory of this server
delivers 91.5 GB/s. That allows 31 passes a second if the arithmetic cost nothing; the engine
makes 22. Every token beyond one a pass is a draft that was right. The 40 tokens per second I
asked for are reached on new code with `-s auto` and passed where text repeats its context or
what the server generated before; prose, where fewer drafts are right, runs at 30.
[docs/performance.md](docs/performance.md) tells that story with its measurements.

<details>
<summary><b>Beside Magnitude 0.3.41</b> on the same server (2026-12-20)</summary>

[Magnitude](https://github.com/magnitudedev/magnitude), release
`@magnitudedev/cli@0.3.41`, with the same model file:

| Generation, tokens per second | Code prompt | Turkish prompt |
|---|---|---|
| Magnitude 0.3.41, no drafter | 0.55 | 0.56 |
| Magnitude 0.3.41, the MTP heads in the model file (its recommended drafter) | 0.26 and 0.55 | 0.18 and 0.53 |
| inferasm `-s gain` with the block trained here ([D86](docs/decisions.md#d86)) | 47.2 | 35.4 |

The same two prompts over HTTP at temperature 0, reasoning off, from the first piece of the
answer to its end. Magnitude answered with 48 tokens, once without a drafter and in two runs
with one (both are given; its assessment of the machine was still running during the first);
inferasm with 220, the median of five rounds. The first piece came from Magnitude after 92 to
150 seconds for a prompt of 45 tokens. Magnitude has code for SSE4.2 and then for AVX2; this
processor has AVX but not AVX2, so it gets the lowest of those levels, which Magnitude's
documentation calls supported but slow, and its own estimate for this model here is
"~0 tok/s". The figures say nothing about newer processors or GPUs. Its separate DFlash2
drafter for this model was not tried.

</details>

## Quick start

**You need** Linux on x86-64 with AVX and F16C, GNU binutils (`as`, `ld`, `size`), `make` and
`awk`, and the model as GGUF files of the architecture `qwen4exp`. The files the engine was
built and measured with are the two splits of
`Qwen4-35B-A3B-Uncensored-Heretic-UD-Q4_K_XL`, 36 GB together.

Build it:

```bash
make
```

See what it finds on your machine, and what it takes from that:

```bash
./inferasm env
```

Start the server (a split model is given as all of its files, in order):

```bash
./inferasm serve 8189 /path/to/model-00001-of-00002.gguf /path/to/model-00002-of-00002.gguf
```

Ask it something:

```bash
curl -s http://127.0.0.1:8189/v1/chat/completions -H 'Content-Type: application/json' -d '{
  "messages": [{"role": "user", "content": "Explain what a cache line is in two sentences."}],
  "max_tokens": 120
}'
```

The server listens on 127.0.0.1 only. Options stand before the command, as in
`./inferasm -s auto -P serve ...`; [docs/usage.md](docs/usage.md) has all of them, with the
entry for an agent framework.

### Decisions

`POST /v1/systemone` of the same server answers questions about a text with the probabilities
of their options: yes or no (`noul`), one of several (`choice`), or a place on a scale
(`score`).

```bash
curl -s http://127.0.0.1:8189/v1/systemone -d '{
  "state": "Could you send me a copy of the invoice of March?",
  "questions": {"request": {"type": "noul", "instructions": "Does the message ask for something?"}}
}'
```

The probabilities are the model's own and not calibrated: for decisions that matter, choose a
threshold on labelled texts of your own
([docs/usage.md](docs/usage.md#decisions), [D108](docs/decisions.md#d108)). A small model of another
family answers them too ([D120](docs/decisions.md#d120)), best one trained for it: Karar-4B, 2.7 GB, is as good as the
35B model on the invented test texts ([D123](docs/decisions.md#d123)).

### Embeddings

With a model trained for embeddings in the place of the language model, the same program is a
server for them ([docs/usage.md](docs/usage.md#embeddings),
[D109](docs/decisions.md#d109)):

```bash
./inferasm serve 8190 /path/to/Qwen3-Embedding-0.6B-Q8_0.gguf
```

```bash
curl -s http://127.0.0.1:8190/v1/embeddings -d '{"input": ["a text", "another one"]}'
```

### A small model of another family

A file of one of the other architectures, such as SmolLM3 or Granite, makes the same command a chat server for
that model ([docs/usage.md](docs/usage.md#with-another-model), [D113](docs/decisions.md#d113)):

```bash
./inferasm serve 8191 /path/to/Qwen3-0.6B-Q8_0.gguf
```

Any OpenAI client works with it as above, with tools for the templates of Qwen2.5, Qwen3, Qwen3.5
to 3.8, Qwen3-Coder, Llama 3.1 and 3.2, Granite 4, and Mistral Nemo, Small 3.2, Ministral 3, Magistral and Devstral ([D129](docs/decisions.md#d129), [D130](docs/decisions.md#d130), [D132](docs/decisions.md#d132), [D133](docs/decisions.md#d133), [D137](docs/decisions.md#d137)). Compared with llama.cpp so far:
Qwen2.5 0.5B and 1.5B, Llama 3.2 1B and 3B, Qwen3 0.6B and 4B, SmolLM3 3B,
Granite 3.1 2B and 1B-A400M, Granite 4.2 3B, DeepSeek-R1-Distill-Qwen 1.5B, a mixture of four Qwen3 0.6B, and Karar-4B.

### As a service

`deploy/install` fits a systemd user service to the machine and the model. `plan` shows every
choice with its reason and changes nothing; `apply` in its place installs it
([docs/usage.md](docs/usage.md#as-a-service)).

```bash
./deploy/install plan --model /path/to/model-00001-of-00002.gguf
```

## How it works

**One program from the socket to the memory bus.** It is 56,000 lines of GNU assembler that
talk to Linux through system calls only. `http.s` reads the request, `json.s` parses it,
`chat.s` renders the chat template and handles tools and sampling, `gen.s` drives speculative
decoding, `model.s` is the forward pass, `qdot.s` and `blas.s` are the kernels, `thread.s` is
the thread pool, and `fiber.s` runs two requests at a time.
[docs/architecture.md](docs/architecture.md) walks through all of it.

**The model.** Forty blocks. Each keeps four residual streams, blends them into one input,
runs an attention half (linear attention with a fixed-size state in 30 blocks, full attention
in 10) and a feed-forward half in which a router picks 8 of 256 experts. A 41st block is a
draft head that guesses the token after the next one. [docs/model.md](docs/model.md) explains
it in plain words; [SPEC.md](SPEC.md) is the exact mathematics, read from the llama.cpp
reference code.

![One block of the model](docs/img/block.svg)

**Written for one processor.** The Xeon E5-2697 v2 has AVX and F16C but no AVX2: floats are 8
wide, integers 16 bytes wide, there is no fused multiply-add and no gather. It has two sockets
with their own memory channels, an L2 cache of 512 sets, a prefetcher that stops at every page
and another that couples cache lines in pairs. Each of these facts shaped a part of the
engine; [docs/hardware.md](docs/hardware.md) goes through them one by one.

![How a matrix is placed and read on the two sockets](docs/img/numa.svg)

**Several tokens for one read of the weights.** Since the memory bus is the limit, the way to
more tokens per second is more tokens per pass. After every pass the draft head proposes the
next tokens, up to three, or up to eight with `-s auto` while its drafts are mostly right. The
following pass verifies them together with the real token, and every correct draft is a token
that cost no read of its own. When the model repeats text that is already in its context, up
to 15 drafts are verified in one pass. A short answer the server has given before, such as
the JSON object of a decision, is offered whole and takes one pass
([D112](docs/decisions.md#d112)), or none of its own: it is verified in the last batch of
its prompt ([D114](docs/decisions.md#d114)), which also keeps the state behind the prompt, so
that a wrong guess costs a short pass and not the prompt's last batch again
([D116](docs/decisions.md#d116)). Of two JSON answers that part only at the end, one such
batch brings either ([D122](docs/decisions.md#d122)), and the prompt's batches are cut so that the
answer has room in the last one ([D125](docs/decisions.md#d125)). The model's own choice decides at every position.

![Speculative decoding](docs/img/speculative.svg)

**A second forward pass** reads its sizes from the file and computes models of
ten other architectures, with experts and without. It gives the embeddings, logits through the command
`fwd`, text through the command `gen` (the most likely token every time, without a chat
template), and the answers of the chat server and its decisions, in the form of the file's chat template when that is one
of 517 it knows, with sampling and kept conversations ([Other models](docs/architecture.md#other-models), [D106](docs/decisions.md#d106),
[D110](docs/decisions.md#d110), [D113](docs/decisions.md#d113), [D120](docs/decisions.md#d120), [D123](docs/decisions.md#d123), [D124](docs/decisions.md#d124), [D126](docs/decisions.md#d126), [D139](docs/decisions.md#d139), [D140](docs/decisions.md#d140), [D143](docs/decisions.md#d143)).

```bash
./inferasm gen 32 "The capital of France is" /path/to/Qwen3-0.6B-Q8_0.gguf
```

## Machines

There is one branch, `main`, and one build. What it finds when it starts decides what it does
([D87](docs/decisions.md#d87)):

| What it finds | What it takes |
|---|---|
| AVX | The kernels the engine was written with, on private forms of the weights (`src/qdot.s`) |
| AVX2, or AVX2 with AVX-VNNI | Kernels of 256 bits on the weights in the order of the file (`src/kfile.inc`) |
| AVX-512 with VNNI | Kernels of 512 bits (`src/zk_zen4.s`, [D101](docs/decisions.md#d101)) |
| Memory of 1.5 times the weights or more, and a use for it | A private copy of every matrix, each half on the memory node that reads it |
| Less memory | The expert stacks, nine tenths of the bytes, stay in the mapped file; where even that is tight, the experts a pass has chosen are read ahead |
| Cores, hardware threads, memory nodes, chiplets | One thread per core that is not a low-power core, each on a cpu of its own (`-t` sets the number) |

On this model every choice of kernels computes the same products, bit for bit (test T-ISA;
the exceptions, which it does not meet, and what was not compared are in
[docs/usage.md](docs/usage.md#the-machine) and
[docs/testing.md](docs/testing.md)). The machines, each with its record:

| Machine | State |
|---|---|
| [HP ProLiant DL360p Gen8](docs/machines/dl360p.md): 2 x Xeon E5-2697 v2, 128 GB on two nodes | The engine was written, tuned and measured here, and runs as a service |
| [A shared server](docs/machines/ryzen7950x.md): Ryzen 9 7950X, 64 GB | The AVX-512 kernels were written here, and made faster once more ([D111](docs/decisions.md#d111)): prompts 1.4 to 1.5 times as fast as with AVX2. The short JSON answers of its service, which repeat, come in one pass with the prompt ([D112](docs/decisions.md#d112)) and are written at 235 tokens a second in a run of its requests of 2026-12-28 ([D125](docs/decisions.md#d125)); one that comes alone between long answers at 35, a long text at 34 to 55 |
| [A laptop](docs/machines/laptop.md): Core Ultra 5 225H, 32 GB, Arc 130T | Runs with AVX-VNNI; also has `gpu/q4g`, a program of its own for prompt batches on the integrated GPU |
| [MacBook Pro 13-inch 2019](docs/machines/mbp2019.md): Core i5-8279U, 8 GB, macOS 10.14 | `make inferasm-macos` builds a static Mach-O program on Linux. It has not run on the MacBook yet. [`deploy/mbp2019/`](deploy/mbp2019/README.md) makes an installer for a chat there with a small model on llama.cpp |

**AArch64.** `make inferasm-a64` builds the engine for 64-bit ARM processors (ARMv8.2 with the
dot product), from `a64/`: everything the Linux build does, with the bits of the x86 engine.
The kernels are written by hand; a program makes the rest from `src/`
([D117](docs/decisions.md#d117)). On two Neoverse-N1 cores its checks without a
model pass, and Qwen3.5 with 2 and 9 billion weights gives the bytes of the x86 engine: about 10 and 3 tokens a second. The smaller one
reads a prompt at 29 to 31 ([D134](docs/decisions.md#d134)), about 0.9 of the speed of llama.cpp there.
Qwen4-35B-A3B, which does not fit into the 12 GB there, gives those bytes too, read from the disk at up to half a token a second.
Record: [docs/arm64.md](docs/arm64.md).

## Tests

Every kernel and every layer was compared with an independent reference before other code was
built on it: gguf-py for the file format and the dequantizers, NumPy for the products and
functions, llama.cpp for the tokenizer, for the intermediate vectors of all 40 blocks and for
the logits.

```bash
make check-nomodel
```

runs the forty checks that need no model: command lines, damaged and hostile model
files, kernels, tokenizer, the second forward pass and its text, the server with a stub in the place of the
model, the threads on a crowded machine, the installer, the macOS build through a stand-in for its kernel.

```bash
make check
```

runs those and then the ones with the model: every choice of kernels, the tokenizer and the
forward pass against llama.cpp, batches against single tokens, two sequences in one pass,
speculative against plain decoding, the server with malformed and hostile requests, and
decisions against the logits of the forward pass. It wants the paths of the model and of a
llama.cpp build in `local.mk` ([`local.mk.example`](local.mk.example)) and `make refs` once.

Both need Python 3 with NumPy, gguf-py and jinja2, and `llvm-objdump`; `make check` also needs `g++`
and, the first time, the network for jinja2. `make check-a64` checks the
AArch64 port and is not part of them. [docs/testing.md](docs/testing.md) lists every test with
what it proves.

## Status and limits

The engine does what it was built for and runs as a service on its server. The checks with the
model have passed there on 2026-12-28 with the build that has decisions and embeddings, which
the service runs since that day ([D109](docs/decisions.md#d109)). They ran with the model files
named under [Quick start](#quick-start). Since 2026-12-29 the checks there have
the third version of that model in 8 bits, 61 GB of files, and leave its experts
in the file; the service has the same version in 4 bits since 2026-12-30 ([D145](docs/decisions.md#d145)); every check that loads the 8-bit files has passed, though not in one run of `make check`
([D121](docs/decisions.md#d121),
[docs/machines/dl360p.md](docs/machines/dl360p.md#the-served-model-since-2026-12-30)). The
speeds under [Results](#results) are of builds up to 2026-12-20.

What to know before using it:

- One model a process, two chat requests at a time, on the loopback interface, without
  authentication of its own.
- The context ends at 262,144 tokens. A prompt of 252,147 took 49 minutes to read on the
  server, and the answer found what was hidden in it ([D100](docs/decisions.md#d100)).
- Not implemented: `n`, `logprobs`, images. A JSON schema makes the answer a JSON object, but
  the schema is not enforced.
- Of other models, Qwen2.5 0.5B and 1.5B, Llama 3.2 1B and 3B, Qwen3 0.6B and 4B, SmolLM3 3B,
  Granite 3.1 2B and 1B-A400M, Granite 4.2 3B, DeepSeek-R1-Distill-Qwen 1.5B, a mixture of four Qwen3 0.6B, and Karar-4B were compared with llama.cpp.
  With these the server answers one request at a time. It has tools for the templates of Qwen2.5, Qwen3, Qwen3.5
  to 3.8, Qwen3-Coder, Llama 3.1 and 3.2, Granite 4, and those of Mistral's since Nemo that write them, only; a grammar holds the calls to the tools of the request ([D129](docs/decisions.md#d129), [D130](docs/decisions.md#d130), [D131](docs/decisions.md#d131), [D132](docs/decisions.md#d132), [D133](docs/decisions.md#d133), [D137](docs/decisions.md#d137)). It knows the chat
  templates of 517 published kinds, Qwen2.5's, Qwen3's, Qwen3.5's, Llama 3's, SmolLM3's, Granite's, those of DeepSeek-R1's distillations, Mistral's, Vicuna's and Zephyr's among them,
  and refuses a file with another ([D113](docs/decisions.md#d113), [D124](docs/decisions.md#d124), [D126](docs/decisions.md#d126), [D135](docs/decisions.md#d135), [D136](docs/decisions.md#d136), [D139](docs/decisions.md#d139), [D143](docs/decisions.md#d143)). Files with the tokenizer SPM, those of Mistral 7B, Mixtral, TinyLlama and Yi among them,
  are read too ([D140](docs/decisions.md#d140)). The speed of the models above, beside
  that of llama.cpp: [docs/performance.md](docs/performance.md#other-models).
- A `qwen4exp` file with other sizes than the engine
  is built for is refused when it is loaded.
- Embeddings: one request at a time. For 25 texts
  the vectors were those of llama.cpp to a cosine of 0.9999997 at least with float weights and
  0.99898 with Q8_0.

All limits: [docs/usage.md](docs/usage.md#limits). Milestones and what is open:
[docs/plan.md](docs/plan.md).

## Repository layout

| Path | What is there |
|---|---|
| `src/` | The engine: 54 assembly files and what they include |
| `a64/` | The AArch64 port, its files named as those of `src/` they follow |
| `gpu/` | `q4g`, a program of its own for an integrated GPU (`make q4g`); `gpu/first/` is the record of an earlier design |
| `tests/` | The checks, the reference tool for llama.cpp, the benchmarks |
| `tools/` | Converting weights to Q8_0, token lists for the draft head, measuring memory speed and decisions, replaying saved requests, drawing the figures |
| `data/` | The token lists for the draft head (`-F`) with the prompts one was made from, and labelled texts for measuring decisions |
| `deploy/` | The installer of the service, the files of the development server, the installer for the MacBook |
| `docs/` | The documentation and its figures |

The [code map](docs/agent-engineering.md#code-map) says what every source file owns.

## Documentation

| Read this | To learn |
|---|---|
| [docs/usage.md](docs/usage.md) | Commands, options, routes, limits |
| [docs/architecture.md](docs/architecture.md) | How a request becomes tokens: modules, data flow, threads, state, speculative decoding |
| [docs/model.md](docs/model.md) | What the model computes, block by block, in plain words |
| [docs/hardware.md](docs/hardware.md) | The target processor, what was taken into account for it, and what the program chooses on another machine |
| [docs/performance.md](docs/performance.md) | Where the time goes, what made it faster, what did not, and the limit |
| [docs/testing.md](docs/testing.md) | How correctness is established against llama.cpp |
| [docs/machines/](docs/machines/) | The machines the engine was built for or has run on, one record each |
| [docs/arm64.md](docs/arm64.md) | The AArch64 port: plan, conventions, milestones, what is checked |
| [SPEC.md](SPEC.md) | The exact forward pass, section by section |
| [docs/decisions.md](docs/decisions.md) | Every decision with its reason and its measurement (D1 to D145) |
| [docs/plan.md](docs/plan.md) | Milestones, measured results, open items |
| [docs/standards.md](docs/standards.md) | The six engineering rules of the code |
| [docs/agent-engineering.md](docs/agent-engineering.md) | The map for work on the code: code map, test identities, environment, workflow |

[docs/README.md](docs/README.md) is the full index.

## How it was built

The engine was written with [Claude Code](https://claude.com/claude-code), working with me,
from 2026-12-07 on. In the first two days: a specification read from llama.cpp's
implementation of the architecture, then each layer checked against llama.cpp's own
intermediate results. In the two weeks after them: the speed work, one measured step at a
time. Then the other machines, and since 2026-12-27 other models, decisions and embeddings.
The decisions along the way, including the ones that were measured and rejected, are in
[docs/decisions.md](docs/decisions.md).

Thanks to the [llama.cpp](https://github.com/ggml-org/llama.cpp) project, whose code is the
reference this engine was checked against, and whose GGUF format it reads.

## License

[MIT](LICENSE), copyright 2026 Adil Hüsrev Tepe. The license covers the code and the
documents of this repository; the model file the engine reads is not part of it and has its
own terms.
