import unittest
import unseen as u


class Inputs(unittest.TestCase):
    def test_fixture(self):
        jobs = u.jobs()
        self.assertEqual(len(jobs), 130)
        for case, group, targets, body in jobs:
            self.assertEqual(set(body), {"query", "candidates"})
            self.assertEqual(len(body["candidates"]), 5)
            self.assertEqual(len(targets), 2 if group == 4 else 0 if group == 3 else 1)

    def test_score(self):
        self.assertFalse(u.correct(0, [2], 1, [1, 2]))
        self.assertTrue(u.correct(1, [2], 1, [1, 2]))
        self.assertTrue(u.correct(4, [2, 3], 2, [3, 2]))
        self.assertFalse(u.correct(3, [], 2, [3, 2]))
        self.assertFalse(u.correct(3, [], None, []))


class Archive(unittest.TestCase):
    def test_report(self):
        import unseen_report as report
        result = report.report()
        for turn in result["rounds"]:
            a, b = turn["arms"]
            self.assertEqual(a["total"] - b["total"], len(turn["only_ds"]) - len(turn["only_qwen"]))
            for arm in (a, b):
                self.assertEqual(arm["total"] + len(arm["misses"]), 130)
                self.assertEqual(sum(arm["scores"]), arm["total"])

    def test_timeout(self):
        import unseen_report as report
        row = dict(arm=0, turn=1, case=1, ms=30000, error=10)
        self.assertIsNone(report.validate(row, 0, 1, 1))
        with self.assertRaises(ValueError):
            report.validate(dict(row, action=0), 0, 1, 1)
