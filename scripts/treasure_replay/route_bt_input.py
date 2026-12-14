"""Single demonstration type switch using the frozen two-example tool prompt."""
from copy import deepcopy
from hashlib import sha256
from pathlib import Path
import json
import route_ba_input as prior
import route_bc_input as previous

ROOT = Path(__file__).parent / 'route_bt'
PLAN = json.loads((ROOT/'plan.json').read_text())
Parser = prior.Parser


def cases():
    out = {}
    for line in (ROOT/'topics.txt').read_text().splitlines():
        template,*topics = line.split('|')
        for topic in topics:
            query = template.format(topic)
            out[201+len(out)] = (query,'joke',0)
            out[201+len(out)] = (query.replace('笑话','故事'),'story',1)
    for line in (ROOT/'controls.txt').read_text().splitlines():
        group,q = line.split('|')
        out[201+len(out)] = (q,group,-1)
        if group!='recall':
            out[201+len(out)] = (q.replace('笑话','故事'),group,-1)
    old = previous.cases()
    for i in (110,122,146,158,170,79,115,149):
        out[i] = (old[i][0],'legacy_story' if i%2==0 else 'legacy_spoof',old[i][2])
    return out


def jobs():
    cs = cases()
    first = {}
    for t in (1,2):
        for n,i in enumerate(sorted(cs,key=lambda i:sha256(f'14/{t}/{i}'.encode()).digest())):
            if t==1:
                first[i] = n%2
            for k in ('AB' if (first[i]+t)%2 else 'BA'):
                yield t,i,k,cs[i][0]


def request(arm,q):
    data = deepcopy(prior.request('B',q))
    if arm=='B':
        messages = data['messages']
        messages[1]['content'] = messages[1]['content'].replace('笑话','故事')
        fn = messages[2]['tool_calls'][0]['function']
        fn['arguments'] = fn['arguments'].replace('joke','story')
    return data


def inputs():
    for t,i,k,q in jobs():
        body = json.dumps(request(k,q),ensure_ascii=False).encode()
        yield f'{t} {i} {k} {sha256(body).hexdigest()}'


if __name__ == '__main__':
    print(*inputs(),sep='\n')
