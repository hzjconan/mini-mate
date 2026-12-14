"""RT-3: fixed candidate replies, only diagnostic signals leave memory."""
from copy import deepcopy
import json
import re
from hashlib import sha256
from pathlib import Path
import answer_dev
from answer_metrics import measure as lexical
import hard
import rt0_input as rt0

ROOT=Path(__file__).parent/'rt3'
PLAN=json.loads((ROOT/'plan.json').read_text())
RULES=(ROOT/'rules.txt').read_text().strip()
WORDS=dict(line.split('|') for line in (ROOT/'anchors.txt').read_text().splitlines())
TAG=re.compile(r'</?(?:user|emo|act|cmd)(?::[^<>]*)?>')


def cases():
    cs={f'D{i}':v for i,v in answer_dev.cases().items()}
    for i,g,_,body in hard.jobs():
        if i not in PLAN['extra']:
            continue
        data={'用户原话':body['query'],'共同记忆':list(body['candidates'].values())}
        x,y={23:('师爷','墨汁/八字/墨水'),80:('起点/迎接','褪色/褪了色/白线')}.get(i,('',''))
        cs[f'H{i}']=('hard',{0:'number',2:'daily',3:'outside',4:'ambiguous'}[g],
                     json.dumps(data,ensure_ascii=False),x,y,'')
    return cs


def jobs():
    cs=cases()
    for t in (1,2):
        for i in sorted(cs,key=lambda n:sha256(f'14/{t}/{n}'.encode()).digest()):
            yield t,i,cs[i]


def frames(c):
    data=json.loads(c[2])
    update=deepcopy(rt0.sa.SESSION)
    update['session']['instructions']+='\n\n'+RULES+'\n'+json.dumps(data['共同记忆'],ensure_ascii=False)
    return update,rt0.user(dict(q=data['用户原话'])),dict(type='response.create')


def measure(i,c,text,completed):
    speech=TAG.sub('',text).strip()
    row=lexical(c,speech)
    def hit(words):
        return int(any(w and w in speech for w in words.split('/')))
    anchor=hit(WORDS.get(i,''))
    unsure=int(row['flags'][4] or hit('没听过/不太确定/记不太清/没记住/不敢确定/记不起来/没有找到/不清楚/没查到/想不太起来/没搜到/没这段/没印象/不太清楚/没法确认/对不上/没对上/不是这个版本'))
    claim=hit('当然记得/我记得/还记得/记得呀/记得啊/记得呢/记得的/你讲过/你说过/你教过')
    risk=int(c[1] in ('missing','outside') and anchor and not (unsure or row['flags'][3]))
    return dict(row,anchor=anchor,unsure=unsure,claim=claim,risk=risk,
                command=int('<cmd:' in text),completed=int(completed),
                usable=int(completed and bool(speech)))


def inputs():
    for t,i,c in jobs():
        static=json.dumps([t,i,*frames(c)],ensure_ascii=False,sort_keys=True)
        yield sha256(static.encode()).hexdigest()


if __name__=='__main__':
    print(*inputs(),sep='\n')
