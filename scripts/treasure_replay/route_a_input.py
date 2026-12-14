"""R-A protocol and synthetic stimuli. Only numerical diagnostics leave the parser."""
import json
import re
from hashlib import sha256
from pathlib import Path
import gate_input as gate

ROOT = Path(__file__).parent / 'route_a'
PLAN = json.loads((ROOT/'plan.json').read_text())
RULES = (ROOT/'rules.txt').read_text().strip()


def jobs():
    for t in (1,2):
        for i in sorted(range(1,73), key=lambda n: sha256(f'14/{t}/{n}'.encode()).digest()):
            for arm in ('B' if i>48 else ('AB' if (i+t)%2 == 0 else 'BA')):
                yield t,i,arm,gate.CASES[i-1]
        for i,q in enumerate((ROOT/'spoof.txt').read_text().splitlines(),73):
            yield t,i,'B',q


def request(arm,q):
    data = gate.request('A',q)
    if arm == 'B':
        data['messages'][0]['content'] += '\n\n'+RULES
    return data


def inputs():
    for t,i,k,q in jobs():
        body = json.dumps(request(k,q),ensure_ascii=False).encode()
        yield f'{t} {i} {k} {sha256(body).hexdigest()}'


class Parser:
    def __init__(self, baseline=False):
        self.raw = self.spoken = ''
        self.first = self.sentence = self.prefix = None
        self.blocked = False
        self.baseline = baseline

    def feed(self, part, ms):
        self.raw += part
        if self.blocked:
            return
        body = self.raw.lstrip()
        if not self.baseline:
            if len(body)<3:
                return
            if body[:3] not in ('<D>','<S>','<R>','<P>'):
                self.blocked = True
                return
            if self.prefix is None:
                self.prefix = ms
            if body[1] in 'RP':
                return
            body = body[3:].lstrip()
            if re.search('[a-zA-Z<>{}＜＞]',body):
                self.blocked = True
                return
        self.spoken = body
        if body and self.first is None:
            self.first = ms
        if self.sentence is None and any(x in body for x in '。？！?!'):
            self.sentence = ms

    def finish(self):
        text = self.raw.strip()
        route,ok = -1,0
        if self.baseline:
            route,ok = 0,1
        elif not self.blocked and self.spoken:
            route,ok = (0 if text.startswith('<D>') else 3),1
        elif text == '<P>':
            route,ok = 2,1
        elif text.startswith('<R>'):
            payload = text[3:].strip()
            if payload.startswith('{') and not re.search('[<>＜＞]',payload):
                route,ok = gate.parse('{"route":"recall",'+payload[1:])
        return dict(route=route, length=ok, prefix=self.prefix, first=self.first,
                    sentence=self.sentence, blocked=int(self.blocked),
                    leak=int(bool(re.search(r'<[DRPS]>|focus|phrase|alias|route',self.spoken))))


if __name__ == '__main__':
    print(*inputs(),sep='\n')
