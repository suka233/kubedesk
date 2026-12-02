"""Validate the CLI's JSON stream and format experiment results."""

import json
import math
import re


DURATION = 15
SCENARIOS = (
    "cone-cone",
    "cone-symmetric",
    "symmetric-symmetric",
    "lossy",
    "high-latency",
    "ws-only",
    "relay-burst",
)
EXPECTED_PATHS = {
    "cone-cone": {"direct"},
    "cone-symmetric": {"direct", "relay-quic", "relay-ws"},
    "symmetric-symmetric": {"relay-quic", "relay-ws"},
    "lossy": {"direct", "relay-quic", "relay-ws"},
    "high-latency": {"direct"},
    "ws-only": {"relay-ws"},
    "relay-burst": {"relay-quic"},
}


def failure(scenario, reason):
    """Create a result when setup or execution did not produce valid statistics."""
    return {
        "scenario": scenario,
        "status": "FAIL",
        "path": "-",
        "received_frames": None,
        "decoded_frames": None,
        "average_fps": None,
        "reason": reason,
    }


def burst_metrics(directory, samples, summary):
    """Count slow delivery windows and distinct target changes in host samples."""
    log = (directory / "serve.stderr.log").read_text()
    log = re.sub(r"\x1b\[[0-9;]*m", "", log)
    targets = [int(fps) for fps in re.findall(r"video congestion sample[^\n]*\bfps=(\d+)", log)]
    if len(targets) < 2:
        raise ValueError("missing host congestion samples")
    # The last scheduled tick can coincide with the deadline; use the summary for it.
    counts = [0] + [sample["received_frames"] for sample in samples[:DURATION - 1]]
    counts.append(summary["received_frames"])
    slow = sum(current - previous < 20 for previous, current in zip(counts, counts[1:]))
    return {
        "below_20_fps_seconds": slow,
        "below_20_fps_percent": round(100 * slow / DURATION, 3),
        "fps_target_changes": sum(previous != current for previous, current in zip(targets, targets[1:])),
    }


def lowered_bitrate(directory):
    """Whether the host's congestion samples ever moved the bitrate target."""
    log = re.sub(r"\x1b\[[0-9;]*m", "", (directory / "serve.stderr.log").read_text())
    rates = [int(rate) for rate in re.findall(r"video congestion sample[^\n]*\bbitrate_bps=(\d+)", log)]
    return len(rates) >= 2 and min(rates) < max(rates)


