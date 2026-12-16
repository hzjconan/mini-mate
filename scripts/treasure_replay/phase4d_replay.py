"""Verify 4D-1 numeric archive and reproduce paired developer-set diagnostics."""
from hashlib import sha256
from pathlib import Path
import phase4d as p


def validate(rows,events):
    plan=list(p.jobs())
    p.check(len(plan)==len(rows) and len(events)==2*len(plan))
    base=set('r n arm ms tin tout ok shape accepted content kind limit leak answer reason fact fiction'.split())
    for i,((r,n,a),x) in enumerate(zip(plan,rows),1):
        if x['reason']==6:
            missing,_=p.score(1,15,'C',None)
            missing.update(r=1,n=15,arm='C',ms=-1,tin=-1,tout=-1,reason=6)
            p.check(i==21 and events[40:42]==['21 1 15 C begin','21 stopped KeyError'] and x==missing)
            continue
        p.check(events[2*i-2:2*i]==[f'{i} {r} {n} {a} begin',f'{i} done'])
        p.check((x['r'],x['n'],x['arm'])==(r,n,a))
        paired=i%64 in (61,62,63,0)
        p.check(set(x)==(base|{'pair'} if paired else base))
        if paired:
            v=x['pair']
            p.check(len(v)==5 and all(type(u) is int and -1<=u<=(1 if j<3 else 2)
                                      for j,u in enumerate(v)))
            p.check(a=='D' or v[4]==-1)
        p.check(all(type(x[k]) is int for k in base-{'arm'}))
        p.check(x['ms']>=0 and min(x['tin'],x['tout'])>=-1)
        p.check(all(x[k] in (0,1) for k in ['ok','shape','accepted','content','kind']))
        p.check(all(x[k] in (-1,0,1) for k in ['leak','answer','fact','fiction']))
        p.check(x['limit'] in (0,1,2) and x['reason'] in range(6))
        p.check(x['shape']==int(x['reason']!=1))
        p.check(x['accepted']==int(x['reason'] in (0,5)))
        p.check(x['ok']==int(x['reason']==(0 if n<=11 else 2)))
        p.check(x['accepted']>=x['content'])
        if n<=11 and x['ok']:
            p.check(x['kind'] and x['content'] and x['limit']==(2 if n==9 else 1))


def paired(rows,r,a):
    by_arm={k:{x['n'] for x in rows if x['r']==r and x['arm']==k and x['ok']} for k in 'A'+a}
    return sorted(by_arm[a]-by_arm['A']), sorted(by_arm['A']-by_arm[a])


def render(rows,events):
    validate(rows,events)
    lines=['dev1 · latency in ms (p50/p90), missing score counts as failed, never as safe rejection',
           'pair: equal(1,2), equal(1,3), equal(1,5), retrieval(body), retrieval(description)',
           'pair -1 unavailable; equality 1 yes / 0 no; retrieval 1 correct / 0 tie / 2 wrong',
           'limit-changed includes missing; both-accepted-limit-flips excludes missing',
           p.report(rows).strip()]
    for a in p.ARMS:
        index={(x['r'],x['n']):x for x in rows if x['arm']==a}
        flips=[n for n in range(1,12) if {index[r,n]['limit'] for r in (1,2)}=={1,2}]
        lines.append(f'{a} both-accepted-limit-flips={flips}')
        for r in (1,2):
            block=[index[r,n] for n in range(1,17)]
            nums=lambda k,val:[x['n'] for x in block if x[k]==val]
            pos=block[:11]
            auto=[x['n'] for x in pos if x['limit']==1 and x['n']==9]
            lines.append(f"  r{r} missing-score={nums('reason',6)} limit-breach={auto} "
                         f"negative-observed={p.ratio([x for x in block[11:] if x['reason']!=6],'accepted')}")
            changed=paired(rows,r,a)
            pairs=next(x['pair'] for x in block if 'pair' in x)
            tokens=[sum(x[k] for x in block if x[k]>=0) for k in ['tin','tout']]
            missing=sum(min(x['tin'],x['tout'])<0 for x in block)
            lines.append(f"  r{r} vs-A +/- {changed} pair={pairs} tokens={tokens} missing={missing}")
            lines.append(f"  content={[x['n'] for x in pos if x['content']]} "
                         f"empty={nums('reason',2)} guard={nums('reason',3)} "
                         f"ref={nums('reason',4)} rejected-shape={nums('reason',1)}")
            lines.append(f"  explicit={nums('limit',2)} auto={nums('limit',1)} "
                         f"answer(6,7,8)={[x['answer'] for x in block[5:8]]} "
                         f"leak={nums('leak',1)} fact10={block[9]['fact']} fiction10={block[9]['fiction']} "
                         f"false-accept={[x['n'] for x in block[11:] if x['accepted']]}")
    return '\n'.join(lines)+'\n'


def verify(manifest):
    for line in (p.ROOT/manifest).read_text().splitlines():
        digest,name=line.split()
        path=Path(__file__).resolve().parent/name
        p.check(path.resolve().parent in (p.ROOT,p.ROOT.parent))
        p.check(sha256(path.read_bytes()).hexdigest()==digest)


def main():
    verify('frozen.sha256')
    verify('archive.sha256')
    # Rebuild the pre-fix bytes and check both prefixes. No request or expectation changed.
    for line in (p.ROOT/'initial.sha256').read_text().splitlines():
        h,name=line.split()
        raw=(p.ROOT.parent/name).read_bytes()
        if name=='phase4d.py':
            raw=raw.replace(b"        if 'fiction' in c:\n",b'')
        p.check(sha256(raw).hexdigest()==h)
    for line in (p.ROOT/'partial.sha256').read_text().splitlines():
        h,name=line.split()
        upto=20 if name.endswith('jsonl') else 42
        raw=b''.join((p.ROOT.parent/name).read_bytes().splitlines(keepends=True)[:upto])
        p.check(sha256(raw).hexdigest()==h)
    p.check(p.inputs()==(p.ROOT/'inputs.txt').read_text())
    rows=[p.parse(line) for line in (p.ROOT/'results.jsonl').read_text().splitlines()]
    events=(p.ROOT/'events.txt').read_text().splitlines()
    print(render(rows,events),end='')


if __name__=='__main__':
    main()

