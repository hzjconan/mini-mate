from answer_dev import signals, r, json

def measure(case,text):
    data=json.loads(case[2])
    def windows(v):
        v=r.normalize(v)
        return {v[i:i+4] for i in range(len(v)-3)}
    common=windows(data['用户原话'])
    return dict(chars=len(text),flags=signals(case,text),
                copied=[len((windows(d)-common)&windows(text)) for d in data['共同记忆']])
