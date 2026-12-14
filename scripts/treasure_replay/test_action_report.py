import unittest
import action_report as report


class ActionReport(unittest.TestCase):
    def test_validation(self):
        case = report.a.cases()[37]
        j = dict(action=2, slots=[1, 2], ms=100, prompt=60, tokens=75)
        report.validate(j, 100, case[2])
        for change in ({"slots": [1]}, {"ms": 110}, {"tokens": 20}):
            with self.assertRaises(ValueError):
                report.validate(dict(j, **change), 100, case[2])
        with self.assertRaises(ValueError):
            report.validate(j, 100, report.a.cases()[43][2])

    def test_archive(self):
        results = report.report()
        self.assertEqual(len(results), 2)
        for data in results:
            self.assertEqual(data["judge"]["calls"], 45)
            self.assertEqual(data["chain"]["tokens"], data["judge"]["tokens"] + data["action"]["tokens"])
            for kind, group in data["control"]["groups"].items():
                self.assertEqual(group["n"], data["action"]["groups"][kind]["n"])
                self.assertEqual(sum(map(len, data["decisions"][kind].values())), len(group["n"]))
