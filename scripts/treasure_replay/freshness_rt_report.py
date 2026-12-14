"""S-A: server-managed text turns on the real-time endpoint."""
import json
import freshness_report as baseline
import freshness_rt_input as trial

FROZEN='7fc757d8b6c006c3c248d1ac2560e8033df2bc84cc67585caf90685fe0ac2971'
ARCHIVE='a173d7926140f84836dfe45e799a2e13b73c0ab839928e2220b95c2a84195176'


def report():
    rows=baseline.read(trial.ROOT,trial.PLAN,trial.inputs,trial.jobs,FROZEN,ARCHIVE,
                       optional_usage=True)
    result=baseline.summarize(rows)
    result['missing_usage']=[[r['t'],r['s'],r['i']] for r in rows
                             if None in (r['prompt'],r['tokens'])]
    # Exploratory: distinguish repeated openings from local repetitions.
    openings=[r for r in rows if r['i']==1 and r['group']]
    result['first_pairs']=dict(n=len(openings)*(len(openings)-1)//2,
                               flagged=[p for p in result['flags'].get('across',[])
                                        if p[1]==p[3]==1])
    result['nearby']=[p for key,pairs in result['flags'].items() if key!='across'
                      for p in pairs if p[3]-p[1]<=2]
    return result


if __name__=='__main__':
    print(json.dumps(report(),sort_keys=True))
