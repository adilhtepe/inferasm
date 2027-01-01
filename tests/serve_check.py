#!/usr/bin/env python3
"""T-SRV: the HTTP server of inferasm, through its real interface.

    serve_check.py <port>            against a server that is already running
    serve_check.py <port> --hostile  as above, then the malformed-request cases
    serve_check.py <port> --keep-before <file>   a conversation whose answer goes to the file,
    serve_check.py <port> --keep-after <file>    and the same request to the server started again
    serve_check.py <port> --sampler <file>       sampled answers, with and without tools, to the
                                                 file; when the file exists: the same answers?
                                                 (serve_run.py asks a server started with -G,
                                                 whose sampler takes no short cut)
    serve_check.py ... --other       the server has another model than the language model (docs/usage.md,
                                     With another model).  It has no checkpoints inside a prompt and answers
                                     one request at a time: what asks for these prints NOT HERE and is no case

Every case prints PASS or FAIL; the exit status is 1 when a case failed.  The hostile cases
end by asking /health again: a server that died or hung fails them.
"""
import http.client
import json
import os
import re
import socket
import sys
import time

PORT = int(sys.argv[1])
SLOW = float(os.environ.get("CHECK_SLOW", 1))     # limits of time, times this: a slow machine or an emulator
HOSTILE = "--hostile" in sys.argv
OTHER = "--other" in sys.argv
THINK = 3000 if OTHER else 700      # tokens an answer with reasoning may have: small models reason longer
HERE = os.path.dirname(os.path.abspath(__file__))
with open(os.path.join(HERE, "..", "src", "defs.inc")) as f:
    MAX_CTX = int(re.search(r"^\.equ MAX_CTX, (\d+)", f.read(), re.M).group(1))
failed = []


def case(name, ok, note=""):
    print(("PASS " if ok else "FAIL ") + name + (" : " + note if note else ""))
    if not ok:
        failed.append(name)


def not_here(name):
    print("NOT HERE " + name)


# The server looks at its connections between the batches of a prompt (128 tokens, D48), so the bounds on
# how soon it answers there follow the time of a batch, measured below at the first long prompt and
# once more beside a prompt: where the experts are read from the disk, the first batch after other
# work takes many times the mean of a long prompt.
batch = 0.0


# A long prompt takes most of an hour where the experts are read from the disk of a busy machine, and hours in an emulator there.
def call(method, path, body=None, timeout=max(7200, 1200 * SLOW)):
    c = http.client.HTTPConnection("127.0.0.1", PORT, timeout=timeout)
    data = None if body is None else (body if isinstance(body, bytes) else json.dumps(body).encode())
    c.request(method, path, data, {"Content-Type": "application/json"} if data else {})
    r = c.getresponse()
    out = r.read()
    c.close()
    return r.status, out


def chat(req):
    status, out = call("POST", "/v1/chat/completions", req)
    assert status == 200, (status, out[:200])
    return json.loads(out)


def stream(req):
    """Returns (text, tool call pieces, finish reason, usage, saw [DONE])."""
    req = dict(req, stream=True, stream_options={"include_usage": True})
    status, out = call("POST", "/v1/chat/completions", req)
    assert status == 200, (status, out[:200])
    text, tools, finish, usage, done = "", {}, None, None, False
    for line in out.decode("utf-8").split("\n"):
        if not line.startswith("data: "):
            continue
        if line == "data: [DONE]":
            done = True
            continue
        ev = json.loads(line[6:])
        if ev.get("usage"):
            usage = ev["usage"]
        for ch in ev.get("choices", []):
            d = ch.get("delta", {})
            text += d.get("content") or ""
            for tc in d.get("tool_calls", []):
                slot = tools.setdefault(tc["index"], {"name": "", "arguments": ""})
                f = tc.get("function", {})
                slot["name"] += f.get("name") or ""
                slot["arguments"] += f.get("arguments") or ""
            finish = ch.get("finish_reason") or finish
    return text, tools, finish, usage, done


def alive(timeout=None):
    try:
        return call("GET", "/health", timeout=timeout or max(20 * SLOW, 3 * batch)) == (200, b'{"status":"ok"}')
    except Exception:
        return False


def raw(payload, shut=False, timeout=None):
    """Sends bytes as they are; returns what came back (b'' on a closed connection).
    shut: close the sending side afterwards, for requests the server would wait on."""
    s = socket.create_connection(("127.0.0.1", PORT), timeout=timeout * SLOW if timeout else max(60 * SLOW, 10 * batch))
    try:
        try:
            s.sendall(payload)
            if shut:
                s.shutdown(socket.SHUT_WR)
        except OSError:
            pass                        # the server answered and closed before it had all
        got = b""
        while True:
            part = s.recv(65536)
            if not part:
                break
            got += part
        return got
    except (socket.timeout, ConnectionError):
        return b""
    finally:
        s.close()


def status_of(reply):
    return int(reply.split(b" ", 2)[1]) if reply.startswith(b"HTTP/1.") else 0


# ---- a conversation across a restart of the server (serve_run.py starts it with -k) -----------
if "--keep-before" in sys.argv or "--keep-after" in sys.argv:
    note = sys.argv[sys.argv.index("--keep-before" if "--keep-before" in sys.argv else "--keep-after") + 1]
    doc = " ".join("Item %d: the shelf in aisle %d carries %d boxes." % (i, 2 * i + 3, 5 * i % 17) for i in range(130))
    k1 = {"messages": [{"role": "system", "content": doc},
                       {"role": "user", "content": "How many boxes does the shelf of item 9 carry? Answer with the number."}],
          "temperature": 0, "max_tokens": 16}
    if "--keep-before" in sys.argv:
        r1 = chat(k1)
        k2 = json.loads(json.dumps(k1))
        k2["messages"] += [r1["choices"][0]["message"], {"role": "user", "content": "And item 14?"}]
        r2 = chat(k2)
        json.dump({"k2": k2, "p1": r1["usage"]["prompt_tokens"], "p2": r2["usage"]["prompt_tokens"],
                   "answer": r2["choices"][0]["message"]["content"]},
                  open(note, "w"))
        case("a conversation before the restart", r1["usage"]["prompt_tokens"] > 1500, str(r2["usage"]))
    else:
        was = json.load(open(note))
        r2 = chat(was["k2"])
        cached = r2["usage"]["prompt_tokens_details"]["cached_tokens"]
        case("after a restart the conversation comes back from the file",
             cached >= was["p1"], "%d cached of %d" % (cached, r2["usage"]["prompt_tokens"]))
        case("and answers as before the restart", r2["choices"][0]["message"]["content"] == was["answer"],
             "%r, %r" % (r2["choices"][0]["message"]["content"], was["answer"]))
    print("T-SRV (restart): %d failed" % len(failed))
    sys.exit(1 if failed else 0)

