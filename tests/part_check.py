#!/usr/bin/env python3
"""T-PART: the state a batch keeps behind a prompt is the state the prompt's tokens leave.

    part_check.py <port> <inferasm built with PT_CHECK> <inferasm> <split 1> <split 2> [-M <draft head>] [-F <draft ids>]

A short answer that is expected is verified in the last batch of its prompt (src/zzwith.s).
When the guess is wrong, the prompt's tokens are committed and the answer is read behind
them: a batch of more than 16 tokens keeps the state behind the prompt's last token for
that (src/zzpart.s), a smaller one has the state behind every token.  The program this
check runs is the engine with one more routine (pt_check in src/zzwith.s, `make
build/part/inferasm`): after such a commit it goes back to the checkpoint before the
batch, reads the same tokens in batches of their own, compares the two states byte for
byte and ends when they differ; else it writes

    inferasm: part <tokens committed> of <tokens of the batch> at <position of the batch>

So the oracle is the engine's batch without drafts, which T-BATCH ties to single passes.

The requests ask for a decision as a JSON object.  Three texts that get one answer and
then one that gets the other, again and again: the fourth is a guess that is wrong.  A
filler in front of the fourth makes its prompt longer token by token, so that the tokens
of the prompt in the last batch (K) are what the check wants: with the drafts 16 tokens
or fewer; 17 and more with K below 9, where the PLE history behind the prompt begins with
columns of before the batch; K of 9, of 10, of two and three groups of the delta rule's
job (18, 27, 28), 64, 100, and the most the batch has room for.  A second part asks with
longer values (answers of 11 to 16 tokens), so that more drafts stand behind fewer tokens
of the prompt; a third with a longer system message, so that the prompts go on from a
place that is no multiple of a batch and pf_feed cuts their batches itself.  The check needs: no difference; the server alive at the end; commits of
each kind above among the lines.

The program with the comparison goes on from the state the second reading left, so its
answers say nothing of the state the commit left.  The engine itself, which has no such
routine, therefore gets the same requests, with -s 3 and with -s 0: its answers must be
the same with both, and those of the program with the comparison; and with -s 3 its
drafts, made and accepted, must be those of that program request by request, so that it
committed the same parts.  About seven minutes.
"""
import json
import os
import re
import subprocess
import sys
import time
import urllib.request

BATCH = int(os.environ.get("BATCH") or 128)      # tokens a batch of this build has at most (Makefile)
SLOW = float(os.environ.get("CHECK_SLOW", "1"))  # the limits of time, for an emulated engine
port, exe, engine, files, head = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4:6], sys.argv[6:]
here = os.path.dirname(os.path.abspath(__file__))
logname = os.path.join(here, "..", "build", "check-part.log")
ASK = ["Haritadaki sınır yanlış çizilmiş, düzeltebilir misiniz?", "Raporu bugün gönderir misin?", "VPN hesabımı açar mısınız?",
       "Sunucu yanıt vermiyor, bakabilir misiniz?", "Toplantı notlarını paylaşır mısın?", "Lisansımızı yeniler misiniz?"]
NOT = "Herkese iyi haftalar dilerim."
BEFORE = ("Geçen haftaki dağıtımdan sonra izleme panolarına baktım, yanıt süreleri önceki sürüme göre biraz daha düşük görünüyor. "
          "Raporun ikinci bölümündeki grafiklerde eksen adları Türkçeleştirildi. Depodaki eski dallar temizlendi. ")
UNIT = " ve"
UNITS = [" da", " ile", " bu"]     # one token each, as UNIT: another one for each of the longest prompts, so that none goes on from a checkpoint of the one before
VALUES = {"short": '["evet", "hayır"]',
          "long": '["evet, bir iş isteniyor", "hayır, bir iş istenmiyor"]',
          "cut": '["evet", "hayır"]'}
RULES = ("Selamlama, teşekkür, bilgi verme ve genel duyurular istek sayılmaz. Birden çok cümle varsa hepsine birlikte bakılır; içlerinden biri "
         "bile bir iş istiyorsa yanıt evettir. Soru biçiminde yazılan ricalar da istektir. Alıcının yapacağı bir şey yoksa yanıt hayırdır. ") * 4


def post(body):
    req = urllib.request.Request("http://127.0.0.1:%s/v1/chat/completions" % port, json.dumps(body).encode(), {"Content-Type": "application/json"})
    return json.load(urllib.request.urlopen(req, timeout=600 * SLOW))


