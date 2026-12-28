#!/usr/bin/env python3
"""The embeddings of a real model against llama.cpp, by hand (no part of `make check`: it
needs the model file and a llama-server):

    embed_ref.py <inferasm> <llama-server> <port> <model.gguf> [<least cosine>]

For 25 texts, Turkish and English, short and long, some in the form the card of
Qwen3-Embedding asks for a query ("Instruct: ...\\nQuery:..."), all invented:

  - the tokens: `inferasm tokenize` and the end token of the file against llama-server's
    /tokenize with add_special, id for id;
  - the vectors: `inferasm embed` against llama-server's /v1/embeddings (started with
    --embedding --pooling last, which scales to the length 1), by their cosine.

The least cosine that passes was written down before the first measurement
(docs/decisions.md, D109): 0.9999 for a file of float weights, 0.995 for a file of
quantized ones, where both programs quantize the activations of a product and not alike.
The last argument says which; without it the bound is that of float weights.
"""
import json
import subprocess
import sys
import time
import urllib.request

import numpy as np

TEXTS = [
    "Merhaba dünya!",
    "Bugün hava çok güzel, parkta yürüyüşe çıkacağız.",
    "İstanbul Boğazı'nda vapurla karşıya geçmek yirmi dakika sürer.",
    "Fatura tutarı 1.250,75 TL olup son ödeme tarihi 15 Mart'tır.",
    "Harita katmanına yeni yol verisini ekleyebilir misiniz?",
    "Şifremi unuttum, yenisini gönderir misiniz?",
    "Çığ düşmesi sonucu köy yolu ulaşıma kapandı; ekipler çalışıyor.",
    "ığüşöç IĞÜŞÖÇ ıİ iI",
    "Yapay zekâ modelleri metinleri sayı dizilerine dönüştürür ve bu dizilerin yakınlığı anlam yakınlığını gösterir.",
    "Instruct: Verilen soruya yanıt olabilecek metinleri bul\nQuery:Ankara'nın nüfusu kaç?",
    "Ankara, Türkiye'nin başkenti ve en kalabalık ikinci şehridir.",
    "Kahvaltıda peynir, zeytin, domates ve çay vardı.",
    "Hello, world!",
    "The quick brown fox jumps over the lazy dog.",
    "What is the capital of China?",
    "Instruct: Given a web search query, retrieve relevant passages that answer the query\nQuery:What is the capital of China?",
    "The capital of China is Beijing.",
    "Gravity is a force that attracts two bodies towards each other.",
    "def fibonacci(n):\n    return n if n < 2 else fibonacci(n - 1) + fibonacci(n - 2)",
    "E = mc^2; 3.14159 and 2,718,281 are numbers, 12/28/2026 is a date.",
    "It's what they'd've said: don't, won't, can't.",
    "  two  spaces\tand a tab\n\nand an empty line  ",
    "naïve café résumé — 你好, мир, 🙂",
    "birles\u0327en is\u0327aretler: e\u0301, g\u0306, a\u0308 ve x\u0331y",
    "The engine is written in assembly. " * 40,
]

exe, server, port, model = sys.argv[1:5]
least = float(sys.argv[5]) if len(sys.argv) > 5 else 0.9999


def ask(route, body):
    request = urllib.request.Request(f"http://127.0.0.1:{port}{route}", json.dumps(body).encode(),
                                     {"Content-Type": "application/json"})
    with urllib.request.urlopen(request, timeout=300) as r:
        return json.loads(r.read())


def keys():
    """add_eos_token and eos_token_id of the file, as gguf-py reads them."""
    from gguf import GGUFReader
    fields = GGUFReader(model).fields
    one = lambda k: fields[k].parts[fields[k].data[0]].tolist()[0] if k in fields else None
    return one("tokenizer.ggml.add_eos_token"), one("tokenizer.ggml.eos_token_id")


add, end = keys()
print(f"the file: add_eos_token {add}, eos_token_id {end}")
ref = subprocess.Popen([server, "-m", model, "--embedding", "--pooling", "last", "--port", port, "-t", "8", "-c", "8192"],
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
try:
    for _ in range(120):
        try:
            urllib.request.urlopen(f"http://127.0.0.1:{port}/health", timeout=2).read()
            break
        except OSError:
            time.sleep(1)
    else:
        sys.exit("llama-server does not answer")
    same, lowest, took = 0, 1.0, 0.0
    for n, text in enumerate(TEXTS):
        theirs = ask("/tokenize", {"content": text, "add_special": True})["tokens"]
        mine = [int(x) for x in subprocess.run([exe, "-t", "1", "tokenize", text, model], capture_output=True, text=True,
                                               check=True).stdout.split()] + ([end] if add else [])
        same += mine == theirs
        if mine != theirs:
            at = next((i for i, (a, b) in enumerate(zip(mine, theirs)) if a != b), min(len(mine), len(theirs)))
            print(f"text {n}: {len(mine)} tokens for {len(theirs)}, the first other one at {at}: {mine[at:at + 5]} for {theirs[at:at + 5]}")
        a = np.array(ask("/v1/embeddings", {"input": text})["data"][0]["embedding"])
        t0 = time.time()
        b = np.array(json.loads(subprocess.run([exe, "embed", text, model], capture_output=True, text=True, check=True).stdout))
        took += time.time() - t0
        cosine = float(a @ b / np.linalg.norm(a) / np.linalg.norm(b))
        lowest = min(lowest, cosine)
        print(f"text {n}: {len(theirs)} tokens, cosine {cosine:.7f}, length {np.linalg.norm(b):.7f}  {text[:40]!r}")
    print(f"{same} of {len(TEXTS)} texts have the tokens of llama.cpp; the least cosine is {lowest:.7f} (bound {least}); "
          f"{took:.1f} s for the {len(TEXTS)} runs of embed, each with its start")
    sys.exit(0 if same == len(TEXTS) and lowest >= least else 1)
finally:
    ref.terminate()
    ref.wait(30)
