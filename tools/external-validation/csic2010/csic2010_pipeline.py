#!/usr/bin/env python3
"""Deterministic HTTP CSIC 2010 -> OWASP CRS external-validation pipeline.

No third-party Python packages are required. The LLM is not used for any
scientific data transformation. Native ModSecurity error-log evidence is parsed
and mapped to the frozen CSIC source labels.
"""
from __future__ import annotations

import argparse
import csv
import datetime as dt
import hashlib
import json
import os
import platform
import re
import socket
import sys
import time
from collections import Counter, defaultdict
from concurrent.futures import ThreadPoolExecutor, as_completed
from dataclasses import dataclass
from pathlib import Path
from typing import Iterable, Sequence

NORMAL_NAME = "normalTrafficTest.txt"
ANOMALOUS_NAME = "anomalousTrafficTest.txt"
SEED = "20261006"
SMOKE_SEED = "csic2010-smoke-v2"
DATASET_ARTIFACT_RULE_IDS = {"920450"}
EXPECTED = {
    NORMAL_NAME: {
        "bytes": 20151204,
        "git_blob": "7f703d46f640fe7032f4e3a12b8fb18ab8f469f6",
        "sha256": "f05dfc312d5d14fd1ed8371de27a9e4deab3dc09265f5d7f9df2643df8385089",
        "source_key": "normal-test",
        "source_label": "NORMAL",
        "ground_truth": "FALSE_POSITIVE",
        "expected_requests": 36000,
    },
    ANOMALOUS_NAME: {
        "bytes": 15734523,
        "git_blob": "73ab06e06dc7271ea2d5ab8e8202610a9d83d490",
        "sha256": "12fa4f0d496ceb859bb2652abf7f0f0ed8c59e1d9ce501b8a9a0ef38a625c046",
        "source_key": "anomalous-test",
        "source_label": "ANOMALOUS",
        "ground_truth": "TRUE_POSITIVE",
        "expected_requests": 25065,
    },
}

CANONICAL_HEADER = [
    "source_event_id", "event_time", "application_key", "listener_key",
    "hostname", "environment", "waf_mode", "action", "rule_id",
    "rule_group", "message", "request_method", "request_uri",
    "match_variable", "match_value", "client_id_pseudonym",
]

GROUND_TRUTH_HEADER = [
    "source_event_id", "csic_request_id", "source_file", "source_label",
    "ground_truth_label", "ground_truth_basis", "cohort", "request_sha256",
    "sampling_rank_sha256", "cohort_rank_sha256", "rule_id", "transaction_id",
    "native_hit_order",
]

ALL_HITS_HEADER = [
    "csic_request_id", "transaction_id", "source_file", "source_label",
    "request_sha256", "native_hit_order", "rule_id", "rule_group", "message",
    "match_variable", "match_value", "severity", "tags", "request_method",
    "request_uri", "hostname", "evidence_sha256",
]

CANDIDATE_HEADER = ALL_HITS_HEADER + [
    "ground_truth_label", "sampling_rank_sha256", "cohort_rank_sha256"
]

START_LINE_RE = re.compile(
    br"^(GET|POST|PUT|HEAD|OPTIONS|DELETE|PATCH|TRACE|CONNECT) ([^\r\n]+) (HTTP/[0-9]+\.[0-9]+)$"
)
FIELD_RE = re.compile(r'\[([A-Za-z0-9_-]+) "((?:\\.|[^"\\])*)"\]')
MATCH_VAR_RE = re.compile(r"\bat ([A-Z][A-Z0-9_]*(?::[^\s\]]+)?)(?:\.|\s|$)")


@dataclass(frozen=True)
class RequestRecord:
    source_file: str
    source_key: str
    source_label: str
    ground_truth: str
    ordinal: int
    request_id: str
    request_sha256: str
    raw: bytes
    method: str
    uri: str
    hostname: str


class PipelineError(RuntimeError):
    pass


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def git_blob_sha1(path: Path) -> str:
    size = path.stat().st_size
    h = hashlib.sha1()
    h.update(f"blob {size}\0".encode("ascii"))
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def verify_sources(source_dir: Path) -> dict[str, dict[str, object]]:
    result: dict[str, dict[str, object]] = {}
    for name, expected in EXPECTED.items():
        path = source_dir / name
        if not path.is_file():
            raise PipelineError(f"Missing frozen source file: {path}")
        size = path.stat().st_size
        sha = sha256_file(path)
        blob = git_blob_sha1(path)
        if size != expected["bytes"]:
            raise PipelineError(f"Byte-size mismatch for {name}: expected {expected['bytes']}, got {size}")
        if sha != expected["sha256"]:
            raise PipelineError(f"SHA-256 mismatch for {name}: expected {expected['sha256']}, got {sha}")
        if blob != expected["git_blob"]:
            raise PipelineError(f"Git blob mismatch for {name}: expected {expected['git_blob']}, got {blob}")
        result[name] = {"bytes": size, "sha256": sha, "git_blob": blob}
    return result


def _line_end(data: bytes, pos: int) -> tuple[int, bytes]:
    lf = data.find(b"\n", pos)
    if lf < 0:
        return len(data), b""
    if lf > pos and data[lf - 1] == 13:
        return lf + 1, b"\r\n"
    return lf + 1, b"\n"


def _header_end(data: bytes, pos: int) -> tuple[int, bytes]:
    a = data.find(b"\r\n\r\n", pos)
    b = data.find(b"\n\n", pos)
    options = []
    if a >= 0:
        options.append((a + 4, b"\r\n"))
    if b >= 0:
        options.append((b + 2, b"\n"))
    if not options:
        raise PipelineError(f"No HTTP header terminator found at byte offset {pos}")
    return min(options, key=lambda x: x[0])


