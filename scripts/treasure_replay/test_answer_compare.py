import unittest
import answer_compare as c


class Comparison(unittest.TestCase):
    def test_rounds(self):
        results = c.report()
        self.assertEqual(len(results), 2)
        for turn, pair in enumerate(results, 1):
            self.assertEqual(pair["baseline"], c.a.summarize(c.a.read(turn), turn))
            for side in pair.values():
                self.assertEqual(side["human"], "pending")
                self.assertEqual(sum(len(g["n"]) for g in side["groups"].values()), 48)
            for group, stats in pair["baseline"]["groups"].items():
                self.assertEqual(stats["n"], pair["trial"]["groups"][group]["n"])

    def test_controls(self):
        plan = c.expected_plan()
        for change in ({"seed": 13}, {"input_sha256": ""}, {"model": "unknown"}):
            with self.assertRaises(ValueError):
                c.validate_plan(dict(plan, **change))
