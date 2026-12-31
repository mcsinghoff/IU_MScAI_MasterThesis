import importlib.util
import tempfile
import unittest
import sys
from pathlib import Path

MODULE_PATH = Path(__file__).resolve().parents[1] / "csic2010_pipeline.py"
spec = importlib.util.spec_from_file_location("csic2010_pipeline", MODULE_PATH)
m = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = m
spec.loader.exec_module(m)


class CsicParserTests(unittest.TestCase):
    def test_content_length_preserves_blank_lines_in_body(self):
        body = b"a=1\n\nGET /not-a-request HTTP/1.1"
        raw = (
            b"POST /submit HTTP/1.1\r\n"
            b"Host: localhost:8080\r\n"
            + f"Content-Length: {len(body)}\r\n".encode()
            + b"Content-Type: application/x-www-form-urlencoded\r\n\r\n"
            + body
            + b"\r\n\r\n"
            + b"GET /next?x=1 HTTP/1.1\r\nHost: localhost:8080\r\n\r\n\r\n\r\n"
        )
        with tempfile.TemporaryDirectory() as td:
            p = Path(td) / m.NORMAL_NAME
            p.write_bytes(raw)
            old = m.EXPECTED[m.NORMAL_NAME]["expected_requests"]
            m.EXPECTED[m.NORMAL_NAME]["expected_requests"] = 2
            try:
                records = m.parse_csic_file(p)
            finally:
                m.EXPECTED[m.NORMAL_NAME]["expected_requests"] = old
        self.assertEqual(2, len(records))
        self.assertEqual(body, records[0].raw[-len(body):])
        self.assertEqual("/submit", records[0].uri)
        self.assertEqual("/next?x=1", records[1].uri)

    def test_modsecurity_error_log_extracts_native_evidence(self):
        rec = m.RequestRecord(
            source_file=m.ANOMALOUS_NAME,
            source_key="anomalous-test",
            source_label="ANOMALOUS",
            ground_truth="TRUE_POSITIVE",
            ordinal=1,
            request_id="csic2010|anomalous-test|00000001",
            request_sha256="00" * 32,
            raw=b"GET /?q=x HTTP/1.1\r\nHost: example\r\n\r\n",
            method="GET",
            uri="/?q=x",
            hostname="example",
        )
        line = (
            'ModSecurity: Warning. Pattern match "x" at ARGS:q. '
            '[file "/opt/owasp-crs/rules/REQUEST-942-APPLICATION-ATTACK-SQLI.conf"] '
            '[line "1"] [id "942100"] [msg "SQL Injection Attack Detected"] '
            '[data "Matched Data: x found within ARGS:q: x"] [severity "CRITICAL"] '
            '[tag "attack-sqli"] [hostname "example"] [uri "/?q=x"] [unique_id "ABC123"]\n'
        )
        with tempfile.TemporaryDirectory() as td:
            p = Path(td) / "error.log"
            p.write_text(line, encoding="utf-8")
            hits, stats = m.parse_modsecurity_error_log(
                p,
                [{"ok": True, "native_transaction_id": "ABC123", "csic_request_id": rec.request_id}],
                {rec.request_id: rec},
            )
        self.assertEqual(1, len(hits))
        self.assertEqual("942100", hits[0]["rule_id"])
        self.assertEqual("REQUEST-942-APPLICATION-ATTACK-SQLI", hits[0]["rule_group"])
        self.assertEqual("ARGS:q", hits[0]["match_variable"])
        self.assertEqual("x", hits[0]["match_value"])
        self.assertEqual(1, stats["mapped_crs_lines"])

    def test_source_http_header_terminator_profile_distinguishes_lf_and_crlf(self):
        records = [
            m.RequestRecord(
                source_file=m.NORMAL_NAME,
                source_key="normal-test",
                source_label="NORMAL",
                ground_truth="FALSE_POSITIVE",
                ordinal=1,
                request_id="n1",
                request_sha256="00" * 32,
                raw=b"GET / HTTP/1.1\nHost: localhost:8080\n\n",
                method="GET",
                uri="/",
                hostname="localhost:8080",
            ),
            m.RequestRecord(
                source_file=m.ANOMALOUS_NAME,
                source_key="anomalous-test",
                source_label="ANOMALOUS",
                ground_truth="TRUE_POSITIVE",
                ordinal=1,
                request_id="a1",
                request_sha256="11" * 32,
                raw=b"GET / HTTP/1.1\r\nHost: localhost:8080\r\n\r\n",
                method="GET",
                uri="/",
                hostname="localhost:8080",
            ),
        ]
        self.assertEqual(
            {
                m.ANOMALOUS_NAME: {"CRLF": 1},
                m.NORMAL_NAME: {"LF": 1},
            },
            m.source_http_header_terminator_profile(records),
        )

    def test_rule_920450_is_not_representative_eligible(self):
        hit = {
            "rule_id": "920450",
            "rule_group": "REQUEST-920-PROTOCOL-ENFORCEMENT",
        }
        self.assertFalse(m.is_eligible_hit(hit))

    def test_smoke_selection_is_deterministic_and_balanced(self):
        records = []
        for label, source_file, source_key, gt in (
            ("NORMAL", m.NORMAL_NAME, "normal-test", "FALSE_POSITIVE"),
            ("ANOMALOUS", m.ANOMALOUS_NAME, "anomalous-test", "TRUE_POSITIVE"),
        ):
            for i in range(10):
                raw = f"GET /{label.lower()}/{i} HTTP/1.1\nHost: localhost:8080\n\n".encode()
                records.append(
                    m.RequestRecord(
                        source_file=source_file,
                        source_key=source_key,
                        source_label=label,
                        ground_truth=gt,
                        ordinal=i + 1,
                        request_id=f"{source_key}-{i:02d}",
                        request_sha256=m.sha256_bytes(raw),
                        raw=raw,
                        method="GET",
                        uri=f"/{label.lower()}/{i}",
                        hostname="localhost:8080",
                    )
                )
        a = m.select_smoke_records(records, 3)
        b = m.select_smoke_records(records, 3)
        self.assertEqual([r.request_id for r in a], [r.request_id for r in b])
        self.assertEqual(3, sum(r.source_label == "NORMAL" for r in a))
        self.assertEqual(3, sum(r.source_label == "ANOMALOUS" for r in a))

    def test_candidate_census_survives_insufficient_final_population(self):
        hit = {
            "csic_request_id": "csic2010|anomalous-test|00000001",
            "transaction_id": "csic-tx|anomalous-test|00000001",
            "source_file": m.ANOMALOUS_NAME,
            "source_label": "ANOMALOUS",
            "request_sha256": "ab" * 32,
            "native_hit_order": "1",
            "rule_id": "942100",
            "rule_group": "REQUEST-942-APPLICATION-ATTACK-SQLI",
            "message": "SQL Injection Attack Detected via libinjection",
            "match_variable": "ARGS:q",
            "match_value": "1' OR '1'='1",
            "severity": "CRITICAL",
            "tags": "attack-sqli",
            "request_method": "GET",
            "request_uri": "/?q=1",
            "hostname": "localhost:8080",
            "evidence_sha256": "cd" * 32,
        }
        replay_map = [{
            "ok": True,
            "source_label": "ANOMALOUS",
            "csic_request_id": hit["csic_request_id"],
        }]
        verification = {
            m.NORMAL_NAME: {"sha256": "n"},
            m.ANOMALOUS_NAME: {"sha256": "a"},
        }
        with tempfile.TemporaryDirectory() as td:
            output_dir = Path(td)
            with self.assertRaises(m.PipelineError):
                m.build_outputs(
                    output_dir,
                    verification,
                    [hit],
                    replay_map,
                    {"mapped_crs_lines": 1},
                    {},
                )
            self.assertTrue((output_dir / "csic2010-replay-all-native-rule-hits-v1.csv").is_file())
            self.assertTrue((output_dir / "csic2010-representative-candidates-v1.csv").is_file())
            summary_path = output_dir / "csic2010-candidate-summary-v1.json"
            self.assertTrue(summary_path.is_file())
            summary = __import__("json").loads(summary_path.read_text(encoding="utf-8"))
            self.assertEqual("FINAL_SELECTION_NOT_CREATED", summary["dataset_status"])
            self.assertEqual(1, summary["representative_candidates"])

    def test_sampling_rank_is_stable(self):
        row = {
            "source_file": m.ANOMALOUS_NAME,
            "csic_request_id": "csic2010|anomalous-test|00000001",
            "rule_id": "942100",
            "request_sha256": "ab" * 32,
        }
        self.assertEqual(m.cryptographic_rank(m.SEED, row), m.cryptographic_rank(m.SEED, row))


if __name__ == "__main__":
    unittest.main()