# ---- the sampler's short cuts change no answer (D63) ---------------------------------------------
if "--sampler" in sys.argv:
    note = sys.argv[sys.argv.index("--sampler") + 1]
    tr = json.load(open(os.path.join(HERE, "data", "req_tools.json")))
    plain = {"messages": [{"role": "user", "content": "Write four lines about a lighthouse keeper."}], "max_tokens": 64}
    reqs = [dict(tr, temperature=1.0, seed=21, max_tokens=120),
            dict(tr, temperature=1.0, seed=22, max_tokens=120, tool_choice="required"),
            dict(tr, temperature=1.3, seed=23, max_tokens=120, tool_choice="required"),
            dict(tr, temperature=0, max_tokens=120),
            dict(plain, temperature=1.0, seed=24),
            dict(plain, temperature=0.7, seed=25, top_k=60),
            dict(plain, temperature=0)]
    got = []
    for q in reqs:
        c = chat(q)["choices"][0]
        m = c["message"]
        got.append([m.get("content"), [[t["function"]["name"], t["function"]["arguments"]]
                                       for t in m.get("tool_calls") or []], c["finish_reason"]])
    if not os.path.exists(note):
        json.dump(got, open(note, "w"))
        case("sampled answers for the comparison", sum(1 for g in got if g[1]) >= 2,
             "%d answers, %d with a call" % (len(got), sum(1 for g in got if g[1])))
    else:
        was = json.load(open(note))
        same = [i for i in range(len(got)) if got[i] == was[i]]
        case("the sampler's short cuts change no answer", len(same) == len(got),
             "%d of %d the same as with -G" % (len(same), len(got)))
    print("T-SRV (sampler): %d failed" % len(failed))
    sys.exit(1 if failed else 0)

# ---- routes -------------------------------------------------------------------------------
case("health", alive())
st, out = call("GET", "/v1/models")
model = json.loads(out)["data"][0]["id"] if st == 200 else ""
case("models", bool(model) and (model == "qwen4-35b-a3b") != OTHER, model)
st, _ = call("GET", "/nothing-here")
case("unknown route is 404", st == 404, str(st))

# ---- plain chat, stream equals non-stream ---------------------------------------------------
q = {"messages": [{"role": "user", "content": "Count from one to ten in words, separated by commas."}],
     "temperature": 0, "max_tokens": 64}
a = chat(q)
m = a["choices"][0]
u = a["usage"]
case("chat answers", "ten" in m["message"]["content"].lower() and m["finish_reason"] == "stop",
     repr(m["message"]["content"][:60]))
case("usage adds up", u["total_tokens"] == u["prompt_tokens"] + u["completion_tokens"] and u["completion_tokens"] > 5)
again = chat(q)
# (with linear attention another model goes back to where the turn of its answer begins, a few tokens before the end)
case("the same prompt again comes from the cache, with the same answer",
     u["prompt_tokens"] - 16 * OTHER <= again["usage"]["prompt_tokens_details"]["cached_tokens"] <= u["prompt_tokens"]
     and again["choices"][0]["message"]["content"] == m["message"]["content"], str(again["usage"]))
text, _, finish, su, done = stream(q)
case("stream gives the same text", text == m["message"]["content"] and finish == "stop" and done,
     repr(text[:40]))
case("stream usage", su is not None and su["completion_tokens"] == u["completion_tokens"]
     and su["prompt_tokens"] == u["prompt_tokens"], str(su))

# ---- limits and sampling --------------------------------------------------------------------
a = chat(dict(q, max_tokens=5))
case("max_tokens stops with length",
     a["choices"][0]["finish_reason"] == "length" and a["usage"]["completion_tokens"] == 5,
     str(a["usage"]))
s = {"messages": [{"role": "user", "content": "Write two sentences about the sea."}],
     "temperature": 1.0, "seed": 1234, "max_tokens": 48}
t1 = chat(s)["choices"][0]["message"]["content"]
t2 = chat(s)["choices"][0]["message"]["content"]
t3 = chat(dict(s, seed=99))["choices"][0]["message"]["content"]
case("same seed, same text", t1 == t2 and len(t1) > 20, repr(t1[:40]))
case("other seed, other text", t3 != t1)

# ---- text that is not ASCII ------------------------------------------------------------------
tq = {"messages": [{"role": "user", "content": "Şu cümleyi aynen tekrar et: Çığ düştüğünde öğrenciler gölün ışığına baktı."}],
      "temperature": 0, "max_tokens": 48}
a = chat(tq)["choices"][0]["message"]["content"]
case("Turkish text survives", "Çığ düştüğünde öğrenciler gölün ışığına baktı" in a, repr(a[:70]))
text, _, _, _, _ = stream(tq)
case("Turkish stream equals non-stream", text == a)
eq = {"messages": [{"role": "user", "content": "Repeat exactly, nothing else: a\"b\\c\td é \U0001F600 </s>"}],
      "temperature": 0, "max_tokens": 32}
a = chat(eq)["choices"][0]["message"]["content"]
case("escapes and emoji survive", 'a"b\\c' in a and "\U0001F600" in a, repr(a))

# ---- tools ------------------------------------------------------------------------------------
tr = json.load(open(os.path.join(HERE, "data", "req_tools.json")))
a = chat(tr)
m = a["choices"][0]
calls = m["message"].get("tool_calls") or []
ok = m["finish_reason"] == "tool_calls" and len(calls) >= 1
args = json.loads(calls[0]["function"]["arguments"]) if ok else {}
case("tool call", ok and calls[0]["function"]["name"] in ("shell", "read_file") and calls[0]["type"] == "function"
     and bool(calls[0]["id"]), json.dumps(calls)[:160])
case("tool arguments follow the schema",
     ok and all(isinstance(v, (str, int, bool)) for v in args.values())
     and ("timeout" not in args or isinstance(args["timeout"], int)), str(args))
text, tools, finish, _, done = stream(tr)
case("tool call, streamed, is the same",
     ok and finish == "tool_calls" and done and len(tools) == len(calls)
     and tools[0]["name"] == calls[0]["function"]["name"]
     and json.loads(tools[0]["arguments"]) == args, json.dumps(tools)[:160])

