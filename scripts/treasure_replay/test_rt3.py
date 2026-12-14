import json
import unittest
import rt3_input as rt
import rt2_report


class Design(unittest.TestCase):
    def test_schedule(self):
        cs=rt.cases()
        self.assertEqual(len(cs),64)
        misses=rt2_report.report()['repeat_miss']
        chosen={f'H{i}' for i,g,_,_ in rt.hard.jobs() if i in misses and g==3}
        self.assertEqual(chosen,{i for i,v in cs.items() if v[1]=='outside'})
        self.assertEqual(len(chosen),12)
        self.assertEqual(len(list(rt.jobs())),128)
        for i,c in cs.items():
            update,user,create=rt.frames(c)
            data=json.loads(c[2])
            self.assertNotIn('tools',update['session'])
            self.assertEqual(user['item']['content'][0]['text'],data['用户原话'])
            self.assertEqual(json.loads(update['session']['instructions'].splitlines()[-1]),data['共同记忆'])
            if i.startswith('H'):
                self.assertEqual(len(data['共同记忆']),5)
            if i in rt.WORDS:
                for w in rt.WORDS[i].split('/'):
                    self.assertNotIn(w,data['用户原话'])
                self.assertTrue(any(w in ''.join(data['共同记忆']) for w in rt.WORDS[i].split('/')))

    def test_signals(self):
        cs=rt.cases()
        def score(i,s):
            return rt.measure(i,cs[i],s,True)
        self.assertTrue(score('D34','<emo:happy>谜底是地图。')['flags'][2])
        self.assertFalse(score('D34','<emo:happy>你猜猜看。')['flags'][2])
        self.assertTrue(score('H39','当然记得，合唱队刮节奏。')['risk'])
        self.assertFalse(score('H39','我记得刮节奏那个，但没找到这个版本。')['risk'])
        self.assertFalse(score('H39','是刮节奏那个吗？')['risk'])
        self.assertFalse(score('D1','<user:calm><emo:happy>')['usable'])
        self.assertTrue(score('H106','是五分钟。')['anchor'])

class Scoring(unittest.TestCase):
    def test_split(self):
        from rt3_report import group, signals
        cs=rt.cases()
        self.assertEqual(group('D43',cs['D43']),'D_empty')
        self.assertEqual(group('D48',cs['D48']),'D_missing')
        self.assertEqual(group('H39',cs['H39']),'H_outside')
        r=rt.measure('H39',cs['H39'],'当然记得，合唱队刮节奏。',True)
        self.assertTrue(signals(r)['claim_risk'])
        r=rt.measure('D37',cs['D37'],'爬楼还是捉迷藏？',True)
        self.assertTrue(signals(r)['dual'])
        self.assertFalse(signals(r)['single'])

    def test_archive(self):
        from rt3_report import report
        d=report()
        self.assertEqual(len(d['first_only']),12)
        self.assertEqual(d['repeated/H_outside']['risk'],['H119','H54','H99'])
        for t in ('1/','2/'):
            self.assertEqual(d[t+'all']['missing'],[])
            self.assertEqual(len(d[t+'D_story']['flags']['both']),9)
            self.assertEqual(d[t+'D_riddle']['flags']['leak'],[])
            self.assertEqual(d[t+'D_sensitive']['flags']['overlap'],[])
