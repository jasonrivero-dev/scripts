import copy
import importlib.util
import io
import json
import os
import random
import stat
import sys
import tempfile
import unittest
from argparse import Namespace
from datetime import datetime
from pathlib import Path
from unittest.mock import patch

import psycopg2

import cloud_common


SCRIPT_DIR = Path(__file__).resolve().parents[1]
os.environ.update({
    "CLOUD_INGEST_ENV": "dev",
    "CLOUD_INGEST_SECRETS_DIR": "/tmp/cloud-ingest-test-secrets",
    "CLOUD_INGEST_DB_LOCAL_PORT": "25432",
    "CLOUD_INGEST_ES_LOOPBACK": "127.0.0.1",
    "CLOUD_INGEST_AWS_REGION": "us-west-2",
    "CLOUD_INGEST_AWS_PROFILE": "test-profile",
    "CLOUD_INGEST_ROBOT_ID": "1555",
    "CLOUD_INGEST_INGESTER_REPO": "/tmp/cloud-ingest-test-ingester",
    "CLOUD_INGEST_LOG_DIR": "/tmp/cloud-ingest-test-logs",
})
sys.path.insert(0, str(SCRIPT_DIR))
spec = importlib.util.spec_from_file_location("cloud_ingest", SCRIPT_DIR / "cloud-ingest.py")
cloud_ingest = importlib.util.module_from_spec(spec)
spec.loader.exec_module(cloud_ingest)


FEEDBACK_TYPES = {
    "autonomy_dist_x_raw": "i16",
    "autonomy_dist_y_raw": "i16",
    "camera_temp": "f32",
    "live_amps": "f32",
    "live_travel_speed": "f32",
    "live_trim": "f32",
    "live_voltage": "f32",
    "live_weave_amplitude": "f32",
    "live_weave_frequency": "f32",
    "live_wfs": "i16",
    "max_gap_measurement": "f32",
    "prescan_gap_measurement": "f32",
}
SCHEMA = {
    "arc_time": "u32",
    "plc_time": "u64",
    "timestamp": "String",
    **FEEDBACK_TYPES,
    "job_id": "String",
}


def empty_audit_state():
    return {
        "run_id_field": "run_id",
        "job_id_field": "weld_session.job_id.keyword",
        "coarse": False,
        "opensearch_counts": {},
        "opensearch_summary": None,
        "opensearch_unkeyed_docs": 0,
        "postgres_counts": {},
    }


def complete_audit_state(run_count):
    run_ids = range(
        cloud_ingest.RUN_ID_BASE + 1,
        cloud_ingest.RUN_ID_BASE + run_count + 1,
    )
    return {
        "run_id_field": "run_id",
        "job_id_field": "weld_session.job_id.keyword",
        "coarse": False,
        "opensearch_counts": {
            run_id: cloud_ingest.POINTS_PER_RUN + 1 for run_id in run_ids
        },
        "opensearch_summary": None,
        "opensearch_unkeyed_docs": 0,
        "postgres_counts": {
            run_id: 1 for run_id in range(
                cloud_ingest.RUN_ID_BASE + 1,
                cloud_ingest.RUN_ID_BASE + run_count + 1,
            )
        },
    }


class FakeResponse:
    def __init__(self, payload, ok=True, status_code=200, text=""):
        self.payload = payload
        self.ok = ok
        self.status_code = status_code
        self.text = text

    def json(self):
        return self.payload


class FakeProc:
    def __init__(self, lines, returncode=0):
        self.stdout = iter(lines)
        self.returncode = returncode

    def wait(self):
        return self.returncode


class FakeCursor:
    def __init__(self, rows, rowcount=0):
        self.rows = rows
        self.rowcount = rowcount
        self.query = None
        self.params = None

    def __enter__(self):
        return self

    def __exit__(self, exc_type, exc_value, traceback):
        return False

    def execute(self, query, params):
        self.query = query
        self.params = params

    def fetchall(self):
        return self.rows


class FakeConnection:
    def __init__(self, rows, rowcount=0):
        self.fake_cursor = FakeCursor(rows, rowcount)
        self.closed = False
        self.committed = False

    def cursor(self):
        return self.fake_cursor

    def commit(self):
        self.committed = True

    def close(self):
        self.closed = True


def make_template():
    rows = []
    for row_index in range(2):
        values = []
        for field, value_type in SCHEMA.items():
            if field == "arc_time":
                value = 97000 + row_index * 10
            elif field == "plc_time":
                value = 21000000 + row_index * 10
            elif field == "timestamp":
                value = f"2026-01-01T12:00:00.{row_index * 10:03d}Z"
            elif field == "job_id":
                value = "NA"
            elif value_type == "i16":
                value = 0
            else:
                value = 0.0
            values.append(value)
        rows.append(values)
    return {
        "version": "2.3",
        "schema": SCHEMA.copy(),
        "values": rows,
        "weld_summary": {"operator_name": "test-operator"},
    }


class CloudIngestTemplateTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.range_map = cloud_ingest.load_range_map()

    def setUp(self):
        patcher = patch.object(cloud_ingest, "require_matching_preset")
        patcher.start()
        self.addCleanup(patcher.stop)

    def test_build_varied_template_uses_ranges_and_preserves_structure(self):
        original = make_template()
        original_copy = copy.deepcopy(original)
        result = cloud_ingest.build_varied_template(
            original, self.range_map, row_count=50, rng=random.Random(7)
        )

        self.assertEqual(original, original_copy)
        self.assertEqual(result["schema"], original["schema"])
        self.assertEqual(result["weld_summary"], original["weld_summary"])
        self.assertEqual(len(result["values"]), 50)

        field_indexes = {field: index for index, field in enumerate(SCHEMA)}
        for field, value_type in FEEDBACK_TYPES.items():
            entry = self.range_map[field]
            low, high = cloud_ingest.numeric_bounds(entry["Probable Range"], field)
            values = [row[field_indexes[field]] for row in result["values"]]
            self.assertGreaterEqual(min(values), low)
            self.assertLessEqual(max(values), high)
            self.assertGreater(len(set(values)), 1)
            if value_type == "i16":
                self.assertTrue(all(type(value) is int for value in values))
            else:
                self.assertTrue(all(type(value) is float for value in values))

        arc_times = [row[field_indexes["arc_time"]] for row in result["values"]]
        plc_times = [row[field_indexes["plc_time"]] for row in result["values"]]
        self.assertEqual(arc_times, [97000 + 10 * index for index in range(50)])
        self.assertEqual(plc_times, [21000000 + 10 * index for index in range(50)])

        timestamps = [
            datetime.fromisoformat(row[field_indexes["timestamp"]].replace("Z", "+00:00"))
            for row in result["values"]
        ]
        self.assertEqual(
            [int((value - timestamps[0]).total_seconds() * 1000) for value in timestamps],
            [10 * index for index in range(50)],
        )
        self.assertEqual({row[field_indexes["job_id"]] for row in result["values"]}, {"NA"})

    def test_missing_or_malformed_feedback_ranges_fail(self):
        missing_range = self.range_map.copy()
        del missing_range["live_amps"]
        with self.assertRaisesRegex(ValueError, "live_amps"):
            cloud_ingest.build_varied_template(make_template(), missing_range, rng=random.Random(1))

        malformed_range = self.range_map.copy()
        malformed_range["live_amps"] = dict(malformed_range["live_amps"])
        malformed_range["live_amps"]["Probable Range"] = "unknown"
        with self.assertRaisesRegex(ValueError, "live_amps"):
            cloud_ingest.build_varied_template(make_template(), malformed_range, rng=random.Random(1))

    def test_incompatible_schema_type_fails(self):
        template = make_template()
        template["schema"]["live_wfs"] = "f32"
        with self.assertRaisesRegex(ValueError, "live_wfs"):
            cloud_ingest.build_varied_template(template, self.range_map, rng=random.Random(1))

    def test_time_sequence_cannot_overflow_unsigned_schema_type(self):
        template = make_template()
        arc_time_index = list(SCHEMA).index("arc_time")
        template["values"][0][arc_time_index] = (1 << 32) - 5
        with self.assertRaisesRegex(ValueError, "arc_time"):
            cloud_ingest.build_varied_template(template, self.range_map, rng=random.Random(1))

    def test_private_template_is_owner_only(self):
        template = cloud_ingest.build_varied_template(
            make_template(), self.range_map, rng=random.Random(7)
        )
        with tempfile.TemporaryDirectory() as directory:
            path = cloud_ingest.write_private_template(template, directory)
            self.assertEqual(stat.S_IMODE(os.stat(path).st_mode), 0o600)
            with open(path, encoding="utf-8") as file:
                self.assertEqual(len(json.load(file)["values"]), 50)

    def test_dry_run_does_not_transform_template(self):
        args = Namespace(probe=False, runs=1, dry_run=True, template=None)
        with (
            patch.object(cloud_ingest, "current_total", return_value=100),
            patch.object(cloud_ingest, "audit_synthetic_state", return_value=empty_audit_state()),
            patch.object(cloud_ingest, "print_plan"),
            patch.object(cloud_ingest, "build_varied_template") as transform,
            patch.object(cloud_ingest, "run_ingester_tee_scrubbed") as run_ingester,
        ):
            cloud_ingest.do_ingest(args, None, "index", None)
        transform.assert_not_called()
        run_ingester.assert_not_called()

    def test_explicit_runs_is_never_capped_by_default_target(self):
        requested = cloud_ingest.DEFAULT_TARGET_TOTAL + 5000
        args = Namespace(probe=False, runs=requested, dry_run=True, template=None)
        with (
            patch.object(cloud_ingest, "current_total", return_value=100),
            patch.object(cloud_ingest, "audit_synthetic_state", return_value=empty_audit_state()),
            patch.object(cloud_ingest, "print_plan") as print_plan,
        ):
            cloud_ingest.do_ingest(args, None, "index", None)
        print_plan.assert_called_once_with(requested, 100, label="Runs to add")

    def test_partial_synthetic_data_stops_before_ingester(self):
        args = Namespace(probe=False, runs=1, dry_run=False, template="unused.json")
        partial_state = {
            "coarse": False,
            "opensearch_counts": {cloud_ingest.RUN_ID_BASE + 1: 50},
            "opensearch_summary": None,
            "opensearch_unkeyed_docs": 0,
            "postgres_counts": {},
        }
        with (
            patch.object(cloud_ingest, "current_total", return_value=100),
            patch.object(cloud_ingest, "audit_synthetic_state", return_value=partial_state),
            patch.object(cloud_ingest, "build_varied_template") as transform,
            patch.object(cloud_ingest, "run_ingester_tee_scrubbed") as run_ingester,
        ):
            with self.assertRaisesRegex(SystemExit, "partial or conflicting"):
                cloud_ingest.do_ingest(args, None, "index", None)
        transform.assert_not_called()
        run_ingester.assert_not_called()

    def test_complete_batch_is_verified_noop_before_template_generation(self):
        args = Namespace(probe=False, runs=1, dry_run=False, template="unused.json")
        with (
            patch.object(cloud_ingest, "current_total", return_value=100),
            patch.object(cloud_ingest, "audit_synthetic_state",
                         return_value=complete_audit_state(1)),
            patch.object(cloud_ingest, "print_plan") as print_plan,
            patch.object(cloud_ingest, "build_varied_template") as transform,
            patch.object(cloud_ingest, "run_ingester_tee_scrubbed") as run_ingester,
        ):
            cloud_ingest.do_ingest(args, None, "index", None)
        print_plan.assert_not_called()
        transform.assert_not_called()
        run_ingester.assert_not_called()

    def test_empty_batch_is_ingested_and_post_audit_is_required(self):
        args = Namespace(probe=False, runs=1, dry_run=False, template="sample.json")
        states = [empty_audit_state(), complete_audit_state(1)]
        with (
            patch.object(cloud_ingest, "current_total", side_effect=[100, 101]),
            patch.object(cloud_ingest, "audit_synthetic_state", side_effect=states),
            patch.object(cloud_ingest, "read_json_file", return_value=make_template()),
            patch.object(cloud_ingest, "load_range_map", return_value=self.range_map),
            patch.object(cloud_ingest, "build_varied_template", return_value=make_template()),
            patch.object(cloud_ingest, "raw_robot_doc_count", return_value=1000),
            patch.object(cloud_ingest, "wait_for_expected_doc_count", return_value=1051),
            patch.object(cloud_ingest, "run_ingester_tee_scrubbed",
                         return_value=(0, "test-log")) as run_ingester,
        ):
            cloud_ingest.do_ingest(args, "example", "index", {
                "name": "test-db", "username": "test-user", "password": "test-password",
            })
        run_ingester.assert_called_once()

    def test_post_ingest_audit_mismatch_returns_failure(self):
        args = Namespace(probe=False, runs=1, dry_run=False, template="sample.json")
        partial_state = {
            "coarse": False,
            "opensearch_counts": {cloud_ingest.RUN_ID_BASE + 1: 50},
            "opensearch_summary": None,
            "opensearch_unkeyed_docs": 0,
            "postgres_counts": {cloud_ingest.RUN_ID_BASE + 1: 1},
        }
        with (
            patch.object(cloud_ingest, "current_total", side_effect=[100, 101]),
            patch.object(cloud_ingest, "audit_synthetic_state",
                         side_effect=[empty_audit_state(), partial_state]),
            patch.object(cloud_ingest, "read_json_file", return_value=make_template()),
            patch.object(cloud_ingest, "load_range_map", return_value=self.range_map),
            patch.object(cloud_ingest, "build_varied_template", return_value=make_template()),
            patch.object(cloud_ingest, "raw_robot_doc_count", return_value=1000),
            patch.object(cloud_ingest, "wait_for_expected_doc_count", return_value=1051),
            patch.object(cloud_ingest, "run_ingester_tee_scrubbed",
                         return_value=(0, "test-log")) as run_ingester,
        ):
            with self.assertRaisesRegex(SystemExit, "Verification failed"):
                cloud_ingest.do_ingest(args, "example", "index", {
                    "name": "test-db", "username": "test-user", "password": "test-password",
                })
        run_ingester.assert_called_once()


