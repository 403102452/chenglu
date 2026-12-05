import unittest
import network_diagnostics as diag

class NetworkDiagnostics(unittest.TestCase):
    def test_projection_expiry_and_privacy(self):
        now=1700000000000
        raw={'clientEntry':{'state':'observed','measuredAt':now-90000},'entryExit':{'state':'same-host','measuredAt':now},'exitTarget':{'state':'http-denied','httpStatus':403,'measuredAt':now-60000,'body':'PRIVATE','url':'PRIVATE'}}
        value=diag.project(raw,now)
        self.assertEqual(value['clientEntry']['state'],'unknown')
        self.assertEqual(value['entryExit']['state'],'same-host')
        self.assertEqual(value['exitTarget'],{'state':'http-denied','httpStatus':403,'measuredAt':now-60000})
        self.assertNotIn('PRIVATE',str(value))
        for mutation in ({'measuredAt':now+1},{'measuredAt':now-90000},{'measuredAt':True},{'httpStatus':True},{'httpStatus':'403'},{'httpStatus':200},{'state':'network-down'}):
            with self.subTest(mutation=mutation):
                self.assertEqual(diag.project(raw|{'exitTarget':raw['exitTarget']|mutation},now)['exitTarget']['state'],'unknown')
    def test_transport_failure_has_no_http_status_and_unknown_inputs_are_safe(self):
        now=1700000000000
        for state in ('dns-failed','tls-failed','connect-failed','timeout','http-failed'):
            self.assertEqual(diag.project({'exitTarget':{'state':state,'measuredAt':now,'httpStatus':403}},now)['exitTarget'],{'state':state,'measuredAt':now})
        for raw in (None,False,[],1,'PRIVATE'):
            self.assertEqual(diag.project(raw,now)['exitTarget']['state'],'unknown')

    def test_fixed_upstream_projection_is_bounded_private_and_expires(self):
        now=1700000000000
        for state in diag.ENTRY_EXIT_STATES:
            raw={'entryExit':{'state':state,'measuredAt':now,'host':'PRIVATE','password':'PRIVATE'},'exitTarget':{'state':'upstream-unavailable','measuredAt':now,'url':'PRIVATE'}}
            value=diag.project(raw,now)
            self.assertEqual(value['entryExit'],{'state':state,'measuredAt':now})
            self.assertEqual(value['exitTarget'],{'state':'upstream-unavailable','measuredAt':now})
            self.assertNotIn('PRIVATE',str(value))
            self.assertEqual(diag.project(raw,now+90000)['entryExit']['state'],'unknown')
            self.assertEqual(diag.project(raw,now-1)['entryExit']['state'],'unknown')
        self.assertEqual(diag.project({'entryExit':{'state':'anything','measuredAt':now}},now)['entryExit']['state'],'unknown')
