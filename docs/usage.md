# Using inferasm

Build: `make` in the directory of the Makefile (needs GNU `as` and `ld` only). The checks
need two paths, see [testing.md](testing.md#what-the-suite-needs).

`make BATCH=256` builds a program that reads prompts in batches of 256 tokens, not 128 ([D192](decisions.md#d192)). That is for a machine
whose memory holds its processor back, as the Ryzen 9 7950X: there a long prompt takes 11% less time with Qwen4-35B-A3B. On the
first server, where the processor is the limit, larger batches gave 1 to 2% the last time, so the default stays. The texts are the same. It
takes some 300 MB more, and where this page names 128 tokens as the most of a batch, it is 256 with that program. `BATCH := 256` in `local.mk` keeps the
choice, for the checks too. The AArch64 build has 128 only.

Until 2026-12-28 the program was named q4asm ([D107](decisions.md#d107)). What a user or a
file gave it under that name it still takes: the variables of the environment
([below](#which-build-it-is)), the key of a draft block's table ([`-M`](#options-before-the-command-in-this-order)), an
overlay of converted matrices, and an installed service ([As a service](#as-a-service)).

The program finds the machine when it starts and takes the kernels, the threads and the
form of the weights that fit it; see [The machine](#the-machine) below.

For macOS 10.14: `make inferasm-macos` (on Linux), then
[machines/mbp2019.md](machines/mbp2019.md#on-the-macbook).

Model files: the two splits of Qwen4-35B-A3B-Uncensored-Heretic-UD-Q4_K_XL, given on every
command line as `<split 1> <split 2>`.

## The machine

    ./inferasm env

prints what the program found and what it takes from it. It takes no options: `env` must
be the first word. On a laptop with a Core Ultra 5
225H:

    processor: AVX2 and AVX-VNNI
    kernels:   vnni (kfile.inc)
    memory:    31574 MiB
    weights:   decided when a model is loaded, by its size
    nodes:     1
    threads:   12
    cpus:      0 1 2 3 4 5 6 7 8 9 10 11 12 13
    build:     0123456789abcdef

The development server has AVX, two nodes and 128 GB. There it prints:

    processor: AVX
    kernels:   avx (qdot.s; kfile.inc for the K blocks if the experts stay in the file)
    memory:    128855 MiB
    weights:   decided when a model is loaded, by its size
    nodes:     2
    threads:   24
    cpus:      0 1 2 3 4 5 6 7 8 9 10 11 24 25 26 27 28 29 30 31 32 33 34 35 | 12 13 14 15 16 17 18 19 20 21 22 23 36 37 38 39 40 41 42 43 44 45 46 47
    build:     0123456789abcdef

which is the order that was fixed in the source before.

| Line | What it is, and what follows |
|---|---|
| `processor` | The highest of AVX, AVX2, AVX2 and AVX-VNNI, AVX2 and AVX-512 with VNNI that the processor and the system support. Without AVX and F16C the program ends with a message |
| `kernels` | The kernels that go with it: `avx` are those of `src/qdot.s`, on Q8_0 rows and K blocks in private forms (where the experts stay in the file, the AVX kernels of `src/kfile.inc` for the K blocks); `avx2` and `vnni` are those of `src/kfile.inc`, on the weights in the order of the file, `avx512` those of `src/zk_zen4.s`, on the same K blocks and on Q8_0 rows with the values of eight blocks in turn. All give the same results, bit for bit, on this model. Two exceptions that it does not meet: a block of an activation with a NaN, an infinity or no value above 4e-37 is multiplied differently by `vpdpbusd`; and a stack of experts in Q8_0 (this model's are K types) is summed in another order when it stays in the file than when it is copied, so its last bits differ between the two. The timers that some commands print count Q8_0 rows in the order of the file as type 8, the rows of `qdot.s` as type 31 |
| `memory`, `weights` | The memory is what Linux tells with `sysinfo` and macOS with `hw.memsize`, and no more than the control group may have (`limit`). When a model is loaded: with memory of 1.5 times the private copy of all weights (34 GiB for the 22.7 GiB of this model) and a use for the copy (the private K forms of the `avx` kernels, or a second memory node), every matrix is copied. Otherwise the expert stacks (20.4 GiB) stay in the mapped file and the copy is 2.3 GiB. With memory below the copy plus 4 GiB, the experts a pass has chosen are also read ahead (`madvise`). With more, and one memory node, the engine looks at every pass whether they are still in memory, and brings them back when another program has pushed them out ([D111](decisions.md#d111)); the user the program runs as has to own the model files or be root, or the system does not tell it (`mincore`) |
| `limit` | Only where a container or a service may have less memory than the machine has (`docker run --memory=16g`, `MemoryMax=16G`): that, and the memory of the machine ([D188](decisions.md#d188)). The least `memory.max` or `memory.high` of the program's control group and of those around it, version 2 of the control groups only. What other programs of the group take is not in it, nor what the conversations of a server take later |
| `nodes` | 1, or 2 when the cpus lie on more than one memory node. With 2, the first half of the threads and of every matrix belongs to the first node |
| `threads` | The default of `-t`: the cores, without the second hardware thread of a core and without low-power cores (the cores of a Core Ultra that have no third-level cache), 48 at most, and no more than the control group has time for |
| `quota` | Only where a container or a service has the time of fewer cpus than that (`docker run --cpus=4`, `CPUQuota=400%`): that time in cpus, rounded up, and the number of threads without it ([D187](decisions.md#d187)). Read from `cpu.max` of the program's control group and of those around it, version 2 of the control groups only. A `-t` that is given stays as it is |
| `cpus` | Thread i runs on the i-th cpu of this list; after a bar, the cpus of the second half of the threads (the second node, or the second chiplet of a Ryzen that has two). Only cpus the process may run on are used (`taskset`, control groups). On macOS threads are not pinned |
| `build` | Which build the program is ([below](#which-build-it-is)) |

**As the first process of a container** ([D189](decisions.md#d189)). `docker stop`, Ctrl-C and a closed terminal end the program with status 143, 130 or 129, also while it loads the model; `docker run --init` is not needed for it. A long call to the system is finished first: the locking of one matrix with `-w`, a part of the file of `-k`. The server
of a language model ends by itself for the first two once it listens, with status 0, and with `-k` writes its conversations first: `docker stop` kills it after 10 seconds unless it is given more (`docker stop -t 600`, `stop_grace_period` of Compose). A closed terminal ends the server without its conversations being written.

**Beside other work** ([D144](decisions.md#d144), [D171](decisions.md#d171)). On Linux and x86-64 with two memory nodes the threads leave the cpus of this list while
other programs keep them waiting there: when one thread waited for a cpu for more than a
quarter of the time, in two looks one behind the other (ten a second at the most, while the engine works), every thread may run on all cpus of its group, and when that was not seen of the main thread for 2 seconds of work (up to 64, when
going back went wrong before) each goes back to its own. Meanwhile threads without work sleep sooner. `INFERASM_CPUS=follow` asks for it with one node or two chiplets too, and where the line `quota` above is there it is so unasked, with a `-t` that is given too (the time the group is held back counts as waiting: held back more than a quarter of it, as two threads with the time of 1.25 cpus or a `-t` well above the quota, they leave their cpus with no other program there; [D187](decisions.md#d187)); on the Ryzen 9 7950X, which has both, it was
in no case slower than bound threads and up to 3.3 times as fast ([the record](machines/ryzen7950x.md#threads-that-leave-their-cpus-2027-01-01)). `INFERASM_CPUS=fixed` keeps every thread on its cpu. The results are the same. Nothing is announced, also not where
the system does not say how long a thread waited (`/proc/<pid>/task/<tid>/schedstat`) or in the macOS build: there `follow` changes nothing.

What the program does not adjust to, and does not announce: with two groups each takes half
the threads whatever its size, so a mask that leaves two cpus of one node and twelve of
the other puts seven threads on the two (give `-t`, or a mask within one node); nodes
after the first share the second half. On a system with more than 256 possible cpus
the cpus are not found: threads are not pinned and their number is the cores of one
package. On a processor without CPUID leaf 0xB every hardware thread counts as a core.
A quota of version 1 of the control groups (`cpu.cfs_quota_us`) is not read: give `-t` there.
Nor is its limit of the memory (`memory.limit_in_bytes`): give `INFERASM_MEM=file` where it does not hold the copy.
Where the system does not tell the memory, it counts as short. `inferasm env` shows each of
these.

### Which build it is

    ./inferasm version
    inferasm build 0123456789abcdef

The 16 digits are the beginning of a SHA-256 over the source files, in the order in which
they are linked, and the options of the link. The same sources give the same digits, on any
machine and in a copy without git; a change of one byte in `src/`, a comment too, gives
others. `make build-id` prints them for a checkout without building it, so
`git checkout <commit>` and `make build-id` tell whether a program is of that commit. The
order of the link follows the locale of the shell that builds, and so do the digits: give
`make build-id` the same one (`LC_ALL=en_US.UTF-8` or `LC_ALL=C`). The versions of `as` and
`ld` are not in them. The two macOS programs print the digits of the Linux build of the
same sources and then `(macOS)`.

`version` takes no options, as `env`, whose last line says the same. The server writes the
line `inferasm: build <digits>` behind the one that says where it listens.

`INFERASM_CPUS=follow` or `fixed` says whether the threads may leave their cpus when other work keeps them
waiting ([The machine](#the-machine)). Any other value is refused. It has no older name.

Three variables of the environment are for tests and measurements. Each is also taken
under its name of before D107, `Q4ASM_ISA`, `Q4ASM_MEM` and `Q4ASM_TEST`; where both names
of one are set, the name of now counts, wherever the two stand, and the other is not read.
What the program says of a variable names it as it is called now, also when it was set
under the old name: `Q4ASM_ISA=sse` ends with `inferasm: INFERASM_ISA must be ...`, and
`env` prints `INFERASM_MEM=file` for `Q4ASM_MEM=file`:

| Variable | Effect |
|---|---|
| `INFERASM_ISA=avx`, `avx2`, `vnni` or `avx512` | The kernels of that level instead of the highest. A level the processor does not have is refused |
| `INFERASM_MEM=copy` or `file` | Every matrix in the private copy, or the expert stacks in the mapped file, whatever the memory. With a [model of another architecture](#with-another-model) `file` leaves all matrices there |
| `INFERASM_TEST=localize` | `test-linear` and `test-linear-at` place the weights as a model run does before they compute (tests T-ISA, T-KFILE) |

## Server

    ./inferasm serve <port> <split 1> <split 2>

`<port>` is a number from 1 to 65535. Anything else ends with `inferasm: the port of serve
must be a number from 1 to 65535`, before a file is opened. The server listens on
127.0.0.1 only. At the start it copies the weights into private memory: 22.7 GiB of the
Heretic model where every matrix is copied, as on the development server, half for each of
its two processor sockets; 2.3 GiB where the experts stay in the file ([above](#the-machine)).
On that server this takes about 5 s when the file is in the page cache, and 15 to 35 s with
`-P`, which copies the two lookup tables too, 11.0 GiB more. Four requests are served at a time
([D165](decisions.md#d165)), or as many as `-R` says; others wait in a queue.

| Route | Answer |
|---|---|
| `GET /health` | `{"status":"ok"}` |
| `GET /v1/models`, `GET /models` | the one model, id `qwen4-35b-a3b` ([another model](#with-another-model): the name in its file) |
| `POST /v1/chat/completions`, `POST /chat/completions` | OpenAI chat completion; `stream`, `tools`, `tool_choice`, `stop`, `response_format`, `max_tokens` / `max_completion_tokens`, `temperature`, `top_p`, `top_k`, `min_p`, `seed`, `logprobs`, `top_logprobs`, `stream_options.include_usage`, `reasoning_effort`, `enable_thinking`, `chat_template_kwargs` are read; other fields are ignored |
| `POST /v1/systemone` | a probability for every option of every question about a text, without generating text ([Decisions](#decisions)) |
| `POST /v1/embeddings` | status 501: the language model gives no embeddings; a server started with an embedding model answers it ([Embeddings](#embeddings)) |

Defaults when the request does not say: temperature 1.0, top_k 20, top_p 0.95, reasoning
off. The three numbers are constants of the engine. They equal `general.sampling.*` of the
model file, which the engine does not read: a file with other values changes nothing.
The `model` field of a request is not checked. Every answer has an `id` of its own,
`chatcmpl-` and 16 hexadecimal digits, the same in all chunks of a stream.

A request with `seed` draws the same tokens each time; one without draws others each time,
also after a restart of the server (the server's random state is set from `/dev/urandom` at its
first request). Settings outside their range are not refused. They mean:

| Setting | Value | Meaning |
|---|---|---|
| `temperature` | 0 or below | always the most likely token |
| `temperature` | very large | all tokens that `top_k`, `top_p` and `min_p` leave are equally likely |
| `top_k` | 1 to 256, a fraction rounded down | that many tokens may be drawn |
| `top_k` | below 1, or above 256 | 256 |
| `top_p` | 0 or below | only the most likely token |
| `top_p` | 1 or above | no cut |
| `min_p` | 0 or below | no cut |
| `min_p` | above 1 | only the most likely token |
| `max_tokens`, `max_completion_tokens` | below 1, or too large for an integer | no limit but the context |
| `max_tokens`, `max_completion_tokens` | a fraction above 1 | rounded down |

When both are there, `max_tokens` counts. A number too large to be held, such as `1e999`, is
infinite. A value that is no number (`"0.5"` in quotes) counts as not sent.

Each request prints one line on stderr: prompt tokens, how many came from the cache, the
times, tokens per second, and the drafts accepted so far; and a line more when it went
back to a kept conversation.

Connecting an agent framework: any client of the OpenAI chat API works. For OpenClaw, add
this provider under `models.providers` of `openclaw.json` and name
`inferasm/qwen4-35b-a3b` where a model is chosen:

    "inferasm": {
      "baseUrl": "http://127.0.0.1:8189/v1", "api": "openai-completions", "apiKey": "none",
      "timeoutSeconds": 5400,
      "models": [{"id": "qwen4-35b-a3b", "name": "Qwen4 35B-A3B on inferasm", "reasoning": true,
                  "input": ["text"], "contextWindow": 250000, "maxTokens": 8192,
                  "compat": {"supportsTools": true, "toolSchemaProfile": "llamacpp"}}]
    }

The window is a little less than the engine's 262,144 tokens, so that an answer fits behind
a full prompt. Reading 250,000 tokens the first time takes 49 minutes on the development
server ([D100](decisions.md#d100)), hence the timeout.

The development server's entry says `"reasoning": true` since 2026-12-16, with
`agents.defaults.thinkingDefault` set to `"low"` in the same file: the framework's
requests then carry `reasoning_effort` `low` ([D83](decisions.md#d83)). What that gains
and costs is in the server's record
([machines/dl360p.md](machines/dl360p.md#rules-for-working-on-this-machine)). Until then,
and in the trial below, the entry said `"reasoning": false`: the requests named no effort
and the model did not reason.

Tried on 2026-12-07 with OpenClaw 2026.12.4 in a state directory of its own
(`OPENCLAW_STATE_DIR`, `OPENCLAW_CONFIG_PATH`):
`openclaw agent --local` read a file with its tool and answered from it, two requests, the
second with 11585 of 11605 prompt tokens from the cache. The first request of a new
server processes OpenClaw's system prompt of about 11600 tokens, which took four to
five minutes in that trial; since [D75](decisions.md#d75) a prompt of 17327 tokens takes
174 s on the development server (99.5 tokens/s), so about two minutes are to be expected for
OpenClaw's (OpenClaw itself was not run again for this measurement).

**Requests that wait** ([D92](decisions.md#d92)). While the prompt of a request with
`"stream": true` is read, the server sends the head of the response and a chunk with an
empty `delta` after about 10 s, and another about every 10 s (it looks before every batch
of the prompt), so that a client that waits a limited time for the next byte does not give
up. These chunks carry the `id`, `created` and `model` of the later ones. A request without
`stream` gets nothing before its answer is complete.

A stream hears of its request in the queue too: about 10 s after it came and every 10 s from
then on, also while it lies there again because it let a short request go first. The first
of these chunks promises status 200. So a request that has not begun gets none when it will
be refused. Whether a very long prompt fits the context is known only when its turn comes; the
server is sure of it up to a count of the body in which quotes inside strings and list
elements weigh more, about 200 KB of prose and never more than 254 KiB. A larger request
waits in silence for 240 s, and is refused with status 400 if its turn comes before that and it
does not fit. From then on it gets its chunks like the others; should it turn out not to
fit, the refusal is an event of the stream, `data: {"error": ...}`, and the stream ends
([D104](decisions.md#d104)). A
client that does not read what it is sent holds nothing up. A ninth request that waits is
not read before there is room, so it gets nothing until then.

A request that begins like the one that is being read at that moment waits for it when that
saves 1,024 tokens or more of reading, and then goes on from a copy. The log says so:
`inferasm: went on from P tokens that were read for another request, after a wait of W ms`.
Those P tokens are in its `cached_tokens`.

A request whose client left while it was in the queue is not begun: `inferasm: a request that
waited was dropped, its client had left (N bytes)`. This is also the only line of a long
request that let a short one go first and whose client left before its next turn. The log
line of a long request that let short ones go first counts the time of its prompt from its
first start, with the pauses; its cached and shared tokens are those it found then.

While as many requests run as the server computes at a time (`-R`), a prompt with a body of
64 KB or more on the first of them lets short requests (32 KB at the most) go first: after 10 s of reading, then six
times after 30 s, and from then on every 60 s until it is read, as long as it gets on
([D104](decisions.md#d104)). Each lets one request pass, so many short ones make a long prompt
take longer: one of 250,000 tokens can be stopped some fifty times.

### As a service

`deploy/install` installs inferasm as a systemd user service fitted to the machine (Python 3.9
or later, nothing else; [D94](decisions.md#d94)). Its checks run with
stand-ins for systemd. On a real one there is a record of three `apply --restart`, all on the
development server: on 2026-12-28 from `q4asm.service` to `inferasm.service`, and on 2026-12-29
and 2026-12-30 to another model
([machines/dl360p.md](machines/dl360p.md#the-served-model-since-2026-12-30)). There is none yet
of `rollback`, or of the way back that `apply` takes by itself when a new server fails.

```bash
make
./deploy/install plan  --model /path/to/model.gguf    # shows everything, changes nothing
./deploy/install apply --model /path/to/model.gguf
./deploy/install status
./deploy/install rollback --restart
```

`plan` asks the binary what the machine has (`inferasm env`) and what the model holds
(`inferasm list`) and prints every choice with its reason: whether the lookup tables fit into
memory (`-P`), how many requests run at a time (`-R`: four, or fewer where the memory for them
is not there beside what two leave) and how many conversations are kept (`-c`), the file of `-k`, the two timeouts,
the unit's text and what would change. Most choices have a flag
(`deploy/install --help`); the time for a stop follows from the size of the file of `-k`. Of
a split model one file is enough, also behind a file of converted matrices. `-s gain` is
chosen only with `--draft-block` and a draft list on the `avx` kernels, where it was
measured; `-s code` and `-s hermes` only when they are named. Requests are not saved unless
`--save-requests` is given. The line `build` names the build of the program to install and
of the installed one, and `status` that of the service ([above](#which-build-it-is)); a
program from before there was such a name is said not to have one.

`apply` does what `plan` shows. It refuses when another inferasm runs, when the port is taken,
when a drop-in file replaces the unit's command line (also one that systemd has not loaded
yet), when the unit is masked, when the service that runs has no unit file in
`~/.config/systemd/user` (the installer could not bring it back), when the weights and the
work memory do not fit into memory (`--force-memory` overrides this), and when the disk
cannot hold the file of even one conversation twice. When only the planned conversations do not fit it warns and goes on. It has the engine read the files (`render`) before it touches the
unit, writes binary and draft list to `~/.local/lib/inferasm/releases/<hash>/`, keeps the unit
before, and waits for the server. A server that ends, or is not the new one, is taken back
by itself. One that is still loading when the time runs out is reported and left alone. A
service that runs is stopped only with `--restart`; without it `apply` writes the release
and prints the command to give. An installer that is interrupted (Ctrl-C, SIGTERM, a
terminal that is closed) before it has asked for the start of the new service goes back
the same way and hears no signal until that is done; after that start it leaves the new
unit in place and says so. An `enable`, `disable` or `stop` that fails on the way back is
named at its end. A signal that was turned off when it was started (`nohup`)
stays off. `rollback` puts the unit before back, byte for byte; a
second one returns. Every unit that is replaced also stays as
`~/.local/lib/inferasm/previous/<hash>.service`, so one written by hand is not lost after
several installations.

**An installation of before D107**, when the program was q4asm, has the unit `q4asm.service`
and the directories `~/.local/lib/q4asm` and `~/.local/state/q4asm`. `plan` and `status`
name it, and `apply` moves it:

```bash
make
./deploy/install plan                 # no --model: the options of the unit that is installed
./deploy/install apply --restart
./deploy/install rollback --restart   # back to q4asm.service, as it was
```

- **The settings.** Without `--model` the options are those of the old unit's command line:
  of the process if the service runs, else of the unit with the drop-in files that replace
  its line. `plan` shows them as a command line of the installer. An option given beside
  them counts instead of the carried one; `--no-spec` stands for a line without `-s`. Of
  the unit's `Environment=` lines, read in systemd's order, `Q4ASM_MEM=file` (or
  `INFERASM_MEM=file`) becomes `--experts-in-file`. What the installer cannot say with its
  own options is refused, and nothing is changed: an option it does not set (`-b`, `-q`,
  `-l`, `-G`), another variable of the engine or another value, an `EnvironmentFile=`, a
  path that does not begin with `/`, a unit that starts the engine through another program
  (`numactl`, `env`), and, in a unit that does not run, a `%` specifier or a `$` variable
  in the line (start the service, and the line of its process is read). Give `--model` and
  the options then, and nothing is carried. Other lines of the unit's `[Service]` section
  (`CPUAffinity=`, `Nice=`) are not carried and not refused: the difference that `plan`
  prints shows them going.
- **The conversations.** The new unit goes on with the old unit's file of `-k` where it
  lies, when that file is of the same model files, and writes to it from then on; the
  installer copies and moves nothing. A file that is of other model files is not taken
  over: the new unit gets one of its own under `~/.local/state/inferasm`, and the old one
  stays for the program of before. With `--model`, a service that has not written its file
  yet writes it when it is stopped, and the new unit does not read it unless `--kept-file`
  names it; `plan` says so. The old directories, their releases and their files are not
  moved or deleted. A directory of `-L` that is carried goes on being written to.
- **The way back.** `q4asm.service` is stopped and disabled and its file goes to
  `~/.local/lib/inferasm/previous/`, then `inferasm.service` is put in place and started. If
  the new server fails, or the installer is interrupted before it has started it, the old
  unit is back byte for byte, enabled and running as it was. `rollback --restart` does the
  same later, and a second one returns to `inferasm.service`. A service that runs is moved
  only with `--restart`. The unit before that the installer of before D107 kept in
  `~/.local/lib/q4asm/previous/` stays there; this installer does not go back to it.
- **What is not moved.** The old unit must be a file in `~/.config/systemd/user` (a link to
  a file is moved too, and `plan` says that the new unit is a plain file). One
  that systemd has from another directory, one whose file is gone while the service runs,
  a link that leads nowhere and a masked one are refused before anything is stopped, since
  the installer could not bring them back. Where both unit files lie there and neither is
  enabled or runs, the installer does not choose, unless the state is the one its own
  interrupted change leaves. While an installer of before D107 is at work (its lock in
  `~/.local/lib/q4asm` is held), this one refuses.

Each set of model, draft block and adapters gets a file of kept conversations of its own,
since the engine reads such a file only with the files it was written with. The installer
does not take over an older file (`plan` names the one in use; `--kept-file` goes on with
it) and deletes neither such files nor old releases. There is no command that uninstalls:
`systemctl --user disable --now inferasm` ends the service. Its state is `systemctl --user
status inferasm`, its log `journalctl --user -u inferasm`. It runs without a login only with
`loginctl enable-linger`, which `plan` tells when it is off.

| Exit status | Meaning |
|---|---|
| 0 | done |
| 1 | `apply`, `rollback`: the new server failed, or the installer was interrupted before it had started it, and the unit before is back; `status`: no answer |
| 2 | wrong usage |
| 3 | refused, nothing changed but for the installer's lock file (`plan`: `apply` would refuse) |
| 4 | the engine does not take the files, a file could not be written, or it was interrupted; service and unit untouched |
| 5 | no answer in time, or interrupted while waiting for it; the process lives and nothing was undone |
| 6 | the way back failed, the new service could not be stopped, or a change of the unit was cut off (`status` shows what is in place) |

`deploy/inferasm.service` is an example of such a unit, to be filled in by hand. The server
uses no processor time between requests. Two inferasm servers at once do not fit the memory of
the first processor socket of the development server and both get slower.

<a id="options-before-the-command-in-this-order"></a>

## Decisions

`POST /v1/systemone` and the command `decide` answer questions about a text with a
probability for every option. No text is generated: the model reads the prompt once, and
the logits of the options at the place where it would write its answer are the result
([D108](decisions.md#d108)). The model is the one the server has loaded: the language model, or
one of the small ones of [With another model](#with-another-model) ([D120](decisions.md#d120)).

```bash
curl -s localhost:8189/v1/systemone -d '{
  "state": "Could you send me a copy of the invoice of March?",
  "questions": {
    "request": {"type": "noul", "instructions": "Does the message ask for something?"},
    "topic":   {"type": "choice", "instructions": "What is it about?",
                "criteria": {"billing": "money, invoices", "fault": "something that does not work", "other": ""}},
    "urgent":  {"type": "score", "instructions": "How urgent is it?",
                "criteria": ["not at all", "somewhat", "very"]}}}'
./inferasm decide request.json model-00001-of-00002.gguf model-00002-of-00002.gguf
```

The request and the answer are those of Jev's `/v1/systemone`, as
[JevAlt](https://github.com/mertkayacs/jevalt) documents and serves them, so a client
of theirs can be pointed at this server. The prompt is this engine's own, and the fields
`threshold`, `target`, `logits`, `logprobs`, `chosen`, `margin` and `cached_tokens` are not
theirs.

**The request.** `state` is the text: a string as it is, any other JSON value as JSON.
`questions` is an object, a name and a question each:

| `type` | `criteria` | The options |
|---|---|---|
| `choice` | an object, not empty: a name and a description each (a string, or `""` or `null` for none) | its names, in their order |
| `score` | an array of two or more descriptions, or an object like that of a choice | `"0"`, `"1"`, ... for an array; the names of an object. The order is the scale |
| `noul` | none, or an object that describes `yes` and `no` (also `true`, `1`; `false`, `0`; in any letter case) | `no`, then `yes` |

`instructions` is the question. A question has at most 62 options. `threshold` (a number)
is described below; `target` names an option of a choice. `model` and `language` are read
past. What this server does not do is refused, not passed over: `reasoning` other than
`"off"`, `abstain: true`, `coverage`, `stream: true`.

**The answer.**

```json
{"model": "qwen4-35b-a3b",      (with another model general.name of its file, or the architecture)
 "answers": {
   "request": {"type": "noul", "noul": 0.993307, "logits": {"no": 12.25, "yes": 17.25},
               "logprobs": {"no": -5.006715, "yes": -0.006715}, "chosen": "yes", "margin": 5.0},
   "topic":   {"type": "choice", "choice": "billing", "probabilities": {"billing": 0.9, "fault": 0.04, "other": 0.06},
               "confidence": 0.85, "logits": {...}, "logprobs": {...}, "chosen": "billing"},
   "urgent":  {"type": "score", "score": 0.7, "legend": {"0": "not at all", "1": "somewhat", "2": "very"},
               "probabilities": {...}, "confidence": 0.4, "logits": {...}, "logprobs": {...}}},
 "usage": {"input_tokens": 372, "output_tokens": 3, "cached_tokens": 0},
 "timing_ms": 2140}
```

- `probabilities` are the softmax over the options of the question alone, `logprobs` their
  logarithms, `logits` what the model computed for them. `noul` is the probability of yes.
  Numbers have six decimals.
- `choice` is the most likely option (of equals, the first). `confidence` is 1 when one
  option has everything and 0 when all have the same: (n times the largest probability,
  less 1) over (n less 1).
- `score` is the mean place of the level on the scale, from 0; `legend` says what the
  places are.
- `margin` is a difference of logits: for a noul that of yes less that of no; for a choice
  with a `target`, that of the target less the largest of the others. `chosen` is the
  option taken: the most likely one, or with a `threshold` the yes (the target) when the
  margin is the threshold or more, else the no (the most likely of the others). A choice
  takes `threshold` and `target` together; a score takes neither.
- `usage`: `input_tokens` are the tokens of the prompts of all questions, `cached_tokens`
  those of them that were not read again, `output_tokens` the number of answers (nothing
  is generated). `timing_ms` is the time the request took in the server.

**The probabilities are not calibrated.** They are the model's own, over symbols it was
not trained to answer with, and 0.9 does not mean that nine of ten such answers are right.
What can be relied on more is the order of the margins. Measured on the development
server on 2026-12-28 with invented texts, 48 messages (does it ask for something?) and 32
pairs of requests (do they ask for the same work?), `data/decide-invented.json`:

| | Messages | Pairs |
|---|---|---|
| The most likely option right | 38 of 48 | 29 of 32, and 24 with the two texts the other way round |
| A threshold chosen on every second text, counted on the others | 47 of 48 | 29 of 32, and 31 |
| Pairs of a yes and a no with the larger margin at the yes | 575 of 576 | 249 of 256, and 251 |
| The mean of the margins of both orders of the two texts | | most likely 28, threshold 30, all 256 of 256 in the right order |
| Answers that change when the two options change places (asked as a choice) | 6 of 48; the option named first has a margin 1.6 lower on average | 1 of 32; 0.6 higher |
| Answers that change with the order of the two texts | | 7 of 32 |

All ten messages the most likely option had wrong were texts that ask for nothing and got
a yes: here the model said yes too easily, and in the measurements before
([plan.md](plan.md#decisions-from-the-probabilities-of-the-options)), with another prompt,
too rarely. So: choose a threshold on labelled texts of the kind that will be asked, with
the prompt that will be used (`tools/decide_eval.py <server> <file>` does it for a file of
them), and give it with the request; no threshold is built in. For two texts that are
compared, ask in both orders and take the mean of the two margins. The texts are invented
and few: what holds on them need not hold on real ones.

**A small model does it as well if it was trained for it, and may not do at all if not.** The same texts (Turkish) with
three of the [other models](#with-another-model), measured on 2026-12-29 ([D120](decisions.md#d120), [D123](decisions.md#d123)),
beside the table above:

| | Karar-4B, Q4_K_M | Qwen3 1.7B, Q8_0 | Qwen3 0.6B, Q8_0 | Qwen4-35B-A3B |
|---|---|---|---|---|
| Messages: the most likely option right | 43 of 48 | 24 of 48 (always no) | 24 of 48 (always yes) | 38 of 48 |
| A threshold chosen on every second text, counted on the others | 47 of 48 | 39 of 48 | 19 of 48 | 47 of 48 |
| Pairs of a yes and a no with the larger margin at the yes | 576 of 576 | 506 of 576 | 205 of 576 | 575 of 576 |
| Pairs of requests: the most likely option right, in both orders of the texts | 31 and 31 of 32 | 25 and 23 of 32 | 16 and 16 of 32 | 29 and 24 of 32 |
| The mean of the margins of both orders: most likely, threshold, right order | 31, 31, 256 of 256 | 23, 26, 235 of 256 | 16, 18, 119 of 256 | 28, 30, 256 of 256 |
| Answers that change when the two options change places (messages, pairs) | 2 of 48, 0 of 32 | 26 of 32 pairs | | 6 of 48, 1 of 32 |

Karar-4B (2.7 GB; [eschatialabs/Karar-4B-GGUF](https://huggingface.co/eschatialabs/Karar-4B-GGUF)) was trained for such decisions. It was asked
with this engine's prompt, not the one it was trained with. All six answers it had wrong without a threshold, in the messages and in the pairs as
written, are a no where yes was right, by a margin of 1.35 at the most. On so few texts, invented ones, a difference
of one or two answers between it and the language model says nothing.

The 0.6B model does no better than a coin. The 1.7B one ranks the texts and is wrong about where
yes begins, so its `probabilities` and `chosen` without a `threshold` say little. And as a choice, 26 of its
32 answers about pairs change with the order of the options: ask a yes or no question as `noul`.

**The prompt** of a question, one for each:

```
<|im_start|>system
You decide a question about a text. The user gives the text. Answer with the symbol of the option that fits, one character, and with nothing else.

Question: <instructions>
Options:
A = <name>: <description>
B = <name>
<|im_end|>
<|im_start|>user
<state><|im_end|>
<|im_start|>assistant
<think></think>

```

The symbols are `A` to `Z`, `a` to `z`, `0` to `9`, each a token of its own in the model's
vocabulary; a model in which they are not is refused (status 500). The names of control
tokens in a text (`<|im_end|>`) are text: no text of a request makes a control token.
`decide` writes the tokens of every prompt and of its symbols to stderr; `fwd` with those
tokens computes the same logits (T-DECIDE).

With [another model](#with-another-model) the two texts are the same, and what stands around
them is what the chat template of its file writes for a system and a user message: for Qwen3
with the reasoning closed (a template without that switch, Qwen3-2507's, leaves it open, and the symbols
are read where such a model may want to begin its reasoning), for Llama 3 with its marks and dates and both texts trimmed at
their ends, as that template does (T-DNDECIDE compares every form with jinja2).

**What is read again.** What stands before the text is the same for every request with
that question. The server keeps it among the kept conversations (`-c`), so the next
request with the question reads the text alone (but with the form of Mistral Nemo, where the question stands in the turn of the user: there all is read again), whichever of the requests at a time
it is and whatever was asked in between. On the development server a question of 100 to
110 tokens took 1.0 to 1.1 s when all of it was read and 0.34 s when its fixed part of
about 70 tokens was kept (T-DECIDE, 2026-12-28). No conversation gives way for it. The
server keeps as many fixed parts as it has places (`-c`, 4 without it): with more
questions in turn than that, the one asked longest ago is read again (one of 1,024 tokens or
more that begins like no other may outlast four others, [D141](decisions.md#d141)). It is kept only in a place that is free or holds a sequence below 4,096 tokens, the
kind that gives way first, and only while the memory of the places has room for it as
they are. Where it is not kept, a fixed part below 256 tokens stays with the first of the
requests at a time until a chat request comes there, and is read again after that. A
fixed part of 4,096 tokens or more is to the server what a conversation of that length
is, kept and given up by the rules of conversations. A request with several questions
reads the text once for each; one that gave way to a shorter request
([Server](#server)) begins again with its first question. The fixed parts are written to
the file of `-k` like conversations.

With [another model](#with-another-model) the fixed part stays in the place its question used, one of
the places of the kept conversations (`-c`, 4 places without it), and the next text for the question is
read alone. A new question takes a free place, else that of the question asked the longest time ago,
and only when every place holds a conversation that of the oldest one: a request with many questions
costs one kept conversation at the most. A new conversation takes the place used the longest time ago, whatever it
holds. With more questions in turn than places for them each is read again. The dates in
the prompt of Llama 3 (from 3.1 on) change at midnight (UTC), and the fixed part is read again then.

**Refused.** With status 422 and `{"detail": "..."}`, before anything is computed: no
`state` or no questions, a question that is no object, an unknown `type`, criteria of the
wrong form, more than 62 options, a `threshold` that is no number from -1,000,000 to
1,000,000, a `target` that is no option, answers that would not fit in 16 MiB, and what is
not built (above). A body that is no JSON object and a prompt that does not fit the
context are answered as for a chat request (400). The command writes the same text to
stderr and ends with status 1. The names of questions and options are not compared with
each other and go into the answer as they came: two of the same name give an object with
that name twice.

The command refuses an embedding model and an adapter (`--lora`) with another model.

## Embeddings

A model that was trained for it gives one vector for a text. The engine runs such a model
through its second forward pass ([Other models](architecture.md#other-models)); the one
that was tried is Qwen3-Embedding-0.6B in its GGUF files
([D109](decisions.md#d109)). The language model of the server gives no embeddings: there
`POST /v1/embeddings` is answered with status 501 and a message that says so.

```bash
./inferasm embed "What is the capital of China?" Qwen3-Embedding-0.6B-f16.gguf
./inferasm serve 8190 Qwen3-Embedding-0.6B-f16.gguf
curl -s localhost:8190/v1/embeddings -d '{"input": ["a text", "another one"]}'
```

**What the vector is**, as the file says and the card of the model describes it: the text
is tokenized, the end token of the file is put behind it (`tokenizer.ggml.add_eos_token`,
`tokenizer.ggml.eos_token_id`: `<|endoftext|>` for this model), the tokens go through the
model, and the output norm of the last block at that last token is the vector
(`qwen3.pooling_type` 3, the last token), scaled to the length 1. It has
`embedding_length` values, 1,024 for this model. No logits are computed. A file that names
another pooling, or none, is refused, and so is one that puts a token before every text
(`tokenizer.ggml.add_bos_token`) or whose tokenizer has more tokens than the model has
rows. A text for which the model gives values that are no numbers, or all 0, gets a
message and no vector.

**The text is the caller's.** The card asks for a query in the form
`Instruct: <what is searched for>\nQuery:<the query>` and for a document as it is; the
engine adds nothing to a text but the end token. The names of control tokens in a text are
text.

**The command** `embed <text> <files>` writes the vector as a JSON array on one line, nine
decimals a value. `-t` and `-b` are taken (without `-b` the tokens go 128 a batch); the
options about drafts, kept conversations and adapters have no meaning here, and an adapter
is refused.

**The server**, `serve <port> <files>` with such a model, listens on 127.0.0.1 and answers
one request at a time:

| Route | Answer |
|---|---|
| `GET /health` | `{"status":"ok"}` |
| `GET /v1/models` | the one model, by `general.name` of its file (`embedding` when there is none, or one of more than 65,536 bytes) |
| `POST /v1/embeddings` | the OpenAI answer: `{"object":"list","data":[{"object":"embedding","index":0,"embedding":[...]}, ...],"model":"...","usage":{"prompt_tokens":n,"total_tokens":n}}` |

`input` is a text or a list of texts, and a text is a string or a list of its token ids, so a flat
list of ids is one text ([D120](decisions.md#d120)). Ids are taken as they are: the end token is **not**
put behind them, and a list that should give the vector of the text ends with it (151643 for
Qwen3-Embedding). `dimensions`, a whole number from 1 to the width of the model, gives the first so many
values of the vector, scaled to the length 1 again. That is a useful vector only of a model trained for
it, which the engine cannot see in the file; the card of Qwen3-Embedding names 32 to 1,024. `model` is read
past. With `"encoding_format":
"base64"`, which the OpenAI client of Python asks for by itself, a vector is the base64
of its floats (4 bytes each, little-endian) in the place of the array. Refused with
status 400 and a message: an `input` of another form, a token id that is no whole number
or not in the vocabulary, an `encoding_format` other than `float` and `base64`, `dimensions`
that are no whole number from 1 to the width of the model, a text of more than
8,192 tokens or of more than the model's `context_length`, a text without a token, and
more vectors than fit an answer of 64 MiB. A request is at most 16 MiB.

The server answers one request at a time and has no queue: a second client waits until
the first is answered. Nobody waits for a connection that sends nothing or only a part
([D190](decisions.md#d190)). When
the client of a list has left, the texts that are left are not computed; a client that
closes its side of the connection before the answer counts as one that left, as with the
main server. The tokens a text has in common with the beginning of the one before it, in the same
request or the last one, are not read again: the instruction in front of many queries is read once.
The vector has the same bits as without that. A line on stderr says how many texts and tokens a
request had, how many of the tokens were not read again and how long it took.

**The tokenizer** of these files is the one llama.cpp calls `qwen2`: the expression of the
engine's own (`qwen4`) without the marks among the letters, and a piece that is a token is
merged like any other. The engine takes it from `tokenizer.ggml.pre` of the file.
`tokenize <text> <file>` shows the ids.

**How near it is to the references** (development server, 2026-12-28,
`tests/embed_ref.py`): for 25 invented texts, Turkish and English, queries with their
instruction among them, one with combining marks and one of 282 tokens, the tokens are
those of llama.cpp, id for id, and the cosine between the two programs' vectors is

| File | Least | Mean | Bound, written before |
|---|---|---|---|
| `Qwen3-Embedding-0.6B-f16.gguf` | 0.9999997 | 0.9999998 | 0.9999 |
| `Qwen3-Embedding-0.6B-Q8_0.gguf` | 0.9989848 | 0.9995222 | 0.995 |

With float weights the two differ in the last digits of single precision. With the Q8_0
file both programs quantize the activation of every product, each by its own rule: either
one's Q8_0 vectors lie as far from its own F16 vectors (least 0.9982, mean 0.9991, the
same for both) as from the other's, and nearer to each other than to those. The example
of the model's card, two queries and two documents, whose similarities the card gives as
0.7646, 0.1414, 0.1355 and 0.6000 with transformers: the F16 file gives these four digits,
the Q8_0 file differs by at most 0.0034.

**How fast it was before [D115](decisions.md#d115)** on the development server (2026-12-28, 24 threads,
other work on the machine, the best of three requests to the server):

| | F16 | Q8_0 |
|---|---|---|
| The 25 texts in one request, 766 tokens | 3.3 s, 235 tokens/s | 2.6 s, 300 tokens/s |
| One text of 6 tokens | 37 ms | 25 ms |
| One text of 5,874 tokens | 54 s, 109 tokens/s | 49 s, 121 tokens/s |

With `-t 8` it was 91 and 125 tokens/s for the 25 texts and 41 and 47 for the long one. A
long text costs more for each token: every token attends to all before it. These files were
not timed again since. Qwen3 0.6B, a chat model of the same sizes and the same pass, reads a prompt
of 5,700 tokens 2.7 times as fast since D115 ([performance.md](performance.md#other-models)). The speed of
llama.cpp with the embedding files was not measured.

**Not built:** other
poolings than the last token; more than one
request at a time; a truncation of long texts (they are refused). Embedding models of
other families (BERT and its kind) are not read at all. The two larger models of this
family, 4B and 8B, are within the limits of the pass since [D118](decisions.md#d118) and have not been run.

## Options (before the command, in any order)

Since 2026-12-25 ([D90](decisions.md#d90)) the options may stand in any order. The first
word that is no option is the command. Each option may stand once; `--lora` and
`--lora-scaled` as often as there are adapters, eight in all. The program ends with the
usage text and exit status 1 when an option is given twice, has no value or no command
behind it, or has a value it does not take: no number, a number with something behind it,
or one outside the limits. A thread count outside its limits and a ninth adapter have
messages of their own. `inferasm` without a command prints that text, which names every
command and every option of this page.

| Option | Meaning | Default |
|---|---|---|
| `-t <n>` | threads, 1 to 48; 0 or a count from 49 to 4,294,967,295 ends with `inferasm: thread count must be 1 to 48`, a larger number with the usage text | one per core that is not a low-power core, and no more than the control group has time for: 24 on the development server ([The machine](#the-machine)) |
| `-b <n>` | tokens per batch for `fwd` and `bench-mv`, 1 to 128 (256 in a program built with `make BATCH=256`); activations of `test-linear` and `test-linear-at` (several: the product with all of them, then one product for each) | 1 |
| `-s <n>` | most MTP drafts per round (up to 3; the third only while first drafts are mostly right, [D42](decisions.md#d42)); 0 turns speculative decoding off. `-s 4`: up to four, with thresholds of their own, and a new copy of two drafts. `-s auto`: the thresholds and the depth (up to 8) follow the share of rounds whose first draft was right, and the draft head follows the answer's tokens too ([D81](decisions.md#d81)). `-s gain`: on top of that, a draft joins a round while the share of such drafts that are right, read from a table by depth and probability, is worth what its position adds to the pass (up to 8 a round, 15 while the text follows an earlier place), and a copy is checked by the draft head until it has held for 16 tokens ([D84](decisions.md#d84)). The values of both were measured with `-M` and `-F` on the server the engine was written for; with AVX-512 and one memory node, `-s gain` counts with the costs of a Ryzen 9 7950X ([D102](decisions.md#d102)). The text is the same with every value | 3 |
| `-s code` | LoRA coding variant of `-s gain`. With an active adapter and temperature 0, multiply the draft admission cost threshold by 1.15 and the next-step threshold by 0.78. This profile uses a built-in confidence table fitted to the rejection-ep1 adapter. For chat, a Rust, Go/Golang or JavaScript hint in the latest user message primes the existing dynamic draft rows when available. The verifier still uses the complete vocabulary. Other temperatures and runs without an adapter use the original gain thresholds. | off |
| `-s hermes` | Same drafting policy as `-s code`. For a chat request with explicit top-level `reasoning_effort` set to `"none"` and thinking disabled, an omitted numeric temperature defaults to 0. Explicit numeric temperatures and requests with other efforts retain normal sampling. | off |
| `-q <6, 5 or 4>` | experimental and lossy: store the Q8_0 tensors with that many bits | off |
| `-e <n>` | experimental and lossy: a token reads and computes only the `n` heaviest of the eight experts a block chooses for it, 1 to 8 ([D155](decisions.md#d155)). **The text is another one than the model's.** Measured on one machine ([D158](decisions.md#d158)): with `-e 6 -E 8` 12% more tokens a second, with `-e 4 -E 8` 17%, and as many right answers to 210 questions as with eight, which does not rule out a loss of two or three points; but of 42 short commands `-e 6 -E 8` gets two wrong that eight experts follow ("Say the word yes.": "I cannot say that word."). `-e 7 -E 8` writes only 2 to 3% more and gets some of them wrong as well. Give `-E 8` with it. The draft block keeps its eight. The program says at its start that the option is on, and the file of `-k` is not taken over from a server with another setting. Not with `fwd-route`, and not with [another model](#with-another-model) | 8 |
| `-E <n>` | with how many of the router's largest probabilities the weights of these experts are divided by, 1 to 64, not below `-e`. The model was trained with 8, and 8 is what to give: 16, which the paper the option comes from found best and which is still taken when only `-e` is given, cost 15 of 201 right answers with four experts and 5 with six ([D158](decisions.md#d158)). That paper found the number of `-e` itself clearly worst ([D155](decisions.md#d155)) | 16 with `-e` below 8, else 8 |
| `-l` | dump files hold the logits only | off |
| `-k <file>` | `serve`: when the server is told to end (SIGTERM, SIGINT) it writes the conversations it keeps to this file, and reads them at the next start. When no chat request ran since the start, or since `-K` wrote the file, it is not written again and the log says so | off |
| `-K <seconds>` | `serve`, with `-k`: also write the file when no request came for that long after a chat request, so that a server that is killed or crashes loses only what came after. At most 2,147,483 (the server waits in milliseconds, in 31 bits) | off |
| `-R <n>` | `serve`: how many chat requests are computed at a time, 1 to 4; further ones wait in the queue ([D165](decisions.md#d165)). A request that runs beside others takes up to 2.2 GB for its states and checkpoints and 23.9 KB for each token of its context; the memory is taken when so many requests run at once for the first time, and most of it is kept for the next. The models of other architectures compute one at a time whatever is given | 4 |
| `-c <n>` | `serve`: how many conversations are kept besides the current one, 1 to 16. Memory is taken as they are used, about 2.2 GB for one of 48,000 tokens, and the file of `-k` grows with them ([D93](decisions.md#d93)) | 4 |
| `-M <file>` | take the draft block (the tensors `blk.40.*`) from this GGUF file instead of from the model; the text is the same, only the drafts change ([D39](decisions.md#d39)); when the file has the key `inferasm.gain.cal` (or `q4asm.gain.cal`, its name before D107), its 52 numbers are the table of `-s gain` for that block ([D85](decisions.md#d85)) | the model's own |
| `-F <file>` | token ids the draft head covers first: the numbers in the file, in order; the rest of its 32,768 rows are the lowest ids not listed. The text is the same, only the drafts change ([D41](decisions.md#d41)) | the first 32,768 ids |
| `-L <directory>` | `serve`: every chat request is saved to the directory (which must exist) in two files named by the wall clock in milliseconds: `<ms>.json`, the request document as it came, and `<ms>.ids`, the token ids of its prompt (a little-endian u32 each). The files are readable by their owner only; nothing deletes them. No file is overwritten: where a name is taken, both files get the next free number (after 1,000 that are taken it is not saved: error 17). When a file cannot be made or written to its end (a full disk), neither of the two stays, a line on stderr names it with the system's error number, and the request goes on | off |
| `-P` | the two lookup tables (token embeddings and the n-gram table, 11.0 GiB in the Heretic model) are copied into private memory at start. A token reads 17 of their rows from the mapped file; where that file is not wholly in the page cache (it rarely is: the rows are random and read once), and most of all on a filesystem with large or compressed records, a row costs up to a millisecond. With the copy no request waits for the disk ([D54](decisions.md#d54)) | off |
| `-w` | the weights stay in memory: the system may not take back the copied ones, nor the experts that are read from the mapped file, however much memory other programs ask for ([D159](decisions.md#d159)). With Qwen4-35B-A3B 22.7 GiB are locked, 20.4 of them the experts, **which the other programs of the machine then do not have**, for as long as this one runs. For a machine it shares with others; it changes no result, and nothing where the memory suffices anyway. The program needs the right to lock that much: `ulimit -l`, for a container `docker run --ulimit memlock=-1`, for a systemd service `LimitMEMLOCK=infinity`. It first looks whether there is room, with 1 GiB to spare: in the machine, for what is read from the file, and under the limits of its container or service (`memory.max` and `memory.high`, control groups of version 2), for that and what is held there by then, by this program and by others under the same limit, less the files the system can drop. At its start it says how much is locked; where there is no room or the system refuses, it says so and runs as without the option. **What it takes later is not in that sum**: conversations grow (`-c`, about 2.2 GB for one of 48,000 tokens), requests that run beside others take their own (`-R`), and a container or service whose limit does not hold them beside the locked weights is ended by the system. The start waits until all of it has been read. The lookup tables are left out, except as the copy that `-P` makes, and the states of the conversations too. Not in the macOS build | off |
| `-G` | the sampler without its short cuts ([D63](decisions.md#d63)): every logit is compared alone and, under a grammar, every token is put to the grammar's reader. The answers are the same; the test suite uses it to check that | off |
| `--lora <file>` | Load a Qwen4 GGUF LoRA adapter at scale 1. Up to eight adapters, applied in the order in which they are given; other options may stand between them. | off |
| `--lora-scaled <file> <scale>` | Load a Qwen4 GGUF LoRA with an explicit finite multiplier (including negative or zero). Repeat alongside `--lora`. | off |

LoRA adapters are loaded at startup and must target tensors in the same base model.
A and B may use F16, BF16 or F32, with ranks from 1 through 8192. The effective
coefficient is the CLI scale times alpha/rank when alpha is present and nonzero,
or the CLI scale alone otherwise. The coefficient multiplies the result of B(Ax).

All model matrix products, including the MoE router, the individual routed expert
matrices, shared experts, hyper-connection, attention, indexer, PLE, MTP, and output
head, share this implementation. The draft head takes its adapter rows from the
same dynamic token ID maps as its base weights. Embedding and PLE n-gram tables use
the lookup form of GGUF LoRA. Depthwise SSM and PLE convolutions materialize only
their small updated weights at startup. Unsupported targets, missing pairs and
incompatible dimensions are errors. The packed base matrices keep their original
quantization, while mapped adapter matrices are read in their stored precision.

Example with two adapters:

```sh
./inferasm -s gain --lora first.gguf --lora-scaled second.gguf 0.5 serve 8189 model-00001-of-00002.gguf model-00002-of-00002.gguf
```

The kept-conversation identity includes the ordered adapter files and scales. Use a
separate `-k` path when serving another adapter combination.


`python3 tools/ids_text.py <model.gguf> <a.ids> [<from> [<to>]]` prints the text of saved
token ids; with a second `.ids` file in place of the range it prints how many tokens the two
prompts share and the text on both sides of where they part.
`python3 tools/replay.py prep|run|sample|prompt <port> [<directory> [<count> [<list>]]]` sends the saved
requests that end a conversation to a test server again: `prep` to compute their state
once into a `-k` file; then, on any build started with that file, `run` to time 200 new
tokens in each of those contexts at temperature 0, `sample` the same with the sampling
the requests ask for and the seeds 1 to 4 (it prints a hash of every answer, which must
not differ between builds), and `prompt` to time a new message of 5,000 characters at
the end of each conversation. The tool takes the `<count>` shortest conversation ends
of the directory (3); a server that still saves requests there changes that choice, so
`prep` writes the names it chose to `<list>` and the other modes read them from it.

The draft block that Qwen updated on 2026-12-07 proposes better drafts than the one in the
model files of that week: 6 to 7% more tokens per second on new text, the same on text
that repeats. Unsloth publishes it as `MTP/mtp-Qwen4-35B-A3B-Q5_K.gguf` (1,685,523,936
bytes, sha256 `b35fce58d49dcfea1d8eb4907b2a7791d4fed3de5f309113b95b81613ca590dc`), with the same weight formats as the old block, so a
draft costs what it cost before; `-M` takes only its block 40 and keeps the model's
embeddings and output layer. A file of kept conversations (`-k`) written with another draft
block is not read (the block's keys are part of a conversation's state).

The table of `-s gain` belongs to the draft block it was counted on. A file with another block
can bring its own as the key `inferasm.gain.cal`: an array of 52 float32, the share of drafts
that are right in four rows (depth 1, 2, 3, and 4 or deeper) of thirteen classes of the
probability the head gives. Every command that loads the file then prints `inferasm: the draft
block's file brings the table of -s gain`; without the key, or with a key of another form, the
engine's table is used. The key is read from the file of `-M` only
([D85](decisions.md#d85)). A file written before D107 has it as `q4asm.gain.cal`, which is
taken as well; of two such keys in one file the first counts, under either name.

The draft head scores 32,768 of the 248,320 tokens ([D86](decisions.md#d86); 65,536 before). More than
40% of the tokens of Turkish prose lie above the lowest ids, so without a list
a Turkish answer gets a draft for little more than half of its tokens.
`data/draft-ids.txt` lists 24,313 tokens, two lists taken in turn: the 8,426 tokens of a mixed text (the
answers of the server to the 28 prompts of `data/draft-prompts.json`, Turkish, English and code, and ten
articles of the Turkish Wikipedia), and the tokens of the server's answers to the synthetic requests the
block of [D85](decisions.md#d85) was trained on, the most frequent first. The order counts: the first
14,336 are in the part of the head that every draft step computes. The first list alone gave Turkish prose
9% more tokens per second when it came, with code and English where they were. Whatever the list, the server gives the last 2,048 rows to
the tokens of the prompts it receives that the head does not hold, so the names and
words of a conversation can be drafted in its answers ([D57](decisions.md#d57)). `-F` does not change what a conversation keeps, so a file of
kept conversations stays valid. Another list can be made from other texts with
`python3 tools/draft_ids.py ./inferasm <model files> -- <text files> > ids.txt`.

## Converting BF16 matrices to Q8_0

Some model files hold the matrices of the hyper-connections and of the state-space part in
BF16. The engine multiplies BF16 with its float kernel; Q8_0 rows whose length is a multiple
of 256 go through the faster integer kernel. `tools/q8_convert.py` (Python with NumPy)
converts them ([D95](decisions.md#d95)):

```bash
python3 tools/q8_convert.py plan MODEL...              # what would change, sizes, errors; writes nothing
python3 tools/q8_convert.py write OVERLAY MODEL...     # a small file with the converted matrices alone
./inferasm serve 8189 OVERLAY MODEL...                    # the overlay goes BEFORE the model
python3 tools/q8_convert.py verify OVERLAY MODEL...
```

The engine takes the first tensor of a name, so an overlay behind the model changes no
result, and no message says so. MODEL... are all files of a split model, in their order.
`--whole` writes a complete model instead (of a split model every file, as
`OUT-00001-of-0000N.gguf`); `--floats` converts F16 and F32 matrices too; `write
--max-error P` refuses a matrix with a relative error above P per cent (2). The tool replaces
no file, writes to `NAME.part` and compares the result before it gets its name. A file with
a key or a tensor that is there twice is refused. An overlay names its rule and the files it
was made from in three keys, `inferasm.q8.*`; one written before D107 has them as
`q4asm.q8.*`, and `verify` takes it as it is.

With an overlay the original matrices are still copied into memory when the model is loaded,
though no product reads them, and they count when the engine decides whether the memory is
enough for a copy of the experts; a whole file avoids both. With `-M` the draft block comes
from the file of `-M`, whatever the overlay holds. `-q` stores Q8_0 matrices in fewer bits,
the converted ones too. Another overlay, or one written again, makes the server read kept
conversations anew, as another model file does.

The conversion loses precision. What was measured and tested is in
[machines/dl360p.md](machines/dl360p.md#the-served-model-from-2026-12-25-to-2026-12-29), for one model
and one machine; on AVX2, AVX-VNNI and ARM the gain has not been measured.

## Other commands

| Command | Use |
|---|---|
| `env`, `version` | the machine and the build ([The machine](#the-machine)); without options and files |
| `tokenize <text> <files>` | token ids of a text |
| `gen2 <n> <text A> <text B> <files>` | n greedy tokens after each of two prompts, both sequences in one pass; `gen2s` the same with a pass for each (tests) |
| `gen4 <n> <text A> <text B> <text C> <text D> <files>` | the same for four prompts; `gen4s` with a pass for each (tests) |
| `gen <n> <text> <files>` | n greedy tokens after a raw prompt (no chat template), then draft counts, a checksum of the state, and timers; with another model the tokens and their text ([With another model](#with-another-model)) |
| `fwd <dump or -> <id,id,..> <files>` | run token ids, print the argmax per position and timers |
| `fwd-route <dump or -> <ids> <experts> <files>` | as `fwd` with the experts forced (tests) |
| `render <request file> <files>` | the prompt a chat request becomes, as text (tests) |
| `toolcall <request file> <text file> <files>` | the `tool_calls` element for a tool-call text of the model (tests) |
| `decide <request file> <files>` | the answer of `POST /v1/systemone` to the document of the file ([Decisions](#decisions)) |
| `embed <text> <files>` | the vector of the text, with a model trained for embeddings ([Embeddings](#embeddings)) |
| `template <chat template> <file of requests>` | the prompts that a chat template writes, without a model ([below](#what-a-chat-template-writes)) |
| `[-b N] bench-mv <tensor> <n> <files>` | the product of every tensor with the shape and type of the named one, n rounds, then the timers: bytes and cycles per element type (speed work); with `-b N` each product has N activations, as in a batch of N tokens |
| `list`, `dequant`, `test-linear`, `test-exp` | checks of the early milestones |
| `test-math <file of f32>` | the functions of `math2.s` and `vec.s` on the numbers of a file (at least 40), as raw f32; the order is above the command in `main.s` (T-MATH) |
| `test-linear-at <tensor> <first> <count> <files>` | deterministic product for a partial row range in one matrix/expert, including LoRA |
| `test-lookup <tensor> <row> <files>` | a dequantized embedding row, including LoRA |

The numbers behind a command (`gen <n>`, `dequant <tensor> <max>`) are whole numbers in
decimal, as those of the options: with anything else in the word, or beyond 64 bits, the
program ends with the usage text and exit status 1 before it opens a file. So it does for 0
rounds of `bench-mv` and 0 rows of `test-linear-at`. The ids of `fwd` and `fwd-route` are
such numbers below 2^32 with single commas between them; one comma may follow the last. The
port of `serve` has limits and a message of its own.

### What a chat template writes

`template` runs the chat template in its first file, a program in the language Jinja, by an interpreter of its own
([D154](decisions.md#d154)). Each line of the second file is a JSON object with the variables: `messages`, `tools`,
`add_generation_prompt`, `bos_token`, `eos_token` and whatever else the template asks for. `serve` uses the interpreter for a file whose template
is not [among the known ones](#another-chat-template); what it gives the template is said there.

```sh
echo '{"messages": [{"role": "user", "content": "Hello"}], "add_generation_prompt": true}' > requests
./inferasm template template.jinja requests
```

For every request it writes a line `0 <bytes> <steps>`, the prompt, a map with a byte for each byte of the prompt (1 where the client
wrote it, 0 where the template did) and a line feed. Where the template refuses the request the line is `1 <bytes> <steps> <line of the
template>`, and the reason follows. A template that cannot be read ends the program: `inferasm: the chat template, line 12: ...`.

The text is the one jinja2 writes as transformers and llama.cpp set it up (`trim_blocks`, `lstrip_blocks`, `break` and `continue`,
`tojson` without escapes for HTML, `raise_exception`, `strftime_now`). It differs, or is refused, here:

- `include`, `import`, `extends`, `block`, `call`, `raw`, `with`, the operators `/` and `**`, and a filter, a test or a method that no
  published template of [D153](decisions.md#d153) needs are refused when the template is read, also in a part that would never run. (A filter or a
  test that is named in a text, as in `map('upper')`, is looked for when the template comes to it.) So is a template that is not UTF-8, and one with half of a character pair (`'\ud800'`) or the name of a character (`'\N{BULLET}'`) in a text.
- Whole numbers go from -2^62 to 2^62 - 1; what would leave that is refused. A fraction can be compared, sorted and written, and is written in
  the letters it came with (`1.50` and `1e3`, where jinja2 has `1.5` and `1000.0`); to compute with one is refused, and so is `-1.5`. A whole number of more than 18 digits
  is held as such a number, and compared as a fraction is, to about 16 digits. One of more than 100 letters in the request is refused. `int` does not know `'1_000'` and
  `'1e3'` in a text and refuses them, and so it does with the digits of other scripts.
- A list times a number, the operator `%` with a text on its left, `<` and `>` between lists, `for a, (b, c) in …`, and `tojson` of an object with a key that is neither a text nor a
  whole number are refused.
- Methods that change a list or an object (`append`, `update` and the like) are read and refused when they are called, as jinja2's sandbox does.
- `items()`, `keys()`, `values()` and `range` give lists, and are written as lists. What `map`, `select`, `reject`, `selectattr`, `rejectattr`, `items`, `unique` and `reverse`
  give can be gone through once and has no length, as in jinja2; after a `break` the rest of it is gone, too. Here it is
  computed at once and a loop takes it whole, so that a filter made from it has its values even when it is gone through first, and a loop goes on when its body
  looks into the one it goes through. The name and the arguments of a macro cannot be asked for, and a parameter
  that is given twice is refused, also where the macro has `kwargs`. A macro takes no more arguments than it has names for, also where it reads
  `varargs` or `kwargs`. A parameter with the name `caller` is one like the others. `','.join(x)` with a variable that is not there is
  refused, where jinja2 writes nothing.
- A variable of the request that an inner block (`for`, `filter`, `set`) reads in front of a later `set` of the same name outside of it has the
  request's value; jinja2 has none there.
- `strftime_now` gives the time in UTC, in English, and refuses a letter that no published template uses.
- `upper`, `lower`, `capitalize` and `title` know the letters of Latin (but not those for phonetics, nor `ŉ` and the signs for kelvin and ångström), Greek (but not
  the archaic ones and the sign for ohm), Cyrillic and Armenian; other letters stay as they are, a Greek sigma at the end of a word becomes the common one, and of the letters whose capital is
  two letters only `ß` is known. A list written as text shows a character that Unicode has not given
  away yet as it is, where Python writes its number.
- `tojson(indent=…)` takes 0 to 1,000.
- A prompt may take 67 million steps (less than a second to about three, by what they are), 64 MB of texts, 32 MB of output and 128 MB of lists; a `range` has at
  most 100,000 numbers; expressions, blocks and calls may stand inside one another 1,000 deep when they run (a macro that calls itself in an `if` comes about 330
  deep) and 200 deep in the template, where each `elif` counts as a block in the one before. Beyond that the request or the template is refused, and the next one is answered.

The map has a 1 for a number that the client sent and for one that was computed from it. The members `bos_token` and `eos_token` of a request count as the template's:
they stand for the model file's.

### With another model

`serve`, `gen`, `decide` and `fwd` also take model files of the architectures `llama`, `mistral3` ([D139](decisions.md#d139)), `qwen2`, `qwen3`, `qwen35`, and since
[D119](decisions.md#d119) `smollm3`, `granite`, and with experts `qwen2moe`, `qwen3moe`, `granitemoe` and `llama`
([Other models](architecture.md#other-models), [D106](decisions.md#d106), [D110](decisions.md#d110)), with matrices of the
types named below:

```bash
./inferasm serve 8191 <model.gguf>
./inferasm gen 32 "The capital of France is" <model.gguf>
./inferasm fwd - 1,2,3 <model.gguf>
```

`serve` is the chat server of [Server](#server) with such a model ([D113](decisions.md#d113)): the same
routes, streams, `stop`, `response_format`, `max_tokens`, sampling settings, `usage` and ending. What
is different:

| | With another model |
|---|---|
| The prompt | The server knows 667 published chat templates by their hash, and writes the prompt itself in the form that was compared with jinja2 for each; a template that is none of them is [run](#another-chat-template) ([D154](decisions.md#d154)). The forms are **ChatML** (`<\|im_start\|>`), with the system text the template has for a conversation without one, whatever that text is; **Qwen3's**, the same with the reasoning, and **Qwen3.5's**, which opens it in the prompt, in the versions that Qwen3.6, Qwen3.8, Ornith and Unsloth made of it ([D130](decisions.md#d130)); **Llama 3's** (`<\|start_header_id\|>`), from 3.1 on with its two dates, today's (UTC) where the template asks for it; **Granite's** (`<\|start_of_role\|>`, 3.0 to 4.1), with the system text its template has for a conversation without one; **SmolLM3's**, ChatML behind a system turn that says the date and whether to reason ([D124](decisions.md#d124)); **Granite 4.2's**, ChatML with a system turn always and an empty reasoning before the answers to earlier questions ([D126](decisions.md#d126)); **DeepSeek-R1's** (`<｜User｜>`, `<｜Assistant｜>`), those of its distillations of Qwen and Llama and of R1-0528-Qwen3-8B, which write the system text without a mark ([D135](decisions.md#d135)); **Mistral's** (`[INST]`), of Nemo and of most of the models with the tokenizer `tekken` after it (Mistral Small 3 to 3.2, Ministral 3, Magistral, Devstral, Voxtral's text part, and what was made of them; not that of Magistral Small 2506, for one, and files of one model from different makers can have different templates), with the system text of the template for a conversation without one, whatever it is, none too, and today's date and yesterday's (UTC) where the published template has them in it (all of them stay, or none does); Nemo's writes a system text into the last question, and leaves it out when the last message is an answer ([D136](decisions.md#d136)); and 286 **plain** ones, which do no more than put texts around the messages and the reasoning of earlier answers: Zephyr's, Vicuna's, Alpaca's, those of Mistral 7B, Mixtral, TinyLlama, Yi and Phi-4 among them ([D143](decisions.md#d143)), and those of MiniCPM5, QwQ, INTELLECT-2, Falcon 3, Tulu 3 and Mistral Small 2409 ([D146](decisions.md#d146)). Where such a template does not read a system text, that stands at the beginning of the question behind it, as llama.cpp does it, with a line feed between. Some things are not as the template has them: a message with `content` null is empty (some write "None", DeepSeek-R1's leave the message out), a conversation that a template refuses for the order of its roles is answered, and so is one of a system text alone, behind which some of Granite's begin no answer. Nemo's writes nothing at all for one of a system text alone: it is answered from the token before a text, or with status 400 when the file names no such token. A file without a template ends the program at the start |
| Roles | `system` (or `developer`), `user` and `assistant`, and `tool` where the server has tools; another one is answered with status 400. The letters of a mark inside a message are text |
| Tools | with the templates that have the form of Qwen2.5 and Qwen3 (Hermes's: a call is a JSON object between `<tool_call>` and `</tool_call>`) or that of Granite 4.0 and 4.1 ([D129](decisions.md#d129)), and since [D130](decisions.md#d130) those of Qwen3.5 and its successors and of Granite 4.2, whose calls are the XML of the language model, and since [D132](decisions.md#d132) those of Qwen3-Coder, since [D133](decisions.md#d133) those of Llama 3.1 and 3.2, and since [D137](decisions.md#d137) those of Mistral since Nemo that write them, and since [D147](decisions.md#d147) 27 plain ones whose calls are Hermes's (QwQ's, MiroThinker's, MiniCPM-V 4.5's, INTELLECT-2's) and since [D149](decisions.md#d149) nine whose calls are XML (that of MiMo-V2.6-Distill-Qwen-9B, seven of MiniCPM5's and Nanbeige4.3's) and since [D151](decisions.md#d151) 16 whose calls are Llama 3's (those of fine-tuned Llama 3.1 to 3.3 whose template says another date, or none, or trims other texts) and since [D152](decisions.md#d152) that of Mistral Small 2409 (also Mistral Large 2407's, and that of many models made from the two), and since [D153](decisions.md#d153) 47 more that have one of these forms, together 255 of those the server knows: `tools`, `tool_calls` and messages of the role `tool` stand in the prompt as the template writes them, and calls come back in `tool_calls`. `tool_choice` takes `auto`, `none`, `required` and a named function, for which the prompt opens the call; the reasoning is off then. A name of 200 bytes and more opens it without the name. `parallel_tool_calls: false` ends the answer behind its first call. **Calls in XML are held to the tools** by the grammar of the language model: the name is one of the list, what is required is there, the values are of the types the schema names, and behind a call comes another one or the end. An optional parameter may come twice. A list that does not fit the grammar's table ([limits](#limits)) is reported on stderr, and the calls of that answer are held to nothing; `tool_choice` with a function that is not in the list opens a call of it, which nothing holds either. A name with a `>` in it cannot be read back: these forms end a name with that sign. **So are those in JSON** since [D131](decisions.md#d131): `name` stands before `arguments`, the name is one of the list, the keys are the parameters of that tool, each once (any key where the schema has `additionalProperties` true or an object, or is an object that is not empty and has neither `properties` nor `additionalProperties`), what is required is there, and a value has a type that the schema names, also under another key where `additionalProperties` is a schema (such a key can come twice). What is inside a value is not held to its schema, and the keys may come in any order, where `llama-server` holds both. A name of a tool or a parameter that JSON writes with an escape (a quotation mark, a backslash, a control character) or that is not UTF-8, and a tool with an empty name, switch the grammar off for that request, and stderr says so. What stands between the marks and is no JSON object with a `name`, or in XML no whole `<function=…>`, is given as text, marks included; so is a call that `max_tokens` cut, with the `finish_reason` `length` when no whole call stands before it. An object that is whole is a call without its closing mark too, at the end of the answer or before the next `<tool_call>`. Behind a call a token of white space alone is left out. `arguments` are the letters the model wrote, or in XML the parameters as an object, a value as JSON where the schema lets it be that and else as a string; `{}` when there are none. Granite 4.2's template leaves out a tool whose function has `defer_loading` true; the server does too, but a call of it is allowed. In the prompt a number stands as the client sent it, where jinja2 would write `1000.0` for `1e3`. Qwen3-Coder's templates write no JSON for the list but each function out, key by key, and what is no text there as Python writes it (`True`, `['string', 'null']`); each of them shows other keys of a schema, and the server shows what the one in the file does. A few characters above U+00FF that Python writes as escapes in such a list stand there as they are (letters no script uses yet, some marks of direction). Unsloth's templates of Qwen3-Coder fail on a function without `parameters` and on a schema that is no object; here such a tool stands without them. An `enum` or `required` that is no list, which those templates take apart letter by letter, is left out. An answer in JSON (`response_format`) calls nothing. **Llama 3.1's and 3.2's**, and those of the 16 plain templates, have no marks: a call is the whole answer, `{"name": …, "parameters": …}`, with `"type": "function"` before the name or without, and behind `<|python_tag|>` or not. So an answer that begins with such an object is a call, one at most, and any other text is an answer, also JSON of another shape; in a stream the first tokens of an answer that begins with a brace come together. More than 32 blanks or line feeds in a row before the name make it a text, unless a list of tools could not be held. The tools stand before the text of the first message behind the system message, and that message becomes the user's; without one the request is answered with status 400, as the template refuses it. These templates take one call in a message and drop the text beside it; the server gives each of several calls a turn. What a tool gave stands there as a JSON string. The tools that Llama 3.1 has of its own (`brave_search`, `wolfram_alpha`, the code interpreter) are not offered to it. **Mistral's** have a mark before each call, `[TOOL_CALLS]`, and none behind it. Nemo's writes one array, `[{"name": …, "arguments": …, "id": …}, …]`, and Mistral Small 2409's the same behind a blank; Mistral Small 3.2's `NAME[CALL_ID]ID[ARGS]{…}` for each call; the others (Magistral, Devstral, Voxtral) `NAME[ARGS]{…}`. The marks `[CALL_ID]` and `[ARGS]` have no name in the vocabulary of many files, and are read and written as letters there. These models are used to ids of nine letters or digits, so the server gives such ones, and the model's own where it wrote one; of a longer id that a client sends, some of the templates show the last nine characters and some all, and so does the server, and one that is missing is left out, or empty with Nemo's, where a template would refuse the request. The tools stand where the template has them, behind the system text or before the last question, but once: some templates write them again before every earlier question with the same text, and Unsloth's of Mistral Small 3.2 in other places too (a conversation that begins with an answer that has calls shows none unless it ends with a question, or with what a tool gave and has a question or a later answer without calls). Where the name stands without quotation marks, in the two other forms, a tool whose name has a `[` in it or a blank at an end switches the grammar off for that request, and stderr says so. An element of Nemo's array that is no call is given as text, with what stands behind it. Mistral Small 3.2's, Nemo's and Small 2409's leave out the text that an earlier answer had beside its calls (Unsloth's keep it). **MiMo's** calls are the XML of Qwen3.5's without the line feeds, `<tool_call><function=NAME><parameter=KEY>VALUE</parameter></function></tool_call>`, and **MiniCPM5's** `<function name="NAME"><param name="KEY">VALUE</param></function>`. A line feed beside a value is part of it there. Both are held to the tools as the others in XML are, but the parameters may come in any order, and each of them once. In MiniCPM5's a text with `<`, `&` or a line feed stands in `<![CDATA[` and `]]>`, and any other value as Python writes it (`True`, `None`); what the model writes is read with that mark and without, and a value has to be JSON (`true`, `null`) where the schema allows no string. A tool or a parameter whose name has a `>` in it (MiMo's) switches the grammar off for that request. Two words of these templates are only text here: `<tool_def_sep>` in a system text, where a template puts the tools in its place, and `<tool_sep>` in an answer with calls, where it ends the text. And in a list or an object that an earlier call of MiniCPM5's had, a character that Unicode has not assigned (U+0378, say) stands as it is, where Python writes its number. With some templates (29 of the 155) a request with tools needs a system message, and is answered with status 400 without one: their text for that case is not known to the server. With a template that is [run](#another-chat-template) they work if its calls have one of these forms, but for Llama 3's. With every other one (that of Llama 3.0, Granite 3, SmolLM3, DeepSeek-R1, those of Mistral that write no tools, as Mistral Small 3's and 3.1's) a request with `tools`, or with a message that has `tool_calls`, is answered with status 400; with `tool_choice` `"none"` the tools are ignored |
| Reasoning | only for Qwen3's form, SmolLM3's, Granite 4.2's, DeepSeek-R1's, Magistral's, those of Granite 3.2 and 3.3 and the plain ones, off unless the request asks for it (`enable_thinking`, `reasoning_effort` and the other ways above), then in `reasoning_content`. How much effort is asked for makes no difference but for Granite 4.2, whose template tells the model when it is `low`, and Qwen3.8, whose system turn begins with a sentence for `low` and another for `xhigh` and has none for `medium`; `high` counts as `xhigh` there, and so does a request that only turns the reasoning on. The server writes these only where the answer may reason, not with `enable_thinking` false or for a JSON answer. Granite 4.2's settings `low_effort` and `truncate_history_thinking` are not read, nor is `preserve_thinking` of the Qwen3.5 family. The reasoning of answers to earlier questions stays in the prompt with Ornith and Qwen3.8, and is left out with the others, as by the templates themselves, where `llama-server` keeps it unless told otherwise. A template without that switch (Qwen3-2507) leaves it to the model: what it writes between the marks is in `reasoning_content`, asked for or not. One that always closes the reasoning (Jan-nano) gets none, whatever the request says, and one that always opens it (Qwen3-Thinking-2507) always reasons. DeepSeek-R1's have no switch either: some of them open the reasoning and some leave it to the model, by the template of the file; `enable_thinking` false changes neither. For a JSON answer and a decision an opened one is closed at once. Of the plain templates 26 know `enable_thinking` and write another prompt with it; they too get the one without unless the request asks for reasoning, also with the 17 that would ask for it when nobody does (MiMo's distillation) and the 8 that would leave it to the model then (MiniCPM5). The other 260 leave it to the model or always open it, as above ([D146](decisions.md#d146)). With SmolLM3 a system text that holds `/think` or `/no_think` has the last word, as in its template, but for a JSON answer and a decision, which have no reasoning. Granite 3.2 and 3.3 are asked by a text that their template adds to its own system text, so a request with a system text of its own gets no reasoning from it; `chat_template_kwargs.thinking`, the template's name for the setting, has the last word, but for a JSON answer and a forced tool call, which have no reasoning. Their marks (`<think>` and `<response>`, or the headings `Here is my thought process:` and `Here is my response:`) are left out, and an answer that begins with none is given as it is ([D127](decisions.md#d127)). What a model of Mistral's writes between `[THINK]` and `[/THINK]` at the beginning of an answer is in `reasoning_content`, asked for or not, where the vocabulary has both marks ([D137](decisions.md#d137)); its templates have no switch, and leave the reasoning of earlier answers out of the prompt. What such a mark says later in an answer is left out like the other marks of a model. With the other models an answer that begins with white space and only then opens its reasoning gives it as content |
| Defaults | temperature 0.8, `top_k` 40, `top_p` 0.95, `min_p` 0.05, those of llama.cpp; `general.sampling.*` of the file is not read |
| Context | `context_length` of the file, at most 32,768 tokens. A longer prompt gets status 400 with the code `context_length_exceeded`; an answer that reaches the end of the context ends with `finish_reason` `length` |
| Requests | one at a time; the others wait in the queue, and `/health` and `/v1/models` are answered meanwhile, between two batches of a prompt: a batch that took more than a second is followed by a smaller one |
| Kept conversations | besides the current one as many as `-c` says, 3 without it. A request that goes on with one of them reads only its new tokens, and one that shares its beginning (the same system text) reads the rest. A model of the architecture `qwen35` can go back only to where the last answer's turn began, or to the end of what it has read: a request that shares less is read from its start. The memory of a conversation is filled as it grows and is not given back; the start says how much each may take, and `-c 1` keeps the fewest. When all places are in use, the conversation used the longest time ago gives way, also to a question that was edited and asked again. `-k` is refused: they are not written to a file |
| `/v1/models` | `general.name` of the file, or the architecture |
| Decisions | `/v1/systemone` and the command `decide`, as with the language model ([Decisions](#decisions), [D120](decisions.md#d120)) |
| Other routes | `/v1/embeddings` status 501 |

A file with a `pooling_type` makes the same command a server for [embeddings](#embeddings).

#### Another chat template

A template that is none of the 667 (that of another format, or one that a fine-tuned model changed) is run for each request, since
[D154](decisions.md#d154), by [the interpreter](#what-a-chat-template-writes). The prompt is the one that jinja2 writes with the same
variables. What the template gets, and what differs from the known forms:

- **Messages** with a `role`, a `content` that is a text, and the reasoning of an earlier answer in `reasoning_content`. A `developer` is a
  `system`. The parts of a `content` that is a list are put together without anything between them, `content` null is an empty text, and what is
  no text at all is written as jinja2 writes it (`True`, not `true`).
- **System texts.** The server tries at the start what the template does with them. One that drops or refuses a system text that is not at the
  beginning, or a second one there, gets all of them as one in front, with an empty line between. One that takes none gets
  them at the beginning of the first question, with a line feed behind.
- **Marks.** A mark is a token where the template writes it. The same letters in a text of the client stay text.
- **Variables.** `chat_template_kwargs` are variables of the template, but for `messages`, `tools`, `add_generation_prompt`, `bos_token` and
  `eos_token`, which are the server's. `enable_thinking` and `thinking` say what the request asks for ([Server](#server)); where the
  vocabulary has no token `<think>` and `</think>` only `chat_template_kwargs` can set them. `reasoning_effort` is there if the template asks for
  it, with a word that stands in the template: where it has none of that name, the next one it has (`xhigh` for `high`, `high` for `medium`).
  Where the template has no other switch the model may reason unasked: an effort counts there even beside `enable_thinking` `false`, and `none`,
  if the template has no such word, leaves what it writes by itself.
- **Reasoning** goes to `reasoning_content` where `<think>` and `</think>` are tokens, asked for or not; other marks stay in the answer. Whether the
  prompt has opened it already is looked up in each prompt: some templates do it for some conversations alone.
- **Refusals.** What the template says with `raise_exception` is the message of status 400, at most 300 bytes of it, and so is a
  conversation that takes the template past the [limits](#what-a-chat-template-writes). The next request is answered.
- **The end of an answer** is the token that the template writes behind one, and those that the file names (otherwise with channels: next item).
- **Channels** ([D157](decisions.md#d157)). Where the template writes `<|channel|>final<|message|>` in front of an earlier answer, as gpt-oss's does, and `<|start|>`, `<|channel|>`, `<|message|>` and `<|end|>` are tokens, the channel `analysis` of an
  answer is its reasoning, `final` and `commentary` are its text, and their marks go to nobody. Parts of the same kind have an empty line between them; reasoning behind a text is
  left out. `<|end|>` ends the answer, but not behind `analysis` and `commentary`; `<|return|>`, `<|call|>` and the ends that the file names end it anywhere.
  A blank behind a mark is of neither where the tokenizer puts one there or the model wrote one behind `<|channel|>`. An answer that begins with no mark, nor with `to=`, is text, without
  the white space in front of it. Such a model reasons unasked. An answer that must be JSON, and a decision, begin in `final`.
- **Tools** work where the template shows them and writes a call in a form that the server reads. That is tried at the start, with a
  conversation that has a tool and a call of it: the JSON of Hermes, the XML of Qwen3.5, of MiMo or of MiniCPM5, or one of Mistral's four, or a message in a channel (below).
  A template that writes Qwen3.5's with quotation marks around a text has them, too ([D156](decisions.md#d156)): a value in an answer that is a whole JSON
  string is the text in it.
  Everything about the answer, the grammar, `tool_choice` and the ids is then as [above](#server) for that form, and what stands in the prompt is
  the template's matter. The mark that opens a call must be a token of the vocabulary, and `</tool_call>` too where the form has it.
  With any other template (Llama 3's calls, which have no mark, are among them) a request with `tools` is
  answered with status 400, also with one that writes a mark of its own in front of the calls (`<tool_calls>`), and one that loses the tools or the system
  text when a request has both. So is a request without a system text where the template shows the tools only behind one.
  - **In a channel** ([D160](decisions.md#d160)), as gpt-oss and llm-jp's models: `<|start|>assistant to=functions.NAME<|channel|>commentary <|constrain|> json<|message|>{…}<|call|>`.
    The name may stand behind the channel's as well, and `<|constrain|>` and the word behind it may be missing. More calls stand behind `<|end|>`, but where the template
    writes the first call of a message alone an answer has one. A call that is cut or has no object for arguments is text, `to=functions.NAME<|message|>` and what followed.
    With `tool_choice` `none` the arguments of a call that the model makes all the same are text. `<|call|>` must be a token, and the prompt must leave the channel to the model.
    A name with a blank, a `[` or a `<` in it does not fit there: the calls are not held to the list then. The reasoning of an earlier message is there for the template as
    `thinking`, too, but not beside a text in a message with calls. llm-jp's templates refuse a tool without a `description`.
  - A tool of the `type` `function` goes to the template as it was sent. Of any other the function alone goes there, as `{"type": "function", "function": …}`.
  - `arguments` go to it as an object, or as the JSON text of one if the calls have the right form only then. A text that holds no object stays one, which a
    template writes as a JSON string or refuses; where the parameters stand one by one there are none then. An empty text is no arguments, `{}`.
  - Before a call that must be made (`tool_choice`) only `<think>` is closed. Another mark that the template opens there stays open.
  - What becomes of a later system text is tried without tools. A template that drops one only when there are tools does so here.
  - A call without a name has an empty one, and what is no object is no call. With Mistral's calls an `id` that is missing is an empty
    text, and of a longer one than nine characters the last nine are left where the template refuses it.
- A stream that waits for its turn gets no head early: whether the template takes the conversation is known only when it has run.

A template that the interpreter cannot read ends the program at the start, with the line and the reason:
`inferasm: the chat template, line 5: a filter that this program does not know`. If the model was trained with a known form all the
same, give the file the template of the model it comes from, with a tool of llama.cpp's `gguf-py`, which writes a second file:

```bash
gguf-new-metadata --chat-template-file qwen2.5.jinja model.gguf model-known.gguf
```

A template can be added to the table where jinja2 writes one of the eight forms with it:
[`tools/chat_templates.py`](../tools/chat_templates.py). One that only puts texts around the messages needs no form of its own:
[`tools/plain_templates.py`](../tools/plain_templates.py) finds the texts.

`gen` prints the ids of at most n tokens, each as soon as it is there, the most likely one every
time, and on the lines behind them the text they stand for. It ends early behind a token that ends
a text: one that the file names (`tokenizer.ggml.eos_token_id`, `eot_token_id`, `eom_token_id`) or
one called `<|eot_id|>`, `<|eom_id|>`, `<|end_of_text|>`, `<|im_end|>`, `<|endoftext|>`, `</s>`,
`<|fim_pad|>`, `<|repo_name|>` or `<|file_sep|>`, as in llama.cpp, which knows more names for other models; its id is
printed, its name is not. The text is taken as it is: no chat template is put around it, and the
name of a special token in it is text. Where the file asks for a token before every text
(`tokenizer.ggml.add_bos_token`; without that key, the files with the tokenizer `llama-bpe` (or `llama3`, `llama-v3`), `falcon3`, `tekken` or SPM do, as in
llama.cpp) `gen` puts it there; `tokenize` prints the ids of the text alone. The text is read in batches of
128 tokens, or of `-b`; so does `serve`. `gen` draws no token: sampling is in the server.

`tokenize`, `gen` and `serve` know the tokenizers `qwen2` (the Qwen2 and Qwen3 files; `deepseek-r1-qwen` is the same), `llama-bpe`
(Llama 3), `qwen35` (Qwen3.5), `smaug-bpe` (SmolLM3; `dbrx` in Granite 4 files is the same), `refact` (Granite 3), `granite-docling` (Granite 4.2), `tekken` (Mistral since Nemo; `pixtral` is the same) and since [D149](decisions.md#d149) `minicpm5` (MiniCPM5). Since [D150](decisions.md#d150) also `smollm` (SmolLM2), `falcon3` (Falcon 3), `seed-coder` (Seed-Coder), `megrez` (Megrez), `trillion`, `gpt-2`, `llama3` and `llama-v3`. Since [D140](decisions.md#d140) they
know the tokenizer SPM too, which files have whose `tokenizer.ggml.model` is `llama`: Mistral 7B, Mixtral, Mistral Small 22B, TinyLlama, Yi, EuroLLM and others. A text there begins with a blank of its own, unless the file
says no. Names of special tokens in a text are text, as with the others; llama.cpp makes the token of them if the file calls it one that a user defined. `serve` takes them where it knows the chat template, which is so for the most downloaded since [D143](decisions.md#d143). `fwd` prints the most likely next token after every token, as ids. With a file name in the place of `-` it writes the embeddings, what both halves of
every block add, the stream after every block, and the logits. `-t`, `-b` and `-l` count, the options about the weights and about drafts change nothing, and the
timers are not printed. At the start the matrices are copied into private memory, as those of the language model
are, if the machine has 1.5 times that much memory and the control group may have it ([D188](decisions.md#d188)); else, and with `INFERASM_MEM=file`, they are read from the
mapped file, slower and with the same result ([D115](decisions.md#d115)). The types are those `list` reads, with Q5_0 and Q5_1 among them, which `llama-quantize` writes
in the place of Q4_K and Q5_K where a row is no multiple of 256 (Qwen2.5 0.5B as `Q4_K_M`). These two are
Q8_0 rows in memory, about 1.5 times their bytes in the file, without loss. The limits: 256 blocks; 32,768 for the width of the stream, of the feed-forward
part and of all heads together ([D118](decisions.md#d118)), 256 heads, both widths a multiple of 8, a head of 16 to 512 values and a multiple of
16, a vocabulary of 1,048,576. With experts: 256 of them, 8 used by a token (fewer where an expert is wider than 8,192), widths that are multiples of 8. By their published sizes Llama 3 to 3.3 from 1B to 70B, Qwen2.5 and Qwen3 up to 32B
and Qwen2.5 72B are within them.
Real files that were compared with llama.cpp: Qwen2.5 0.5B and Llama 3.2 1B as `Q4_K_M` and Qwen3 0.6B as `Q8_0`, at
their tokens, logits and generated text ([D110](decisions.md#d110)), these three also as F16 or `Q4_K_M` through the server
([D113](decisions.md#d113)), Llama 3.2 3B as `Q4_K_M` at its tokens, logits and generated text
([D117](decisions.md#d117)), Qwen2.5 1.5B and Qwen3 4B as `Q4_K_M` at tokens and logits ([D118](decisions.md#d118)), Karar-4B as `Q4_K_M` ([D123](decisions.md#d123)), in the same way as those of D118 SmolLM3 3B, Granite 3.1 2B and 1B-A400M and a mixture of
four Qwen3 0.6B ([D119](decisions.md#d119)), Granite 4.2 3B as `Q4_K_M` at its tokens and through the server ([D126](decisions.md#d126)), DeepSeek-R1-Distill-Qwen 1.5B as `Q4_K_M` through the server ([D135](decisions.md#d135)), SmolLM2 135M as F16 at its tokens, logits and generated text ([D150](decisions.md#d150)), and Qwen3-Embedding-0.6B at its vectors
([Embeddings](#embeddings), [D109](decisions.md#d109)). The others have not been run.

## What the program refuses

A failure ends the program with a message on standard error and exit status 1. The message
has `inferasm: ` in front; when the model lacks a tensor or a tensor has another shape than
the engine's, the name of the tensor comes before that. A server that listens answers a
bad request with an HTTP error instead and goes on. The messages a model file or the output can cause since
[D90](decisions.md#d90):

| When | Message |
|---|---|
| The metadata of the file states another number than the engine is built for. 38 keys are compared when the model is loaded for a pass (`general.architecture` and 37 under `qwen4exp.`: widths, counts of heads, experts and blocks, the constants of rope and of the n-gram embedding) | `inferasm: the model file has qwen4exp.block_count = 42, this engine is built for 41`, with the key and the two values |
| A value of those keys has a type or a length the engine does not read | `... has qwen4exp.block_count of GGUF type 8, a type this engine does not read for it`; `... with 3 values, this engine is built for 4` |
| The file names another kind of tokenizer than the engine has: `tokenizer.ggml.model` is neither `gpt2` nor `llama`, or with `gpt2` `tokenizer.ggml.pre` is none of `qwen4`, `qwen2` (the Qwen2 and Qwen3 files), `deepseek-r1-qwen`, `llama-bpe` (Llama 3), `qwen35` (Qwen3.5), `smaug-bpe` (SmolLM3), `dbrx`, `refact` and `granite-docling` (Granite), `tekken` and `pixtral` (Mistral), `minicpm5` (MiniCPM5), `smollm`, `falcon3`, `seed-coder`, `megrez`, `trillion`, `gpt-2`, `llama3`, `llama-v3`. Compared by the commands that read the vocabulary | `inferasm: the model file has tokenizer.ggml.pre = gpt-4o, this engine is built for qwen4` |
| A tensor has a dimension of 0 | `inferasm: a tensor of the model file has a dimension of 0` |
| The vocabulary lacks one of the 256 bytes: a text with that byte would lose it. C0, C1 and F5 to FF may be missing, which are in no UTF-8 text, and F1 and F2, which begin only characters that Unicode has not assigned (the files of Granite lack all of these but F2, that of SmolLM2 all). A text with such a byte loses it; where it is no UTF-8, llama.cpp puts U+FFFD. A control character other than tab, line feed and carriage return may be missing too (as in the files of SmolLM2 and Falcon 3); a text loses it, as in llama.cpp. With the tokenizer SPM neither F2 nor a control character may be missing: llama.cpp ends at one | `inferasm: the vocabulary of the model file has no token for one of the 256 bytes` |
| The list of tokens or of merges is empty | `inferasm: tokenizer.ggml.tokens of the model file is empty`, or `tokenizer.ggml.merges` |
| A file with the tokenizer SPM has no list of tokens, of scores or of kinds, or one of another length or type; it names a way to put blanks that llama.cpp does not know; it has no token for a blank | `inferasm: the tokenizer "llama" of the model file needs tokenizer.ggml.tokens, .scores and .token_type, one value for each token`; `inferasm: tokenizer.ggml.metaspace.prepend_scheme of the model file is none of "first", "never" and "always"`; `inferasm: the tokenizer "llama" of the model file has no token for a blank, U+2581` |
| Standard output cannot be written (a full disk; a closed pipe where SIGPIPE is ignored) | `inferasm: cannot write to standard output` |

A key that the file does not have is not checked. `context_length` and
`general.sampling.*` are not compared.

A file of the [other architectures](#with-another-model) has messages of its own; the key or
the tensor stands before each:

| When | Message |
|---|---|
| A command that runs a model and is not built for these architectures: `gen2`, `fwd-route`, `bench-mv` and the others | `inferasm: qwen3: of the commands that run a model the architecture has fwd, gen, embed, decide and serve` |
| `gen` without a token to begin with (an empty text, and no token that the file puts before it); a file that puts a token before every text and does not name one of its vocabulary | `inferasm: the text has no token`; `inferasm: the model file puts a token before every text and names none of its vocabulary` |
| `embed` with a file of these architectures that is no embedding model, or `serve` with one whose `pooling_type` is another than 3 (the message begins with `embed:` for both) | `inferasm: embed: the model file does not say that the vector of a text is that of its last token (pooling_type 3): no embedding model the engine knows` |
| `serve`, with a file that is not one for embeddings: no chat template, or [one that cannot be read](#another-chat-template); no token for one of its marks; more tokens than rows; `-k`; a context of less than 2 tokens | `inferasm: serve: the chat template of the model file is none of those the server knows (docs/usage.md, With another model)`; `inferasm: the chat template, line 5: a filter that this program does not know`; `inferasm: serve: the vocabulary has no token for a mark of the chat template`; `... the tokenizer of the model file has more tokens than the model has rows for`; `... conversations with a model of this architecture are not written to a file (-k)`; `... the context_length of the model is below 2` |
| A key that the pass does not know, such as that of a sliding window: one of the architecture, or one that does not begin with `general.`, `tokenizer.`, `quantize.`, `split.` or `mradermacher.` | `inferasm: qwen3.attention.sliding_window: this metadata key is not one the engine knows for the architecture` |
| A key that must be there and is not, one that is there twice, or a number, a type or a combination the pass cannot compute | `inferasm: block_count: missing from the metadata, or a value the engine does not compute with` |
| A key or a tensor that belongs to another architecture, such as a scale in a `llama` file or a router without experts, is refused like one that is not known | as above and below |
| A tensor is missing, has other extents than the metadata say, or has no place in the architecture | `inferasm: blk.0.attn_q.weight: the model has no such tensor`; `...: the tensor has another shape than the metadata say`; `...: the engine does not use this tensor in the architecture` |
| `decide` with an embedding model | `inferasm: decide: the model of the file is one for embeddings (pooling_type), which gives no answers` |
| `split.count` says that the model has several files, and the files given do not hold `split.tensors.count` tensors together | `inferasm: split.count: not all files of a model that is split were given` |
| `rope_freqs.weight` holds a 0, a negative number, or one that is not finite or below 2^-10 | `inferasm: rope_freqs.weight: a value the engine does not compute with` |
| Token ids: one that is not in the vocabulary, more of them than `context_length` (for `gen`: the text and the n tokens together, and at most 1,048,576). Anything but numbers and commas, or an id from 2^32 on, gives the usage text | `inferasm: a token id is not in the vocabulary`; `inferasm: more tokens than the context_length of the model` |
| `--lora`, with an adapter for `qwen4exp`. One made for such a model is refused before, as `invalid or unsupported LoRA adapter` | `inferasm: adapters are not applied to a model of this architecture` |

Output is written whole or the run fails: a short write is continued, and one that a
signal interrupted is made again. In an ordinary shell a closed pipe (`inferasm list ... |
head -1`) ends the program with the signal SIGPIPE, status 141, without a message. The
command `serve` is the exception: it goes on without the lines it cannot write, so a full
disk or a journal that restarts does not end it.

## Limits

- Context 262,144 tokens ([D100](decisions.md#d100)). The memory for the attention caches
  grows with the context (23.9 KB per token, 6.3 GB for a conversation that fills it).
- The kept conversations have memory for 131,072 tokens each on average, one more than `-c`
  says. Longer ones take it from the oldest, which are then read again when they are asked
  for. With `-c 1` or `-c 2` two very long conversations may not fit, and with `-c 3` or
  `-c 4`, which is the default, they may not beside two long requests that run at once; the
  server then says `inferasm: a conversation is not kept`. From `-c 5` on there is always room
  beside two of them, and from `-c 9` on beside four.
- Requests that run at once and are longer than 262,144 tokens together take the memory
  beyond that from the kept conversations ([D104](decisions.md#d104)), never the last 262,144
  tokens of it. An answer of more than 32,768 tokens is not foreseen in this; it counts
  once it has ended and its conversation is kept.
- A build from before [D100](decisions.md#d100) drops the whole file of `-k` when one
  conversation in it is longer than 131,072 tokens: copy the file before going back.
- A request is at most 16 MiB, its prompt at most 4 MiB of text ([D15](decisions.md#d15)).
  Errors: 400 (not a valid JSON object, no `messages` array, prompt too long), 411 (POST
  without `Content-Length`), 413 (too large), 431 (a header that does not end within
  16 MiB), 404 (another route). Each has a JSON body with `error.message`, which a client sees
  also when it is still sending what was refused: the server reads on and drops it, for 30 s at most
  and until 5 s pass without a byte ([D191](decisions.md#d191)).
- A request is taken when all of it has arrived; until then it holds nobody up. Sixteen connections
  can wait for that at a time. One is closed after 30 s without a byte, and when a seventeenth comes
  the oldest goes, if it is a second old ([D190](decisions.md#d190)).
- When the server cannot take a connection (no file descriptor or no memory is left) it
  says so once on stderr, `inferasm: cannot take a connection (error N of accept); trying
  again until it can`, and tries again every 100 ms. While a request runs it tries too, but
  says nothing.
- A piece of text without any break is tokenized as one whatever its length, which takes
  time: one piece of 1 MiB of random lower-case letters 0.2 s, one of 16 MiB, the longest
  request, 3.5 s (one thread of the first server beside other work, 2027-01-01,
  [D168](decisions.md#d168)). Such a piece in a request holds the server for
  that time. Above 8,192 bytes it also needs 12 bytes of memory for each of its bytes, and 2.4 MB;
  when the system refuses them the program ends with "out of memory", the server too.
  Text with breaks is not affected.
- A prompt that does not continue the previous one goes back to the last state checkpoint
  inside the common part (one every 256 tokens of a prompt and one at its end, the 16 most
  recent are kept), else to the start. The same prompt again costs nothing.
- Up to four conversations besides the current one (`-c`: 1 to 16) are kept with all they have in the
  model ([D25](decisions.md#d25)): a prompt that continues one of them brings it back and
  processes only what is new. A kept conversation of 48,000 tokens holds about 2.2 GB;
  leaving one of 65,000 tokens for another of that size takes less than half a second
  ([D58](decisions.md#d58)). When every place is taken, the oldest one below 4,096 tokens
  gives way, and the oldest of all when there is none. Of those below 4,096 tokens, one of
  1,024 or more goes last while no other one begins with the same 256 tokens; four others
  may go in its place, then its age counts again ([D141](decisions.md#d141)). With requests
  of several kinds, each with a system message of its own, more places (`-c 8`) keep more of
  them. One that comes back changes places
  with the current one ([D93](decisions.md#d93)).
  With `-k <file>` they outlive the server: it writes them to the file when it gets
  SIGTERM or SIGINT (a request that is running ends as if its client had left) and reads
  them at the next start. A file written for other model files or by a build with another
  state layout is not used, nor one written with another value of `-q`. Of a file with more
  conversations than `-c` allows the newest are read; a build from before `-c` refuses a
  file with more than five. A conversation in it that has a token id beyond the vocabulary,
  or checkpoints that none can have, is left out, with a line on stderr, and the others are
  read. The states and caches, nearly all of the file, are not checked.
  With `-K <seconds>` it also writes the file whenever it has been idle that long after a
  request ([D30](decisions.md#d30)); then a server that was killed or crashed starts with the
  conversations of that moment. Without `-K` it starts with those of its last orderly end,
  without `-k` empty.
  Beside the places of `-c` there is a spare one. `-k` writes the current conversation from
  it, a copy from a request that is being read ([D92](decisions.md#d92)) goes through it,
  and it takes a kept conversation that comes back while every place is taken. So without
  `-k` too one conversation more than `-c` says can hold memory.
  The snapshot also stores up to 1,048,576 generated token IDs across requests
  for n-gram proposals. These IDs can reveal response content. Restrict access
  to the file and use separate servers for different trust domains. On startup
  the server rebuilds the index after validating the optional trailer. Legacy
  snapshots start with an empty index.
- With `-s hermes`, LoRA and greedy decoding, the MTP continuation threshold
  blends the existing confidence threshold with measured marginal cost. Each
  request tracks draft and verification times by chain length using TSC ticks.
  The initial cost estimates were measured on a 2.7 GHz TSC host.
- When the client closes the connection, the request stops (llama.cpp does the same).
- Four requests are computed at a time ([D165](decisions.md#d165)), `-R` says fewer, the tokens
  of all that generate in one pass; each gets the text it gets alone. Two have about 60% of the
  speed each has alone ([D35](decisions.md#d35)); four have half of it, and give 24% more tokens a second together than two (one machine, [D165](decisions.md#d165)). Up to eight further chat requests wait in the server, and while fewer do,
  `/health` and `/v1/models` are answered at once; with eight waiting no connection is
  taken until there is room, so a check of the health gets no answer then.
- `stop` takes up to four strings of at most 253 bytes each, counted as they are written in
  the request, with their escapes; longer ones and further ones are ignored; the one that is complete first in the text
  ends the answer, and of two that end at the same place the longer ([D128](decisions.md#d128));
  `tool_choice` takes `auto`, `none`, `required` or a named function ([D29](decisions.md#d29)); tool calls are
  sampled under the grammar of the tool list as in llama.cpp. Where the calls are JSON (Qwen2.5, Qwen3, Granite 4.0 and 4.1,
  Llama 3, Mistral, and those in channels) the arguments fit the whole schema of the tool ([D162](decisions.md#d162)), as an
  answer with `response_format` does (below: what is kept to, and what is not). A tool whose schema would be refused there is no error here:
  its arguments are held to its names and to the types of the values, and stderr says so (below). The limits named there count for all
  tools of a request together, in their order: behind a long list a tool may find no room, and is held to its types, too. Where the calls are XML (the
  language model, Qwen3.5, Qwen3-Coder, MiMo, MiniCPM5 and Granite 4.2) each value fits the schema of its parameter
  ([D163](decisions.md#d163)); what `parameters` says beside `properties` and `required` (`anyOf`, `additionalProperties`)
  is not looked at there. Held to its types only is a parameter whose schema would be refused; one that may be a text or
  something else than a text or null (`"enum": [1, "x"]`); a text where `parameters` has `/param`, `]]>` or an escape of one of their characters anywhere in
  it, since such a text could not be ended; and, with a template that writes the texts of such a call in quotation marks ([D156](decisions.md#d156)), every text.
  While a text is still too short for its schema, `</param` does not come in it (behind a line feed with the language model; in MiniCPM5's marked texts `]]>`): the model goes on with the text;
  `parallel_tool_calls: false` allows one call.
- Where a tool, or in XML a parameter, is held to its types only since its schema cannot be kept to, stderr says so once a
  request ([D164](decisions.md#d164)): `inferasm: the calls of this answer are held to the types only, not to the schema, for 2 of the tools
  (the first is tool 3): the schema names a type that JSON does not have`, or `for 1 of the parameters of the tools (the first is
  parameter 2 of tool 3)`. Tools and parameters are counted from 1 as they stand in the request; the reason is that of the first. `finds no room behind those before it` means
  that the tools before it took what all of them share. The client is
  not told. No line comes for what is not kept to in a schema that is held otherwise (`pattern` and the other words named below), nor in XML for what `parameters` says beside
  `properties` and `required`.
- The grammar holds up to 256 tools, 64 parameters in a tool and 2,048 in all; 65,536 bytes
  of names together; a tool's name of up to 509 bytes and a parameter's of up to 247, as they
  are written in the request. With a list beyond one of these the calls are sampled without the
  grammar: nothing keeps the model from a tool that is not in the list or from leaving out a
  parameter. Stderr then says `inferasm: the tool list does not fit, the calls of this answer are
  not held to it`, with the numbers at the place where it was full. When `tool_choice` names a function, only
  that tool counts, but for the length of the names.
- The text of a tool call, as the model writes it, is at most 1 MiB less 17 bytes. The
  answer ends at the first token that does not fit: the call is closed with the text it has, the
  `finish_reason` is `length` instead of `tool_calls`, and stderr says `inferasm: a tool call was
  cut after N bytes, the answer ends there`. (A call that `max_tokens` cuts keeps the
  `finish_reason` `tool_calls`.)
- `response_format` of type `json_object` makes the answer one JSON object ([D33](decisions.md#d33)).
- `response_format` with a schema (`{"type": "json_schema", "json_schema": {"schema": …}}`, or `"schema"`
  directly in it, with `json_object` too) makes the answer a JSON value that fits it ([D161](decisions.md#d161)),
  which need not be an object. The request should still say what is wanted: the schema is not shown to the model.
  - Kept to: `type` (a name or a list), `nullable`, `properties`, `required`, `additionalProperties`, `items`,
    `prefixItems`, `minItems`, `maxItems`, `minLength`, `maxLength` (characters), `enum`, `const`, `anyOf`, `oneOf` (as
    `anyOf`), `allOf`, `$ref` to a place in the schema itself (`#/$defs/…`), and `minimum`, `maximum`, `exclusiveMinimum` and
    `exclusiveMaximum` (the last two also as `true` beside the first two, as before draft 6), `additionalItems` beside a list
    in `items`.
  - Properties may come in any order. Where there are `properties`, if only `{}`, and `additionalProperties` is not said, no others
    come, as with llama.cpp. `additionalProperties` speaks of the properties that its own object does not describe, as JSON
    Schema has it: with `false` in one part of an `allOf`, or beside a `$ref`, the properties of the other parts cannot come,
    unless that part has `patternProperties` too.
  - **Not kept to, and nothing says so:** every word not named above, such as `pattern`, `format`, `multipleOf`, `uniqueItems`,
    `not`, `if`, `minProperties`, `maxProperties`, `propertyNames`, `contains`, `dependentRequired`, `dependentSchemas`,
    `dependencies`, `unevaluatedProperties`, `unevaluatedItems` and `$dynamicRef`. Which names fit the patterns of
    `patternProperties` is not looked at: any other name may come. Its value fits the schema of the pattern when there is one
    pattern and `additionalProperties` gives no schema of its own, and else it is any value; a pattern with `false` is passed over. Of a value from `enum` or `const` only the
    `type` beside it is asked, and lengths or counts beside it that contradict each other leave none. An answer that has to keep to one of these must be checked by who gets it.
  - Status 400, with what is wrong: a schema of a wrong form, a `$ref` that leads nowhere, one that refers to itself
    without a value between, one that nothing fits, more than 256 KiB of text, more than 4,096 nodes (a node is a place that
    describes a value; a choice has one for each of its members, with all that stands beside it), more than 32,768 listed values
    (those beside a choice count once for each of its members), references so many that putting them together would hold up the
    others, more than 256 references and choices one in the other without a value between, bytes that are no UTF-8, an object with more than 64 properties, a property that more than 64 parts describe, two choices or two lists of values that would have to hold at once (`allOf`),
    `prefixItems` in one part beside `prefixItems` or `items` in another (`items` in several parts all hold).
    A request with `stream` that waits for its turn hears nothing before it, since its schema is looked at then.
  - A number with bounds has at most 15 digits and no exponent; bounds that no such number meets are status 400. The
    bounds themselves may have more digits. In a text
    with `minLength` or `maxLength` a character beyond U+FFFF comes as itself, not as two `\u`. Where a text could be several members of an `anyOf`, up to 64
    ways to read it are followed; what only a further one would allow does not come. The name of a property that is not described comes
    without a `\u`: of the control characters only those with a short form (`\n`, `\t`, `\r`, `\b`, `\f`) can be in it.
  - Where a schema leaves so much open at one place of the answer that looking through the vocabulary would hold up the others, the
    rest of the vocabulary is asked only for tokens of one byte. The answer still fits; it may be written in shorter tokens there than
    the model would have chosen.
  - An answer that `max_tokens` cuts is unfinished, and fits nothing (`finish_reason` `length`).
- The model reasons before it answers when the request asks for it
  ([D83](decisions.md#d83)): `reasoning_effort` with `xhigh`, `high`, `low` or `off`, the
  names of the model's template (`medium` counts as `high`, `minimal` as `low`, `none`
  as `off`, `max` and `ultra` as `xhigh`), or `enable_thinking` (`false` is off, `true` is `high` unless an effort
  other than `off` is named). Hermes Agent may also send a `reasoning` object with
  `effort` and `enabled`. This is read first, top-level settings next, and
  `chat_template_kwargs` last. The
  reasoning comes back as `reasoning_content` of the message, in a stream as deltas of
  that name before the content, without the `<think>` tags and without white space at
  its ends; `max_tokens` and the usage count its tokens. A request that forces a tool
  call (`tool_choice` `required` or a named function) or a JSON answer gets no
  reasoning. An assistant message of the prompt may carry `reasoning_content` (or
  `reasoning`): the template puts it back in front of that message's content. A client
  that sends the reasoning back keeps the prompt cache of the conversation; one that
  drops it has the answer before each turn processed again.
- `logprobs: true` gives the log-probability of each token of the content, `top_logprobs` (0 to 20) the most probable tokens in its
  place ([D166](decisions.md#d166)): of the model's own numbers, before temperature, grammar and what else chooses. Reasoning and tool calls
  have none, nor has text of the content that the server writes itself, such as the begin of a call that `tool_choice` asks for and the empty line between
  two parts of an answer. The first token may begin with white space that the content does not have. An answer with them has at most 16,384 tokens, and
  a response that is no stream has no more entries behind 96 MB. Other values are status 400.
- `n` and image parts are not implemented; `n` is ignored, there is always one choice.
