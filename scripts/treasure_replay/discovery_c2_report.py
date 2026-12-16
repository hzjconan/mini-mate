"""Offline verification and paired metrics for C versus C2."""
import itertools
import json
from collections import Counter
from hashlib import sha256

import discovery_bc_report as bc
import discovery_c2_input as d
from discovery_bc_report import check

ARMS = ('C', 'C2')


def validate(rows, events):
    check(len(rows) == 240 and len(events) == 480)
    # The new C occupies the old C positions. Reuse all checks on the numeric
    # archive, mapping only verified C2 positions to the previous B slots.
    translated, log = [], []
    for i, (row, (r,n,a)) in enumerate(zip(rows,d.jobs()),1):
        check((row['t'],row['id'],row['arm']) == (r,n,a))
        check(events[2*i-2:2*i] == [f'{i} {r} {n} {a} begin', f'{i} done'])
        slot = 'B' if a == 'C2' else 'C'
        translated.append(dict(row,arm=slot))
        log.extend([f'{i} {r} {n} {slot} begin', f'{i} done'])
    bc.validate(translated, log)


def read():
    for manifest in ('frozen.sha256', 'archive.sha256'):
        for line in (d.ROOT/manifest).read_text().splitlines():
            h, name = line.split()
            path = (d.ROOT.parent/name).resolve()
            check(d.ROOT.parent in path.parents and sha256(path.read_bytes()).hexdigest()==h)
    check(d.inputs() == (d.ROOT/'inputs.txt').read_text().splitlines())
    rows = [d.decode(line) for line in (d.ROOT/'results.jsonl').read_text().splitlines()]
    validate(rows, (d.ROOT/'events.txt').read_text().splitlines())
    return rows


def differences(rows, cutoff):
    index = {(x['t'],x['id'],x['arm']):x for x in rows}
    return {name:{a:[(r,n) for r,n in itertools.product((1,2), sorted(group))
                      if bc.hit(index[r,n,a],cutoff) and not bc.hit(index[r,n,b],cutoff)]
                  for a,b in [ARMS, ARMS[::-1]]}
            for name,group in bc.GROUPS.items()}


def render(rows):
    lines = []
    def show(tag, value):
        lines.append(tag+' '+json.dumps(value,sort_keys=True,separators=(',',':')))

    for label in ('previous-C', *ARMS):
        g = bc.arm_rows(bc.read(),'C') if label=='previous-C' else bc.arm_rows(rows,label)
        show(label+' gate40',bc.gates(g,40))
        for r in (1,2,0):
            show(label+' memory'+str(r),bc.memory([x for x in g if r==0 or x['t']==r]))
        show(label+' stability',bc.stability(g))
        show(label+' ranges',bc.ranges(g))
        show(label+' by-group40',{name:sum(bc.hit(x,40) for x in g if x['id'] in ids)
                                  for name,ids in d.m.GROUPS.items()})
        show(label+' scores',{name:sorted(Counter(x['score'] for x in g
                                       if x['id'] in ids and x['valid']).items())
                              for name,ids in bc.GROUPS.items()})
        show(label+' boundary-scores',{n:[x['score'] for x in g if x['id']==n]
                                       for n in range(13,25)})
        thresholds={}
        for k in sorted({10,75,*d.old.THRESHOLDS}):
            result = bc.gates(g,k)
            thresholds[k]=[result['counts'],sum(result['counts']),len(result['flips'])]
        show(label+' thresholds',thresholds)
    show('only-at-40',differences(rows,40))
    return '\n'.join(lines)+'\n'


if __name__=='__main__':
    print(render(read()),end='')

