"""Emit a self-contained numeric comparison. No example text goes into the HTML."""
import json
from pathlib import Path

import discovery_bc_report as report


def data(rows):
    def at(group,k):
        result=report.gates(group,k)
        return [result['counts'],*result['per_round'],len(result['flips'])]
    series={'A':at(report.historical(),40)}
    for arm in 'BC':
        group=report.arm_rows(rows,arm)
        series[arm]=[at(group,k) for k in range(1,101)]
    series['missing']=sum(1 for x in rows if not x['valid'])
    return series


def render(rows):
    path=Path(__file__).resolve().parent/'discovery_bc'/'view.html.in'
    return path.read_text().replace('@@DATA@@',json.dumps(data(rows),separators=(',',':')))


if __name__=='__main__':
    print(render(report.read()),end='')

