# curation-waiver-demo

npm project whose GitHub Actions workflow audits dependencies with `jf curation-audit` (`jf ca`),
automatically requests Curation waivers for blocked packages, then builds and publishes to Artifactory.

## GitHub configuration

| Name | Type | Example / purpose |
|------|------|-------------------|
| `JF_URL` | Variable | `https://acme.jfrog.io` |
| `NPM_REMOTE_REPO` | Variable | Curated npm remote repo key (dependency resolution + `repo_key` in waiver requests) |
| `NPM_LOCAL_REPO` | Variable | npm local repo key to publish to |
| `JF_ACCESS_TOKEN` | Secret | Token with read on the remote repo, deploy on the local repo, and access to the curated repo |

## How the waiver flow works

1. `jf ca --format=json` lists blocked packages (`blocked_package_name`, `blocked_package_version`).
2. For each, a GET to the blocked package URL with header `X-Artifactory-Curation-Request-Waiver: <reason>` (what `jf ca` does; works with virtual repos).
3. The response carries the waiver status (`<waiverId>|<status>`). Anything other than `approved` fails the build.
4. `jf ca` is re-run (up to 3 times, 10s apart; `WAIVER_MAX_ROUNDS` / `WAIVER_POLL_SECONDS`) to confirm the waivers took effect.
5. Build and publish proceed once the audit is clean.

Prerequisite: the blocking Curation policies must have waiver requests set to **automatic** (`auto_approved`). With `manual`, the build fails because approval time is unknown.
Expiry of a waiver is set by the policy/approver, so it applies automatically.
