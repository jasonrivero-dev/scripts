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

MATCHING = dict(cloud_common.INGEST_PRESET_SETTINGS)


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
    def test_existing_matching_preset_is_already_present(self):
        cur = ScriptedCursor([[(7, MATCHING)]])
        self.assertTrue(seed_module.seed(cur, 1555, True).startswith("already present"))
        self.assertEqual(wrote(cur), [])

    def test_preset_with_other_settings_does_not_count(self):
        cur = ScriptedCursor([[(7, {"gas_type": "x"})], [("YES",)]])
        self.assertTrue(seed_module.seed(cur, 1555, False).startswith("would insert"))
        self.assertEqual(wrote(cur), [])

    def test_not_nullable_user_id_stops_without_writing(self):
        cur = ScriptedCursor([[], [("NO",)]])
        message = seed_module.seed(cur, 1555, True)
        self.assertTrue(message.startswith("error:"))
        self.assertEqual(wrote(cur), [])

    def test_apply_inserts_the_dev_settings_with_the_marker_procedure(self):
        cur = ScriptedCursor([[], [("YES",)], [(42,)]])
        self.assertEqual(seed_module.seed(cur, 1555, True), "created: preset id 42 for robot 1555")
        statement, params = [s for s in cur.statements if s[0].startswith("INSERT")][0]
        self.assertEqual(params[0], 1555)
        self.assertEqual(params[1], cloud_common.INGEST_PRESET_PROCEDURE)
        self.assertEqual(json.loads(params[2]), cloud_common.INGEST_PRESET_SETTINGS)

    def test_remove_reports_already_removed_and_deletes_only_marked_presets(self):
        self.assertTrue(seed_module.remove(ScriptedCursor([[]]), 1555, True).startswith("already removed"))
        cur = ScriptedCursor([[(9,)], []])
        self.assertTrue(seed_module.remove(cur, 1555, False).startswith("would delete"))
        self.assertEqual(wrote(cur), [])
        cur = ScriptedCursor([[(9,)], []])
        self.assertIn("deleted 1", seed_module.remove(cur, 1555, True))
        self.assertEqual(cur.statements[0][1], (1555, cloud_common.INGEST_PRESET_PROCEDURE))
        self.assertEqual(wrote(cur), ["DELETE FROM weld_monitoring_presets WHERE id = ANY(%s)"])


if __name__ == "__main__":
    unittest.main()
