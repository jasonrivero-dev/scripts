import importlib.util
import json
import sys
import unittest
from pathlib import Path

SCRIPT_DIR = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(SCRIPT_DIR))
import cloud_common

spec = importlib.util.spec_from_file_location("cloud_preset_seed", SCRIPT_DIR / "cloud-preset-seed.py")
seed_module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(seed_module)

COMBOS = cloud_common.INGEST_PRESET_COMBOS
PROCEDURES = list(COMBOS)  # insertion order: perf-ingest, perf-ingest-2, perf-ingest-3


class ScriptedCursor:
    """Returns the queued result for each execute(); records every statement."""

    def __init__(self, results):
        self.results = list(results)
        self.statements = []
        self.current = []

    def execute(self, query, params=None):
        self.statements.append((" ".join(query.split()), params))
        self.current = self.results.pop(0) if self.results else []

    def fetchall(self):
        return self.current

    def fetchone(self):
        return self.current[0] if self.current else None


def wrote(cursor):
    return [s for s, _ in cursor.statements if s.startswith(("INSERT", "DELETE"))]


class SeedTests(unittest.TestCase):
    def test_existing_matching_presets_are_already_present(self):
        all_rows = [(10 + i, settings) for i, settings in enumerate(COMBOS.values())]
        cur = ScriptedCursor([all_rows, all_rows, all_rows])
        message = seed_module.seed(cur, 1555, True)
        for procedure in PROCEDURES:
            self.assertIn(f"'{procedure}': already present", message)
        self.assertEqual(wrote(cur), [])

    def test_preset_with_other_settings_does_not_count(self):
        # Only the first two combos have a live matching row; the third doesn't exist yet.
        present_rows = [(10, COMBOS["perf-ingest"]), (11, COMBOS["perf-ingest-2"])]
        cur = ScriptedCursor([present_rows, present_rows, present_rows, [("YES",)]])
        message = seed_module.seed(cur, 1555, False)
        self.assertIn("'perf-ingest': already present", message)
        self.assertIn("'perf-ingest-2': already present", message)
        self.assertIn("'perf-ingest-3': would insert", message)
        self.assertEqual(wrote(cur), [])

    def test_not_nullable_user_id_stops_every_combo_without_writing(self):
        cur = ScriptedCursor([[], [("NO",)], [], []])
        message = seed_module.seed(cur, 1555, True)
        for procedure in PROCEDURES:
            self.assertIn(f"error: '{procedure}'", message)
        self.assertEqual(wrote(cur), [])

    def test_apply_inserts_each_combo_with_its_own_procedure_and_settings(self):
        cur = ScriptedCursor([[], [("YES",)], [(42,)], [], [(43,)], [], [(44,)]])
        message = seed_module.seed(cur, 1555, True)
        for procedure, preset_id in zip(PROCEDURES, (42, 43, 44)):
            self.assertIn(f"'{procedure}': created preset id {preset_id}", message)
        inserts = [s for s in cur.statements if s[0].startswith("INSERT")]
        self.assertEqual(len(inserts), 3)
        for (statement, params), procedure in zip(inserts, PROCEDURES):
            self.assertEqual(params[0], 1555)
            self.assertEqual(params[1], procedure)
            self.assertEqual(json.loads(params[2]), COMBOS[procedure])

    def test_apply_only_inserts_the_missing_combo(self):
        present_rows = [(10, COMBOS["perf-ingest"]), (11, COMBOS["perf-ingest-2"])]
        cur = ScriptedCursor([present_rows, present_rows, present_rows, [("YES",)], [(44,)]])
        message = seed_module.seed(cur, 1555, True)
        self.assertIn("'perf-ingest': already present", message)
        self.assertIn("'perf-ingest-2': already present", message)
        self.assertIn("'perf-ingest-3': created preset id 44", message)
        self.assertEqual(wrote(cur), ["INSERT INTO weld_monitoring_presets (robot_id, user_id, "
                                       "procedure, settings, created_at) VALUES (%s, NULL, %s, %s, now()) "
                                       "RETURNING id"])


class RemoveTests(unittest.TestCase):
    def test_remove_reports_already_removed_for_every_combo(self):
        cur = ScriptedCursor([[], [], []])
        message = seed_module.remove(cur, 1555, True)
        for procedure in PROCEDURES:
            self.assertIn(f"'{procedure}': already removed", message)
        self.assertEqual(wrote(cur), [])

    def test_remove_would_delete_without_apply(self):
        cur = ScriptedCursor([[(9,)], [], []])
        message = seed_module.remove(cur, 1555, False)
        self.assertIn("'perf-ingest': would delete 1 preset(s)", message)
        self.assertIn("'perf-ingest-2': already removed", message)
        self.assertIn("'perf-ingest-3': already removed", message)
        self.assertEqual(wrote(cur), [])

    def test_remove_deletes_only_the_present_combo(self):
        cur = ScriptedCursor([[(9,)], [], []])
        message = seed_module.remove(cur, 1555, True)
        self.assertIn("'perf-ingest': deleted 1 preset(s)", message)
        self.assertIn("'perf-ingest-2': already removed", message)
        self.assertIn("'perf-ingest-3': already removed", message)
        self.assertEqual(cur.statements[0][1], (1555, "perf-ingest"))
        self.assertEqual(wrote(cur), ["DELETE FROM weld_monitoring_presets WHERE id = ANY(%s)"])


if __name__ == "__main__":
    unittest.main()
