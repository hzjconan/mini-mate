import unittest
import hard_pro_report as p


class Pro(unittest.TestCase):
    def test_controls(self):
        plan = p.json.loads((p.ROOT / "plan.json").read_text())
        p.check(plan)
        for key in ("models", "thinking", "inputs", "prompts", "formats"):
            with self.assertRaises(ValueError):
                p.check(dict(plan, **{key: None}))

    def test_pairs(self):
        result = p.report()
        flash = p.h.report()
        maximum = p.qa3.report()
        for pair, old, reference in zip(result["rounds"], flash["rounds"], maximum["rounds"]):
            self.assertEqual(pair["baseline"], old)
            self.assertEqual(sum(pair["outside"].values()), 30)
            score = pair["trial"]["total"]
            self.assertEqual(score - old["total"], len(pair["gain"]) - len(pair["loss"]))
            self.assertEqual(score - reference["trial"]["total"],
                             len(pair["gain_max"]) - len(pair["loss_max"]))
        self.assertEqual(set(result["all_repeat"]),
                         set(maximum["all_repeat"]) & set(result["repeat_miss"]))
        self.assertTrue(all(n <= result["common_all"] for n in result["same_all"].values()))

    def test_http_failure(self):
        jobs = p.h.hard.jobs()
        rows = [p.json.loads(line) for line in (p.h.ROOT / "run1.jsonl").read_text().splitlines()]
        original, _ = p.h.summarize(rows, 1, jobs, [29,24,24,29,9])
        stats, _ = p.summarize(rows, 1, jobs, [29,24,24,29,9])
        for key in original:
            self.assertEqual(stats[key], original[key])
        idx = next(i for i, v in enumerate(rows) if v["case"] not in stats["misses"])
        case = rows[idx]["case"]
        rows[idx] = dict(case=case, arm=0, turn=1, http=522)
        failed, _ = p.summarize(rows, 1, jobs, [29,24,24,29,9])
        self.assertEqual(failed["total"], original["total"] - 1)
        self.assertEqual(failed["ms_n"], 129)
        self.assertEqual(failed["errors"][case], 522)
