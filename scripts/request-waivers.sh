#!/usr/bin/env bash
# Audits dependencies with `jf curation-audit` (jf ca). If packages are blocked,
# requests a Curation waiver for each, then re-audits until nothing is blocked
# or the timeout is reached. Exits 0 when clean, 1 otherwise.
#
# Required env: JF_URL, JF_ACCESS_TOKEN, NPM_REMOTE_REPO
# Optional env: WAIVER_MAX_ROUNDS (default 10), WAIVER_POLL_SECONDS (default 30)
set -uo pipefail

MAX_ROUNDS="${WAIVER_MAX_ROUNDS:-10}"
POLL="${WAIVER_POLL_SECONDS:-30}"
BASE="${JF_URL%/}"
REASON="Automated waiver request from GitHub Actions: ${GITHUB_REPOSITORY:-local} run ${GITHUB_RUN_ID:-n/a}"

blocked_list() {
  # stdout = JSON; stderr (logs) discarded. Non-zero exit when packages are blocked, so ignore it.
  # CI=true and stdin from /dev/null keep jf ca non-interactive (no waiver prompt).
  CI=true jf ca --format=json </dev/null 2>/dev/null \
    | jq -c '[.. | objects | select(has("blocked_package_name"))
              | {name: .blocked_package_name, version: .blocked_package_version}] | unique' \
    2>/dev/null || echo '[]'
}

for round in $(seq 1 "$MAX_ROUNDS"); do
  blocked="$(blocked_list)"
  count="$(echo "$blocked" | jq 'length')"
  if [ "$count" -eq 0 ]; then
    echo "Curation audit clean (round $round). No blocked packages."
    exit 0
  fi

  echo "Round $round: $count blocked package(s):"
  echo "$blocked" | jq -r '.[] | "  - \(.name)@\(.version)"'

  echo "$blocked" | jq -c '.[]' | while read -r pkg; do
    name="$(echo "$pkg" | jq -r .name)"
    version="$(echo "$pkg" | jq -r .version)"
    body="$(jq -n --arg n "$name" --arg v "$version" --arg r "$NPM_REMOTE_REPO" --arg reason "$REASON" \
      '{pkg_type:"npm", pkg_name:$n, pkg_version:$v, repo_key:$r, reason:$reason}')"
    http="$(curl -sS -o /tmp/waiver_resp.json -w '%{http_code}' -X POST \
      -H "Authorization: Bearer ${JF_ACCESS_TOKEN}" -H 'Content-Type: application/json' \
      -d "$body" "${BASE}/xray/api/v1/curation/waiver_requests")"
    echo "  waiver request ${name}@${version} -> HTTP ${http}: $(cat /tmp/waiver_resp.json)"
  done

  echo "Waiting ${POLL}s for waiver approval..."
  sleep "$POLL"
done

echo "::error::Packages still blocked after $MAX_ROUNDS rounds (waivers not approved in time)."
exit 1
