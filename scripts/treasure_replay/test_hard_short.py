import unittest
import hard_short_report as s


class ShortLow(unittest.TestCase):
    def test_controls(self):
        plan = s.json.loads((s.ROOT / "plan.json").read_text())
        s.check(plan)
        for key in ("prompts", "effort", "inputs", "models", "formats"):
            with self.assertRaises(ValueError):
                s.check(dict(plan, **{key: None}))

    def test_pairs(self):
        result = s.report()
        original = s.low.report()
        for pair, prior in zip(result["rounds"], original["rounds"]):
            self.assertEqual(pair["full"], prior["on"])
            self.assertEqual(pair["short"]["total"] - pair["full"]["total"],
                             len(pair["gain"]) - len(pair["loss"]))
            self.assertEqual(sum(pair["outside"].values()), 30)
        self.assertLessEqual(result["same"], result["common"])
