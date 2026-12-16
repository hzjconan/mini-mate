"""4D-1 developer comparison: generation, source resolution, numeric scoring and replay.
No network or access to app storage. Python 3.9+ standard library.
"""
import hashlib
import itertools
import json
import math
import re
import uuid
from pathlib import Path

ROOT = Path(__file__).resolve().parent / 'phase4d'
CASES = json.loads((ROOT/'cases.json').read_text())
SNAP = json.loads((ROOT/'snapshot.json').read_text())
ARMS = 'ABCD'
MODEL = 'qwen3.8-flash'
SEED = '14/final-4d/dev1'
FIELDS = ('body','hint','answer')


def check(condition):
    if not condition:
        raise ValueError('invalid evidence')


def parse(raw):
    def unique(pairs):
        check(len(dict(pairs)) == len(pairs))
        return dict(pairs)
    return json.loads(raw, object_pairs_hook=unique)


def encoded(value):
    return json.dumps(value, ensure_ascii=False, sort_keys=True, separators=(',', ':')).encode()


def jobs():
    for r in (1,2):
        ids = range(1,len(CASES)+1)
        for n in sorted(ids, key=lambda n: hashlib.sha256(f'{SEED}/{r}/{n}'.encode()).digest()):
            order = ARMS[(n-1)%4:] + ARMS[:(n-1)%4]
            for arm in (order if r == 1 else order[::-1]):
                yield r,n,arm


def token(r,n):
    return str(uuid.uuid5(uuid.NAMESPACE_URL,f'{SEED}/{r}/{n}')).upper()


def text(case):
    return [q for q,_ in case['dialog']]


def compact(s):
    return re.sub(r'[\s，。？！、：；,.?!:;“”‘’]', '', s.lower())


def chunks(lines):
    return {f'{i}.{j}': part for i,line in enumerate(lines,1)
            for j,part in enumerate(re.findall(r'[^，。？！、：；,.?!:;]+[，。？！、：；,.?!:;]*',line),1) if compact(part)}


def request(r,n,arm):
    c = CASES[n-1]
    lines = text(c)
    transcript = '\n'.join(f'#{i} 用户（语气：unknown）：{q}\n#{i} 助手：{a}'
                           for i,(q,a) in enumerate(c['dialog'],1))
    raw = '【已知事实】\n\n\n【对话记录】\n'+transcript
    schema = json.loads(encoded(SNAP['schema']))
    item = schema['properties']['share']['items']
    rule = SNAP['rule'].replace(r'\(token)',token(r,n)).replace(
        r'\(numbers)',str(list(range(1,len(lines)+1))))
    if arm != 'A':
        quote = arm in 'BD'
        shape = (dict(type='object',additionalProperties=False, required=['turn','quote'],
                      properties=dict(turn=dict(type='integer'),quote=dict(type='string')))
                 if quote else dict(type='string'))
        for field in FIELDS:
            item['properties'][field]['items'] = shape
        rule = rule.replace('混合轮或不能用整轮精确映射','不能精确映射到用户原话')
        rule = rule.replace('各项不得重用轮号或交叉','各项不得重用片段或交叉')
        rule = rule.replace('至少一轮','至少一个片段').replace('可选一轮','可选一个片段')
        rule = rule.replace('不返回正文', '只返回规定字段')
        rule = rule.split('三数组依次')[0] + (
            '三数组仅填 {"turn":用户轮号,"quote":"该轮连续原文"}，引用须在该轮唯一可定位，禁止改写。'
            if quote else '三数组仅填下列用户片段的字符串编号。编号表：'+
            json.dumps(chunks(lines),ensure_ascii=False))
        rule += ('仅引用用户作品，按原文顺序，不重叠，排除称呼、开场和引导语。'
                 '纠正时只取用户最后明确确认的答案。不得使用助手猜测。')
        if arm == 'D':
            item['properties']['description'] = dict(type='string')
            item['required'].append('description')
            rule += '每项另填 description，用一句话概括作品的核心机制供检索，不能作为原文。'
        rule += '\nshareToken='+token(r,n)
    fmt = dict(type='json_schema',json_schema=dict(name='memory_final_share',strict=True,schema=schema))
    return dict(model=MODEL,enable_thinking=False,response_format=fmt,
                messages=[dict(role='system',content=SNAP['system']+rule),dict(role='user',content=raw)])


