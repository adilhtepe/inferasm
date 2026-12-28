# A local chat on an Intel Mac with macOS 10.14

For the MacBook Pro of 2019 with 8 GB of memory ([its record](../../docs/machines/mbp2019.md)),
and for others with AVX2 and FMA. Nothing here has run on a Mac yet: see
[What was tried](#what-was-tried).

## Install

Copy `inferasm-mac-kit.tar.gz` to the Mac. In Terminal, in the folder it is in:

    tar xzf inferasm-mac-kit.tar.gz
    bash inferasm-mac-kit/install.sh

Safari may unpack a download by itself: if there is an `inferasm-mac-kit.tar`, the first command
is `tar xf inferasm-mac-kit.tar`; if there is the folder, only the second is needed.

No `sudo`. It needs 8.5 GB of free disk at the start and an internet connection, and it can
be interrupted: the same command goes on where it stopped. Where `gemma` is too slow it asks
whether to keep it (`k`) or to go on to the next model. At the end it opens the chat,
`http://127.0.0.1:18080`. Everything is in `~/q4asm-mac`, but for two launch agents in
`~/Library/LaunchAgents` and, where no browser can show the page, Firefox in `~/Applications`.

Before [D107](../../docs/decisions.md#d107) the program was q4asm. The folder, the command
`q4mac` and the two launch agents (`local.q4asm.engine`, `local.q4asm.webui`) keep the names
they got then: a Mac that has the kit keeps its folder, its downloaded models, its chats and
its agents when this kit is installed over it, and moving them could not be tried without the
Mac. `q4mac` still takes the word `q4asm` where `inferasm` is meant, on its command line and
from the settings of such an installation; the program of then, `bin/q4asm`, stays in the
folder and is not used. A kit of before D107 installed over this one does not know the
engine `inferasm`: where that one was chosen, give it `--model auto` and then `use q4asm`.

## What it sets up

| Part | What it is |
|---|---|
| inferasm | The macOS build of this repository. It is installed and tests itself; its model is not downloaded (next section) |
| The engine of the chat | `llama-server` of llama.cpp 1.2.0, built for macOS 10.14 with AVX2 ([build-llama.sh](build-llama.sh)); the releases of llama.cpp have no program for Intel Macs any more |
| The model | The first of [models.txt](models.txt) that gives 16 tokens/s **on that Mac**, measured there: the engine itself answers two questions, with 4 and with 8 threads (`--min` for another number) |
| The page | Open WebUI 0.14.3 without its document search, in a Python of its own. A full installation needs packages that do not exist for macOS 10.14 |
| The services | Two launch agents, started at login, that listen on 127.0.0.1 only. The model leaves the memory after half an hour without a question |

`~/q4asm-mac/q4mac help` lists the commands: `status`, `stop`, `start`, `use <model>`,
`check`, `uninstall` (which moves everything to the Trash) and others. `use` goes back to the
engine there was when the new one does not answer. Installing again keeps the chosen model;
`--model auto` chooses anew.

The engine holds 16,384 tokens. From 11,000 on Open WebUI has the model summarize the older
part of a chat: that answer takes minutes, and a small model forgets things in its summary.
A document of many pages does not fit. Changes in the admin panel are gone after a restart;
lasting ones go into `~/q4asm-mac/webui.env`, as `export NAME=value`.

## Why inferasm does not serve the chat

inferasm runs one kind of model, Qwen4-35B-A3B. Its file has 36.2 GB and the Mac 8 GB of
memory, so parts of it are read from the disk for every token: 3.5 to 6.2 tokens/s at the
most ([the record](../../docs/machines/mbp2019.md)), not 16. To try it,
with 40 GB of free disk:

    ~/q4asm-mac/q4mac use inferasm

This downloads the model, runs the steps of T-MAC one after the other, and only then
puts inferasm behind the same page. `~/q4asm-mac/q4mac use gemma` goes back.

## The models

The same five questions in Turkish were put to each, without thinking and at temperature
0, on the development server (4 threads, a processor without AVX2; the speeds only compare
the models with each other):

| Name | Tokens/s there | Read per token | The answers |
|---|---|---|---|
| `gemma` | 9.6 | 1.30 GB | Good Turkish; the history, photosynthesis and boiling point right, the river's mouth wrong |
| `gemma-q3` | 8.0 | 1.10 GB | Good Turkish; the founding year of the Ottoman state wrong too |
| `qwen2b` | 11.2 | 1.20 GB | Readable Turkish, wrong in most facts: asked through Open WebUI, it calls İstanbul the capital of Turkey |
| `ling` | 16.3 | 0.69 GB (computed from the file's header) | Broken Turkish, falls into loops; for English. Not tried by `install.sh` |
| `qwen08b` | not measured | 0.52 GB (computed from the file's header) | Not asked; the last resort |

On a processor with AVX2 the memory is the limit, not the arithmetic. From a published
measurement of a 4-core processor with the same memory speed, 17.1 tokens/s for a `qwen2b`
of 1.32 GB per token, `gemma` can be expected at 15 to 17 there: at the limit, which is why
the script measures instead of promising. Where `gemma` is a little too slow, its answers may
still be worth more than the speed: `q4mac use gemma`.

None of the models refuses questions: that was asked for. They are small, and they state
wrong facts with confidence.

## Safety

- The page has no login: anyone logged in to this Mac, under any account, can read and
  delete the chats while the services run. `q4mac stop` ends them.
- Open WebUI does not check the name a request was made for, so without a login a web page
  could read the chats by DNS rebinding. [webui.py](webui.py) starts it behind such a check.
- Every download has its SHA-256 in the kit and is not used without it.
- macOS 10.14 has had no security updates since 2021. Of the packages Open WebUI needs,
  three have known faults that are corrected only in versions without a build for 10.14
  or not yet (`cryptography`, `pillow`, `soupsieve`). Both services answer this machine only;
  do not make them reachable from outside.
- Safari 14 cannot show Open WebUI. Firefox ESR 115 can, but for reading answers aloud;
  its updates end in March 2027.

## Build the kit

On x86-64 Linux: `make inferasm-macos`, then [build-llama.sh](build-llama.sh), then
[make-kit.sh](make-kit.sh); each says how at its top. `webui.lock` holds 134 packages, each
with the checksums of its files; `re2.py` stands in for `google-re2`, which has no package
for macOS 10.14.

## What was tried

On 2026-12-27, on the development server with [try.sh](try.sh): `install.sh` under bash
3.2.57, stand-ins for the commands of macOS, and the Linux builds of the same programs. The
processor there has no AVX2 and other memory; its speeds say nothing about the Mac's.

- The whole installation, from the download that was cut to the answer through Open WebUI,
  with the default 16 tokens/s (`gemma` gave 16.8 there) and with 60, which no model reaches:
  every model is measured, the fastest is taken, and the summary says so.
- Again over an installation; Ctrl-C while a model is measured; Enter typed too early; a model that does not load;
  a port in use; a damaged kit; the engine asleep and awake again; stop, start, uninstall.
- Refusals: Linux, an Arm Mac, no AVX2, macOS 10.13, 4 GB of memory, wrong options.
- `fetch.py` against a server that cuts the connection, one that knows no ranges, one that
  is busy, a missing file, a wrong checksum.
- A request under another host name gets the answer 400. A long chat is summarized, with the
  requests the page sends; the page itself was not opened in a browser.
- Of the files for the Mac: `llama-server`, Python and all compiled parts of the packages ask
  for no newer macOS than 10.14 and for no function 10.14 lacks (but for weak references).

On 2026-12-28, the same way, after the program got its name ([D107](../../docs/decisions.md#d107)):

- The kit of before D107 installed, its settings then those that its `use q4asm` leaves (the
  engine `q4asm`, the two files of its model with their marks), and this kit over it: the
  engine stays and is `inferasm` now, started as `bin/inferasm` with both files; `bin/q4asm`
  lies beside it unused; the folder, `q4mac` and the two launch agents have their names.
- `use q4asm`, `bench q4asm` and `--model q4asm` mean `inferasm`. This kit where there was
  none. The kit of before over this one: it stops at the engine `inferasm`, which it does
  not know, and goes on with `--model`.
- `make-kit.sh`: the archive with `bin/inferasm`, a Mach-O file that names its build.

In these tries a stand-in took the place of inferasm wherever it would have loaded its
model, which the server had no memory to spare for: `env` and `list` ran on the model's
files (`list` gave the recorded checksum), `tokenize`, `gen` and `serve` did not. The chat
ran on the smallest model of the list.

**Not tried, because it needs the Mac:** that macOS starts these programs at all, launchd,
Firefox's image and copy, the speeds, and inferasm's own steps ([T-MAC](../../docs/machines/mbp2019.md#on-the-macbook)).
If a step fails there, its message and `~/q4asm-mac/logs` say where.
