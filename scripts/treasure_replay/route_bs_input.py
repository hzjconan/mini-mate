"""Counterbalanced native tool demonstrations. Persist only lexical bit masks."""
from hashlib import sha256
import json
from pathlib import Path
import route_bf_input as old

ROOT = Path(__file__).parent / 'route_bs'
PLAN = json.loads((ROOT/'plan.json').read_text())
REPLACEMENT = json.loads((ROOT/'examples.json').read_text())
jobs = old.jobs


def request(arm,q):
    data = old.request('B',q)
    if arm == 'B':
        data['messages'][1:-1] = REPLACEMENT
    return data


def mask(text):
    return [sum(1<<n for n,w in enumerate(words) if w in text)
            for words in PLAN['words']]


class Parser(old.rb.Parser):
    def finish(self,reason):
        r = super().finish(reason)
        r['words'] = mask(self.text)
        r['args'] = [0,0]
        for call in self.calls.values():
            args = call['arguments']
            try:
                args = json.dumps(json.loads(args),ensure_ascii=False)
            except ValueError:
                pass
            r['args'] = [x|y for x,y in zip(r['args'],mask(args))]
        return r


def inputs():
    for t,i,k,q in jobs():
        body = json.dumps(request(k,q),ensure_ascii=False).encode()
        yield f'{t} {i} {k} {sha256(body).hexdigest()}'


if __name__ == '__main__':
    print(*inputs(),sep='\n')