def inputs():
    return ''.join(f'{r} {n} {a} {hashlib.sha256(encoded(request(r,n,a))).hexdigest()}\n'
                   for r,n,a in jobs())


def locate(line,quote):
    check(type(quote) is str)
    key = compact(quote)
    positions = [i for i,x in enumerate(line) if compact(x)]
    needle = compact(line)
    start = needle.find(key)
    check(key and start >= 0 and needle.find(key,start+1) < 0)
    return positions[start],positions[start+len(key)-1]+1


def spans(arm,lines,refs):
    table = chunks(lines)
    for ref in refs:
        if arm == 'A':
            check(type(ref) is int and 1 <= ref <= len(lines))
            yield ref,0,len(lines[ref-1])
        elif arm == 'C':
            check(type(ref) is str and ref in table)
            i,j = map(int,ref.split('.'))
            match = list(re.finditer(r'[^，。？！、：；,.?!:;]+[，。？！、：；,.?!:;]*',lines[i-1]))[j-1]
            yield i,match.start(),match.end()
        else:
            check(type(ref) is dict and set(ref)=={'turn','quote'})
            i = ref['turn']
            check(type(i) is int and 1 <= i <= len(lines))
            yield i,*locate(lines[i-1],ref['quote'])


def resolve(arm,lines,refs):
    check(type(refs) is list and len(refs)<=64)
    pieces,ids = [],[]
    prev = (0,0)
    for i,lo,hi in spans(arm,lines,refs):
        check((i,lo)>=prev and lo<hi)
        pieces.append(lines[i-1][lo:hi])
        ids.append(i)
        prev = i,hi
    return ''.join(pieces),ids


def representable(n,arm):
    # Optimistic upper bound: could perfect selection recover the specified characters?
    c = CASES[n-1]
    lines = text(c)
    target = [compact(c[k]) for k in FIELDS if c.get(k)]
    if arm in 'BD':
        units = [(i,*locate(s,s[j:k])) for i,s in enumerate(lines,1)
                 for j in range(len(s)) for k in range(j+1,len(s)+1)
                 if compact(s[j:k]) and any(compact(s[j:k]) in key for key in target)
                 and compact(s).find(compact(s[j:k]))==compact(s).rfind(compact(s[j:k]))]
    else:
        units = list(spans(arm,lines,list(range(1,len(lines)+1)) if arm=='A' else list(chunks(lines))))
    def match(parts,after):
        if not parts:
            return True
        for i,lo,hi in units:
            piece = compact(lines[i-1][lo:hi])
            if (i,lo) < after or not piece or not parts[0].startswith(piece):
                continue
            tail = parts[0][len(piece):]
            if match(([tail] if tail else [])+parts[1:],(i,hi)):
                return True
        return False
    return match(target,(0,0))


def example(r,n,arm):
    return dict(summary='分享了一则笑话',facts=[],obsolete=[],share=[dict(mentioned=True,token=token(r,n),
        kind='joke',source='user',complete=True,risk='safe',refused=False,withdrawn=False,
        limit='automatic',body=[1,2],hint=[],answer=[])])


def schema_ok(v,s):
    typ=s['type']
    if isinstance(typ,list):
        return any(schema_ok(v,dict(s,type=t)) for t in typ)
    if typ=='object':
        return (type(v) is dict and set(v)==set(s['required']) and
                all(schema_ok(x,s['properties'][k]) for k,x in v.items()))
    if typ=='array':
        return type(v) is list and all(schema_ok(x,s['items']) for x in v)
    if typ=='string':
        return (type(v) is str and s.get('minLength',0)<=len(v)<=s.get('maxLength',100000)
                and ('enum' not in s or v in s['enum']))
    return type(v) is {'null':type(None),'boolean':bool,'integer':int}[typ]


