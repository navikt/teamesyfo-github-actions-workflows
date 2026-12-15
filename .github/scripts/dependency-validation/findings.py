"""Compare CodeQL findings from the base and the exact PR commit."""
import argparse
import collections
import hashlib
import json
import os
from pathlib import Path


def read_findings(directory):
    findings = collections.Counter()
    scans = list(Path(directory).glob("*.sarif"))
    if not scans:
        raise ValueError("CodeQL produced no SARIF file")
    for scan in scans:
        report = json.loads(scan.read_bytes())
        runs = report.get("runs")
        if not runs:
            raise ValueError("Empty CodeQL report")
        for run in runs:
            if run["tool"]["driver"]["name"] != "CodeQL":
                raise ValueError("Unexpected SARIF producer")
            if any(not item.get("executionSuccessful", True) for item in run.get("invocations", [])):
                raise ValueError("CodeQL reported an incomplete analysis")
            for result in run["results"]:
                if result.get("kind", "fail") not in ("fail", "review", "open"):
                    continue
                # Keep paths and locations: identical rule names across
                # unrelated files must never cancel one another out.
                key = [result["ruleId"], result["message"], result["locations"],
                       result.get("partialFingerprints", {}), result.get("codeFlows", [])]
                digest = hashlib.sha256(json.dumps(key, sort_keys=True).encode()).hexdigest()
                findings[digest] += 1
    return findings


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("operation", choices=["summarize", "compare"])
    parser.add_argument("directory", type=Path)
    parser.add_argument("languages", nargs="?", help="JSON list of the analysed languages")
    args = parser.parse_args()
    if args.operation == "summarize":
        print(json.dumps({"sha": os.environ["TARGET"], "findings": read_findings(args.directory)}))
        return
    try:
        languages = json.loads(args.languages or "")
    except json.JSONDecodeError:
        parser.error("languages must be a JSON list")
    if (not isinstance(languages, list) or "actions" not in languages
            or not set(languages) <= {"actions", "javascript-typescript", "java-kotlin"}):
        parser.error("unknown languages")
    count = 0
    for language in languages:
        def load(revision):
            file = args.directory / f"dependency-scan-{revision}-{language}" / "findings.json"
            report = json.loads(file.read_bytes())
            expected = os.environ["HEAD_SHA" if revision == "head" else "BASE_SHA"]
            if report["sha"] != expected:
                raise ValueError("CodeQL report does not match the expected commit")
            return collections.Counter(report["findings"])
        new = sum((load("head") - load("base")).values())
        print(f"{language}: {new} nye funn")
        count += new
    if count:
        raise SystemExit(1)


if __name__ == "__main__":
    main()
