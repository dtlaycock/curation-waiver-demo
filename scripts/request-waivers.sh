#!/usr/bin/env bash
# Audits dependencies with `jf curation-audit` (jf ca). If packages are blocked,
# requests a Curation waiver for each waivable one, then re-audits until nothing is
# blocked or the timeout is reached. Exits 0 when clean, 1 otherwise.
#
# Required env: JF_URL, JF_ACCESS_TOKEN, NPM_REMOTE_REPO
# Optional env: WAIVER_MAX_ROUNDS (default 3), WAIVER_POLL_SECONDS (default 10)
set -uo pipefail

MAX_ROUNDS="${WAIVER_MAX_ROUNDS:-3}"
POLL="${WAIVER_POLL_SECONDS:-10}"
BASE="${JF_URL%/}"
REASON="Automated waiver request from GitHub Actions: ${GITHUB_REPOSITORY:-local} run ${GITHUB_RUN_ID:-n/a}"
OUT=/tmp/ca_out.json

# Runs jf ca and writes the blocked packages (JSON array) to $OUT.parsed.
# Returns non-zero if the output cannot be parsed, so we never mistake a failure for "clean".
audit() {
  CI=true jf ca --format=json </dev/null >"$OUT.raw" 2>/tmp/ca_err.txt
  local rc=$?
  echo "::group::jf ca raw output (exit code $rc)" >&2
  echo "--- stdout ---" >&2; cat "$OUT.raw" >&2
  echo "--- stderr ---" >&2; cat /tmp/ca_err.txt >&2
  echo "::endgroup::" >&2
  # Drop any log lines before the JSON array, then parse.
  sed -n '/^\[/,$p' "$OUT.raw" >"$OUT"
  if [ ! -s "$OUT" ]; then
    # No JSON at all: only OK if jf ca succeeded (nothing blocked).
    [ "$rc" -eq 0 ] && echo '[]' >"$OUT.parsed" && return 0
    return 1
  fi
  jq -c '[.. | objects | select(has("blocked_package_name"))
          | {name: .blocked_package_name, version: .blocked_package_version, url: .blocked_package_url,
             waivable: (if has("waiver_allowed") then .waiver_allowed else true end),
             policies: ([.policies[]?.policy] | join(","))}] | unique' "$OUT" >"$OUT.parsed"
}

for round in $(seq 1 "$MAX_ROUNDS"); do
  if ! audit; then
    echo "::error::Could not parse jf ca output; refusing to treat it as clean."
    exit 1
  fi
  blocked="$(cat "$OUT.parsed")"
  count="$(echo "$blocked" | jq 'length')"
  if [ "$count" -eq 0 ]; then
    echo "Curation audit clean (round $round). No blocked packages."
    exit 0
  fi

  echo "Round $round: $count blocked package(s):"
  echo "$blocked" | jq -r '.[] | "  - \(.name)@\(.version) waivable=\(.waivable) policies=\(.policies)"'

  unwaivable="$(echo "$blocked" | jq -c '[.[] | select(.waivable == false)]')"
  if [ "$(echo "$unwaivable" | jq 'length')" -gt 0 ]; then
    echo "::error::These packages are blocked by policies that do not allow waivers; change the dependency version or the policy:"
    echo "$unwaivable" | jq -r '.[] | "  - \(.name)@\(.version) (\(.policies))"'
    exit 1
  fi

  # Same mechanism as `jf ca`: GET the blocked package URL with the waiver header.
  # Artifactory answers 403 with {"errors":[{"message":"<waiverId>|<status>"}]}.
  # The waiver status comes back in the response, so no long polling is needed:
  # anything other than "approved" (pending/forbidden/error) fails the build.
  not_approved=0
  while read -r pkg; do
    name="$(echo "$pkg" | jq -r .name)"
    version="$(echo "$pkg" | jq -r .version)"
    url="$(echo "$pkg" | jq -r .url)"
    http="$(curl -sS -o /tmp/waiver_resp.json -w '%{http_code}' \
      -H "Authorization: Bearer ${JF_ACCESS_TOKEN}" \
      -H "X-Artifactory-Curation-Request-Waiver: ${REASON}" \
      "$url")"
    msg="$(jq -r '.errors[0].message // .errors[0].detail // empty' /tmp/waiver_resp.json 2>/dev/null)"
    status="${msg##*|}"
    echo "  waiver ${name}@${version} -> HTTP ${http}, id/status: ${msg:-$(cat /tmp/waiver_resp.json)}"
    [ "$status" = "approved" ] || not_approved=1
  done < <(echo "$blocked" | jq -c '.[]')

  if [ "$not_approved" -ne 0 ]; then
    echo "::error::Waiver not auto-approved. The blocking policy must have waiver requests set to automatic (auto_approved)."
    exit 1
  fi

  # Waivers approved: re-audit shortly to confirm they took effect.
  echo "Waiting ${POLL}s before re-auditing..."
  sleep "$POLL"
done

echo "::error::Packages still blocked after $MAX_ROUNDS rounds (waivers approved but not yet effective)."
exit 1
