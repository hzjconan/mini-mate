import unittest
import hard_low_report as low


class FlashLow(unittest.TestCase):
    def test_controls(self):
        plan = low.json.loads((low.ROOT / "plan.json").read_text())
        low.check(plan)
        for key in ("effort", "thinking", "models", "prompts", "inputs", "max_tokens"):
            with self.assertRaises(ValueError):
                low.check(dict(plan, **{key: None}))

    def test_pairs(self):
        result = low.report()
        off = low.h.report()
        qwen = low.q.report()
        for i, pair in enumerate(result["rounds"]):
            self.assertEqual(pair["off"], off["rounds"][i])
            self.assertEqual(pair["max"], qwen["rounds"][i]["max"])
            self.assertEqual(pair["qb2"], qwen["rounds"][i]["on"])
            for name in ("off", "max", "qb2"):
                self.assertEqual(pair["on"]["total"] - pair[name]["total"],
                                 len(pair["gain_" + name]) - len(pair["loss_" + name]))
            self.assertEqual(sum(pair["outside"].values()), 30)
            self.assertEqual(sum(g["reasoning"] for g in pair["by_group"].values()),
                             pair["on"]["reasoning"])
        self.assertLessEqual(result["same"], result["common"])
