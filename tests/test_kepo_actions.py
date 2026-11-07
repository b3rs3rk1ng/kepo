import json
import os
import sqlite3
import tempfile
import unittest
from pathlib import Path
from unittest import mock

import kepo_action_worker
import kepo_actions


ADMIN_USER_ID = "aaaaaaaaaaaaaaaaaaaaaaaa"
MEMBER_ID = "bbbbbbbbbbbbbbbbbbbbbbbb"
CHANNEL_ID = "bbbbbbbbbbbbbbbbbbbbbbbb"
MESSAGE_ID = "cccccccccccccccccccccccc"


FAKE_API = r'''#!/usr/bin/env python3
import json
import os
import sys

mission = os.environ["MISSION"]
command = sys.argv[1]
text = sys.stdin.read()
failure = os.path.join(mission, "fail-once")
if os.path.exists(failure):
    os.unlink(failure)
    print("temporary Pumble failure", file=sys.stderr)
    raise SystemExit(1)
with open(os.path.join(mission, "api-calls.jsonl"), "a", encoding="utf-8") as handle:
    handle.write(json.dumps({"command": command, "args": sys.argv[2:], "text": text}) + "\n")
if command == "listUsers":
    print(json.dumps([{"id": "aaaaaaaaaaaaaaaaaaaaaaaa", "name": "Owner"}]))
elif command == "listChannels":
    print(json.dumps([{"channel": {"id": "bbbbbbbbbbbbbbbbbbbbbbbb", "isMember": True}}]))
else:
    print(json.dumps({"id": "dddddddddddddddddddddddd", "ok": True}))
'''


