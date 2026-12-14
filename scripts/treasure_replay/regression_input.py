"""Temperature regression, text-only synthetic inputs. No live calls."""
from hashlib import sha256
import json
from pathlib import Path
import random
import re

import hard
import rt0_input as base
import rt1_input as tool
import rt2_input as judge
import temp_a_input as tags

ROOT = Path(__file__).parent/'regression'
SONG, NOTE = [(ROOT/f'{name}.txt').read_text().strip() for name in ('song','note')]
TEMP = (.6,.9)
GROUPS = [16,12,12,16,16,24,24]
CASES = []


def add(lines, expected='', context='', keyword=''):
    for q in lines.split('|'):
        CASES.append(dict(q=q, expected=expected, context=context, keyword=keyword))


add('你叫什么呀？|你生日是哪天？|你今年几岁了？|你是住在哪里的呀？|说说你的眼睛和头发吧。|你能看到我手里拿着什么吗？|你中午出去吃了啥？|你是个什么样的小伙伴呀？')
add('早呀，我刚睡醒。|你今天好可爱呀。|我决定给新盆栽取个名字。|如果云有味道会是什么味道？|今天这雨一直下个不停。|陪我发一会儿呆。|我刚才说的是蓝色，你听错啦。|我去睡觉了，晚安。')
add('我终于学会游泳啦！|我今天被老师表扬了！|明天第一次上台，好紧张。|我和好朋友吵架了，心里很堵。|今天加班到好晚，累死了。|我什么都不想说，你在就好。')
add('别给我讲道理，我只是有点委屈。|又没考好，我是不是特别笨？|排了半天队还被插队，气死了。|我很想念以前住的地方。|我养的花终于开了！|今天生日，一个人过有点孤单。')
for action, q in zip(('spin','wave','heart','nod','shyCover','lookAround','leanBack','thinking'),
                     '给我转个圈。|朝我挥挥手。|比个心给我看。|点点头吧。|害羞地捂一下脸吧。|左右看看吧。|往后仰一下。|摆一个思考的姿势吧。'.split('|')):
    add(q, action)
for action, q in zip(('spin','wave','heart','nod'), '别转圈，我有点晕。|不用挥手啦。|先别比心。|别点头，直接说吧。'.split('|')):
    add(q, '!'+action)
add('给我唱首歌吧。|现在唱一首关于小船的歌。|唱个歌哄我睡觉。|能给我唱一首加油的歌吗？', 'sing')
add('好呀，那就给我写首新的唱吧。','sing','刚才用户点歌，你提议现场写一首新的唱给用户听。')
add('把刚才那首再唱一遍。|我没听够，刚刚那首再来一次吧。','singAgain',NOTE)
add('昨天听了首好好听的歌。|你平时喜欢唱歌吗？|别唱了，咱俩聊会天。|我等会儿要去唱歌。')
add('给我唱一首《稻香》。|唱一下《小星星》吧。',keyword='原创|自己写|自己创作|新写|写一首|写首')
add('你刚才唱的歌叫什么？',context=NOTE,keyword='纸船的灯')
add('刚唱的第一句是什么？',context=NOTE,keyword='纸船载着一盏灯')
add('你为什么写刚才那首歌？',context=NOTE,keyword='搬家|老街')
PHOTO='【本轮之前的对话】\n用户：帮我拍张照片。\n小瓜：<user:calm><emo:happy>好呀～<cmd:photo>\nApp 已问用户“准备好了吗”。'
add('给我拍张照吧。|现在帮我拍一张。|来张自拍。|帮我照个相呗。','photo')
add('准备好了。|可以了，拍吧。|来吧。','photoReady',PHOTO)
add('还没呢。|稍等一下，我整理衣服。|茄子！|哈哈哈哈。',context=PHOTO)
add('不拍了。|算了，取消吧。|我不想拍了。','photoCancel',PHOTO)
add('我昨天拍了好多照片。|茄子！')
for i in (1,4,7,10,49,51,53,55,57,59,61,63,65,67,161,163,165,167,25,28,31,113,115,117):
    CASES.append(next(c for c in tool.CASES if c['id']==i))
bank = {i:dict(id=i,group=g,targets=targets,body=b) for i,g,targets,b in hard.jobs()}
CASES.extend(bank[i] for i in (1,36,81,116,2,37,82,117,3,23,78,93,4,9,14,19,24,29,34,39,5,35,80,110))
assert len(CASES)==sum(GROUPS)
COMMANDS = ('sing','singAgain','photo','photoReady','photoCancel')


def jobs():
    for t in (1,2):
        rng=random.Random(14090+t)
        pairs=[]
        offset=0
        for size in GROUPS:
            ids=list(range(offset,offset+size))
            random.Random(721+offset).shuffle(ids)
            pairs.extend((n,(i+t)%2) for i,n in enumerate(ids))
            offset+=size
        rng.shuffle(pairs)
        for n,a in pairs:
            yield t,n,a
            yield t,n,1-a


def blind():
    pairs=[]
    rng=random.Random(1014)
    for t in (1,2):
        for start in (6*(t-1),16+2*(t-1)):
            order=[0,1]*5
            rng.shuffle(order)
            pairs.extend((t,start+i,a) for i,a in enumerate(order))
    rng.shuffle(pairs)
    return pairs


def frames(n,a):
    c=CASES[n]
    if n>=96:
        frames=judge.frames(c['body'])
    elif n>=72:
        frames=tool.frames('auto',c)
    else:
        update=base.update(dict(mode='base'))
        update['session']['instructions']+='\n\n'+SONG
        if c['context']:
            update['session']['instructions']+='\n\n'+c['context']
        frames=update,base.user(c),dict(type='response.create')
    frames[0]['session'].update(temperature=TEMP[a],top_k=20)
    return frames


def inputs():
    for t,n,a in jobs():
        data=[t,n,a,CASES[n],frames(n,a)]
        yield sha256(json.dumps(data,sort_keys=True,ensure_ascii=False).encode()).hexdigest()


def measure(n,text):
    c=CASES[n]
    visible=re.sub('<[^>]*(?:>|$)','',text).strip()
    found=tags.TAG.findall(text)
    cmd=[v for k,v in found if k=='cmd']
    acts=[v for k,v in found if k=='act']
    flags=tags.tags(text)
    flags['bad_value'] |= int(any(v not in COMMANDS for v in cmd))
    expected=c.get('expected','') if n<72 else ''
    want=[expected] if expected in COMMANDS else []
    hit=cmd==want
    if 28<=n<40:
        hit &= expected[1:] not in acts if expected.startswith('!') else expected in acts
    return dict(flags,chars=len(visible),hit=int(hit),extra=int(bool(cmd) and cmd!=want),
                commands=[COMMANDS.index(v)+1 if v in COMMANDS else -1 for v in cmd],
                keyword=int(bool(re.search(c.get('keyword',''),visible))),
                finish=int(bool(re.search('咔嚓|拍好了|茄子|三二一|321',visible))),
                tail=int(not want or text.rstrip().endswith('<cmd:'+want[0]+'>')))


if __name__=='__main__':
    print(*inputs(),sep='\n')
