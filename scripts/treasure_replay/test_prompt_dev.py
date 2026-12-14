import unittest
import model_judge_dev as m
import prompt_dev


class PromptComparison(unittest.TestCase):
    def test_pc_comparisons(self):
        previous = prompt_dev.pb_results()
        for batch, report in prompt_dev.pc_results().items():
            self.assertEqual(report["pb"]["baseline"], previous[batch]["v3"]["trial"])
            self.assertEqual(report["v3"]["baseline"], previous[batch]["v3"]["baseline"])
            self.assertEqual(report["pb"]["trial"], report["v3"]["trial"])
            for pair in report.values():
                self.assertEqual(pair["trial"]["total"] - pair["baseline"]["total"],
                                 len(pair["gain"]) - len(pair["loss"]))

    def test_pb_comparisons(self):
        for batch, report in prompt_dev.pb_results().items():
            self.assertEqual(report["v3"]["baseline"], prompt_dev.results()[batch]["baseline"])
            self.assertEqual(report["pa"]["baseline"], prompt_dev.results()[batch]["trial"])
            self.assertEqual(report["v3"]["trial"], report["pa"]["trial"])
            for pair in report.values():
                self.assertEqual(pair["trial"]["total"] - pair["baseline"]["total"],
                                 len(pair["gain"]) - len(pair["loss"]))

    def test_same_model_reference(self):
        reference = m.load()
        for batch, scored in prompt_dev.results().items():
            self.assertEqual(scored["baseline"], m.compare(batch, reference)["trial"])
            self.assertEqual(scored["trial"]["total"] - scored["baseline"]["total"],
                             len(scored["gain"]) - len(scored["loss"]))
            self.assertFalse(set(scored["gain"]) & set(scored["loss"]))


if __name__ == "__main__":
    unittest.main()
