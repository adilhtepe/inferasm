#!/usr/bin/env python3
"""Writes the landing page of the project for GitHub Pages: docs/index.html in English and
docs/tr/index.html in Turkish (plain HTML; the script needs nothing but Python; docs/site.css
and docs/site.js are written by hand).  GitHub Pages serves the directory docs/ of the branch
main.  The page asks Google Fonts for its three typefaces.

Run from the repository root:  python3 tools/webpage.py

The page has no numbers of its own.  Read from README.md and README.tr.md, and compared
between the two: the size of the program, the number of its lines, the two tables of speeds,
the table of models and the passes a second of the engine and of the memory.  The other figures and dates of the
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



def cells(lang, head, columns):
    """The rows of the table of a README that begins with the line head."""
    if README[lang].count(head) != 1:
        stop("the README (%s) no longer has the table %r" % (lang, head))
    rows = []
    for line in README[lang][README[lang].index(head):].split("\n")[2:]:
        if not line.startswith("|"):
            break
        rows.append([c.strip() for c in line.strip().strip("|").split("|")])
    if not rows or any(len(r) != columns for r in rows):
        stop("the table %r of the README (%s) has no rows, or one that is not of %d cells" % (head, lang, columns))
    return rows


SMALL = {"en": cells("en", "| Tokens per second, prompt / answer | llama.cpp server | inferasm |", 3),
         "tr": cells("tr", "| Saniyede token, istem / yanıt | llama.cpp sunucusu | inferasm |", 3)}
if [[c.replace(",", ".") for c in r] for r in SMALL["tr"]] != [[c.replace(",", ".") for c in r] for r in SMALL["en"]]:
    stop("the two READMEs give other speeds of the small models")
MODELS = {"en": cells("en", "| Models | Architecture | Compared with llama.cpp |", 3),
          "tr": cells("tr", "| Modeller | Mimari | llama.cpp ile karşılaştırılan |", 3)}
if [r[1] for r in MODELS["en"]] != [r[1] for r in MODELS["tr"]]:
    stop("the two READMEs give other architectures in the table of models")
ARCHS = len({a for r in MODELS["en"] for a in re.findall(r"`(\w+)`", r[1])})
if ARCHS != 11:
    stop("the table of models names %d architectures; the READMEs and the page say eleven" % ARCHS)

SIZE = found("en", r"one\s+static binary of (\d+) KB")
if SIZE != found("tr", r"(\d+) KB'lık tek bir statik program"):
    stop("the two READMEs give other sizes of the program")
LINES = {"en": found("en", r"It is ([\d,]+) lines of GNU assembler"), "tr": found("tr", r"([\d.]+) satır GNU assembler")}
if LINES["en"].replace(",", "") != LINES["tr"].replace(".", ""):
    stop("the two READMEs give other numbers of lines")
BOUND, MADE = found("en", r"That allows (\d+)\s+passes a second"), found("en", r"the engine\s+makes (\d+)\.")
if (BOUND, MADE) != (found("tr", r"saniyede (\d+) geçişe yeterdi"), found("tr", r"motor (\d+) yapıyor")):
    stop("the two READMEs give other numbers of passes a second")

# How many checks need no model: what `check-nomodel` of the Makefile names.
CHECKS = str(len(re.search(r"^check-nomodel:(.*)$", read("Makefile"), re.M).group(1).split()))
if (CHECKS, CHECKS) != (found("en", r"runs the (\d+) checks that need no model"), found("tr", r"model gerektirmeyen (\d+) testi koşar")):
    stop("the Makefile has %s checks that need no model, and a README gives another number" % CHECKS)

# The other figures and dates of the page, each with the words of its README around it (line
# breaks of the README count as blanks).
NEED = {
    "en": ["two-socket Xeon server from 2013", "1.4 to 2 times as fast as llama.cpp with the same model file, measured back to back on 2026-12-07",
           "eleven architectures", "above 9 billion parameters only Qwen4-35B-A3B has been run", "667 published chat templates", "**Tools** work with 255 of the known templates", "Where the model's template has it",
           "MiniCPM5", "made fourteen Turkish requests 9% faster, with the same text", "That of the file, at most 32,768 tokens", "Four at a time, more in a queue",
           "a prompt of 983 or 987 tokens and an answer of 96, the median of three requests (2026-12-28",
           "ran on 2026-12-07; the inferasm columns are the server's own timers of 2026-12-14",
           "Back to back on 2026-12-07 inferasm made 44.6, 26.3 and 22.1 tokens per second",
           "(`-M`)", "(`-F`)", "(`-P`)", "Without them the drafts are right less often, and new text can wait for the disk",
           "`-s auto`** lets the drafting thresholds follow the text",
           "2 x Xeon E5-2697 v2 (24 cores, AVX without AVX2) with 128 GB of DDR3-1600", "24 threads, temperature 0",
           "reads 2.9 GB of weights, and the memory of this server delivers 91.5 GB/s",
           "On a text of 2,600 tokens", "(95.6% and 96.9% against 95.5% and 98.0%, in two parts of the text)",
           "a context of 262,144 tokens", "The context ends at 262,144 tokens with Qwen4-35B-A3B and at 32,768 at most with the others", "four requests at a time", "up to eight at once",
           "Qwen3-Embedding-0.6B", "35 billion parameters", "`Qwen4-35B-A3B-Uncensored-Heretic-UD-Q4_K_XL`, 36 GB together",
           "floats are 8 wide, integers 16 bytes wide", "an L2 cache of 512 sets", "Kernels of 256 bits", "Kernels of 512 bits",
           "With `-e 6 -E 8` it computes the six heaviest of them, and the Ryzen 9 7950X wrote 12% more tokens a second; with `-e 4 -E 8` it was 17%",
           "Of 210 questions no fewer were answered right than with all eight, which does not rule out a loss of two or three points",
           "Of 42 short commands two went wrong that all eight experts follow",
           "Up to four requests share the passes, and each gets the text it gets alone",
           "eight answers of 200 tokens came at 35 tokens a second one after the other, at 46 with two at a time and at 57 with four; each of the four then has half the speed it has alone",
           "the arguments to the JSON schema of the tool", "`logprobs`",
           "the intermediate vectors of all 40 blocks", "2 x Xeon E5-2697 v2, 128 GB on two nodes", "Ryzen 9 7950X, 64 GB",
           "prompts 1.4 to 1.5 times as fast as with AVX2", "Core Ultra 5 225H, 32 GB", "Core i5-8279U, 8 GB",
           "10.9 seconds in place of 35.9 beside a program bound to the cpu of one thread, and 66.5 in place of 126.5 beside 32 busy loops",
           "With the time of four cpus (`docker run --cpus=4`) it starts four threads", "1.1 to 3.7 times as fast as a thread for every core",
           "most of them stay in the file", "not with Docker itself",
           "for a machine whose memory holds its processor back: on the Ryzen 9 7950X prompts of Qwen4-35B-A3B were read 12% faster",
           "with the bits of the x86 engine", "read from the disk at up to half a token a second", "from 2026-12-07 on", "copyright 2026 Adil Hüsrev Tepe"],
    "tr": ["2013'ten kalma iki soketli bir Xeon sunucu", "2026-12-07'de aynı model dosyasıyla art arda yapılan ölçümde llama.cpp'den 1,4 ile 2 kat hızlı",
           "On bir mimariyi", "9 milyar parametrenin üstünde yalnız Qwen4-35B-A3B çalıştırıldı", "yayımlanmış 667 sohbet şablonunu", "Araçlar tanınan şablonların 255'inde çalışır", "Modelin şablonunda varsa",
           "MiniCPM5", "on dört Türkçe isteği, metin aynı kalarak %9 hızlandırdı", "Dosyanınki, en çok 32.768 token", "Aynı anda dört, fazlası kuyrukta",
           "983 ya da 987 token'lık bir istem ve 96 token'lık bir yanıt, üç isteğin ortancası (2026-12-28",
           "2026-12-07'de koştu; inferasm sütunları sunucunun kendi sayaçlarından, 2026-12-14 tarihlidir",
           "2026-12-07'de art arda ölçüldüğünde inferasm ilk üç istekte saniyede 44,6, 26,3 ve 22,1 token üretti",
           "(`-M`)", "(`-F`)", "(`-P`)", "Bunlar olmadan taslaklar daha az tutar ve yeni metin diski bekleyebilir",
           "`-s auto`**, taslak eşiklerinin metne göre değişmesini sağlar",
           "2 x Xeon E5-2697 v2 (24 çekirdek, AVX var, AVX2 yok), 128 GB DDR3-1600", "24 iş parçacığı, sıcaklık 0",
           "2,9 GB ağırlık okur, bu sunucunun belleği ise 91,5 GB/s verir",
           "2.600 token'lık bir metinde", "(metnin iki parçasında %95,6 ve %96,9; llama.cpp'nin kendisiyle %95,5 ve %98,0)",
           "262.144 token'lık bağlam", "Bağlam Qwen4-35B-A3B ile 262.144 token'da, ötekilerle en çok 32.768'de biter", "aynı anda dört istek", "aynı anda en çok sekiz tane",
           "Qwen3-Embedding-0.6B", "35 milyar parametreli", "ikisi birlikte 36 GB",
           "ondalık sayılar 8'li, tamsayılar 16 baytlık işlenir", "L2 önbelleği 512 kümeli", "256 bitlik rutinler", "512 bitlik rutinler",
           "`-e 6 -E 8` ile bunların yalnız en ağır altısı hesaplanır; Ryzen 9 7950X böyle saniyede %12 daha çok token yazdı, `-e 4 -E 8` ile %17",
           "210 soruda doğru yanıtlar sekiz uzmanla olduğundan az değildi, ama bu iki üç puanlık bir kaybı dışlamaz",
           "42 kısa komuttan sekiz uzmanın yerine getirdiği ikisi yanlış oldu",
           "En çok dört istek aynı geçişleri paylaşır ve her biri tek başına alacağı metni alır",
           "200 token'lık sekiz yanıt art arda saniyede 35, ikişer ikişer 46, dörder dörder 57 token hızla geldi; dörtlüde her isteğin hızı tek başınayken olanın yarısıdır",
           "argümanları da aracın JSON şemasına bağlar", "`logprobs`",
           "40 bloğun hepsinin ara vektörleri", "2 x Xeon E5-2697 v2, iki düğümde 128 GB", "Ryzen 9 7950X, 64 GB",
           "istemler AVX2'ye göre 1,4 ile 1,5 kat hızlı", "Core Ultra 5 225H, 32 GB", "Core i5-8279U, 8 GB",
           "bağlı bir programın yanında 35,9 yerine 10,9 saniye, 32 meşgul döngünün yanında 126,5 yerine 66,5 saniye sürdü",
           "Dört işlemcilik süre verilmişse (`docker run --cpus=4`) dört iş parçacığı açar", "her çekirdeğe bir iş parçacığı açmaktan 1,1 ile 3,7 kat hızlıydı",
           "ağırlıkların çoğu dosyada kalır", "Docker'ın kendisiyle değil",
           "belleği işlemcisine yetişemeyen makineler içindir: Ryzen 9 7950X, Qwen4-35B-A3B'nin istemlerini böyle %12 daha hızlı okudu",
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
SERVE = "./inferasm serve 8189 /path/to/Qwen3-0.6B-Q8_0.gguf"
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
        "desc": "A server for open language models, written entirely in x86-64 assembly: no libraries, no libc, one static binary. "
                "It runs Llama, Qwen, Mistral, Granite and more from GGUF files on the processor alone, behind an OpenAI-compatible API.",
        "skip": "Skip to the content", "nav_label": "On this page",
        "nav": [("models", "Models"), ("results", "Results"), ("start", "Quick start"), ("how", "How it works"), ("machines", "Machines"), ("docs", "Documents")],
        "logo_alt": "inferasm",
        "h1": "A language model server written entirely in x86-64 assembly",
        "lead": "No libraries, no libc, one static binary of %s KB. inferasm runs open language, decision and embedding models from "
                "GGUF files on the processor alone, and serves them through an OpenAI-compatible API." % SIZE,
        "fine": "%s lines of GNU assembler that talk to Linux through system calls only." % LINES["en"],
        "btn_code": "Read the code on GitHub", "btn_start": "Quick start",
        "what_h": "What it serves",
        "terms": [
            ("Many models", "Eleven architectures: Llama, Qwen, Mistral, SmolLM3, Granite and the distillations of DeepSeek-R1, with experts "
                            "and without, up to Qwen4-35B-A3B with 35 billion parameters."),
            ("Chat", "<code>/v1/chat/completions</code> with streaming, tool calls and JSON answers that are held to their schema, "
                     "reasoning on request, <code>logprobs</code> and the usual sampling parameters. The server knows 667 published chat templates and runs any other."),
            ("Decisions", "A text, a question and its options in; a probability for every option out, from one reading of the prompt "
                          "and without generating text."),
            ("Embeddings", "With a model trained for them, Qwen3-Embedding-0.6B: whole or shortened vectors, of texts or token ids."),
            ("Kept conversations", "A request that continues an earlier conversation pays only for its new tokens."),
            ("One build", "For every x86-64 Linux machine with AVX and F16C. The program finds the processor, the cores and the memory "
                          "when it starts, and takes the kernels that fit, up to AVX-512. A port runs on 64-bit ARM."),
        ],
        "mod_h": "Which models it runs",
        "mod_p": "What decides is the architecture a GGUF file names. The last column names the files that were compared with llama.cpp.",
        "mod": ("Models", "Architecture", "Compared with llama.cpp"),
        "mod_note": "Where no file is named, the pass was checked on small models with random weights, and the tokenizer and the chat "
                    "template on those of published files. <a href=\"%sdocs/usage.md#with-another-model\">Every form, the tokenizers and the "
                    "limits</a>." % BLOB,
        "two_h": "Two forward passes",
        "two_p": "Qwen4-35B-A3B has a pass written for it alone. Every other model runs in a second one that reads its sizes from the "
                 "file, so the two do not offer the same.",
        "two": ("", "<span class=\"name\">Qwen4-35B-A3B</span>", "Every other model"),
        "twos": [("Context", "262,144 tokens", "That of the file, at most 32,768 tokens"),
                 ("Chat requests", "Four at a time, more in a queue", "One at a time, more in a queue"),
                 ("Speculative decoding, LoRA adapters", "Yes", "No"),
                 ("Kept conversations", "In memory, and with <code>-k</code> in a file", "In memory"),
                 ("Tools", "Yes", "With 255 of the 667 chat templates the server knows, and with others whose calls have the same form"),
                 ("Reasoning on request", "Yes", "Where the model's template has it"),
                 ("Decisions", "Yes", "Yes"),
                 ("Embeddings", "No", "With a model trained for them")],
        "res_h": "Measured beside llama.cpp",
        "res_intro": "Speed depends on the model and the machine. These comparisons are from the first server, two Xeon processors from "
                     "2013 with AVX and without AVX2.",
        "small_h": "Small models",
        "small": ("Tokens per second, prompt / answer", "llama.cpp server", "inferasm"),
        "small_note": "Both servers with the same file, 24 threads, one slot and temperature 0, a prompt of 983 or 987 tokens and an answer "
                      "of 96, the median of three requests, 2026-12-28. <a href=\"%sdocs/performance.md#other-models\">More of them</a>." % BLOB,
        "big_h": "<span class=\"name\">Qwen4-35B-A3B</span>",
        "big_p": "The engine generated text 1.4 to 2 times as fast as llama.cpp with the same model file, measured back to back on "
                 "2026-12-07, with the same quality of text, and it has become faster since.",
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
        "c_p": "One pass of Qwen4-35B-A3B reads 2.9 GB of weights, and the memory of this server delivers 91.5 GB/s. That allows %s "
               "passes a second if the arithmetic cost nothing; the engine makes %s." % (BOUND, MADE),
        "meter": "%s of the %s passes a second that the memory allows" % (MADE, BOUND),
        "c_p2": "Every token beyond one a pass is a draft that was right. <a href=\"%sdocs/performance.md\">Where the time goes, "
                "what made it faster and what did not</a>." % BLOB,
        "r_h": "Several requests at a time",
        "c_p4": "Up to four requests share the passes, and each gets the text it gets alone. On the Ryzen 9 7950X eight answers of 200 "
                "tokens came at 35 tokens a second one after the other, at 46 with two at a time and at 57 with four; each of the four "
                "then has half the speed it has alone. <a href=\"%sdocs/decisions.md#d165\">How they share a pass</a>." % BLOB,
        "c_p3": "Two options read less for a token: with <code>-e 6 -E 8</code> it computes six of its eight experts in each block, and the "
                "Ryzen 9 7950X wrote 12%% more tokens a second; with <code>-e 4 -E 8</code> it was 17%%. They change the text and are off "
                "unless asked for. Of 210 questions no fewer were answered right than with all eight, which does not rule out a loss of two "
                "or three points. Of 42 short commands two went wrong that all eight experts follow. <a href=\"%sdocs/decisions.md#d158\">The measurement</a>." % BLOB,
        "start_h": "Quick start",
        "start_need": "You need Linux on x86-64 with AVX and F16C, GNU binutils (<code>as</code>, <code>ld</code>, <code>size</code>), "
                      "<code>make</code> and <code>awk</code>, and a model as a GGUF file of one of the <a href=\"#models\">architectures "
                      "above</a>. A small one, such as Qwen3 0.6B, is enough to try it.",
        "steps": ["Build it.", "See what it finds on your machine, and what it takes from that.",
                  "Start the server with a model. A split one is given as all of its files, in order.", "Ask it something."],
        "start_note": "The server listens on 127.0.0.1 only. Options stand before the command, as in "
                      "<code>./inferasm -t 8 serve ...</code>; <a href=\"%sdocs/usage.md\">docs/usage.md</a> has all of them, "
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
             "handles tools and sampling, <code>zzdense.s</code> or, for Qwen4-35B-A3B, <code>model.s</code> is the forward pass, "
             "<code>qdot.s</code> and <code>blas.s</code> are the kernels, and <code>thread.s</code> is the thread pool. The figure shows "
             "a request to Qwen4-35B-A3B on the first server.", "docs/architecture.md", "The whole way of a request"),
            ("numa.svg", "How a matrix is placed and read on the two sockets", "Fitted to the processor",
             "The first one, the Xeon E5-2697 v2, has AVX and F16C but no AVX2: floats are 8 wide, integers 16 bytes wide, there is no fused "
             "multiply-add and no gather. It has two sockets with their own memory channels, an L2 cache of 512 sets, a prefetcher "
             "that stops at every page and another that couples cache lines in pairs. Each of these facts shaped a part of the engine. "
             "Newer processors get wider kernels.",
             "docs/hardware.md", "The processor, fact by fact"),
            ("speculative.svg", "Speculative decoding", "Several tokens for one read of the weights",
             "Since the memory bus is the limit, the way to more tokens per second is more tokens per pass. With Qwen4-35B-A3B the "
             "draft head proposes the next tokens after every pass. The following pass verifies them together with the real token, and every correct "
             "draft is a token that cost no read of its own. The model's own choice decides at every position.",
             "docs/architecture.md#speculative-decoding", "How drafts are made and checked"),
        ],
        "mach_h": "One build, and the machine decides",
        "mach_p": "There is one branch. What the program finds when it starts decides what it does. Only the size of a prompt's batches is "
                  "chosen when it is built: <code>make BATCH=256</code>, for a machine whose memory holds its processor back.",
        "env_cap": "On a laptop with a Core Ultra 5 225H:",
        "find": ("What it finds", "What it takes"),
        "finds": [("AVX", "The kernels the engine was written with, on private forms of the weights"),
                  ("AVX2, or AVX2 with AVX-VNNI", "Kernels of 256 bits on the weights in the order of the file"),
                  ("AVX-512 with VNNI", "Kernels of 512 bits")],
        "bits": "With Qwen4-35B-A3B every choice of kernels computes the same products, bit for bit (test T-ISA; "
                "<a href=\"%sdocs/usage.md#the-machine\">the exceptions, which that model does not meet, and what was not compared</a>)." % BLOB,
        "mach": ("Machine", "State"),
        "machs": [("HP ProLiant DL360p Gen8: 2 x Xeon E5-2697 v2, 128 GB on two nodes", "docs/machines/dl360p.md",
                   "The engine was begun, tuned and measured here, and runs as a service"),
                  ("A shared server: Ryzen 9 7950X, 64 GB", "docs/machines/ryzen7950x.md",
                   "The AVX-512 kernels were written here: prompts 1.4 to 1.5 times as fast as with AVX2, and those of Qwen4-35B-A3B 12% faster again in batches of 256. Runs as a service; a draft block "
                   "trained for Turkish and code made fourteen Turkish requests 9% faster"),
                  ("A laptop: Core Ultra 5 225H, 32 GB", "docs/machines/laptop.md", "Runs with AVX-VNNI"),
                  ("MacBook Pro 13-inch 2019: Core i5-8279U, 8 GB", "docs/machines/mbp2019.md",
                   "A static Mach-O program is built on Linux. It has not run on the MacBook yet")],
        "busy": "On a machine shared with other programs the threads leave the cpus that those crowd. On the Ryzen the same requests to "
                "Qwen4-35B-A3B then took 10.9 seconds in place of 35.9 beside a program bound to the cpu of one thread, and as long as before "
                "with nothing beside it. With one memory node this has to be asked for: <code>INFERASM_CPUS=follow</code>. "
                "<a href=\"%sdocs/machines/ryzen7950x.md#threads-that-leave-their-cpus-2027-01-01\">The measurement</a>." % BLOB,
        "cont": "In a container, or a service with limits, the program goes by what it may have and not by what the machine has. "
                "With the time of four cpus (<code>docker run --cpus=4</code>) it starts four threads; with a small model on the first "
                "server that was 1.1 to 3.7 times as fast as a thread for every core. With too little memory for a copy of all weights, most of "
                "them stay in the file. Tried with the limits of Linux, not with Docker itself. <a href=\"%sdocs/usage.md#the-machine\">How it finds them</a>." % BLOB,
        "a64": "<code>make inferasm-a64</code> builds the engine for 64-bit ARM processors with the dot product, from "
               "<code>a64/</code>: everything the Linux build does, with the bits of the x86 engine. On two Neoverse-N1 cores "
               "Qwen3.5 with 2 and 9 billion weights writes about 10 and 3 tokens a second; Qwen4-35B-A3B, read from the disk, writes at most half a token. "
               "<a href=\"%sdocs/arm64.md\">Plan and record</a>." % BLOB,
        "test_h": "Checked against references",
        "test_p": "Every kernel and every layer was compared with an independent reference before other code was built on it: "
                  "gguf-py for the file format and the dequantizers, NumPy for the products and functions, llama.cpp for the "
                  "tokenizer, for the intermediate vectors of all 40 blocks of Qwen4-35B-A3B and for the logits.",
        "test_p2": "This runs the %s checks that need no model. <a href=\"%sdocs/testing.md\">Every test with what it proves</a>." % (CHECKS, BLOB),
        "lim_h": "Before you use it",
        "lims": ["One model a process, on the loopback interface, without authentication of its own.",
                 "A file with an architecture the program does not know, or a chat template it cannot read, is refused when it starts.",
                 "Not implemented: <code>n</code>, images. Answers and tool calls are held to their JSON schema, but not to "
                 "<code>pattern</code>, <code>format</code> and a few other words of one.",
                 "Above 9 billion parameters only Qwen4-35B-A3B has been run."],
        "lim_more": "<a href=\"%sdocs/usage.md#limits\">All limits</a>." % BLOB,
        "docs_h": "Read further", "docs_note": "",
        "docs": [("docs/usage.md", "Using it", "Commands, options, routes, limits"),
                 ("docs/architecture.md", "Architecture", "How a request becomes tokens"),
                 ("docs/model.md", "The large model", "What Qwen4-35B-A3B computes, block by block"),
                 ("docs/hardware.md", "The hardware", "The first processor, and what the program chooses on another"),
                 ("docs/performance.md", "Performance", "Where the time goes, what made it faster, what did not"),
                 ("docs/testing.md", "Testing", "How correctness is established against llama.cpp"),
                 ("docs/decisions.md", "Decisions", "Every decision with its reason and its measurement"),
                 ("SPEC.md", "The specification", "The exact forward pass of Qwen4-35B-A3B")],
        "foot1": "inferasm was written with <a href=\"https://claude.com/claude-code\">Claude Code</a>, working with its author, from "
                 "2026-12-07 on. Thanks to the <a href=\"https://github.com/ggml-org/llama.cpp\">llama.cpp</a> project, whose code "
                 "is the reference this engine was checked against, and whose GGUF format it reads.",
        "foot2": "<a href=\"%sLICENSE\">MIT license</a>, copyright 2026 Adil Hüsrev Tepe. The model files the engine reads are not part "
                 "of the repository and have their own terms. <a href=\"%s\">github.com/adilhtepe/inferasm</a>" % (BLOB, REPO),
    },
    "tr": {
        "lang": "tr", "root": "../", "img": "../img/tr/", "other": "../", "other_name": "English", "other_lang": "en", "url": SITE + "tr/",
        "title": "inferasm: x86-64 assembly ile yazılmış bir dil modeli sunucusu",
        "desc": "Açık dil modelleri için, baştan sona x86-64 assembly ile yazılmış bir sunucu: kütüphane yok, libc yok, tek bir statik program. "
                "Llama, Qwen, Mistral, Granite ve başkalarını GGUF dosyalarından yalnız işlemcide çalıştırır, OpenAI uyumlu bir API ile sunar.",
        "skip": "İçeriğe geç", "nav_label": "Bu sayfada",
        "nav": [("models", "Modeller"), ("results", "Sonuçlar"), ("start", "Hızlı başlangıç"), ("how", "Nasıl çalışır"), ("machines", "Makineler"), ("docs", "Belgeler")],
        "logo_alt": "inferasm",
        "h1": "Baştan sona x86-64 assembly ile yazılmış bir dil modeli sunucusu",
        "lead": "Kütüphane yok, libc yok, %s KB'lık tek bir statik program. inferasm; açık dil, karar ve embedding modellerini GGUF "
                "dosyalarından okur, yalnız işlemcide çalıştırır ve OpenAI uyumlu bir API ile sunar." % SIZE,
        "fine": "Linux ile yalnız sistem çağrılarıyla konuşan %s satır GNU assembler kodu." % LINES["tr"],
        "btn_code": "Kodu GitHub'da okuyun", "btn_start": "Hızlı başlangıç",
        "what_h": "Neler sunar",
        "terms": [
            ("Birçok model", "On bir mimari: Llama, Qwen, Mistral, SmolLM3, Granite ve DeepSeek-R1 damıtmaları; uzmanlı ya da uzmansız, 35 "
                             "milyar parametreli Qwen4-35B-A3B'ye kadar."),
            ("Sohbet", "<code>/v1/chat/completions</code>: akışlı yanıt, şemasına bağlı tutulan araç çağrıları ve JSON yanıtlar, "
                       "istenirse akıl yürütme, <code>logprobs</code> ve bilinen örnekleme ayarları. Sunucu yayımlanmış 667 sohbet şablonunu tanır, ötekileri çalıştırır."),
            ("Kararlar", "Bir metin, bir soru ve seçenekleri girer; istem bir kez okunur, metin üretilmeden her seçenek için bir "
                         "olasılık çıkar."),
            ("Embedding'ler", "Bunun için eğitilmiş bir modelle: Qwen3-Embedding-0.6B. Tam ya da kısaltılmış vektörler, metinden ya da "
                              "token numaralarından."),
            ("Saklanan konuşmalar", "Önceki bir konuşmayı sürdüren istek yalnız yeni token'larının bedelini öder."),
            ("Tek derleme", "AVX ve F16C'si olan her x86-64 Linux makinesi için. Program açılırken işlemciyi, çekirdekleri ve belleği "
                            "tanır, uygun hesap rutinlerini seçer; AVX-512'ye kadar. 64 bit ARM için bir taşıması vardır."),
        ],
        "mod_h": "Hangi modelleri çalıştırır",
        "mod_p": "Belirleyici olan, GGUF dosyasının adını verdiği mimaridir. Son sütun, llama.cpp ile karşılaştırılan dosyaları verir.",
        "mod": ("Modeller", "Mimari", "llama.cpp ile karşılaştırılan"),
        "mod_note": "Dosya adı verilmeyen satırlarda ileri geçiş rastgele ağırlıklı küçük modellerle, tokenizer ve sohbet şablonu ise "
                    "yayımlanmış dosyalarınkiyle sınandı. <a href=\"%sdocs/usage.md#with-another-model\" hreflang=\"en\">Bütün biçimler, "
                    "tokenizer'lar ve sınırlar</a>." % BLOB,
        "two_h": "İki ileri geçiş",
        "two_p": "Qwen4-35B-A3B'nin yalnız onun için yazılmış bir geçişi vardır. Öteki bütün modeller, boyutlarını dosyadan okuyan "
                 "ikinci bir geçişte çalışır; bu yüzden ikisi aynı şeyleri sunmaz.",
        "two": ("", "<span class=\"name\">Qwen4-35B-A3B</span>", "Öteki bütün modeller"),
        "twos": [("Bağlam", "262.144 token", "Dosyanınki, en çok 32.768 token"),
                 ("Sohbet istekleri", "Aynı anda dört, fazlası kuyrukta", "Aynı anda bir, fazlası kuyrukta"),
                 ("Spekülatif üretim, LoRA uyarlayıcıları", "Var", "Yok"),
                 ("Saklanan konuşmalar", "Bellekte, <code>-k</code> ile dosyada da", "Bellekte"),
                 ("Araçlar", "Var", "Sunucunun tanıdığı 667 sohbet şablonunun 255'iyle, bir de çağrıları aynı biçimde olan başkalarıyla"),
                 ("İstenirse akıl yürütme", "Var", "Modelin şablonunda varsa"),
                 ("Kararlar", "Var", "Var"),
                 ("Embedding'ler", "Yok", "Bunun için eğitilmiş bir modelle")],
        "res_h": "llama.cpp ile yan yana ölçüldü",
        "res_intro": "Hız, modele ve makineye bağlıdır. Bu karşılaştırmalar ilk sunucudandır: 2013'ten kalma, AVX'i olan ama AVX2'si "
                     "olmayan iki Xeon işlemci.",
        "small_h": "Küçük modeller",
        "small": ("Saniyede token, istem / yanıt", "llama.cpp sunucusu", "inferasm"),
        "small_note": "İki sunucu da aynı dosyayla, 24 iş parçacığı, tek yuva ve sıcaklık 0 ile; 983 ya da 987 token'lık bir istem ve 96 "
                      "token'lık bir yanıt, üç isteğin ortancası, 2026-12-28. "
                      "<a href=\"%sdocs/performance.md#other-models\" hreflang=\"en\">Daha fazlası</a>." % BLOB,
        "big_h": "<span class=\"name\">Qwen4-35B-A3B</span>",
        "big_p": "Motor, 2026-12-07'de aynı model dosyasıyla art arda yapılan ölçümde llama.cpp'den 1,4 ile 2 kat hızlı metin üretti; "
                 "metnin kalitesi aynıydı. O günden beri daha da hızlandı.",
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
        "c_p": "Qwen4-35B-A3B'nin bir geçişi 2,9 GB ağırlık okur, bu sunucunun belleği ise 91,5 GB/s verir. Aritmetik bedava olsaydı bu, "
               "saniyede %s geçişe yeterdi; motor %s yapıyor." % (BOUND, MADE),
        "meter": "Belleğin izin verdiği saniyede %s geçişten motorun yaptığı: %s" % (BOUND, MADE),
        "c_p2": "Geçiş başına birden fazla olan her token, tutmuş bir taslaktır. <a href=\"%sdocs/performance.md\">Zamanın nereye "
                "gittiği, neyin hızlandırdığı, neyin hızlandırmadığı</a>." % BLOB,
        "r_h": "Aynı anda birkaç istek",
        "c_p4": "En çok dört istek aynı geçişleri paylaşır ve her biri tek başına alacağı metni alır. Ryzen 9 7950X'te 200 token'lık "
                "sekiz yanıt art arda saniyede 35, ikişer ikişer 46, dörder dörder 57 token hızla geldi; dörtlüde her isteğin hızı tek "
                "başınayken olanın yarısıdır. <a href=\"%sdocs/decisions.md#d165\" hreflang=\"en\">Bir geçişi nasıl paylaşırlar</a>." % BLOB,
        "c_p3": "İki seçenek, token başına daha az okur: <code>-e 6 -E 8</code> ile her blokta sekiz uzmandan altısı hesaplanır; Ryzen 9 "
                "7950X böyle saniyede %%12 daha çok token yazdı, <code>-e 4 -E 8</code> ile %%17. Bunlar metni değiştirir ve istenmedikçe "
                "kapalıdır. 210 soruda doğru yanıtlar sekiz uzmanla olduğundan az değildi, ama bu iki üç puanlık bir kaybı dışlamaz. "
                "42 kısa komuttan sekiz uzmanın yerine getirdiği ikisi yanlış oldu. "
                "<a href=\"%sdocs/decisions.md#d158\" hreflang=\"en\">Ölçümü</a>." % BLOB,
        "start_h": "Hızlı başlangıç",
        "start_need": "Gerekenler: AVX ve F16C'si olan x86-64 Linux, GNU binutils (<code>as</code>, <code>ld</code>, "
                      "<code>size</code>), <code>make</code>, <code>awk</code> ve <a href=\"#models\">yukarıdaki mimarilerden</a> birinde bir GGUF "
                      "dosyası. Denemek için Qwen3 0.6B gibi küçük bir model yeter.",
        "steps": ["Derleyin.", "Makinenizde ne bulduğuna ve buna göre ne seçtiğine bakın.",
                  "Sunucuyu bir modelle başlatın. Parçalı bir modelin bütün dosyaları sırayla verilir.", "Bir şey sorun."],
        "start_note": "Sunucu yalnız 127.0.0.1 adresini dinler. Seçenekler komuttan önce yazılır, örneğin "
                      "<code>./inferasm -t 8 serve ...</code>; hepsi, bir ajan çerçevesi için gereken ayarla birlikte "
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
             "örneklemeyi yürütür, <code>zzdense.s</code> ya da Qwen4-35B-A3B için <code>model.s</code> ileri geçiştir, "
             "<code>qdot.s</code> ve <code>blas.s</code> hesap rutinleridir, <code>thread.s</code> iş parçacığı havuzudur. Şekil, ilk "
             "sunucuda Qwen4-35B-A3B'ye gelen bir isteği gösterir.", "docs/architecture.md", "Bir isteğin bütün yolu"),
            ("numa.svg", "Bir matrisin iki sokete yerleşimi ve okunuşu", "İşlemciye uydurulmuş",
             "İlk işlemci olan Xeon E5-2697 v2'de AVX ve F16C var, AVX2 yok: ondalık sayılar 8'li, tamsayılar 16 baytlık işlenir; birleşik çarp-topla "
             "da dağınık okuma (gather) da yok. İki soketi var ve her birinin bellek kanalları ayrı; L2 önbelleği 512 kümeli; ön "
             "yükleyicilerinden biri her sayfa sonunda duruyor, öbürü önbellek satırlarını çift çift ele alıyor. Bu olguların her "
             "biri motorun bir parçasını biçimlendirdi. Daha yeni işlemciler daha geniş rutinleri alır.", "docs/hardware.md", "İşlemci, olgu olgu"),
            ("speculative.svg", "Spekülatif üretim", "Ağırlıkların bir okunuşunda birkaç token",
             "Sınır bellek yolu olduğuna göre saniyede daha çok token'ın yolu, geçiş başına daha çok token'dır. Qwen4-35B-A3B'de her geçişten "
             "sonra taslak başlığı sıradaki token'ları önerir. Sonraki geçiş bunları gerçek token'la birlikte doğrular; tutan her taslak, "
             "kendine ait bir okuma gerektirmemiş bir token'dır. Her konumda son sözü modelin kendi seçimi söyler.",
             "docs/architecture.md#speculative-decoding", "Taslaklar nasıl üretilir ve sınanır"),
        ],
        "mach_h": "Tek derleme, kararı makine verir",
        "mach_p": "Tek dal vardır. Programın ne yapacağını, açılırken buldukları belirler. Derlerken yalnız istem yığınlarının boyu seçilir: "
                  "<code>make BATCH=256</code>, belleği işlemcisine yetişemeyen makineler içindir.",
        "env_cap": "Core Ultra 5 225H'li bir dizüstünde:",
        "find": ("Ne bulursa", "Ne seçer"),
        "finds": [("AVX", "Motorun ilk yazıldığı rutinler, ağırlıkların özel düzenleri üzerinde"),
                  ("AVX2 ya da AVX2 ile AVX-VNNI", "256 bitlik rutinler, ağırlıklar dosyadaki sırasıyla"),
                  ("VNNI'li AVX-512", "512 bitlik rutinler")],
        "bits": "Qwen4-35B-A3B'de hangi rutinler seçilirse seçilsin çarpımlar bit bit aynıdır (T-ISA testi; "
                "<a href=\"%sdocs/usage.md#the-machine\" hreflang=\"en\">o modelin karşılaşmadığı istisnalar ve karşılaştırılmayanlar</a>)." % BLOB,
        "mach": ("Makine", "Durum"),
        "machs": [("HP ProLiant DL360p Gen8: 2 x Xeon E5-2697 v2, iki düğümde 128 GB", "docs/machines/dl360p.md",
                   "Motor burada yazılmaya başlandı, ayarlandı ve ölçüldü; servis olarak çalışıyor"),
                  ("Paylaşılan bir sunucu: Ryzen 9 7950X, 64 GB", "docs/machines/ryzen7950x.md",
                   "AVX-512 rutinleri burada yazıldı: istemler AVX2'ye göre 1,4 ile 1,5 kat hızlı; 256'lık yığınlarla Qwen4-35B-A3B'ninkiler %12 daha hızlı. Servis olarak çalışıyor; Türkçe ve kod "
                   "için eğitilmiş bir taslak bloğu on dört Türkçe isteği %9 hızlandırdı"),
                  ("Bir dizüstü: Core Ultra 5 225H, 32 GB", "docs/machines/laptop.md", "AVX-VNNI ile çalışıyor"),
                  ("MacBook Pro 13 inç 2019: Core i5-8279U, 8 GB", "docs/machines/mbp2019.md",
                   "Statik bir Mach-O programı Linux'ta derlenir. MacBook'ta henüz çalıştırılmadı")],
        "busy": "Başka programlarla paylaşılan bir makinede iş parçacıkları, o programların doldurduğu işlemcilerden ayrılır. Ryzen'de "
                "Qwen4-35B-A3B'ye giden aynı istekler, bir iş parçacığının işlemcisine bağlı bir programın yanında böylece 35,9 yerine 10,9 "
                "saniye sürdü; yanında bir şey yokken süre aynı. Tek bellek düğümlü makinede bunu istemek gerekir: "
                "<code>INFERASM_CPUS=follow</code>. "
                "<a href=\"%sdocs/machines/ryzen7950x.md#threads-that-leave-their-cpus-2027-01-01\" hreflang=\"en\">Ölçümü</a>." % BLOB,
        "cont": "Kapsayıcıda ya da sınırları olan bir serviste program, makinede olana değil kendisine verilene bakar. Dört işlemcilik "
                "süre verilmişse (<code>docker run --cpus=4</code>) dört iş parçacığı açar; ilk sunucuda küçük bir modelle bu, her çekirdeğe "
                "bir iş parçacığı açmaktan 1,1 ile 3,7 kat hızlıydı. Bellek bütün ağırlıkların kopyasına yetmiyorsa ağırlıkların çoğu dosyada "
                "kalır. Linux'un sınırlarıyla denendi, Docker'ın kendisiyle değil. <a href=\"%sdocs/usage.md#the-machine\" hreflang=\"en\">Sınırları nasıl bulduğu</a>." % BLOB,
        "a64": "<code>make inferasm-a64</code>, motoru <code>a64/</code> altından nokta çarpımlı 64 bit ARM işlemciler için derler: "
               "Linux derlemesinin yaptığı her şeyi, x86 motoruyla aynı bitlerle yapar. İki Neoverse-N1 çekirdeğinde "
               "2 ve 9 milyar parametreli Qwen3.5 saniyede yaklaşık 10 ve 3 token yazar; diskten okunan Qwen4-35B-A3B en çok yarım token. "
               "<a href=\"%sdocs/arm64.md\" hreflang=\"en\">Planı ve kaydı</a>." % BLOB,
        "test_h": "Referanslarla sınandı",
        "test_p": "Her hesap rutini ve her katman, üzerine başka kod kurulmadan önce bağımsız bir referansla karşılaştırıldı: dosya "
                  "biçimi ve nicemleme çözücüler için gguf-py, çarpımlar ve fonksiyonlar için NumPy; tokenizer, Qwen4-35B-A3B'nin 40 bloğunun "
                  "hepsinin ara vektörleri ve logit'ler için llama.cpp.",
        "test_p2": "Bu komut model gerektirmeyen %s testi koşar. <a href=\"%sdocs/testing.md\">Her test ve neyi kanıtladığı</a>." % (CHECKS, BLOB),
        "lim_h": "Kullanmadan önce",
        "lims": ["Süreç başına bir model; yalnız geri döngü (loopback) arayüzünde ve kendi kimlik doğrulaması olmadan.",
                 "Mimarisi tanınmayan ya da sohbet şablonu okunamayan bir dosya açılışta reddedilir.",
                 "Olmayanlar: <code>n</code>, görseller. Yanıtlar ve araç çağrıları JSON şemalarına uymak zorundadır; şemadaki <code>pattern</code>, "
                 "<code>format</code> ve birkaç sözcük daha uygulanmaz.",
                 "9 milyar parametrenin üstünde yalnız Qwen4-35B-A3B çalıştırıldı."],
        "lim_more": "<a href=\"%sdocs/usage.md#limits\">Bütün sınırlar</a>." % BLOB,
        "docs_h": "Devamını okuyun", "docs_note": "Bağlantı verilen belgeler İngilizcedir.",
        "docs": [("docs/usage.md", "Kullanım", "Komutlar, seçenekler, yollar, sınırlar"),
                 ("docs/architecture.md", "Mimari", "Bir isteğin token'lara dönüşmesi"),
                 ("docs/model.md", "Büyük model", "Qwen4-35B-A3B'nin ne hesapladığı, blok blok"),
                 ("docs/hardware.md", "Donanım", "İlk işlemci ve programın başka birinde ne seçtiği"),
                 ("docs/performance.md", "Performans", "Zamanın nereye gittiği, neyin hızlandırdığı, neyin hızlandırmadığı"),
                 ("docs/testing.md", "Testler", "Doğruluğun llama.cpp'ye karşı nasıl gösterildiği"),
                 ("docs/decisions.md", "Kararlar", "Her karar, gerekçesi ve ölçümüyle"),
                 ("SPEC.md", "Belirtim", "Qwen4-35B-A3B'nin kesin ileri geçişi")],
        "foot1": "inferasm, 2026-12-07'den itibaren, yazarıyla birlikte çalışan <a href=\"https://claude.com/claude-code\">Claude "
                 "Code</a> ile yazıldı. <a href=\"https://github.com/ggml-org/llama.cpp\">llama.cpp</a> projesine teşekkürler: bu "
                 "motor onun koduna karşı sınandı ve onun GGUF biçimini okuyor.",
        "foot2": "<a href=\"%sLICENSE\">MIT lisansı</a>, telif hakkı 2026 Adil Hüsrev Tepe. Motorun okuduğu model dosyaları deponun "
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


def grid(head, rows, kind=""):
    """A table: the words over its columns, its rows as HTML, and a class of its own."""
    return ('<div class="scroll" tabindex="0"><table class="table%s"><thead><tr>%s</tr></thead><tbody>%s</tbody></table></div>'
            % (kind and " " + kind, "".join('<th scope="col">%s</th>' % h if h else "<td></td>" for h in head),
               "".join("<tr>%s</tr>" % "".join("<td>%s</td>" % c for c in row) for row in rows)))


def ticks(cell):
    """A cell of a README as HTML: `x` is code."""
    return re.sub(r"`([^`]+)`", r"<code>\1</code>", html.escape(cell))


# Names and sizes that a line must not break inside. In a table, where columns are narrow on a
# phone, DeepSeek-R1 may break, and the long name of the large model once, before 35B.
NAMES = re.compile(r"Qwen4-35B-A3B|x86-64|AVX-512|AVX-VNNI|DDR3-1600|2 x Xeon|E5-2697 v2|i5-8279U|Neoverse-N1|DeepSeek-R1(?!-)"
                   r"|Ryzen 9 7950X|Qwen3 0\.6B|docs/usage\.md|\b\d+(?:[.,]\d+)? [KG]B(?:/s)?")


def whole(page):
    """The page with every name of NAMES in its text, outside code, kept on one line."""
    def keep(m):
        if cell and m[0] == "DeepSeek-R1":
            return m[0]
        big = cell and m[0].startswith("Qwen4-")
        return '%s<span class="nb">%s</span>' % ("Qwen4-" if big else "", m[0][6:] if big else m[0])
    head, body = page.split("<body>")
    out, code, cell = [], 0, 0
    for part in re.split(r"(<[^>]+>)", body):
        tag = re.match(r"<(/?)(code|t[dh])\b", part)
        if tag:
            step = -1 if tag[1] else 1
            code, cell = code + step * (tag[2] == "code"), cell + step * (tag[2] != "code")
        out.append(part if code or part.startswith("<") else NAMES.sub(keep, part))
    return head + "<body>" + "".join(out)


def page(t):
    r, img = t["root"], t["img"]
    models = grid(t["mod"], [[ticks(c) for c in row] for row in MODELS[t["lang"]]])
    small = grid(t["small"], [[ticks(c) for c in row] for row in SMALL[t["lang"]]], "pairs")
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
<section id="models" class="on-white" style="padding-top:0">
<div class="wrap">
<h2>{t['mod_h']}</h2>
<p class="intro">{t['mod_p']}</p>
{models}
<p class="note">{t['mod_note']}</p>
<h3 style="margin-top:2.5rem">{t['two_h']}</h3>
<p>{t['two_p']}</p>
{grid(t['two'], t['twos'], 'sides')}
</div>
</section>
<section id="results" style="padding-top:0">
<div class="wrap">
<h2>{t['res_h']}</h2>
<p class="intro">{t['res_intro']}</p>
<h3 style="margin-top:2rem">{t['small_h']}</h3>
{small}
<p class="note">{t['small_note']}</p>
<h3 style="margin-top:2.5rem">{t['big_h']}</h3>
<p>{t['big_p']}</p>
{chart(t)}
<ul class="key"><li class="theirs"><i></i>{t['key'][0]}</li><li class="ours"><i></i>{t['key'][1]}</li></ul>
<p class="note">{t['res_note1']}</p>
<p class="note">{t['res_note2']}</p>
<div class="two">
<div><h3>{t['q_h']}</h3><p>{t['q_p']}</p>
<h3 style="margin-top:2rem">{t['r_h']}</h3><p>{t['c_p4']}</p></div>
<div><h3>{t['c_h']}</h3><p>{t['c_p']}</p>
<div class="meter" role="img" aria-label="{html.escape(t['meter'], quote=True)}">{meter}</div>
<p>{t['c_p2']}</p>
<p>{t['c_p3']}</p></div>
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
<p>{t['busy']}</p>
<p>{t['cont']}</p>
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
            f.write(whole(page(T[lang])))
    print("wrote docs/index.html, docs/tr/index.html: a program of %s KB, %s lines, %d rows of speeds" % (SIZE, LINES["en"], len(ROWS["en"])))
