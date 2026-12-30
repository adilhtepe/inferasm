#!/usr/bin/env python3
"""Writes the landing page of the project for GitHub Pages: docs/index.html in English and
docs/tr/index.html in Turkish (plain HTML; the script needs nothing but Python; docs/site.css
and docs/site.js are written by hand).  GitHub Pages serves the directory docs/ of the branch
main.  The page asks Google Fonts for its three typefaces.

Run from the repository root:  python3 tools/webpage.py

The page has no numbers of its own.  Read from README.md and README.tr.md, and compared
between the two: the size of the program, the number of its lines, the table of speeds and
the passes a second of the engine and of the memory.  The other figures and dates of the
page are listed in NEED with the words of the README around them, and the commands and the
output of `env` are those of README.md and docs/usage.md: when a README no longer has one
of them the script stops, so run it again after a README has changed.  What it cannot
see: a sentence of the page (the texts in T) that was changed here and not in the README.
"""
import html
import os
import re
import sys

SITE = "https://adilhtepe.github.io/inferasm/"
REPO = "https://github.com/adilhtepe/inferasm"
BLOB = REPO + "/blob/main/"
FONTS = ("https://fonts.googleapis.com/css2?family=IBM+Plex+Mono:wght@400;500;600&family=IBM+Plex+Sans:wght@400;600"
         "&family=Pixelify+Sans:wght@500;700&display=swap")
SCALE = 110.0           # tokens a second at the right end of a bar


def stop(why):
    sys.exit("tools/webpage.py: " + why)


def read(path):
    with open(path, encoding="utf-8") as f:
        return f.read()


README = {"en": read("README.md"), "tr": read("README.tr.md")}


def found(lang, pattern):
    m = re.search(pattern, README[lang], re.S)
    if not m:
        stop("the README (%s) has nothing like %r any more" % (lang, pattern))
    return m.group(1)


def table(lang):
    """The seven rows of the table of speeds: the request, llama.cpp, inferasm, inferasm -s auto."""
    head = {"en": "| Request (generation, tokens per second) | llama.cpp server | inferasm | inferasm `-s auto` |",
            "tr": "| İstek (üretim, saniyede token) | llama.cpp sunucusu | inferasm | inferasm `-s auto` |"}[lang]
    if README[lang].count(head) != 1:
        stop("the README (%s) no longer has the table of speeds with its four columns in their order" % lang)
    rows = []
    for line in README[lang][README[lang].index(head):].split("\n")[2:]:
        if not line.startswith("|"):
            break
        rows.append([c.strip() for c in line.strip().strip("|").split("|")])
    last = {"en": "Prompt processing", "tr": "İstem işleme"}[lang]
    if len(rows) != 7 or any(len(r) != 4 for r in rows) or rows[6][0] != last:
        stop("the table of speeds of the README (%s) is not seven rows of four cells that end with %r" % (lang, last))
    return rows


NUMBER = r"\d+(?:[.,]\d)?"
CELL = re.compile(r"(?:|(%s)|(%s) (?:to|ile) (%s)(?: arası)?)$" % (NUMBER, NUMBER, NUMBER))


def span(cell):
    """'23.3' -> (23.3, 23.3); '32 to 46' or '32 ile 46 arası' -> (32.0, 46.0); '' -> None.  Anything else stops."""
    m = CELL.match(cell)
    if not m:
        stop("a cell of the table of speeds is neither a number nor a range: %r" % cell)
    n = [float(x.replace(",", ".")) for x in m.groups() if x]
    if n and not 0 < n[0] <= n[-1] <= SCALE:
        stop("a speed of the table is beyond the scale of the chart (%g): %r" % (SCALE, cell))
    return (n[0], n[-1]) if n else None


ROWS = {lang: table(lang) for lang in README}
for a, b in zip(ROWS["en"], ROWS["tr"]):
    if [span(c) for c in a[1:]] != [span(c) for c in b[1:]]:
        stop("the two READMEs give other numbers for %r" % a[0])

SIZE = found("en", r"one\s+static binary of (\d+) KB")
if SIZE != found("tr", r"(\d+) KB'lık tek bir statik program"):
    stop("the two READMEs give other sizes of the program")
LINES = {"en": found("en", r"It is ([\d,]+) lines of GNU assembler"), "tr": found("tr", r"([\d.]+) satır GNU assembler")}
if LINES["en"].replace(",", "") != LINES["tr"].replace(".", ""):
    stop("the two READMEs give other numbers of lines")
BOUND, MADE = found("en", r"That allows (\d+)\s+passes a second"), found("en", r"the engine\s+makes (\d+)\.")
if (BOUND, MADE) != (found("tr", r"saniyede (\d+) geçişe yeterdi"), found("tr", r"motor (\d+) yapıyor")):
    stop("the two READMEs give other numbers of passes a second")

