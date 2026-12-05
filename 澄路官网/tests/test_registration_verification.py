"""A visible composer must not conceal an official account-verification requirement."""
import sys,unittest
from pathlib import Path
from unittest.mock import Mock,patch
sys.path.insert(0,str(Path(__file__).resolve().parents[1]/'scripts'))
import register_accounts as registration
import supply_worker as worker

class AccountVerification(unittest.TestCase):
    def page(self,text):
        page=Mock();page.url='https://claude.ai/new'
        page.locator.return_value.inner_text.return_value=text
        visible=Mock();visible.is_visible.return_value=True
        page.get_by_text.return_value.all.return_value=[visible]
        page.locator.return_value.all.return_value=[visible]
        page.locator.return_value.count.return_value=1
        return page
    def test_registration_does_not_capture_success_when_account_needs_verification(self):
        job={'product_id':'claude','email':'owned@example.test'}
        for body in ['您的账户无法使用 Claude 的回复','Please complete account verification','Your account can’t receive replies']:
            page=self.page(body)
            with patch.object(registration,'own_claude_session',side_effect=AssertionError('No success capture')):
                outcome,note=registration.automatic_steps(page,Mock(),job,{},10)
            self.assertEqual(outcome,'needs_action');self.assertIn('账号验证',note)
            page.wait_for_timeout.assert_not_called()
    def test_health_verification_is_not_alive_or_automatically_banned(self):
        job={'product_id':'claude','email':'owned@example.test'}
        with patch.object(worker,'own_claude_session',return_value='SYNTHETIC'):
            result=worker.health_page(self.page('在您完成账户验证之前，无法使用回复'),Mock(),job)
        self.assertEqual(result['outcome'],'unknown');self.assertIn('账号验证',result['note'])
    def test_explicit_disabled_state_keeps_existing_classification(self):
        result=worker.health_page(self.page('Your account is disabled'),Mock(),{'product_id':'claude','email':'owned@example.test'})
        self.assertEqual(result['outcome'],'restricted')

if __name__=='__main__':unittest.main()
