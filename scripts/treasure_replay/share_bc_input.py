"""Paired W1 model comparison. Offline only."""
import json
from hashlib import sha256
from pathlib import Path
import rt0_input as rt
import share_input as s

ROOT=Path(__file__).parent/'share_bc'
MODEL='qwen4-35b-a3b'


def request(i):
    return dict(s.request(i),model=MODEL)


def frames(i):
    update=rt.update(dict(mode='base'))
    update['session']['instructions']=s.PROMPT
    return update,rt.user(dict(q=s.request(i)['messages'][1]['content'])),dict(type='response.create')


def accept(i,pred):
    return pred==s.CASES[i][0] or (i==0 and pred==[3,[1],3,0])


def encode(value):
    return json.dumps(value,ensure_ascii=False,sort_keys=True).encode()


def inputs():
    for t,i in s.jobs():
        yield f'{t} {i+1} '+ ' '.join(sha256(encode(x)).hexdigest() for x in (request(i),frames(i)))


if __name__=='__main__':
    print(*inputs(),sep='\n')
