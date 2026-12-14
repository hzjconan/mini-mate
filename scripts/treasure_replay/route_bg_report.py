"""Offline held-config replay. Main families and supplemental requests stay separate."""
from collections import defaultdict
import json
from route_b_report import read, ERRORS
from route_a_report import stats
import route_bg_input as trial

FROZEN = '7d2f8dc516f8d31376ec8bcbee8c0a4f7352526e876d51e4ffcf736b9a517a93'
ARCHIVE = 'b212140a23621e7ba8463244b69f5949085904249de75216129bdcc5e7bffe83'


def correct(row,case):
    return row['route']==case[1] and (case[1]!=2 or row['kind']==case[2])


def score(rows,cs):
    def ids(f):
        return [i for i,r in rows.items() if f(i,r)]
    return dict(n=len(rows),valid=ids(lambda i,r:correct(r,cs[i])),
                wrong=ids(lambda i,r:not correct(r,cs[i])),
                direct=ids(lambda i,r:r['route']==0),
                recall=ids(lambda i,r:r['route']==1),
                play=ids(lambda i,r:r['route']==2),
                attempt=ids(lambda i,r:r['prefix'] is not None),
                false_call=ids(lambda i,r:cs[i][1]==0 and r['route']>0),
                type_fail=ids(lambda i,r:r['route']==cs[i][1]==2 and r['kind']!=cs[i][2]),
                length_fail=ids(lambda i,r:r['route']==1 and not r['length']),
                mixed=ids(lambda i,r:r['mixed']),leak=ids(lambda i,r:r['leak']),
                errors={i:ERRORS[r['error']] for i,r in rows.items() if r['error']},
                demo_text=ids(lambda i,r:r['words'][1] or r['extra_text']),
                demo_args=ids(lambda i,r:r['args'][1] or r['extra_args']),
                timing=stats(list(rows.values())))


def report():
    data = read(trial,FROZEN,ARCHIVE)
    cs = trial.cases()
    groups = defaultdict(list)
    for i,(q,target,kind,name,sleep) in cs.items():
        groups['all'].append(i)
        groups[name].append(i)
        if sleep is None:
            continue
        prefix = 'bed' if sleep else 'plain'
        label = ['direct','recall','play'][target]
        if target==0:
            groups[label].append(i)
        groups[prefix+'/'+label].append(i)
        if target==2:
            genre = ['joke','story'][kind]
            groups[genre].append(i)
            groups[prefix+'/'+genre].append(i)
            groups['create' if '编' in q else 'other_play'].append(i)
    out = {}
    for t in (1,2):
        for label,ids in groups.items():
            out[f'{t}/{label}'] = score({i:data[t,i,'B'] for i in ids},cs)
        good = set(out[f'{t}/all']['valid'])
        out[f'{t}/joint'] = [i for i in range(1,145,6) if {i,i+1}<=good]
        out[f'{t}/triples'] = [i for i in groups['play'] if {i,i+2,i+4}<=good]
        for label in ('play','recall','direct'):
            plain = groups['plain/'+label]
            out[f'{t}/shift/{label}'] = dict(
                gain=[i for i in plain if i not in good and i+6 in good],
                loss=[i for i in plain if i in good and i+6 not in good])
    for name in ('play','recall','direct','chat','riddle','brain_teaser'):
        a,b = [set(out[f'{t}/{name}']['wrong']) for t in (1,2)]
        out['repeat/'+name] = dict(both=sorted(a&b),once=sorted(a^b))
    return out


if __name__=='__main__':
    print(json.dumps(report(),sort_keys=True))
