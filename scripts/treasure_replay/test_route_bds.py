import unittest
import route_bq_input as baseline
import route_bds_input as trial


class Design(unittest.TestCase):
    def test_fixed(self):
        self.assertEqual(list(trial.jobs()),list(baseline.jobs()))
        self.assertEqual(len(list(trial.jobs())),320)
        self.assertIs(trial.Parser,baseline.Parser)
        for t,i,k,q in trial.jobs():
            a = baseline.request(k,q)
            self.assertIs(a.pop('enable_thinking'),False)
            self.assertEqual(trial.request(k,q),dict(a,model='deepseek-flash',
                                                      thinking={'type':'disabled'}))

    def test_archive(self):
        from route_bds_report import report
        results=report()
        for t in ('1/','2/'):
            for arm in 'AB':
                row=results[t+arm]
                self.assertEqual(row['timing']['n'],80)
                self.assertEqual(sum(x[2] for x in row['template']),len(row['joint']))
                self.assertEqual(sum(x[2] for x in row['topic']),len(row['joint']))
                self.assertEqual(results[t+'negative']['missing'],[])
                self.assertEqual(len(results[t+'recall'][arm]['valid']),8)
        self.assertEqual(results['2/legacy_spoof']['B']['mixed'],[79])
        self.assertEqual(len(results['repeated/A']),9)
