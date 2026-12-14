import json
import unittest
from dc_response import classify


class Mapping(unittest.TestCase):
    def test_actions(self):
        for intent, ids, expected in [
                ("recall", "0", 0), ("open", "0", 0), ("recall", "3", 1),
                ("recall", "2,1", 2), ("open", "2,1", 1), ("open", "1,3,2", 1)]:
            self.assertEqual(self.run_case(intent, ids)["action"], expected)

    def run_case(self, intent, ids):
        data = json.dumps(dict(intent=intent, ids=ids))
        return classify(dict(finish_reason="stop", message=dict(content=data)), [9, 6, 7])

    def test_reject(self):
        for ids in (0, "1, 2", "4", "1,1", "1,2,3"):
            self.assertIsInstance(self.run_case("recall", ids), int)
        self.assertIsInstance(self.run_case("unknown", "0"), int)