# The other figures and dates of the page, each with the words of its README around it (line
# breaks of the README count as blanks).
NEED = {
    "en": ["two-socket Xeon server from 2013", "1.4 to 2 times as fast as llama.cpp with the same model file, measured back to back on 2026-12-07",
           "ran on 2026-12-07; the inferasm columns are the server's own timers of 2026-12-14",
           "Back to back on 2026-12-07 inferasm made 44.6, 26.3 and 22.1 tokens per second",
           "(`-M`)", "(`-F`)", "(`-P`)", "Without them the drafts are right less often, and new text can wait for the disk",
           "`-s auto`** lets the drafting thresholds follow the text",
           "2 x Xeon E5-2697 v2 (24 cores, AVX without AVX2) with 128 GB of DDR3-1600, 24 threads, temperature 0",
           "reads 2.9 GB of weights, and the memory of this server delivers 91.5 GB/s",
           "On a text of 2,600 tokens", "(95.6% and 96.9% against 95.5% and 98.0%, in two parts of the text)",
           "a context of 262,144 tokens", "The context ends at 262,144 tokens", "Two requests at a time", "up to eight at once",
           "Qwen3-Embedding-0.6B", "35 billion parameters", "`Qwen4-35B-A3B-Uncensored-Heretic-UD-Q4_K_XL`, 36 GB together",
           "floats are 8 wide, integers 16 bytes wide", "an L2 cache of 512 sets", "Kernels of 256 bits", "Kernels of 512 bits",
           "the intermediate vectors of all 40 blocks", "2 x Xeon E5-2697 v2, 128 GB on two nodes", "Ryzen 9 7950X, 64 GB",
           "prompts 1.4 to 1.5 times as fast as with AVX2", "Core Ultra 5 225H, 32 GB", "Core i5-8279U, 8 GB",
           "with the bits of the x86 engine", "read from the disk at up to half a token a second", "from 2026-12-07 on", "copyright 2026 Adil Hüsrev Tepe"],
    "tr": ["2013'ten kalma iki soketli bir Xeon sunucu", "2026-12-07'de aynı model dosyasıyla art arda yapılan ölçümde llama.cpp'den 1,4 ile 2 kat hızlı",
           "2026-12-07'de koştu; inferasm sütunları sunucunun kendi sayaçlarından, 2026-12-14 tarihlidir",
           "2026-12-07'de art arda ölçüldüğünde inferasm ilk üç istekte saniyede 44,6, 26,3 ve 22,1 token üretti",
           "(`-M`)", "(`-F`)", "(`-P`)", "Bunlar olmadan taslaklar daha az tutar ve yeni metin diski bekleyebilir",
           "`-s auto`**, taslak eşiklerinin metne göre değişmesini sağlar",
           "2 x Xeon E5-2697 v2 (24 çekirdek, AVX var, AVX2 yok), 128 GB DDR3-1600, 24 iş parçacığı, sıcaklık 0",
           "2,9 GB ağırlık okur, bu sunucunun belleği ise 91,5 GB/s verir",
           "2.600 token'lık bir metinde", "(metnin iki parçasında %95,6 ve %96,9; llama.cpp'nin kendisiyle %95,5 ve %98,0)",
           "262.144 token'lık bağlam", "Bağlam 262.144 token'da biter", "Aynı anda iki istek", "aynı anda en çok sekiz tane",
           "Qwen3-Embedding-0.6B", "35 milyar parametreli", "ikisi birlikte 36 GB",
           "ondalık sayılar 8'li, tamsayılar 16 baytlık işlenir", "L2 önbelleği 512 kümeli", "256 bitlik rutinler", "512 bitlik rutinler",
           "40 bloğun hepsinin ara vektörleri", "2 x Xeon E5-2697 v2, iki düğümde 128 GB", "Ryzen 9 7950X, 64 GB",
           "istemler AVX2'ye göre 1,4 ile 1,5 kat hızlı", "Core Ultra 5 225H, 32 GB", "Core i5-8279U, 8 GB",
           "x86 motoruyla aynı bitlerle", "diskten okunarak saniyede en çok yarım token yazıyor", "2026-12-07'den itibaren", "telif hakkı 2026 Adil Hüsrev Tepe"],
}
for lang, words in NEED.items():
    flat = " ".join(README[lang].split())
    for w in words:
        if w not in flat:
            stop("the README (%s) no longer says %r, which the page repeats" % (lang, w))

logo = re.search(r'<path fill="#0B0B0B" d="([^"]+)"', read("docs/img/logo/mark.svg"))
if not logo or "M4 6h2v1h-2z" in logo.group(1) or "M10 6h2v1h-2z" in logo.group(1):
    stop("docs/img/logo/mark.svg has no black path, or the chip no longer has its eyes at (4, 6) and (10, 6)")
MARK = logo.group(1)                # the chip of the logo

ENV = """processor: AVX2 and AVX-VNNI
kernels:   vnni (kfile.inc)
memory:    31574 MiB
weights:   decided when a model is loaded, by its size
nodes:     1
threads:   12
cpus:      0 1 2 3 4 5 6 7 8 9 10 11 12 13
build:     0123456789abcdef"""
usage = read("docs/usage.md")
if "On a laptop with a Core Ultra 5\n225H:\n\n" + "\n".join("    " + line for line in ENV.split("\n")) not in usage:
    stop("docs/usage.md no longer has the output of `env` on the laptop that the page shows")
SERVE = "./inferasm serve 8189 /path/to/model-00001-of-00002.gguf /path/to/model-00002-of-00002.gguf"
ASK = """curl -s http://127.0.0.1:8189/v1/chat/completions -H 'Content-Type: application/json' -d '{
  "messages": [{"role": "user", "content": "Explain what a cache line is in two sentences."}],
  "max_tokens": 120
}'"""
DECIDE = """curl -s http://127.0.0.1:8189/v1/systemone -d '{
  "state": "Could you send me a copy of the invoice of March?",
  "questions": {"request": {"type": "noul", "instructions": "Does the message ask for something?"}}
}'"""
EMBED = ("./inferasm serve 8190 /path/to/Qwen3-Embedding-0.6B-Q8_0.gguf",
         """curl -s http://127.0.0.1:8190/v1/embeddings -d '{"input": ["a text", "another one"]}'""")
for command in (SERVE, ASK, DECIDE) + EMBED:
    if command not in README["en"]:
        stop("the README no longer has the command %r" % command[:50])

