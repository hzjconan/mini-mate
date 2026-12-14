"""Remove only the two direct exchanges from the R-B replacement demonstrations."""
import json
from hashlib import sha256
from pathlib import Path
import route_bs_input as prior

ROOT = Path(__file__).parent / 'route_ba'
PLAN = json.loads((ROOT/'plan.json').read_text())
Parser = prior.Parser
jobs = prior.jobs


def request(arm,q):
    data = prior.request('B',q)
    if arm=='B':
        messages = data['messages']
        del messages[9:13]
        messages[0]['content'] = messages[0]['content'].replace('以下四组对话','以下两组对话')
    return data


def inputs():
    for t,i,k,q in jobs():
        body = json.dumps(request(k,q),ensure_ascii=False).encode()
        yield f'{t} {i} {k} {sha256(body).hexdigest()}'


if __name__ == '__main__':
    print(*inputs(),sep='\n')
