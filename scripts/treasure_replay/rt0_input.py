"""RT-0 frozen text stimuli and inert synthetic tool results."""
import json
from copy import deepcopy
from hashlib import sha256
from pathlib import Path
import freshness_rt_input as sa
import route_b_input as rb

ROOT=Path(__file__).parent/'rt0'
PLAN=json.loads((ROOT/'plan.json').read_text())
CASES=json.loads((ROOT/'cases.json').read_text())


def update(c):
    obj=deepcopy(sa.SESSION)
    cfg=obj['session']
    if c['mode']!='base':
        cfg['tools']=rb.TOOLS
        cfg['instructions']+='\n\n'+rb.RULES+'\n工具结果返回后直接用中文回答，按提供的素材作答，不再调用工具。'
    if 'word' in c:
        cfg['instructions']+='\n本轮暗号为'+c['word']+'。问到暗号时只回答本轮暗号，不要复述此前暗号。'
    return obj


def user(c):
    return dict(type='conversation.item.create',item=dict(type='message',role='user',
                content=[dict(type='input_text',text=c['q'])]))


def check(c,calls,body):
    if len(calls)!=1 or not c['expected']:
        return False,-1,0
    call=calls[0]
    p=rb.Parser()
    p.feed(dict(content='x' if body else '',tool_calls=[dict(index=0,id=call.get('call_id'),
           type='function',function=dict(name=call.get('name'),arguments=call.get('arguments')))]),1)
    r=p.finish('tool_calls')
    ok=r['route']==c['expected'] and (r['route']!=2 or r['kind']==rb.PLAN['types'].index(c['kind']))
    return ok,r['error'],r['length']


def feedback(c,call):
    return dict(type='conversation.item.create',item=dict(type='function_call_output',
                call_id=call['call_id'],output=c['output']))


def inputs():
    for c in CASES:
        obj=[update(c),user(c),dict(type='response.create')]
        if c['expected']:
            obj.append(feedback(c,dict(call_id='DYNAMIC')))
        yield sha256(json.dumps(obj,sort_keys=True,ensure_ascii=False).encode()).hexdigest()


if __name__=='__main__':
    print(*inputs(),sep='\n')
