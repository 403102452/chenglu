import datetime as dt,hashlib,json,tempfile,unittest
from pathlib import Path
import sys
sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
import launch_framework as f
from unittest.mock import patch
from scripts.check_delivery_prerequisites import reputation_ready,report as prerequisites
from scripts.check_launch_readiness import configuration_markdown

class LaunchFramework(unittest.TestCase):
    def setUp(self):
        self.temp=tempfile.TemporaryDirectory();self.addCleanup(self.temp.cleanup);self.root=Path(self.temp.name)
        self.now=dt.datetime(2026,12,4,8,tzinfo=dt.timezone.utc)
        self.gate=dict(id='website',title='正式网站',phase='single_mac',owner='我',next_action='部署',requires=[],environments=['production'],max_age_days=7)
        self.plan={'version':1,'gates':[self.gate]}
        p=self.root/'report.txt';p.write_text('test-only evidence')
        self.record=dict(result='passed',environment='production',checked_at=self.now.isoformat(),reviewer='test',artifact=p.name,sha256=hashlib.sha256(p.read_bytes()).hexdigest())
    def run_report(self,record=None):return f.report(self.plan,{'version':1,'records':{} if record is None else {'website':record}},self.root,now=self.now)
    def test_missing_or_only_boolean_never_passes(self):
        for r in (None,True,{'result':'passed'}):self.assertFalse(self.run_report(r)['recorded_requirements_met'])
    def test_local_simulation_never_passes_production_gate(self):
        self.assertFalse(self.run_report(dict(self.record,environment='local'))['recorded_requirements_met'])
    def test_matching_evidence_is_explicitly_recorded_not_external_execution(self):
        r=self.run_report(self.record);self.assertTrue(r['recorded_requirements_met']);self.assertFalse(r['external_actions_performed'])
    def test_tamper_expiry_and_future_are_rejected(self):
        for r in (dict(self.record,sha256='0'*64),dict(self.record,checked_at=(self.now-dt.timedelta(days=8)).isoformat()),dict(self.record,checked_at=(self.now+dt.timedelta(days=1)).isoformat())):
            self.assertFalse(self.run_report(r)['recorded_requirements_met'])
    def test_evidence_escape_and_symlink_are_rejected(self):
        for artifact in ('../report.txt',str(self.root/'report.txt')):self.assertFalse(self.run_report(dict(self.record,artifact=artifact))['recorded_requirements_met'])
        (self.root/'link.txt').symlink_to(self.root/'report.txt');self.assertFalse(self.run_report(dict(self.record,artifact='link.txt'))['recorded_requirements_met'])
    def test_dependencies_cannot_be_bypassed_by_pass_record(self):
        prerequisite=dict(self.gate,id='host');self.gate['requires']=['host'];self.plan['gates'].insert(0,prerequisite)
        result=self.run_report(self.record);self.assertFalse(result['recorded_requirements_met']);self.assertEqual(result['items'][1]['status'],'已有证据，但前置项未完成')
    def test_cycles_duplicates_and_unknown_dependencies_fail(self):
        for gates in ([dict(self.gate,requires=['missing'])],[self.gate,self.gate],[dict(self.gate,requires=['website'])]):
            with self.assertRaises(ValueError):f.validate_plan({'version':1,'gates':gates})
    def test_scope_and_template_are_valid(self):
        root=Path(__file__).resolve().parents[1];plan=f.read_json(root/'ops/launch-plan.json');f.validate_plan(plan)
        result=f.report(plan,{'version':1,'records':{}},self.root,'local',now=self.now)
        self.assertTrue(all(x['phase']=='local' for x in result['items']));self.assertFalse(result['recorded_requirements_met'])
    def test_reputation_requires_real_nonempty_private_file(self):
        p=self.root/'key';p.write_text('');p.chmod(0o600)
        with patch.dict('os.environ',{'CHENGLU_IP_PROVIDER':'ipqs','CHENGLU_IPQS_KEY_FILE':str(p)}):
            self.assertFalse(reputation_ready());p.write_text('fake-local-test-key');self.assertTrue(reputation_ready())
            p.chmod(0o644);self.assertFalse(reputation_ready())

    def test_password_registration_does_not_require_smtp_or_merchant_accounts(self):
        cfg={'auth_mail':{'enabled':False,'registration_mode':'password'},'wechat':{'enabled':False},'alipay':{'enabled':False}}
        with patch('integration_config.load',return_value=cfg),patch('scripts.check_delivery_prerequisites.reputation_ready',return_value=True),patch.dict('os.environ',{'CHENGLU_PRODUCTION':'1'}):
            result=prerequisites()
        for name in ('auth_mail','wechat','alipay'):self.assertFalse(result['services'][name]['required'])
        self.assertTrue(result['registration']['registration_available'])
        self.assertEqual(result['outbound_mail_acceptance'],'not_required_for_selected_mode')
        text=configuration_markdown(result)
        self.assertIn('网站发信：当前未使用，无需配置',text)
        self.assertIn('个人收款码：缺少',text)
        self.assertNotIn('private_key_file',text)

    def test_email_code_and_enabled_merchant_gaps_remain_required(self):
        cfg={'auth_mail':{'enabled':False,'registration_mode':'email_code'},'wechat':{'enabled':True}}
        with patch('integration_config.load',return_value=cfg),patch('scripts.check_delivery_prerequisites.reputation_ready',return_value=False):result=prerequisites()
        self.assertTrue(result['services']['auth_mail']['required'])
        self.assertTrue(result['services']['wechat']['required'])
        self.assertFalse(result['registration']['registration_available'])
        self.assertFalse(result['services']['manual_payment']['required'])

    def test_manual_code_valid_file_and_payee_are_required_without_exposing_path(self):
        qr=self.root/'private-code.png';qr.write_bytes(b'not-a-png')
        cfg={'auth_mail':{'registration_mode':'password'},'manual_payment':{'wechat_qr_file':str(qr)}}
        with patch('integration_config.load',return_value=cfg),patch('scripts.check_delivery_prerequisites.reputation_ready',return_value=True):
            result=prerequisites();self.assertFalse(result['services']['manual_payment']['configured'])
            self.assertNotIn(str(qr),json.dumps(result))
            qr.write_bytes(b'\x89PNG\r\n\x1a\nsynthetic');cfg['manual_payment']['payee_name']='测试收款人'
            result=prerequisites();self.assertTrue(result['services']['manual_payment']['configured'])
            self.assertEqual(result['services']['manual_payment']['channels'],['wechat'])
            self.assertIn('manual_mode_requires_actual_receipt_confirmation',result['payment_acceptance'])

if __name__=='__main__':unittest.main(verbosity=2)
