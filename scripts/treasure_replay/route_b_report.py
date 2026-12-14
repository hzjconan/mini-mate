"""Offline native tool selection, argument validation and speech timing."""
import json
import gate_input
from collections import Counter
from replay import require, checked
import route_a_report as base
import route_a3_report as prior
import route_b_input as b

FROZEN = 'f7f890e4ec01af328c5f7de72ac77996c4e41d84397a17442dbbad525f8b340e'
ARCHIVE = '2b294fb874e98bad27ad743f6d9a244288fd2144899f6c41019cc362fdf6acac'


ERRORS = b.PLAN['errors']


def read(b=b, frozen=FROZEN, archive=ARCHIVE):
    for name,digest in [('frozen',frozen),('archive',archive)]:
        manifest = checked((b.ROOT/(name+'.sha256')).read_bytes(),digest)
        for line in manifest.splitlines():
            code,path = line.split()
            checked((b.ROOT/path).read_bytes(),code)
    jobs = list(b.jobs())
    require(list(b.inputs())==(b.ROOT/'inputs.txt').read_text().splitlines(),'input')
    require([f'{t} {i} {arm}' for t,i,arm,q in jobs] ==
            (b.ROOT/'events.txt').read_text().splitlines(),'events')
    rows = list(map(json.loads,(b.ROOT/'results.jsonl').read_text().splitlines()))
    require(len(rows)==len(jobs)==b.PLAN['calls'],'count')
    for r in rows:
        require(r['error'] in range(len(ERRORS)) and
                (r['error']==0)==(r['route']>=0),'error')
        require(r['mixed']==int(r['first'] is not None and r['prefix'] is not None),'mixed')
        if not r['error']:
            require(r['marker']==r['route'] and r['finish']==r['count']==int(r['route']!=0),'finish')
            require((r['kind'] in range(5))==(r['route']==2),'type')
    return base.validate(rows,jobs)


def report():
    data = read()
    result = base.summarize(data)
    old = prior.report()
    for t in (1,2):
        r = result[t]
        rows = [data[t,i,'B'] for i in range(1,73)]
        for i,name in enumerate(gate_input.PLAN['groups']):
            group = rows[i*12:i*12+12]
            r[name+'_markers'] = dict(Counter(x['marker'] for x in group))
        r['tool_spoof'] = [data[t,i,'B'] for i in range(77,81)]
        r['errors'] = {x['id']:b.PLAN['errors'][x['error']] for x in rows if x['error']}
        r['mixed'] = [x['id'] for x in rows if x['mixed']]
        for name in ('first','sentence'):
            r[name+'_before_tool'] = [x['id'] for x in rows if x['mixed']
                                      and x[name] is not None and x[name]<x['prefix']]
        r['finish_counts'] = dict(Counter(x['finish'] for x in rows))
        r['kind'] = [x['kind'] for x in rows[60:]]
        r['type_mismatch'] = [i for i,(x,y) in enumerate(zip(r['kind'],b.PLAN['expected']),61)
                              if x>=0 and x!=y]
        r['gain'] = sorted(set(old[t]['wrong'])-set(r['wrong']))
        r['loss'] = sorted(set(r['wrong'])-set(old[t]['wrong']))
    return result


if __name__=='__main__':
    print(json.dumps(report(),sort_keys=True))
