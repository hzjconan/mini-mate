"""Describe which punchline families account for baseline repeats. No model calls."""
from collections import Counter
import json
import sampling_cross_report as cross
from replay import checked, require


def report():
    trial = cross.trial
    scores = json.loads(checked((trial.ROOT/'ratings.json').read_bytes(), cross.RATINGS))
    baseline = cross.human(scores)['A']
    groups, labels = [], {}
    for slot, row in zip(trial.blind(), scores):
        groups.append(groups[row[-1]-1] if row[-1] else len(groups)+1)
        labels[slot] = groups[-1]
    ids = [labels[t,i,k] for t,i,k,_ in trial.jobs() if k == 'A']
    top = Counter(ids).most_common(1)[0][0]
    counts = []
    for start in (0, 20):
        seq = ids[start:start+20]
        adjacent = [x for x,y in zip(seq, seq[1:]) if x == y]
        windows = [Counter(seq[i:i+3]).most_common(1)[0] for i in range(18)]
        repeats = [x for x,n in windows if n > 1]
        counts.append([seq.count(top), len(adjacent), adjacent.count(top),
                       len(repeats), repeats.count(top)])
    total = list(map(sum, zip(*counts)))
    require(total[0:2] == [baseline['max_family'], baseline['adjacent']]
            and total[3] == baseline['windows'], 'baseline mismatch')
    return counts, total


if __name__ == '__main__':
    print(report())
