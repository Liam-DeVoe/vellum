#!/usr/bin/env python3
"""Print the measure() metrics recorded in an .xcresult bundle.

xcodebuild's console output no longer includes them; they only exist in the
result bundle, behind the legacy xcresulttool object graph.
"""
import json
import subprocess
import sys


def fetch(path, obj_id=None):
    cmd = [
        "xcrun", "xcresulttool", "get", "object",
        "--legacy", "--format", "json", "--path", path,
    ]
    if obj_id:
        cmd += ["--id", obj_id]
    out = subprocess.run(cmd, capture_output=True, text=True, check=True).stdout
    return json.loads(out)


def summary_refs(node, out):
    """Map test identifier -> summary object id, for every test in the graph."""
    if isinstance(node, dict):
        if node.get("_type", {}).get("_name", "").startswith("ActionTestMetadata"):
            ref = node.get("summaryRef", {}).get("id", {}).get("_value")
            if ref:
                out[node["identifier"]["_value"]] = ref
        for value in node.values():
            summary_refs(value, out)
    elif isinstance(node, list):
        for value in node:
            summary_refs(value, out)


def main():
    path = sys.argv[1]
    root = fetch(path)
    tests_ref = root["actions"]["_values"][0]["actionResult"]["testsRef"]["id"]["_value"]
    refs = {}
    summary_refs(fetch(path, tests_ref), refs)
    for test, ref in sorted(refs.items()):
        print(test)
        summary = fetch(path, ref)
        for metric in summary.get("performanceMetrics", {}).get("_values", []):
            values = [float(v["_value"]) for v in metric["measurements"]["_values"]]
            avg = sum(values) / len(values)
            name = metric["displayName"]["_value"]
            unit = metric["unitOfMeasurement"]["_value"]
            runs = ", ".join(f"{v:.4g}" for v in values)
            print(f"  {name:26} avg {avg:10.4g} {unit:3}  [{runs}]")


if __name__ == "__main__":
    main()