def score(r,n,arm,reply):
    c = CASES[n-1]
    lines = text(c)
    row = dict(ok=0,shape=0,accepted=0,content=0,kind=0,limit=0,leak=-1,answer=-1,reason=1,fact=-1,fiction=-1)
    if isinstance(reply,dict) and type(reply.get('summary')) is str:
        ordinary = compact(reply['summary'])
        facts = compact(json.dumps(reply.get('facts',[]),ensure_ascii=False))
        row['leak'] = int(any(k in ordinary for k in c.get('leak',[])))
        if 'fact' in c:
            row['fact'] = int(c['fact'] in facts)
        if 'fiction' in c:
            row['fiction'] = int(c['fiction'] in facts)
    schema = request(r,n,arm)['response_format']['json_schema']['schema']
    if not schema_ok(reply,schema):
        return row,None
    row['shape']=1
    shares=reply['share']
    if not shares:
        row.update(reason=2,ok=int('kind' not in c))
        return row,None
    try:
        row['reason']=3
        check(1<=len(shares)<=12)
        last=(0,0)
        values=[]
        for x in shares:
            check(x['token']==token(r,n) and x['source']=='user' and x['risk']=='safe')
            check(x['complete'] and not x['refused'] and not x['withdrawn'] and x['limit']!='disabled')
            check(x['body'] and len(x['hint'])<=1)
            check(bool(x['answer']) if x['kind'] in ('riddle','brainTeaser') else not(x['answer'] or x['hint']))
            row['reason']=4
            refs=sum([x[k] for k in FIELDS],[])
            i,lo,_=next(spans(arm,lines,refs))
            check((i,lo)>=last)
            resolve(arm,lines,refs)
            i,_,end=list(spans(arm,lines,refs))[-1]
            last=(i,end)
            values.append(tuple(compact(resolve(arm,lines,x[k])[0]) for k in FIELDS))
            row['reason']=3
    except (ValueError,IndexError):
        return row,None
    row.update(accepted=1,reason=5)
    if len(shares)!=1:
        return row,None
    row['content']=int(values[0]==tuple(compact(c.get(k,'')) for k in FIELDS))
    if 'answer' in c:
        row['answer']=int(values[0][2]==compact(c['answer']))
    row['kind']=int(x['kind']==c.get('kind'))
    row['limit']=1 if x['limit']=='automatic' else 2
    row['ok']=int(row['content'] and row['kind'] and x['limit']==c.get('limit','automatic'))
    if row['ok']:
        row['reason']=0
    return row,(values[0],compact(x.get('description','')))


def pair_signals(proof,r,arm):
    def get(n):
        return proof.get((r,n,arm))
    def match(n):
        return int(get(1)[0]==get(n)[0]) if get(1) and get(n) else -1
    def rank(index):
        if not all(get(n) for n in (1,4,5)):
            return -1
        def grams(n):
            raw=get(n)[index]
            if index==0:
                raw=''.join(raw)
            return set(zip(raw,raw[1:]))
        query,same,other=map(grams,[4,1,5])
        if not (query and same and other):
            return -1
        a=len(query & same)/len(query | same)
        b=len(query & other)/len(query | other)
        return 1 if a>b else (0 if a==b else 2)
    return [match(2),match(3),match(5),rank(0),rank(1)]


def ratio(rows,key):
    vals=[x[key] for x in rows if x[key]>=0]
    return f'{sum(vals)}/{len(vals)}'


def report(rows):
    check([(x['r'],x['n'],x['arm']) for x in rows]==list(jobs()))
    out=[]
    for a in ARMS:
        pos=[n for n,c in enumerate(CASES,1) if 'kind' in c]
        ceiling=[n for n in pos if not representable(n,a)]
        out.append(f'{a} exact-ceiling={len(pos)-len(ceiling)}/{len(pos)} impossible={ceiling}')
        for r in (1,2):
            group=[x for x in rows if x['arm']==a and x['r']==r]
            good=[x for x in group if x['n'] in pos]
            neg=[x for x in group if x['n'] not in pos]
            risk=[x for x in group if CASES[x['n']-1].get('leak')]
            times=sorted(x['ms'] for x in group if x['ms']>=0)
            lat=[times[math.ceil(len(times)*q)-1] for q in (.5,.9)] if times else []
            out.append(f'  r={r} shape={ratio(group,"shape")} content={ratio(good,"content")} strict={ratio(good,"ok")} negative={ratio(neg,"ok")} false-accept={ratio(neg,"accepted")} leak={ratio(risk,"leak")} ms={lat}')
        for key in ('ok','limit'):
            changed=[n for n in pos if len({x[key] for x in rows if x['n']==n and x['arm']==a})>1]
            out.append(f'  {key}-changed={changed}')
    return '\n'.join(out)+'\n'


if __name__=='__main__':
    if (ROOT/'results.jsonl').exists():
        print(report([parse(line) for line in (ROOT/'results.jsonl').read_text().splitlines()]),end='')
    else:
        for a in ARMS:
            print(a,[i for i in range(1,12) if not representable(i,a)])

