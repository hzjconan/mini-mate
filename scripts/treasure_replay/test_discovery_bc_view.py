import unittest

import discovery_bc_view as view
import discovery_bc_report as report
from test_discovery_bc_report import fixture


class ViewTests(unittest.TestCase):
    def test_ranges_and_scales(self):
        rows,_=fixture()
        data=view.data(rows)
        self.assertEqual(len(data['B']),100)
        self.assertEqual(data['A'][0], [56,1,6,6,3])
        self.assertEqual(data['C'][39][0],[56,0,6,12,6])
        self.assertEqual(data['C'][40][1],[28,0,0,0,0])
        self.assertEqual(data['B'][99][0],[0]*5)
        self.assertEqual(data['B'][79][3],0)
        for label in ['B','C']:
            for k,row in enumerate(data[label],1):
                self.assertEqual(row[0],[x+y for x,y in zip(row[1],row[2])])

    def test_standalone(self):
        rows,_=fixture()
        html=view.render(rows)
        self.assertIn('type="range"',html)
        self.assertNotIn('http',html)
        self.assertNotIn('fetch(',html)
        self.assertNotIn('MM_MEMORY_TEXT_KEY',html)
        self.assertNotIn('占位文字',html)
        self.assertNotIn('@@DATA@@',html)
