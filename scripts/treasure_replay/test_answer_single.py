import unittest
import json
import answer_single as s


class Single(unittest.TestCase):
    def test_design(self):
        jobs = list(s.jobs())
        self.assertEqual(len(jobs), 472)
        self.assertEqual(len(set(c[2] for _, _, _, c in jobs)), 118)
        first = {}
        for (t, i, a, c), (u, j, b, d) in zip(jobs[::2], jobs[1::2]):
            self.assertEqual((t, i, a, c), (u, j, 1-b, d))
            if t == 1:
                first[i] = a
            else:
                self.assertNotEqual(first[i], a)
            if i.startswith('H'):
                self.assertEqual(len(json.loads(c[2])['共同记忆']), 5)

    def test_scoring(self):
        cs = s.cases()
        self.assertEqual(sum(bool(s.pairs(i)) for i in cs), 76)
        for i, c in cs.items():
            docs = json.loads(c[2])['共同记忆']
            for x, y in s.pairs(i):
                def matches(words):
                    return [k for k, d in enumerate(docs) if any(w in d for w in words.split('/'))]
                self.assertTrue(matches(x) and matches(y))
                self.assertFalse(set(matches(x)) & set(matches(y)))
        def score(text):
            return s.score('H23', cs['H23'], text)
        self.assertEqual(score('师爷还是墨汁？')['dual'], 1)
        self.assertEqual(score('师爷和墨汁')['dual'], 0)
        self.assertEqual(score('师爷还是瓜子壳？')['dual'], 0)
        self.assertEqual(score('今天怎么样？')['tag'], 0)
        self.assertEqual(score('clarify 候选2')['tag'], 1)

class Report(unittest.TestCase):
    def test_pairing(self):
        from answer_single_report import compare
        row = dict(flags=[0]*7, dual=0, tag=0, copied=[], chars=2)
        b = dict(row, flags=[0,0,0,1,1,0,0], copied=[1], chars=4)
        data = compare([('H4', row, b), ('H9', b, row)])
        self.assertEqual(data['denial_overlap']['B'], ['H4'])
        self.assertEqual(data['question']['A'], ['H9'])
        self.assertEqual(data['chars_delta'], [-2, 2])

    def test_cache(self):
        from answer_single_report import stats
        row = dict(hit=None, miss=None, tokens=25, prompt=20, first=100,
                   ms=120, sentence=None, chars=4)
        self.assertIsNone(stats([row])['hit'])
        self.assertEqual(stats([row, dict(row, hit=12, miss=8)])['cache_n'], 1)

    def test_archive(self):
        from answer_single_report import report
        result = report()
        for turn in ('1/', '2/'):
            self.assertEqual(result[turn+'all']['A']['n'], 118)
            self.assertEqual(result[turn+'nonambiguous']['B']['n'], 102)
            self.assertEqual(result[turn+'dual_eligible']['A']['n'], 60)
            self.assertEqual(result[turn+'H_ambiguous']['pairs']['dual']['A'], [])
            self.assertEqual(len(result[turn+'H_ambiguous']['pairs']['dual']['B']), 9)