# ---- reasoning on request (D83) ---------------------------------------------------------------------
def stream_reasoning(req):
    """Returns (reasoning, content, no reasoning after the first content, finish reason)."""
    status, out = call("POST", "/v1/chat/completions", dict(req, stream=True))
    assert status == 200, (status, out[:200])
    reasoning, text, in_order, finish = "", "", True, None
    for line in out.decode("utf-8").split("\n"):
        if not line.startswith("data: ") or line == "data: [DONE]":
            continue
        for ch in json.loads(line[6:]).get("choices", []):
            d = ch.get("delta", {})
            if d.get("reasoning_content"):
                in_order = in_order and text == ""
                reasoning += d["reasoning_content"]
            text += d.get("content") or ""
            finish = ch.get("finish_reason") or finish
    return reasoning, text, in_order, finish


rq = {"messages": [{"role": "user", "content": "What is 17 times 23? Give the number."}],
      "temperature": 0, "max_tokens": THINK, "reasoning_effort": "low"}
a = chat(rq)
rm = a["choices"][0]["message"]
rr, rc = rm.get("reasoning_content") or "", rm.get("content") or ""
case("reasoning on request: the answer has its reasoning beside its content",
     len(rr) > 10 and "391" in rc and a["choices"][0]["finish_reason"] == "stop", repr(rr[:60]) + " / " + repr(rc[:60]))
case("no tag in either, no white space at their edges",
     all("<think>" not in s and "</think>" not in s and s == s.strip() for s in (rr, rc)), repr(rr[-20:]) + repr(rc[:20]))
sr, st, in_order, finish = stream_reasoning(rq)
case("streamed: the reasoning first, then the same content",
     in_order and st == rc and sr == rr and finish == "stop", repr(sr[-40:]) + " / " + repr(st[:40]))
sr, st, in_order, finish = stream_reasoning(dict(rq, stop=["a stop string that does not occur " * 4]))
case("streamed with a stop string in the request: the whole reasoning still",
     in_order and st == rc and sr == rr and finish == "stop", repr(sr[-40:]) + " / " + repr(st[:40]))
a = chat(dict(rq, max_tokens=8))
m8 = a["choices"][0]
case("max_tokens inside the reasoning: length, reasoning and no content",
     m8["finish_reason"] == "length" and (m8["message"].get("content") or "") == ""
     and len(m8["message"].get("reasoning_content") or "") > 0 and a["usage"]["completion_tokens"] == 8,
     json.dumps(m8)[:200])
case("no reasoning unless it is asked for", "reasoning_content" not in chat(q)["choices"][0]["message"])
a = chat(dict(rq, enable_thinking=False))
case("enable_thinking false turns it off", "reasoning_content" not in a["choices"][0]["message"]
     and "391" in (a["choices"][0]["message"].get("content") or ""))
a = chat({"messages": rq["messages"] + [{"role": "assistant", "content": rc, "reasoning_content": rr},
                                         {"role": "user", "content": "And twice that number?"}],
          "temperature": 0, "max_tokens": THINK, "chat_template_kwargs": {"enable_thinking": True}})
rm2 = a["choices"][0]["message"]
case("the next turn, with the reasoning sent back, by chat_template_kwargs",
     "782" in (rm2.get("content") or "") and len(rm2.get("reasoning_content") or "") > 0,
     repr((rm2.get("content") or "")[:60]))
wt = {"messages": [{"role": "user", "content": "What is the weather in Ankara right now?"}],
      "tools": [{"type": "function", "function": {"name": "get_weather", "description": "Current weather of a city",
                 "parameters": {"type": "object", "properties": {"city": {"type": "string"}}, "required": ["city"]}}}],
      "temperature": 0, "max_tokens": THINK, "reasoning_effort": "low"}
a = chat(wt)
m = a["choices"][0]
calls = m["message"].get("tool_calls") or []
case("reasoning, then a tool call",
     m["finish_reason"] == "tool_calls" and len(calls) == 1 and len(m["message"].get("reasoning_content") or "") > 0
     and calls[0]["function"]["name"] == "get_weather"
     and json.loads(calls[0]["function"]["arguments"]).get("city") == "Ankara", json.dumps(m)[:300])
a = chat(dict(json.load(open(os.path.join(HERE, "data", "req_tools.json"))), reasoning_effort="low", max_tokens=THINK))
m = a["choices"][0]
calls = m["message"].get("tool_calls") or []
case("a tool call of a request that asks for reasoning and gets none from the model",
     m["finish_reason"] == "tool_calls" and len(calls) >= 1 and calls[0]["function"]["name"] in ("shell", "read_file")
     and "<think>" not in json.dumps(m) and "</think>" not in json.dumps(m), json.dumps(m)[:300])

# ---- stop strings and tool_choice -----------------------------------------------------------------
full = chat(q)["choices"][0]["message"]["content"]
word = "five" if "five" in full else "Five"      # models differ in how they write the numbers
a = chat(dict(q, stop=[word]))
c = a["choices"][0]
case("stop string ends the answer before it",
     c["finish_reason"] == "stop" and word not in c["message"]["content"]
     and full.startswith(c["message"]["content"]) and "four" in c["message"]["content"].lower(), repr(c["message"]["content"]))
text, _, finish, _, done = stream(dict(q, stop=word))
case("stop string, streamed, gives the same text", text == c["message"]["content"] and finish == "stop" and done, repr(text))
# The model answers this request with a token that is the first two bytes of a box-drawing
# character and then a token that does not complete it (llama.cpp gives the same tokens).
u8 = {"messages": [{"role": "system", "content": "You are a helpful assistant."},
                   {"role": "user", "content": "Write a Python script that reads a CSV file of sales (date, region, "
                    "product, amount) and prints the total per region and per month. Use argparse, handle a missing "
                    "file and bad rows, and include a main guard."}], "temperature": 0, "max_tokens": 75}
status, out = call("POST", "/v1/chat/completions", u8)
try:
    whole = json.loads(out.decode("utf-8"))["choices"][0]["message"]["content"]
    ok = True
except ValueError as e:
    whole, ok = str(e), False
case("an answer with a broken character is valid UTF-8", status == 200 and ok, "%d U+FFFD" % whole.count("\ufffd"))
try:
    text = stream(u8)[0]
except ValueError as e:
    text = str(e)
case("and streamed it is the same text", ok and text == whole, repr(text[-30:]))
# response_format: the answer is one JSON object, whatever the temperature.
jq = {"messages": [{"role": "user", "content": "Give three European capitals with their countries, as JSON with "
                    "the key \"capitals\"."}], "max_tokens": 300, "response_format": {"type": "json_object"}}
for temp, seed in ((0, 1), (1.0, 11), (1.5, 12)):
    c = chat(dict(jq, temperature=temp, seed=seed))["choices"][0]
    try:
        obj = json.loads(c["message"]["content"])
    except ValueError:
        obj = None
    case("response_format json_object at temperature %s: an object" % temp,
         isinstance(obj, dict) and c["finish_reason"] == "stop", repr(c["message"]["content"])[:90])
