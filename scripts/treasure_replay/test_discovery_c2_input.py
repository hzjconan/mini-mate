import unittest
import discovery_bc_input as old
import discovery_c2_input as trial


class C2InputTests(unittest.TestCase):
    def test_control_is_identical(self):
        for n in range(1,61):
            self.assertEqual(trial.payload(n,'C'),old.payload(n,'C'))
            src=old.request(n,'C')
            src['messages'][0]['content']=old.m.request(n-1,0)['messages'][0]['content']+'\n'+trial.RULE
            self.assertEqual(trial.request(n,'C2'),src)

    def test_only_the_approved_prompt(self):
        self.assertIn('正在或曾经向小瓜讲述',trial.RULE)
        self.assertNotIn('无需',trial.RULE)
        self.assertNotIn('原创性',trial.RULE)
        self.assertNotIn('重温',trial.RULE)
        self.assertIn('75 表示很可能在分享',trial.RULE)
        self.assertEqual(trial.RULE.count('treasureProbability'),1)
        with self.assertRaises(ValueError):
            trial.request(1,'B')

    def test_two_rounds_balanced(self):
        seq=list(trial.jobs())
        self.assertEqual(len(seq),240)
        self.assertEqual(len(set(seq)),240)
        self.assertEqual(len(set(trial.inputs())),240)
        for i in range(0,240,2):
            self.assertEqual(seq[i][:2],seq[i+1][:2])
        for n in range(1,61):
            order=[a for _,i,a in seq if i==n]
            self.assertEqual(order[:2],order[2:][::-1])
            self.assertEqual(set(order),{'C','C2'})
        for r in (1,2):
            self.assertEqual(sum(t==r and a=='C' for t,_,a in seq[::2]),30)
