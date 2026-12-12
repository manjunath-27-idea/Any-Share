#!/usr/bin/env bash
# Two-process acceptance smoke test on loopback: pair, chat, transfer.
# Uses the headless CLI so no Flutter build is required.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
core="$root/packages/peershare_core"
cli="$core/tool/peershare_cli.dart"
work="$(mktemp -d "${TMPDIR:-/tmp}/peershare-acceptance-XXXXXX")"
a_dir="$work/a"; b_dir="$work/b"
a_log="$work/a.log"; a_err="$work/a.err"
port_a=54317; port_b=54327

mkdir -p "$a_dir" "$b_dir"
pids=()
cleanup() {
  for pid in "${pids[@]:-}"; do kill "$pid" 2>/dev/null || true; done
  pkill -f "$work" 2>/dev/null || true
  wait 2>/dev/null || true
}
trap cleanup EXIT

wait_for() { # file pattern timeout
  local file="$1" pattern="$2" timeout="${3:-60}" i=0
  while (( i < timeout * 5 )); do
    if [[ -f "$file" ]] && grep -qE "$pattern" "$file" 2>/dev/null; then
      grep -oE "$pattern" "$file" | head -n1
      return 0
    fi
    sleep 0.2; ((i++))
  done
  echo "Timed out waiting for /$pattern/ in $file" >&2
  return 1
}

cd "$core"

echo "Starting node A..."
dart run "$cli" serve --dir "$a_dir" --alias Alice --port "$port_a" --no-mdns --no-discovery >"$a_log" 2>"$a_err" &
pids+=($!)

otp="$(wait_for "$a_log" 'Pair code: *[0-9]{6}' | grep -oE '[0-9]{6}' | head -n1)"
alice_id="$(wait_for "$a_log" 'Device ID: *[0-9a-f]{64}' | grep -oE '[0-9a-f]{64}' | head -n1)"
actual_port_a="$(wait_for "$a_log" 'Port: *[0-9]+' | grep -oE '[0-9]+' | tail -n1)"
[[ -n "$otp" && -n "$alice_id" && -n "$actual_port_a" ]] || { cat "$a_log" "$a_err"; exit 1; }
echo "A ready: otp=$otp port=$actual_port_a device=${alice_id:0:12}..."

echo "Starting node B and pairing..."
dart run "$cli" serve --dir "$b_dir" --alias Bob --port "$port_b" --no-mdns --no-discovery >"$work/b.log" 2>"$work/b.err" &
pids+=($!)
sleep 5

dart run "$cli" pair --dir "$b_dir" --host 127.0.0.1 --port "$actual_port_a" --otp "$otp" --no-mdns --no-discovery
echo "Sending a chat message..."
dart run "$cli" text --dir "$b_dir" --peer "$alice_id" --text 'acceptance hello' --no-mdns --no-discovery

for _ in $(seq 1 50); do
  grep -q 'acceptance hello' "$a_log" && break
  sleep 0.2
done
grep -q 'acceptance hello' "$a_log" || { echo 'Message did not arrive' >&2; exit 1; }
echo "Chat OK."

echo "Sending a 4 MiB file..."
payload="$work/payload.bin"
head -c $((4 * 1024 * 1024)) /dev/urandom >"$payload"
expected="$(sha256sum "$payload" | awk '{print $1}')"
dart run "$cli" file --dir "$b_dir" --peer "$alice_id" --path "$payload" --no-mdns --no-discovery

received="$a_dir/Downloads/payload.bin"
[[ -f "$received" ]] || { echo "Received file missing: $received" >&2; exit 1; }
actual="$(sha256sum "$received" | awk '{print $1}')"
[[ "$actual" == "$expected" ]] || { echo 'SHA-256 mismatch' >&2; exit 1; }
echo "File transfer OK (byte-exact)."
echo
echo "Acceptance smoke test passed. Logs: $work"
