import unittest
import ds_pro as pro


class Pro(unittest.TestCase):
    def test_pairs(self):
        flash = pro.d.report()
        for b, result in pro.report().items():
            self.assertEqual(result["ds_flash"]["baseline"], flash[b]["flash"]["trial"])
            self.assertEqual(result["qwen_flash"]["baseline"], flash[b]["flash"]["baseline"])
            self.assertEqual(result["qwen_flash"]["trial"], result["ds_flash"]["trial"])
            self.assertEqual(sorted(result["ds_flash"]["trial"].get("invalid", [])),
                             sorted(result["errors"]))
            for k in ("ds_flash", "qwen_flash", "a3b", "max"):
                pair = result[k]
                self.assertEqual(pair["trial"]["total"] - pair["baseline"]["total"],
                                 len(pair["gain"]) - len(pair["loss"]))
                self.assertEqual(pair["trial"]["calls"], pair["baseline"]["calls"])

    def test_controls(self):
        plan = dict(pro.m.PLAN, model="deepseek-v4-pro", schema="json_object",
                    input_sha256=pro.m.INPUT_HASH)
        pro.check_plan(plan)
        for key in ("model", "schema", "input_sha256"):
            with self.assertRaises(ValueError):
                pro.check_plan(dict(plan, **{key: ""}))