c = chat(dict(jq, temperature=0))["choices"][0]
text, _, finish, _, done = stream(dict(jq, temperature=0))
case("response_format, streamed, gives the same text", text == c["message"]["content"] and finish == "stop" and done,
     repr(text)[:60])
c = chat(dict(tr, response_format={"type": "json_schema", "json_schema": {"name": "x", "schema": {"type": "object"}}}))
m = c["choices"][0]
try:
    obj = json.loads(m["message"]["content"])
except (ValueError, TypeError):
    obj = None
case("response_format with tools: an object, no call", isinstance(obj, dict) and not m["message"].get("tool_calls"),
     repr(m["message"].get("content"))[:90])
a = chat(dict(tr, tool_choice="none"))
m = a["choices"][0]
case("tool_choice none: no call", not m["message"].get("tool_calls") and m["finish_reason"] in ("stop", "length"),
     repr(m["message"].get("content", ""))[:80])
ask = {"messages": [{"role": "user", "content": "Hello, how are you today?"}], "tools": tr["tools"],
       "temperature": 0, "max_tokens": 96}
a = chat(dict(ask, tool_choice="required"))
m = a["choices"][0]
case("tool_choice required: a call", bool(m["message"].get("tool_calls")) and m["finish_reason"] == "tool_calls",
     json.dumps(m["message"].get("tool_calls"))[:120])
a = chat(dict(ask, tool_choice={"type": "function", "function": {"name": "shell"}}))
m = a["choices"][0]
calls = m["message"].get("tool_calls") or []
case("tool_choice with a name: that function", len(calls) >= 1 and calls[0]["function"]["name"] == "shell"
     and isinstance(json.loads(calls[0]["function"]["arguments"]), dict), json.dumps(calls)[:160])

# ---- tool calls under the grammar of the tool list (D36) ----------------------------------------
W = [{"type": "function", "function": {"name": "weather_lookup", "description": "Weather of a city",
      "parameters": {"type": "object", "properties": {"city": {"type": "string"}, "days": {"type": "integer"},
      "metric": {"type": "boolean"}}, "required": ["city", "days"]}}}]
for label, msgs in (("a function the tool list does not have", [
                        {"role": "system", "content": "To get the weather, call the function get_weather with the argument location."},
                        {"role": "user", "content": "What's the weather in Ankara?"}]),
                    ("an optional parameter the user waives", [
                        {"role": "user", "content": "Weather in Izmir please, I don't care about the number of days."}])):
    m = chat({"messages": msgs, "tools": W, "temperature": 0, "max_tokens": 120})["choices"][0]["message"]
    calls = m.get("tool_calls") or []
    ok = len(calls) >= 1
    for c in calls:
        args = json.loads(c["function"]["arguments"])
        ok = ok and c["function"]["name"] == "weather_lookup" and "city" in args and isinstance(args.get("days"), int)
        ok = ok and set(args) <= {"city", "days", "metric"} and isinstance(args.get("metric", False), bool)
    case("asked for %s: a call of the tool list, its required parameters, JSON of the declared types" % label,
         ok, json.dumps(calls)[:160])
two = {"messages": [{"role": "user", "content": "Read /etc/hostname and /etc/os-release, both at once."}],
       "tools": tr["tools"], "temperature": 0, "max_tokens": 200}
n2 = len(chat(two)["choices"][0]["message"].get("tool_calls") or [])
n1 = len(chat(dict(two, parallel_tool_calls=False))["choices"][0]["message"].get("tool_calls") or [])
case("parallel_tool_calls false: one call where the model makes two", n2 == 2 and n1 == 1, "%d and %d" % (n2, n1))

# ---- the prompt cache --------------------------------------------------------------------------
doc = " ".join("Record %d: the depot at mile %d holds %d crates." % (i, 3 * i + 1, 7 * i % 23) for i in range(60))
c1 = {"messages": [{"role": "system", "content": doc},
                   {"role": "user", "content": "How many crates does the depot of record 4 hold? Answer with the number."}],
      "temperature": 0, "max_tokens": 16}
a1 = chat(c1)
case("long prompt answered", "5" in a1["choices"][0]["message"]["content"], a1["choices"][0]["message"]["content"])
c2 = json.loads(json.dumps(c1))
c2["messages"] += [a1["choices"][0]["message"],
                   {"role": "user", "content": "And record 10?"}]
a2 = chat(c2)
case("follow-up uses the cache",
     a2["usage"]["prompt_tokens_details"]["cached_tokens"] >= a1["usage"]["prompt_tokens"] - 8
     and "1" in a2["choices"][0]["message"]["content"], str(a2["usage"]))
c3 = json.loads(json.dumps(c1))
c3["messages"][1]["content"] = "At which mile is the depot of record 5? Answer with the number."
a3 = chat(c3)
cached = a3["usage"]["prompt_tokens_details"]["cached_tokens"]
case("changed question is answered" if OTHER else "changed question goes back to a checkpoint",
     (OTHER or 0 < cached) and cached < a1["usage"]["prompt_tokens"] and "16" in a3["choices"][0]["message"]["content"],
     "%d cached, %r" % (cached, a3["choices"][0]["message"]["content"]))
b1 = chat(c1)
case("same request again gives the same answer",
     b1["choices"][0]["message"]["content"] == a1["choices"][0]["message"]["content"])

# ---- two conversations in turn: the one that is left is kept ---------------------------------
docA = " ".join("Record %d: the depot at mile %d holds %d crates." % (i, 3 * i + 1, 7 * i % 23) for i in range(130))
docB = " ".join("Entry %d: the station at kilometre %d stores %d barrels." % (i, 5 * i + 2, 11 * i % 19) for i in range(130))
kA1 = {"messages": [{"role": "system", "content": docA},
                    {"role": "user", "content": "How many crates does the depot of record 7 hold? Answer with the number."}],
       "temperature": 0, "max_tokens": 16}
rA1 = chat(kA1)
kA2 = json.loads(json.dumps(kA1))
kA2["messages"] += [rA1["choices"][0]["message"], {"role": "user", "content": "And record 12?"}]
rA2 = chat(kA2)                     # the answer of a conversation that was never left
kB1 = {"messages": [{"role": "system", "content": docB},
                    {"role": "user", "content": "How many barrels does the station of entry 6 store? Answer with the number."}],
       "temperature": 0, "max_tokens": 16}
