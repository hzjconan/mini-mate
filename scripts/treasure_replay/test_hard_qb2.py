import unittest
import hard_qb2_report as q


class Thinking35B(unittest.TestCase):
    def test_controls(self):
        plan = q.json.loads((q.ROOT / "plan.json").read_text())
        q.check(plan)
        for field in ("thinking", "prompts", "models", "inputs", "effort", "max_tokens"):
            with self.assertRaises(ValueError):
                q.check(dict(plan, **{field: None}))

    def test_measurements(self):
        row = dict(arm=0, case=10, turn=1, ms=100, seen=True, prompt=125,
                   completion=40, reasoning=22, first=80, tokens=165, slots=[], action=0)
        self.assertNotIn("seen", q.clean(row))
        self.assertTrue(row["seen"])
        with self.assertRaises(ValueError):
            q.clean(dict(row, seen="yes"))

    def test_pairs(self):
        report = q.report()
        previous = q.qa3.report()
        for pair, old in zip(report["rounds"], previous["rounds"]):
            self.assertEqual(pair["off"], old["baseline"])
            self.assertEqual(pair["max"], old["trial"])
            for name in ("off", "max"):
                self.assertEqual(pair["on"]["total"] - pair[name]["total"],
                                 len(pair["gain_" + name]) - len(pair["loss_" + name]))
            self.assertEqual(sum(pair["outside"].values()), 30)
            self.assertEqual(sum(g["n"] for g in pair["by_group"].values()), 130)
            self.assertEqual(sum(g["reasoning"] for g in pair["by_group"].values()),
                             pair["on"]["reasoning"])
            self.assertEqual(sum(pair["on"]["scores"]) + len(pair["on"]["misses"]), 130)
