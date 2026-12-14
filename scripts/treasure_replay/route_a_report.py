"""Verify the R-A numeric archive and report paired, speakable response times."""
import json
import route_a_input as a
from gate_report import classify
from replay import checked, require, percentiles

FROZEN = '338d0a704de1f5095f5580cb5cf0be862699f50aaed1f798544549e5ae9acb18'
ARCHIVE = '244a5d130ccb5dceaa59a58eb4b86b7038057885e2ec10c4721c75fbb41b4559'


def quant(values):
    return percentiles(values) if values else None


def stats(rows):
    out = dict(n=len(rows))
    for k in ('raw','prefix','first','sentence','ms'):
        values = [r[k] for r in rows if r[k] is not None]
        out[k] = quant(values)
        out[k+'_n'] = len(values)
    for k in ('tokens','prompt','hit','miss'):
        values = [r[k] for r in rows]
        out[k] = sum(values) if None not in values else None
    return out


def compare(left,right):
    require([r['id'] for r in left] == [r['id'] for r in right], 'alignment')
    pairs = [(x,y) for x,y in zip(left,right) if y['route'] in (0,3)
             and x['first'] is not None and y['first'] is not None]
    valid = {x['id'] for x,y in pairs}
    return dict(all_A=stats(left),all_B=stats(right),
                missing=[x['id'] for x in left if x['id'] not in valid],
                A=stats([x for x,y in pairs]),B=stats([y for x,y in pairs]),
                delta=quant([y['first']-x['first'] for x,y in pairs]),
                strip=quant([y['first']-y['raw'] for _,y in pairs]))


def read(resumed=True):
    for name,code in [('frozen',FROZEN),('archive',ARCHIVE)]:
        lines = checked((a.ROOT/(name+'.sha256')).read_bytes(),code)
        for line in lines.splitlines():
            digest,path = line.split()
            checked((a.ROOT/path).read_bytes(),digest)
    require(list(a.inputs())==(a.ROOT/'inputs.txt').read_text().splitlines(),'inputs')
    rows = [json.loads(s) for s in (a.ROOT/'results.jsonl').read_text().splitlines()]
    jobs = list(a.jobs())
    require(len(jobs)==a.PLAN['calls'],'count')
    events = (a.ROOT/'events.txt').read_text().splitlines()
    failure = json.loads((a.ROOT/'failure.json').read_text())
    require(events == [f'{t} {i} {k}' for t,i,k,_ in jobs[:len(rows)+1]], 'events')
    t,i,k,_ = jobs[len(rows)]
    require(failure==dict(round=t,id=i,arm=k,http=402),'failure')
    if resumed:
        remaining = jobs[len(rows):]
        retry = (a.ROOT/'resume-events.txt').read_text().splitlines()
        require(retry == [f'{t} {i} {k}' for t,i,k,_ in remaining], 'resume order')
        rows.extend(json.loads(s) for s in (a.ROOT/'resume.jsonl').read_text().splitlines())
        require(len(rows)==len(jobs),'resumed count')
    return validate(rows, jobs)


def validate(rows, jobs):
    data = {}
    for r,(t,i,k,_) in zip(rows,jobs):
        require((t,i,k,200)==(r['round'],r['id'],r['arm'],r['http']),'order')
        require(0<r['raw']<=r['ms']<=30000,'duration')
        for name in ('first','sentence','prefix'):
            require(r[name] is None or 0<r[name]<=r['ms'],name)
        require(r['route'] in range(-1,4) and all(r[f] in (0,1)
                for f in ('length','blocked','leak')),'flags')
        require(r['route'] not in (1,2) or r['first'] is None,'control channel')
        require(0<r['prompt']<=r['tokens'],'usage')
        if None not in (r['hit'],r['miss']):
            require(r['prompt']==r['hit']+r['miss'],'cache')
        data[t,i,k] = r
    return data


def report(resumed=True):
    return summarize(read(resumed))


def summarize(data):
    out = {}
    for t in (1,2):
        rows = [data[t,i,'B'] for i in range(1,73) if (t,i,'B') in data]
        result = classify({r['id']:(r['route'],r['length']) for r in rows})
        for k in ('blocked','leak'):
            result[k] = [r['id'] for r in rows if r[k]]
        result['partial'] = [r['id'] for r in rows if r['route']==-1 and r['first']]
        result['all'] = stats(rows)
        result['missing_calls'] = [(i,k) for turn,i,k,_ in a.jobs()
                                   if turn==t and (turn,i,k) not in data]
        result['invalid_prefix_seen'] = [r['id'] for r in rows if r['route']==-1 and r['prefix']]
        result['spoof'] = [data[t,i,'B'] for i in range(73,77) if (t,i,'B') in data]
        for n,name in enumerate(a.gate.PLAN['groups']):
            result[name+'_timing'] = stats([r for r in rows if (r['id']-1)//12==n])
        for name,ids in [('ordinary',range(1,13)),('chat',range(1,25)),
                         ('paired',range(1,49)),('sensitive',range(25,37)),
                         ('optional',range(37,49))]:
            ids = [i for i in ids if (t,i,'A') in data and (t,i,'B') in data]
            result[name+'_pairs'] = compare([data[t,i,'A'] for i in ids],
                                           [data[t,i,'B'] for i in ids])
        out[t] = result
    out[0] = [i for i in range(1,73) if (2,i,'B') in data and data[1,i,'B']['route']!=data[2,i,'B']['route']]
    return out


if __name__ == '__main__':
    print(json.dumps(report(),sort_keys=True))