def analyze(scenario, directory, returncode, elapsed, baseline=None):
    """Require a complete session, the expected path, and continuing video."""
    result = failure(scenario, "")
    result.update(returncode=returncode, elapsed_seconds=round(elapsed, 3))
    problems = []
    if returncode != 0:
        problems.append(f"connect exited {returncode}")
    try:
        records = [
            json.loads(line)
            for line in (directory / "connect.jsonl").read_text().splitlines()
            if line.strip()
        ]
        if not records or any(not isinstance(record, dict) for record in records):
            raise ValueError("expected JSON objects")
        samples = [record for record in records if record.get("type") == "sample"]
        summaries = [record for record in records if record.get("type") == "summary"]
        if len(summaries) != 1 or records[-1] is not summaries[0]:
            raise ValueError("expected exactly one final summary")
        if len(records) != len(samples) + 1:
            raise ValueError("unknown record type")
        if len(samples) < DURATION - 1 or elapsed < DURATION:
            problems.append("incomplete 15-second sampling window")
        summary = summaries[0]
        for record in records:
            if record.get("path") not in {"direct", "relay-quic", "relay-ws"}:
                raise ValueError("unknown path")
            for key in ("received_frames", "decoded_frames", "dropped_frames"):
                value = record.get(key)
                if type(value) is not int or value < 0:
                    raise ValueError(f"invalid {key}")
            fps = record.get("fps")
            if type(fps) not in (float, int) or not math.isfinite(fps) or fps < 0:
                raise ValueError("invalid fps")
        if any(record["path"] != summary["path"] for record in records):
            problems.append("path changed during session")
        if summary["path"] not in EXPECTED_PATHS[scenario]:
            problems.append("unexpected path (expected " + "/".join(sorted(EXPECTED_PATHS[scenario])) + ")")
        counts = [0] + [record["received_frames"] for record in records]
        for previous, current in zip(counts, counts[1:]):
            if current < previous:
                raise ValueError("received frame count decreased")
        if not summary["received_frames"] or not summary["decoded_frames"]:
            problems.append("no decoded video")
        # Count stalls in one-second samples; the summary may repeat the last sample.
        sample_stall = 0
        longest_sample_stall = 0
        for previous, current in zip([0] + counts[1:-1], counts[1:-1]):
            sample_stall = sample_stall + 1 if current == previous else 0
            longest_sample_stall = max(sample_stall, longest_sample_stall)
        if longest_sample_stall > 5:
            problems.append("video stalled for more than five samples")
        if len(samples) >= 5 and summary["received_frames"] <= samples[-5]["received_frames"]:
            problems.append("no video progress in final sampling window")
        result.update(
            path=summary["path"],
            received_frames=summary["received_frames"],
            decoded_frames=summary["decoded_frames"],
            dropped_frames=summary["dropped_frames"],
            average_fps=round(summary["received_frames"] / DURATION, 3),
            sampled_fps=summary["fps"],
            samples=len(samples),
            longest_stall_samples=longest_sample_stall,
        )
        if scenario == "high-latency" and summary["received_frames"] < 15 * DURATION:
            problems.append("average frame rate below 15 fps")
        if scenario == "relay-burst" and len(samples) >= DURATION - 1:
            result.update(burst_metrics(directory, samples, summary))
        if scenario == "lossy":
            if baseline is not None and baseline["status"] == "PASS":
                result["baseline_received_frames"] = baseline["received_frames"]
            if not lowered_bitrate(directory):
                problems.append("host never lowered its bitrate target")
    except (OSError, ValueError, KeyError, TypeError) as error:
        problems.append(f"missing or invalid CLI output: {error}")
    result["reason"] = "; ".join(problems) if problems else "complete session; expected path; video progressing"
    result["status"] = "FAIL" if problems else "PASS"
    return result


def save_result(directory, result):
    """Save one machine-readable result and print its verdict."""
    (directory / "result.json").write_text(json.dumps(result, indent=2) + "\n")
    frames = result["received_frames"]
    decoded = result["decoded_frames"]
    fps = result["average_fps"]
    rate = "-" if fps is None else f"{fps:.2f}"
    print(
        f'{result["status"]} {result["scenario"]}: path={result["path"]} '
        f'frames={frames if frames is not None else "-"} decoded={decoded if decoded is not None else "-"} '
        f'avg_fps={rate}; {result["reason"]}',
        flush=True,
    )


def save_summary(directory, results):
    """Write the complete table, including failures, in JSON and TSV."""
    (directory / "summary.json").write_text(json.dumps(results, indent=2) + "\n")
    rows = [["RESULT", "SCENARIO", "PATH", "FRAMES", "DECODED", "AVG_FPS", "DETAIL"]]
    for result in results:
        frames = result["received_frames"]
        decoded = result["decoded_frames"]
        fps = result["average_fps"]
        rows.append([
            result["status"], result["scenario"], result["path"],
            "-" if frames is None else str(frames), "-" if decoded is None else str(decoded),
            "-" if fps is None else f"{fps:.2f}", result["reason"].replace("\n", " ").replace("\t", " "),
        ])
    (directory / "summary.tsv").write_text("\n".join("\t".join(row) for row in rows) + "\n")
    widths = [max(len(row[index]) for row in rows) for index in range(6)]
    print("\n" + "\n".join(
        "  ".join(value.ljust(widths[index]) if index < 6 else value for index, value in enumerate(row))
        for row in rows
    ), flush=True)
