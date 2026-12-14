import unittest
import hard_qa3_report as q


class QA3(unittest.TestCase):
    def test_controls(self):
        plan = q.json.loads((q.ROOT / "plan.json").read_text())
        q.check(plan)
        for key in ("models", "thinking", "inputs", "prompts", "formats"):
            with self.assertRaises(ValueError):
                q.check(dict(plan, **{key: None}))

    def test_pairs(self):
        result = q.report()
        previous = q.qa2.report()
        for pair, old in zip(result["rounds"], previous["rounds"]):
            self.assertEqual(pair["baseline"], old["trial"])
            self.assertEqual(sum(pair["outside"].values()), 30)
            self.assertEqual(pair["trial"]["total"] - pair["baseline"]["total"],
                             len(pair["gain"]) - len(pair["loss"]))
            self.assertEqual(set(pair["previous_failures_fixed"]),
                             set(previous["all_repeat"]) - set(pair["trial"]["misses"]))
        self.assertEqual(set(result["all_repeat"]),
                         set(previous["all_repeat"]) & set(result["repeat_miss"]))
        self.assertTrue(all(n <= result["common_all"] for n in result["same_all"].values()))
