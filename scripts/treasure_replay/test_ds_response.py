import unittest
import json
from ds_response import classify


class Response(unittest.TestCase):
    def test_mapping(self):
        for action, ids, expected in [
            ("offer", "2", {"action": 1, "slots": [2]}),
            ("empty", "0", {"action": 0, "slots": []}),
            ("clarify", "2,1", {"action": 2, "slots": [2, 1]}),
            ("offer", 1, 4), ("other", "1", 5), ("offer", "1, 2", 6),
            ("offer", "3", 7), ("offer", "1,1", 8), ("clarify", "1", 9)]:
            choice = dict(finish_reason="stop", message=dict(content=json.dumps(dict(action=action, ids=ids))))
            self.assertEqual(classify(choice, [13, 22]), expected)
        for reason, text, code in [("length", "{}", 1), ("stop", "", 2), ("stop", "{}", 3)]:
            self.assertEqual(classify(dict(finish_reason=reason, message=dict(content=text)), []), code)
