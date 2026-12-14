import unittest
import position_dev as p


class PositionTests(unittest.TestCase):
    def test_grading(self):
        self.assertTrue(p.correct("outside", 1, 0, []))
        self.assertFalse(p.correct("outside", 1, 2, [1, 31]))
        self.assertFalse(p.correct("ambiguous", 1, 1, [1, 31]))
        self.assertTrue(p.correct("ambiguous", 1, 2, [31, 1]))
        self.assertFalse(p.correct("named", 1, 1, [2, 1]))
        self.assertTrue(p.correct("context", 1, 1, [2, 1]))

    def test_archive(self):
        edits, rows = p.load()
        self.assertEqual(len(rows), 506)
        for b, changed in zip(p.PLAN["batches"], [93, 103]):
            report = p.evaluate(b, edits[b], rows)
            expected = {"old": ([30, 25, 26, 29, 6], [30, 25, 25, 27, 10]),
                        "new": ([30, 27, 29, 29, 8], [30, 27, 29, 29, 10])}
            self.assertEqual(tuple(report[a]["scores"] for a in p.ARMS), expected[b])
            self.assertEqual(report["changed"]["count"], changed)
            self.assertEqual(sum(report[k]["count"] for k in ["changed", "same", "no_pool"]), 130)

    def test_corrupt(self):
        edits, rows = p.load()
        b = "old"
        key = next(k for k in rows if k[0] == b)
        for field, value in [("shown", []), ("action", 42), ("metric", [-1, 0])]:
            broken = dict(rows)
            broken[key] = dict(rows[key], **{field: value})
            with self.assertRaises(ValueError):
                p.evaluate(b, edits[b], broken)
        del rows[key]
        with self.assertRaises(ValueError):
            p.evaluate(b, edits[b], rows)


if __name__ == "__main__":
    unittest.main()