class CloudIngestPresetPreconditionTests(unittest.TestCase):
    MATCHING = dict(cloud_common.INGEST_PRESET_SETTINGS)

    def run_check(self, rows):
        connection = FakeConnection(rows)
        with patch.object(cloud_ingest, "pg_connect", return_value=connection):
            cloud_ingest.require_matching_preset({})
        return connection

    def test_matching_live_preset_passes_and_closes_the_connection(self):
        connection = self.run_check([(self.MATCHING,)])
        self.assertTrue(connection.closed)
        self.assertIn("deleted_at IS NULL", connection.fake_cursor.query)

    def test_no_preset_row_stops_before_writing(self):
        with self.assertRaisesRegex(SystemExit, "no live weld_monitoring_presets row matching"):
            self.run_check([])

    def test_preset_with_other_settings_stops(self):
        other = dict(self.MATCHING, gas_type="100% CO2")
        with self.assertRaisesRegex(SystemExit, "cloud-preset-seed.sh"):
            self.run_check([(other,)])

    def test_any_matching_preset_among_several_passes(self):
        self.run_check([({"gas_type": "x"},), (self.MATCHING,)])


class CloudIngestAuditTests(unittest.TestCase):
    def mapping(self, run_id_type="long", job_id_mapping=None):
        if job_id_mapping is None:
            job_id_mapping = {"type": "keyword"}
        return {
            "synthetic-index": {
                "mappings": {
                    "properties": {
                        "run_id": {"type": run_id_type},
                        "weld_session": {
                            "properties": {"job_id": job_id_mapping},
                        },
                    },
                },
            },
        }

    def test_resolves_numeric_run_id_and_text_keyword_job_id(self):
        mapping = self.mapping(
            job_id_mapping={
                "type": "text",
                "fields": {"keyword": {"type": "keyword"}},
            }
        )
        self.assertEqual(
            cloud_ingest.resolve_audit_fields(mapping),
            ("run_id", "weld_session.job_id.keyword"),
        )

    def test_mapping_rejects_missing_and_inconsistent_fields(self):
        missing = self.mapping()
        del missing["synthetic-index"]["mappings"]["properties"]["run_id"]
        with self.assertRaisesRegex(ValueError, "missing field run_id"):
            cloud_ingest.resolve_audit_fields(missing)

        inconsistent = self.mapping()
        inconsistent["second-index"] = self.mapping("keyword")["synthetic-index"]
        with self.assertRaisesRegex(ValueError, "mappings disagree"):
            cloud_ingest.resolve_audit_fields(inconsistent)

    def audit_response(self, terminated_early, total):
        return {
            "timed_out": False,
            "terminated_early": terminated_early,
            "_shards": {"failed": 0},
            "hits": {"total": total},
            "aggregations": {"runs": {"buckets": [], "sum_other_doc_count": 0}, "missing_run_id": {"doc_count": 0}},
        }

    def test_terminated_early_is_accepted_when_the_plain_count_equals_the_total(self):
        for value in (0, 51):
            with self.subTest(value=value):
                response = self.audit_response(True, {"value": value, "relation": "eq"})
                self.assertIn("runs", cloud_ingest._validated_aggregations(response, lambda v=value: v))

    def test_terminated_early_is_rejected_when_the_counts_differ_or_the_total_is_unknown(self):
        cases = (({"value": 51, "relation": "eq"}, 60), ({"value": 0, "relation": "gte"}, 0), (None, 0), (0, 0))
        for total, plain in cases:
            with self.subTest(total=total, plain=plain):
                with self.assertRaisesRegex(ValueError, "terminated early"):
                    cloud_ingest._validated_aggregations(self.audit_response(True, total), lambda p=plain: p)

    def test_terminated_early_without_a_plain_count_is_rejected(self):
        with self.assertRaisesRegex(ValueError, "terminated early"):
            cloud_ingest._validated_aggregations(self.audit_response(True, {"value": 0, "relation": "eq"}))

    def test_not_terminated_early_is_unaffected(self):
        response = self.audit_response(False, {"value": 3, "relation": "eq"})
        self.assertIn("runs", cloud_ingest._validated_aggregations(response))

    def test_coarse_audit_tolerates_a_cardinality_estimate_off_by_one(self):
        # OpenSearch's cardinality agg is a HyperLogLog++ estimate - approximate by design, even
        # under precision_threshold. A real 20,000-run batch reproducibly estimated 20,001 while
        # every exact signal (min, max, total_docs, Postgres's own exact count) agreed - this must
        # not fail the audit.
        expected_run_ids = {cloud_ingest.RUN_ID_BASE + i for i in range(1, 20001)}
        expected_docs = cloud_ingest.POINTS_PER_RUN + 1
        summary = {
            "cardinality": 20001,  # off by one; min/max/total_docs below are the real signal
            "min": cloud_ingest.RUN_ID_BASE + 1,
            "max": cloud_ingest.RUN_ID_BASE + 20000,
            "total_docs": 20000 * expected_docs,
        }
        self.assertEqual(
            cloud_ingest._audit_issues_coarse(summary, expected_run_ids, expected_run_ids), []
        )
        self.assertEqual(
            cloud_ingest._audit_issues_coarse(summary, expected_run_ids, None), []
        )

    def test_coarse_audit_still_catches_a_real_range_or_total_mismatch(self):
        expected_run_ids = {cloud_ingest.RUN_ID_BASE + i for i in range(1, 11)}
        expected_docs = cloud_ingest.POINTS_PER_RUN + 1
        wrong_range = {
            "cardinality": 10, "min": cloud_ingest.RUN_ID_BASE + 1,
            "max": cloud_ingest.RUN_ID_BASE + 9, "total_docs": 10 * expected_docs,
        }
        self.assertTrue(any(
            "range does not match" in issue
            for issue in cloud_ingest._audit_issues_coarse(wrong_range, expected_run_ids, expected_run_ids)
        ))
        wrong_total = {
            "cardinality": 10, "min": cloud_ingest.RUN_ID_BASE + 1,
            "max": cloud_ingest.RUN_ID_BASE + 10, "total_docs": 10 * expected_docs - 1,
        }
        self.assertTrue(any(
            "total document(s)" in issue
            for issue in cloud_ingest._audit_issues_coarse(wrong_total, expected_run_ids, expected_run_ids)
        ))

    def test_backing_index_without_weld_session_is_skipped(self):
        mapping = self.mapping()
        mapping["empty-index"] = {"mappings": {"properties": {"run_id": {"type": "long"}}}}
        self.assertEqual(
            cloud_ingest.resolve_audit_fields(mapping),
            ("run_id", "weld_session.job_id"),
        )

    def test_mapping_without_weld_session_anywhere_is_rejected(self):
        mapping = {"only": {"mappings": {"properties": {"run_id": {"type": "long"}}}}}
        with self.assertRaisesRegex(ValueError, "missing object field weld_session.job_id"):
            cloud_ingest.resolve_audit_fields(mapping)

    def test_skipped_index_still_needs_run_id(self):
        mapping = self.mapping()
        mapping["empty-index"] = {"mappings": {"properties": {}}}
        with self.assertRaisesRegex(ValueError, "missing field run_id"):
            cloud_ingest.resolve_audit_fields(mapping)

    def test_automatic_audit_uses_mapping_and_groups_both_stores(self):
        search_response = {
            "timed_out": False,
            "_shards": {"failed": 0},
            "aggregations": {
                "runs": {
                    "buckets": [{"key": cloud_ingest.RUN_ID_BASE + 1, "doc_count": 51}],
                    "sum_other_doc_count": 0,
                },
                "missing_run_id": {"doc_count": 0},
            },
        }
        connection = FakeConnection([(cloud_ingest.RUN_ID_BASE + 1, 1)])
        with (
            patch.object(
                cloud_ingest,
                "sigv4_request",
                side_effect=[
                    (FakeResponse(self.mapping()), None),
                    (FakeResponse(search_response), None),
                ],
            ) as request,
            patch.object(cloud_ingest, "pg_connect", return_value=connection),
        ):
            state = cloud_ingest.audit_synthetic_state("example", "synthetic-index", {})

        expected_state = complete_audit_state(1)
        expected_state["job_id_field"] = "weld_session.job_id"
        self.assertEqual(state, expected_state)
        self.assertEqual(request.call_args_list[0].args[0], "GET")
        self.assertEqual(request.call_args_list[0].args[3], "/synthetic-index/_mapping")
        self.assertEqual(request.call_args_list[1].args[3], "/synthetic-index/_search")
        search_body = json.loads(request.call_args_list[1].kwargs["data"])
        self.assertEqual(
            search_body["query"]["term"],
            {"weld_session.job_id": "PERF-ING-JOB-1555"},
        )
        self.assertEqual(
            search_body["aggs"]["runs"]["terms"]["field"],
            "run_id",
        )
        self.assertIs(search_body["track_total_hits"], True)
        self.assertEqual(connection.fake_cursor.params, (1555, cloud_ingest.RUN_ID_BASE))
        self.assertTrue(connection.closed)

    def test_mapping_store_error_stops_before_postgres(self):
        with (
            patch.object(cloud_ingest, "signed_opensearch_json",
                         side_effect=ValueError("mapping unavailable")),
            patch.object(cloud_ingest, "postgres_run_counts") as postgres_counts,
        ):
            with self.assertRaisesRegex(ValueError, "mapping unavailable"):
                cloud_ingest.audit_synthetic_state("example", "index", {})
        postgres_counts.assert_not_called()

    def test_postgres_connection_error_is_reported(self):
        with patch.object(
            cloud_ingest, "pg_connect", side_effect=psycopg2.OperationalError("database unavailable")
        ):
            with self.assertRaisesRegex(ValueError, "Postgres synthetic-run audit failed"):
                cloud_ingest.postgres_run_counts({})

    def test_fine_audit_used_unless_it_reports_truncation(self):
        connection = FakeConnection([])
        with (
            patch.object(cloud_ingest, "signed_opensearch_json", return_value=self.mapping()),
            patch.object(cloud_ingest, "pg_connect", return_value=connection),
            patch.object(cloud_ingest, "opensearch_run_counts_fine",
                         return_value=({}, 0, False)) as fine,
            patch.object(cloud_ingest, "opensearch_run_summary_coarse") as coarse,
        ):
            cloud_ingest.audit_synthetic_state("example", "synthetic-index", {})
            fine.assert_called_once()
            self.assertEqual(fine.call_args.args[-1], cloud_ingest.MAX_SAFE_AGGREGATION_SIZE + 1)
            coarse.assert_not_called()

    def test_coarse_summary_uses_scripted_min_max_not_native_field(self):
        # run_id is mapped as "keyword" in the real dev index - OpenSearch's native min/max
        # aggregations reject keyword fields outright ("not supported for aggregation [min]"),
        # confirmed against a real run. A scripted min/max avoids that regardless of field type.
        search_response = {
            "timed_out": False,
            "_shards": {"failed": 0},
            "aggregations": {
                # OpenSearch always returns a min/max/cardinality agg's "value" as a JSON
                # float, even for a whole number - never a plain int. Using floats here is
                # what caught the real bug (parse_run_id rejected them outright).
                "run_id_cardinality": {"value": 3.0},
                "run_id_min": {"value": float(cloud_ingest.RUN_ID_BASE + 1)},
                "run_id_max": {"value": float(cloud_ingest.RUN_ID_BASE + 3)},
                "missing_run_id": {"doc_count": 0},
            },
        }
        with (
            patch.object(cloud_ingest, "signed_opensearch_json",
                         return_value=search_response) as request,
            patch.object(cloud_ingest, "os_count", return_value=153),
        ):
            summary, missing = cloud_ingest.opensearch_run_summary_coarse(
                "example", "synthetic-index", "run_id", "weld_session.job_id.keyword"
            )
        search_body = request.call_args.args[3]
        for key, kind in (("run_id_min", "min"), ("run_id_max", "max")):
            agg = search_body["aggs"][key][kind]
            self.assertIn("script", agg)
            self.assertNotIn("field", agg)
        self.assertIs(search_body["track_total_hits"], True)
        self.assertEqual(summary, {
            "cardinality": 3,
            "min": cloud_ingest.RUN_ID_BASE + 1,
            "max": cloud_ingest.RUN_ID_BASE + 3,
            "total_docs": 153,
        })
        self.assertEqual(missing, 0)

    def test_truncated_fine_audit_falls_back_to_coarse(self):
        connection = FakeConnection([])
        with (
            patch.object(cloud_ingest, "signed_opensearch_json", return_value=self.mapping()),
            patch.object(cloud_ingest, "pg_connect", return_value=connection),
            patch.object(cloud_ingest, "opensearch_run_counts_fine",
                         return_value=(None, None, True)),
            patch.object(cloud_ingest, "opensearch_run_summary_coarse",
                         return_value=({"cardinality": 50000, "min": cloud_ingest.RUN_ID_BASE + 1,
                                        "max": cloud_ingest.RUN_ID_BASE + 50000,
                                        "total_docs": 50000 * (cloud_ingest.POINTS_PER_RUN + 1)},
                                       0)) as coarse,
        ):
            state = cloud_ingest.audit_synthetic_state("example", "synthetic-index", {})
        coarse.assert_called_once()
        self.assertTrue(state["coarse"])
        self.assertIsNone(state["opensearch_counts"])

    def test_current_total_counts_summary_docs_only(self):
        with patch.object(cloud_ingest, "os_count", return_value=12345) as count:
            total = cloud_ingest.current_total("example", "synthetic-index")
        self.assertEqual(total, 12345)
        query = count.call_args.args[2]
        self.assertEqual(
            query,
            {"bool": {"filter": [
                {"term": {"robot.robot_id": 1555}},
                {"exists": {"field": "weld_summary"}},
            ]}},
        )

    def test_audit_reports_missing_extra_and_wrong_multiplicities(self):
        first_id = cloud_ingest.RUN_ID_BASE + 1
        second_id = cloud_ingest.RUN_ID_BASE + 2
        third_id = cloud_ingest.RUN_ID_BASE + 3
        state = {
            "coarse": False,
            "opensearch_counts": {first_id: 50, second_id: 51},
            "opensearch_unkeyed_docs": 0,
            "postgres_counts": {first_id: 1, third_id: 2},
        }
        issues = cloud_ingest.audit_issues(state, {first_id})
        report = "; ".join(issues)
        self.assertIn(f"OpenSearch has unexpected run IDs: {second_id}", report)
        self.assertIn(f"Postgres has unexpected run IDs: {third_id}", report)
        self.assertIn(f"OpenSearch run {first_id} has 50 documents", report)
        self.assertIn(f"Postgres run {third_id} has 2 association rows", report)

        missing_state = {
            "coarse": False,
            "opensearch_counts": {first_id: 51},
            "opensearch_unkeyed_docs": 0,
            "postgres_counts": {first_id: 1},
        }
        self.assertTrue(
            any("OpenSearch is missing run IDs" in issue
                for issue in cloud_ingest.audit_issues(missing_state, {first_id, second_id}))
        )
        self.assertTrue(
            any("Postgres is missing run IDs" in issue
                for issue in cloud_ingest.audit_issues(missing_state, {first_id, second_id}))
        )

        duplicate_state = {
            "coarse": False,
            "opensearch_counts": {first_id: 102},
            "opensearch_unkeyed_docs": 0,
            "postgres_counts": {first_id: 1},
        }
        self.assertIn(
            f"OpenSearch run {first_id} has 102 documents",
            "; ".join(cloud_ingest.audit_issues(duplicate_state, {first_id})),
        )