def decide(kind, text):
    """-> the answer and the number of its tokens."""
    d = post({"messages": [
        {"role": "system", "content": "Verilen metinde alıcıdan bir iş veya yardım isteniyor mu? "
                                      'Yanıtın yalnız {"karar": "..."} biçiminde JSON; değer şunlardan biri: ' + VALUES[kind]
                                      + (" " + RULES if kind == "cut" else "")},
        {"role": "user", "content": json.dumps({"metin": text}, ensure_ascii=False)}],
        "temperature": 0, "max_tokens": 60, "enable_thinking": False, "response_format": {"type": "json_object"}})
    return d["choices"][0]["message"]["content"], d["usage"]["completion_tokens"]


def log_text():
    with open(logname, errors="replace") as f:
        return f.read()


def last_prompt(n):
    """The tokens of the n-th request's prompt and how many of them were cached.  The server writes
    that line when it has sent the answer, so it may not be there yet when the answer has come."""
    for _ in range(int(100 * SLOW)):
        lines = re.findall(r"prompt (\d+) tokens \((\d+) cached of \d+ shared\)", log_text())
        if len(lines) >= n:
            return int(lines[n - 1][0]), int(lines[n - 1][1])
        time.sleep(0.1)
    raise SystemExit("no line of request %d in build/check-part.log" % n)


def drafts_of(text):
    """Per request: the drafts accepted and made, from the server's lines."""
    lines = [(int(a), int(m)) for a, m in re.findall(r"drafts accepted so far: (\d+) of (\d+)", text)]
    return [(a - pa, m - pm) for (a, m), (pa, pm) in zip(lines, [(0, 0)] + lines)]


def batches(n, cached, drafts):
    """-> the tokens of a prompt of n tokens in its last batch, and how many batches pf_feed runs before it itself, with room for the drafts behind them: gen_feed
    reads at most BATCH at a time and not past a multiple of 256 (src/gen.s); batches of BATCH wherever they end
    are read when that saves a pass (pf_fit in src/zzwith.s)."""
    pos, before = cached, 0
    while n - pos > min(BATCH, 256 - pos % 256):
        pos += min(BATCH, 256 - pos % 256)
        before += 1
    fed, cut, whole = n - pos, (n - cached - 1) % BATCH + 1, (n - cached - 1) // BATCH
    return (cut, whole) if cut + drafts <= BATCH and (fed + drafts > BATCH or whole < before) else (fed, 0)


def last_batch(n, cached, drafts):
    return batches(n, cached, drafts)[0]


class Server:
    def __init__(self, program, option):
        self.log = open(logname, "wb")
        self.p = subprocess.Popen([program, "-s", option] + head + ["serve", port] + files, stdout=self.log, stderr=self.log)
        until = time.time() + 120 * SLOW
        while time.time() < until:
            if self.p.poll() is not None:
                raise SystemExit("the server did not start, see build/check-part.log")
            try:
                urllib.request.urlopen("http://127.0.0.1:%s/health" % port, timeout=2 * SLOW).read()
                return
            except OSError:
                time.sleep(1)
        self.stop()
        raise SystemExit("the server did not answer /health within %d s" % (120 * SLOW))

    def stop(self):
        time.sleep(SLOW)                # (the line of the last request)
        alive = self.p.poll() is None
        self.p.terminate()
        self.p.wait()
        self.log.close()
        return alive


