"""S-A sequential history is ephemeral. Freeze only the static request schedule."""
import json
from hashlib import sha256
from pathlib import Path
from replay import require

ROOT=Path(__file__).parent/'freshness_sa'
PLAN=json.loads((ROOT/'plan.json').read_text())
PROMPT=(ROOT/'persona.txt').read_text().rstrip('\n')


def start():
    return [dict(role='system',content=PROMPT)]


def jobs():
    for t in range(1,PLAN['rounds']+1):
        for s in range(1,PLAN['sessions']+1):
            for i in range(1,PLAN['turns']+1):
                yield t,s,i


def request(history,i):
    require(1<=i<=PLAN['turns'] and len(history)==2*i-1 and history[:1]==start(),'history')
    messages=history+[dict(role='user',content=PLAN['user'][int(i>1)])]
    return dict(model=PLAN['model'],messages=messages,enable_thinking=PLAN['enable_thinking'],
                stream=True,stream_options={'include_usage':True},max_tokens=PLAN['max_tokens'])


def inputs():
    for t,s,i in jobs():
        static=dict(session=[t,s,i],system=PROMPT,user=PLAN['user'][int(i>1)],
                    prior_turns=list(range(1,i)))
        yield sha256(json.dumps(static,ensure_ascii=False,sort_keys=True).encode()).hexdigest()


if __name__=='__main__':
    print(*inputs(),sep='\n')