def _parse_headers(header_bytes: bytes) -> tuple[bytes, list[tuple[bytes, bytes]]]:
    normalized = header_bytes.replace(b"\r\n", b"\n")
    lines = normalized.split(b"\n")
    request_line = lines[0]
    headers: list[tuple[bytes, bytes]] = []
    for line in lines[1:]:
        if not line:
            continue
        if b":" not in line:
            raise PipelineError(f"Malformed HTTP header line: {line[:120]!r}")
        name, value = line.split(b":", 1)
        headers.append((name.strip(), value.lstrip()))
    return request_line, headers


def parse_csic_file(path: Path) -> list[RequestRecord]:
    expected = EXPECTED[path.name]
    data = path.read_bytes()
    records: list[RequestRecord] = []
    pos = 0
    ordinal = 0
    n = len(data)

    while pos < n:
        while pos < n and data[pos] in (10, 13):
            pos += 1
        if pos >= n:
            break

        header_end, _ = _header_end(data, pos)
        header_bytes = data[pos:header_end]
        request_line, headers = _parse_headers(header_bytes)
        m = START_LINE_RE.match(request_line)
        if not m:
            raise PipelineError(
                f"Unexpected request line in {path.name} at byte {pos}: {request_line[:180]!r}"
            )

        content_length = 0
        host = ""
        for name, value in headers:
            lname = name.lower()
            if lname == b"content-length":
                try:
                    content_length = int(value.strip())
                except ValueError as exc:
                    raise PipelineError(f"Invalid Content-Length at byte {pos}: {value!r}") from exc
                if content_length < 0:
                    raise PipelineError(f"Negative Content-Length at byte {pos}")
            elif lname == b"host":
                host = value.decode("latin-1", errors="strict")

        request_end = header_end + content_length
        if request_end > n:
            raise PipelineError(
                f"Truncated request at byte {pos}: Content-Length extends beyond file"
            )

        raw = data[pos:request_end]
        ordinal += 1
        method = m.group(1).decode("ascii")
        uri = m.group(2).decode("latin-1", errors="strict")
        request_id = f"csic2010|{expected['source_key']}|{ordinal:08d}"
        records.append(RequestRecord(
            source_file=path.name,
            source_key=str(expected["source_key"]),
            source_label=str(expected["source_label"]),
            ground_truth=str(expected["ground_truth"]),
            ordinal=ordinal,
            request_id=request_id,
            request_sha256=sha256_bytes(raw),
            raw=raw,
            method=method,
            uri=uri,
            hostname=host,
        ))
        pos = request_end

        # The source format separates requests with blank lines. Consume only
        # CR/LF separator bytes; any other byte must begin the next request.
        while pos < n and data[pos] in (10, 13):
            pos += 1

    expected_count = int(expected["expected_requests"])
    if len(records) != expected_count:
        raise PipelineError(
            f"Parsed {len(records)} requests from {path.name}, expected {expected_count}. "
            "Failing closed rather than guessing request boundaries."
        )
    return records


def parse_all_sources(source_dir: Path) -> list[RequestRecord]:
    out: list[RequestRecord] = []
    for name in (NORMAL_NAME, ANOMALOUS_NAME):
        out.extend(parse_csic_file(source_dir / name))
    return out


def source_http_header_terminator_profile(
    records: Sequence[RequestRecord],
) -> dict[str, dict[str, int]]:
    by_file: dict[str, Counter[str]] = defaultdict(Counter)
    for record in records:
        _, separator = _header_end(record.raw, 0)
        style = "CRLF" if separator == b"\r\n" else "LF"
        by_file[record.source_file][style] += 1
    return {
        source_file: dict(sorted(counter.items()))
        for source_file, counter in sorted(by_file.items())
    }


def _read_response_headers(sock: socket.socket, max_bytes: int = 262144) -> bytes:
    buf = bytearray()
    while len(buf) < max_bytes:
        try:
            chunk = sock.recv(8192)
        except socket.timeout:
            break
        if not chunk:
            break
        buf.extend(chunk)
        if b"\r\n\r\n" in buf or b"\n\n" in buf:
            break
    return bytes(buf)


def replay_one(record: RequestRecord, host: str, port: int, timeout: float) -> dict[str, object]:
    result: dict[str, object] = {
        "csic_request_id": record.request_id,
        "source_file": record.source_file,
        "source_label": record.source_label,
        "request_sha256": record.request_sha256,
        "ok": False,
        "status": None,
        "native_transaction_id": None,
        "error": None,
    }
    try:
        with socket.create_connection((host, port), timeout=timeout) as sock:
            sock.settimeout(timeout)
            sock.sendall(record.raw)
            try:
                sock.shutdown(socket.SHUT_WR)
            except OSError:
                pass
            response = _read_response_headers(sock)
        if not response:
            raise PipelineError("No HTTP response headers received")
        header_blob = response.split(b"\r\n\r\n", 1)[0].split(b"\n\n", 1)[0]
        lines = header_blob.replace(b"\r\n", b"\n").split(b"\n")
        status_line = lines[0].decode("latin-1", errors="replace")
        result["status"] = status_line
        native_id = None
        for line in lines[1:]:
            if b":" not in line:
                continue
            name, value = line.split(b":", 1)
            if name.strip().lower() == b"x-csic-transaction-id":
                native_id = value.strip().decode("ascii", errors="replace")
                break
        if not native_id:
            raise PipelineError("Response lacked X-CSIC-Transaction-ID")
        result["native_transaction_id"] = native_id
        result["ok"] = True
    except Exception as exc:  # recorded as replay failure; never silently dropped
        result["error"] = f"{type(exc).__name__}: {exc}"
    return result


def replay_requests(
    records: Sequence[RequestRecord], host: str, port: int, timeout: float, workers: int
) -> list[dict[str, object]]:
    results: list[dict[str, object]] = []
    with ThreadPoolExecutor(max_workers=workers) as pool:
        futures = {pool.submit(replay_one, r, host, port, timeout): r for r in records}
        for future in as_completed(futures):
            results.append(future.result())
    results.sort(key=lambda x: str(x["csic_request_id"]))
    return results


def write_ndjson(path: Path, rows: Iterable[dict[str, object]]) -> None:
    with path.open("w", encoding="utf-8", newline="\n") as f:
        for row in rows:
            f.write(json.dumps(row, ensure_ascii=False, sort_keys=True, separators=(",", ":")))
            f.write("\n")


