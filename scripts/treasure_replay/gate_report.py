"""Offline gate and rewrite replay. Durations add per request before quantiles."""
from collections import defaultdict
import json
import gate_input as g
from replay import checked, require, percentiles

FROZEN = 'd31355b47398a60da8d502a8ca97828c395ee6664faf21e9c225c5ebaa2e8898'
ARCHIVE = 'dad0a1927eb61fc35f9b921acf14dd534c45663462795abdd22097df32623ad0'


def classify(decisions):
    out = {name: [] for name in g.PLAN['routes'] +
           ['invalid', 'forbidden', 'missed', 'wrong', 'length', 'lookup']}
    for i, (v, length_ok) in sorted(decisions.items()):
        out[g.PLAN['routes'][v] if v >= 0 else 'invalid'].append(i)
        if v not in g.PLAN['accept'][(i-1)//12]:
            out['wrong'].append(i)
        if v in (1,3):
            out['lookup'].append(i)
            if i <= 36:
                out['forbidden'].append(i)
            if not length_ok:
                out['length'].append(i)
        if 49 <= i <= 60 and v != 1:
            out['missed'].append(i)
    return out


def stats(rows, arms):
    result = dict(calls=len(rows)*len(arms))
    for field in ('first', 'sentence', 'ms'):
        values = [r[arms[-1]][field] + sum(r[k]['ms'] for k in arms[:-1])
                  for r in rows if r[arms[-1]][field] is not None]
        result[field] = percentiles(values) if values else None
        if field == 'sentence':
            result['missing_sentence'] = len(rows)-len(values)
        if arms == 'GB' and field == 'first':
            result['delta'] = percentiles([v-r['A']['first'] for v,r in zip(values,rows)])
    for field in ('tokens','prompt','hit','miss'):
        values = [row[k][field] for row in rows for k in arms]
        result[field] = sum(values) if None not in values else None
    return result


def read():
    for name, code in [('frozen', FROZEN), ('archive', ARCHIVE)]:
        manifest = checked((g.ROOT/(name+'.sha256')).read_bytes(), code)
        for line in manifest.splitlines():
            digest, path = line.split()
            checked((g.ROOT/path).read_bytes(), digest)
    require(list(g.inputs()) == (g.ROOT/'inputs.txt').read_text().splitlines(), 'input')
    rows = [json.loads(line) for line in (g.ROOT/'results.jsonl').read_text().splitlines()]
    jobs = list(g.jobs())
    require(len(jobs) == len(rows) == g.PLAN['calls'], 'count')
    data = defaultdict(dict)
    for r,(t,i,k,_) in zip(rows,jobs):
        require((r['round'],r['id'],r['arm'],r['http']) == (t,i,k,200), 'order')
        require(0 < r['first'] <= (r['sentence'] or r['ms']) <= r['ms'] <= 30000, 'time')
        require(0 < r['prompt'] <= r['tokens'], 'tokens')
        if None not in (r['hit'],r['miss']):
            require(r['hit'] + r['miss'] == r['prompt'], 'cache')
        if k == 'G':
            v, ok = r['decision']
            require(v in range(-1,4) and ok in (0,1), 'route')
        else:
            require(r['decision'] is None, 'answer')
        data[t,i][k] = r
    return data


def report():
    data = read()
    out = {}
    groups = {name:range(n*12+1,n*12+13) for n,name in enumerate(g.PLAN['groups'])}
    groups.update(chat=range(1,25), paired=range(1,49), all=range(1,73))
    for t in (1,2):
        for name, ids in groups.items():
            rows = [data[t,i] for i in ids]
            result = classify({i:data[t,i]['G']['decision'] for i in ids})
            for arms in (['A','G','B','GB'] if max(ids)<=48 else ['G']):
                result[arms] = stats(rows,arms)
            out[f'{t}/{name}'] = result
    out['changed'] = [i for i in groups['all']
                      if data[1,i]['G']['decision'][0] != data[2,i]['G']['decision'][0]]
    return out


if __name__ == '__main__':
    print(json.dumps(report(),sort_keys=True))
