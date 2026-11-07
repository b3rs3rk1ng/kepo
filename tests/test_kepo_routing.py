import unittest

from kepo_routing import analyze_messages, recent_context_messages


KEPO_ID = "222222222222222222222222"
KEPO_APP_ID = "111111111111111111111111"
MEMBER_ID = "bbbbbbbbbbbbbbbbbbbbbbbb"
TEAMMATE_ID = "cccccccccccccccccccccccc"
USERS = {
    KEPO_ID: "Kepo",
    MEMBER_ID: "Member Example",
    TEAMMATE_ID: "Teammate Example",
}


def message(message_id, timestamp, author, text="", files=None, author_app_id=None):
    return {
        "id": message_id,
        "timestampMilli": timestamp,
        "author": author,
        "authorAppId": author_app_id,
        "text": text,
        "files": files or [],
        "deleted": False,
        "subtype": "",
    }


def analyze(messages, last_ts):
    return analyze_messages(
        messages,
        last_ts=last_ts,
        kepo_id=KEPO_ID,
        kepo_app_id=KEPO_APP_ID,
        aliases=["kepo"],
        users=USERS,
    )


class KepoRoutingTests(unittest.TestCase):
    def test_recent_context_is_before_trigger_bounded_and_keeps_kepo(self):
        old = message("old", 1_000, MEMBER_ID, text="fuera de ventana")
        kepo = message(
            "kepo",
            10_000,
            KEPO_ID,
            text="Cuál es la nueva fecha?",
            author_app_id=KEPO_APP_ID,
        )
        deadline = message("deadline", 11_000, MEMBER_ID, text="Hasta jueves 7pm")
        trigger = message("trigger", 12_000, TEAMMATE_ID, text="Kepo, recuérdame el deadline")
        future = message("future", 13_000, TEAMMATE_ID, text="Gracias Member")

        result = recent_context_messages(
            [old, kepo, deadline, trigger, future],
            trigger_timestamp=12_000,
            trigger_message_id="trigger",
            kepo_id=KEPO_ID,
            kepo_app_id=KEPO_APP_ID,
            context_window_ms=3_000,
            limit=2,
        )

        self.assertEqual([m["id"] for m in result], ["kepo", "deadline"])

    def test_recovers_file_message_already_behind_cursor(self):
        upload = message(
            "upload",
            1_000_000,
            MEMBER_ID,
            files=[{"id": "file-1", "name": "AUDITORIA BOLIVIA.docx"}],
        )
        instruction = message(
            "instruction",
            1_029_000,
            MEMBER_ID,
            text="Kepo revisa esto y modifica segun las condiciones",
        )

        result = analyze([upload, instruction], last_ts=1_000_000)

        self.assertEqual([m["id"] for m in result["messages"]], ["upload", "instruction"])
        self.assertTrue(result["addressed"])

    def test_does_not_reuse_stale_attachment(self):
        upload = message("upload", 1_000_000, MEMBER_ID, files=[{"id": "file-1"}])
        instruction = message("instruction", 1_301_000, MEMBER_ID, text="Kepo revisa esto")

        result = analyze([upload, instruction], last_ts=1_000_000)

        self.assertEqual([m["id"] for m in result["messages"]], ["instruction"])

    def test_silences_message_mentioning_only_member(self):
        kepo = message("kepo", 2_000_000, KEPO_ID, text="Ya quedó.", author_app_id=KEPO_APP_ID)
        to_member = message(
            "human",
            2_010_000,
            TEAMMATE_ID,
            text=f"<<@{MEMBER_ID}>> revisa esto por favor",
        )

        result = analyze([kepo, to_member], last_ts=2_000_000)

        self.assertTrue(result["directed_elsewhere"])
        self.assertTrue(result["continuing"])
        self.assertFalse(result["addressed"])

    def test_silences_plain_name_addressee(self):
        to_member = message("human", 3_000_000, TEAMMATE_ID, text="Member, revisa esto por favor")

        result = analyze([to_member], last_ts=0)

        self.assertTrue(result["directed_elsewhere"])

    def test_kepo_mention_wins_when_other_person_is_also_mentioned(self):
        text = f"Kepo, qué opinas de lo que dijo <<@{MEMBER_ID}>>?"
        request = message("human", 4_000_000, TEAMMATE_ID, text=text)

        result = analyze([request], last_ts=0)

        self.assertTrue(result["addressed"])
        self.assertFalse(result["directed_elsewhere"])

    def test_continuation_requires_kepo_to_be_immediately_before(self):
        kepo = message("kepo", 5_000_000, KEPO_ID, text="Qué falta?", author_app_id=KEPO_APP_ID)
        human_reply = message("reply", 5_010_000, MEMBER_ID, text="Falta la firma")
        side_conversation = message("side", 5_020_000, TEAMMATE_ID, text="Lo veo mañana")

        first = analyze([kepo, human_reply], last_ts=5_000_000)
        second = analyze([kepo, human_reply, side_conversation], last_ts=5_010_000)

        self.assertTrue(first["continuing"])
        self.assertFalse(second["continuing"])

    def test_old_kepo_message_is_not_a_continuation(self):
        kepo = message("kepo", 6_000_000, KEPO_ID, text="Qué falta?", author_app_id=KEPO_APP_ID)
        reply = message("reply", 7_800_001, MEMBER_ID, text="Falta la firma")

        result = analyze([kepo, reply], last_ts=6_000_000)

        self.assertFalse(result["continuing"])


if __name__ == "__main__":
    unittest.main()
