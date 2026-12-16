"""Static developer comparison with an offline slider and no conversation text."""
import json
import discovery_c2_report as rep
from discovery_c2_input import ROOT
from discovery_bc_report import arm_rows, gates


def data(rows):
    groups = [arm_rows(rep.bc.read(),'C'),arm_rows(rows,'C'),arm_rows(rows,'C2')]
    def at(group,k):
        observed = gates(group,k)
        return [observed['counts'],*observed['per_round'],len(observed['flips'])]
    return dict(values=[[at(g,k) for g in groups] for k in range(1,101)],
                missing=sum(not x['valid'] for x in rows))


def render(rows):
    # Reuse only the original layout. All three series now have numeric scores.
    source = (ROOT.parent/'discovery_bc'/'view.html.in').read_text()
    head = source.split('<main>')[0].replace('分享发现阈值对照','C 与 C2 的分享发现对照')
    body = (ROOT/'view.html.in').read_text()
    return head + body.replace('@@DATA@@',json.dumps(data(rows),separators=(',',':')))


if __name__=='__main__':
    print(render(rep.read()),end='')

