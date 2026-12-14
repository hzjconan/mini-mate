import unittest
import thinking_a_report as t


class Thinking(unittest.TestCase):
    def test_timing(self):
        row = dict(case=1, turn=1, arm=1, action=1, slots=[1], ms=510, first=450,
                   tokens=750, prompt=600, completion=150, reasoning=135)
        reduced = t.reduce_row(row)
        self.assertEqual(reduced["tokens"], 750)
        self.assertNotIn("first", reduced)
        for patch in (dict(first=600), dict(reasoning=200), dict(prompt=0)):
            with self.assertRaises(ValueError):
                t.reduce_row(dict(row, **patch))

    def test_pair(self):
        result = t.report()
        self.assertEqual(len(result["rounds"]), 2)
        for pair in result["rounds"]:
            off, low = pair["arms"]
            self.assertEqual(low["total"] - off["total"], len(pair["gains"]) - len(pair["losses"]))
            for arm in pair["arms"]:
                self.assertEqual(arm["total"] + len(arm["misses"]), 130)
                self.assertEqual(arm["tokens"], arm["prompt"] + arm["completion"])
