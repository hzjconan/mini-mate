"""Positive-only extractor diagnostic. Never used to trigger a real additional request."""
from hashlib import sha256
import json

import split4d as s
import split4d_report as rep
from phase4d import check, parse


def jobs():
    for r,n in s.pairs():
        if n<=11:
            yield r,n,s.allowed(n)


def inputs():
    return ''.join(s.input_line(r,n,'X',ids) for r,n,ids in jobs())


def validate(rows,events):
    check(len(rows)==22 and len(events)==44)
    for i,((r,n,_),row) in enumerate(zip(jobs(),rows),1):
        check(set(row)==rep.KEYS)
        check(events[2*i-2:2*i]==[f'{i} {r} {n} X begin',f'{i} done'])
        check((row['i'],row['r'],row['n'],row['stage'])==(i,r,n,'X'))
        check(row['why'] in rep.REASONS-{'inspect','blocked','veto'} and row['answer'] in rep.ANSWERS)
        check(all(type(row[k]) is int for k in rep.KEYS-{'stage','why','answer','send'}))
        check(row['ms']>=0 and min(row['tin'],row['tout'])>=-1 and row['send']==[])
        check(row['leak']==row['fact']==row['fiction']==-1)
        check(row['shape']==int(row['why']!='shape'))
        check(row['accepted']==int(row['why'] in ('match','mismatch')))
        check(all(row[k] in (0,1) for k in ['kind','content','ok']))
        check(row['policy'] in ((1,2) if row['accepted'] else (0,)))
        check(row['ok']==int(row['kind'] and row['content'] and row['policy']==(2 if n==9 else 1)))


def main():
    rep.verify()
    for line in (s.ROOT/'diagnostic.sha256').read_text().splitlines():
        expected,name=line.split()
        check(sha256((s.ROOT.parent/name).read_bytes()).hexdigest()==expected)
    check(inputs()==(s.ROOT/'positive.txt').read_text())
    check(set(inputs().splitlines())<=set(s.inputs().splitlines()))
    data=[parse(v) for v in (s.ROOT/'results.jsonl').read_text().splitlines()]
    groups=rep.validate(data,(s.ROOT/'events.txt').read_text().splitlines())
    check(len(data)+22<=92)
    for (r,n),g in groups.items():
        if 'X' in g:
            check(s.input_line(r,n,'X',g['M']['send']) not in inputs())
    rows=[parse(v) for v in (s.ROOT/'positive.jsonl').read_text().splitlines()]
    validate(rows,(s.ROOT/'positive-events.txt').read_text().splitlines())
    for r in (1,2):
        part=sorted((x for x in rows if x['r']==r),key=lambda x:x['n'])
        print('positive-only',r,json.dumps({
            'correct':[x['n'] for x in part if x['content']],
            'strict':[x['n'] for x in part if x['ok']],
            'reasons':[x['why'] for x in part],
            'answers':[x['answer'] for x in part[5:8]],
            'limits':[x['policy'] for x in part],
            'paired-gain':[x['n'] for x in part if x['content']>groups[r,x['n']]['J']['content']],
            'paired-loss':[x['n'] for x in part if x['content']<groups[r,x['n']]['J']['content']]
        }))
    for k in ('ms','tin','tout'):
        print(k,'X',rep.stats([x[k] for x in rows]))
        print(k,'J',rep.stats([groups[x['r'],x['n']]['J'][k] for x in rows]))
        print(k,'M+X projection',rep.stats([
            -1 if min(x[k],groups[x['r'],x['n']]['M'][k])<0 else x[k]+groups[x['r'],x['n']]['M'][k]
            for x in rows]))


if __name__=='__main__':
    main()

