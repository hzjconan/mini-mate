import unittest
import hard
from collections import Counter


class Hard(unittest.TestCase):
    def test_jobs(self):
        jobs = hard.jobs()
        self.assertEqual(Counter(j[1] for j in jobs), {0:30, 1:30, 2:30, 3:30, 4:10})
        for case, group, targets, body in jobs:
            self.assertEqual(set(body), {"query", "candidates"})
            self.assertEqual(len(set(body["candidates"].values())), 5)
            self.assertEqual(len(set(targets)), 2 if group == 4 else 0 if group == 3 else 1)
            if group == 1:
                self.assertFalse(hard.r.grams(body["query"]) &
                                 hard.r.grams(body["candidates"][str(targets[0])]))
            if group == 4:
                a, b = [body["candidates"][str(n)] for n in targets]
                self.assertEqual(a.split("，")[0], b.split("，")[0])


class Results(unittest.TestCase):
    def test_report(self):
        import hard_report as h
        result = h.report()
        for run in result["rounds"]:
            self.assertEqual(run["total"] + len(run["misses"]), 130)
            self.assertEqual(sum(run["named_slices"]), run["scores"][0])
            self.assertEqual(run["reasoning"], 0)
        a, b = result["rounds"]
        self.assertEqual(set(result["repeat_miss"]), set(a["misses"]) & set(b["misses"]))
        self.assertLessEqual(result["same"], result["common"])