def _unescape_log_value(value: str) -> str:
    # Decode only ModSecurity's quote/backslash escaping. Do not interpret \xHH,
    # \n or other payload sequences as characters; those are evidence.
    return value.replace(r'\"', '"').replace(r'\\', '\\')


def parse_modsecurity_error_log(
    error_log: Path,
    replay_map: Sequence[dict[str, object]],
    records_by_id: dict[str, RequestRecord],
) -> tuple[list[dict[str, str]], dict[str, int]]:
    native_to_request: dict[str, str] = {}
    for row in replay_map:
        if row.get("ok") and row.get("native_transaction_id"):
            native_to_request[str(row["native_transaction_id"])] = str(row["csic_request_id"])

    hits: list[dict[str, str]] = []
    hit_order: Counter[str] = Counter()
    stats = Counter()

    with error_log.open("r", encoding="utf-8", errors="replace") as f:
        for line in f:
            if "ModSecurity:" not in line or '[id "' not in line:
                continue
            fields = {k: _unescape_log_value(v) for k, v in FIELD_RE.findall(line)}
            rule_id = fields.get("id", "")
            native_id = fields.get("unique_id", "")
            if not rule_id.startswith("9"):
                stats["non_crs_rule_lines"] += 1
                continue
            if not native_id or native_id not in native_to_request:
                stats["unmapped_crs_lines"] += 1
                continue

            request_id = native_to_request[native_id]
            rec = records_by_id[request_id]
            hit_order[request_id] += 1
            file_value = fields.get("file", "")
            rule_group = Path(file_value).name
            if rule_group.endswith(".conf"):
                rule_group = rule_group[:-5]

            match_variable = ""
            mm = MATCH_VAR_RE.search(line)
            if mm:
                match_variable = mm.group(1).rstrip(".")

            match_value = ""
            data_value = fields.get("data", "")
            marker = "Matched Data: "
            if data_value.startswith(marker):
                payload = data_value[len(marker):]
                if " found within " in payload:
                    match_value = payload.split(" found within ", 1)[0]
                else:
                    match_value = payload

            tags = [v for k, v in FIELD_RE.findall(line) if k == "tag"]
            stable_material = [
                request_id, rule_id, str(hit_order[request_id]), rule_group,
                fields.get("msg", ""), match_variable, match_value,
            ]
            evidence_sha = sha256_bytes(
                json.dumps(stable_material, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
            )
            hits.append({
                "csic_request_id": request_id,
                "transaction_id": f"csic-tx|{rec.source_key}|{rec.ordinal:08d}",
                "source_file": rec.source_file,
                "source_label": rec.source_label,
                "request_sha256": rec.request_sha256,
                "native_hit_order": str(hit_order[request_id]),
                "rule_id": rule_id,
                "rule_group": rule_group,
                "message": fields.get("msg", ""),
                "match_variable": match_variable,
                "match_value": match_value,
                "severity": fields.get("severity", ""),
                "tags": "|".join(_unescape_log_value(t) for t in tags),
                "request_method": rec.method,
                "request_uri": rec.uri,
                "hostname": rec.hostname,
                "evidence_sha256": evidence_sha,
            })
            stats["mapped_crs_lines"] += 1

    hits.sort(key=lambda r: (r["csic_request_id"], int(r["native_hit_order"]), r["rule_id"]))
    return hits, dict(stats)


def is_eligible_hit(hit: dict[str, str]) -> bool:
    rule_id = hit["rule_id"]
    group = hit["rule_group"]
    if rule_id in DATASET_ARTIFACT_RULE_IDS:
        return False
    if not rule_id.startswith("9"):
        return False
    if rule_id.startswith(("949", "959", "980")):
        return False
    if group.startswith(("REQUEST-949", "RESPONSE-959", "RESPONSE-980")):
        return False
    if group.startswith("RESPONSE-"):
        return False
    return True


def representative_candidates(hits: Sequence[dict[str, str]]) -> list[dict[str, str]]:
    by_request: dict[str, list[dict[str, str]]] = defaultdict(list)
    for hit in hits:
        if is_eligible_hit(hit):
            by_request[hit["csic_request_id"]].append(hit)
    reps: list[dict[str, str]] = []
    for request_id in sorted(by_request):
        ordered = sorted(by_request[request_id], key=lambda h: int(h["native_hit_order"]))
        reps.append(dict(ordered[0]))
    return reps


def cryptographic_rank(prefix: str, row: dict[str, str]) -> str:
    parts = [
        prefix.encode("utf-8"), b"\0",
        row["source_file"].encode("utf-8"), b"\0",
        row["csic_request_id"].encode("utf-8"), b"\0",
        row["rule_id"].encode("utf-8"), b"\0",
        bytes.fromhex(row["request_sha256"]),
    ]
    return hashlib.sha256(b"".join(parts)).hexdigest()


def smoke_rank(record: RequestRecord) -> str:
    material = (
        SMOKE_SEED.encode("utf-8")
        + b"\0"
        + record.source_file.encode("utf-8")
        + b"\0"
        + record.request_id.encode("utf-8")
        + b"\0"
        + bytes.fromhex(record.request_sha256)
    )
    return hashlib.sha256(material).hexdigest()


def select_smoke_records(
    records: Sequence[RequestRecord], limit_per_class: int
) -> list[RequestRecord]:
    per_class: dict[str, list[RequestRecord]] = defaultdict(list)
    for record in records:
        per_class[record.source_label].append(record)
    selected: list[RequestRecord] = []
    for label in ("NORMAL", "ANOMALOUS"):
        ranked = sorted(per_class[label], key=smoke_rank)
        selected.extend(ranked[:limit_per_class])
    return sorted(selected, key=lambda r: r.request_id)


def add_ranks(candidates: Sequence[dict[str, str]]) -> list[dict[str, str]]:
    out = []
    for row in candidates:
        r = dict(row)
        r["ground_truth_label"] = (
            "FALSE_POSITIVE" if r["source_label"] == "NORMAL" else "TRUE_POSITIVE"
        )
        r["sampling_rank_sha256"] = cryptographic_rank(SEED, r)
        r["cohort_rank_sha256"] = cryptographic_rank("cohort-v1\0" + SEED, r)
        out.append(r)
    return out


def select_final_1000(candidates: Sequence[dict[str, str]]) -> list[dict[str, str]]:
    by_label = defaultdict(list)
    for row in candidates:
        by_label[row["ground_truth_label"]].append(row)
    for rows in by_label.values():
        rows.sort(key=lambda r: r["sampling_rank_sha256"])

    fp = by_label["FALSE_POSITIVE"]
    tp = by_label["TRUE_POSITIVE"]
    if len(fp) + len(tp) < 1000:
        raise PipelineError(
            f"Only {len(fp) + len(tp)} representative candidates exist; protocol forbids fabricating 1000."
        )
    if len(fp) >= 615 and len(tp) >= 385:
        selected = fp[:615] + tp[:385]
    elif len(fp) < 615:
        selected = fp + tp[: 1000 - len(fp)]
    else:
        selected = tp + fp[: 1000 - len(tp)]
    if len(selected) != 1000:
        raise PipelineError(f"Sampling produced {len(selected)} rows, expected 1000")
    return sorted(selected, key=lambda r: r["sampling_rank_sha256"])


def _subset_indices_for_exact_size(groups: Sequence[list[dict[str, str]]], target: int) -> set[int] | None:
    dp: dict[int, tuple[int, ...]] = {0: ()}
    for i, group in enumerate(groups):
        size = len(group)
        for subtotal in sorted(list(dp.keys()), reverse=True):
            new_total = subtotal + size
            if new_total > target or new_total in dp:
                continue
            dp[new_total] = dp[subtotal] + (i,)
        if target in dp:
            # Continue is unnecessary because groups are pre-sorted by rank and
            # the first found deterministic combination is retained.
            pass
    return set(dp[target]) if target in dp else None


def assign_cohorts(selected: Sequence[dict[str, str]]) -> list[dict[str, str]]:
    result = [dict(r) for r in selected]
    targets = {"FALSE_POSITIVE": 123, "TRUE_POSITIVE": 77}
    adaptation_ids: set[str] = set()

    for label, target in targets.items():
        rows = [r for r in result if r["ground_truth_label"] == label]
        if len(rows) < target:
            raise PipelineError(
                f"Preferred adaptation split requires {target} {label} events, "
                f"but the selected 1,000-event cohort contains only {len(rows)}. "
                "The candidate census has been preserved; explicit protocol approval "
                "is required before using a non-preferred class split."
            )
        groups_map: dict[str, list[dict[str, str]]] = defaultdict(list)
        for row in rows:
            groups_map[row["request_sha256"]].append(row)
        groups = list(groups_map.values())
        groups.sort(key=lambda g: min(r["cohort_rank_sha256"] for r in g))
        chosen = _subset_indices_for_exact_size(groups, target)
        if chosen is None:
            raise PipelineError(
                f"Exact duplicate grouping prevents the required adaptation size {target} for {label}. "
                "Protocol requires explicit approval before finalization."
            )
        for i in chosen:
            adaptation_ids.update(r["csic_request_id"] for r in groups[i])

    for row in result:
        row["cohort"] = (
            "EXTERNAL_BENCHMARK_ADAPTATION"
            if row["csic_request_id"] in adaptation_ids
            else "EXTERNAL_BENCHMARK_EVALUATION"
        )

    counts = Counter(r["cohort"] for r in result)
    if counts["EXTERNAL_BENCHMARK_ADAPTATION"] != 200 or counts["EXTERNAL_BENCHMARK_EVALUATION"] != 800:
        raise PipelineError(f"Cohort assignment mismatch: {dict(counts)}")

    for cohort, base in (
        ("EXTERNAL_BENCHMARK_ADAPTATION", dt.datetime(2010, 1, 1, tzinfo=dt.timezone.utc)),
        ("EXTERNAL_BENCHMARK_EVALUATION", dt.datetime(2010, 2, 1, tzinfo=dt.timezone.utc)),
    ):
        rows = sorted(
            (r for r in result if r["cohort"] == cohort),
            key=lambda r: r["cohort_rank_sha256"],
        )
        for i, row in enumerate(rows):
            row["event_time"] = (base + dt.timedelta(seconds=i)).isoformat().replace("+00:00", "Z")
    return result


def write_csv(path: Path, header: Sequence[str], rows: Iterable[dict[str, object]], *, bom: bool = False) -> None:
    encoding = "utf-8-sig" if bom else "utf-8"
    with path.open("w", encoding=encoding, newline="") as f:
        writer = csv.DictWriter(
            f, fieldnames=list(header), extrasaction="ignore", delimiter=";",
            quotechar='"', quoting=csv.QUOTE_MINIMAL, lineterminator="\n"
        )
        writer.writeheader()
        for row in rows:
            writer.writerow({k: row.get(k, "") for k in header})


def build_outputs(
    output_dir: Path,
    source_verification: dict[str, dict[str, object]],
    all_hits: Sequence[dict[str, str]],
    replay_map: Sequence[dict[str, object]],
    parse_stats: dict[str, int],
    environment: dict[str, str],
) -> dict[str, object]:
    output_dir.mkdir(parents=True, exist_ok=True)
    candidates = add_ranks(representative_candidates(all_hits))

    all_hits_path = output_dir / "csic2010-replay-all-native-rule-hits-v1.csv"
    candidates_path = output_dir / "csic2010-representative-candidates-v1.csv"
    canonical_path = output_dir / "csic2010-waf-events-canonical-1000-v1.csv"
    gt_path = output_dir / "csic2010-external-validation-ground-truth-v1.csv"
    summary_path = output_dir / "csic2010-candidate-summary-v1.json"
    manifest_path = output_dir / "MANIFEST.md"
    checksums_path = output_dir / "CHECKSUMS.sha256"
    prompt_run_path = output_dir / "PROMPT-RUN.json"

    # Candidate census is a scientific output in its own right. Persist it
    # before final sampling so an insufficient class distribution fails closed
    # without discarding the evidence needed to diagnose dataset suitability.
    write_csv(all_hits_path, ALL_HITS_HEADER, all_hits)
    write_csv(candidates_path, CANDIDATE_HEADER, candidates)

    replay_counts = Counter("success" if r.get("ok") else "failure" for r in replay_map)
    source_replay = defaultdict(Counter)
    for r in replay_map:
        source_replay[str(r["source_label"])]["success" if r.get("ok") else "failure"] += 1
    candidate_label_counts = Counter(r["ground_truth_label"] for r in candidates)
    candidate_source_counts = Counter(r["source_label"] for r in candidates)
    method_counts = Counter(r["request_method"] for r in candidates)

    successful_request_ids_by_label: dict[str, set[str]] = defaultdict(set)
    for row in replay_map:
        if row.get("ok"):
            successful_request_ids_by_label[str(row["source_label"])].add(str(row["csic_request_id"]))
    candidate_request_ids_by_label: dict[str, set[str]] = defaultdict(set)
    for row in candidates:
        candidate_request_ids_by_label[row["source_label"]].add(row["csic_request_id"])
    no_hit_by_label = {
        label: len(successful_request_ids_by_label[label] - candidate_request_ids_by_label[label])
        for label in sorted(successful_request_ids_by_label)
    }

    all_hit_count = len(all_hits)
    candidate_count = len(candidates)
    all_hit_match_var_count = sum(bool(r["match_variable"]) for r in all_hits)
    all_hit_match_value_count = sum(bool(r["match_value"]) for r in all_hits)
    candidate_match_var_count = sum(bool(r["match_variable"]) for r in candidates)
    candidate_match_value_count = sum(bool(r["match_value"]) for r in candidates)

    candidate_summary = {
        "dataset_status": "CANDIDATE_CENSUS_COMPLETE",
        "source_requests": {NORMAL_NAME: 36000, ANOMALOUS_NAME: 25065},
        "replay": {
            "total_success": replay_counts["success"],
            "total_failure": replay_counts["failure"],
            "by_source_label": {k: dict(v) for k, v in sorted(source_replay.items())},
        },
        "parser_failures": 0,
        "modsecurity_log_parse": parse_stats,
        "representative_rule_exclusions": sorted(DATASET_ARTIFACT_RULE_IDS),
        "all_native_crs_hits": all_hit_count,
        "representative_candidates": candidate_count,
        "eligible_request_hits_by_source_label": dict(sorted(candidate_source_counts.items())),
        "no_eligible_hit_by_source_label": no_hit_by_label,
        "candidate_ground_truth": dict(sorted(candidate_label_counts.items())),
        "candidate_request_methods": dict(sorted(method_counts.items())),
        "candidate_rule_ids": dict(sorted(Counter(r["rule_id"] for r in candidates).items())),
        "candidate_rule_groups": dict(sorted(Counter(r["rule_group"] for r in candidates).items())),
        "match_extraction": {
            "all_hits": {
                "match_variable_present": all_hit_match_var_count,
                "match_variable_rate": (all_hit_match_var_count / all_hit_count) if all_hit_count else 0.0,
                "match_value_present": all_hit_match_value_count,
                "match_value_rate": (all_hit_match_value_count / all_hit_count) if all_hit_count else 0.0,
            },
            "representative_candidates": {
                "match_variable_present": candidate_match_var_count,
                "match_variable_rate": (candidate_match_var_count / candidate_count) if candidate_count else 0.0,
                "match_value_present": candidate_match_value_count,
                "match_value_rate": (candidate_match_value_count / candidate_count) if candidate_count else 0.0,
            },
        },
    }
    summary_path.write_text(
        json.dumps(candidate_summary, ensure_ascii=False, sort_keys=True, indent=2) + "\n",
        encoding="utf-8",
    )

    print(
        "Candidate census: "
        f"total={candidate_count} "
        f"FALSE_POSITIVE={candidate_label_counts['FALSE_POSITIVE']} "
        f"TRUE_POSITIVE={candidate_label_counts['TRUE_POSITIVE']}"
    )

    try:
        selected = assign_cohorts(select_final_1000(candidates))
    except PipelineError as exc:
        candidate_summary["dataset_status"] = "FINAL_SELECTION_NOT_CREATED"
        candidate_summary["final_selection_error"] = str(exc)
        summary_path.write_text(
            json.dumps(candidate_summary, ensure_ascii=False, sort_keys=True, indent=2) + "\n",
            encoding="utf-8",
        )
        raise

    canonical_rows = []
    gt_rows = []
    for row in sorted(selected, key=lambda r: (r["event_time"], r["sampling_rank_sha256"])):
        source_key = "normal-test" if row["source_label"] == "NORMAL" else "anomalous-test"
        source_event_id = f"{row['csic_request_id']}|{row['rule_id']}"
        canonical_rows.append({
            "source_event_id": source_event_id,
            "event_time": row["event_time"],
            "application_key": "EXT-CSIC-2010",
            "listener_key": "EXT-CSIC-2010-LOCAL-REPLAY",
            "hostname": row["hostname"] or "csic2010.example.invalid",
            "environment": "TEST",
            "waf_mode": "DETECTION",
            "action": "Matched",
            "rule_id": row["rule_id"],
            "rule_group": row["rule_group"],
            "message": row["message"],
            "request_method": row["request_method"],
            "request_uri": row["request_uri"],
            "match_variable": row["match_variable"],
            "match_value": row["match_value"],
            "client_id_pseudonym": "",
        })
        gt_rows.append({
            "source_event_id": source_event_id,
            "csic_request_id": row["csic_request_id"],
            "source_file": row["source_file"],
            "source_label": row["source_label"],
            "ground_truth_label": row["ground_truth_label"],
            "ground_truth_basis": "CSIC_SOURCE_LABEL_PROXY",
            "cohort": row["cohort"],
            "request_sha256": row["request_sha256"],
            "sampling_rank_sha256": row["sampling_rank_sha256"],
            "cohort_rank_sha256": row["cohort_rank_sha256"],
            "rule_id": row["rule_id"],
            "transaction_id": row["transaction_id"],
            "native_hit_order": row["native_hit_order"],
        })

    write_csv(canonical_path, CANONICAL_HEADER, canonical_rows, bom=True)
    write_csv(gt_path, GROUND_TRUTH_HEADER, gt_rows)

    final_label_counts = Counter(r["ground_truth_label"] for r in selected)
    cohort_counts = Counter(r["cohort"] for r in selected)
    cohort_label_counts = Counter((r["cohort"], r["ground_truth_label"]) for r in selected)

    summary = {
        "dataset_status": "FINAL_DATASET_CREATED",
        "source_requests": {NORMAL_NAME: 36000, ANOMALOUS_NAME: 25065},
        "replay": {
            "total_success": replay_counts["success"],
            "total_failure": replay_counts["failure"],
            "by_source_label": {k: dict(v) for k, v in sorted(source_replay.items())},
        },
        "parser_failures": 0,
        "modsecurity_log_parse": parse_stats,
        "representative_rule_exclusions": sorted(DATASET_ARTIFACT_RULE_IDS),
        "all_native_crs_hits": all_hit_count,
        "representative_candidates": candidate_count,
        "eligible_request_hits_by_source_label": dict(sorted(candidate_source_counts.items())),
        "no_eligible_hit_by_source_label": no_hit_by_label,
        "candidate_ground_truth": dict(sorted(candidate_label_counts.items())),
        "candidate_request_methods": dict(sorted(method_counts.items())),
        "match_extraction": {
            "all_hits": {
                "match_variable_present": all_hit_match_var_count,
                "match_variable_rate": (all_hit_match_var_count / all_hit_count) if all_hit_count else 0.0,
                "match_value_present": all_hit_match_value_count,
                "match_value_rate": (all_hit_match_value_count / all_hit_count) if all_hit_count else 0.0,
            },
            "representative_candidates": {
                "match_variable_present": candidate_match_var_count,
                "match_variable_rate": (candidate_match_var_count / candidate_count) if candidate_count else 0.0,
                "match_value_present": candidate_match_value_count,
                "match_value_rate": (candidate_match_value_count / candidate_count) if candidate_count else 0.0,
            },
        },
        "final_ground_truth": dict(sorted(final_label_counts.items())),
        "cohorts": dict(sorted(cohort_counts.items())),
        "cohort_ground_truth": {
            f"{k[0]}|{k[1]}": v for k, v in sorted(cohort_label_counts.items())
        },
        "rule_ids": dict(sorted(Counter(r["rule_id"] for r in selected).items())),
        "rule_groups": dict(sorted(Counter(r["rule_group"] for r in selected).items())),
        "exact_request_duplicate_groups_in_final": sum(
            1 for n in Counter(r["request_sha256"] for r in selected).values() if n > 1
        ),
    }
    summary_path.write_text(json.dumps(summary, ensure_ascii=False, sort_keys=True, indent=2) + "\n", encoding="utf-8")

    manifest_lines = [
        "# HTTP CSIC 2010 External Validation Dataset Manifest v1",
        "",
        "## Frozen sources",
        "",
        f"- Preservation commit: `424c6e1c1951570473d9d6c0227eaaac6fdd6d02`",
        f"- `{NORMAL_NAME}` SHA-256: `{source_verification[NORMAL_NAME]['sha256']}`",
        f"- `{ANOMALOUS_NAME}` SHA-256: `{source_verification[ANOMALOUS_NAME]['sha256']}`",
        "- Ground truth basis: `CSIC_SOURCE_LABEL_PROXY`",
        "- Event timestamps: `SYNTHETIC_ORDERING_FOR_PIPELINE_COMPATIBILITY`",
        "",
        "## Replay environment",
        "",
        f"- ModSecurity: `2.9.6`, upstream commit `dfba4fd24a4e790bb4156e9347d5ec947101080d`",
        f"- OWASP CRS: `3.2.3`, upstream commit `83677561ea7c999c93591bd8839fc67e5bb23187`",
        f"- Replay origin identity: `http://localhost:8080` (matches preserved CSIC absolute-form request targets)",
        f"- CRS paranoia level: `1`",
        f"- ModSecurity rule engine: `DetectionOnly`",
        f"- Custom exclusions: `none`",
        f"- Base image: `{environment.get('base_image', '')}`",
        f"- Built replay image ID: `{environment.get('replay_image_id', '')}`",
        f"- Replay client image: `{environment.get('replay_client_image', '')}`",
        f"- Apache HTTP compatibility: `HttpProtocolOptions Unsafe LenientMethods Allow0.9`",
        f"- Source HTTP header terminators: `{json.dumps(environment.get('http_header_terminators', {}), sort_keys=True)}`",
        f"- Representative-only dataset artifact exclusion: `920450` (retained in all-native-hit evidence; excluded after the pre-final smoke pilot showed near-universal Accept-Charset policy triggering)",
        f"- Docker version: `{environment.get('docker_version', '')}`",
        f"- Host platform: `{environment.get('host_platform', platform.platform())}`",
        "",
        "## Prompt provenance",
        "",
        f"- Prompt: `CSIC2010-EXTERNAL-DATASET-V1` version `1.0.7`",
        f"- Prompt SHA-256: `{environment.get('prompt_sha256', '')}`",
        f"- Repository commit: `{environment.get('repository_commit', '')}`",
        f"- Authoring/execution model recorded for implementation: `GPT-5.6 Sol`",
        f"- Reasoning setting exposed to artifact: `not-exposed`",
        f"- Temperature exposed to artifact: `not-exposed`",
        "",
        "## Sampling",
        "",
        f"- Sampling seed: `{SEED}`",
        "- Sampling algorithm: `SHA256_RANK_V1`",
        f"- Final rows: `{len(selected)}`",
        f"- Final TP: `{final_label_counts['TRUE_POSITIVE']}`",
        f"- Final FP: `{final_label_counts['FALSE_POSITIVE']}`",
        f"- Adaptation rows: `{cohort_counts['EXTERNAL_BENCHMARK_ADAPTATION']}`",
        f"- Evaluation rows: `{cohort_counts['EXTERNAL_BENCHMARK_EVALUATION']}`",
        "",
        "## Replay and evidence coverage",
        "",
        f"- Parser failures: `0` (source parser fails the entire build on any count/boundary mismatch)",
        f"- Replay failures: `{replay_counts['failure']}`",
        f"- Eligible representative NORMAL requests: `{candidate_source_counts['NORMAL']}`",
        f"- Eligible representative ANOMALOUS requests: `{candidate_source_counts['ANOMALOUS']}`",
        f"- Successful NORMAL requests without eligible hit: `{no_hit_by_label.get('NORMAL', 0)}`",
        f"- Successful ANOMALOUS requests without eligible hit: `{no_hit_by_label.get('ANOMALOUS', 0)}`",
        f"- All-hit match-variable extraction: `{all_hit_match_var_count}/{all_hit_count}`",
        f"- All-hit match-value extraction: `{all_hit_match_value_count}/{all_hit_count}`",
        "",
        "## Reproduction command",
        "",
        "```powershell",
        "./tools/external-validation/csic2010/Build-Csic2010ExternalDataset.ps1 -Mode Full",
        "```",
        "",
        "## Interpretation limitations",
        "",
        "The CSIC anomalous class is used as a request-level proxy for malicious ground truth. It includes",
        "attack traffic, application-specific parameter tampering, and unintentionally invalid requests.",
        "Therefore `CSIC_SOURCE_LABEL_PROXY` is not equivalent to contemporary expert adjudication.",
        "Requests that do not generate an eligible CRS alert are reported as replay/no-hit coverage and are",
        "not inserted into the WAF-alert triage evaluation as false negatives.",
        "",
        "No LLM generated or altered HTTP payloads, CRS rule IDs, messages, matched variables, matched",
        "values, source labels, or final ground-truth labels.",
        "",
    ]
    manifest_path.write_text("\n".join(manifest_lines), encoding="utf-8", newline="\n")

    prompt_run = {
        "promptId": "CSIC2010-EXTERNAL-DATASET-V1",
        "promptVersion": "1.0.7",
        "promptPath": "prompts/external-validation/csic2010-generate-external-validation-dataset-v1.md",
        "promptSha256": environment.get("prompt_sha256", ""),
        "provider": "OpenAI",
        "requestedModel": "GPT-5.6 Sol",
        "actualModelId": "GPT-5.6 Sol",
        "actualModelSnapshot": "not-exposed",
        "reasoningSetting": "not-exposed",
        "temperature": "not-exposed",
        "startedAtUtc": environment.get("started_at_utc", ""),
        "repositoryCommitBefore": environment.get("repository_commit", ""),
        "scientificOutputComparison": "excluded-operational-provenance",
    }
    prompt_run_path.write_text(
        json.dumps(prompt_run, ensure_ascii=False, sort_keys=True, indent=2) + "\n",
        encoding="utf-8",
    )

    scientific_paths = [all_hits_path, candidates_path, canonical_path, gt_path, summary_path, manifest_path]
    with checksums_path.open("w", encoding="ascii", newline="\n") as f:
        for p in sorted(scientific_paths, key=lambda x: x.name):
            f.write(f"{sha256_file(p)}  {p.name}\n")

    validate_final_outputs(canonical_path, gt_path, selected)
    return summary


def validate_final_outputs(canonical_path: Path, gt_path: Path, selected: Sequence[dict[str, str]]) -> None:
    with canonical_path.open("r", encoding="utf-8-sig", newline="") as f:
        reader = csv.DictReader(f, delimiter=";")
        if reader.fieldnames != CANONICAL_HEADER:
            raise PipelineError(f"Canonical header mismatch: {reader.fieldnames}")
        rows = list(reader)
    if len(rows) != 1000:
        raise PipelineError(f"Canonical row count is {len(rows)}, expected 1000")
    ids = [r["source_event_id"] for r in rows]
    if len(ids) != len(set(ids)):
        raise PipelineError("Duplicate source_event_id values in canonical output")
    if any(not r["rule_id"].startswith("9") for r in rows):
        raise PipelineError("Non-9xx rule ID in canonical output")
    if any(r["rule_id"].startswith(("949", "959", "980")) for r in rows):
        raise PipelineError("Excluded summary/correlation rule in canonical output")
    if any(not r["request_uri"] for r in rows):
        raise PipelineError("Empty request URI in canonical output")
    forbidden = {"ground_truth_label", "source_label", "cohort", "request_sha256"}
    if forbidden.intersection(CANONICAL_HEADER):
        raise PipelineError("Ground truth leaked into canonical model-input header")

    with gt_path.open("r", encoding="utf-8", newline="") as f:
        gt = list(csv.DictReader(f, delimiter=";"))
    if len(gt) != 1000:
        raise PipelineError(f"Ground-truth row count is {len(gt)}, expected 1000")
    gt_by_id = {r["source_event_id"]: r for r in gt}
    if set(gt_by_id) != set(ids):
        raise PipelineError("Canonical/ground-truth ID sets differ")
    for row in gt:
        if row["ground_truth_label"] == "TRUE_POSITIVE" and row["source_file"] != ANOMALOUS_NAME:
            raise PipelineError("TP mapped from non-anomalous source")
        if row["ground_truth_label"] == "FALSE_POSITIVE" and row["source_file"] != NORMAL_NAME:
            raise PipelineError("FP mapped from non-normal source")

    group_cohorts: dict[str, set[str]] = defaultdict(set)
    for row in selected:
        group_cohorts[row["request_sha256"]].add(row["cohort"])
    if any(len(v) > 1 for v in group_cohorts.values()):
        raise PipelineError("Exact request duplicate group crosses adaptation/evaluation cohorts")


def cmd_verify(args: argparse.Namespace) -> None:
    source_dir = Path(args.source_dir).resolve()
    verification = verify_sources(source_dir)
    records = parse_all_sources(source_dir)
    counts = Counter(r.source_file for r in records)
    wire_profile = source_http_header_terminator_profile(records)
    print(
        json.dumps(
            {
                "source_verification": verification,
                "parsed_requests": dict(counts),
                "http_header_terminators": wire_profile,
            },
            indent=2,
        )
    )


def cmd_replay(args: argparse.Namespace) -> None:
    source_dir = Path(args.source_dir).resolve()
    output_dir = Path(args.output_dir).resolve()
    runtime_dir = output_dir / "runtime"
    runtime_dir.mkdir(parents=True, exist_ok=True)

    source_verification = verify_sources(source_dir)
    all_records = parse_all_sources(source_dir)
    wire_profile = source_http_header_terminator_profile(all_records)
    if args.limit_per_class:
        records = select_smoke_records(all_records, args.limit_per_class)
    else:
        records = all_records

    print(f"Replaying {len(records)} requests to {args.host}:{args.port} with {args.workers} workers...")
    replay_map = replay_requests(records, args.host, args.port, args.timeout, args.workers)
    map_path = runtime_dir / "native-transaction-map.ndjson"
    write_ndjson(map_path, replay_map)
    failures = [r for r in replay_map if not r.get("ok")]
    successes = len(replay_map) - len(failures)
    failure_reasons = Counter(str(r.get("error") or "UNKNOWN") for r in failures)
    status_counts = Counter(str(r.get("status") or "NO_STATUS") for r in replay_map)

    print(f"Replay successes={successes} failures={len(failures)}")
    if failure_reasons:
        print("Replay failure reasons:")
        for reason, count in sorted(failure_reasons.items(), key=lambda item: (-item[1], item[0])):
            print(f"  {count} x {reason}")
        print("Replay failure examples:")
        for row in failures[:5]:
            print(
                "  "
                + str(row.get("csic_request_id"))
                + " | status="
                + str(row.get("status"))
                + " | "
                + str(row.get("error"))
            )

    # Let Apache flush its error log before deterministic parsing.
    time.sleep(1.0)
    error_log = Path(args.error_log).resolve()
    if not error_log.is_file():
        raise PipelineError(f"ModSecurity/Apache error log not found: {error_log}")
    records_by_id = {r.request_id: r for r in records}
    hits, parse_stats = parse_modsecurity_error_log(error_log, replay_map, records_by_id)
    print(f"Mapped native CRS hits={len(hits)} parse_stats={parse_stats}")

    if args.limit_per_class:
        smoke_hits = output_dir / "smoke-native-rule-hits.csv"
        write_csv(smoke_hits, ALL_HITS_HEADER, hits)
        report = {
            "mode": "smoke",
            "requests_attempted": len(records),
            "replay_successes": successes,
            "replay_failures": len(failures),
            "replay_failure_reasons": dict(sorted(failure_reasons.items())),
            "response_status_counts": dict(sorted(status_counts.items())),
            "http_header_terminators": wire_profile,
            "smoke_sampling": {
                "algorithm": "SHA256_RANK",
                "seed": SMOKE_SEED,
                "limit_per_class": args.limit_per_class,
            },
            "representative_rule_exclusions": sorted(DATASET_ARTIFACT_RULE_IDS),
            "mapped_native_crs_hits": len(hits),
            "representative_candidates": len(representative_candidates(hits)),
            "parse_stats": parse_stats,
        }
        (output_dir / "smoke-summary.json").write_text(
            json.dumps(report, sort_keys=True, indent=2) + "\n", encoding="utf-8"
        )
        print(json.dumps(report, indent=2))
        if successes == 0:
            raise PipelineError(
                "Smoke replay failed: zero requests completed with a correlated HTTP response. "
                "Inspect runtime/native-transaction-map.ndjson and the printed failure reasons."
            )
        return

    environment = {
        "base_image": args.base_image,
        "replay_image_id": args.replay_image_id,
        "replay_client_image": args.replay_client_image,
        "http_header_terminators": wire_profile,
        "docker_version": args.docker_version,
        "host_platform": platform.platform(),
        "prompt_sha256": args.prompt_sha256,
        "repository_commit": args.repository_commit,
        "started_at_utc": args.started_at_utc,
    }
    summary = build_outputs(
        output_dir, source_verification, hits, replay_map, parse_stats, environment
    )
    print(json.dumps(summary, indent=2))


def build_parser() -> argparse.ArgumentParser:
    p = argparse.ArgumentParser(description=__doc__)
    sub = p.add_subparsers(dest="command", required=True)
    pv = sub.add_parser("verify", help="Verify frozen source hashes and parse exact request counts")
    pv.add_argument("--source-dir", required=True)
    pv.set_defaults(func=cmd_verify)

    pr = sub.add_parser("replay", help="Replay requests and generate deterministic outputs")
    pr.add_argument("--source-dir", required=True)
    pr.add_argument("--output-dir", required=True)
    pr.add_argument("--error-log", required=True)
    pr.add_argument("--host", default="127.0.0.1")
    pr.add_argument("--port", type=int, default=18080)
    pr.add_argument("--timeout", type=float, default=10.0)
    pr.add_argument("--workers", type=int, default=8)
    pr.add_argument("--limit-per-class", type=int, default=0)
    pr.add_argument("--base-image", default="")
    pr.add_argument("--replay-image-id", default="")
    pr.add_argument("--replay-client-image", default="")
    pr.add_argument("--docker-version", default="")
    pr.add_argument("--prompt-sha256", default="")
    pr.add_argument("--repository-commit", default="")
    pr.add_argument("--started-at-utc", default="")
    pr.set_defaults(func=cmd_replay)
    return p


def main() -> int:
    parser = build_parser()
    args = parser.parse_args()
    try:
        args.func(args)
        return 0
    except PipelineError as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())