rB1 = chat(kB1)
case("another conversation starts from its own prompt",
     rB1["usage"]["prompt_tokens_details"]["cached_tokens"] < 64 and rB1["usage"]["prompt_tokens"] > 1500,
     str(rB1["usage"]))
rA2b = chat(kA2)
cached = rA2b["usage"]["prompt_tokens_details"]["cached_tokens"]
case("the first conversation comes back from where it was kept",
     cached >= rA1["usage"]["prompt_tokens"], "%d cached of %d" % (cached, rA2b["usage"]["prompt_tokens"]))
case("and answers as if it had never been left",
     rA2b["choices"][0]["message"]["content"] == rA2["choices"][0]["message"]["content"],
     "%r, %r" % (rA2b["choices"][0]["message"]["content"], rA2["choices"][0]["message"]["content"]))
kB2 = json.loads(json.dumps(kB1))
kB2["messages"] += [rB1["choices"][0]["message"], {"role": "user", "content": "And entry 3?"}]
rB2 = chat(kB2)
cached = rB2["usage"]["prompt_tokens_details"]["cached_tokens"]
case("the second conversation comes back as well",
     cached >= rB1["usage"]["prompt_tokens"] - 8, "%d cached of %d" % (cached, rB2["usage"]["prompt_tokens"]))

# ---- a new conversation that begins like an earlier long one -----------------------------------
# The same system prompt, then a long document (more than the 16 checkpoints of 256 tokens
# cover), then a new conversation with that system prompt only: it goes back to a checkpoint
# inside the system prompt (D49), where the oldest checkpoints used to be dropped first.
docS = " ".join("Rule %d: a crate of class %d goes to shelf %d." % (i, 2 * i + 3, 5 * i % 31) for i in range(110))
docC = " ".join("Line %d: the gauge on tank %d reads %d bar." % (i, 6 * i + 1, 9 * i % 37) for i in range(250))
kC1 = {"messages": [{"role": "system", "content": docS},
                    {"role": "user", "content": docC + "\n\nWhat does the gauge of line 4 read? Answer with the number."}],
       "temperature": 0, "max_tokens": 8}
t0 = time.time()
rC1 = chat(kC1)                     # about 7,100 tokens: a minute and a half
batch = 128 * (time.time() - t0) / (rC1["usage"]["prompt_tokens"] - rC1["usage"]["prompt_tokens_details"]["cached_tokens"])
print("a batch of 128 tokens takes about %.1f s" % batch)
kD1 = {"messages": [{"role": "system", "content": docS},
                    {"role": "user", "content": "Which shelf takes a crate of class 9? Answer with the number."}],
       "temperature": 0, "max_tokens": 8}
rD1 = chat(kD1)
cached = rD1["usage"]["prompt_tokens_details"]["cached_tokens"]
case("a new conversation with the system prompt of a long one " + ("is answered" if OTHER else "goes back into it"),
     rC1["usage"]["prompt_tokens"] > 6000 and (OTHER or cached >= 1024) and cached < rD1["usage"]["prompt_tokens"],
     "%d cached of %d, the long one %d" % (cached, rD1["usage"]["prompt_tokens"], rC1["usage"]["prompt_tokens"]))
if OTHER:
    for name in ("a third new conversation goes back to a pinned checkpoint",
                 "a request that goes back four turns takes the prompt up to there from the cache",
                 "a request whose end changed twice goes back as far the second time"):
        not_here(name)
else:
    # The next new conversation parts a little earlier or later than the one before (a date or
    # an id where the system prompts differ); a checkpoint PIN_BACK tokens before the point
    # where the second one parted stays while that one grows, and the third goes back to it.
    docT = " ".join("Clause %d: a parcel of zone %d pays %d lira." % (i, 3 * i + 1, 7 * i % 41) for i in range(150))
    docU = " ".join("Entry %d: the valve on pipe %d is set to %d turns." % (i, 5 * i + 2, 11 * i % 23) for i in range(260))
    docW = " ".join("Item %d: the lamp in room %d draws %d watts." % (i, 8 * i + 1, 13 * i % 47) for i in range(300))
    def sysT(k):
        return docT + "\nSession %d, opened at 09:%02d." % (k, 10 + 7 * k)
    rX = chat({"messages": [{"role": "system", "content": sysT(1)},
                            {"role": "user", "content": docU + "\n\nHow many turns is the valve of entry 3 set to? Answer with the number."}],
               "temperature": 0, "max_tokens": 8})
    kY = {"messages": [{"role": "system", "content": sysT(2)},
                       {"role": "user", "content": docW + "\n\nHow many watts does the lamp of item 5 draw? Answer with the number."}],
          "temperature": 0, "max_tokens": 8}
    rY = chat(kY)
    kY["messages"] += [rY["choices"][0]["message"],
                       {"role": "user", "content": docU + "\n\nAnd how many turns is the valve of entry 7 set to?"}]
    rY2 = chat(kY)
    rZ = chat({"messages": [{"role": "system", "content": sysT(3)},
                            {"role": "user", "content": "Which zone has clause 4? Answer with the number."}],
               "temperature": 0, "max_tokens": 8})
    cY = rY["usage"]["prompt_tokens_details"]["cached_tokens"]
    cZ = rZ["usage"]["prompt_tokens_details"]["cached_tokens"]
    case("a third new conversation goes back to a pinned checkpoint near where the second parted",
         rY2["usage"]["prompt_tokens"] > 8000 and cZ > cY + 100,
         "%d cached of %d; the second %d of %d, then %d tokens" % (cZ, rZ["usage"]["prompt_tokens"], cY,
                                                                   rY["usage"]["prompt_tokens"], rY2["usage"]["prompt_tokens"]))

    # An agent framework may go back a few turns: a request that repeats the conversation up
    # to an earlier answer and goes on from there.  The ends of the last six prompts stay
    # among the checkpoints, so it goes back to the end of that turn's prompt.
    docB = [" ".join("Turn %d row %d: the meter on line %d shows %d units." % (t, i, 4 * i + t, (17 * i + t) % 53)
                     for i in range(60)) for t in range(7)]
    kB = {"messages": [{"role": "system", "content": "Answer with one number."}], "temperature": 0, "max_tokens": 6}
    turns = []
    for t in range(7):
        kB["messages"].append({"role": "user", "content": docB[t] + "\n\nWhat does the meter of row %d show?" % t})
        rB = chat(kB)
        turns.append(rB["usage"]["prompt_tokens"])
        kB["messages"].append(rB["choices"][0]["message"])
    branch = {"messages": kB["messages"][:1 + 2 * 3] + [{"role": "user", "content": "And the meter of row 9 of turn 2?"}],
              "temperature": 0, "max_tokens": 6}
    rBr = chat(branch)
    cBr = rBr["usage"]["prompt_tokens_details"]["cached_tokens"]
    case("a request that goes back four turns takes the prompt up to there from the cache",
         cBr >= turns[2], "%d cached of %d; the prompts were %s tokens" % (cBr, rBr["usage"]["prompt_tokens"], turns))

    # A request asked again with a different end (its last message changed) parts just before
    # the end of the prompt before; the checkpoint the first such request went back to is
    # pinned, so the second goes back as far.
    docA = " ".join("Record %d: the pump in station %d moves %d litres." % (i, 9 * i + 4, 19 * i % 61) for i in range(330))
    rA = chat({"messages": [{"role": "user", "content": docA + "\n\nSummarize."}], "temperature": 0, "max_tokens": 1})
    def appended(k):
        return {"messages": [{"role": "user", "content": docA + "\n\n" + " ".join(
            "Appendix %d, row %d: the valve on pipe %d is set to %d turns." % (k, i, 7 * i + k, (13 * i + k) % 29)
            for i in range(60)) + "\n\nSummarize."}], "temperature": 0, "max_tokens": 1}
    rA1 = chat(appended(1))
    rA2 = chat(appended(2))
    cA1 = rA1["usage"]["prompt_tokens_details"]["cached_tokens"]
    cA2 = rA2["usage"]["prompt_tokens_details"]["cached_tokens"]
    case("a request whose end changed twice goes back as far the second time",
         rA["usage"]["prompt_tokens"] > 5000 and cA1 > 4000 and cA2 >= cA1,
         "%d and %d cached of %d; the first prompt %d tokens" % (cA1, cA2, rA2["usage"]["prompt_tokens"], rA["usage"]["prompt_tokens"]))

