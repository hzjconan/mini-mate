import unittest
import hard_qa1_report as q


class QA1(unittest.TestCase):
    def test_plan(self):
        plan = q.json.loads((q.ROOT / "plan.json").read_text())
        q.check(plan)
        for key in ("inputs", "thinking", "prompts", "formats", "models"):
            with self.assertRaises(ValueError):
                q.check(dict(plan, **{key: None}))

    def test_pairs(self):
        result = q.report()
        for pair, old in zip(result["rounds"], q.h.report()["rounds"]):
            self.assertEqual(pair["baseline"], old)
            new = pair["trial"]
            self.assertEqual(sum(new["scores"]), new["total"])
            self.assertEqual(new["total"] - old["total"], len(pair["gain"]) - len(pair["loss"]))
            self.assertEqual(sum(pair["outside"].values()), 30)
        self.assertLessEqual(result["same"], result["common"])
