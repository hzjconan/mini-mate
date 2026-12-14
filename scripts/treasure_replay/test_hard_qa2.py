import unittest
import hard_qa2_report as q


class QA2(unittest.TestCase):
    def test_controls(self):
        plan = q.json.loads((q.ROOT / "plan.json").read_text())
        q.check(plan)
        for key in ("models", "thinking", "inputs", "prompts", "formats"):
            with self.assertRaises(ValueError):
                q.check(dict(plan, **{key: None}))

    def test_pairs(self):
        result = q.report()
        for pair, old in zip(result["rounds"], q.previous.report()["rounds"]):
            self.assertEqual(pair["baseline"], old["trial"])
            trial = pair["trial"]
            self.assertEqual(sum(pair["outside"].values()), 30)
            self.assertEqual(trial["total"] - old["trial"]["total"],
                             len(pair["gain"]) - len(pair["loss"]))
            self.assertEqual(trial["total"] - old["baseline"]["total"],
                             len(pair["gain_ds"]) - len(pair["loss_ds"]))
        self.assertLessEqual(result["same"], result["common"])