# ---- a second connection while a request runs --------------------------------------------------
import threading
docL = " ".join("Note %d: the crate on pallet %d weighs %d kilograms." % (i, 4 * i + 5, 13 * i % 29) for i in range(330))
kL = {"messages": [{"role": "system", "content": docL},
                   {"role": "user", "content": "How many kilograms does the crate of note 6 weigh? Answer with the number."}],
      "temperature": 0, "max_tokens": 12}
kS = {"messages": [{"role": "user", "content": "Say the word yes."}], "temperature": 0, "max_tokens": 4}
res = {}


def run(name, req):
    t0 = time.time()
    res[name] = (chat(req), time.time() - t0)


t0 = time.time()
th = threading.Thread(target=run, args=("long", kL))
th.start()
time.sleep(3)
# The server looks at new connections between the batches of a prompt, so an answer may wait for one
# batch, however long that one is.  So the answers are counted, not timed: five, one after the
# other, before the 50 batches of this prompt are done.  A server that answers only at the end of a
# prompt, or every ten batches, does not get there.
waits = []
while len(waits) < 5 and th.is_alive():
    h0 = time.time()
    if not alive(max(1200 * SLOW, 10 * batch)):
        break
    waits.append(time.time() - h0)
ok = len(waits) == 5 and th.is_alive()
case("health answers while a prompt is processed", ok, "five times, after " * ok + " ".join("%.2f" % w for w in waits) + " s")
if ok:
    batch = max(batch, max(waits))
ts = threading.Thread(target=run, args=("short", kS))
ts.start()
ts.join()
short_done = time.time() - t0
still = th.is_alive()
th.join()
long_done = time.time() - t0
# A request that failed leaves nothing in res, and its thread ends as well: the time alone says nothing.
# (another model's server reads one prompt to its end: the short request waits, and is answered then)
case("a short request waits for the long one" if OTHER else "a short request goes first after a while",
     "long" in res and "short" in res and (OTHER or still and short_done < long_done - 5)
     and "yes" in res["short"][0]["choices"][0]["message"]["content"].lower(),
     "short done after %.0f s, long after %.0f s" % (short_done, long_done)
     + "".join(", the %s one failed" % k for k in ("short", "long") if k not in res))
again = chat(kL)
case("and the long request gives the answer it gives alone",
     "long" in res and res["long"][0]["choices"][0]["message"]["content"] == again["choices"][0]["message"]["content"]
     and res["long"][0]["usage"]["prompt_tokens"] > 5000,
     repr(res["long"][0]["choices"][0]["message"]["content"]) + " " + str(res["long"][0]["usage"])
     if "long" in res else "the long request failed")

# ---- requests at a time ------------------------------------------------------------------------
kA = {"messages": [{"role": "user", "content": "Write a short essay about the history of bridges."}],
      "temperature": 0, "max_tokens": 120}
kB = {"messages": [{"role": "user", "content": "Yapay zekanin egitime etkileri uzerine bir deneme yaz."}],
      "temperature": 0, "max_tokens": 120}
kC = {"messages": [{"role": "user", "content": "Count from one to thirty in words."}], "temperature": 0.9, "seed": 5,
      "max_tokens": 90}
kD = {"messages": [{"role": "user", "content": "Write a Python function that says whether a number is prime."}],
      "temperature": 0, "max_tokens": 120}
kE = {"messages": [{"role": "user", "content": "Name five rivers of Europe."}], "temperature": 0, "max_tokens": 40}
every = (("A", kA), ("B", kB), ("C", kC), ("D", kD), ("E", kE))
one = {k: chat(r)["choices"][0]["message"]["content"] for k, r in every}
got = {}


def runs(name, req, streamed):
    try:
        got[name] = stream(req)[0] if streamed else chat(req)["choices"][0]["message"]["content"]
    except Exception as e:      # the case below reports it
        got[name] = "error: %r" % e


th = [threading.Thread(target=runs, args=("A", kA, True)), threading.Thread(target=runs, args=("B", kB, False))]
for t in th:
    t.start()
    time.sleep(0.2)
for t in th:
    t.join()
case("two requests at a time give the texts they give alone", got == {k: one[k] for k in "AB"},
     " | ".join("%s %s" % (k, got[k] == one[k]) for k in "AB"))
got = {}
span = {}


def timed(name, req):
    """The text of a stream, and when its first and its last piece of text came."""
    try:
        c = http.client.HTTPConnection("127.0.0.1", PORT, timeout=max(7200, 1200 * SLOW))
        c.request("POST", "/v1/chat/completions", json.dumps(dict(req, stream=True)), {"Content-Type": "application/json"})
        r, text, when = c.getresponse(), "", []
        for line in r:
            if line.startswith(b"data: {"):
                for ch in json.loads(line[6:]).get("choices", []):
                    if ch.get("delta", {}).get("content"):
                        text += ch["delta"]["content"]
                        when.append(time.monotonic())
        got[name], span[name] = text, (when[0], when[-1])
        c.close()
    except Exception as e:      # the case below reports it
        got[name] = "error: %r" % e