class CloudIngestRemovalTests(unittest.TestCase):
    def run_confirmed_remove(self, pre_state, post_state, es_result, pg_rowcount):
        connection = FakeConnection([], rowcount=pg_rowcount)
        with (
            patch("builtins.input", return_value="1555"),
            patch.object(cloud_ingest, "audit_synthetic_state",
                         side_effect=[pre_state, post_state]) as audit,
            patch.object(cloud_ingest, "sigv4_request",
                         return_value=(FakeResponse(es_result), None)) as request,
            patch.object(cloud_ingest, "pg_connect", return_value=connection),
            patch.object(cloud_ingest, "refresh_index") as refresh,
        ):
            cloud_ingest.do_remove(Namespace(confirm_delete=True, count=None), "example", "index", {})
        return connection, request, refresh, audit

    def test_removal_deletes_scoped_records_and_verifies_absence(self):
        pre_state = complete_audit_state(2)
        connection, request, refresh, audit = self.run_confirmed_remove(
            pre_state,
            empty_audit_state(),
            {"deleted": 102, "timed_out": False, "failures": []},
            2,
        )

        self.assertEqual(audit.call_count, 2)
        self.assertEqual(request.call_args.args[3], "/index/_delete_by_query?slices=auto")
        query = json.loads(request.call_args.kwargs["data"])
        self.assertEqual(
            query,
            {"query": {"term": {"weld_session.job_id.keyword": "PERF-ING-JOB-1555"}}},
        )
        self.assertEqual(
            connection.fake_cursor.query,
            "DELETE FROM weld_presets_associations WHERE robot_id = %s AND run_id >= %s",
        )
        self.assertEqual(connection.fake_cursor.params, (1555, cloud_ingest.RUN_ID_BASE))
        self.assertTrue(connection.committed)
        self.assertTrue(connection.closed)
        refresh.assert_called_once_with("example", "index")

    def test_repeated_removal_of_empty_stores_is_verified_noop(self):
        connection, request, _, _ = self.run_confirmed_remove(
            empty_audit_state(),
            empty_audit_state(),
            {"deleted": 0, "timed_out": False, "failures": []},
            0,
        )
        self.assertTrue(request.called)
        self.assertTrue(connection.committed)
        self.assertEqual(connection.fake_cursor.params, (1555, cloud_ingest.RUN_ID_BASE))

    def test_removal_continues_when_either_store_is_already_empty(self):
        run_id = cloud_ingest.RUN_ID_BASE + 1
        states = [
            {
                **empty_audit_state(),
                "opensearch_counts": {run_id: 51},
            },
            {
                **empty_audit_state(),
                "postgres_counts": {run_id: 1},
            },
        ]
        for state in states:
            with self.subTest(opensearch=bool(state["opensearch_counts"])):
                connection, request, _, _ = self.run_confirmed_remove(
                    state,
                    empty_audit_state(),
                    {"deleted": sum(state["opensearch_counts"].values()),
                     "timed_out": False, "failures": []},
                    sum(state["postgres_counts"].values()),
                )
                self.assertTrue(request.called)
                self.assertTrue(connection.committed)

    def test_store_delete_error_still_attempts_other_store_and_fails_if_data_remains(self):
        pre_state = complete_audit_state(1)
        residual_state = {
            **pre_state,
            "postgres_counts": {},
        }
        connection = FakeConnection([], rowcount=1)
        with (
            patch("builtins.input", return_value="1555"),
            patch.object(cloud_ingest, "audit_synthetic_state",
                         side_effect=[pre_state, residual_state]) as audit,
            patch.object(cloud_ingest, "sigv4_request",
                         return_value=(None, "temporary OpenSearch failure")),
            patch.object(cloud_ingest, "pg_connect", return_value=connection),
            patch.object(cloud_ingest, "refresh_index") as refresh,
        ):
            with self.assertRaisesRegex(SystemExit, "Removal failed"):
                cloud_ingest.do_remove(Namespace(confirm_delete=True, count=None), "example", "index", {})

        self.assertEqual(audit.call_count, 2)
        self.assertTrue(connection.committed)
        refresh.assert_called_once()

    def test_postgres_delete_error_is_reported_after_opensearch_cleanup(self):
        pre_state = complete_audit_state(1)
        residual_state = {
            **pre_state,
            "opensearch_counts": {},
        }
        with (
            patch("builtins.input", return_value="1555"),
            patch.object(cloud_ingest, "audit_synthetic_state",
                         side_effect=[pre_state, residual_state]) as audit,
            patch.object(cloud_ingest, "sigv4_request",
                         return_value=(FakeResponse({
                             "deleted": 51, "timed_out": False, "failures": [],
                         }), None)) as request,
            patch.object(
                cloud_ingest,
                "pg_connect",
                side_effect=psycopg2.OperationalError("temporary Postgres failure"),
            ),
            patch.object(cloud_ingest, "refresh_index") as refresh,
        ):
            with self.assertRaisesRegex(SystemExit, "Removal failed"):
                cloud_ingest.do_remove(Namespace(confirm_delete=True, count=None), "example", "index", {})

        self.assertEqual(audit.call_count, 2)
        request.assert_called_once()
        refresh.assert_called_once()

    def test_remove_dry_run_does_not_audit_or_delete(self):
        with (
            patch.object(cloud_ingest, "audit_synthetic_state") as audit,
            patch.object(cloud_ingest, "sigv4_request") as request,
            patch.object(cloud_ingest, "pg_connect") as pg_connect,
        ):
            cloud_ingest.do_remove(Namespace(confirm_delete=False, count=None), "example", "index", {})
        audit.assert_not_called()
        request.assert_not_called()
        pg_connect.assert_not_called()

    def test_count_exceeding_present_runs_refuses_without_deleting(self):
        pre_state = complete_audit_state(3)
        with (
            patch("builtins.input", return_value="1555"),
            patch.object(cloud_ingest, "audit_synthetic_state", return_value=pre_state),
            patch.object(cloud_ingest, "delete_opensearch_synthetic_docs") as es_delete,
            patch.object(cloud_ingest, "delete_postgres_synthetic_associations") as pg_delete,
        ):
            with self.assertRaisesRegex(SystemExit, "exceeds the 3 synthetic run"):
                cloud_ingest.do_remove(Namespace(confirm_delete=True, count=5), "example", "index", {})
        es_delete.assert_not_called()
        pg_delete.assert_not_called()

    def test_count_removes_only_the_highest_run_ids(self):
        pre_state = complete_audit_state(5)
        post_state = complete_audit_state(3)
        connection = FakeConnection([], rowcount=2)
        with (
            patch("builtins.input", return_value="1555"),
            patch.object(cloud_ingest, "audit_synthetic_state",
                         side_effect=[pre_state, post_state]),
            patch.object(cloud_ingest, "sigv4_request",
                         return_value=(FakeResponse(
                             {"deleted": 102, "timed_out": False, "failures": []}
                         ), None)) as request,
            patch.object(cloud_ingest, "pg_connect", return_value=connection),
            patch.object(cloud_ingest, "refresh_index"),
        ):
            cloud_ingest.do_remove(Namespace(confirm_delete=True, count=2), "example", "index", {})

        expected_ids = [cloud_ingest.RUN_ID_BASE + 4, cloud_ingest.RUN_ID_BASE + 5]
        query = json.loads(request.call_args.kwargs["data"])
        self.assertEqual(query["query"]["bool"]["filter"][1]["terms"]["run_id"], expected_ids)
        self.assertEqual(connection.fake_cursor.query,
                          "DELETE FROM weld_presets_associations WHERE robot_id = %s AND run_id = ANY(%s)")
        self.assertEqual(connection.fake_cursor.params, (1555, expected_ids))


