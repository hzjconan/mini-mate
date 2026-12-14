"""Numeric token accounting only. Never retain reasoning or generated text."""
from replay import require


def metrics(usage, enabled):
    total, prompt, output = (usage[k] for k in ("total_tokens", "prompt_tokens", "completion_tokens"))
    reasoning = (usage.get("completion_tokens_details") or {}).get("reasoning_tokens")
    if not enabled and reasoning is None:
        reasoning = 0
    require(all(type(n) is int and n >= 0 for n in (total, prompt, output))
            and total == prompt + output, "usage")
    require(reasoning is None or (type(reasoning) is int and 0 <= reasoning <= output), "reasoning")
    return dict(tokens=total, prompt=prompt, completion=output, reasoning=reasoning)
