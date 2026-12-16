import unittest
import discovery_c2_view as view
from test_discovery_c2_report import fixture


class C2ViewTests(unittest.TestCase):
    def test_same_threshold_for_all_three_series(self):
        rows,_=fixture()
        data=view.data(rows)
        self.assertEqual(len(data['values']),100)
        self.assertEqual(data['values'][39][0][0],[55,0,6,4,6])
        self.assertEqual(data['values'][39][1][0],[55,0,0,0,0])
        self.assertEqual(data['values'][39][2][0],[55,0,0,0,2])
        self.assertEqual(data['values'][9][2][0],[56,0,0,0,2])
        self.assertEqual(data['values'][39][2][3],1)
        for triple in data['values']:
            for counts,first,second,changes in triple:
                self.assertEqual(counts,[a+b for a,b in zip(first,second)])

    def test_no_raw_data_or_external_assets(self):
        html=view.render(fixture()[0])
        self.assertNotIn('http',html)
        self.assertNotIn('fetch(',html)
        self.assertNotIn('@@DATA@@',html)
        self.assertIn('精简 C2',html)
        self.assertNotIn('treasureProbability',html)
