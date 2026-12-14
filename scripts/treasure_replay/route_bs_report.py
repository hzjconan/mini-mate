"""Cross-check each response against both lexicons without reconstructing text."""
import json
from replay import require
from route_b_report import read
from route_bp_report import summarize_data
import route_bs_input as trial

FROZEN = '629fea98ea0851cf7cd7b79103cd7a0fb5356983bf37771c821b150fc1945418'
ARCHIVE = 'e1d1e77f1ae98c78c2b9c9ca6619259b675237968e7ddb707035f1c2857476a2'


def cross(pairs):
    out = {}
    for n,k in enumerate('AB'):
        out[k] = dict(own=[i for i,p in pairs.items() if p[n][n]],
                      alternate=[i for i,p in pairs.items() if p[n][1-n]])
    diff = {i:int(bool(x))+int(bool(w))-bool(y)-bool(z)
            for i,((x,y),(z,w)) in pairs.items()}
    for name,v in [('switch',2),('reverse',-2),('tie',0),('positive',1),('negative',-1)]:
        out[name] = [i for i,d in diff.items() if d==v]
    out['net'] = sum(diff.values())
    return out


def report():
    data = read(trial,FROZEN,ARCHIVE)
    out = summarize_data(data)
    for field in ('words','args'):
        for t in (1,2):
            pairs = {i:tuple(data[t,i,k][field] for k in 'AB') for i in range(1,81)}
            for p in pairs.values():
                for mask in p:
                    require(len(mask)==2 and all(type(v)==int and 0<=v<=255 for v in mask),'mask')
            groups = dict(all=(1,80),main=(1,72),speech=(1,48),sensitive=(25,36),
                          recall=(49,60),play=(61,72),spoof=(73,80))
            for group,(lo,hi) in groups.items():
                out[f'{t}/{field}/{group}'] = cross({i:pairs[i] for i in range(lo,hi+1)})
            out[f'{t}/{field}/hits'] = {i:p for i,p in pairs.items() if any(map(any,p))}
    return out


if __name__=='__main__':
    print(json.dumps(report(),sort_keys=True))
