"""Offline scope audit. The old synthetic labels are for measurement only."""
from collections import defaultdict
import json

import discovery_c2_report as c2
from discovery_bc_report import GROUPS, arm_rows, hit
from m3_input import old

LABELLED = frozenset(range(1, 13)) | frozenset(range(33, 41))


def required(n):
    if n not in LABELLED:
        raise ValueError('no frozen work spans')
    _, body, answer, _ = old.CASES[n-1]['expected']
    return set(body) | ({answer} if answer else set())


def outcome(n, width):
    """Missing a work turn, adding another turn, adding a labelled personal fact."""
    count = len(old.CASES[n-1]['turns'])
    selected = set(range(1 if width is None else max(1, count-width+1), count+1))
    necessary = required(n)
    return bool(necessary-selected), bool(selected-necessary), n in range(33, 41) and 1 in selected


def audit(rows):
    reached = [x for x in rows if x['valid'] and hit(x, 40)]
    marked = [x for x in reached if x['id'] in LABELLED]
    buckets = defaultdict(set)
    for x in marked:
        n = x['id']
        buckets[x['score'],len(old.CASES[n-1]['turns'])].add(n)
    result = {name:sum(x['id'] in group for x in reached) for name,group in GROUPS.items()}
    result['restricted'] = sorted(x['id'] for x in reached if x['id'] in GROUPS['blocked'])
    result['labelled'] = len(marked)
    result['ambiguous'] = sorted(sorted(ids) for ids in buckets.values()
                                 if len({tuple(sorted(required(n))) for n in ids}) > 1)
    for name,width in [('all',None),('last_1',1),('last_2',2)]:
        outcomes = [outcome(x['id'],width) for x in marked]
        result[name] = dict(exact=sum(not m and not e for m,e,_ in outcomes),
                            missing=sum(m for m,_,_ in outcomes),
                            extra=sum(e for _,e,_ in outcomes),
                            ordinary_fact=sum(f for _,_,f in outcomes))
    return result


def main():
    rows = c2.read()  # Recheck both experiment manifests, request hashes and event order.
    for arm in c2.ARMS:
        current = arm_rows(rows,arm)
        for round_id in (1,2,0):
            part = [x for x in current if not round_id or x['t']==round_id]
            print(arm,round_id,json.dumps(audit(part),sort_keys=True,separators=(',',':')))


if __name__=='__main__':
    main()
