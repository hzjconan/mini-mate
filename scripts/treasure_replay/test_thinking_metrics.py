import unittest
from thinking_metrics import metrics


class Usage(unittest.TestCase):
    def test_reasoning(self):
        usage = dict(total_tokens=53, prompt_tokens=30, completion_tokens=23)
        self.assertIsNone(metrics(usage, True)["reasoning"])
        self.assertEqual(metrics(usage, False)["reasoning"], 0)
        usage["completion_tokens_details"] = {"reasoning_tokens": 17}
        self.assertEqual(metrics(usage, True)["reasoning"], 17)
        usage["completion_tokens_details"]["reasoning_tokens"] = 24
        with self.assertRaises(ValueError):
            metrics(usage, True)
