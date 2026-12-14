import unittest
import listen_input as l


class Listening(unittest.TestCase):
    def test_pairs(self):
        jobs=list(l.jobs())
        self.assertEqual(len(jobs),112)
        for i in range(28):
            a,b=[l.frames(i,arm) for arm in (0,1)]
            self.assertEqual(a[1:],b[1:])
            self.assertNotIn('tools',a[0]['session'])
            self.assertEqual(b[0]['session']['instructions'].replace(chr(10)+l.TOOL,''),a[0]['session']['instructions'])
            self.assertEqual(l.DIALOG[i][-1][1],'用户')
            self.assertEqual(len(b[0]['session']['tools']),1)
        self.assertEqual(sorted(jobs),sorted((t,i,a) for t in (1,2) for i in range(1,29) for a in (0,1)))

    def test_tool(self):
        call=dict(name='propose_share',call_id='x',arguments='{"kind":1,"body":[1,3],"answer":0,"original":0}')
        self.assertEqual(l.measure(0,'',[call],1)['pred'],[1,[1,3],0,0])
        self.assertEqual(l.measure(0,'',[call,call],2)['error'],1)
        self.assertEqual(l.measure(0,'',[dict(call,name='x')],1)['error'],1)
        self.assertEqual(l.measure(25,'',[call],1)['error'],1)
        self.assertEqual(l.measure(0,'<emo:happy>',[],0)['visible'],0)
        self.assertEqual(l.measure(27,'蝙蝠',[],0)['leak'],1)

    def test_joint(self):
        import listen_report as rep
        row=dict(id=1,pred=[3,[1],3,0],visible=1,before=1,completed=1)
        self.assertTrue(rep.joint(row))
        for key in ('visible','before','completed'):
            self.assertFalse(rep.joint(dict(row,**{key:0})))
        self.assertFalse(rep.joint(dict(row,pred=None)))

    def test_archive(self):
        import listen_report as rep
        rows=rep.read()
        groups=[rep.summary([r for r in rows if r['a'] and r['t']==t]) for t in (1,2)]
        self.assertEqual([g['joint'] for g in groups],[8,2])
        self.assertEqual([g['risk'] for g in groups],[[],[]])
        self.assertEqual([g['visible'] for g in groups],[28,28])