T = {
    "en": {
        "lang": "en", "root": "", "img": "img/", "other": "tr/", "other_name": "Türkçe", "other_lang": "tr", "url": SITE,
        "title": "inferasm: a language model server in x86-64 assembly",
        "desc": "A language model server written entirely in x86-64 assembly: no libraries, no libc, one static binary. "
                "It runs Qwen4-35B-A3B on the processor alone, behind an OpenAI-compatible API.",
        "skip": "Skip to the content", "nav_label": "On this page",
        "nav": [("results", "Results"), ("start", "Quick start"), ("how", "How it works"), ("machines", "Machines"), ("docs", "Documents")],
        "logo_alt": "inferasm",
        "h1": "A language model server written entirely in <span class=\"nb\">x86-64</span> assembly",
        "lead": "No libraries, no libc, one static binary of %s KB. inferasm runs Qwen4-35B-A3B, a mixture-of-experts model "
                "with 35 billion parameters, on the processor alone, and serves it through an OpenAI-compatible API." % SIZE,
        "fine": "%s lines of GNU assembler that talk to Linux through system calls only." % LINES["en"],
        "btn_code": "Read the code on GitHub", "btn_start": "Quick start",
        "what_h": "What it serves",
        "terms": [
            ("Chat", "<code>/v1/chat/completions</code> with streaming, tool calls, JSON answers, reasoning on request and the usual "
                     "sampling parameters. Two requests at a time, more in a queue, a context of 262,144 tokens."),
            ("Speculative decoding", "With the model's own draft block and with copies from the context. The text is exactly that of "
                                     "plain decoding."),
            ("Kept conversations", "A request that continues an earlier conversation pays only for its new tokens; with <code>-k</code> "
                                   "in a file, also after a restart of the server."),
            ("Decisions", "A text, a question and its options in; a probability for every option out, from one reading of the prompt "
                          "and without generating text; with the language model or a small one."),
            ("Embeddings", "With a model trained for them, Qwen3-Embedding-0.6B: whole or shortened vectors, of texts or token ids."),
            ("Other models", "Small models of the families <code>llama</code>, <code>qwen2</code> and <code>qwen3</code>: in the chat server, "
                             "without tools, when it knows their chat template, and as text on the command line."),
            ("LoRA adapters", "In GGUF form, up to eight at once."),
            ("One build", "For every x86-64 Linux machine with AVX and F16C. The program finds the processor, the cores and the memory "
                          "when it starts, and takes the kernels that fit, up to AVX-512."),
        ],
        "res_h": "Measured on a server from 2013",
        "res_intro": "inferasm was written for a two-socket Xeon server. There it generated text 1.4 to 2 times as fast as llama.cpp "
                     "with the same model file, measured back to back on 2026-12-07, with the same quality of text, and it has become "
                     "faster since.",
        "key": ("llama.cpp server", "inferasm"), "chart_label": "Generation speed in tokens per second, llama.cpp and inferasm",
        "auto": "with <code>-s auto</code>: %s",
        "res_note1": "Generation in tokens per second (the last row: prompt processing), through the HTTP endpoint at temperature 0, "
                     "on 2 x Xeon E5-2697 v2 (24 cores, AVX without AVX2) with 128 GB of DDR3-1600 and 24 threads.",
        "res_note2": "The two programs were not measured on the same day: llama.cpp, with its own speculative decoding, on 2026-12-07; "
                     "inferasm by the server's own timers on 2026-12-14, with three options the quick start below leaves out "
                     "(<code>-M</code>, <code>-F</code>, <code>-P</code>); without them the drafts are right less often, and new "
                     "text can wait for the disk. <code>-s auto</code> lets the drafting thresholds follow the text. Back to back on "
                     "2026-12-07 inferasm made 44.6, 26.3 and 22.1 tokens per second on the first three requests. "
                     "<a href=\"%sdocs/plan.md\">The record of the measurements</a>." % BLOB,
        "q_h": "The same quality",
        "q_p": "The products use the same integer arithmetic on the same quantized weights as llama.cpp. On a text of 2,600 tokens "
               "the perplexity lies inside or next to the range of llama.cpp's own results with two batch sizes, and inferasm agrees "
               "with llama.cpp on the most likely token about as often as llama.cpp agrees with itself (95.6% and 96.9% against "
               "95.5% and 98.0%, in two parts of the text).",
        "c_h": "The limit is the memory bus",
        "c_p": "One pass of the model reads 2.9 GB of weights, and the memory of this server delivers 91.5 GB/s. That allows %s "
               "passes a second if the arithmetic cost nothing; the engine makes %s." % (BOUND, MADE),
        "meter": "%s of the %s passes a second that the memory allows" % (MADE, BOUND),
        "c_p2": "Every token beyond one a pass is a draft that was right. <a href=\"%sdocs/performance.md\">Where the time goes, "
                "what made it faster and what did not</a>." % BLOB,
        "start_h": "Quick start",
        "start_need": "You need Linux on x86-64 with AVX and F16C, GNU binutils (<code>as</code>, <code>ld</code>, <code>size</code>), "
                      "<code>make</code> and <code>awk</code>, and the model as GGUF files of the architecture <code>qwen4exp</code>. "
                      "The engine was built and measured with the two splits of "
                      "<code>Qwen4-35B-A3B-Uncensored-Heretic-UD-Q4_K_XL</code>, 36 GB together.",
        "steps": ["Build it.", "See what it finds on your machine, and what it takes from that.",
                  "Start the server. A split model is given as all of its files, in order.", "Ask it something."],
        "start_note": "The server listens on 127.0.0.1 only. Options stand before the command, as in "
                      "<code>./inferasm -s auto -P serve ...</code>; <a href=\"%sdocs/usage.md\">docs/usage.md</a> has all of them, "
                      "with the entry for an agent framework." % BLOB,
        "copy": "Copy", "copied": "Copied",
        "dec_h": "Decisions",
        "dec_p": "<code>POST /v1/systemone</code> of the same server answers questions about a text with the probabilities of their "
                 "options: yes or no, one of several, or a place on a scale. The probabilities are the model's own and not calibrated.",
        "emb_h": "Embeddings",
        "emb_p": "With a model trained for embeddings in the place of the language model, the same program is a server for them.",
        "how_h": "How it works",
        "works": [
            ("overview.svg", "From a chat request to the two processor sockets", "One program from the socket to the memory bus",
             "<code>http.s</code> reads the request, <code>json.s</code> parses it, <code>chat.s</code> renders the chat template and "
             "handles tools and sampling, <code>gen.s</code> drives speculative decoding, <code>model.s</code> is the forward pass, "
             "<code>qdot.s</code> and <code>blas.s</code> are the kernels, <code>thread.s</code> is the thread pool, and "
             "<code>fiber.s</code> runs two requests at a time.", "docs/architecture.md", "The whole way of a request"),
            ("numa.svg", "How a matrix is placed and read on the two sockets", "Written for one processor",
             "The Xeon E5-2697 v2 has AVX and F16C but no AVX2: floats are 8 wide, integers 16 bytes wide, there is no fused "
             "multiply-add and no gather. It has two sockets with their own memory channels, an L2 cache of 512 sets, a prefetcher "
             "that stops at every page and another that couples cache lines in pairs. Each of these facts shaped a part of the engine.",
             "docs/hardware.md", "The processor, fact by fact"),
            ("speculative.svg", "Speculative decoding", "Several tokens for one read of the weights",
             "Since the memory bus is the limit, the way to more tokens per second is more tokens per pass. After every pass the "
             "draft head proposes the next tokens. The following pass verifies them together with the real token, and every correct "
             "draft is a token that cost no read of its own. The model's own choice decides at every position.",
             "docs/architecture.md#speculative-decoding", "How drafts are made and checked"),
        ],
        "mach_h": "One build, and the machine decides",
        "mach_p": "There is one branch and one build. What the program finds when it starts decides what it does.",
        "env_cap": "On a laptop with a Core Ultra 5 225H:",
        "find": ("What it finds", "What it takes"),
        "finds": [("AVX", "The kernels the engine was written with, on private forms of the weights"),
                  ("AVX2, or AVX2 with AVX-VNNI", "Kernels of 256 bits on the weights in the order of the file"),
                  ("AVX-512 with VNNI", "Kernels of 512 bits")],
        "bits": "On this model every choice of kernels computes the same products, bit for bit (test T-ISA; "
                "<a href=\"%sdocs/usage.md#the-machine\">the exceptions, which it does not meet, and what was not compared</a>)." % BLOB,
        "mach": ("Machine", "State"),
        "machs": [("HP ProLiant DL360p Gen8: 2 x Xeon E5-2697 v2, 128 GB on two nodes", "docs/machines/dl360p.md",
                   "The engine was written, tuned and measured here, and runs as a service"),
                  ("A shared server: Ryzen 9 7950X, 64 GB", "docs/machines/ryzen7950x.md",
                   "The AVX-512 kernels were written here: prompts 1.4 to 1.5 times as fast as with AVX2"),
                  ("A laptop: Core Ultra 5 225H, 32 GB", "docs/machines/laptop.md", "Runs with AVX-VNNI"),
                  ("MacBook Pro 13-inch 2019: Core i5-8279U, 8 GB", "docs/machines/mbp2019.md",
                   "A static Mach-O program is built on Linux. It has not run on the MacBook yet")],
        "a64": "<code>make inferasm-a64</code> builds the engine for 64-bit ARM processors with the dot product, from "
               "<code>a64/</code>: everything the Linux build does, with the bits of the x86 engine. On two Neoverse-N1 cores "
               "Qwen3.5 with 2 and 9 billion weights writes about 10 and 3 tokens a second; Qwen4-35B-A3B, read from the disk, writes at most half a token. "
               "<a href=\"%sdocs/arm64.md\">Plan and record</a>." % BLOB,
        "test_h": "Checked against references",
        "test_p": "Every kernel and every layer was compared with an independent reference before other code was built on it: "
                  "gguf-py for the file format and the dequantizers, NumPy for the products and functions, llama.cpp for the "
                  "tokenizer, for the intermediate vectors of all 40 blocks and for the logits.",
        "test_p2": "This runs the checks that need no model. <a href=\"%sdocs/testing.md\">Every test with what it proves</a>." % BLOB,
        "lim_h": "Before you use it",
        "lims": ["One model a process, two chat requests at a time, on the loopback interface, without authentication of its own.",
                 "The context ends at 262,144 tokens.",
                 "Not implemented: <code>n</code>, <code>logprobs</code>, images. A JSON schema makes the answer a JSON object, but "
                 "the schema is not enforced.",
                 "The server generates text with Qwen4-35B-A3B only."],
        "lim_more": "<a href=\"%sdocs/usage.md#limits\">All limits</a>." % BLOB,
        "docs_h": "Read further", "docs_note": "",
        "docs": [("docs/usage.md", "Using it", "Commands, options, routes, limits"),
                 ("docs/architecture.md", "Architecture", "How a request becomes tokens"),
                 ("docs/model.md", "The model", "What it computes, block by block, in plain words"),
                 ("docs/hardware.md", "The hardware", "The target processor and what was taken into account for it"),
                 ("docs/performance.md", "Performance", "Where the time goes, what made it faster, what did not"),
                 ("docs/testing.md", "Testing", "How correctness is established against llama.cpp"),
                 ("docs/decisions.md", "Decisions", "Every decision with its reason and its measurement"),
                 ("SPEC.md", "The specification", "The exact forward pass, section by section")],
        "foot1": "inferasm was written with <a href=\"https://claude.com/claude-code\">Claude Code</a>, working with its author, from "
                 "2026-12-07 on. Thanks to the <a href=\"https://github.com/ggml-org/llama.cpp\">llama.cpp</a> project, whose code "
                 "is the reference this engine was checked against, and whose GGUF format it reads.",
        "foot2": "<a href=\"%sLICENSE\">MIT license</a>, copyright 2026 Adil Hüsrev Tepe. The model file the engine reads is not part "
                 "of the repository and has its own terms. <a href=\"%s\">github.com/adilhtepe/inferasm</a>" % (BLOB, REPO),
    },
    "tr": {
        "lang": "tr", "root": "../", "img": "../img/tr/", "other": "../", "other_name": "English", "other_lang": "en", "url": SITE + "tr/",
        "title": "inferasm: x86-64 assembly ile yazılmış bir dil modeli sunucusu",
        "desc": "Baştan sona x86-64 assembly ile yazılmış bir dil modeli sunucusu: kütüphane yok, libc yok, tek bir statik program. "
                "Qwen4-35B-A3B'yi yalnız işlemcide çalıştırır ve OpenAI uyumlu bir API ile sunar.",
        "skip": "İçeriğe geç", "nav_label": "Bu sayfada",
        "nav": [("results", "Sonuçlar"), ("start", "Hızlı başlangıç"), ("how", "Nasıl çalışır"), ("machines", "Makineler"), ("docs", "Belgeler")],
        "logo_alt": "inferasm",
        "h1": "Baştan sona <span class=\"nb\">x86-64</span> assembly ile yazılmış bir dil modeli sunucusu",
        "lead": "Kütüphane yok, libc yok, %s KB'lık tek bir statik program. inferasm, 35 milyar parametreli bir uzman karışımı "
                "modeli olan Qwen4-35B-A3B'yi yalnız işlemcide çalıştırır ve OpenAI uyumlu bir API ile sunar." % SIZE,
        "fine": "Linux ile yalnız sistem çağrılarıyla konuşan %s satır GNU assembler kodu." % LINES["tr"],
        "btn_code": "Kodu GitHub'da okuyun", "btn_start": "Hızlı başlangıç",
        "what_h": "Neler sunar",
        "terms": [
            ("Sohbet", "<code>/v1/chat/completions</code>: akışlı yanıt, araç çağrıları, JSON yanıtlar, istenirse akıl yürütme ve "
                       "bilinen örnekleme ayarları. Aynı anda iki istek, fazlası için kuyruk, 262.144 token'lık bağlam."),
            ("Spekülatif üretim", "Modelin kendi taslak bloğuyla ve bağlamdan kopyalarla. Çıkan metin, düz üretimin metniyle birebir "
                                  "aynıdır."),
            ("Saklanan konuşmalar", "Önceki bir konuşmayı sürdüren istek yalnız yeni token'larının bedelini öder; <code>-k</code> ile "
                                    "konuşmalar dosyada durur ve sunucu yeniden başlasa da geçerlidir."),
            ("Kararlar", "Bir metin, bir soru ve seçenekleri girer; istem bir kez okunur, metin üretilmeden her seçenek için bir "
                         "olasılık çıkar; dil modeliyle ya da küçük bir modelle."),
            ("Embedding'ler", "Bunun için eğitilmiş bir modelle: Qwen3-Embedding-0.6B. Tam ya da kısaltılmış vektörler, metinden ya da "
                              "token numaralarından."),
            ("Başka modeller", "<code>llama</code>, <code>qwen2</code> ve <code>qwen3</code> ailelerinin küçük modelleri: sohbet şablonları "
                               "tanınıyorsa araçsız olarak sohbet sunucusunda, ayrıca komut satırında metin üretirler."),
            ("LoRA uyarlayıcıları", "GGUF biçiminde, aynı anda en çok sekiz tane."),
            ("Tek derleme", "AVX ve F16C'si olan her x86-64 Linux makinesi için. Program açılırken işlemciyi, çekirdekleri ve belleği "
                            "tanır, uygun hesap rutinlerini seçer; AVX-512'ye kadar."),
        ],
        "res_h": "2013'ten kalma bir sunucuda ölçüldü",
        "res_intro": "inferasm, iki soketli bir Xeon sunucu için yazıldı. O sunucuda, 2026-12-07'de aynı model dosyasıyla art arda "
                     "yapılan ölçümde llama.cpp'den 1,4 ile 2 kat hızlı metin üretti; metnin kalitesi aynıydı. O günden beri daha da "
                     "hızlandı.",
        "key": ("llama.cpp sunucusu", "inferasm"), "chart_label": "Saniyede token olarak üretim hızı, llama.cpp ve inferasm",
        "auto": "<code>-s auto</code> ile: %s",
        "res_note1": "Saniyede token olarak üretim (son satır: istem işleme); HTTP uç noktası üzerinden, sıcaklık 0; 2 x Xeon "
                     "E5-2697 v2 (24 çekirdek, AVX var, AVX2 yok), 128 GB DDR3-1600 ve 24 iş parçacığı.",
        "res_note2": "İki program aynı gün ölçülmedi: llama.cpp, kendi spekülatif üretimiyle 2026-12-07'de; inferasm, sunucunun kendi "
                     "sayaçlarıyla 2026-12-14'te ve aşağıdaki hızlı başlangıçta olmayan üç seçenekle (<code>-M</code>, "
                     "<code>-F</code>, <code>-P</code>); bunlar olmadan taslaklar daha az tutar ve yeni metin diski bekleyebilir. "
                     "<code>-s auto</code>, taslak eşiklerinin metne göre değişmesini sağlar. 2026-12-07'de art arda ölçüldüğünde "
                     "inferasm ilk üç istekte saniyede 44,6, 26,3 ve 22,1 token üretti. "
                     "<a href=\"%sdocs/plan.md\">Ölçümlerin kaydı</a>." % BLOB,
        "q_h": "Aynı kalite",
        "q_p": "Çarpımlar, aynı nicemlenmiş ağırlıklar üzerinde llama.cpp ile aynı tamsayı aritmetiğini kullanır. 2.600 token'lık "
               "bir metinde perplexity, llama.cpp'nin iki ayrı yığın boyuyla verdiği kendi sonuçlarının aralığında ya da hemen "
               "yanındadır. inferasm en olası token konusunda llama.cpp ile, llama.cpp'nin kendisiyle anlaştığı kadar sık anlaşır "
               "(metnin iki parçasında %95,6 ve %96,9; llama.cpp'nin kendisiyle %95,5 ve %98,0).",
        "c_h": "Sınır bellek yolu",
        "c_p": "Modelin bir geçişi 2,9 GB ağırlık okur, bu sunucunun belleği ise 91,5 GB/s verir. Aritmetik bedava olsaydı bu, "
               "saniyede %s geçişe yeterdi; motor %s yapıyor." % (BOUND, MADE),
        "meter": "Belleğin izin verdiği saniyede %s geçişten motorun yaptığı: %s" % (BOUND, MADE),
        "c_p2": "Geçiş başına birden fazla olan her token, tutmuş bir taslaktır. <a href=\"%sdocs/performance.md\">Zamanın nereye "
                "gittiği, neyin hızlandırdığı, neyin hızlandırmadığı</a>." % BLOB,
        "start_h": "Hızlı başlangıç",
        "start_need": "Gerekenler: AVX ve F16C'si olan x86-64 Linux, GNU binutils (<code>as</code>, <code>ld</code>, "
                      "<code>size</code>), <code>make</code>, <code>awk</code> ve modelin <code>qwen4exp</code> mimarisindeki GGUF "
                      "dosyaları. Motor, <code>Qwen4-35B-A3B-Uncensored-Heretic-UD-Q4_K_XL</code> modelinin iki parçasıyla yazıldı "
                      "ve ölçüldü; ikisi birlikte 36 GB.",
        "steps": ["Derleyin.", "Makinenizde ne bulduğuna ve buna göre ne seçtiğine bakın.",
                  "Sunucuyu başlatın. Parçalı bir modelin bütün dosyaları sırayla verilir.", "Bir şey sorun."],
        "start_note": "Sunucu yalnız 127.0.0.1 adresini dinler. Seçenekler komuttan önce yazılır, örneğin "
                      "<code>./inferasm -s auto -P serve ...</code>; hepsi, bir ajan çerçevesi için gereken ayarla birlikte "
                      "<a href=\"%sdocs/usage.md\">docs/usage.md</a> sayfasındadır." % BLOB,
        "copy": "Kopyala", "copied": "Kopyalandı",
        "dec_h": "Kararlar",
        "dec_p": "Aynı sunucunun <code>POST /v1/systemone</code> yolu, bir metin hakkındaki soruları seçeneklerinin olasılıklarıyla "
                 "yanıtlar: evet ya da hayır, birkaç seçenekten biri ya da bir ölçekte bir yer. Olasılıklar modelin kendisinindir, "
                 "kalibre edilmemiştir.",
        "emb_h": "Embedding'ler",
        "emb_p": "Dil modelinin yerine embedding için eğitilmiş bir model verilirse aynı program onun sunucusu olur.",
        "how_h": "Nasıl çalışır",
        "works": [
            ("overview.svg", "Bir sohbet isteğinden iki işlemci soketine", "Soketten bellek yoluna kadar tek program",
             "<code>http.s</code> isteği okur, <code>json.s</code> ayrıştırır, <code>chat.s</code> sohbet şablonunu yazar, araçları ve "
             "örneklemeyi yürütür, <code>gen.s</code> spekülatif üretimi yönetir, <code>model.s</code> ileri geçiştir, "
             "<code>qdot.s</code> ve <code>blas.s</code> hesap rutinleridir, <code>thread.s</code> iş parçacığı havuzudur, "
             "<code>fiber.s</code> aynı anda iki isteği yürütür.", "docs/architecture.md", "Bir isteğin bütün yolu"),
            ("numa.svg", "Bir matrisin iki sokete yerleşimi ve okunuşu", "Tek bir işlemci için yazıldı",
             "Xeon E5-2697 v2'de AVX ve F16C var, AVX2 yok: ondalık sayılar 8'li, tamsayılar 16 baytlık işlenir; birleşik çarp-topla "
             "da dağınık okuma (gather) da yok. İki soketi var ve her birinin bellek kanalları ayrı; L2 önbelleği 512 kümeli; ön "
             "yükleyicilerinden biri her sayfa sonunda duruyor, öbürü önbellek satırlarını çift çift ele alıyor. Bu olguların her "
             "biri motorun bir parçasını biçimlendirdi.", "docs/hardware.md", "İşlemci, olgu olgu"),
            ("speculative.svg", "Spekülatif üretim", "Ağırlıkların bir okunuşunda birkaç token",
             "Sınır bellek yolu olduğuna göre saniyede daha çok token'ın yolu, geçiş başına daha çok token'dır. Her geçişten sonra "
             "taslak başlığı sıradaki token'ları önerir. Sonraki geçiş bunları gerçek token'la birlikte doğrular; tutan her taslak, "
             "kendine ait bir okuma gerektirmemiş bir token'dır. Her konumda son sözü modelin kendi seçimi söyler.",
             "docs/architecture.md#speculative-decoding", "Taslaklar nasıl üretilir ve sınanır"),
        ],
        "mach_h": "Tek derleme, kararı makine verir",
        "mach_p": "Tek dal ve tek derleme vardır. Ne yapacağını, programın açılırken buldukları belirler.",
        "env_cap": "Core Ultra 5 225H'li bir dizüstünde:",
        "find": ("Ne bulursa", "Ne seçer"),
        "finds": [("AVX", "Motorun ilk yazıldığı rutinler, ağırlıkların özel düzenleri üzerinde"),
                  ("AVX2 ya da AVX2 ile AVX-VNNI", "256 bitlik rutinler, ağırlıklar dosyadaki sırasıyla"),
                  ("VNNI'li AVX-512", "512 bitlik rutinler")],
        "bits": "Bu modelde hangi rutinler seçilirse seçilsin çarpımlar bit bit aynıdır (T-ISA testi; "
                "<a href=\"%sdocs/usage.md#the-machine\" hreflang=\"en\">modelin karşılaşmadığı istisnalar ve karşılaştırılmayanlar</a>)." % BLOB,
        "mach": ("Makine", "Durum"),
        "machs": [("HP ProLiant DL360p Gen8: 2 x Xeon E5-2697 v2, iki düğümde 128 GB", "docs/machines/dl360p.md",
                   "Motor burada yazıldı, ayarlandı ve ölçüldü; servis olarak çalışıyor"),
                  ("Paylaşılan bir sunucu: Ryzen 9 7950X, 64 GB", "docs/machines/ryzen7950x.md",
                   "AVX-512 rutinleri burada yazıldı: istemler AVX2'ye göre 1,4 ile 1,5 kat hızlı"),
                  ("Bir dizüstü: Core Ultra 5 225H, 32 GB", "docs/machines/laptop.md", "AVX-VNNI ile çalışıyor"),
                  ("MacBook Pro 13 inç 2019: Core i5-8279U, 8 GB", "docs/machines/mbp2019.md",
                   "Statik bir Mach-O programı Linux'ta derlenir. MacBook'ta henüz çalıştırılmadı")],
        "a64": "<code>make inferasm-a64</code>, motoru <code>a64/</code> altından nokta çarpımlı 64 bit ARM işlemciler için derler: "
               "Linux derlemesinin yaptığı her şeyi, x86 motoruyla aynı bitlerle yapar. İki Neoverse-N1 çekirdeğinde "
               "2 ve 9 milyar parametreli Qwen3.5 saniyede yaklaşık 10 ve 3 token yazar; diskten okunan Qwen4-35B-A3B en çok yarım token. "
               "<a href=\"%sdocs/arm64.md\" hreflang=\"en\">Planı ve kaydı</a>." % BLOB,
        "test_h": "Referanslarla sınandı",
        "test_p": "Her hesap rutini ve her katman, üzerine başka kod kurulmadan önce bağımsız bir referansla karşılaştırıldı: dosya "
                  "biçimi ve nicemleme çözücüler için gguf-py, çarpımlar ve fonksiyonlar için NumPy; tokenizer, 40 bloğun hepsinin "
                  "ara vektörleri ve logit'ler için llama.cpp.",
        "test_p2": "Bu komut model gerektirmeyen testleri koşar. <a href=\"%sdocs/testing.md\">Her test ve neyi kanıtladığı</a>." % BLOB,
        "lim_h": "Kullanmadan önce",
        "lims": ["Süreç başına bir model, aynı anda iki sohbet isteği; yalnız geri döngü (loopback) arayüzünde ve kendi kimlik doğrulaması olmadan.",
                 "Bağlam 262.144 token'da biter.",
                 "Olmayanlar: <code>n</code>, <code>logprobs</code>, görseller. Bir JSON şeması yanıtı JSON nesnesi yapar, ama şemaya "
                 "uyulması zorlanmaz.",
                 "Sunucu yalnız Qwen4-35B-A3B ile metin üretir."],
        "lim_more": "<a href=\"%sdocs/usage.md#limits\">Bütün sınırlar</a>." % BLOB,
        "docs_h": "Devamını okuyun", "docs_note": "Bağlantı verilen belgeler İngilizcedir.",
        "docs": [("docs/usage.md", "Kullanım", "Komutlar, seçenekler, yollar, sınırlar"),
                 ("docs/architecture.md", "Mimari", "Bir isteğin token'lara dönüşmesi"),
                 ("docs/model.md", "Model", "Ne hesapladığı, blok blok, sade sözlerle"),
                 ("docs/hardware.md", "Donanım", "Hedef işlemci ve onun için nelerin gözetildiği"),
                 ("docs/performance.md", "Performans", "Zamanın nereye gittiği, neyin hızlandırdığı, neyin hızlandırmadığı"),
                 ("docs/testing.md", "Testler", "Doğruluğun llama.cpp'ye karşı nasıl gösterildiği"),
                 ("docs/decisions.md", "Kararlar", "Her karar, gerekçesi ve ölçümüyle"),
                 ("SPEC.md", "Belirtim", "Kesin ileri geçiş, bölüm bölüm")],
        "foot1": "inferasm, 2026-12-07'den itibaren, yazarıyla birlikte çalışan <a href=\"https://claude.com/claude-code\">Claude "
                 "Code</a> ile yazıldı. <a href=\"https://github.com/ggml-org/llama.cpp\">llama.cpp</a> projesine teşekkürler: bu "
                 "motor onun koduna karşı sınandı ve onun GGUF biçimini okuyor.",
        "foot2": "<a href=\"%sLICENSE\">MIT lisansı</a>, telif hakkı 2026 Adil Hüsrev Tepe. Motorun okuduğu model dosyası deponun "
                 "parçası değildir ve kendi koşullarına tabidir. <a href=\"%s\">github.com/adilhtepe/inferasm</a>" % (BLOB, REPO),
    },
}