th = [threading.Thread(target=timed, args=(k, r)) for k, r in every[:4]]
for t in th:
    t.start()
    time.sleep(0.1)
for t in th:
    t.join()
case("four at once give the texts they give alone", got == {k: one[k] for k in "ABCD"},
     " | ".join("%s %s" % (k, got.get(k) == one[k]) for k in "ABCD"))
# With fewer at a time the last of them would write nothing before another has ended.  Texts that were not
# asked for before: one that was comes from what was kept of it, and has ended before the others begin.
got, span = {}, {}
fresh = ("Explain how a refrigerator works, step by step.", "Bir balikci ile oglunun hikayesini yaz.",
         "Describe a walk through an old harbour town.", "Deprem oncesinde evde alinacak onlemleri anlat.")
fresh = [{"messages": [{"role": "user", "content": q}], "temperature": 0, "max_tokens": 200} for q in fresh]
th = [threading.Thread(target=timed, args=pair) for pair in enumerate(fresh)]
for t in th:
    t.start()
for t in th:
    t.join()
if OTHER:
    not_here("four requests written at the same time")
else:
    case("and all four are written at the same time",
     len(span) == 4 and max(a for a, b in span.values()) < min(b for a, b in span.values()), repr(span))
# each again, alone: what was kept of the shared passes gives drafts only, which the model checks
together, got = got, {}
for name, req in enumerate(fresh):
    timed(name, req)
case("with the texts they give alone", got == together and len(span) == 4, " | ".join("%d %s" % (i, got.get(i) == together.get(i)) for i in range(4)))
got = {}
th = [threading.Thread(target=runs, args=(k, r, k != "B")) for k, r in every]
for t in th:
    t.start()
    time.sleep(0.1)
for t in th:
    t.join()
case("five at once (one waits) give the texts they give alone", got == one,
     " | ".join("%s %s" % (k, got.get(k) == one[k]) for k in "ABCDE"))
# one client leaves in the middle: the other request is not disturbed
got = {}
tb = threading.Thread(target=runs, args=("B", kB, False))
c = socket.create_connection(("127.0.0.1", PORT), timeout=30 * SLOW)
bodyA = json.dumps(dict(kA, stream=True, max_tokens=400)).encode()
c.sendall(b"POST /v1/chat/completions HTTP/1.1\r\nHost: x\r\nContent-Type: application/json\r\nContent-Length: %d\r\n\r\n"
          % len(bodyA) + bodyA)
time.sleep(0.3)
tb.start()
time.sleep(2.5)
c.close()
tb.join()
case("a client that leaves does not disturb the other request", got.get("B") == one["B"] and alive(), repr(got.get("B"))[:60])
status, out = call("POST", "/v1/chat/completions", dict(kS, max_tokens=4))
case("and the server answers afterwards", status == 200, str(status))

