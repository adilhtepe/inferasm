"""What docs/usage.md says of a decision, for T-DECIDE and T-DNDECIDE: the two texts of the
prompt of a question, and what follows from the logits of its options."""
import json
import math

SYMBOLS = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789"
HEAD = ("You decide a question about a text. The user gives the text. Answer with the symbol of the "
        "option that fits, one character, and with nothing else.\n\nQuestion: ")


def options_of(question):
    kind, criteria = question["type"], question.get("criteria")
    if kind == "noul":
        described = criteria if isinstance(criteria, dict) else {}
        return [("no", described.get("no", "The answer is no.")), ("yes", described.get("yes", "The answer is yes."))]
    if isinstance(criteria, list):
        return [(str(i), d) for i, d in enumerate(criteria)]
    return list(criteria.items())


def asked(question):
    """The text of the system turn."""
    lines = "".join(f"{symbol} = {name}" + (f": {described}" if described else "") + "\n"
                    for symbol, (name, described) in zip(SYMBOLS, options_of(question)))
    return HEAD + question.get("instructions", "") + "\nOptions:\n" + lines


def about(state):
    """The text of the user turn."""
    return state if isinstance(state, str) else json.dumps(state, ensure_ascii=False)


def near(a, b, tolerance):
    return abs(a - b) <= tolerance


def follows(question, got, logits, exact=5.5e-7, tolerance=1.5e-6):
    """What is wrong with an answer, given the logits of its options (float32 as float).  exact: how
    far its own logits may be from them, tolerance: how far what follows from them."""
    kind = question["type"]
    criteria = question.get("criteria")
    names = (["no", "yes"] if kind == "noul" else [str(i) for i in range(len(criteria))]
             if isinstance(criteria, list) else list(criteria))
    wrong = []
    if list(got["logits"]) != names:
        return [f"the options are {list(got['logits'])}"]
    for n, x in zip(names, logits):
        if not near(got["logits"][n], x, exact):
            wrong.append(f"logit of {n}: {got['logits'][n]} for {x!r}")
    most = max(logits)
    parts = [math.exp(x - most) for x in logits]
    p = [x / sum(parts) for x in parts]
    logp = [x - most - math.log(sum(parts)) for x in logits]
    for n, x in zip(names, logp):
        if not near(got["logprobs"][n], x, tolerance):
            wrong.append(f"logprob of {n}: {got['logprobs'][n]} for {x}")
    best = logits.index(most)
    threshold = question.get("threshold")
    if kind == "noul":
        margin = logits[1] - logits[0]
        chosen = best if threshold is None else int(margin >= threshold)
        if not near(got["noul"], p[1], tolerance) or not near(got["margin"], margin, tolerance) or got["chosen"] != names[chosen]:
            wrong.append(f"noul {got['noul']} for {p[1]}, margin {got['margin']} for {margin}, {got['chosen']}")
        return wrong
    for n, x in zip(names, p):
        if not near(got["probabilities"][n], x, tolerance):
            wrong.append(f"probability of {n}: {got['probabilities'][n]} for {x}")
    if not near(got["confidence"], (len(p) * max(p) - 1) / (len(p) - 1), tolerance):
        wrong.append(f"confidence {got['confidence']}")
    if kind == "score":
        if not near(got["score"], sum(i * x for i, x in enumerate(p)), tolerance):
            wrong.append(f"score {got['score']}")
        return wrong
    chosen = best
    if threshold is not None:
        target = names.index(question["target"])
        second = max((i for i in range(len(names)) if i != target), key=lambda i: (logits[i], -i))
        chosen = target if logits[target] - logits[second] >= threshold else second
        if not near(got["margin"], logits[target] - logits[second], tolerance):
            wrong.append(f"margin {got['margin']}")
    if got["choice"] != names[best] or got["chosen"] != names[chosen]:
        wrong.append(f"choice {got['choice']}, chosen {got['chosen']}")
    return wrong