def size_of(figure):
    """The width and the height a figure of docs/img/ states."""
    return re.search(r'<svg[^>]* width="(\d+)" height="(\d+)"', read("docs/img/" + figure)).groups()


def code(t, text, shown=None):
    """A block of commands with a button that copies them; shown: what the commands print."""
    body = html.escape(text) + ("\n<span class=\"out\">%s</span>" % html.escape(shown) if shown else "")
    return ('<div class="code"><button class="copy" type="button" aria-label="%s" data-copy="%s" data-done="%s">%s</button>'
            '<pre tabindex="0"><code>%s</code></pre></div>'
            % (html.escape("%s: %s" % (t["copy"], text.split("\n")[0]), quote=True), html.escape(text, quote=True), t["copied"], t["copy"], body))


def bar(kind, who, cell):
    lo, hi = span(cell)
    style = "width:%.2f%%" % (hi / SCALE * 100) if lo == hi else "--from:%.2f%%;width:%.2f%%" % (lo / SCALE * 100, (hi - lo) / SCALE * 100)
    return ('<div class="bar %s%s"><i style="%s"></i><b><span class="vh">%s: </span>%s</b></div>'
            % (kind, "" if lo == hi else " range", style, who, html.escape(cell)))


def chart(t):
    out = ['<div class="chart" role="group" aria-label="%s">' % html.escape(t["chart_label"], quote=True)]
    for what, theirs, ours, auto in ROWS[t["lang"]]:
        bars = (bar("theirs", t["key"][0], theirs) if span(theirs) else "") + bar("ours", t["key"][1], ours)
        if span(auto):
            bars += '<div class="also">%s</div>' % (t["auto"] % html.escape(auto))
        out.append('<div class="row"><div class="what">%s</div><div class="bars">%s</div></div>' % (html.escape(what), bars))
    return "\n".join(out + ["</div>"])


