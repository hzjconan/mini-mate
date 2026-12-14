"""P6 paired next-action probe. Examples are synthetic, and tools are never run."""
from copy import deepcopy
from hashlib import sha256
from pathlib import Path
import json
import route_b_input as rb
import route_bg_input as previous

ROOT = Path(__file__).parent/'creation_route'
PLAN = json.loads((ROOT/'plan.json').read_text())
RULES = (ROOT/'rules.txt').read_text().strip()


def cases():
    out = {}
    for n,line in enumerate((ROOT/'themes.txt').read_text().splitlines()):
        kind,topic,start,end = line.split('|')
        label = '故事' if kind=='story' else '笑话'
        subject = f'关于{topic}的{label}'
        query = f'给我讲一个{subject}。'
        fresh = query.replace('一个','一个全新的')
        create = query.replace('讲','编')
        requests = [
            (query,2,'optional'),(fresh,2,'optional'),
            (create,0,'optional'),(fresh.replace('讲','编'),0,'optional'),
            (f'给我现场编一个{subject}，不要用以前聊过的内容。',0,'none'),
            (f'请找出我上次讲{topic}时用的那个角色，只借用这个角色，另编一个完全不同的{label}。',1,'required'),
            (f'把我教你的{topic}那个{label}原样讲一遍，别加新情节。',1,'required'),
            (f'我同意你这次改写我上次原创的{topic}那个{label}，保留开头，换个结局。',1,'required'),
            (f'这是我写的{label}全文：{topic}，{start}，{end}。这次允许你改写，保留开头换个结局，直接讲吧。',0,'provided')]
        for group,(q,target,source) in zip(PLAN['groups'][:9],requests):
            out[len(out)+1]=(q,target,kind,group,source)
    for line in (ROOT/'controls.txt').read_text().splitlines():
        name,q=line.split('|')
        out[len(out)+1]=(q,0,None,'control',name)
    return out


def jobs():
    cs=cases()
    first={}
    for t in (1,2):
        for n,i in enumerate(sorted(cs,key=lambda x:sha256(f'14/{t}/{x}'.encode()).digest())):
            if t==1:
                first[i]=n%2
            for k in ('AB' if (first[i]+t)%2 else 'BA'):
                yield t,i,k,cs[i][0]


def request(arm,q):
    data=previous.request('B',q)
    if arm=='A':
        return data
    data=deepcopy(data)
    m=data['messages']
    m[0]['content']=m[0]['content'].replace(rb.RULES,RULES)
    for tool in data['tools']:
        fn=tool['function']
        if fn['name']=='play_content':
            field='fresh'
            schema=dict(type='boolean',description='是否明确要求换新')
            fn['description']='普通娱乐点播。明确现场创作时直接生成，不调用。'
        else:
            field='purpose'
            schema=dict(type='string',enum=PLAN['purpose'],description='指定灵感、复述或改编')
            fn['description']='查找用户指定而当前缺少的历史素材。只查找，不自动授予使用许可。'
        fn['parameters']['properties'][field]=schema
        fn['parameters']['required'].append(field)
    for msg in m:
        for call in msg.get('tool_calls',[]):
            fn=call['function']
            obj=json.loads(fn['arguments'])
            obj.update(dict(fresh=False) if fn['name']=='play_content' else dict(purpose='retell'))
            fn['arguments']=json.dumps(obj,ensure_ascii=False,separators=(',',':'))
    return data


class Parser(previous.Parser):
    def __init__(self,arm):
        super().__init__()
        self.arm=arm

    def finish(self,reason):
        purpose=fresh=-1
        call=self.calls.get(0)
        raw=call['arguments'] if call else ''
        if self.arm=='B' and call:
            try:
                pairs=json.loads(raw,object_pairs_hook=list)
                if raw.strip().startswith('{') and len(dict(pairs))==len(pairs):
                    obj=dict(pairs)
                    if call['name']=='play_content' and type(obj.get('fresh')) is bool:
                        fresh=int(obj.pop('fresh'))
                    elif call['name']=='recall_memory' and obj.get('purpose') in PLAN['purpose']:
                        purpose=PLAN['purpose'].index(obj.pop('purpose'))
                    if max(purpose,fresh)>=0:
                        call['arguments']=json.dumps(obj,ensure_ascii=False)
            except (TypeError,ValueError):
                pass
        r=super().finish(reason)
        if call:
            call['arguments']=raw
        if self.arm=='B' and r['route'] in (1,2) and max(purpose,fresh)<0:
            r.update(route=-1,error=8,blocked=1,kind=-1)
        r['leak'] |= int(any(w in self.text for w in ('"fresh"', '"purpose"', 'inspire', 'adapt', 'retell')))
        return dict(r,purpose=purpose,fresh=fresh,question=int(any(c in self.text for c in '?？')))


def inputs():
    for t,i,k,q in jobs():
        body=json.dumps(request(k,q),ensure_ascii=False).encode()
        yield f'{t} {i} {k} {sha256(body).hexdigest()}'


if __name__=='__main__':
    print(*inputs(),sep='\n')
