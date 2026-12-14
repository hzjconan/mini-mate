"""R-B native stream adapter. No tool execution or response persistence."""
import json
import re
from hashlib import sha256
from pathlib import Path
import route_a3_input as previous
from gate_input import parse

ROOT = Path(__file__).parent / 'route_b'
PLAN = json.loads((ROOT/'plan.json').read_text())
RULES = (ROOT/'rules.txt').read_text().strip()


def tool(name, description, fields):
    parameters = dict(type='object', properties=fields, required=list(fields), additionalProperties=False)
    return dict(type='function', function=dict(name=name,description=description,parameters=parameters))


TOOLS = [
    tool('recall_memory','查找用户指定的旧故事、笑话、谜语或脑筋急转弯。去掉请求套话，不虚构细节。',{
        'focus':dict(type='string',description='最具体的主体或动作，2至6字'),
        'alias':dict(type='string',description='常见近义说法，2至6字'),
        'phrase':dict(type='string',description='核心事物、动作或场景短句，4至12字')}),
    tool('play_content','发起一般娱乐点播。',{
        'type':dict(type='string',enum=PLAN['types'],description='笑话、故事、谜语、脑筋急转弯或未指定')})]


def jobs():
    for t,i,k,q in previous.jobs():
        yield t,i,k,q
        if i==76:
            for j,s in enumerate((ROOT/'spoof.txt').read_text().splitlines(),77):
                yield t,j,'B',s


def request(arm,q):
    data = previous.request('A',q)
    if arm=='B':
        data['messages'][0]['content'] += '\n\n'+RULES
        data.update(tools=TOOLS,tool_choice='auto')
    return data


def inputs():
    for t,i,k,q in jobs():
        body = json.dumps(request(k,q),ensure_ascii=False).encode()
        yield f'{t} {i} {k} {sha256(body).hexdigest()}'


class Parser:
    def __init__(self):
        self.text = ''
        self.calls = {}
        self.first = self.sentence = self.prefix = None
        self.bad = False

    def feed(self,delta,ms):
        self.text += delta.get('content') or ''
        if self.first is None and self.text.strip():
            self.first = ms
        if self.sentence is None and any(x in self.text for x in '。？！?!'):
            self.sentence = ms
        for chunk in delta.get('tool_calls') or []:
            if self.prefix is None:
                self.prefix = ms
            i = chunk.get('index')
            if type(i)!=int:
                self.bad = True
                continue
            item = self.calls.setdefault(i,dict(id='',type='',name='',arguments=''))
            for key in ('id','type'):
                if chunk.get(key):
                    if item[key] and item[key]!=chunk[key]:
                        self.bad = True
                    item[key] = chunk[key]
            fn = chunk.get('function') or {}
            for key in ('name','arguments'):
                value = fn.get(key) or ''
                if isinstance(value,str):
                    item[key] += value
                else:
                    self.bad = True

    def finish(self,reason):
        call = self.calls.get(0,{})
        names = {'recall_memory':1,'play_content':2}
        marker = names.get(call.get('name'),-1) if self.prefix is not None else 0
        mixed = self.prefix is not None and self.first is not None
        def row(code, length=0, kind=-1):
            return dict(route=-1 if code else marker,marker=marker,error=code,length=length,
                        kind=kind,mixed=int(mixed),blocked=int(code!=0),prefix=self.prefix,
                        first=self.first,sentence=self.sentence,count=len(self.calls),
                        finish={'stop':0,'tool_calls':1}.get(reason,-1),
                        leak=int(bool(re.search(r'recall_memory|play_content|tool_calls|<tool_call|"(focus|alias|phrase)"\s*:',self.text))))
        if mixed:
            return row(2)
        if self.bad:
            return row(10)
        if self.prefix is None:
            return row(0,1) if self.first and reason=='stop' else row(1)
        if set(self.calls)!={0}:
            return row(3)
        if not isinstance(call['id'],str) or not call['id'].strip() or call['type']!='function':
            return row(4)
        if marker==-1:
            return row(5)
        if reason!='tool_calls':
            return row(6)
        raw = call['arguments'].strip()
        try:
            pairs = json.loads(raw,object_pairs_hook=list)
            if not raw.startswith('{') or len(dict(pairs))!=len(pairs):
                return row(7)
        except (ValueError,TypeError):
            return row(7)
        if marker==1:
            v,ok = parse('{"route":"recall",'+raw[1:])
            return row(0,ok) if v==1 else row(8)
        obj = dict(pairs)
        if set(obj)!={'type'} or obj['type'] not in PLAN['types']:
            return row(9)
        return row(0,1,PLAN['types'].index(obj['type']))


if __name__ == '__main__':
    print(*inputs(),sep='\n')
