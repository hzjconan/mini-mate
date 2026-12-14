"""R-A3 replay. Gain and loss inherit the comparison to R-A1."""
from collections import defaultdict
import json
from replay import require
import route_a2_report as old
import route_a3_input as trial

FROZEN = '6c4c74f87637b5d991c3531a5f1676d8d033522ebc5da77c50a47ba20cfd57d8'
ARCHIVE = '3f73ab4b88c966532c59b0cfd34df97aca8d5a84af9b947f7af4aa970d5bab31'


def report():
    data = old.read(trial, FROZEN, ARCHIVE)
    result = old.summarize(data)
    previous = old.report()
    labels = trial.PLAN['errors']
    for t in (1,2):
        a, b = set(previous[t]['wrong']), set(result[t]['wrong'])
        result[t]['gain_vs_a2'] = sorted(a-b)
        result[t]['loss_vs_a2'] = sorted(b-a)
        errors = defaultdict(list)
        for i in range(1,77):
            row = data[t,i,'B']
            code = row['error']
            require(code in range(len(labels)) and (code==0)==(row['route']>=0), 'error')
            if code and i <= 72:
                errors[labels[code]].append(i)
        result[t]['errors'] = dict(errors)
    return result


if __name__ == '__main__':
    print(json.dumps(report(),sort_keys=True))
