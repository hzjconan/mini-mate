"""Offline paired replay, no persisted response text."""
import json
import cue_input as cue
from replay import checked, require, percentiles

FROZEN='c96cb3554dbc6a0befb5824247313d1103058c976e044deb758f7685ae4249dd'
ARCHIVE='f1055779ee9b74a6b7e5b92808c6b6668db6fadaa96084304f69ae3dbd2ec75a'


def report():
    root=cue.ROOT
    for name,digest in [('frozen',FROZEN),('archive',ARCHIVE)]:
        manifest=checked((root/(name+'.sha256')).read_bytes(),digest)
        for line in manifest.splitlines():
            code,path=line.split()
            checked((root/path).read_bytes(),code)
    require(cue.inputs()==(root/'inputs.txt').read_text().splitlines(),'inputs')
    jobs=list(cue.jobs())
    require([f'{i} {a}' for i,a in jobs]==(root/'events.txt').read_text().splitlines(),'events')
    rows=list(map(json.loads,(root/'results.jsonl').read_text().splitlines()))
    require([(r['i'],r['a']) for r in rows]==jobs and len(rows)==20,'order')
    require(all(r['completed']==1 and r['chars']>0 and 0<=r['first']<=r['ms'] for r in rows),'response')
    out=cue.tally(json.loads((root/'ratings.json').read_text()))
    for a in (0,1):
        out['AB'[a]]={k:percentiles([r[k] for r in rows if r['a']==a])
                       for k in ('chars','first','ms','prompt','tokens')}
    return out


if __name__=='__main__':
    print(json.dumps(report(),sort_keys=True))
