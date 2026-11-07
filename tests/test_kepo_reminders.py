import datetime as dt
import json
import os
from unittest import mock
import tempfile
import unittest
from pathlib import Path
from zoneinfo import ZoneInfo

from kepo_reminders import (
    START_MARKER,
    active,
    add_or_update,
    due,
    load,
    mark_notified,
    reminder_text,
    save,
    set_status,
    update_reminder,
)


LIMA = ZoneInfo("America/Lima")


class KepoReminderTests(unittest.TestCase):
    def setUp(self):
        self.timezone = mock.patch.dict(os.environ, {"KEPO_TIMEZONE": "America/Lima"})
        self.timezone.start()
        self.addCleanup(self.timezone.stop)
        self.temporary = tempfile.TemporaryDirectory()
        self.path = Path(self.temporary.name) / "memory.md"
        self.path.write_text("# Memoria\n\nContexto humano que no debe perderse.\n", encoding="utf-8")

    def tearDown(self):
        self.temporary.cleanup()

    def test_persists_structured_section_inside_memory(self):
        document, reminders = load(self.path)
        item = add_or_update(
            reminders,
            kind="entrega",
            title="Revisión del documento de ejemplo",
            owner_name="Member Example",
            owner_id="member",
            due_at="2026-08-13T19:00:00-05:00",
            evidence="Pumble #example",
            notify_user_id="admin",
            current=dt.datetime(2026, 8, 13, 16, 0, tzinfo=LIMA),
        )
        save(document, reminders, self.path)

        saved_document, saved = load(self.path)
        self.assertIn("Contexto humano que no debe perderse.", saved_document)
        self.assertIn(START_MARKER, saved_document)
        self.assertEqual(saved, [item])
        self.assertEqual(saved[0]["kind"], "entrega")

    def test_same_commitment_updates_deadline_without_duplicate(self):
        reminders = []
        first = add_or_update(
            reminders,
            kind="entrega",
            title="Revisión del documento",
            owner_name="Member",
            due_at="2026-08-11T09:00:00-05:00",
            current=dt.datetime(2026, 8, 11, 8, 0, tzinfo=LIMA),
        )
        mark_notified(reminders, first["id"], dt.datetime(2026, 8, 11, 9, 0, tzinfo=LIMA))
        second = add_or_update(
            reminders,
            kind="entrega",
            title="Revisión del documento",
            owner_name="Member",
            due_at="2026-08-13T19:00:00-05:00",
            current=dt.datetime(2026, 8, 11, 10, 34, tzinfo=LIMA),
        )

        self.assertEqual(len(reminders), 1)
        self.assertEqual(first["id"], second["id"])
        self.assertEqual(second["due_at"], "2026-08-13T19:00:00-05:00")
        self.assertIsNone(second["last_notified_at"])

    def test_due_compares_lima_time_and_notifies_once(self):
        reminders = []
        item = add_or_update(
            reminders,
            kind="seguimiento",
            title="Revisar respuesta del equipo",
            owner_name="Owner",
            due_at="2026-08-13T19:00:00-05:00",
            current=dt.datetime(2026, 8, 13, 16, 0, tzinfo=LIMA),
        )

        self.assertEqual(due(reminders, dt.datetime(2026, 8, 13, 18, 59, tzinfo=LIMA)), [])
        self.assertEqual(due(reminders, dt.datetime(2026, 8, 13, 19, 0, tzinfo=LIMA)), [item])
        mark_notified(reminders, item["id"], dt.datetime(2026, 8, 13, 19, 0, tzinfo=LIMA))
        self.assertEqual(due(reminders, dt.datetime(2026, 8, 13, 21, 0, tzinfo=LIMA)), [])

    def test_completion_removes_item_from_active_agenda(self):
        reminders = []
        item = add_or_update(
            reminders,
            kind="reunion",
            title="Reunión real con Member",
            owner_name="Owner",
            due_at="2026-08-14T10:00:00-05:00",
        )
        set_status(reminders, item["id"], "cumplido", dt.datetime(2026, 8, 14, 11, 0, tzinfo=LIMA))

        self.assertEqual(active(reminders), [])
        self.assertEqual(item["kind"], "reunion")

    def test_notification_preserves_commitment_type(self):
        reminders = []
        delivery = add_or_update(
            reminders,
            kind="entrega",
            title="Revisión del documento",
            owner_name="Member",
            due_at="2026-08-13T19:00:00-05:00",
        )
        meeting = add_or_update(
            reminders,
            kind="reunion",
            title="Revisión semanal",
            owner_name="Owner",
            due_at="2026-08-14T10:00:00-05:00",
        )

        self.assertIn("entrega pendiente", reminder_text(delivery))
        self.assertNotIn("reunión", reminder_text(delivery))
        self.assertIn("Recordatorio de reunión", reminder_text(meeting))

    def test_update_existing_id_resets_notification(self):
        reminders = []
        item = add_or_update(
            reminders,
            kind="tarea",
            title="Enviar documento",
            owner_name="Owner",
            due_at="2026-08-13T17:00:00-05:00",
        )
        mark_notified(reminders, item["id"])
        updated = update_reminder(
            reminders,
            item["id"],
            due_at="2026-08-13T20:00:00-05:00",
            evidence="Nueva fecha aceptada",
        )

        self.assertIsNone(updated["last_notified_at"])
        self.assertEqual(updated["evidence"], "Nueva fecha aceptada")


if __name__ == "__main__":
    unittest.main()
