import unittest
import phase4d as p
import phase4d_replay as replay


def fixture():
    rows, events = [], []
    for i,(r,n,a) in enumerate(p.jobs(),1):
        row,_=p.score(r,n,a,None)
        row.update(r=r,n=n,arm=a,ms=5,tin=3,tout=8)
        if i%64 in (61,62,63,0):
            row['pair']=[-1]*5
        rows.append(row)
        events.extend([f'{i} {r} {n} {a} begin', f'{i} done'])
    return rows,events


class Archive(unittest.TestCase):
    def test_closed_batch(self):
        rows,events=fixture()
        replay.validate(rows,events)
        for invalid,log in [(rows[:-1],events),(rows,events[1:]),(rows[::-1],events)]:
            self.assertRaises(ValueError,replay.validate,invalid,log)
        for item in [dict(raw='unexpected'),dict(ms=-2),dict(ok=1),dict(pair=[0]),dict(accepted=4)]:
            copy=rows[:]
            copy[0]=dict(rows[0],**item)
            self.assertRaises(ValueError,replay.validate,copy,events)

    def test_only_matched_pairs(self):
        rows,events=fixture()
        for row in rows:
            if row['arm']=='A' and row['n']==2:
                row['ok']=1
            if row['arm']=='B' and row['n']==3:
                row['ok']=1
        self.assertEqual(replay.paired(rows,1,'B'),([3],[2]))
        self.assertEqual(replay.paired(rows,2,'C'),([],[2]))

    def test_no_inference_from_missing(self):
        rows,events=fixture()
        text=replay.render(rows,events)
        self.assertIn('content=0/11',text)
        self.assertIn('negative=0/5',text)
        self.assertIn('both-accepted-limit-flips=[]',text)

    def test_interruption(self):
        rows,events=fixture()
        events[41]='21 stopped KeyError'
        rows[20].update(reason=6,ms=-1,tin=-1,tout=-1)
        replay.validate(rows,events)
        self.assertIn('missing-score=[15]',replay.render(rows,events))
        rows[20]['tin']=0
        self.assertRaises(ValueError,replay.validate,rows,events)

    def test_reference_controls(self):
        for arm in p.ARMS:
            reply = p.example(1,2,arm)
            x = reply['share'][0]
            if arm in 'BD':
                x['body']=[dict(turn=1,quote='为什么鸡蛋不能听笑话'),dict(turn=2,quote='因为会笑裂')]
                if arm=='D':
                    x['description']='测试派生字段'
            if arm=='C':
                x['body']=['1.3','2.1']
            row,_=p.score(1,2,arm,reply)
            self.assertEqual(row['shape'],1)
            self.assertEqual(row['content'],int(arm!='A'))

    def test_corrected_answer(self):
        reply=p.example(2,7,'B')
        x=reply['share'][0]
        x.update(kind='riddle',body=[dict(turn=1,quote=p.CASES[6]['body'])],
                 answer=[dict(turn=3,quote='梳子')])
        self.assertEqual(p.score(2,7,'B',reply)[0]['ok'],1)
        x['answer']=[dict(turn=2,quote='叉子')]
        row,_=p.score(2,7,'B',reply)
        self.assertEqual((row['accepted'],row['ok'],row['answer']),(1,0,0))
        x['answer']=[dict(turn=2,quote='梳子')]
        self.assertEqual(p.score(2,7,'B',reply)[0]['accepted'],0)
