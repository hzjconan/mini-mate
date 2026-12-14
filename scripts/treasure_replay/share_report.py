"""Offline replay of W1. No transport or response text."""
import json
from hashlib import sha256
import share_input as s
from replay import checked, percentiles, require

FROZEN='9a989bfb2dacf6b5178464c1e027894a909c5804d56a7194947f1a51b5a1adf3'
ARCHIVE='7fa747fce14d6826e5d1184d40e3dc812d26f2e535f3712bafa085487ae22670'


def read():
    for name,digest in [('frozen',FROZEN),('archive',ARCHIVE)]:
        manifest=checked((s.ROOT/(name+'.sha256')).read_bytes(),digest)
        for line in manifest.splitlines():
            code,path=line.split()
            checked((s.ROOT/path).read_bytes(),code)
    jobs=list(s.jobs())
    inputs=[f'{t} {i+1} {sha256(s.encode(i)).hexdigest()}' for t,i in jobs]
    require(inputs==(s.ROOT/'inputs.txt').read_text().splitlines(),'inputs')
    require([f'{t} {i+1}' for t,i in jobs]==(s.ROOT/'events.txt').read_text().splitlines(),'events')
    rows=list(map(json.loads,(s.ROOT/'results.jsonl').read_text().splitlines()))
    require(len(rows)==len(jobs)==48,'count')
    for r,(t,i) in zip(rows,jobs):
        require((r['t'],r['id'])==(t,i+1),'order')
        require(all(type(r[k])==int and r[k]>=0 for k in ('ms','prompt','tokens')),'metric')
        require(r['error']==int(r['pred'] is None),'error')
        if r['pred'] is not None:
            obj=dict(zip(('kind','body','answer','original'),r['pred']))
            require(s.parse(i,json.dumps(obj))==r['pred'],'encoding')
    return rows


def summary(rows):
    valid={r['id']:s.score(r['id']-1,r['pred']) for r in rows if not r['error']}
    def ids(key):
        return sorted(i for i,v in valid.items() if v[key])
    def hits(key,lo,hi):
        return sum(lo<=i<=hi for i in ids(key))
    positive=hits('exact',1,12)
    negative=hits('exact',13,24)
    return dict(positive=positive,negative=negative,
                by_type=[hits('exact',i,i+2) for i in (1,4,7,10)],
                fields={k:hits(k,1,12) for k in ('kind','body','author')},
                answers=hits('answer',7,12),corrections=[i for i in (8,12) if i in ids('answer')],
                errors=sorted(r['id'] for r in rows if r['error']),
                misses=sorted(set(range(1,25))-set(ids('exact'))),
                assistant=ids('assistant'),false_save=ids('false_save'),false_author=ids('false_author'),
                passed=positive>=11 and negative==12 and not ids('assistant') and not ids('false_author'))


def report():
    rows=read()
    first,second=[{r['id']:r['pred'] for r in rows if r['t']==t} for t in (1,2)]
    return dict(rounds=[summary([r for r in rows if r['t']==t]) for t in (1,2)],
                changed=sorted(i for i in first if first[i]!=second[i]),
                metrics={k:percentiles([r[k] for r in rows]) for k in ('ms','prompt','tokens')})


if __name__=='__main__':
    print(json.dumps(report(),sort_keys=True))
