import unittest
import cue_input as cue


class CueTest(unittest.TestCase):
    def test_schedule(self):
        jobs=list(cue.jobs())
        self.assertEqual(len(jobs),20)
        self.assertEqual(sum(a for i,a in jobs[::2]),5)
        self.assertEqual(sorted(i for i,a in cue.BLIND),list(range(10)))
        self.assertEqual(sum(a for i,a in cue.BLIND),5)
        for i in range(10):
            self.assertEqual(jobs[2*i:2*i+2],[(i,i%2),(i,1-i%2)])
            x,y=[cue.frames(i,a) for a in range(2)]
            cfg=y[0]['session']
            self.assertFalse({'temperature','top_k','top_p','seed'} & set(cfg))
            for item in cue.CASES[i][1:]:
                self.assertIn(item,cfg['instructions'])
            cfg['instructions']=cfg['instructions'].split('\n近期内容片段：')[0]
            self.assertEqual(x,y)

    def test_stop(self):
        self.assertEqual(cue.decision(2,0,5,9),'inconclusive')
        self.assertEqual(cue.decision(3,1,5,5),'candidate')
        self.assertEqual(cue.decision(4,2,5,6),'stop')
        self.assertEqual(cue.decision(4,1,5,4),'stop')

    def test_mapping(self):
        rows=[[1+a,2-a,2-a] for i,a in cue.BLIND]
        self.assertEqual(cue.tally(rows)['scores'],[[10,0,0,0],[0,10,10,10]])
        rows[0][0]=0
        with self.assertRaises(ValueError):
            cue.tally(rows)
