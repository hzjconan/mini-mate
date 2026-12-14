"""Frozen P-C output contract. No query text enters the mapping."""
import replay as r

FIELDS = {"intent": ["recall", "open"], "match": ["none", "one", "many"], "ids": []}
FORMAT = {"type": "json_schema", "json_schema": {
    "name": "decision_pc", "strict": True, "schema": {
        "type": "object", "properties": {
            key: dict(type="string", enum=values) if values else dict(type="string")
            for key, values in FIELDS.items()},
        "required": list(FIELDS), "additionalProperties": False}}}


def decide(intent, match, slots, shown):
    r.require(intent in FIELDS["intent"] and match in FIELDS["match"], "semantic label")
    action = 0 if match == "none" else 2 if (intent, match) == ("recall", "many") else 1
    r.decode(shown, action, slots)
    r.require(min(2, len(slots)) == FIELDS["match"].index(match), "inconsistent count")
    return action
