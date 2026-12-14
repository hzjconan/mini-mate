"""Offline descriptive repetition signals. Never infer semantic novelty from wording."""
from difflib import SequenceMatcher
import re
from replay import normalize, require


def clean(text):
    return normalize(re.sub(r'</?(?:user|emo|act|cmd)(?::[^<>]*)?>','',text))


def compare(item, history):
    """Return trigram Jaccard in thousandths, longest common run and common suffix."""
    def grams(s):
        return {s[i:i+3] for i in range(len(s)-2)}
    out=[]
    a=grams(item)
    for earlier in history:
        b=grams(earlier)
        union=a|b
        j=round(1000*len(a&b)/len(union)) if union else 1000*int(item==earlier)
        run=SequenceMatcher(None,item,earlier,autojunk=False).find_longest_match().size
        suffix=0
        for x,y in zip(reversed(item),reversed(earlier)):
            if x!=y:
                break
            suffix+=1
        out.append([j,run,suffix])
    return out


def recurrence(ids):
    require(all(type(i) is int and i>0 for i in ids),'use positive group IDs only')
    last={}
    positions=[]
    distances=[]
    for pos,group in enumerate(ids,1):
        if group in last:
            positions.append(pos)
            distances.append(pos-last[group])
        last[group]=pos
    windows=max(0,len(ids)-2)
    return dict(n=len(ids),unique=len(last),repeat_positions=positions,
                first_repeat=positions[0] if positions else None,
                distances=distances,adjacent=distances.count(1),windows=windows,
                window_starts=[i+1 for i in range(windows) if len(set(ids[i:i+3]))<3])
