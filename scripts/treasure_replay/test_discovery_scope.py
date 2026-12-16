import unittest

import discovery_scope_report as scope


class ScopeReplayTests(unittest.TestCase):
    def test_answers_and_mixed_content(self):
        self.assertEqual(scope.required(8), {1,3})
        self.assertEqual(scope.required(33), {3})
        self.assertEqual(scope.required(4), {1,2,3})
        self.assertRaises(ValueError, scope.required, 53)
        self.assertRaises(ValueError, scope.required, 20)

    def test_window_tradeoffs(self):
        self.assertEqual(scope.outcome(33,None), (False,True,True))
        self.assertEqual(scope.outcome(33,1), (False,False,False))
        self.assertEqual(scope.outcome(8,2), (True,True,False))
        self.assertEqual(scope.outcome(1,1), (True,False,False))

    def test_score_does_not_provide_scope(self):
        rows=[{'id':n, 'score':100, 'valid':1} for n in (4,33,19,20,21,53)]
        x=scope.audit(rows)
        self.assertEqual(x['complete'], 3)
        self.assertEqual(x['labelled'], 2)
        self.assertEqual(x['restricted'], [19,20,21])
        self.assertEqual(x['ambiguous'], [[4,33]])
        self.assertEqual(x['all']['ordinary_fact'],1)
        self.assertEqual(x['last_2']['missing'],1)
        self.assertEqual(x['last_2']['extra'],1)

    def test_no_low_or_missing_score_is_sent(self):
        rows=[{'id':1,'score':39,'valid':1},{'id':33,'score':None,'valid':0}]
        x=scope.audit(rows)
        self.assertEqual(x['complete'],0)
        self.assertEqual(x['all']['exact'],0)
