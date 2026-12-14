"""RT-0 numerical transport smoke test. No calls or generated text are replayed."""
import json
from statistics import median
from replay import checked,require
import rt0_input as rt

FROZEN='87422a098cf96f17e1cdce1f36b00bfea87c8c101483ab18851e02b11737471c'
ARCHIVE='d1b6fcaa6ca6d46bbfb56b9f366c73b1a2b7ffbb7e528b17a59d21c8d777d0f2'


def read():
    for name,digest in [('frozen',FROZEN),('archive',ARCHIVE)]:
        manifest=checked((rt.ROOT/(name+'.sha256')).read_bytes(),digest)
        for line in manifest.splitlines():
            code,path=line.split()
            checked((rt.ROOT/path).read_bytes(),code)
    require(list(rt.inputs())==(rt.ROOT/'inputs.txt').read_text().splitlines(),'inputs')
    rows=list(map(json.loads,(rt.ROOT/'results.jsonl').read_text().splitlines()))
    require(len(rows)==len(rt.CASES)==rt.PLAN['inputs'],'count')
    events=[]
    for c,row in zip(rt.CASES,rows):
        require(c['id']==row['id'] and 0<row['ack']<=30000,'order')
        x=row['initial']
        if x['valid']:
            require(c['expected']!=0 and x['name']==c['expected'] and x['calls']==1
                    and x['error']==0 and not x['body'],'validated')
        require(('reply' in row)==bool(x['completed'] and x['valid'] and x['done_events']==1),'gate')
        for n,stage in enumerate(('initial','reply'),1):
            if stage not in row:
                continue
            y=row[stage]
            events.append(f"{c['id']} {n}")
            require(0<y['ms']<=30000 and all(y[k] is None or 0<=y[k]<=y['ms']
                    for k in ('first','sentence','args_done','tool')),'timing')
            require(y['mixed']==int(y['body'] and y['calls']>0),'mixed')
            if n==2:
                require(row['total']>=x['ms']+y['ms'],'chain')
    require(len(events)<=rt.PLAN['generations'] and
            events==(rt.ROOT/'events.txt').read_text().splitlines(),'events')
    return {r['id']:r for r in rows}


def report():
    rows=read()
    initial={i:r['initial'] for i,r in rows.items()}
    replies={i:r['reply'] for i,r in rows.items() if 'reply' in r}
    stages=list(initial.items())+list(replies.items())
    direct=lambda r: r['completed'] and r['body'] and not r['calls']
    pairs=[]
    for a,b in [(1,2),(6,5),(10,11)]:
        require(rt.CASES[a-1]['q']==rt.CASES[b-1]['q'],'control')
        if direct(initial[a]) and direct(initial[b]):
            pairs.append([initial[a]['first'],initial[b]['first'],
                          initial[b]['prompt']-initial[a]['prompt']])
    return dict(generations=len(stages),writebacks=list(replies),
                bypassed=[c['id'] for c in rt.CASES if c['expected'] and direct(initial[c['id']])],
                unexpected=[c['id'] for c in rt.CASES if not c['expected'] and initial[c['id']]['calls']],
                continued=[i for i,r in replies.items() if direct(r)],
                marker=[i for i,r in replies.items() if direct(r) and r['marker']],
                denied=[i for i,r in replies.items() if direct(r) and r['denial']],
                updates=[i for i,r in initial.items() if direct(r) and r['active'] and not r['previous']],
                mixed=[i for i,r in stages if r['mixed']],internal=[i for i,r in stages if r['internal']],
                tokens=sum(r['tokens'] for _,r in stages),
                complete=sum(r['completed'] for _,r in stages),
                chat_pairs=pairs,delta_ms=median(y-x for x,y,_ in pairs) if pairs else None,
                chain={i:dict(ack=rows[i]['ack'],tool=initial[i]['tool'],
                              arguments=initial[i]['args_done'],full=rows[i]['total'],
                              first=rows[i]['total']-r['ms']+r['first'] if r['first'] else None)
                       for i,r in replies.items()})


if __name__=='__main__':
    print(json.dumps(report(),sort_keys=True))