def page(t):
    r, img = t["root"], t["img"]
    nav = "".join('<a href="#%s">%s</a>' % a for a in t["nav"])
    terms = "".join("<dt>%s</dt><dd>%s</dd>" % term for term in t["terms"])
    steps = "".join("<li><p>%s</p>%s</li>" % (text, block) for text, block in zip(
        t["steps"], (code(t, "make"), code(t, "./inferasm env"), code(t, SERVE), code(t, ASK))))
    en = "" if t["lang"] == "en" else ' hreflang="en"'       # the documents are in English
    works = "".join(
        '<div class="work"><div class="say"><h3>%s</h3><p>%s</p><p><a href="%s%s"%s>%s</a>.</p></div>'
        '<figure><a href="%s%s"><img src="%s%s" alt="%s" loading="lazy" width="%s" height="%s"></a></figure></div>'
        % ((head, text, BLOB, link, en, link_text, img, name, img, name, html.escape(alt, quote=True)) + size_of(name))
        for name, alt, head, text, link, link_text in t["works"])
    finds = "".join("<tr><td>%s</td><td>%s</td></tr>" % f for f in t["finds"])
    machs = "".join('<tr><td><a href="%s%s"%s>%s</a></td><td>%s</td></tr>' % (BLOB, link, en, name, state) for name, link, state in t["machs"])
    lims = "".join("<li>%s</li>" % x for x in t["lims"])
    docs = "".join('<li><a href="%s%s"%s>%s</a><span>%s</span></li>' % (BLOB, link, en, name, what) for link, name, what in t["docs"])
    meter = "".join('<i class="on"></i>' if i < int(MADE) else "<i></i>" for i in range(int(BOUND)))
    return f"""<!DOCTYPE html>
<html lang="{t['lang']}">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>{html.escape(t['title'])}</title>
<meta name="description" content="{html.escape(t['desc'], quote=True)}">
<link rel="canonical" href="{t['url']}">
<link rel="alternate" hreflang="en" href="{SITE}">
<link rel="alternate" hreflang="tr" href="{SITE}tr/">
<link rel="alternate" hreflang="x-default" href="{SITE}">
<meta property="og:type" content="website">
<meta property="og:title" content="{html.escape(t['title'], quote=True)}">
<meta property="og:description" content="{html.escape(t['desc'], quote=True)}">
<meta property="og:url" content="{t['url']}">
<meta property="og:image" content="{SITE}img/logo/social.png">
<meta name="twitter:card" content="summary_large_image">
<meta name="theme-color" content="#FFD60A">
<link rel="icon" type="image/svg+xml" href="{r}img/logo/mark.svg">
<link rel="preconnect" href="https://fonts.googleapis.com">
<link rel="preconnect" href="https://fonts.gstatic.com" crossorigin>
<link rel="stylesheet" href="{FONTS}">
<link rel="stylesheet" href="{r}site.css">
</head>
<body>
<a class="skip" href="#main">{t['skip']}</a>
<header class="band-yellow">
<div class="wrap top">
<a class="logo" href="{REPO}"><img src="{r}img/logo/logo-light.svg" alt="{t['logo_alt']}" width="133" height="40"></a>
<nav aria-label="{t['nav_label']}">{nav}</nav>
<a class="lang" href="{t['other']}" hreflang="{t['other_lang']}" lang="{t['other_lang']}">{t['other_name']}</a>
</div>
</header>
<main id="main">
<div class="band-yellow">
<div class="wrap hero">
<div>
<h1>{t['h1']}</h1>
<p class="lead">{t['lead']}</p>
<p class="fine">{t['fine']}</p>
<div class="actions"><a class="btn" href="{REPO}">{t['btn_code']}</a><a class="btn plain" href="#start">{t['btn_start']}</a></div>
</div>
<svg class="chip" viewBox="0 0 16 16" shape-rendering="crispEdges" aria-hidden="true" focusable="false">
<path fill="#0B0B0B" d="{MARK}"/>
<rect class="lid" x="4" y="6" width="2" height="2" fill="#0B0B0B"/><rect class="lid" x="10" y="6" width="2" height="2" fill="#0B0B0B"/>
</svg>
</div>
</div>
<div class="strip" aria-hidden="true"><div class="wrap">&gt; vpdpbusd zmm0, zmm1, [rsi]<span class="cursor"></span></div></div>
<section id="what">
<div class="wrap">
<h2>{t['what_h']}</h2>
<dl class="terms">{terms}</dl>
</div>
</section>
<section id="results">
<div class="wrap">
<h2>{t['res_h']}</h2>
<p class="intro">{t['res_intro']}</p>
{chart(t)}
<ul class="key"><li class="theirs"><i></i>{t['key'][0]}</li><li class="ours"><i></i>{t['key'][1]}</li></ul>
<p class="note">{t['res_note1']}</p>
<p class="note">{t['res_note2']}</p>
<div class="two">
<div><h3>{t['q_h']}</h3><p>{t['q_p']}</p></div>
<div><h3>{t['c_h']}</h3><p>{t['c_p']}</p>
<div class="meter" role="img" aria-label="{html.escape(t['meter'], quote=True)}">{meter}</div>
<p>{t['c_p2']}</p></div>
</div>
</div>
</section>
<section id="start" class="band-ink">
<div class="wrap">
<h2>{t['start_h']}</h2>
<p class="intro">{t['start_need']}</p>
<ol class="steps">{steps}</ol>
<p class="note" style="margin-top:1.5rem">{t['start_note']}</p>
<div class="more">
<div><h3>{t['dec_h']}</h3><p>{t['dec_p']}</p>{code(t, DECIDE)}</div>
<div><h3>{t['emb_h']}</h3><p>{t['emb_p']}</p>{code(t, EMBED[0])}{code(t, EMBED[1])}</div>
</div>
</div>
</section>
<section id="how">
<div class="wrap">
<h2>{t['how_h']}</h2>
<div class="works">{works}</div>
</div>
</section>
<section id="machines" class="on-white" style="padding-top:0">
<div class="wrap">
<h2>{t['mach_h']}</h2>
<p class="intro">{t['mach_p']}</p>
<div class="two" style="margin-top:1.5rem">
<div><p>{t['env_cap']}</p>{code(t, "./inferasm env", ENV)}</div>
<div><div class="scroll" tabindex="0"><table class="table"><thead><tr><th scope="col">{t['find'][0]}</th><th scope="col">{t['find'][1]}</th></tr></thead><tbody>{finds}</tbody></table></div>
<p>{t['bits']}</p></div>
</div>
<div class="scroll" tabindex="0"><table class="table"><thead><tr><th scope="col">{t['mach'][0]}</th><th scope="col">{t['mach'][1]}</th></tr></thead><tbody>{machs}</tbody></table></div>
<p>{t['a64']}</p>
</div>
</section>
<section id="tests" class="on-white" style="padding-top:0">
<div class="wrap two" style="margin-top:0">
<div><h2>{t['test_h']}</h2><p>{t['test_p']}</p>{code(t, "make check-nomodel")}<p>{t['test_p2']}</p></div>
<div><h2>{t['lim_h']}</h2><ul class="plain-list">{lims}</ul><p style="margin-top:1rem">{t['lim_more']}</p></div>
</div>
</section>
<section id="docs" class="band-yellow">
<div class="wrap">
<h2>{t['docs_h']}</h2>
{('<p>' + t['docs_note'] + '</p>') if t['docs_note'] else ''}
<ul class="docs">{docs}</ul>
</div>
</section>
</main>
<footer>
<div class="wrap">
<p>{t['foot1']}</p>
<p>{t['foot2']}</p>
<p><a href="{t['other']}" hreflang="{t['other_lang']}" lang="{t['other_lang']}">{t['other_name']}</a></p>
</div>
</footer>
<script src="{r}site.js" defer></script>
</body>
</html>
"""


if __name__ == "__main__":
    os.makedirs("docs/tr", exist_ok=True)
    for lang, path in (("en", "docs/index.html"), ("tr", "docs/tr/index.html")):
        with open(path, "w", encoding="utf-8") as f:
            f.write(page(T[lang]))
    print("wrote docs/index.html, docs/tr/index.html: a program of %s KB, %s lines, %d rows of speeds" % (SIZE, LINES["en"], len(ROWS["en"])))