def guided():
    """The requests of the server with drafts, chosen as it goes -> [(kind, text, answer)], and the tokens of the
    usual answer of each kind."""
    sent, usual_tokens = [], {}

    def one(kind, text):
        answer, tokens = decide(kind, text)
        sent.append((kind, text, answer))
        return answer, tokens, last_prompt(len(sent))

    def usual(kind, k):
        """Three texts that get the usual answer -> the tokens of that answer."""
        return [one(kind, BEFORE + ASK[(k + i) % len(ASK)])[1] for i in range(3)][-1]

    def fill(j, unit=UNIT):
        return BEFORE + unit * j + " " + NOT

    for kind in ("short", "long", "cut"):
        usual_tokens[kind] = usual(kind, 0)
        drafts = usual_tokens[kind] - 1         # (the token that closes the object is guessed, but no draft of the batch)
        _, _, (n0, _) = one(kind, fill(0))
        usual(kind, 3)
        _, _, (n8, cached) = one(kind, fill(8))
        if n8 - n0 != 8:
            raise SystemExit("T-PART: eight times %r are %d tokens, not 8: choose another filler" % (UNIT, n8 - n0))
        if kind == "cut":
            # the system message ends behind 256 tokens and at no multiple of it, and the sequence is kept there, as for the
            # requests of a service: one batch and two that pf_feed runs itself, over a multiple of 256, before the last one
            if cached < 256 or cached % BATCH == 0:
                raise SystemExit("T-PART: the prompts with the longer system message go on from %d tokens: choose another text" % cached)
            for k, whole in enumerate((1, 1, 2)):
                fits = [j for j in range(1, 400 * BATCH // 128) if batches(n0 + j, cached, drafts)[1] == whole]
                if not fits:
                    raise SystemExit("T-PART: no prompt from %d tokens on has %d batches of its own cut: choose another text" % (cached, whole))
                usual(kind, k)
                j = fits[-1 if k == 1 else 0]
                _, _, (n, went) = one(kind, fill(j, UNITS[k]))
                if (n, went) != (n0 + j, cached):
                    raise SystemExit("T-PART: a prompt of %d tokens from %d on where %d from %d were expected" % (n, went, n0 + j, cached))
            continue
        if kind == "short":
            want = [16 - drafts, 3, 17 - drafts, 9, 10, 18, 27, 28, 64, 100, BATCH - drafts]
        else:
            if not 11 <= drafts + 1 <= 16:
                raise SystemExit("T-PART: the longer answer has %d tokens, not 11 to 16: choose other values" % (drafts + 1))
            want = [17 - drafts, 18 - drafts, 8, 9]
        for k, target in enumerate(want):
            if not 1 <= target <= BATCH:
                continue
            # (where the last batch begins depends on the checkpoint the prompt starts from, which the
            # requests before it left: that of the request before is assumed, and one that was another is tried again)
            for attempt in range(3):
                j = next(j for j in range(1, 400) if last_batch(n0 + j, cached, drafts) == target)
                usual(kind, k + attempt)
                _, _, (n, cached) = one(kind, fill(j))
                if n != n0 + j:
                    raise SystemExit("T-PART: a prompt of %d tokens where %d were expected" % (n, n0 + j))
                if last_batch(n, cached, drafts) == target:
                    break
    return sent, usual_tokens


failed = 0
s = Server(exe, "3")
try:
    sent, usual_tokens = guided()
finally:
    alive = s.stop()
text = log_text()
parts = [tuple(map(int, m)) for m in re.findall(r"inferasm: part (\d+) of (\d+) at (\d+)", text)]
differ = [l for l in text.splitlines() if "T-PART" in l]


def need(ok, what, shown=""):
    global failed
    print(("PASS " if ok else "FAIL ") + what + (": %s" % (shown,) if shown != "" else ""), flush=True)
    failed += not ok


need(alive and not differ, "the server ran to the end and found no state that differs", differ[:3] if differ else "")
need(len(parts) >= 12, "%d commits of a part of a batch were compared (taken, of, at)" % len(parts), parts)
small = [p for p in parts if p[1] <= 16]
need(small, "among them batches of up to 16 tokens", small)
kept = [p for p in small if p[0] > p[1] - (usual_tokens["short"] - 1)]         # (the batch is the prompt's tokens and the drafts)
need(kept, "and one of those with drafts that were right committed with the prompt", kept)
few = sorted({p[0] for p in parts if p[1] > 16 and p[0] < 9})
need(len(few) >= 3 and min(few) <= 6, "larger batches with fewer than 9 tokens of prompt (the history begins before the batch), three kinds, one with 6 or fewer", few)
need([p for p in parts if p[1] > 16 and p[0] == 9] and [p for p in parts if p[1] > 16 and p[0] == 10], "with 9 and with 10 tokens of prompt")
for k in (18, 27, 28, 64, 100):
    need([p for p in parts if p[1] > 16 and p[0] == k], "with %d tokens of prompt" % k)
own = [p for p in parts if p[2] % BATCH and p[2] > 256 + BATCH]
need(len(own) >= 3, "behind batches that pf_feed cut itself, three or more", own)
need([p for p in parts if p[1] == BATCH], "and a batch of %d tokens" % BATCH, [p for p in parts if p[1] >= BATCH - 8])
answers, drafted = {}, {"check": drafts_of(text)}
for option in ("3", "0"):
    s = Server(engine, option)
    try:
        answers[option] = [decide(kind, t)[0] for kind, t, _ in sent]
    finally:
        alive = s.stop()
    drafted[option] = drafts_of(log_text())
    need(alive, "the engine with -s %s answered the same %d requests" % (option, len(sent)))
odd = [(k, a, b) for k, (a, b) in enumerate(zip(drafted["check"], drafted["3"])) if a != b]
need(len(drafted["3"]) == len(drafted["check"]) == len(sent) and not odd,
     "request by request the engine made and accepted the drafts of the program with the comparison (%d and %d in all): the same batches"
     % (sum(a for a, _ in drafted["3"]), sum(m for _, m in drafted["3"])), odd[:3] or "")
wrong = [(a, b, c) for (_, _, a), b, c in zip(sent, answers["3"], answers["0"]) if not a == b == c]
need(not wrong, "the answers of the engine are those of its -s 0, and those of the program with the comparison", wrong[:3] or "")
need(len({a for _, _, a in sent}) >= 4, "four answers or more occur", sorted({a for _, _, a in sent}))
print("T-PART: %d failed" % failed)
sys.exit(1 if failed else 0)
