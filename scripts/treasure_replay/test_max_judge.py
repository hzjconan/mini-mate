import unittest
import max_judge as j


class MaxComparison(unittest.TestCase):
    def test_controls(self):
        for change in ({"arm": "shuffled"}, {"model": "other"}, {"thinking": True}):
            with self.assertRaises(ValueError):
                j.check_plan(dict(j.m.PLAN, model="qwen4-max") | change)

    def test_matched(self):
        previous = j.m.load()
        for batch, result in j.report().items():
            excluded = set(result["timeouts_ms"])
            before = j.m.compare(batch, previous, excluded=excluded)
            self.assertEqual(result["flash"]["trial"]["calls"] + len(excluded),
                             sum(b == batch for b, _ in previous))
            self.assertEqual(result["flash"]["baseline"], before["baseline"])
            self.assertEqual(result["a3b"]["baseline"], before["trial"])
            self.assertEqual(result["flash"]["trial"], result["a3b"]["trial"])
            for key in ("flash", "a3b"):
                pair = result[key]
                self.assertEqual(pair["trial"]["total"] - pair["baseline"]["total"],
                                 len(pair["gain"]) - len(pair["loss"]))
                self.assertTrue(set(result["missing_targets"]) - excluded <= set(pair["trial"]["misses"]))
                self.assertTrue(set(result["missing_targets"]) - excluded <= set(pair["baseline"]["misses"]))