class KepoActionsTest(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.mission = Path(self.temporary.name)
        (self.mission / ".state").mkdir()
        api = self.mission / "pumble-app-api.py"
        api.write_text(FAKE_API, encoding="utf-8")
        api.chmod(0o755)
        (self.mission / "vigia.env").write_text(
            "PUMBLE_APP_KEY=test\nPUMBLE_BOT_TOKEN=test\n", encoding="utf-8"
        )
        (self.mission / ".state" / "users.json").write_text(
            json.dumps(
                [
                    {"id": ADMIN_USER_ID, "name": "Owner Example", "email": "admin@example.test"},
                    {"id": MEMBER_ID, "name": "Member Example", "email": "member@example.test"},
                ]
            ),
            encoding="utf-8",
        )
        (self.mission / ".state" / "channels.json").write_text(
            json.dumps(
                [
                    {
                        "channel": {
                            "id": CHANNEL_ID,
                            "name": "general",
                            "channelType": "PUBLIC",
                            "isMember": True,
                        }
                    }
                ]
            ),
            encoding="utf-8",
        )
        self.db_path = self.mission / ".state" / "actions.sqlite3"
        self.environment = mock.patch.dict(
            os.environ,
            {
                "MISSION": str(self.mission),
                "KEPO_ACTION_DB": str(self.db_path),
                "ADMIN_USER_ID": ADMIN_USER_ID,
                "KEPO_ALLOWED_DM_IDS": MEMBER_ID,
                "KEPO_TIMEZONE": "America/Lima",
            },
            clear=False,
        )
        self.environment.start()
        self.conn = kepo_actions.connect(self.db_path)

    def tearDown(self):
        self.conn.close()
        self.environment.stop()
        self.temporary.cleanup()

    def row(self, action_id):
        return self.conn.execute("SELECT * FROM actions WHERE id = ?", (action_id,)).fetchone()

    def calls(self):
        path = self.mission / "api-calls.jsonl"
        if not path.exists():
            return []
        return [json.loads(line) for line in path.read_text(encoding="utf-8").splitlines()]

    def test_relative_and_iso_schedule_parsing(self):
        self.assertEqual(kepo_actions.parse_run_at("+2m", now=1_000), (1_120, "+2m"))
        timestamp, token = kepo_actions.parse_run_at("2026-08-10T09:00:00-05:00")
        self.assertEqual(timestamp, 1_786_370_400)
        self.assertEqual(token, "2026-08-10T09:00:00-05:00")

    def test_same_event_and_action_are_idempotent(self):
        with mock.patch.dict(os.environ, {"KEPO_ACTION_CONTEXT": "dm-channel:message-1"}):
            first = kepo_actions.enqueue_action(
                self.conn,
                "dm",
                {"target": ADMIN_USER_ID, "text": "entrega única"},
                now=1_000,
            )
            second = kepo_actions.enqueue_action(
                self.conn,
                "dm",
                {"target": ADMIN_USER_ID, "text": "entrega única"},
                now=2_000,
            )
        self.assertEqual(first["id"], second["id"])
        count = self.conn.execute("SELECT COUNT(*) FROM actions").fetchone()[0]
        self.assertEqual(count, 1)

        self.assertTrue(
            kepo_action_worker.run_once(mission=self.mission, conn=self.conn, now=2_000)
        )
        self.assertFalse(
            kepo_action_worker.run_once(mission=self.mission, conn=self.conn, now=2_001)
        )
        self.assertEqual(len(self.calls()), 1)
        self.assertEqual(self.calls()[0]["args"][-1], first["id"])
        self.assertEqual(self.row(first["id"])["status"], "succeeded")

    def test_scheduled_action_does_not_run_early(self):
        action = kepo_actions.enqueue_action(
            self.conn,
            "dm",
            {"target": ADMIN_USER_ID, "text": "dos minutos"},
            "+2m",
            now=10_000,
        )
        self.assertEqual(action["status"], "scheduled")
        self.assertFalse(
            kepo_action_worker.run_once(mission=self.mission, conn=self.conn, now=10_119)
        )
        self.assertEqual(self.calls(), [])
        self.assertTrue(
            kepo_action_worker.run_once(mission=self.mission, conn=self.conn, now=10_120)
        )
        self.assertEqual(len(self.calls()), 1)
        stored = self.row(action["id"])
        self.assertEqual(stored["status"], "succeeded")
        self.assertEqual(stored["external_id"], "dddddddddddddddddddddddd")

    def test_transient_failure_retries_with_backoff(self):
        (self.mission / "fail-once").touch()
        action = kepo_actions.enqueue_action(
            self.conn,
            "post",
            {"target": CHANNEL_ID, "text": "reintento"},
            now=20_000,
        )
        self.assertTrue(
            kepo_action_worker.run_once(mission=self.mission, conn=self.conn, now=20_000)
        )
        failed_once = self.row(action["id"])
        self.assertEqual(failed_once["status"], "retry")
        self.assertEqual(failed_once["attempts"], 1)
        self.assertEqual(failed_once["run_at"], 20_002)
        self.assertFalse(
            kepo_action_worker.run_once(mission=self.mission, conn=self.conn, now=20_001)
        )
        self.assertTrue(
            kepo_action_worker.run_once(mission=self.mission, conn=self.conn, now=20_002)
        )
        self.assertEqual(self.row(action["id"])["status"], "succeeded")

    def test_policy_violation_is_terminal_and_never_calls_pumble(self):
        stranger = "eeeeeeeeeeeeeeeeeeeeeeee"
        action = kepo_actions.enqueue_action(
            self.conn,
            "dm",
            {"target": stranger, "text": "no permitido"},
            now=30_000,
        )
        self.assertTrue(
            kepo_action_worker.run_once(mission=self.mission, conn=self.conn, now=30_000)
        )
        stored = self.row(action["id"])
        self.assertEqual(stored["status"], "failed")
        self.assertIn("not allowed", stored["last_error"])
        self.assertEqual(self.calls(), [])

    def test_cache_lookup_needs_no_pumble_credentials(self):
        users = kepo_actions.cached_users("member")
        self.assertEqual([user["id"] for user in users], [MEMBER_ID])
        channels = kepo_actions.cached_channels()
        self.assertEqual(channels[0]["id"], CHANNEL_ID)

    def test_pm_cli_never_reads_secret_or_calls_api(self):
        source = (Path(__file__).parents[1] / "pm.sh").read_text(encoding="utf-8")
        self.assertNotIn("vigia.env", source)
        self.assertNotIn("pumble-app-api.py", source)
        self.assertIn("kepo_actions.py", source)


if __name__ == "__main__":
    unittest.main()
