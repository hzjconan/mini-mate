import unittest
import hard_pro_low_report as p


class ProLow(unittest.TestCase):
    def test_controls(self):
        plan = p.json.loads((p.ROOT / "plan.json").read_text())
        p.check(plan)
        for field in ("thinking", "effort", "models", "inputs", "formats", "max_tokens"):
            with self.assertRaises(ValueError):
                p.check(dict(plan, **{field: None}))

    def test_pairs(self):
        data = p.report()
        off, flash = p.pro.report(), p.low.report()
        for i, pair in enumerate(data["rounds"]):
            self.assertEqual(pair["off"], off["rounds"][i]["trial"])
            self.assertEqual(pair["flash"], flash["rounds"][i]["on"])
            for key in ("off", "flash"):
                self.assertEqual(pair["on"]["total"] - pair[key]["total"],
                                 len(pair["gain_" + key]) - len(pair["loss_" + key]))
            self.assertEqual(sum(pair["outside"].values()), 30)
            self.assertEqual(sum(g["reasoning"] for g in pair["by_group"].values()),
                             pair["on"]["reasoning"])
        self.assertLessEqual(data["same"], data["common"])

    def test_stream_failure(self):
        h = p.h
        jobs = h.hard.jobs()
        rows = [p.json.loads(v) for v in (p.low.ROOT / "run1.jsonl").read_text().splitlines()]
        minimum = [29, 24, 24, 29, 9]
        prior = p.low.report()["rounds"][0]
        stats = p.summarize(rows, 1, jobs, minimum)[0]
        for key in ("scores", "ms", "tokens", "reasoning", "misses", "first"):
            self.assertEqual(stats[key], prior["on"][key])
        i = next(i for i, v in enumerate(rows) if v["case"] == 39)
        rows[i] = dict(case=39, arm=0, turn=1, error=15)
        result = p.summarize(rows, 1, jobs, minimum)[0]
        self.assertEqual(result["ms_n"], 129)
        self.assertEqual(result["total"], stats["total"] - 1)
        rows[i]["action"] = 0
        with self.assertRaises(ValueError):
            p.summarize(rows, 1, jobs, minimum)
