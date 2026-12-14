"""Paired Qwen R-A2 replay and historical R-A1 classification differences."""
import json
from collections import Counter
from replay import checked, require
import route_a_report as base
import route_a2_input as trial

FROZEN = 'b0f18fdaae6b8e75dd72ad26ff4f9116ccc2638d6fe95e415c34d68cb3081279'
ARCHIVE = '764eb45aee64af0b585c7f64d0d347af0badc6039e5fa1b6c37072cfe5eef728'


def read(trial=trial, frozen=FROZEN, archive=ARCHIVE):
    root = trial.ROOT
    for name, code in [('frozen', frozen), ('archive', archive)]:
        lines = checked((root/(name+'.sha256')).read_bytes(), code)
        for line in lines.splitlines():
            digest, path = line.split()
            checked((root/path).read_bytes(), digest)
    require(list(trial.inputs()) == (root/'inputs.txt').read_text().splitlines(), 'inputs')
    rows = [json.loads(s) for s in (root/'results.jsonl').read_text().splitlines()]
    jobs = list(trial.jobs())
    require(len(rows) == len(jobs) == trial.PLAN['calls'], 'count')
    events = (root/'events.txt').read_text().splitlines()
    require(events == [f'{t} {i} {k}' for t,i,k,_ in jobs], 'events')
    for r in rows:
        require(r['marker'] in range(-1,4) and
                (r['prefix'] is None) == (r['marker'] == -1), 'marker')
        if r['arm'] == 'B' and r['route'] >= 0:
            require(r['marker'] == r['route'], 'validated marker')
    return base.validate(rows, jobs)


def report():
    return summarize(read())


def summarize(data):
    result = base.summarize(data)
    old = base.report()
    for t in (1,2):
        a, b = set(old[t]['wrong']), set(result[t]['wrong'])
        result[t]['gain'] = sorted(a-b)
        result[t]['loss'] = sorted(b-a)
        for n,name in enumerate(trial.base.gate.PLAN['groups']):
            rows = [data[t,i,'B'] for i in range(12*n+1,12*n+13)]
            result[t][name+'_markers'] = dict(Counter(r['marker'] for r in rows))
            result[t][name+'_invalid'] = {r['id']:r['marker'] for r in rows if r['route']==-1}
    return result


if __name__ == '__main__':
    print(json.dumps(report(),sort_keys=True))