# ---- malformed requests ------------------------------------------------------------------------
if HOSTILE:
    post = b"POST /v1/chat/completions HTTP/1.1\r\nHost: x\r\n"

    def body(b, length=None):
        return post + b"Content-Length: %d\r\n\r\n" % (len(b) if length is None else length) + b

    hostile = [
        ("not JSON", body(b"hello"), (400,)),
        ("nothing but max_tokens", body(b'{"max_tokens":1}'), (400,)),
        ("empty body", body(b""), (400,)),
        ("no messages", body(b'{"temperature":0}'), (400,)),
        ("messages is a number", body(b'{"messages":5}'), (400,)),
        ("messages is empty", body(b'{"messages":[],"max_tokens":1}'), (400, 200)),
        ("unterminated string", body(b'{"messages":[{"role":"user","content":"abc'), (400,)),
        ("unterminated escape", body(b'{"messages":[{"role":"user","content":"abc\\'), (400,)),
        ("bad \\u escape", body(b'{"messages":[{"role":"user","content":"\\uZZ"}],"max_tokens":1}'), (400,)),
        ("raw newline in a string", body(b'{"messages":[{"role":"user","content":"a\nb"}],"max_tokens":1}'), (400,)),
        ("trailing comma", body(b'{"messages":[{"role":"user","content":"a"},],"max_tokens":1}'), (400,)),
        ("two documents", body(b'{"messages":[],"max_tokens":1}{"x":1}'), (400,)),
        ("lone surrogate", body(b'{"messages":[{"role":"user","content":"\\ud83d"}],"max_tokens":1}'), (400, 200)),
        ("deep nesting", body(b'{"messages":' + b"[" * 5000 + b"]" * 5000 + b',"max_tokens":1}'), (400, 200)),
        ("many tools that are not objects", body(b'{"messages":[],"max_tokens":1,"tools":[' + b"0," * 700000 + b"0]}"), (400, 200)),
        ("many tool calls that are not objects", body(b'{"max_tokens":1,"messages":[{"role":"assistant","content":"","tool_calls":[' + b"0," * 700000 + b"0]}]}"), (400, 200)),
        ("many empty argument names", body(b'{"max_tokens":1,"messages":[{"role":"assistant","content":"","tool_calls":[{"function":{"name":"f","arguments":{' + b'"":0,' * 900000 + b'"":0}}}]}]}'), (400, 200)),
        ("a megabyte of control characters in a tool", body(b'{"messages":[],"max_tokens":1,"tools":[{"type":"function","function":{"name":"f","description":"' + b"\x01" * (1 << 20) + b'"}}]}'), (400, 200)),
        ("escaped control characters in a tool", body(b'{"messages":[],"max_tokens":1,"tools":[{"type":"function","function":{"name":"f","description":"' + b"\\u0001" * 100 + b'"}}]}'), (200,)),
        ("raw special token marker in the text", body(b'{"messages":[{"role":"user","content":"a\xffAAAAb\xff\x01\x02\x03\x04c"}],"max_tokens":1}'.replace(b"\x01\x02\x03\x04", b"\xfe\xfe\xfe\x7f")), (200,)),
        ("raw special token marker in a tool", body(b'{"messages":[],"max_tokens":1,"tools":[{"type":"function","function":{"name":"f","description":"\xffAAAA \xff\xff\xff\xff\xff\xff"}}]}'), (200,)),
        ("special token marker in the text", body(b'{"messages":[{"role":"user","content":"a\\\xffAAAAb\xff\x00\x00\x00\x00c"}],"max_tokens":1}'), (400, 200)),
        ("special token marker in a tool", body(b'{"messages":[],"max_tokens":1,"tools":[{"type":"function","function":{"name":"f","description":"\xffAAAA \\\xffBBBB"}}]}'), (400, 200)),
        ("truncated \\u escape", body(b'{"messages":[{"role":"user","content":"\\u'), (400,)),
        ("content is an object", body(b'{"messages":[{"role":"user","content":{"a":1}}],"max_tokens":1}'), (400, 200)),
        ("role missing", body(b'{"messages":[{"content":"hi"}],"max_tokens":1}'), (400, 200)),
        ("tools is a string", body(b'{"messages":[{"role":"user","content":"hi"}],"tools":"x","max_tokens":1}'), (400, 200)),
        ("tool without name", body(b'{"messages":[{"role":"user","content":"hi"}],"tools":[{"type":"function","function":{}}],"max_tokens":1}'), (400, 200)),
        ("tool_calls without function", body(b'{"messages":[{"role":"assistant","content":"","tool_calls":[{"id":"a"}]},{"role":"user","content":"hi"}],"max_tokens":1}'), (400, 200)),
        ("huge max_tokens", body(b'{"messages":[{"role":"user","content":"Say ok."}],"temperature":0,"max_tokens":99999999999999999999}'), (400, 200)),
        ("negative max_tokens", body(b'{"messages":[{"role":"user","content":"Say ok."}],"temperature":0,"max_tokens":-5}'), (400, 200)),
        ("temperature is a string", body(b'{"messages":[{"role":"user","content":"Say ok."}],"temperature":"hot","max_tokens":2}'), (400, 200)),
        ("NUL bytes in the text", body(b'{"messages":[{"role":"user","content":"a\x00b\\u0000c"}],"max_tokens":1}'), (400, 200)),
        ("invalid UTF-8 in the text", body(b'{"messages":[{"role":"user","content":"\xff\xfe\xc0\x80"}],"max_tokens":1}'), (400, 200)),
        ("body shorter than Content-Length", body(b'{"messages":[', 5000), (400, 0), True),
        ("Content-Length negative", post + b"Content-Length: -1\r\n\r\n{}", (400, 411, 413)),
        ("Content-Length enormous", post + b"Content-Length: 99999999999999999999\r\n\r\n{}", (400, 413)),
        ("Content-Length 2 GB", post + b"Content-Length: 2147483648\r\n\r\n{}", (400, 413)),
        ("Content-Length not a number", post + b"Content-Length: abc\r\n\r\n{}", (400, 411)),
        ("no Content-Length", post + b'\r\n{"messages":[]}', (400, 411)),
        ("Content-Length inside another header name", post + b'X-Content-Length: 3\r\nContent-Length:\t31\r\n\r\n{"messages":[],"max_tokens":1}  ', (200,)),
        ("header without end", b"GET /health HTTP/1.1\r\nX: " + b"a" * 200000, (400, 431, 0), True),
        ("request line without end", b"GET /" + b"a" * 200000, (400, 414, 431, 0), True),
        ("nothing but a newline", b"\r\n\r\n", (400, 404, 0), True),
        ("binary noise", bytes(range(256)) * 64, (400, 404, 0), True),
        ("unknown method", b"BREW /health HTTP/1.1\r\n\r\n", (400, 404, 405)),
    ]
    for name, payload, accept, *shut in hostile:
        if OTHER and b'"messages":[]' in payload:       # no conversation is an error there
            accept += (400,)
        st = status_of(raw(payload, shut=bool(shut)))
        up = alive()
        case("hostile: " + name, st in accept and up, "status %d%s" % (st, "" if up else ", SERVER DOWN"))
        if not up:
            break

    # A message longer than the context, a token a word: the answer must be an error, not a crash.
    big = json.dumps({"messages": [{"role": "user", "content": "word " * (MAX_CTX + 10000)}], "max_tokens": 1}).encode()
    st = status_of(raw(body(big), timeout=600))
    up = alive()
    case("hostile: prompt longer than the context", st in (400, 413) and up, "status %d" % st)
    big = json.dumps({"messages": [{"role": "user", "content": "a" * (5 << 20)}], "max_tokens": 1}).encode()
    st = status_of(raw(body(big), timeout=600))
    case("hostile: 5 MiB of one letter", st in (400, 413) and alive(), "status %d" % st)
    st = status_of(raw(post + b"Content-Length: 20000000\r\n\r\n" + b" " * 100000, shut=True, timeout=120))
    case("hostile: body beyond the limit", st in (413, 0) and alive(), "status %d" % st)
    # A client that stops reading must not hold the server for ever, and one that leaves
    # while its prompt is processed or its answer generated must not either.
    gone = socket.create_connection(("127.0.0.1", PORT))
    LONG = "Write the numbers from 1 to 3000, one per line, without anything else."   # minutes of output
    gone.sendall(body(json.dumps({"messages": [{"role": "user", "content": LONG}], "temperature": 0}).encode()))
    time.sleep(3)
    gone.close()
    t0 = time.time()
    up = alive()
    case("hostile: client leaves a request without a stream", up and time.time() - t0 < max(8 * SLOW, 2 * batch),
         "%.1f s until the server answered again" % (time.time() - t0))
    gone = socket.create_connection(("127.0.0.1", PORT))
    gone.sendall(body(json.dumps({"messages": [{"role": "user", "content": "Summarize: " + "The quick brown fox. " * 3000}],
                                  "max_tokens": 1}).encode()))        # about five minutes of prompt
    time.sleep(3)
    gone.close()
    t0 = time.time()
    up = alive()
    case("hostile: client leaves while its prompt is processed", up and time.time() - t0 < max(8 * SLOW, 2 * batch),
         "%.1f s until the server answered again" % (time.time() - t0))
    a = chat(q)
    case("hostile: normal answer after an abandoned prompt", "ten" in a["choices"][0]["message"]["content"].lower())
    # A client that connects and says nothing, and one that leaves in the middle of an answer.
    idle = socket.create_connection(("127.0.0.1", PORT))
    part = socket.create_connection(("127.0.0.1", PORT))
    part.sendall(body(json.dumps({"messages": [{"role": "user", "content": LONG}], "stream": True}).encode()))
    part.recv(200)
    part.close()
    idle.close()
    t0 = time.time()
    up = alive()
    case("hostile: client leaves during a stream", up and time.time() - t0 < max(8 * SLOW, 2 * batch),
         "%.1f s until the server answered again" % (time.time() - t0))
    a = chat(q)
    case("hostile: normal answer afterwards", "ten" in a["choices"][0]["message"]["content"].lower())

print("T-SRV: %d failed" % len(failed))
sys.exit(1 if failed else 0)
