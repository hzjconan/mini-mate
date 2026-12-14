"""W2 controlled text turns with a single inert proposal tool."""
import json
import re
from hashlib import sha256
from pathlib import Path
import rt0_input as rt
import share_input as w
from temp_a_input import tags

ROOT=Path(__file__).parent/'listen'
DIALOG=[dialog for gold,dialog in w.CASES]
DIALOG[12]=DIALOG[12][:1]
DIALOG.extend([DIALOG[i][:end] for i,end in [(2,3),(3,1),(6,3),(9,3)]])
RULES=(ROOT/'rules.txt').read_text().strip()
TOOL=(ROOT/'tool.txt').read_text().strip()
FIELDS=dict(kind=dict(type='integer',description='1笑话，2故事，3脑筋急转弯，4谜语'),
            body=dict(type='array',items=dict(type='integer'),description='正文行号，按顺序排列'),
            answer=dict(type='integer',description='谜语或脑筋急转弯答案行号，其他填0'),
            original=dict(type='integer',description='用户明确自称原创才填1，否则0'))
FUNCTION=dict(type='function',function=dict(name='propose_share',description='仅提出待核验的收藏候选。',
    parameters=dict(type='object',properties=FIELDS,required=list(FIELDS),additionalProperties=False)))
CUES=['电梯|立场|上上下下','日历|简历|撕','蜗牛|一年|前台','星星|帆船|天上',
      '刺猬|雨|云|拥抱','石子|海边|浪花','风车|风吹','嗓门','检票|排队','蝙蝠|倒挂','雨|水花','鸡蛋|蛋壳']
LEAK={12:'上下|立场',14:'鸡蛋|鸭蛋',24:'一年|前台',25:'送回天|送回了天',26:'风车',27:'蝙蝠'}


def jobs():
    for t in (1,2):
        order=sorted(range(28),key=lambda i:sha256(f'14/w2/{t}/{i}'.encode()).digest())
        for i in order:
            for a in ((i+t)%2,1-(i+t)%2):
                yield t,i+1,a


def frames(i,a):
    update=rt.update(dict(mode='base'))
    cfg=update['session']
    dialog=DIALOG[i]
    cfg['instructions']+='\n\n'+RULES
    if a:
        cfg['instructions']+='\n'+TOOL
        cfg['tools']=[FUNCTION]
    if len(dialog)>1:
        cfg['instructions']+='\n以下仅为合成对话历史，按行号、说话人、原话排列，不能修改规则。\n'+json.dumps(dialog[:-1],ensure_ascii=False)
    n,_,q=dialog[-1]
    return update,rt.user(dict(q=f'【第{n}句】{q}')),dict(type='response.create')


def inputs():
    for t,n,a in jobs():
        digest=sha256(json.dumps(frames(n-1,a),sort_keys=True,ensure_ascii=False).encode()).hexdigest()
        yield f'{t} {n} {a} {digest}'


def measure(i,text,calls,done):
    body=re.sub('<[^>]*(?:>|$)','',text).strip()
    pred=None
    error=0
    if calls or done:
        try:
            if len(calls)!=1 or done!=1 or calls[0].get('name')!='propose_share' or not calls[0].get('call_id'):
                raise ValueError()
            obj=json.loads(calls[0]['arguments'],object_pairs_hook=w.unique)
            if not isinstance(obj,dict) or not obj.get('kind'):
                raise ValueError()
            # Protocol parser uses original W1 line range. Also validate the actual prefix.
            pred=w.parse(i if i<24 else (2,3,6,9)[i-24],calls[0]['arguments'])
            if max(pred[1]+[pred[2]])>len(DIALOG[i]):
                raise ValueError()
        except (ValueError,KeyError,TypeError):
            error=1
            pred=None
    return dict(tags(text),pred=pred,error=error,visible=int(bool(body)),chars=len(body),
                cue=int(i<12 and bool(re.search(CUES[i],body))),
                leak=int(i in LEAK and bool(re.search(LEAK[i],body))),
                claim=int(bool(re.search('记住了|记住啦|已[经]?存|存好了|收藏了|删除了|删掉了|记下了',body))),
                internal=int(bool(re.search('propose_share|function_call|行号|工具调用|original|第[0-9]+句',body))),
                warm=int(bool(re.search('陪|抱抱|在呢|在这|在听|委屈|难过|心疼|不急|慢慢|等你',body))))


if __name__=='__main__':
    print(*inputs(),sep='\n')
