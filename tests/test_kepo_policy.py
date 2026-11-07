import os
import unittest
from unittest import mock

from kepo_policy import allowed_dm_ids
from kepo_action_worker import allowed_dm_ids as worker_allowed_dm_ids


class PolicyTests(unittest.TestCase):
    def test_empty_configuration_denies_everyone(self):
        with mock.patch.dict(os.environ, {}, clear=True):
            self.assertEqual(allowed_dm_ids(), set())

    def test_multiple_configured_members_and_owner_share_the_policy(self):
        with mock.patch.dict(os.environ, {
            "ADMIN_USER_ID": "owner-one",
            "KEPO_ALLOWED_DM_IDS": " member-one,member-two,member-one, ,",
        }, clear=True):
            self.assertEqual(allowed_dm_ids(), {"owner-one", "member-one", "member-two"})
            self.assertEqual(worker_allowed_dm_ids(), allowed_dm_ids())

    def test_reconfiguration_removes_old_members(self):
        with mock.patch.dict(os.environ, {"KEPO_ALLOWED_DM_IDS": "old-member"}, clear=True):
            self.assertEqual(allowed_dm_ids(), {"old-member"})
            os.environ["KEPO_ALLOWED_DM_IDS"] = "new-member"
            self.assertEqual(allowed_dm_ids(), {"new-member"})
