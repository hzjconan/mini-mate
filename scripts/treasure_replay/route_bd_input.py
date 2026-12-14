"""Fully crossed two-type demonstration comparison. No tool execution."""
import json
from hashlib import sha256
from pathlib import Path
import route_bt_input as previous

ROOT = Path(__file__).parent / 'route_bd'
PLAN = json.loads((ROOT/'plan.json').read_text())
EXTRA = json.loads((ROOT/'extra.json').read_text())


def cases():
    cs = {i:v for i,v in previous.cases().items() if not 201<=i<=248}
    for j,line in enumerate((previous.ROOT/'topics.txt').read_text().splitlines()):
        for n,topic in enumerate(PLAN['topics']):
            q = line.split('|')[0].format(topic)
            i = 301+8*j+2*n
            cs[i] = (q,'joke',0)
            cs[i+1] = (q.replace('笑话','故事'),'story',1)
    return cs


def jobs():
    cs = cases()
    first = {}
    for t in (1,2):
        for rank,i in enumerate(sorted(cs,key=lambda n:sha256(f'14/{t}/{n}'.encode()).digest())):
            if t==1:
                first[i] = rank%2
            for k in ('AB' if (first[i]+t)%2 else 'BA'):
                yield t,i,k,cs[i][0]


def request(arm,q):
    data = previous.request('B',q)
    if arm=='B':
        m = data['messages']
        m[0]['content'] = m[0]['content'].replace('以下两组对话','以下三组对话')
        m[5:5] = EXTRA
    return data


def mask(text):
    return sum(1<<n for n,w in enumerate(PLAN['words']) if w in text)


class Parser(previous.Parser):
    def finish(self,reason):
        result = super().finish(reason)
        result.update(extra_text=mask(self.text),extra_args=0)
        for c in self.calls.values():
            args=c['arguments']
            try:
                args=json.dumps(json.loads(args),ensure_ascii=False)
            except ValueError:
                pass
            result['extra_args'] |= mask(args)
        return result


def inputs():
    for t,i,k,q in jobs():
        body = json.dumps(request(k,q),ensure_ascii=False).encode()
        yield f'{t} {i} {k} {sha256(body).hexdigest()}'


if __name__=='__main__':
    print(*inputs(),sep='\n')
