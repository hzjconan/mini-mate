"""Native tool few-shot ablation. No real user history or tool execution."""
from hashlib import sha256
import json
from pathlib import Path
import route_b_input as rb
from route_bp_input import jobs

ROOT = Path(__file__).parent / 'route_bf'
PLAN = json.loads((ROOT/'plan.json').read_text())
EXAMPLES = json.loads((ROOT/'examples.json').read_text())
NOTICE = '\n\n以下四组对话仅为虚构示范，示范中的工具结果和经历不属于当前用户。最后一条用户消息才是本轮输入。'
WORDS = ('斑马','证件照','纯色衬衫','水獭','洗衣店','只洗石头','小刺猬','朗诵会','call_demo_')


def request(arm,q):
    data = rb.request('B',q)
    if arm=='B':
        data['messages'][0]['content'] += NOTICE
        data['messages'][1:1] = EXAMPLES
    return data


def matches_example(text):
    return int(any(word in text for word in WORDS))


class Parser(rb.Parser):
    def finish(self,reason):
        r = super().finish(reason)
        r['example_text'] = matches_example(self.text)
        r['example_args'] = 0
        for call in self.calls.values():
            args = call['arguments']
            try:
                args = json.dumps(json.loads(args),ensure_ascii=False)
            except ValueError:
                pass
            r['example_args'] |= matches_example(args)
        return r


def inputs():
    for t,i,k,q in jobs():
        body = json.dumps(request(k,q),ensure_ascii=False).encode()
        yield f'{t} {i} {k} {sha256(body).hexdigest()}'


if __name__ == '__main__':
    print(*inputs(),sep='\n')
