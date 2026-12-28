#!/usr/bin/env python3
"""How well decisions from the probabilities of the options come out on a labelled set
(docs/usage.md, Decisions), from a running server:

    decide_eval.py <http://host:port> [<file, default data/decide-invented.json>]

For the messages of the file (does it ask for something: yes or no) and for its pairs
(do the two ask for the same work), each asked as a noul:

  - how many the most likely option has right, and how many a threshold on the margin
    (the logit of yes less that of no) has right: the threshold is chosen on every second
    text and counted on the others, and the other way round;
  - how well the margin ranks: of all pairs of one yes and one no, how many have the
    larger margin at the yes;
  - for the pairs, each asked in both orders of its two texts: how many answers change,
    and what the mean of the two margins has right;
  - how much the order of the options moves the answer: the same questions as a choice
    with the options in both orders, and how many answers change.

The numbers are for the set that was asked, and no more: data/decide-invented.json is
invented, and what holds on it need not hold on real texts.
"""
import json
import os
import sys
import time
import urllib.request

if len(sys.argv) < 2:
    sys.exit(__doc__)
base = sys.argv[1].rstrip("/")
path = sys.argv[2] if len(sys.argv) > 2 else os.path.join(os.path.dirname(__file__), "..", "data", "decide-invented.json")
data = json.load(open(path))
asked, seconds, read, cached = 0, 0.0, 0, 0


def ask(state, question):
    global asked, seconds, read, cached
    body = json.dumps({"state": state, "questions": {"q": question}}).encode()
    t0 = time.time()
    with urllib.request.urlopen(urllib.request.Request(base + "/v1/systemone", body,
                                                       {"Content-Type": "application/json"}), timeout=600) as r:
        out = json.loads(r.read())
    asked += 1
    seconds += time.time() - t0
    read += out["usage"]["input_tokens"]
    cached += out["usage"]["cached_tokens"]
    return out["answers"]["q"]


def right(margins, labels, threshold=0.0):
    return sum((m >= threshold) == (y == "yes") for m, y in zip(margins, labels))


def threshold_of(margins, labels):
    """The threshold with the most right, in the middle of the widest gap that has that many."""
    points = sorted(set(margins))
    cuts = [points[0] - 1] + [(a + b) / 2 for a, b in zip(points, points[1:])] + [points[-1] + 1]
    best = max(right(margins, labels, c) for c in cuts)
    good = [c for c in cuts if right(margins, labels, c) == best]
    return good[len(good) // 2]


def ranked(margins, labels):
    yes = [m for m, y in zip(margins, labels) if y == "yes"]
    no = [m for m, y in zip(margins, labels) if y == "no"]
    return sum(a > b for a in yes for b in no), len(yes) * len(no)


def report(name, margins, labels):
    n = len(labels)
    print(f"{name}: {n} texts, {labels.count('yes')} of them yes")
    print(f"  the most likely option: {right(margins, labels)} of {n} right")
    half = [(margins[i::2], labels[i::2]) for i in (0, 1)]
    with_threshold, said = 0, []
    for (m_fit, y_fit), (m_test, y_test) in (half, half[::-1]):
        t = threshold_of(m_fit, y_fit)
        said.append(f"{t:.2f}")
        with_threshold += right(m_test, y_test, t)
    print(f"  a threshold chosen on the other half ({', '.join(said)}): {with_threshold} of {n} right")
    good, of = ranked(margins, labels)
    print(f"  ranking: {good} of {of} pairs of a yes and a no have the larger margin at the yes")
    wrong = sorted((m, y) for m, y in zip(margins, labels) if (m >= 0) != (y == "yes"))
    if wrong:
        print("  margins of the wrong ones: " + ", ".join(f"{m:.2f} ({y})" for m, y in wrong))


def order(name, states, question, options):
    """The same choice with its two options in both orders."""
    first, second = (ask_all(states, dict(question, criteria=dict(o))) for o in (options, options[::-1]))
    changed = sum(a["choice"] != b["choice"] for a, b in zip(first, second))
    yes = options[0][0]
    shift = [(a["logits"][yes] - a["logits"][options[1][0]]) - (b["logits"][yes] - b["logits"][options[1][0]])
             for a, b in zip(first, second)]
    print(f"{name}, as a choice with the options in both orders: {changed} of {len(states)} answers change; "
          f"the margin of the option named first is {sum(shift) / len(shift):+.2f} larger on average "
          f"(from {min(shift):+.2f} to {max(shift):+.2f})")


def ask_all(states, question):
    return [ask(s, question) for s in states]


m = data["messages"]
noul = {"type": "noul", "instructions": m["question"]}
texts, labels = [i["text"] for i in m["items"]], [i["label"] for i in m["items"]]
report("messages", [a["margin"] for a in ask_all(texts, noul)], labels)
order("messages", texts, {"type": "choice", "instructions": m["question"]}, [("evet", ""), ("hayır", "")])

p = data["pairs"]
noul = {"type": "noul", "instructions": p["question"]}
labels = [i["label"] for i in p["items"]]
ab = [f"Talep 1: {i['a']}\nTalep 2: {i['b']}" for i in p["items"]]
ba = [f"Talep 1: {i['b']}\nTalep 2: {i['a']}" for i in p["items"]]
one, other = [a["margin"] for a in ask_all(ab, noul)], [a["margin"] for a in ask_all(ba, noul)]
report("pairs, as written", one, labels)
report("pairs, the two texts the other way round", other, labels)
print(f"pairs: {sum((a >= 0) != (b >= 0) for a, b in zip(one, other))} of {len(labels)} answers change with the "
      f"order of the two texts")
report("pairs, the mean of the two margins", [(a + b) / 2 for a, b in zip(one, other)], labels)
order("pairs", ab, {"type": "choice", "instructions": p["question"]}, [("aynı", ""), ("farklı", "")])
print(f"{asked} questions in {seconds:.1f} s, {seconds / asked:.2f} s each; {read} tokens of prompts, "
      f"{cached} of them not read again")
