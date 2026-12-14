"""Adapter for a fresh run. Caller supplies an authorized, streaming text transport."""
from time import monotonic
from answer_dev import PLAN, SYSTEM, cases, order
from answer_metrics import measure


def run_round(turn, stream):
    """stream(messages, **options) yields parsed completion chunks, excluding [DONE].

    No retries. On failure stop, keep earlier rows and the original denominator.
    """
    if turn not in PLAN["rounds"]:
        raise ValueError("round")
    items = cases()
    for i in order(turn):
        messages = [{"role": "system", "content": SYSTEM},
                    {"role": "user", "content": items[i][2]}]
        text = ""
        first = sentence = usage = finish = None
        start = monotonic()
        for chunk in stream(messages, stream=True, stream_options={"include_usage": True},
                            enable_thinking=PLAN["thinking"], max_tokens=PLAN["max_tokens"],
                            timeout=PLAN["timeout_seconds"]):
            usage = chunk.get("usage") or usage
            for choice in chunk.get("choices", []):
                finish = choice.get("finish_reason") or finish
                text += choice.get("delta", {}).get("content") or ""
            elapsed = round(1000 * (monotonic() - start))
            if first is None and text.strip():
                first = elapsed
            if sentence is None and any(m in text for m in "。？！?!"):
                sentence = elapsed
        if not text.strip() or not usage or finish != "stop":
            raise ValueError(f"incomplete response at case {i}")
        result = measure(items[i], text)
        yield dict(id=i, round=turn, http=200, first=first, sentence=sentence,
                   tokens=usage["total_tokens"], prompt=usage["prompt_tokens"],
                   ms=round(1000 * (monotonic() - start)), **result)
