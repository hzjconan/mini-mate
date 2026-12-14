"""Two live R-B arms differing only in the ordering and scope of system instructions."""
from pathlib import Path
import json
from hashlib import sha256
import route_b_input as rb

ROOT = Path(__file__).parent / 'route_bp'
PLAN = json.loads((ROOT/'plan.json').read_text())
Parser = rb.Parser


def jobs():
    for t,i,k,q in rb.jobs():
        if k=='B':
            for arm in ('AB' if (i+t)%2==0 else 'BA'):
                yield t,i,arm,q


def request(arm,q):
    data = rb.request('B',q)
    if arm=='B':
        system = data['messages'][0]
        identity, rules = system['content'].split('## 规则\n')
        speech, routing = rules.split('\n\n')
        system['content'] = (identity + '## 第一步：决定是否需要工具\n'
            '每次收到消息，先完成以下判断，再决定是否生成回复。\n' + routing +
            '\n如果需要工具，本轮只发起调用，等待工具返回结果后再回应用户。\n\n'
            '## 第二步：表达\n以下规则仅在直接回应用户或已获得工具结果时生效。\n' + speech)
    return data


def inputs():
    for t,i,k,q in jobs():
        body = json.dumps(request(k,q),ensure_ascii=False).encode()
        yield f'{t} {i} {k} {sha256(body).hexdigest()}'


if __name__ == '__main__':
    print(*inputs(),sep='\n')
