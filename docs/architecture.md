# Architecture

How a chat request becomes tokens, from the socket down to the rows of a matrix. This
page is an overview; the routines are documented where they are defined (rule
[R3](standards.md#r3)), the code map with one line per file is in
[agent-engineering.md](agent-engineering.md#code-map), and the reasons for the design are
in [decisions.md](decisions.md).

![From a chat request to the two processor sockets](img/overview.svg)

## The modules

```mermaid
flowchart TB
    subgraph front [Server]
        http["http.s, zzdoor.s<br/>connections, request, routes"]
        fib["fiber.s, zserve.s, zreq.s<br/>four requests at a time,<br/>requests that wait"]
        json["json.s<br/>read and write JSON"]
        chat["chat.s<br/>chat template, tools,<br/>prefix reuse, streaming"]
        tok["tok.s, ztok.s<br/>tokenizer (BPE)"]
        sys["zzsys.s<br/>decisions: options in,<br/>probabilities out"]
        dnc["zzchat.s<br/>chat with other models"]
    end
    subgraph gen [Generation]
        g["gen.s, zpark.s<br/>token sequence, sampler,<br/>drafts, checkpoints,<br/>kept conversations"]
    end
    subgraph fwd [Forward pass]
        model["model.s<br/>40 blocks, output layer, draft head,<br/>state sets, weight placement"]
        vec["vec.s, math.s, math2.s<br/>norms, exp, SiLU, sigmoid"]
    end
    subgraph kern [Products]
        blas["blas.s<br/>a product as a job"]
        qdot["qdot.s<br/>integer kernels per weight format"]
        thr["thread.s<br/>pinned threads, row jobs"]
    end
    subgraph base [Base]
        gguf["gguf.s<br/>maps the model file"]
        deq["dequant.s<br/>weights to f32 (reference path)"]
        util["util.s, io.s, zzio.s<br/>memory, strings, output"]
    end
    http --> json --> chat
    json --> sys --> chat
    chat --> tok
    chat --> dnc
    chat --> g --> model
    model --> vec
    model --> blas --> qdot
    blas --> thr
    model --> gguf
    model --> deq
```

`main.s` holds `_start`, the options and the commands (`serve`, `gen`, `fwd`,
`tokenize`, `bench-mv` and the test commands of [usage.md](usage.md)). `lora.s` and, in
the macOS build, `macos.s` are not in the picture; they have sections of their own:
[LoRA adapters](#lora-adapters), [The macOS layer](#the-macos-layer).

## Start-up

0. `zenv.s` is where the program starts: it asks the processor for its instructions,
   finds the cpus with their cores and memory nodes and the size of the memory, and
   decides which kernels run and how many threads there are by default
   ([hardware.md](hardware.md#running-it-on-another-machine)). Unless the
   line begins with `-t`, it puts that number as `-t n` in front of the arguments. Then
   `main.s` reads the options, in any order, and the command; a `-t` further on in the
   line replaces the number put in front. The port of
   `serve` and the numbers of the other commands (`znum.s`) are checked here, before a
   file is opened.
1. `gguf.s` maps the two split files and fills a table of tensors and metadata. Nothing
   is read yet.
2. `tok.s` builds the tokenizer from the vocabulary and merge tables in the file. Each
   byte that a character of Unicode can have must be a token, so that nothing of a text is lost. A file with the
   tokenizer SPM gets its tables from [`zzspm.s`](../src/zzspm.s) ([D140](decisions.md#d140)); one that names another kind is refused (`hp_tok` in `zhparam.s`).
3. `model.s` first has the numbers the engine is built for compared with the metadata of
   the file (`hp_check` in `zhparam.s`: 38 keys, among them the architecture, the widths,
   the counts of heads, experts and blocks, the constants of rope and of the n-gram
   embedding). Then it looks up the tensors of every block by name and checks their
   shapes and types. A number that differs, or a missing or misshapen tensor, ends the
   program with a message ([R4](standards.md#r4)). A key the file does not have is not
   checked.
4. `thread.s` starts the worker threads (23 on the server) and pins every thread to
   the cpu `zenv.s` found for it. `zzroam.s` lets them leave it while other programs crowd
   it ([D144](decisions.md#d144), [D171](decisions.md#d171)); with one memory node only when
   `INFERASM_CPUS=follow` asks for it or the control group has a quota below the threads there would be (`zzquota.s`,
   [D187](decisions.md#d187)).
5. `model_localize` copies the weights that products read (22.7 GiB) into private memory.
   That is the server; on a machine with less memory, or with AVX2, see the end of this
   step.
   Each thread copies the rows it will later read, so the pages land on its socket; Q8_0
   rows are rearranged on the way: scales first, the values of every four blocks
   interleaved (see [hardware.md](hardware.md), [D68](decisions.md#d68)); K blocks get
   the weights of every two sub-blocks interleaved ([D70](decisions.md#d70)). The two lookup tables
   (token embeddings and the n-gram table) stay in the mapped file, or with `-P` are
   copied too ([D54](decisions.md#d54)). Where the memory, or what the control
   group may have of it ([D188](decisions.md#d188)), is less than 1.5 times the copy, or the processor has AVX2 and one memory node (a copy would then change neither
   the form nor the place of the experts), the expert stacks (20.4 GiB) stay in the
   mapped file as well and 2.3 GiB are copied. With AVX2 the weights keep the order of the file: Q8_0 rows become their
   scales and then their values, K blocks are not changed, and the kernels are those of
   `kfile.inc`. With AVX-512 the values of every eight Q8_0 blocks are interleaved for `zk_zen4.s`.
6. A pass of 16 tokens that leaves nothing behind runs once (`tab_local`): the state
   sets, workspaces and caches are first written by the threads that will use them, so
   their pages lie on the right socket before anything else takes its memory.

This takes about five seconds when the file is in the page cache, 15 to 35 s with `-P`.

## The life of a request

```mermaid
sequenceDiagram
    participant C as Client
    participant H as http.s / json.s
    participant T as chat.s
    participant G as gen.s
    participant M as model.s
    C->>H: POST /v1/chat/completions
    H->>T: parsed request
    T->>T: render the chat template, tokenize
    T->>G: prompt tokens
    G->>G: bring back a kept conversation if the prompt continues one,<br/>keep the common prefix, or go back to a state checkpoint
    loop the rest of the prompt, in batches
        G->>M: fwd_batch (up to 128 tokens)
    end
    loop until end of turn or max_tokens
        G->>M: fwd_batch (the token and its drafts)
        M-->>G: logits per position, new drafts
        G->>G: sample, accept the drafts that match
        G-->>T: accepted tokens
        T-->>C: text or tool call (server-sent events when streaming)
    end
    T-->>C: finish reason and usage
```

Points worth knowing:

- **Nobody waits for a slow client.** A connection is read as its bytes arrive, beside up to fifteen
  others, and only a request that is there as a whole is taken ([D190](decisions.md#d190)).
- **The chat template is written out in assembly** and compared with the template stored
  in the model file by the test T-CHAT. Tool definitions go into the prompt as the
  template writes them; the model's tool calls are parsed back into OpenAI `tool_calls`
  ([D11](decisions.md#d11)).
- **Prefix reuse.** The token sequence and the model state of the last request are kept.
  A prompt that continues it processes only the new tokens. A prompt that shares only a
  part goes back to a state checkpoint inside the common part: one is saved every 256
  tokens of a prompt and one at its end. Sixteen are kept: the most recent, the ends of
  the last six prompts (an agent framework may go back a few turns,
  [D52](decisions.md#d52)), and the others spread over the whole sequence, so that a new conversation that begins like an earlier
  long one (the same system prompt and tools) goes back to a checkpoint near the end of
  what they share ([D49](decisions.md#d49)).
  A long shared prefix (at least 1,024 tokens) can now be checkpointed at the
  exact divergence. Otherwise the first message boundary at or beyond token 256
  is a candidate before generation. An existing nearby pin can stay. Token IDs
  must still match before reuse. This updates the earlier 128-token margin
  ([D50](decisions.md#d50), [D53](decisions.md#d53)). Intermediate prefill
  chunks skip the output projection. Only a final chunk exposes logits.
  The server's log line gives, per request, the
  tokens taken from the cache and the tokens the prompt shared with the sequence it went
  on from.
- **Several conversations.** A prompt that would overwrite 256 tokens or more of the
  current sequence belongs to another conversation. The current sequence is then kept:
  its tokens, its state, its checkpoints and its part of the attention caches are copied
  aside, for up to four sequences (`-c`: 1 to 16). When every place is taken, the oldest one
  below 4,096 tokens gives way, and the oldest of all when there is none (`park_keep` in
  `zpark.s`, [D93](decisions.md#d93)): a short one is read again in less than a minute, a
  long one in many. Of the short ones, one of 1,024 tokens or more whose first 256 tokens no
  other kept sequence has, nor the one about to be kept, goes last, up to four times
  (`park_own`, [D141](decisions.md#d141)): requests of one kind begin alike, and the only
  sequence that begins as another kind does is worth more than the third of the same kind.
  A sequence that comes back changes places with the current one
  (`park_leave`). A prompt that continues a kept
  sequence brings it back by the reverse copy, and the model goes on exactly as if it had
  never left (`park_switch` in `gen.s`, [D25](decisions.md#d25)). An agent framework that
  runs two sessions in turn pays a second or two per change instead of the whole prompt.
  With `-k <file>` the kept sequences are written to a file when the server is told to
  end and read at the next start (`keep_write`, `keep_read`, which leaves out a sequence
  whose ids or checkpoint tables are impossible, `park_seq`; not written when no chat
  request ran since the start or the last writing, `keep_stop`), and with `-K <seconds>`
  also whenever the server was idle that long after a request, in pieces between which
  it looks for a connection ([D30](decisions.md#d30)). With `-L <directory>` every chat
  request is saved there, the document as it came and the token ids of its prompt
  (`zr_save` in `zreq.s`), once the prompt is compared with the sequences the server
  holds; `tools/ids_text.py` shows those ids as text and where two prompts part.
- **Four requests at a time.** The server looks at new connections between batches and
  tokens: a GET is answered at once, a chat request goes to a queue. Up to four fibers
  (`fiber.s`; `-R` says how many), each with a stack and with its own copy of everything a
  request keeps in static memory, take requests from it. The copy of the one that runs is in
  place, that of every other in a slot, and `fb_switch` exchanges two. A fiber gives way where
  it needs a pass of the model, and one rule says who goes on (`fb_pick` in `zzzturn.s`): the
  passes of all that generate are one pass, which carries the tokens of each (`fwd_join`); the
  prompts are read in rounds, a batch of 32 tokens for each while another request runs, and
  between two rounds those that generate have eight passes ([D34](decisions.md#d34),
  [D35](decisions.md#d35), [D165](decisions.md#d165)). A client that closes the connection
  stops its request.
- **Requests with the same beginning** (`sv_switch` in `zserve.s`, called in the place
  of `park_switch`; [D92](decisions.md#d92)). Before anything is saved or loaded, the prompt
  is compared with the sequence and the prompt of every other fiber. When one is still
  reading and will pass a checkpoint inside the common part, 1,024 tokens or more behind all
  that is there for this prompt, the request waits. After every batch of the reader it looks
  again, so a reader that is cut, gives way or ends is met by the same rules: of three that wait one
  reads on, and the others wait for that one. When another fiber's sequence has a checkpoint
  inside the common part, 512 tokens or more ahead (of several the one that is furthest), its
  ids, its checkpoints up to there and its caches below that position are copied, and
  `gen_rewind` goes to that checkpoint. The current sequence is kept first, as `park_switch`
  would. The caches pass through the spare place of `keep_write`, so they are copied twice. A
  fiber waits only for one that reads, never for one that waits (`fb_state` 4), so they
  cannot wait for each other. The wait itself changes no kept sequence.
- **`stop` and `tool_choice`** are handled in `chat.s`: the end of the content is held
  back while a stop string may begin in it, and a forbidden tool call is a token that
  `sample` may not choose ([D29](decisions.md#d29)).
- **Reasoning** ([D83](decisions.md#d83)). The template names an effort in the system
  line and opens the answer with `<think>`; with the effort `off`, the default here, it
  closes the tag at once. `req_think` reads the effort of a request into `th_eff`,
  `sys_line` and `gen_tail` write the two places of the prompt that depend on it, and
  `tk_pre`, the first thing `take_token` calls, keeps the tokens up to `</think>` out
  of the content: they lie before it in the same buffer (`ct_split` parts them) and
  `flush_content` sends them under the key `fl_lit` names.
- **`response_format`** is a reader of JSON in `gen.s` that the sampler asks about each
  token it would take ([D33](decisions.md#d33)); tool calls have a reader of the same
  kind, built from the tool list of the request (`tg_build`, `tg_feed`,
  [D37](decisions.md#d37)). Inside a tool call the sampler first drops every token
  whose first byte the reader would refuse (`tg_first`), sixteen tokens at a time, and
  asks the reader only about the rest ([D63](decisions.md#d63),
  [D65](decisions.md#d65)).
- **A schema for the answer** ([`src/zzzschema.s`](../src/zzzschema.s), [D161](decisions.md#d161)). `sy_msgs`, the first thing
  a chat request asks for its messages, goes through `sb_msgs`, which makes nodes of the schema: one for each place in its text that
  describes a value, so that one that refers to itself ends. `$ref` beside other keys and `allOf` go into one node; a choice is
  an array of nodes, each with all that stands beside it. `sb_needs` counts for each node how many containers a value of it needs at
  least, by which one is not begun that JSON's 32 have no room for, and one that no value can end is refused. An object that says
  something of other properties leaves a record of which it describes itself; when all parts are read, each property gets what its
  own descriptions say and what the records say that do not have it. While the answer
  is written `jc_step` reads the JSON, and beside it go the *readings* of the schema: where it is, what of the open containers was
  seen. A choice makes more of them (each node has the bytes a value of it can begin with, `N_BEG`, so of thousands of members few are tried), the text drops them, and those that have become the same are one again. The rule that keeps an
  answer from a dead end is that every reading that is kept can be brought to its end, so each byte asks for what comes behind it too: a comma only
  where another item or name may follow, a digit only where the number can still get within its bounds. A bound is met by whole numbers: with *n* digits left behind the
  digits *p*, what can still be written lies between 10^n·*p* and 10^n·(*p* + 1) − 1, divided by a power of ten, and `sb_reach` asks whether
  one of those is within the bounds. The sampler may ask about a whole vocabulary where few tokens fit. After eight questions the bytes that
  may come next are looked up once (`sb_bytes`), and a token whose first byte is none of them, or the first behind its white space, is out; the
  state behind a first byte is kept for all tokens that begin with it. No byte is compared twice: the names that begin as what is there are bits of the
  reading, and the listed values are in the order of their bytes, so those that begin alike are a range that `sb_match` halves. What
  a schema can make the server do is bounded in `sb_open` too, by its nodes, its listed values and the steps made (`sb_spend`). The steps for the
  tokens asked about at one place are counted as well (`sb_steps`): behind 24 million of them (`SB_STEPS`, 0.02 to 0.1 s) only the tokens of one byte are
  taken of those not asked about yet, which `sb_bytes` has looked up, so the answer goes on and still fits. In a vocabulary that has no such token for
  any byte that may come, the asking goes on until one token is found. The nodes are made from a list of what is still to be made (`sb_make`), not one inside
  the other, so definitions that lead to each other are not deep. Schemas that
  hold together have one node, whatever list names them (`sb_all`): so a definition that is inside itself ends when two parts speak of it, too. The sampler comes
  here through the hooks of the small models' grammar (`dnc_first`, `dnc_tok`, `dnc_take` in `zzchat.s`), with the big model too: `tg_on` is set at
  the first question, not before, since `zzwith.s` takes it for the grammar of calls. The variables are in `fbss`, so
  two requests that run at a time have a schema each.
- **The schemas of tools** ([D162](decisions.md#d162)). For calls in JSON `jt_begin` gives the `parameters` of each tool to `sa_tool`,
  which makes nodes of them in the same room; `sa_tops` has the node of each tool, or 0 where there is none. From the
  brace that opens the arguments to the one that closes them the reader of calls (`jt_one`, `src/zzcall.s`) asks `sa_byte`
  instead of its own table of names and types. That reader is copied for every token that is asked about, and a state of the schema is 50 KB: so
  the copy has its address (`TS_SB`), and `sa_place` never gives the place of the state that is in use for a new one. The state behind a first byte is kept
  here as well, and the steps are counted in the same way (`sa_spent`). An object stands around the arguments, so they have 31 containers and not 32 (`sb_lim`).
- **The schemas of parameters** ([D163](decisions.md#d163)). In a call in XML each value stands by itself, so `sa_params` makes a node for each
  parameter (`sa_pars`), and what is around the values stays with the reader (`tg_byte` in `gen.s`, `xc_one` in `src/zzxcall.s`). A schema that names only types needs none:
  the reader holds a value to those already, and faster (`sa_simple`). Which entry of the table a schema belongs to is told by the name, decoded, since a list may have one twice (`sa_each`). A value that is JSON goes to the node byte by byte beside `jc_step` (`sa_step`). A text has no quotation
  marks, so the node is told of them, and of each byte as JSON would write it (`sa_put`). The bytes with which the end of the parameter may begin are held back (`sa_text`): they
  may come while the text could end before them or have them in it, and are given to the node when it is clear that they are text (`sa_late` for those of `<![CDATA[`).
  Which types a value may have is taken from the node, not from the text of the schema, so a `$ref` to an object is read as JSON.
- **`logprobs`** ([D166](decisions.md#d166)). `lp_sample` stands in the place of `sample` where a token of the answer is chosen and notes the token with its numbers.
  The bytes of each token that is handed out go to `lp_text` (`lp_hand`; `lp_take` for those that `gen_next` drew ahead). `lp_match` looks for what is new in the content
  there, less what `lp_held` says is held back or not looked at yet (`lp_rest`, `lp_mark`: marks in letters), and notes for each token where in the content it begins. `lp_delta` and `lp_tail` write the notes with the text
  (`src/zzlogp.s`). `lp_sample` also puts back the logit of a forbidden token that `sample` wrote over.
- **What is held to its types only** ([D164](decisions.md#d164)). `sa_fall` and `sa_fell` give back what a tool or parameter took and keep the
  number and the reason of the first; `rq_types` (`zreq.s`) writes the line when all were looked at. A bit in the request's
  entry of `rq_tab` keeps it to one line, for a request that gave way looks at its tools again.
- **Hostile input.** Sizes are checked where data enters; a malformed request gets a
  400, 411, 413 or 431 and the server goes on (T-SRV sends about 45 such requests). The model
  file is read the same way: every length, count, offset and tensor shape is checked
  against the end of the file and the shapes the engine is built for, a dimension of 0 is
  refused, the metadata is compared with the engine's numbers, and a file that does not
  pass stops the program with a message ([D80](decisions.md#d80),
  [D90](decisions.md#d90); T-GGUF writes 257 such files, and others that must pass).

### A decision

`POST /v1/systemone` asks for probabilities, not for text ([usage.md](usage.md#decisions),
[D108](decisions.md#d108)). `src/zzsys.s` reads the questions of the request and sends each
one through the path above as a prompt of its own: matched against the sequences, read in
batches, beside the other request, logged. Four places of that path ask whether the
request is a decision and then do something else: no `messages` are needed, the prompt is
the question with its options and then the text, a checkpoint is pinned where the text
begins, and behind the prompt the path is left. Nothing is sampled. The logits of the
answer symbols (`A`, `B`, ...) at the end of the prompt are the result; the softmax over
them, in double precision, gives the probabilities.

After every question the sequence goes back to the pinned checkpoint, and that beginning
is kept like a conversation, in a place that is free or holds a short sequence. The next
request with the same question continues it and reads the text alone. So the first
request with a question costs its whole prompt, and every later one the text.

With one of the [other models](#other-models) the same routine asks the questions
([D120](decisions.md#d120)): `sy_ask` and `sy_about` write the two texts, `dnc_prompt` (`src/zzchat.s`) puts
the marks of the file's template around them and runs the prompt, and `dnc_keep` cuts the place it
ran in back to where the text began. That place is one of those of the kept conversations; a mark in it
(`DS_Q`) makes the next question take it before one that holds a conversation (`dc_match`).

## The forward pass

`fwd_batch` takes 1 to 128 consecutive tokens and computes the logits of the positions
asked for. The mathematics is [SPEC.md](../SPEC.md); [model.md](model.md) explains it in
plain words.

```mermaid
flowchart LR
    e["embedding<br/>4 residual streams"] --> b
    subgraph b ["for each of the 40 blocks"]
        direction LR
        m1["mix"] --> at["attention half<br/>(linear or full)"] --> c1["combine"] --> m2["mix"] --> ff["feed-forward<br/>(8 of 256 experts<br/>+ shared expert)"] --> c2["combine"]
    end
    b --> h["output mixer<br/>and output layer"] --> l["logits"]
    b --> d["draft head<br/>(block 40)"] --> dr["draft of the<br/>following token"]
```

Everything heavy in it is a matrix-vector product, about 490 of them per pass. The rest
(norms, gates, the router's choice, quantizing activations) is short element-wise work on
vectors of a few thousand values.

### A product is a job

```mermaid
sequenceDiagram
    participant M as main thread
    participant W as 23 worker threads
    participant B as memory bus
    Note over W: spinning, prefetching the weights<br/>of this product (announced earlier)
    M->>M: quantize the activation x to int8 (once)
    M->>W: publish the job: matrix, x, where y goes
    par every thread, the main thread included
        W->>B: read its rows of the matrix
        W->>W: integer dot product per row, write y
        W->>W: post-operation on its part of y (sigmoid, gate ...)
    end
    W-->>M: all rows done
    M->>M: short work on y (norm, choice of experts ...)
    Note over W: meanwhile: prefetch the weights<br/>of the next product
```

The interface in `blas.s` is `mv_begin` (pick the kernel for the weight format), `mv_act`
(prepare an activation), `mv_seg` (a range of rows of a tensor), `mv_pair` (an activation
and a result for the segment) and `mv_run`. One job may hold several segments and several
activations per segment:

- the 8 chosen experts of the feed-forward half are 16 segments of one job (up and gate),
- matrices of one format that take the same input share a job (`prod_multi`),
- in a batch every segment has one activation per token, so **the weights are read once
  for the whole batch**; the kernels for several activations unpack each block of weights
  once ([D18](decisions.md#d18)), and the Q8_0 kernel multiplies each piece of a row with
  up to four activations while it is in the first-level cache
  ([D24](decisions.md#d24)), taking the absolute values of the weights once for all of
  them ([D73](decisions.md#d73)), the further activations of a batch four at a time in a pass
  over the rows in the second-level cache, with a kernel made for rows that are in a
  cache ([D69](decisions.md#d69), [D72](decisions.md#d72), [D75](decisions.md#d75)); the rows of a float tensor are unpacked once, a group at a
  time, and each activation is multiplied with the whole group
  ([D55](decisions.md#d55), [D59](decisions.md#d59)). A prompt goes in batches of 128 tokens
  ([D48](decisions.md#d48)), or of 256 in a program built with `make BATCH=256` ([D192](decisions.md#d192)): in a batch of 128, about a third of a block's 256 experts
  are chosen, by about 11 tokens each.

Rows are handed out in two ways. A large product is cut into chunks that the threads of a
socket take from a counter, and a thread that runs out helps the other socket. A product
below 4 MB gives every thread a fixed share, claimed without a shared counter. See
[hardware.md](hardware.md) for why. In a prompt batch (16 activations a segment or more)
the chunks are guided: a chunk is a 32nd of what is left on the socket, not more than
the usual chunk and not less than a quarter of it, so that the threads end close together
([D60](decisions.md#d60)); and a product below 4 MB goes out as one chunk a thread
instead of shares in parts ([D59](decisions.md#d59), [D61](decisions.md#d61)). With the
AVX-512 kernels and one memory node every chunked product is guided and fixed shares end
at 1 MB (`zzrows.s`, [D148](decisions.md#d148)), and the copy of the weights is asked for in pages of
2 MB (`zzpage.s`, [D193](decisions.md#d193)).

Between two products a batch has short work for each of its tokens: norms, gates,
activations to quantize (`tok_par`). With four or more tokens it is a row job on all
threads. With two or three (a token and its drafts) the main thread shares it with two
helper threads, the next cores of its processor, through a mailbox that only these three
touch (`pool_pair` in `thread.s`): waking 23 threads for a few thousand cycles of work
costs more than it saves ([D24](decisions.md#d24)). Work that the next product does not
read is not done before it: for a single token the main thread does it right after it has
handed out the product, before its own share of rows, which the other threads take over
if it is late (`side_set`, `side_fn`). The feed-forward half does it twice: silu(gate)
times up of the 8 experts while the shared expert's up and gate are computed, and the
weighted sum of the experts' outputs while the shared expert's down is computed
([D44](decisions.md#d44)). With option `-e` ([D155](decisions.md#d155)), which changes the text and is off,
a token has fewer than 8 (`zzfew.s`).

Full attention on a long context has three such jobs of its own for a batch: the scores
of the pools for the indexer's queries (`score_job`), the scores of the cells each token
attends to, and the sum of their values. The first reads every pooled key of the context
once and holds it against the queries of 8 tokens at a time, which `full_attn` has laid
side by side for it, the four heads of a score computed together
([D26](decisions.md#d26), [D66](decisions.md#d66)). The last gathers a slice of the
values of the token's cells, converts 64 cells at a time to floats and adds them up for
two heads together ([D67](decisions.md#d67)).

### The worker thread

```mermaid
stateDiagram-v2
    [*] --> Spin
    Spin --> Work: a new job is published
    Work --> Spin: its rows are done
    Spin --> Prefetch: the next product is announced
    Prefetch --> Spin: its slice is requested
    Prefetch --> Work: a new job is published
    Spin --> Sleep: nothing for a long time (soon on a crowded machine)
    Sleep --> Spin: woken through a futex
```

The order of the products is the same in every pass, so the engine remembers what each
product read and announces it one product ahead. The experts change with every token;
they are announced as soon as the router has chosen them.

## Other models

Since [D106](decisions.md#d106) there is a second forward pass, for the decoders that have
the form of Llama: `llama`, `qwen2`, `qwen3`, and since [D119](decisions.md#d119) `smollm3`, `granite`,
`granitemoe`, `qwen2moe` and `qwen3moe`, the names in `general.architecture`, since [D139](decisions.md#d139) `mistral3`; since [D123](decisions.md#d123)
also for `qwen35`, where [most blocks have linear attention](#blocks-with-linear-attention). Three
commands run it: `fwd`; since [D109](decisions.md#d109) `embed`, with a server of its own
for a model that was trained for embeddings ([An embedding](#an-embedding)); and since
[D110](decisions.md#d110) `gen`.

```mermaid
flowchart LR
    f["model file"] --> a{"dn_check<br/>architecture"}
    a -- "qwen4exp, or unknown" --> h["hp_check: its numbers<br/>are those of model.s?"] --> m["model.s"]
    a -- "llama, qwen2, qwen3, ..." --> p["dn_params: every key known,<br/>every number possible"] --> t["dn_find: every tensor has a place<br/>and the right extents"] --> d["dn_batch"]
    m & d --> k["mv_begin ... mv_run: quantizing,<br/>kernels, thread pool"]
```

The two passes share what lies below them: the reader of the file, the dequantizers, the
quantizing of activations, the kernels, the thread pool, `expf` and the norms. They share
no code above that, on purpose. `model.s` has the sizes of its one model as constants of
the source, in its loops, its workspaces and the split of every matrix between the
sockets, and that is part of its speed ([D7](decisions.md#d7)). `zzdense.s` reads every
size from the file; [`src/zzdnmul.s`](../src/zzdnmul.s) has its products and says where its weights
lie ([D115](decisions.md#d115), [below](#the-speed-of-the-second-pass)).

**What makes a model.** [`src/dense.inc`](../src/dense.inc) is a table, and both builds, x86-64 and AArch64, read
it: the architectures with their flags, the metadata keys with their kinds, the tensors
with their extents. An architecture that differs from the others only in what a flag
says already is one line there. A key or a tensor can ask for a flag, and is refused by name
where the architecture has it not. What a file may
have or not is taken where it is there: biases of q, k and v, an output matrix of its own
(else the lookup table serves).

| Flag | What it says | Who has it |
|---|---|---|
| `DN_HALVES` | rope turns the elements i and i + n/2 together, not neighbours | `qwen2`, `qwen3`, `qwen2moe`, `qwen3moe`, `qwen35` |
| `DN_QKNORM` | every head of q and k has a norm | `qwen3`, `qwen3moe`, `qwen35` |
| `DN_FREQS` | the file may have `rope_freqs.weight` | `llama` |
| `DN_NOROPE` | every fourth block turns nothing | `smollm3` |
| `DN_SCALES` | four numbers of the file: on the embeddings, on what each half of a block adds, on the scores of the attention, and a divisor of the logits | `granite`, `granitemoe` |
| `DN_MOE`, `DN_MOEREQ` | the file may have, or must have, experts | `llama`; the three with `moe` |
| `DN_XWIDTH` | the width of an expert is a key of its own | `qwen2moe`, `qwen3moe` |
| `DN_XSUM` | the weights of the experts that were taken are divided by their sum | all with experts but `qwen2moe` |
| `DN_SHARED` | one more expert that every token uses, with a gate of its own | `qwen2moe` |
| `DN_YARN` | the file may ask for YaRN, which slows the slow turns of rope for a text longer than the model was first made for, and for a factor on q that grows with the position ([D139](decisions.md#d139)) | `mistral3` |
| `DN_LIN` | most blocks have linear attention, and the others a gate ([below](#blocks-with-linear-attention)) | `qwen35` |

<a id="experts-in-the-second-pass"></a>**Experts** ([D119](decisions.md#d119), [`src/zzdnmoe.s`](../src/zzdnmoe.s)). The matrices of all experts of a block lie
behind each other in one tensor. The router is a product like any other; a softmax over its results gives
every token its experts, the largest first and of equal ones the lower number, up to eight of up to 256.
Then the *items* of the batch, an expert of a token each, are sorted by expert, and `dn_mulx` forms one
product for the whole batch and matrix: a segment of rows for every expert that anyone uses, with the activations
of those tokens. So the work is shared among all threads whatever the experts are, and an expert's rows
are read once for all its tokens. What the experts give is added up in the order of their rank, for the same
bits with every size of a batch. Stacks of experts are copied into private memory or stay in the file by the
rule of `model.s`.

<a id="blocks-with-linear-attention"></a>**Blocks with linear attention.** Of the blocks of a `qwen35` model (Qwen3.5, and the models for decisions
made from it: Karar-4B, Deem-4B, Wähler-4B) every fourth has the attention of `qwen3`, with a gate for each value it gives, and the
others have linear attention, the operator of the language model's own linear blocks (a gated delta net). [`src/zzdnlin.s`](../src/zzdnlin.s) has both,
with the sizes from the file. Such a block does not look back at the tokens: it has a matrix for every head
and the last three inputs of a short convolution, 2.2 MB for a block of the 4B models after any number of tokens. A
batch goes through it token by token, and the threads share the rows of the matrices, since a row needs nothing of
another; so the bits do not depend on the batch or the threads.

Such a state cannot go back, and that decides what a server can keep. Where the other models go back by a
smaller `dn_past`, each linear block here has two states, the live one and one put aside (`dl_keep`), each with the
number of tokens it has read. The one is put aside where the next prompt will most likely part from this one: where the turn of the
answer begins, or, in a decision, where its text begins; a batch ends there. A prompt goes on from one of the two if it shares all
that this state has read (`dl_legal`), and otherwise begins anew in the oldest place: no part of a state can be copied.

**Text.** `gen` ([D110](decisions.md#d110)) is a loop beside the pass (`dn_gen`): the tokens of the
text in batches, then one token at a time. `dn_batch` leaves the output norms and computes no
logits (`em_on`); `dn_last` forms them for the last token alone, `dn_best` takes the largest. The
tokenizer is the engine's own with a kind (`tk_kind`, set where `tokenizer.ggml.pre` is read):

| Kind | Marks among the letters | A piece that is a token | Digits in one piece |
|---|---|---|---|
| `qwen4` | yes | taken whole | 1 |
| `qwen2` (Qwen2, Qwen3), `megrez` (Megrez) | no | merged like any other | 1 |
| `llama-bpe` (Llama 3), `llama3`, `llama-v3` | no | taken whole | up to 3 |
| `qwen35` (Qwen3.5) | yes | merged like any other | 1 |
| `minicpm5` (MiniCPM5) | no | taken whole | up to 3, and the text is cut before and behind every three digits first, so white space before a number is one piece ([D149](decisions.md#d149)) |
| `smaug-bpe` (SmolLM3), `dbrx` (Granite 4) | no | merged like any other | up to 3 |
| `refact` (Granite 3), `smollm` (SmolLM2) | no | merged like any other | 1, and the text is cut there first; between two digits the expression of GPT-2 |
| `granite-docling` (Granite 4.2), `gpt-2`, `trillion` | no | merged like any other | all of them, with a blank before them: the expression of GPT-2 |
| `falcon3` (Falcon 3) | no | taken whole | up to 3; a tab is a piece by itself ([D150](decisions.md#d150)) |
| `seed-coder` (Seed-Coder) | no | merged like any other | 1; line feeds behind other characters are a piece of their own |
| `tekken` (Mistral since Nemo; `pixtral` is the same) | no | taken whole | 1; a word ends before a capital letter that follows a small one, as in llama.cpp's expression ([D136](decisions.md#d136)) |

But with `qwen4`, a piece that is the text of a mark (`tokenizer.ggml.token_type` 3 or 4) is not taken whole: it is merged from its bytes, so that a client's text gives no mark, unless the merges of the file make one ([D149](decisions.md#d149)).

The files with `llama` in `tokenizer.ggml.model` have no kind of BPE but the tokenizer that llama.cpp calls SPM
([D140](decisions.md#d140), [`src/zzspm.s`](../src/zzspm.s)): Mistral 7B, Mixtral, Mistral Small 22B, TinyLlama, Yi, EuroLLM and many more. It has no
expression that cuts a text into words, no list of merges and no table of letters for bytes. Blanks are the character
U+2581, one more goes before the text, and of all pairs of neighbours that are a token together the one with the highest score is
merged first, again and again; what is no token in the end is written as its bytes. `zzspm.s` keeps the tokens as raw bytes in the tables of `tok.s`, so
everything that reads a token or looks one up is as before. A token takes a byte of the text at the least, on which all callers build that give room for tokens;
a file whose vocabulary has no blank is refused for that. The merges wait in a queue, the best score in front, and the symbols are linked, so the time grows with
the length of a text and hardly with what is in it.
A blank before the text stands also behind every special token of a prompt, so three calls say where a text stands: `tok_run` for the texts between the marks of a prompt,
`tok_behind` for what the server puts behind it (the begin of a call that must be made), `tok_on` for a text that goes on. A decision looks for the letter with a blank before it (`sp_answer`).

`tok.s` lies before the kernels and has the size it had: nine of its calls go to
[`src/ztok.s`](../src/ztok.s). For the same reason the dequantizers of Q5_0 and Q5_1 are in a
file behind the kernels ([`src/zzblk.s`](../src/zzblk.s)). All quantized rows get quantized
activations, those of these two types as the Q8_0 rows they become in memory.

**The chat server** ([D113](decisions.md#d113)) is the one of the language model. `http.s`, `zserve.s` and
`chat.s` read, queue, answer and stream a request; [`src/zzchat.s`](../src/zzchat.s) is what differs:

```mermaid
flowchart LR
    req["http.s, zserve.s<br/>request, queue"] --> cc["chat.s: chat_complete<br/>settings"]
    cc --> pr["zzchat.s: dnc_prompt<br/>template, tokens,<br/>kept conversation, pass"]
    pr --> loop["chat.s: from chat_answer on<br/>stream, stop strings, JSON,<br/>reasoning, usage"]
    loop -->|next token| nx["zzchat.s: dnc_next<br/>dn_batch, dn_last"]
    nx --> smp["gen.s: sample"] --> loop
```

`chat_complete` calls `dnc_prompt` where it would write the prompt of the language model, and goes on
behind the prompt; in its loop `dnc_next` stands for `gen_next`. Each hook is a call of the length
of the instruction that stood there and goes on to that instruction's work when the language model
runs (`dnc_on` is 0). A kept conversation is its tokens, its length and the addresses of the keys and
values of every block. The pass finds those in `dn_lt`, so another conversation is taken by writing its
addresses there, and an earlier point of it by setting the length `dn_past`. The conversation with
the longest common beginning goes on in place when the prompt continues it, at least to where the
answer's turn began in its last prompt (what follows there may differ: Qwen3's closed reasoning). Otherwise what is shared is copied, cell by cell,
to an empty place or over the conversation that was used the longest time ago. (With linear attention
it is [otherwise](#blocks-with-linear-attention).)

The template is a program in Jinja, which the server runs only if it does not know it. `dc_template` computes its hash and looks it up in a
table ([`src/zztpl.inc`](../src/zztpl.inc)), which [`tools/chat_templates.py`](../tools/chat_templates.py)
wrote: it ran the templates of published models with jinja2 and took those whose prompts are, for every
conversation of T-DNCHAT, those of one form of the engine, with 16 bits that say what the form needs to know
(the dates, the reasoning, the token before a text). The forms are ChatML with and without Qwen3's reasoning, Llama 3's,
since [D124](decisions.md#d124) Granite's and SmolLM3's, since [D126](decisions.md#d126) that of Granite 4.2, and since [D130](decisions.md#d130) what later templates changed in Qwen3.5's (`dc_sys35`): four bits that mean something else with the other forms. DeepSeek-R1's ([D135](decisions.md#d135), `.Ldc_deep`) has the bits of Llama 3's and Granite 4.2's together, which no other form has: a system text without a mark, so that the text of a decision begins at the only mark of a turn and not at the second one, and an end of an answer that `gn_end` gets although the file may name another. Mistral's ([D136](decisions.md#d136), [`src/zzmist.s`](../src/zzmist.s)) has the bits of Llama 3's and SmolLM3's together; its default system text is an expression with today's date and yesterday's in it, which is kept as a text with ten bytes 1 or 2 in the place of a date and written at each request. For Granite's form some of the bits mean another thing; two of them say which marks an answer has that was asked to reason ([D127](decisions.md#d127)). The default system text is left out of the hash
(`dc_default`), since that is what most fine-tuned models change. A template that is not in the table goes on
to the plain ones, and behind them to the interpreter: a prompt in another form than the one a model was trained on gives worse
answers and no message.

Most of the other templates only put texts around the messages, each its own ([D143](decisions.md#d143)). For them the form is data: sixteen texts (before and behind a system text, a
question, an answer and its reasoning, where the answer begins, what stands there without a system text) and twenty-two flags (which roles' texts are trimmed, what becomes of a
later system text and of the reasoning of an earlier answer, [D146](decisions.md#d146)). A template has two forms, one for a prompt with reasoning and one without, which may be the same; `pl_pick` takes that of the request. `dc_template` goes on to `pl_known` ([`src/zzplain.s`](../src/zzplain.s)) with a hash that it has not found, this time of every byte, and [`src/zzplain.inc`](../src/zzplain.inc) has 357
templates in 337 forms, those of the tests among them. [`tools/plain_templates.py`](../tools/plain_templates.py) wrote it: it runs a template on messages of a word each, cuts the prompt at the words, and takes the template if the
form then writes the prompts of all conversations of T-DNCHAT, on three days, and those with every literal of the template in the messages, with many messages and with long ones. At the start `pl_tokens` turns the marks in the texts into tokens, takes
the first mark behind an answer as its end, and lowers `sv_most`, the bytes of a request that surely fits the context, by what the texts of either form add to each message (a stream that waits for its turn gets the head of its answer early only below that). `pl_ready`, for every form, looks whether the text of the answer begins with a blank that is not
of it: SPM puts one behind a mark, and Vicuna's template between `ASSISTANT:` and the text. `stop_first` leaves it out, so that the next request, where the template puts it there again, goes on behind the kept tokens.
A form may name a row of tools ([D147](decisions.md#d147)): eight more texts, those around the list with a system text and without one, and around what the tools gave, and four flags, for where the list stands, for the line feed before a call, and for a result that is the first message. `pl_list` and `pl_calls` write the two through `dh_tool` and `dh_calls` below. The flags also hold the number of the form of a call (`dh_form`), and from there on such a template is one of those with that form: Qwen3's JSON, Qwen3.5's XML, or one of the two of [`src/zzxcall.s`](../src/zzxcall.s) ([D149](decisions.md#d149)), MiMo's and MiniCPM5's. With Llama 3's calls ([D151](decisions.md#d151)) `pl_prompt` takes the list, the turn of a call and the results from `zzllama.s` below, and writes the first message in the turn of the tools; the texts around them are those of the template. With Mistral Small 2409's ([D152](decisions.md#d152)) the list, the calls and the results are those of `zzmtool.s` with a blank behind each mark that opens (`MT_SPACED`), and the list stands before the last question; the eight texts are empty. What the two of `zzxcall.s` write is in one list of twelve texts each; their grammar is that of `zzcall.s` with states of its own behind the mark that opens a call, and it uses the table of the tools and the reader of JSON values there. A parameter may be given in any order, and `jt_par_scan` passes over one that was. A mark inside a call (`<param` and `</param>` are tokens) is read as its letters.

**The interpreter** ([D154](decisions.md#d154)) runs a chat template as it is, for the command `template` and, in `serve`, for the templates
that are in neither table. `jj_begin` gives the template to the reader ([`src/zzzjread.s`](../src/zzzjread.s)), which makes nodes of 64 bytes of it and refuses what
the language here does not have. `jj_run` ([`src/zzzjwalk.s`](../src/zzzjwalk.s)) reads the request into values, walks the nodes and gives the prompt. A value is a tag and a
payload; texts are never changed once made, and all that a prompt needed is dropped at once in front of the next. For each byte of a text a second one says who wrote it, the
template or the client, and every operation takes it along: the prompt comes with a map, by which a mark that a client typed can be told from one of the template. The
steps, the bytes moved and the depth are counted, and past a limit the request is refused.

[`src/zzzjserve.s`](../src/zzzjserve.s) is what stands between it and the server: the form `DT_JINJA`. At the start `jv_known` has the template read, and `jv_tokens` runs it on
small conversations of its own, to see what ends an answer, what becomes of a second and of a later system text (`jv_way`), and whether a blank stands between the
beginning of an answer and its text (`pl_gap`), and whether answers have channels (`hy_begin`; then `dnc_next` gives every token to `hy_take` first). For a request `jv_vars` makes the variables: not the request itself but messages with a role of the closed list, texts and reasoning, so that nothing a
client sends can count as the template's. `jv_marks` goes over the prompt with the map beside it, and puts a token where all the bytes of a mark are the
template's; what ends a text is a mark whatever kind the file gives it. One more run, with an answer and a question behind the conversation, says how far the prompt stays the same in the next request, which is the place that a kept conversation is
cut at. With tools the text of the prompt is the template's as well, and the answer is read, held to the list and written by the code of the known forms: at the start
`jv_kit` runs the template on a conversation with an invented tool, a call of it and a result, and looks for one of the texts of `jv_forms` in what comes out, with nothing in front that is not in front of an answer. The one that
it finds sets `dh_form` and `mt_kind`, as the table does for a known template. Where answers have channels a call is a message with a header, and `hy_learn` takes the header from the template's own words; `hy_take` gives such a
call to the reader of Mistral's form with `[ARGS]`, and `hy_tok` is its grammar, asked by `jt_tok`. The areas of the walker are one for all fibers, so nothing gives way between the reading of a request and the end of `jv_marks`.

The marks of the reasoning are tokens in every vocabulary but that of Granite 3, where they are text that may be cut into tokens in any way. For
those answers `dnc_next` calls `dnc_split` in the place of `take_token`: it holds a byte back as long as it and those behind it may begin a mark that may stand
there, and gives the rest to the reasoning or to the answer. What is held when the answer ends is text (`dnc_rest`).

**Tools** ([D129](decisions.md#d129)) are in [`src/zztool.s`](../src/zztool.s), for the templates whose row says so (`DTB_TOOLS`) and the plain ones that have a row of tools. `<tool_call>` and `</tool_call>` are tokens
there. While a request has tools `id_tc` and `id_etc` hold their ids, so that `chat.s` collects a call as it does for the language model; in every other request they are -1
and the marks are text. `dh_system`, `dh_calls` and `dh_results` write the three places of the prompt, `dh_force` opens a call that must be made, and `dh_find` stands
in `tool_finish` where the XML of the language model is looked for: it reads the text as JSON, takes the name and the letters of the arguments, and goes on where the answer
is written. Without a grammar (a list that does not fit) such a model may open a call inside another, so `take_token` asks `dh_again` there, which gives what stood in the open one first. The bits of the row that mean a date in Llama's form say two things about this one: that the text behind the tools has doubled braces, and that the
template has another system text of its own when there are tools.

The calls of Qwen3.5 and Granite 4.2 are the XML of the language model ([D130](decisions.md#d130)), so the model answers under the same grammar (`tg_feed` in `gen.s`) and `tool_finish` reads the
call; `dh_find` only looks whether it is whole. The grammar takes ids from a bound on as marks. In these vocabularies a mark may have any id, so `gen.s` asks `dnc_tgt`, which looks at the
kind of the token first, and `dnc_first`, which gives each mark a first byte that the sampler always lets through to the reader. In the prompt `dh_params` writes the arguments and `dh_past` an earlier answer of Granite 4.2.

For calls in JSON the grammar is in [`src/zzcall.s`](../src/zzcall.s) ([D131](decisions.md#d131)). It works on the table that `tg_build` makes of the tools and on the state of `tg_feed`, with three states more. The JSON itself is read by
`jc_step`, the reader of the JSON answers; `jt_byte` looks at the step it made and says whether it may be made: which key begins or ends, which value begins, which object ends. `dnc_tgt`, `dnc_take` and `dnc_first`
ask it in the places where `gen.s` asks `tg_tok`, `tg_take` and `tg_first`, which stay the way for calls in XML; with these they count the steps of the schemas ([D163](decisions.md#d163)).

Qwen3-Coder's templates ([D132](decisions.md#d132)) have the calls of Qwen3.5 and the results of Granite 4.2, so only the list of the tools is new: [`src/zzcoder.s`](../src/zzcoder.s) writes it from the
schema, with a writer of what Python's `str()` and `repr()` give. The row says which of four ways of showing a schema the template has (`dh_way`), and which system text stands there when there are tools and no other
(without tools there is none). As that list has a key twice and an escape can make four bytes of one, the promise of `sv_fits`, that a request in the queue fits whatever it holds, is made for a quarter of the bytes with this form.

Llama 3.1's and 3.2's templates ([D133](decisions.md#d133)) have no marks for a call: the whole answer is `{"name": …, "parameters": …}`. [`src/zzllama.s`](../src/zzllama.s) writes their prompt, with the tools as JSON on lines of their own before the text of
the first message. An answer that begins with a brace is kept back as the text of a call, and `l3_step` looks at it before each token: as soon as it can be none it is given as text, so other JSON is held up in a stream until its first key is another. The grammar of `zzcall.s` has a state
for that, too: before the name of a tool begins every byte is let through, and one that is not that of a call makes the answer free text; from there on the call is held to the tools. More than 32 bytes of white space in a row before the name end that, too. A line for each value makes up to sixteen times as many bytes of a list,
so `l3_fits` counts the tools of a request that waits sixteen times before it makes the promise of `sv_fits`, and the rest once.

Mistral's templates since Nemo ([D137](decisions.md#d137), [`src/zzmtool.s`](../src/zzmtool.s)) have a mark before a call and none behind it, so a call ends where the next one or the answer does. There are three forms: an array of objects with an `id` in each (Nemo), name, id and
arguments with a mark between them (Mistral Small 3.2), and name and arguments (the others). Three more bits of the row say what differs within a form: where the tools stand, what the system text says of them, and which ids there are. The answer goes through the same places as every other: `dh_find` hands the text to `mt_find`, which
gives the calls one by one to `tf_emit`, and the grammar of `zzcall.s` has five states more, for the name, the mark behind it, the id, and the brackets and commas of the array. The files of many of these models have no name for the marks of the id and the arguments; there they are read and written as letters. An id has nine letters or digits: `tf_emit`
asks `mt_idhead` and `mt_idnum`, which take the one the model wrote or make one from the number that the other forms put behind `call_`. The reasoning of Magistral stands between two marks of its own, `[THINK]` and `[/THINK]`: `mi_tokens` puts them in the place of `<think>` and `</think>`.

<a id="an-embedding"></a>**An embedding** ([usage.md](usage.md#embeddings)) is one more reading of the same pass. A
file that says `pooling_type` 3 is an embedding model: the text is tokenized, the end token
of the file is put behind it, the tokens go through `dn_batch`, and the
vector is the output norm at the last token, scaled to the length 1 in double precision
(`em_run`). The product with the output matrix, which gives the logits, is left out: for
Qwen3-Embedding-0.6B that matrix (the lookup table, 151,669 rows of 1,024) has a third as
many weights as the 28 blocks together. The command begins with an empty context; the server
remembers the tokens whose keys and values the caches hold (`em_had`) and begins behind those the
next text has in common with them. That changes no bit, since a token's vector does not depend on
how the tokens are divided into batches (T-DENSE, T-EMBED). `serve` with such a file is a loop of its own in
`zzdense.s` (`em_serve`, with a reader of requests of its own, `em_handle`), one request at
a time. It shares the JSON routines, the comparison of routes, the sending of an answer and
the buffer of answers with the main server, and none of its state: no conversations, no
fibers, no queue. The main server answers the route with status 501.

**Nothing is passed over.** A key of the architecture that is not in the table stops the
program, one of a family the table does not name (`general.`, `tokenizer.` and three more) too, and so does a tensor without a place, with a message that names it. A model that
carries a familiar name but computes something else (experts in an architecture that has none here, a sliding window, scaled
positions) has such a key or tensor; without the rule it would give wrong tokens and no
error ([R4](standards.md#r4)).

<a id="the-speed-of-the-second-pass"></a>**The speed of the second pass** ([D115](decisions.md#d115)). A pass takes 1 to 128
tokens and goes from matrix to matrix with all of them, as in `model.s`.

- *Weights.* `dnl_weights` gives every matrix but the lookup table to `model_localize`, which copies it into
  private memory, each half of the rows on the node that multiplies with it, in the private forms of the
  kernels. Where `model.s` would leave its expert stacks in the file (little memory, or a processor on
  which a copy changes nothing), these matrices stay there too, but for Q8_0 where the processor has a form of its own for
  it. `INFERASM_MEM` decides it as for the language model. "Little memory" is less than 1.5 times the copy, in the machine or for the control group,
  and, beside it, the rows that are written anew on the way (Q5_0, Q5_1, and Q8_0 with a row that is no multiple of 256).
- *Q5_0 and Q5_1* become Q8_0 rows without loss: `q - 16` is a signed byte, the scale stays. Q5_1 is
  `x = d q + m`; what a signed byte does not hold is `m + 16 d` for every block, and that times the sum
  of the activation over the block is added behind the product (`dn_offs`). Where the matrices stay in
  the file, `dn_kq8` writes one row at a time in this form, just before its product; only the
  `m + 16 d`, a sixth of the bytes in the file, are in memory.
- *Float matrices* (`dn_fjob`): a group of up to 48 rows is opened to f32 in parts of 8 KB, which stay in the
  second-level cache while all tokens of the batch are multiplied with them, three rows with three tokens at
  a time.
- *Rows of more than 8,192 values* ([D118](decisions.md#d118)). `blas.s` has room for the activations of 128 tokens and eight such vectors
  for each, 8,192 values a slot, and `mv_begin` refuses a longer row. A vector of the pass takes as many slots
  as it needs, up to four (`dn_sl`); `mv_begin` is shown a short row of the same remainder, which decides the kernel, and
  the length is put right behind it.
- *Activations* are quantized once for the matrices that read the same ones (q, k and v; the gate and
  its partner), as long as their kernels want them in the same form.
- *The work on single tokens*, the norms, the heads, the rotation, the additions and the SwiGLU, is shared
  among the threads too (`dn_each`), from eight tokens on.
- *Keys and values* are half floats, one head after the other. A thread takes one head of up to 16 tokens
  at a time and opens a block of cells once for all of them (`dn_ajob`).

Tokens in batches of any size, with any number of threads, with the kernels of any level, the matrices in
private memory or in the file, and in both builds give the same bits (T-DENSE).

## State and its versions

The model carries state from token to token: the keys and values of full attention, the
fixed-size state of linear attention (2 MB per block), two short convolution windows, and
the history of the n-gram embedding.

- Keys and values are written by absolute position. Rejecting a token needs no undo.
- Everything else lives in **state sets**. In a batch, token t reads set t and writes set
  t + 1. Accepting the first n tokens of a batch is a pointer swap
  ([D10](decisions.md#d10)); there are 17 sets, so up to 16 drafted positions can be
  verified and accepted in part.
- The state of linear attention is not walked once per token. In a batch the delta rule
  of a block is one job for all tokens (`delta_job_b`): a row of the state (512 bytes) is
  read from the first token's set, goes through the tokens in order while it sits in the
  first-level cache, and each version that is kept is written to its set past the caches.
  Batches of more than 16 tokens (prompts) keep only the last version, and so does a
  token with its drafts: its pass keeps the inputs of every token's update, and when not
  all drafts are accepted, `fwd_commit` computes the accepted version from the first
  token's set with the same instructions in the same order (`delta_fix`,
  [D77](decisions.md#d77)). A unit of that job
  is a quarter of a head (32 rows), so the 16 heads of a socket are 64 units for its 12
  threads ([D43](decisions.md#d43)).
- A checkpoint is a copy of one set with its position.
- A conversation that is left is copied whole (ids, sets, checkpoints in use, its part
  of the caches indexed by position) and copied back when a prompt continues it; the
  large copies run on all threads in pieces of 1 MB (`par_copy`,
  [D58](decisions.md#d58)), that of a checkpoint too (`set_copy`).
- All of this exists once for each request that can run (`mcx`, the one in place, `mcx1` and
  the blocks `seq_slot` makes): a pass can carry the tokens of up to four sequences, each token
  with the sets, the position and the caches of its own sequence (`lay_seg`, `fwd_join` in
  `zzzseq.s`, [D34](decisions.md#d34), [D165](decisions.md#d165)).

## Speculative decoding

![Speculative decoding](img/speculative.svg)

Two sources of drafts, both checked the same way ([D13](decisions.md#d13),
[D17](decisions.md#d17), [D21](decisions.md#d21)):

- **The draft head.** Block 40 of the model file, or of another file given with `-M`
  ([D39](decisions.md#d39)), proposes the token after the next one from the residual of
  the last block. It has only 32,768 rows of the output layer ([D86](decisions.md#d86)): by default the first
  32,768 ids, where English and code are; with `-F`, the ids of a list first, such as
  the tokens of Turkish text ([D41](decisions.md#d41)). The last 2,048 of the rows follow
  the conversation: at the start of a request they go, in turn, to the tokens of the
  prompt that the head does not hold ([D57](decisions.md#d57)). With `-s gain` and temperature 0
  a draft step computes 16,384 rows first (the first 14,336 of the head and 2,048 that follow the
  conversation) and the rest of the head only when the best of them has a probability from 0.2 to 0.9
  ([D86](decisions.md#d86)). A miss costs speed, never
  correctness. After every pass the block's attention cache takes the keys and values
  of the new tokens (`mtp_fill`), without computing the attention itself
  ([D62](decisions.md#d62)). Those rows are copied at load into a matrix of their own, half on each
  socket ([D40](decisions.md#d40)). When the output layer is Q6_K, as in this model, the
  copy holds 4 bits a weight with an f16 scale for every 32 (`GT_N4`, 76 MB instead of
  110), and a row that follows the conversation is decoded from the output layer in
  memory and stored the same way ([D78](decisions.md#d78)); the pass that checks the
  drafts uses the output layer itself. A second draft is chained only when the first is at least
  0.95 probable ([D51](decisions.md#d51)), a third in the same way and only while at least
  80% of the rounds' first drafts were right lately ([D42](decisions.md#d42)). With
  `-s auto` these values are not fixed: before every round they are taken from one of
  three sets (`policy_auto`), by that share of right first drafts, with up to eight
  drafts a round where it is high, and the tokens an answer commits go to `mtp_follow`
  as a prompt's do ([D81](decisions.md#d81)). With `-s gain` the probability the head
  gives is not compared with a threshold at all. It is too sure of itself, so the share
  of such drafts that are right is read from a table by the depth of the draft and its
  probability (`gn_cal`), multiplied along the chain, and a draft joins the round while
  that share is worth what its position adds to the cost of the pass (`gn_tau`); the
  next draft step is computed only while that can still be expected (`gn_sig`), and
  drafting never pauses ([D84](decisions.md#d84)). With AVX-512 and one memory node both
  come from `env_tau` and `env_sig` in `src/zenv.s`, for a machine where a further
  position is cheap beside the pass ([D102](decisions.md#d102)). The table is the engine's unless the
  file of `-M` brings one for its block (the key `inferasm.gain.cal`, or `q4asm.gain.cal` as before D107; `gn_calp` then points
  into the mapped file, [D85](decisions.md#d85)).
- **Copy drafts.** When the last four tokens occurred earlier in the sequence and the
  draft head agrees with what followed them there, the following tokens are proposed: 4,
  then 9, then 15 per pass while every draft is accepted. When the sequence has no such
  place, a list of everything the server generated before, in any conversation, is asked
  in the same way (`corp_find`, [D32](decisions.md#d32)). With `-s gain` a copy starts
  as rounds of the draft head: a draft that is also the token of the earlier place
  counts as 0.97 sure, and such a round goes to 15 drafts. The rounds without draft
  steps begin once the copy has held for 16 tokens, and only while such rounds were
  mostly accepted whole lately (`gn_d`, kept for each of the requests a server can
  work on): one that ends inside a round of 15 costs about three times what a whole one
  saves ([D84](decisions.md#d84)).
- **Kept short answers.** A copy needs four tokens to find its place and the list holds
  generated tokens only, so the first three tokens of an answer are never copied: an answer
  of eight tokens, such as the JSON object of a decision, took two or three passes however
  often the server had given it. So the answers of 2 to 16 tokens are kept whole, 32 of
  them (`src/zzwhole.s`, [D112](decisions.md#d112)), but not one whose client left before its
  end ([D177](decisions.md#d177)). At the start of a round, when the
  answer so far and the round's token begin a kept answer, the rest of that answer is the
  round's drafts, through the same door as the frame of a tool call (`ext_ids`), without a
  draft step: an answer given again is one pass. Where some of those that fit were given
  behind a prompt with the same first 64 tokens as this one, only those are looked at
  (`am_begins`, 16 beginnings, [D141](decisions.md#d141)): a server that does several things
  tells them apart in the system message. Of several that fit, the one that followed
  the two answers before most often is taken, then the one that followed the answer before,
  then the one given most often, then the last. A wrong guess ends the round at the token
  that differs, and the next round finds the answer that has that token.
- **With the prompt.** Such a round is one pass of its own, and most of a pass is not its
  positions: before the first of them it has read every matrix all positions share. The
  last batch of the prompt reads them anyway. So an answer that is expected is put behind
  the prompt's last tokens (`src/zzwith.s`, [D114](decisions.md#d114)): the output layer is
  computed for the prompt's last position and for every draft, and the model's choice at
  each is compared with the draft behind it. A batch of more than 16 tokens keeps one state,
  its last; this one keeps a second, the state behind the prompt's last token
  (`src/zzpart.s`, [D116](decisions.md#d116)): that token writes the state set 2 and the
  first draft reads it, and the job of the delta rule ends a group of tokens there, so its
  rows pass through that set. When a draft was wrong, the prompt's tokens are committed
  from it and the tokens that are known by then are a batch of their own behind them, with
  the rest of a kept answer that begins like that as its drafts. No batch follows when the
  answer has ended ([D122](decisions.md#d122)): when the model chose the end, or when its
  token closed the object of a `response_format` answer, behind which only the end may
  come. The sequence then ends before those tokens, and a prompt that goes on from the answer reads
  them. So where a kept answer goes on at the last token of the expected JSON answer, the
  longer one is the draft, and one pass brings either. The token that closes the object is
  guessed, but has no position of the batch: the model chooses it behind the draft before it
  ([D125](decisions.md#d125)). It is done at temperature
  0, without tools or reasoning, with the other fibers idle, while the server's short
  answers were kept ones, given before, two times in three lately, and where the last
  batch has room for the drafts. For that room the prompt's batches may end elsewhere than at
  the multiples of 256: where it saves a pass they have 128 tokens each from where the
  sequence stands, and the checkpoint is taken behind the batch that passes a multiple. The same
  prompt again is answered from the logits kept of those batches, without a pass. What the
  answer's tokens took of the batch counts as time of the answer in what the server
  reports.

The verifying pass computes every position with the same arithmetic, in the same order, as
a pass for a single token would. The token the sampler picks at a position is the token
plain decoding would have picked; with a temperature above zero the draft is drawn with
the random number the target will use there. So the text is identical, and the test
T-SPEC checks exactly that. When too few drafts are accepted, drafting pauses for a while.

Drafts for tool calls: while the model writes a tool call, the server offers the part
of its frame that the tool list of the request fixes (function name, next required
parameter, closing tags) as drafts ([D27](decisions.md#d27)); the tool of the call is
looked up in the request once a call ([D64](decisions.md#d64)).

## LoRA adapters

`--lora <file>` and `--lora-scaled <file> <scale>` name up to eight adapters in GGUF form
([usage.md](usage.md) has the options and what an adapter may hold). `lora.s`
applies them without changing a weight of the model:

- **At start.** `lora_load` runs once the model's files, and the file of `-M`, are
  mapped. Each adapter file goes through the same reader (`gguf_load`). Its metadata
  must name the architecture `qwen4exp` and the type `lora`. Every pair of tensors
  `<name>.lora_a` and `<name>.lora_b` must belong to a tensor of the model that is a
  matrix of a product, one of the two lookup tables or one of the two convolutions
  (`model_lora_kind`; a norm or another vector is refused), once in a file, with its
  shape, a rank from 1 to 8192 and weights in F16, BF16 or F32. Anything else ends the
  program with a message ([R4](standards.md#r4)). The adapter's matrices stay in the
  mapped file, in the precision they are stored in; a tensor keeps a list of its
  adapters in the order of the command line.
- **A matrix product.** The product itself is as without adapters: quantized weights,
  quantized activation, the same kernels. Beside it, `mv_seg` and `mv_pair` (`blas.s`)
  note the adapters of the segment's tensor and the float activation of each pair
  (`lora_segment`, `lora_record`). `mv_run` calls `lora_prepare`, which multiplies the
  activation with A once for each pair (shared with the two helper threads through
  `pool_pair` when there are several) and puts `lora_after` in the place of the
  product's post-operation. In the row job every thread then adds, to each row it has
  computed, the row of B times that vector times the adapter's coefficient, and goes on
  to the post-operation the product had. A stack of experts has an A and a B for every
  expert; a segment must lie within one expert.
- **The draft head.** Its matrix is a copy of rows of the output layer, so it takes the
  output layer's adapters with the list of the rows it holds (`lora_alias`).
- **The lookup tables.** A row of the token embeddings or of the n-gram table is
  dequantized first; `lora_lookup` then adds the row of A for that id times B.
- **The two convolutions** (linear attention and the n-gram embedding) read their
  weights directly, not through a product. Their updated weights are computed once at
  start.

The size and the modification time of every adapter file and its scale go, in their
order, into the identity that the file of `-k` carries (`gguf_id`), so conversations
kept with one set of adapters are not brought back under another. `-q` enters it too
(`lossy_id`).

T-LORA checks products, rows of single experts, lookups, the convolution weights and
adapters that must be refused against NumPy ([testing.md](testing.md)). It does so with
`test-linear`, `test-linear-at` and `test-lookup` on small files the test writes. The
model's matrices in them are F32, the adapters' F16, BF16 and F32, so no product of
quantized weights is checked with an adapter. No saved check runs the model with an
adapter. The adapters came with commit `d279755` (2026-12-20);
[decisions.md](decisions.md) has no entry on their design, only what that commit did to
the placement of the code ([D89](decisions.md#d89)).

## The macOS layer

The engine makes Linux system calls and nothing else. The second build target
(`make inferasm-macos`) assembles the same sources with the symbol `MACOS`, and that changes
one thing: the mnemonic `syscall` becomes a macro (`defs.inc`), so that every system call
of the engine is `call os_call`. `os_call` (`macos.s`) takes the Linux call number and
arguments, makes the macOS call that does the same, and returns the result where Linux
returns it. An error comes back as a negative number, as on Linux; `EAGAIN`, the one
error the engine tests for whose number differs, is translated, and the others keep the
number macOS gives.

- A table by Linux call number, of 31 entries, leads to a routine for each call.
  Thirteen calls differ in the number only (`read`, `write`, `close`, `poll`, `socket`,
  `listen`, `accept` among them). Others differ in bits or layouts (`open`, `fstat`,
  `mmap`, `bind`, `setsockopt`, `sendto`, `recvfrom`), and `madvise` is given in pieces
  of 128 KiB.
- `clone` becomes `bsdthread_create`: the new thread starts in a routine of the layer,
  which leaves it where `clone` would have, after the call and on its own stack.
  `futex` becomes `ulock_wait` and `ulock_wake` on the same word. macOS has no call
  that pins a thread, so `sched_setaffinity` does nothing. `sysinfo` is answered with
  the memory of the machine alone, from `sysctl` `hw.memsize`.
- A signal enters through a trampoline of the layer, which calls the engine's handler
  and returns to the kernel.
- The program is linked as on Linux. `tools/elf2macho.py` writes a Mach-O header over
  the ELF header and keeps every segment where it is: a static executable, without
  libc and without the system's dynamic linker.

The numbers and layouts are those of one release, macOS 10.14.6. `tests/darwin_emu.s`
is a stand-in for that kernel on Linux, written from the kernel's sources and not from
the layer; the build `inferasm-macemu` runs the engine through the layer and the stand-in,
so the layer can be checked where the engine is developed.
[machines/mbp2019.md](machines/mbp2019.md) owns the table of calls, the reasons, and
what is verified and what is not.

## Memory

| What | Size | Where |
|---|---|---|
| The model file | 2 splits, mapped read-only | page cache; with `-w` the experts in it are locked there ([D159](decisions.md#d159)) |
| Private copy of the weights | 22.7 GiB where every matrix is copied (the server); 2.3 GiB where the expert stacks (20.4 GiB) stay in the mapped file ([machines/laptop.md](machines/laptop.md#what-the-program-finds-and-takes)). The two lookup tables are not in it | half on each socket, by rows: 11.46 and 11.39 GiB of private memory on the server's two nodes after a start, the state included (2026-12-10, [machines/dl360p.md](machines/dl360p.md#constants-chosen-on-this-machine)) |
| Private copy of the lookup tables (`-P`) | 11.0 GiB: the n-gram table (10.7 GiB) and the token embeddings (0.27 GiB), by their shapes ([SPEC.md](../SPEC.md), section 1) and their type, IQ4_NL | where memory is free; pages of the file that the copy brought into the page cache are given back |
| Workspace of a token | about 1.7 MB, one per position of a batch | main thread's socket |
| State sets | 17 sets of about 66 MB for each request that runs (`-R`) | written by the threads that update them; those of the second to the fourth request are used from the first request on that finds the others busy |
| Attention cache | 23.9 KB per token of context, half floats | grows with the context, up to 262,144 tokens ([D100](decisions.md#d100)); one for each request that runs; after a request on a fiber but the first what lies behind 131,072 tokens goes back, or all of it when the others have or get long sequences ([D104](decisions.md#d104)) |
| Checkpoints | 16 copies of a state set, for each request that runs | allocated at start |
| Kept sequences | up to 4 (`-c`: 1 to 16), and a spare place; each its attention caches (23.9 KB per token) and its checkpoints (up to 1 GB) | address space at start, memory as they are used; the caches of all places together at most those of 131,072 tokens a place, the spare one counted ([D100](decisions.md#d100)), less what all fibers have beyond 262,144 tokens together (`park_limit`, [D104](decisions.md#d104)) |

There is no allocator: memory comes from `mmap`, and nearly everything is allocated at
start and kept while the program runs. One exception comes with a request: a piece of
text of more than 8,192 bytes without a break gets tables for its length, 12 bytes for
each of its bytes and at most 2.4 MB, which go back to the system when it is tokenized (`bpe_long`
in `zzlong.s`, [D168](decisions.md#d168)).

Several model files are read into one tensor table, and the first tensor of a name is the
one used. `tools/q8_convert.py` relies on that: its overlay, given before the model, takes
the place of single matrices without a second copy of the model. The metadata table works
the same way, so an overlay holds none of the model's keys but `general.architecture`. The
entries behind it stay in the table: `model_localize` copies them too, and `env_policy`
counts them.

`deploy/install` works out the need of a server before it is started: weights that are
copied, the lookup tables with `-P`, the experts' page cache when they stay in the file, two
running and the kept conversations at a stated length (110,000 tokens unless `--context`
says otherwise), and a reserve of 4 GiB. It repeats the engine's rule for copying (memory of
1.5 times the weights, in the machine and by the limits of the control groups, those in files beside the unit among them, and the `avx` kernels or two memory nodes); a change of that rule
must be made there too. Of two tensors of one name both are counted, as both are copied.

## Errors

A failure ends the program through `die` with a message that starts with `inferasm: `
([R4](standards.md#r4)). The exception is the server's request path, where bad input from
a client is answered with an HTTP error and the server continues. The rule is that no
routine returns a wrong result silently: sizes, types and block multiples are checked
where the data enters. Output is part of it since [D90](decisions.md#d90): every write to
standard output ends in `out_write` (`zzio.s`), which writes all of the bytes or ends the
program with a message and exit status 1. The command `serve` drops them and goes on.
Where the code does not meet the rule,
[plan.md](plan.md#open-items) lists it.

### Short requests during long prefill

When every fiber is busy, the primary fiber may yield after 10 s of
prefill for a request of at least 64 KiB. The first queued request of at most
32 KiB moves to the front if a spare queue slot is available. The suspended
request follows it, with its normal token-prefix check on resumption.
Wire bytes are a scheduling heuristic. Neither generation nor another
fiber is preempted. Up to seven more yields are allowed, each after at least
30 s of resumed prefill, the last after 60 s; then one every 60 s for as long as each brings
the prompt 256 tokens further (`y_left`, [D104](decisions.md#d104)). See tests/latency_queue.py (fresh server, port argument).

A request that waits on the primary fiber for another's reading yields by the same rules.
What is known of a request from its first start (`created`, its start time, whether `-L`
saved it, its cached and shared tokens, whether the head of its stream was sent, its id) or from its
arrival in the queue (when that was, where its body lies) lies in a table with one entry per
request buffer (`rq_tab` in `zserve.s`), which is cleared when the buffer is freed and when a
new request is read into it.

Streams in the queue are told that the server is at work by the fiber that runs, where it
looks for new connections (`sv_door`). It writes to a connection only when `poll` finds room
and never waits for one. Before the head of a request that has not begun is sent, everything
that `chat_complete` could refuse it for is checked on its body (`sv_known`); the length of
the prompt by a count that is never below the true one (`sv_fits`), which must grow with what
`render_prompt` adds to the text. An error that comes after the head all the same goes out as
an event of the stream (`sv_reply`).
