import importlib.util
import os
import unittest
from pathlib import Path
from unittest import mock


MODULE_PATH = Path(__file__).parents[1] / "pumble-app-api.py"


def load_module():
    spec = importlib.util.spec_from_file_location("pumble_app_api_test", MODULE_PATH)
    module = importlib.util.module_from_spec(spec)
    with mock.patch.dict(
        os.environ,
        {"PUMBLE_APP_KEY": "test-app", "PUMBLE_BOT_TOKEN": "test-token"},
    ):
        spec.loader.exec_module(module)
    return module


class PumbleIdempotencyTest(unittest.TestCase):
    def setUp(self):
        self.api = load_module()

    def test_existing_local_id_is_returned_without_post(self):
        existing = {"id": "message-id", "localId": "act_same", "text": "hola"}
        calls = []

        def request(path, method="GET", data=None, **_kwargs):
            calls.append((path, method, data))
            return {"messages": [existing]}

        self.api.request = request
        result = self.api.send_message("channel-id", "hola", "act_same")
        self.assertEqual(result, existing)
        self.assertEqual(len(calls), 1)
        self.assertEqual(calls[0][1], "GET")

    def test_new_message_carries_local_id(self):
        calls = []

        def request(path, method="GET", data=None, **_kwargs):
            calls.append((path, method, data))
            if method == "GET":
                return {"messages": []}
            return {"id": "new-message", **data}

        self.api.request = request
        result = self.api.send_message("channel-id", "hola", "act_new")
        self.assertEqual(result["localId"], "act_new")
        self.assertEqual(calls[-1][1], "POST")
        self.assertEqual(calls[-1][2]["localId"], "act_new")
        self.assertTrue(calls[-1][2]["text"].startswith("hola"))
        self.assertIn(self.api.action_marker("act_new"), calls[-1][2]["text"])

    def test_invisible_marker_reconciles_when_pumble_discards_local_id(self):
        marker = self.api.action_marker("act_reconcile")
        existing = {
            "id": "message-id",
            "localId": "",
            "text": "hola" + marker,
        }
        calls = []

        def request(path, method="GET", data=None, **_kwargs):
            calls.append((path, method, data))
            return {"messages": [existing]}

        self.api.request = request
        result = self.api.send_message("channel-id", "hola", "act_reconcile")
        self.assertEqual(result, existing)
        self.assertEqual(len(calls), 1)
        self.assertEqual(calls[0][1], "GET")


if __name__ == "__main__":
    unittest.main()
