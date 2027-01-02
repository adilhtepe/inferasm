<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/img/logo/logo-dark.svg">
  <img src="docs/img/logo/logo-light.svg" alt="inferasm: a chip with pins for legs" height="128">
</picture>

**English** · [Türkçe](README.tr.md) · [Web page](https://adilhtepe.github.io/inferasm/)

# inferasm

**A server for open language models, written entirely in x86-64 assembly: no libraries, no
libc, one static binary of 1059 KB.**

inferasm runs language models, decision models and embedding models from GGUF files on the
processor alone, and serves them through an OpenAI-compatible API. It reads eleven
architectures, from Qwen3 with 0.6 billion parameters to Qwen4-35B-A3B, a mixture of experts
with 35 billion parameters. One build fits itself to every x86-64 Linux machine with AVX and
F16C, and a port runs on 64-bit ARM.

- **Many models.** Llama, Qwen, Mistral, SmolLM3, Granite and the distillations of
  DeepSeek-R1, with experts and without. [Models](#models) says which, and what each was
  checked against.
- **Chat.** `/v1/chat/completions` with streaming, tool calls and JSON answers that are held to
  their schema, reasoning on request, `logprobs` and the usual sampling parameters. The server
  knows 667 published chat templates and writes the prompt of each itself; any other one it runs.
- **Decisions.** A text, a question and its options in; a probability for every option out,
  from one reading of the prompt and without generating text.
- **Embeddings** with a model trained for them, Qwen3-Embedding-0.6B: whole or shortened
  vectors, of texts or token ids; an instruction that many texts share is read once.
- **Kept conversations.** A request that continues an earlier conversation pays only for its
  new tokens.
- **One build for many machines.** The program finds the processor, the cores and the memory
  when it starts, and takes the kernels that fit, from AVX up to AVX-512.
- **More for Qwen4-35B-A3B**, which has a forward pass of its own: speculative decoding whose
  text is exactly that of plain decoding, LoRA adapters in GGUF form, up to eight at once, four
  requests at a time, a context of 262,144 tokens, and conversations that outlive a restart.

Until 2026-12-28 the program was named q4asm ([D107](docs/decisions.md#d107)). Records of
before that day keep the old name, and what an installation or a file gave the program under
it is still taken ([docs/usage.md](docs/usage.md)).

**On this page:** [Models](#models) · [Quick start](#quick-start) · [Results](#results) ·
[How it works](#how-it-works) · [Machines](#machines) · [Tests](#tests) ·
[Status and limits](#status-and-limits) · [Where it comes from](#where-it-comes-from) ·
[Repository layout](#repository-layout) · [Documentation](#documentation)

## Models

What decides is the architecture a GGUF file names in `general.architecture`. The last column
names the files that were compared with llama.cpp, at their tokens and logits, their generated
text or their vectors:

| Models | Architecture | Compared with llama.cpp |
|---|---|---|
| Qwen4-35B-A3B | `qwen4exp` | The model itself: tokenizer, all 40 blocks, logits |
| Qwen2.5, Qwen3 | `qwen2`, `qwen3` | Qwen2.5 0.5B and 1.5B, Qwen3 0.6B and 4B |
| Qwen3.5, and the models for decisions made from it | `qwen35` | Karar-4B |
| Llama 3 to 3.3 | `llama` | Llama 3.2 1B and 3B |
| The distillations of DeepSeek-R1 | `qwen2`, `qwen3`, `llama` | DeepSeek-R1-Distill-Qwen 1.5B |
| SmolLM3 | `smollm3` | SmolLM3 3B |
| SmolLM2, Falcon 3, Seed-Coder | `llama` | SmolLM2 135M |
| Granite 3 and 4 | `granite`, `granitemoe` | Granite 3.1 2B and 1B-A400M, Granite 4.2 3B |
| Qwen2 and Qwen3 with experts | `qwen2moe`, `qwen3moe` | A mixture of four Qwen3 0.6B |
| Mistral 7B, Mixtral, Nemo, Small 3 to 3.2, Magistral, Devstral; TinyLlama, Yi | `llama` | No file with its own weights yet |
| Ministral 3, Devstral Small 2 | `mistral3` | No file with its own weights yet |
| Qwen3-Embedding | `qwen3` | Qwen3-Embedding-0.6B |

Where no file is named, the pass was checked on small models with random weights, and the
tokenizer and the chat template on those of published files. By their published sizes Llama 3
to 3.3 up to 70B, Qwen2.5 up to 72B and Qwen3 up to 32B are within the limits of the program;
above 9 billion parameters only Qwen4-35B-A3B has been run. A `qwen4exp` file with other sizes
than those of Qwen4-35B-A3B is refused when it is loaded.

Qwen4-35B-A3B has a forward pass written for it alone. Every other model runs in a second pass
that reads its sizes from the file, so the two do not offer the same:

| | Qwen4-35B-A3B | Every other model |
|---|---|---|
| Context | 262,144 tokens | That of the file, at most 32,768 tokens |
| Chat requests | Four at a time, more in a queue | One at a time, more in a queue |
| Speculative decoding, LoRA adapters | Yes | No |
| Kept conversations | In memory, and with `-k` in a file | In memory |
| Tools | Yes | With the templates named below |
| Reasoning on request | Yes | Where the model's template has it |
| Decisions | Yes | Yes |
| Embeddings | No | With a model trained for them |

**Chat templates.** The server knows 667 published ones and writes their prompts itself: those
of Qwen2.5, Qwen3, Qwen3.5, Llama 3, SmolLM3, Granite, DeepSeek-R1's distillations, Mistral,
QwQ, MiniCPM5, Vicuna and Zephyr are among them ([D113](docs/decisions.md#d113), [D143](docs/decisions.md#d143), [D146](docs/decisions.md#d146), [D153](docs/decisions.md#d153)).
Any other template is run by an interpreter for Jinja, written in assembly like the rest
([D154](docs/decisions.md#d154)). The prompts were compared with those that jinja2 makes of
the same templates, for the known ones and for 276 others that were found published; most of
these models were not run.

**Tools** work with 255 of the known templates: those of Qwen2.5, Qwen3, Qwen3.5 to 3.8,
Qwen3-Coder, Llama 3.1 and 3.2, Granite 4, Mistral Nemo, Small 2409 and 3.2, Ministral 3,
Magistral and Devstral, and 60 others, such as those of QwQ, MiMo, MiniCPM5 and Nanbeige. They
work with an interpreted template, too, if it writes its calls in a form the server reads, or in a
channel, as llm-jp's models do ([D160](docs/decisions.md#d160)): with 157 of those 276. A grammar
holds the calls to the tools of the request, and the arguments to the JSON schema of the tool
([D162](docs/decisions.md#d162), [D163](docs/decisions.md#d163)); a tool whose schema cannot be
kept to is held to its names and types, and the server says so on stderr
([D129](docs/decisions.md#d129) to [D133](docs/decisions.md#d133),
[D137](docs/decisions.md#d137), [D147](docs/decisions.md#d147), [D149](docs/decisions.md#d149),
[D151](docs/decisions.md#d151), [D152](docs/decisions.md#d152), [D154](docs/decisions.md#d154)).
[docs/usage.md](docs/usage.md#with-another-model) has every form, the tokenizers and the limits.

## Quick start

**You need** Linux on x86-64 with AVX and F16C, GNU binutils (`as`, `ld`, `size`), `make` and
`awk`, and a model as a GGUF file of one of the [architectures above](#models). A small one,
such as Qwen3 0.6B, is enough to try it.

Build it:

```bash
make
```

See what it finds on your machine, and what it takes from that:

```bash
./inferasm env
```

Start the server with a model:

```bash
./inferasm serve 8189 /path/to/Qwen3-0.6B-Q8_0.gguf
```

Ask it something:

```bash
curl -s http://127.0.0.1:8189/v1/chat/completions -H 'Content-Type: application/json' -d '{
  "messages": [{"role": "user", "content": "Explain what a cache line is in two sentences."}],
  "max_tokens": 120
}'
```

Any OpenAI client works with it in the same way. The server listens on 127.0.0.1 only. Options
stand before the command, as in `./inferasm -t 8 serve ...`; [docs/usage.md](docs/usage.md) has
all of them, with the entry for an agent framework.

### The large model

A split model is given as all of its files, in order. The pass for Qwen4-35B-A3B was built and
measured with the two splits of `Qwen4-35B-A3B-Uncensored-Heretic-UD-Q4_K_XL`, 36 GB together:

```bash
./inferasm -s auto serve 8189 /path/to/model-00001-of-00002.gguf /path/to/model-00002-of-00002.gguf
```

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

Every model the server chats with answers them ([D108](docs/decisions.md#d108),
[D120](docs/decisions.md#d120)), best one trained for it: Karar-4B, 2.7 GB, is as good as the
35B model on the invented test texts ([D123](docs/decisions.md#d123)). The probabilities are the
model's own and not calibrated: for decisions that matter, choose a threshold on labelled texts
of your own ([docs/usage.md](docs/usage.md#decisions)).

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

### On the command line

`gen` writes text without a server, the most likely token every time and without a chat
template:

```bash
./inferasm gen 32 "The capital of France is" /path/to/Qwen3-0.6B-Q8_0.gguf
```

### As a service

`deploy/install` fits a systemd user service to the machine and the model. `plan` shows every
choice with its reason and changes nothing; `apply` in its place installs it
([docs/usage.md](docs/usage.md#as-a-service)).

```bash
./deploy/install plan --model /path/to/model-00001-of-00002.gguf
```

## Results

Speed depends on the model and the machine. The comparisons with llama.cpp in this section are
from the first server, 2 x Xeon E5-2697 v2 (24 cores, AVX without AVX2) with 128 GB of
DDR3-1600; what other machines gave is under [Machines](#machines).

### Small models

Both servers with the same file, 24 threads, one slot and temperature 0, a prompt of 983 or 987
tokens and an answer of 96, the median of three requests (2026-12-28,
[D115](docs/decisions.md#d115)):

| Tokens per second, prompt / answer | llama.cpp server | inferasm |
|---|---|---|
| Qwen3 0.6B, F16 | 434 / 29.0 | 506 / 51.6 |
| Qwen2.5 0.5B, F16 | 616 / 40.1 | 666 / 62.9 |
| Qwen2.5 0.5B, Q4_K_M | 285 / 26.3 | 762 / 110 |
| Llama 3.2 1B, F16 | 260 / 19.5 | 258 / 31.3 |
| Llama 3.2 1B, Q4_K_M | 284 / 38.9 | 332 / 88.2 |

The same with 12 threads, and a longer prompt:
[docs/performance.md](docs/performance.md#other-models).

### Qwen4-35B-A3B

On this two-socket Xeon server from 2013 the engine generated text 1.4 to 2 times as fast as
llama.cpp with the same model file, measured back to back on 2026-12-07, with the same quality
of text, and it has become faster since. The table: 24 threads, temperature 0, through the HTTP
endpoint.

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
- **The inferasm columns ran with three options** the quick start leaves out: Qwen's
  updated draft block, a file of its own (`-M`), the token list `data/draft-ids.txt` (`-F`),
  and the model's lookup tables in memory (`-P`). Without them the drafts are right less
  often, and new text can wait for the disk ([docs/usage.md](docs/usage.md)).
- **`-s auto`** lets the drafting thresholds follow the text
  ([D81](docs/decisions.md#d81)). A later rule, `-s gain`, weighs what a draft costs against
  how often such drafts are right: new code another 6% faster
  ([D84](docs/decisions.md#d84)). On eight fixed prompts a draft block trained on this machine
  added 5 to 7% on code and 7 to 8% on Turkish over the downloaded one; on eight longer ones
  code was level ([D85](docs/decisions.md#d85)). On the Ryzen 9 7950X it made fourteen Turkish
  requests 9% faster, with the same text (36.2 tokens a second against 33.2,
  [the record](docs/machines/ryzen7950x.md#the-eighth-time-2026-12-30-d141)). Its weights are
  not in this repository. The table is without both.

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

**Several requests at a time.** Up to four requests share the passes, and each gets the text it
gets alone ([D165](docs/decisions.md#d165)). On the Ryzen 9 7950X eight answers of 200 tokens came
at 35 tokens a second one after the other, at 46 with two at a time and at 57 with four; each of
the four then has half the speed it has alone. Long contexts were not measured. `-R` sets a lower
number, which saves memory.

**Fewer experts, on request.** Every token takes 8 of the 256 experts in each block. With
`-e 6 -E 8` it computes the six heaviest of them, and the Ryzen 9 7950X wrote 12% more tokens a
second; with `-e 4 -E 8` it was 17%. This changes the text, so it is off unless asked for. Of 210
questions no fewer were answered right than with all eight, which does not rule out a loss of
two or three points. Of 42 short commands two went wrong that all eight experts follow: asked to
"Say the word yes.", six experts refuse. Long conversations, program text and calls of tools were
not judged
([D155](docs/decisions.md#d155), [D158](docs/decisions.md#d158)).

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

## How it works

**One program from the socket to the memory bus.** It is 78,000 lines of GNU assembler that
talk to Linux through system calls only. `http.s` reads the request, `json.s` parses it,
`chat.s` renders the chat template and handles tools and sampling, a forward pass computes the
tokens, `qdot.s` and `blas.s` are the kernels, and `thread.s` is the thread pool.
[docs/architecture.md](docs/architecture.md) walks through all of it. The figure shows the way
of a request to Qwen4-35B-A3B on the first server:

![From a chat request to the two processor sockets](docs/img/overview.svg)

**Two forward passes** over the same kernels and the same thread pool. The general one,
`zzdense.s`, reads every size from the file and computes ten architectures; one that differs
from the others only in what a flag says already is one line of a table
([Other models](docs/architecture.md#other-models), [D106](docs/decisions.md#d106),
[D119](docs/decisions.md#d119)). The other, `model.s`, is written for Qwen4-35B-A3B and has its
sizes as constants, which is part of its speed.

**The large model.** Forty blocks. Each keeps four residual streams, blends them into one input,
runs an attention half (linear attention with a fixed-size state in 30 blocks, full attention
in 10) and a feed-forward half in which a router picks 8 of 256 experts. A 41st block is a
draft head that guesses the token after the next one. [docs/model.md](docs/model.md) explains
it in plain words; [SPEC.md](SPEC.md) is the exact mathematics, read from the llama.cpp
reference code.

![One block of the model](docs/img/block.svg)

**Fitted to the processor.** The first one, the Xeon E5-2697 v2, has AVX and F16C but no AVX2: floats are 8
wide, integers 16 bytes wide, there is no fused multiply-add and no gather. It has two sockets
with their own memory channels, an L2 cache of 512 sets, a prefetcher that stops at every page
and another that couples cache lines in pairs. Each of these facts shaped a part of the
engine; [docs/hardware.md](docs/hardware.md) goes through them one by one. Newer processors get
wider kernels, chosen when the program starts ([Machines](#machines)).

![How a matrix is placed and read on the two sockets](docs/img/numa.svg)

**Several tokens for one read of the weights**, with Qwen4-35B-A3B. Since the memory bus is the limit, the way to
more tokens per second is more tokens per pass. After every pass the draft head proposes the
next tokens, up to three, or up to eight with `-s auto` while its drafts are mostly right. The
following pass verifies them together with the real token, and every correct draft is a token
that cost no read of its own. When the model repeats text that is already in its context, up
to 15 drafts are verified in one pass. A short answer the server has given before, such as
the JSON object of a decision, is offered whole and takes one pass
([D112](docs/decisions.md#d112)); of several the server takes one that it gave behind a prompt
with the same beginning ([D141](docs/decisions.md#d141)). Or it takes none of its own: it is verified in the last batch of
its prompt ([D114](docs/decisions.md#d114)), which also keeps the state behind the prompt, so
that a wrong guess costs a short pass and not the prompt's last batch again
([D116](docs/decisions.md#d116)). Of two JSON answers that part only at the end, one such
batch brings either ([D122](docs/decisions.md#d122)), and the prompt's batches are cut so that the
answer has room in the last one ([D125](docs/decisions.md#d125)). The model's own choice decides at every position.

![Speculative decoding](docs/img/speculative.svg)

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
| AVX-512 and a single memory node | The copied weights in pages of 2 MB, as far as the system has such pages ([D193](docs/decisions.md#d193)) |
| Cores, hardware threads, memory nodes, chiplets | One thread per core that is not a low-power core, each on a cpu of its own (`-t` sets the number) |

**One choice is made when it is built.** `make BATCH=256` gives a program that reads prompts in batches
of 256 tokens in place of 128 ([D192](docs/decisions.md#d192)). That is for a machine whose memory holds
its processor back: on the Ryzen 9 7950X prompts of Qwen4-35B-A3B were read 12% faster. On the first
server, where the processor is the limit, larger batches gave 1 to 2%. The text does not change, and it
takes some 300 MB more memory.

Weights that stay in the mapped file can be dropped by the system when another program asks for
memory, and are then read from the disk again. For a machine shared with others `-w` keeps them in
memory ([D159](docs/decisions.md#d159)). It is off unless asked for. While nobody else wants the
memory it changes no speed; what it gives when others do has not been measured.

**Beside other programs.** A thread that waits for its cpu holds up all the others. So the threads
leave their cpus while other programs crowd them ([D144](docs/decisions.md#d144),
[D171](docs/decisions.md#d171)): unasked on a machine with two memory nodes, with
`INFERASM_CPUS=follow` on one that has a single node. On the Ryzen 9 7950X the same requests to
Qwen4-35B-A3B then took 10.9 seconds in place of 35.9 beside a program bound to the cpu of one thread,
and 66.5 in place of 126.5 beside 32 busy loops; with nothing beside it they take as long as before.
The text does not change. On the server with two nodes, kept full by other work, the build with the
later of the two rules read prompts of that model 4% faster than the one before it, and wrote answers
as fast ([the numbers](docs/machines/dl360p.md#the-served-model-before-and-after-d171)).

**In a container, or a service with limits,** the program goes by what it may have and not by what the
machine has. With the time of four cpus (`docker run --cpus=4`) it starts four threads, and they leave
crowded cpus unasked. With a small model on the first server that was 1.1 to 3.7 times as fast as a
thread for every core, most where the time was shortest ([D187](docs/decisions.md#d187)). Where the
memory it may have (`docker run --memory=16g`) is too little for a copy of all weights, most of them
stay in the file; before, the system could end the program while it copied
([D188](docs/decisions.md#d188)). As the first process of a container it ends when it is told to
([D189](docs/decisions.md#d189)). All this was tried with the limits and namespaces of Linux, not with
Docker itself, and only version 2 of the control groups is read
([docs/usage.md](docs/usage.md#the-machine)).

With Qwen4-35B-A3B every choice of kernels computes the same products, bit for bit (test T-ISA;
the exceptions, which that model does not meet, and what was not compared are in
[docs/usage.md](docs/usage.md#the-machine) and
[docs/testing.md](docs/testing.md)). The machines, each with its record:

| Machine | State |
|---|---|
| [HP ProLiant DL360p Gen8](docs/machines/dl360p.md): 2 x Xeon E5-2697 v2, 128 GB on two nodes | The engine was begun, tuned and measured here, and runs as a service |
| [A shared server](docs/machines/ryzen7950x.md): Ryzen 9 7950X, 64 GB | The AVX-512 kernels were written here, and made faster once more ([D111](docs/decisions.md#d111)): prompts 1.4 to 1.5 times as fast as with AVX2. Its memory is the limit, so a build with larger batches (`make BATCH=256`, [D192](docs/decisions.md#d192)) reads prompts 12% faster, and large pages for the copied weights write 2% more ([D193](docs/decisions.md#d193)). The short JSON answers of its service, which repeat, come in one pass with the prompt ([D112](docs/decisions.md#d112)) and are written at 235 tokens a second in a run of its requests of 2026-12-28 ([D125](docs/decisions.md#d125)); one that comes alone between long answers at 62 ([D141](docs/decisions.md#d141)), a long text at 34 to 55. Since 2026-12-30 the service keeps eight conversations (`-c 8`), with which such a lone short request took 1.3 s in place of 5.1, and drafts with the block of [D85](docs/decisions.md#d85). Since 2027-01-01 it takes four requests at a time, and its threads leave crowded cpus |
| [A laptop](docs/machines/laptop.md): Core Ultra 5 225H, 32 GB, Arc 130T | Runs with AVX-VNNI; also has `gpu/q4g`, a program of its own for prompt batches on the integrated GPU |
| [MacBook Pro 13-inch 2019](docs/machines/mbp2019.md): Core i5-8279U, 8 GB, macOS 10.14 | `make inferasm-macos` builds a static Mach-O program on Linux. It has not run on the MacBook yet. [`deploy/mbp2019/`](deploy/mbp2019/README.md) makes an installer for a chat there with a small model on llama.cpp |

**AArch64.** `make inferasm-a64` builds the engine for 64-bit ARM processors (ARMv8.2 with the
dot product), from `a64/`: everything the Linux build does, with the bits of the x86 engine.
The kernels are written by hand; a program makes the rest from `src/`
([D117](docs/decisions.md#d117)). On two Neoverse-N1 cores its checks without a model pass, the newest
of 2027-01-01 among them; one that locks memory found none to spare there, and the groups of the
server's check pass one at a time, not side by side. There
Qwen3.5 with 2 and 9 billion weights gives the bytes of the x86 engine: about 10 and 3 tokens a
second. The smaller one reads a prompt at 29 to 31 ([D134](docs/decisions.md#d134)), about 0.9 of
the speed of llama.cpp there. Qwen4-35B-A3B, which does not fit into the 12 GB there, gives those
bytes too, read from the disk at up to half a token a second. Of the checks with it only
T-SRV has not run there as a whole: its long texts need an ARM machine that holds the model in memory.
Its cases were asked in two parts. With the two smaller models 116 and 117 of 119 pass, and in the
others the x86 engine gives the same wrong answers. The five that only the server of the large model
has, among them four requests at the same time and conversations that outlive a restart, all pass
with short texts, with the answers of the x86 engine.
Record: [docs/arm64.md](docs/arm64.md).

## Tests

Every kernel and every layer was compared with an independent reference before other code was
built on it: gguf-py for the file format and the dequantizers, NumPy for the products and
functions, llama.cpp for the tokenizer, for the intermediate vectors of all 40 blocks and for
the logits.

```bash
make check-nomodel
```

runs the 60 checks that need no model: command lines, damaged and hostile model files, kernels,
tokenizer, the sampler, the JSON reader and answers held to a schema, the second forward pass and
its text, chat templates and tools against jinja2, the server with a stub in the place of the
model, clients that send nothing or go on sending, the thread pool, also on a crowded machine, what
the program chooses on machines that are not there, its end as the first process of a container, the installer, the macOS build through a
stand-in for its kernel, which registers each routine changes, and the text of the AArch64 port, which
needs no ARM machine for that.

```bash
make check
```

runs those and then the ones with the model: every choice of kernels, the tokenizer and the
forward pass against llama.cpp, batches against single tokens, two and four sequences in one pass,
speculative against plain decoding, the server with malformed and hostile requests, and
decisions against the logits of the forward pass. It wants the paths of the model and of a
llama.cpp build in `local.mk` ([`local.mk.example`](local.mk.example)) and `make refs` once.

Both need Python 3 with NumPy, gguf-py and jinja2, and `llvm-objdump`; `make check` also needs `g++`
and, the first time, the network for jinja2. `make check-a64` runs the
AArch64 port on an ARM machine and is not part of them. [docs/testing.md](docs/testing.md) lists every test with
what it proves.

## Status and limits

The engine runs as a service on two servers, with Qwen4-35B-A3B on both. The checks with that
model passed on the first of them on 2026-12-28 with the model files named under
[The large model](#the-large-model) ([D109](docs/decisions.md#d109)). Since 2026-12-29 they have
the third version of the model in 8 bits, 61 GB of files, with the experts left in the file; every
check that loads those has passed, though not in one run of `make check`
([D121](docs/decisions.md#d121)). The service has the same version in 4 bits since 2026-12-30
([D145](docs/decisions.md#d145),
[docs/machines/dl360p.md](docs/machines/dl360p.md#the-served-model-since-2026-12-30)), and the build it
runs since 2027-01-01 passed seven checks with that model before it went in, and two more after. On the
second server the build its service runs since 2027-01-02, with prompt batches of 256, passed eight
checks with the model before it went in ([D192](docs/decisions.md#d192)); the three against llama.cpp
did not run there ([the record](docs/machines/ryzen7950x.md)). The other
models came between 2026-12-27 and 2026-12-31; [Models](#models) says what each was compared
with. The speeds of the large model on the first server under [Results](#results) are of builds up
to 2026-12-20.

What to know before using it:

- One model a process, on the loopback interface, without authentication of its own. Four chat
  requests at a time with Qwen4-35B-A3B, one with every other model.
- The context ends at 262,144 tokens with Qwen4-35B-A3B and at 32,768 at most with the others. A
  prompt of 252,147 took the large model 49 minutes to read on the first server, and the answer
  found what was hidden in it ([D100](docs/decisions.md#d100)).
- Not implemented: `n`, images. An answer is held to its JSON schema
  ([D161](docs/decisions.md#d161)), but not to `pattern`, `format` and a few other words of one
  ([usage.md](docs/usage.md#limits)).
- A file with an architecture the program does not know, or a chat template it cannot read, is
  refused when it starts, with a message that says so.
- A client that sends nothing, or only a part of its request, holds nobody up
  ([D190](docs/decisions.md#d190)). One that does not read its answer can, for up to 30 s.
- Embeddings: one request at a time. For 25 texts the vectors were those of llama.cpp to a cosine
  of 0.9999997 at least with float weights and 0.99898 with Q8_0.

All limits: [docs/usage.md](docs/usage.md#limits). Milestones and what is open:
[docs/plan.md](docs/plan.md).

## Where it comes from

It began with one server and one model. As the owner of an HP ProLiant DL360p Gen8 I wanted an
engine written for exactly that hardware and for Qwen4-35B-A3B, in assembly from the first
instruction to the last, fast above all, with an endpoint that an agent framework can connect
to, and without giving up quality ([D7](docs/decisions.md#d7)). Such an engine may assume
everything: the shapes of the matrices, the number of cores, which half of which matrix lies on
which socket.

It has become general since. From 2026-12-24 on one build fits itself to the machine it starts
on ([D87](docs/decisions.md#d87)), and from 2026-12-27 on a second forward pass takes other
models ([D106](docs/decisions.md#d106)); chat, decisions and embeddings with them followed. The
kernels and the thread pool written for the first server serve all of them, and the first
model's own path through the code stayed as it was measured.

## Repository layout

| Path | What is there |
|---|---|
| `src/` | The engine: 71 assembly files and what they include |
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
| [docs/model.md](docs/model.md) | What Qwen4-35B-A3B computes, block by block, in plain words |
| [docs/hardware.md](docs/hardware.md) | The processor the engine was first written for, what was taken into account for it, and what the program chooses on another machine |
| [docs/performance.md](docs/performance.md) | Where the time goes, what made it faster, what did not, and the limit |
| [docs/testing.md](docs/testing.md) | How correctness is established against llama.cpp |
| [docs/machines/](docs/machines/) | The machines the engine was built for or has run on, one record each |
| [docs/arm64.md](docs/arm64.md) | The AArch64 port: plan, conventions, milestones, what is checked |
| [SPEC.md](SPEC.md) | The exact forward pass of Qwen4-35B-A3B, section by section |
| [docs/decisions.md](docs/decisions.md) | Every decision with its reason and its measurement (D1 to D193) |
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
documents of this repository; the model files the engine reads are not part of it and have their
own terms.
