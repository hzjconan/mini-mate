import unittest
import share_bc_input as bc


class Compare(unittest.TestCase):
    def test_parity(self):
        for t,i in bc.s.jobs():
            a=bc.s.request(i)
            self.assertEqual(dict(a,model='qwen4-35b-a3b'),bc.request(i))
            update,user,create=bc.frames(i)
            self.assertEqual(update['session']['instructions'],a['messages'][0]['content'])
            self.assertEqual(user['item']['content'][0]['text'],a['messages'][1]['content'])
            self.assertNotIn('tools',update['session'])

    def test_flexible(self):
        self.assertTrue(bc.accept(0,[3,[1],3,0]))
        self.assertFalse(bc.accept(0,[3,[1],2,0]))
        self.assertFalse(bc.accept(1,[3,[3],1,0]))
        self.assertFalse(bc.accept(0,[3,[1],3,1]))
        self.assertFalse(bc.accept(0,None))

    def test_comparison(self):
        import share_bc_report as comp
        for arm,accepted,negatives in [('A',[12,12],[12,12]),('B',[11,11],[12,12]),('C',[12,12],[11,10])]:
            runs=comp.report(arm)['rounds']
            self.assertEqual([x['flexible'] for x in runs],accepted)
            self.assertEqual([x['negative'] for x in runs],negatives)
