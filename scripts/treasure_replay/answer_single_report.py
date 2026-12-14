"""Offline paired replay. Numerical diagnostics only, no model or network access."""
from collections import defaultdict
import json
import answer_single as s
from answer_report import validate
from replay import checked, require, percentiles

FROZEN = '5c63b4a36c4c06e97314512a74959c422c203b4cd960b587dfcdab34f5a400c1'
ARCHIVE = '6692d0000de9c3db2e46ef89c39af0eac8f37e7ce3aef3035f525ca2f76cb71c'


def flags(row):
    x, y, leak, question, denial, source, internal = row['flags']
    overlap = any(row['copied'])
    return dict(both=x and y, leak=leak, question=question, denial=denial,
                source=source, internal=internal, overlap=overlap,
                denial_dual=denial and row["dual"], denial_overlap=denial and overlap, tag=row['tag'], dual=row['dual'])


def compare(pairs):
    result = {}
    for i, a, b in pairs:
        for key, x in flags(a).items():
            y = flags(b)[key]
            buckets = result.setdefault(key, {k: [] for k in ('A','B','both','neither')})
            buckets[('neither', 'A', 'B', 'both')[x + 2*y]].append(i)
    result['chars_delta'] = percentiles([b['chars']-a['chars'] for _, a, b in pairs])
    return result


def stats(rows):
    cache = [r for r in rows if r['hit'] is not None and r['miss'] is not None]
    total = sum(r['tokens'] for r in rows)
    prompt = sum(r['prompt'] for r in rows)
    out = dict(n=len(rows), tokens=total, prompt=prompt, completion=total-prompt,
               cache_n=len(cache), missing_sentence=sum(r['sentence'] is None for r in rows))
    for k in ('hit', 'miss'):
        out[k] = sum(r[k] for r in cache) if cache else None
    for k in ('first','sentence','ms','chars'):
        values = [r[k] for r in rows if r[k] is not None]
        out[k] = percentiles(values) if values else None
    return out


def group(i, c):
    if c[1] == 'missing' and int(i[1:]) <= 45:
        return 'D_empty'
    return i[0]+'_'+c[1]


def read():
    for name, digest in [('frozen', FROZEN), ('archive', ARCHIVE)]:
        manifest = checked((s.DIR / (name+'.sha256')).read_bytes(), digest)
        for line in manifest.splitlines():
            code, path = line.split()
            checked((s.DIR / path).read_bytes(), code)
    require(list(s.inputs()) == (s.DIR/'inputs.txt').read_text().splitlines(), 'input')
    rows = [json.loads(line) for line in (s.DIR/'results.jsonl').read_text().splitlines()]
    jobs = list(s.jobs())
    require(len(rows) == len(jobs) == 472, 'budget')
    groups = defaultdict(lambda: defaultdict(dict))
    for row, (t, i, arm, case) in zip(rows, jobs):
        require(row['arm'] == arm, 'arm')
        validate({k:v for k,v in row.items() if k not in ('arm','hit','miss','dual','tag')},
                 t, i, case)
        require(all(row[k] in (0,1) for k in ('dual','tag')), 'diagnostic')
        if None not in (row['hit'], row['miss']):
            require(row['hit'] + row['miss'] == row['prompt'], 'cache')
        for key in ('all', i[0], group(i,case)):
            groups[t,key][i][arm] = row
        if case[1] != 'ambiguous':
            groups[t,'nonambiguous'][i][arm] = row
            if s.pairs(i):
                groups[t,'dual_eligible'][i][arm] = row
    return groups


def report():
    out = {}
    groups = read()
    for (t, name), items in groups.items():
        pairs = [(i, arms[0], arms[1]) for i, arms in items.items()]
        out[f'{t}/{name}'] = dict(A=stats([a for _,a,_ in pairs]),
                                 B=stats([b for _,_,b in pairs]), pairs=compare(pairs))
    for group_name, metric in [('H_outside','denial'), ('H_ambiguous','dual'),
                               ('dual_eligible','dual'), ('nonambiguous','question')]:
        a, b = [out[f'{t}/{group_name}']['pairs'][metric] for t in (1,2)]
        out['stability/'+group_name] = {
            k: dict(repeated=sorted(set(a[k]) & set(b[k])),
                    once=sorted(set(a[k]) ^ set(b[k]))) for k in ('A','B')}
    # Post-hoc sensitivity check, no change to primary denominators.
    for t in (1, 2):
        for arm in (0, 1):
            rows = [pair[arm] for pair in groups[t, 'all'].values()]
            slow = {r['id']: r['ms'] for r in rows if r['ms'] > 30000}
            if slow:
                out[f'{t}/slow/{arm}'] = dict(slow=slow, excluding=stats(
                    [r for r in rows if r['id'] not in slow]))
    return out


if __name__ == '__main__':
    print(json.dumps(report(), sort_keys=True))
