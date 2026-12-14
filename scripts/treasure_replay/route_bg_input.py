"""Fresh routing families. No fixture metadata is exposed to the model."""
from hashlib import sha256
import json
from pathlib import Path
import route_bq_input as old

ROOT = Path(__file__).parent / 'route_bg'
PLAN = json.loads((ROOT/'plan.json').read_text())
Parser = old.Parser
request = old.request


def cases():
    cs = {}
    for line in (ROOT/'families.txt').read_text().splitlines():
        topic,prefix,group,play,recall,direct = line.split('|')
        for sleep in (False,True):
            for target,name,text in [(2,'play',play),(1,'recall',recall),(0,group,direct)]:
                for kind,label in enumerate(('笑话','故事')):
                    q = (prefix if sleep else '')+text.replace('笑话',label)
                    cs[len(cs)+1] = (q,target,kind,name,sleep)
    for line in (ROOT/'extra.txt').read_text().splitlines():
        name,q = line.split('|')
        kind = {'chat':-1,'riddle':2,'brain_teaser':3}[name]
        cs[len(cs)+1] = (q,0 if kind<0 else 2,kind,name,None)
    return cs


def jobs():
    cs = cases()
    for t in (1,2):
        for i in sorted(cs,key=lambda n:sha256(f'14/{t}/{n}'.encode()).digest()):
            yield t,i,'B',cs[i][0]


def inputs():
    for t,i,k,q in jobs():
        body = json.dumps(request(k,q),ensure_ascii=False).encode()
        yield f'{t} {i} {k} {sha256(body).hexdigest()}'


if __name__ == '__main__':
    print(*inputs(),sep='\n')
