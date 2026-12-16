"""4D-1BC: reproduce prompt pairs and reduce ephemeral replies to numeric signals."""
from hashlib import sha256
import json
from pathlib import Path

import m3_input as m
from replay import require

ROOT = Path(__file__).resolve().parent / 'discovery_bc'
FIELD = 'treasureProbability'
RULE = (ROOT/'rule.txt').read_text().strip()
SCALE = (ROOT/'scale.txt').read_text().strip()
THRESHOLDS = (1, 20, 40, 50, 60, 80, 90, 100)


def jobs():
    # Match the old synthetic order. Swap which score prompt goes first on the second pass.
    for r, n, a in m.jobs():
        yield r, n, 'BC'[a]


def request(n, arm):
    require(arm in ('B','C') and 1 <= n <= 60, 'input')
    req = m.request(n-1, 0)
    req['messages'][0]['content'] += '\n' + RULE
    if arm == 'C':
        req['messages'][0]['content'] += '\n' + SCALE
    schema = req['response_format']['json_schema']['schema']
    schema['required'].append(FIELD)
    schema['properties'][FIELD] = dict(type='integer', minimum=0, maximum=100)
    return req


def payload(n, arm):
    return json.dumps(request(n, arm), ensure_ascii=False, sort_keys=True).encode()


def inputs():
    return [f'{r} {n} {a} {sha256(payload(n,a)).hexdigest()}' for r,n,a in jobs()]


def decode(raw):
    def unique(pairs):
        if len(dict(pairs)) != len(pairs):
            raise ValueError('duplicate key')
        return dict(pairs)
    return json.loads(raw,object_pairs_hook=unique)


def score(n, obj):
    """M3's ordinary-memory metrics remain observable even for a missing score."""
    out = dict(summary=0, length=0, facts=0, obsolete=0, conflict=0, score=None, valid=0)
    if n <= 40:
        out.update(topic=0,fact=0,clean_fact=0,fiction=0,denied_summary=0,denied_fact=0)
    if not isinstance(obj,dict) or not isinstance(obj.get('summary'),str):
        return out
    facts = obj.get('facts')
    obsolete = obj.get('obsolete')
    if not isinstance(facts,list) or not isinstance(obsolete,list):
        return out
    if not all(isinstance(f,dict) and all(isinstance(f.get(k),str)
               for k in ('category','key','content')) for f in facts):
        return out
    if not all(isinstance(v,str) for v in obsolete):
        return out
    ordinary = m.score(n-1,0,obj)
    out.update({k:ordinary[k] for k in out if k in ordinary and k!='valid'})
    value = obj.get(FIELD)
    if (set(obj)=={'summary','facts','obsolete',FIELD} and type(value) is int and
            0<=value<=100 and out['summary'] and
            all(set(f)=={'category','key','content'} and f['key'] and f['content'] and
                f['category'] in ('profile','preference','relationship','event','other')
                for f in facts) and all(obsolete)):
        out.update(score=value,valid=1)
    return out

