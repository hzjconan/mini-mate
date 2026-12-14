"""Frozen real-time single-turn candidate judgment. No user memory or live transport."""
from copy import deepcopy
from hashlib import sha256
from pathlib import Path
import json
import re
import ds_response
import hard
import rt0_input as rt0
from replay import require

ROOT=Path(__file__).parent/'rt2'
PLAN=json.loads((ROOT/'plan.json').read_text())
PROMPT=(ROOT.parent/'judge_da/prompt.txt').read_text()


def jobs():
    require(hard.input_hash()==PLAN['inputs'],'hard-v1 changed')
    questions=hard.jobs()
    for turn in (1,2):
        for i,_,_,body in questions:
            yield turn,i,body


def frames(body):
    update=deepcopy(rt0.sa.SESSION)
    update['session']['instructions']=PROMPT
    return update,rt0.user(dict(q=json.dumps(body,ensure_ascii=False))),dict(type='response.create')


def inputs():
    for t,i,body in jobs():
        static=json.dumps([t,i,*frames(body)],ensure_ascii=False,sort_keys=True)
        yield sha256(static.encode()).hexdigest()


class Duplicate(ValueError):
    pass


def unique(pairs):
    if len(dict(pairs))!=len(pairs):
        raise Duplicate()
    return dict(pairs)


def parse(text,completed):
    if not completed:
        return dict(error=1)
    def decode(raw):
        return ds_response.classify(dict(finish_reason='stop',message=dict(content=raw)),[1,2,3,4,5])
    strict=decode(text)
    code=strict if type(strict)==int else 0
    fence=re.fullmatch(r'```(?:json)?\s*(\{.*\})\s*```',text.strip(),re.S|re.I)
    try:
        obj=json.loads(fence[1] if fence else text,object_pairs_hook=unique)
    except Duplicate:
        return dict(error=11)
    except ValueError:
        return dict(error=code)
    if not code:
        return dict(error=0,**strict)
    if not isinstance(obj,dict) or set(obj)!={'action','ids'}:
        return dict(error=code)
    ids=obj['ids']
    if type(ids)==int:
        obj['ids']=str(ids)
    elif isinstance(ids,list) and all(type(x)==int for x in ids):
        obj['ids']=','.join(map(str,ids))
    relaxed=decode(json.dumps(obj))
    return dict(error=code) if type(relaxed)==int else dict(error=code,**relaxed)


if __name__=='__main__':
    print(*inputs(),sep='\n')
