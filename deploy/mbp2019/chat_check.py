"""One question to the engine, and one through Open WebUI as its page asks it.

    python3 -I chat_check.py chat <engine port> <Open WebUI port> <model> <least tokens/s>
    python3 -I chat_check.py speed <engine port> <model>

"chat" prints the answers and the engine's speed.  Exit status 0 when both answered; a speed
below the least one is told and is no failure.  "speed" prints the tokens per second of two
answers together, after a short one that is not counted.
"""
import json
import sys
import time
import urllib.request

OPEN = urllib.request.build_opener(urllib.request.ProxyHandler({})).open     # never by a proxy


def call(url, body=None, token=None):
    headers = {"Content-Type": "application/json"}
    if token:
        headers["Authorization"] = "Bearer " + token
    data = None if body is None else json.dumps(body).encode()
    return OPEN(urllib.request.Request(url, data, headers), timeout=1800)


def stream(url, body, token=None):
    """The text, the number of tokens and the tokens per second."""
    text, tokens, speed, first, last = "", 0, None, 0, 0
    for line in call(url, dict(body, stream=True), token):
        if not line.startswith(b"data: {"):
            continue
        d = json.loads(line[6:])
        if d.get("error"):
            raise RuntimeError(d["error"])
        piece = ((d.get("choices") or [{}])[0].get("delta") or {}).get("content")
        if piece:
            last = time.time()
            first = first or last
            text += piece
        tokens = (d.get("usage") or {}).get("completion_tokens") or tokens
        speed = (d.get("timings") or {}).get("predicted_per_second") or speed
    if speed is None and tokens > 1 and last > first:
        speed = (tokens - 1) / (last - first)
    return text.strip(), tokens, speed or 0


def ask(engine, name, question, most):
    return stream(engine + "/v1/chat/completions", {
        "model": name, "messages": [{"role": "user", "content": question}], "max_tokens": most,
        "stream_options": {"include_usage": True}})


def measure(engine, name):
    ask(engine, name, "Merhaba", 8)
    tokens = seconds = 0
    for question in ("Osmanlı Devleti'nin kuruluşunu anlat.", "Suyun kaynama sıcaklığı yükseklikle neden değişir?"):
        n, speed = ask(engine, name, question, 150)[1:]
        tokens += n
        seconds += n / speed
    print("%.1f" % (tokens / seconds))
    return 0


def main():
    if sys.argv[1] == "speed":
        return measure("http://127.0.0.1:" + sys.argv[2], sys.argv[3])
    engine, webui = ("http://127.0.0.1:" + p for p in sys.argv[2:4])
    name, least = sys.argv[4], float(sys.argv[5])
    question = "Fotosentez nedir? Üç cümleyle anlat."
    text, tokens, speed = ask(engine, name, question, 200)
    if not text:
        print("the engine gave an empty answer")
        return 1
    print("Question: %s\nEngine:   %s" % (question, text))
    print("          %d tokens, %.1f tokens/s: %s" % (
        tokens, speed, "enough" if speed >= least else "LESS than %g" % least))

    token = json.load(call(webui + "/api/v1/auths/signin", {"email": "", "password": ""}))["token"]
    models = [m["id"] for m in json.load(call(webui + "/api/models", None, token))["data"]]
    if not models:
        print("Open WebUI does not see the engine")
        return 1
    question = "Türkiye'nin başkenti neresidir? Tek cümleyle yanıtla."
    text = stream(webui + "/api/chat/completions", {
        "model": models[0], "messages": [{"role": "user", "content": question}]}, token)[0]
    if not text:
        print("Open WebUI gave an empty answer")
        return 1
    print("Question: %s\nOpen WebUI (%s): %s" % (question, models[0], text))
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except KeyboardInterrupt:
        sys.exit(130)
    except Exception as e:
        print("the check failed: %s: %s" % (type(e).__name__, e), file=sys.stderr)
        sys.exit(1)
