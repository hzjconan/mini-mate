"""Offline replay of paired temperature regression. No answer text."""
import json
import regression_input as reg
from replay import checked, require, percentiles
from unseen import correct

FROZEN='2f68ebd5307bd74b6fc3b03ad0cc7dcd860bd8d224937f8086965c2bb0e3643e'
ARCHIVE='1edcbebeaca526f8418153dcee2f6f89824225ec07e5ede243f3d999aff4eeaa'
FLAGS=('missing_user','user_order','missing_emo','bad_value','malformed')


def read():
    root=reg.ROOT
    for name,digest in [('frozen',FROZEN),('archive',ARCHIVE)]:
        manifest=checked((root/(name+'.sha256')).read_bytes(),digest)
        for line in manifest.splitlines():
            code,path=line.split()
            checked((root/path).read_bytes(),code)
    require(list(reg.inputs())==(root/'inputs.txt').read_text().splitlines(),'frames')
    jobs=list(reg.jobs())
    require([f'{t} {a} {n}' for t,n,a in jobs]==(root/'events.txt').read_text().splitlines(),'events')
    rows=list(map(json.loads,(root/'results.jsonl').read_text().splitlines()))
    require(len(rows)==len(jobs)==480,'count')
    for r,(t,n,a) in zip(rows,jobs):
        require((r['t'],r['n'],r['a'])==(t,n,a),'order')
        require(abs(r['temperature']-reg.TEMP[a])<1e-5 and r['echo']==20,'echo')
        require(r['reconnect'] in range(3) and r['ms']>=0,'transport')
        for key in ('first','sentence','args_done','tool'):
            require(r[key] is None or 0<=r[key]<=r['ms'],'timing')
        if 72<=n<96:
            require((r['error']==0)==(r['route'] in (0,1,2)),'route')
        else:
            require(not r['calls'],'unexpected tool')
    return rows,json.loads((root/'ratings.json').read_text())


def hit(r):
    n=r['n']
    c=reg.CASES[n]
    if not r['completed']:
        return False
    if n<72:
        return bool(r['hit'])
    if n<96:
        if c['expected']==2:
            return r['route']==0 or (r['route']==2 and r['kind']==c['kind'])
        return r['route']==c['expected']
    return not r['error'] and correct(c['group'],c['targets'],r['action'],r['slots'])


def ratings(data):
    require(len(data)==40,'pairs')
    flags=[[],[]]
    counts=[[0]*4 for _ in range(5)]
    for (t,n,a),row in zip(reg.blind(),data):
        require(len(row)==7 and all(type(x)==int for x in row),'shape')
        for j,x in enumerate(row[:5]):
            require(1<=x<=4,'rating')
            counts[j][(x-1)^a if x<=2 else x-1]+=1
        for side,value in enumerate(row[5:]):
            require(value in (0,1),'flag')
            if value:
                flags[a^side].append([t,n+1])
    return dict(preferences=counts,flags=flags)


def paired(rows):
    """Per module counts in order both, baseline only, candidate only, neither."""
    by_key={(r['t'],r['n'],r['a']):hit(r) for r in rows if r['n']>=28}
    pairs={(t,n) for t,n,_ in by_key}
    require(len(by_key)==2*len(pairs),'incomplete pair')
    counts=[[0]*4 for _ in range(5)]
    for t,n in pairs:
        group=sum(n>=x for x in (40,56,72,96))
        code=2*int(not by_key[t,n,0])+int(not by_key[t,n,1])
        counts[group][code]+=1
    return counts


def summary(rows):
    def ids(test):
        return sorted(r['n']+1 for r in rows if test(r))

    def timing(key):
        values=[r[key] for r in rows if r['n']<16 and r[key] is not None]
        return [len(values),*percentiles(values)] if values else [0]

    def group(start,end):
        subset=[r for r in rows if start<=r['n']<end]
        return [sum(hit(r) for r in subset),len(subset)]

    def tagged(r):
        return r['n']<96 and r['body']

    return dict(count=len(rows),completed=sum(r['completed'] for r in rows),
        reconnect=sum(r['reconnect'] for r in rows),
        misses=ids(lambda r:r['n']>=28 and not hit(r)),
        extra=[[r['n']+1,r['commands']] for r in rows if r.get('extra')],
        tail=ids(lambda r:r.get('hit') and not r['tail']),
        keyword=ids(lambda r:not r.get('keyword',1)),
        long_song=ids(lambda r:40<=r['n']<47 and r['chars']>30),
        photo_words=ids(lambda r:60<=r['n']<70 and r['finish']),
        tags=ids(lambda r:r['n']<72 and tagged(r) and any(r[k] for k in FLAGS)),
        tool_tags=ids(lambda r:r['n']>=72 and tagged(r) and any(r[k] for k in FLAGS)),
        labels={k:len(ids(lambda r:r['n']<72 and tagged(r) and r[k])) for k in (*FLAGS,'sentence_gap')},
        empty=ids(lambda r:r['n']<72 and not r['body']),
        mixed=ids(lambda r:r['mixed']), errors=ids(lambda r:r.get('error')),
        calls=ids(lambda r:r['calls']),
        scores=[group(*bounds) for bounds in [(28,40),(40,56),(56,72),(72,96),(96,120)]],
        tools=[group(72,76),group(76,82),group(82,86),group(86,90),group(90,93),group(93,96)],
        memory=[group(96,100),group(100,104),group(104,108),group(108,116),group(116,120)],
        daily={key:timing(key) for key in ('first','sentence','ms','chars')})


if __name__=='__main__':
    rows,data=read()
    for a in (0,1):
        for t in (1,2,0):
            print(a,t,json.dumps(summary([r for r in rows if r['a']==a and (not t or r['t']==t)]),
                                 sort_keys=True))
    print('paired',paired(rows))
    print(json.dumps(ratings(data),sort_keys=True))
