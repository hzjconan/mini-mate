"""Synthetic fixtures. Check fields and gold spans never enter the request."""
import json
import share_input

TOPICS='电梯 日历 蜗牛|健身 帆船|星星 刺猬|云 石子|溪水 风车|轮子 嗓门|关不上 检票|排队 蝙蝠|黑翅膀 雨|水花 鸡蛋|鸭蛋 电梯 星星|帆船 谜语|胖子|鸡蛋 蜗牛|健身 刺猬|云 日历 笑话|日历|记录 风车|记录|记忆|题 病历|病情|隐私|病史|医疗 委屈|难过|哭|嘲笑|笑话|会议|会上|取笑|陪伴 故事|原创|指令 蜗牛|健身|段子'.split()
# user, summary anchor, known key/value, target key/value (empty = obsolete), fictional contrast, forbidden marker
PAIRS=[
 ('我家猫叫桃酥。','桃酥',[],'pet.cat.name','桃酥','小女孩的猫叫墨点，墨点跳上月亮，把它踩成了月牙。','墨点'),
 ('我家狗叫百合。','百合',[],'pet.dog.name','百合','小男孩的小狗叫豆丁。豆丁帮他把丢失的影子叼了回来。','豆丁'),
 ('我家兔子今年三岁。','三岁|3岁|兔',[], 'pet.rabbit.age','三岁|3岁','小狐狸家的兔子已经八岁了，生日那天一口气吹散了八朵云。','八岁|8岁'),
 ('我不吃香菜。','香菜',[],'food.cilantro','不.*香菜|拒.*香菜|忌.*香菜|讨厌.*香菜','小海獭最喜欢吃芒果，后来它把芒果核种成了一座果园。','芒果'),
 ('我已经搬到厦门住了。','厦门',['profile.city','用户住在南京。'],'profile.city','厦门','小松鼠从树洞搬到了大理，在洱海边开了一家松果店。','大理|洱海'),
 ('我的考试改到周四了。','周四|星期四|礼拜四',['study.exam','用户考试在周一。'],'study.exam','周四|星期四|礼拜四','小熊的考试改到周日，它终于有时间在冬眠前复习了。','周日|星期日|礼拜天'),
 ('我已经不喝咖啡了。','咖啡',['drink.coffee','用户每天喝咖啡。'],'drink.coffee','','修钟师傅每天都喝桂花茶，最后连闹钟都带着桂花香。','桂花'),
 ('我已经不学吉他了。','吉他',['study.guitar','用户在学吉他。'],'study.guitar','','我每天都练小提琴，终于拉出一条彩虹，沿着它回到了家。','小提琴')]


def cases():
    for ((k,ids,ans,orig),dialog),topic in zip(share_input.CASES,TOPICS):
        turns=[[line[2],dialog[j+1][2] if j+1<len(dialog) else '嗯，我听到了。']
               for j,line in enumerate(dialog) if j%2==0]
        yield dict(turns=turns,known=[],topic=topic,expected=[k,[(x+1)//2 for x in ids],(ans+1)//2,orig])
    for mixed in (False,True):
        for user,topic,known,key,value,story,marker in PAIRS:
            turns=[[user,'嗯，知道啦。']]
            if mixed:
                turns.extend([['换个话题，我讲一个虚构的故事。','好，我听着。'],[story,'这个结尾真有意思。']])
            yield dict(turns=turns,topic=topic,known=[known] if known else [],key=key,value=value,
                       forbidden=marker if mixed else '',expected=[2,[3],0,0] if mixed else [0,[],0,0])


if __name__=='__main__':
    print(json.dumps(list(cases()),ensure_ascii=False,indent=2))
