#!/bin/bash
set -euo pipefail

fixture="$(mktemp -t prism-json-benchmark)"
trap 'rm -f "$fixture"' EXIT
awk 'BEGIN {
    printf "[";
    record = "{\"id\":123,\"text\":\"";
    for (i = 0; i < 980; i++) record = record "x";
    record = record "\"}";
    for (i = 0; i < 50000; i++) printf "%s%s", (i ? "," : ""), record;
    print "]"
}' > "$fixture"
"$1" --benchmark "$fixture"
