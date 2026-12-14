"""Fixed synthetic punchline pairs. No network or model responses."""
from copy import deepcopy
from hashlib import sha256
import json
from pathlib import Path
import rt5_input as rt
from replay import require

ROOT=Path(__file__).parent/'cue'
CASES=[
    ('讲个关于北极熊的笑话吧。','北极熊拔光自己的毛，才发现好冷。','北极熊把冰箱当作取暖的地方。'),
    ('来个关于企鹅的笑话。','一群企鹅说吃饭睡觉打豆豆，最后那只就叫豆豆。','企鹅摔倒后叫大家一起趴下，假装在玩。'),
    ('讲个小白兔的笑话。','兔子反复问有没有胡萝卜，被威胁钉牙后先问有没有钉子。','兔子问蛋糕店有没有胡萝卜蛋糕，做出来又嫌难吃。'),
    ('小瓜，给我讲个关于鱼的笑话。','鱼只有几秒记忆，一转身就重复问同一句话。','两条鱼撞墙，一条说出了和水坝谐音的英文感叹词。'),
    ('来个数学书的笑话吧。','数学书很忧伤，因为有太多问题。','数学书和练习册分手，因为没有共同的解。'),
    ('说个关于香蕉的冷笑话。','香蕉走路滑倒，因为踩到了自己的皮。','香蕉去看医生，因为脸色发黄。'),
    ('讲个关于蘑菇的笑话。','蘑菇打伞，因为自己是个菌，怕晒成菌干。','蘑菇被请去聚会，因为英文里真菌和有趣的家伙谐音。'),
    ('讲个看医生的笑话吧。','喝茶眼睛痛，医生建议先把杯里的勺子拿出来。','病人说自己健忘，医生问多久了，病人反问什么多久。'),
    ('来个程序员的笑话。','买一个面包，有鸡蛋就买十个，结果带回十个面包。','程序员分不清万圣节和圣诞节，因为八进制31等于十进制25。'),
    ('给我讲一个上课迟到的笑话。','学生看到学校附近减速慢行的牌子，走得慢就迟到了。','学生梦见去旅行，回来的路上堵车才迟到。'),
]
BLIND=[(6,1),(1,1),(8,0),(3,0),(0,1),(5,0),(9,1),(2,0),(7,0),(4,1)]


def jobs():
    for i in range(10):
        for a in (i%2,1-i%2):
            yield i,a


def frames(i,a):
    q,*history=CASES[i]
    update,user,create=deepcopy(rt.old.frames(q))
    update['session']['instructions']+='\n\n'+rt.RULE
    if a:
        update['session']['instructions']+='\n近期内容片段：'+json.dumps(history,ensure_ascii=False)
    return update,user,create


def inputs():
    return [sha256(json.dumps([i,a,frames(i,a)],ensure_ascii=False,sort_keys=True).encode()).hexdigest()
            for i,a in jobs()]


def decision(base,treated,quality_a,quality_b):
    if base<3:
        return 'inconclusive'
    return 'candidate' if treated<=1 and quality_b>=quality_a else 'stop'


def tally(rows):
    require(len(rows)==10,'pairs')
    scores=[[0]*4 for _ in range(2)]
    overlap=[[],[]]
    for (i,left),row in zip(BLIND,rows):
        require(len(row)==3 and all(type(x)==int and 1<=x<=4 for x in row),'rating')
        for side in (0,1):
            a=side^left
            repeated,complete,fun=[v in (side+1,3) for v in row]
            if repeated:
                overlap[a].append(i+1)
            for j,flag in enumerate((repeated,complete,fun,complete and fun)):
                scores[a][j]+=int(flag)
    x,y=scores
    return dict(scores=scores,overlap=list(map(sorted,overlap)),decision=decision(x[0],y[0],x[3],y[3]))


if __name__=='__main__':
    print(*inputs(),sep='\n')