class CloudIngestProgressTests(unittest.TestCase):
    def test_progress_position_derived_from_run_id_not_a_tally(self):
        run_ids = [cloud_ingest.RUN_ID_BASE + 1, cloud_ingest.RUN_ID_BASE + 2,
                   cloud_ingest.RUN_ID_BASE + 2, cloud_ingest.RUN_ID_BASE + 5]
        lines = [f"[INFO] [1555] Starting HermitV2 parse for RunID: {run_id}\n" for run_id in run_ids]
        with (
            tempfile.TemporaryDirectory() as log_dir,
            patch.object(cloud_ingest, "LOG_DIR", log_dir),
            patch.object(cloud_ingest.subprocess, "Popen", return_value=FakeProc(lines)),
            patch("sys.stdout", new_callable=io.StringIO),
            patch("sys.stderr", new_callable=io.StringIO) as fake_stderr,
        ):
            returncode, log_path = cloud_ingest.run_ingester_tee_scrubbed(["true"], "/tmp", {}, 10)

            self.assertEqual(returncode, 0)
            progress_lines = fake_stderr.getvalue().split("\r")
            # a duplicated run_id (2) reports the same position twice; a skipped one (3, 4)
            # still reports the correct position (5) on the next line seen - neither drifts,
            # since position always comes from the run_id itself, never an incremented count.
            self.assertIn(" 1/10 runs ( 10%)", progress_lines[1])
            self.assertIn(" 2/10 runs ( 20%)", progress_lines[2])
            self.assertIn(" 2/10 runs ( 20%)", progress_lines[3])
            self.assertIn(" 5/10 runs ( 50%)", progress_lines[4])
            with open(log_path) as f:
                self.assertEqual(f.read().count("Starting HermitV2 parse for RunID"), 4)


if __name__ == "__main__":
    unittest.main()
