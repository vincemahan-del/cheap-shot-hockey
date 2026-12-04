#!/usr/bin/env bash
# PR test impact gate: mabl test impact analysis picks the existing tests this
# change reaches, then runs exactly those on the PR preview as one deployment
# event linked to the analysis. The analysis selects; this script dispatches and
# decides pass/fail from mabl's results.
#
# Env: WORKSPACE_ID APP_ID ENV_ID PREVIEW_URL HEAD_SHA HEAD_REF REPO PR_NUMBER PR_URL
#      PR_TITLE PR_BODY GH_TOKEN; optional CLOUD_GATE (disabled = skip),
#      APP_CHANGED (false = skip), IS_DEPENDABOT (true = skip; smoke only),
#      IS_DRAFT (true = skip until ready for review), NEEDS (the workflow's
#      needs context as JSON; any job that didn't succeed fails the gate).
set -euo pipefail

CAP=10
EXEMPT_LABEL=test-impact-gate-exempt
MARKER='<!-- mabl-impact -->'
SUMMARY=${GITHUB_STEP_SUMMARY:-/dev/null}

comment() {
  local body="$MARKER"$'\n'"$1"
  local id
  id=$(gh api "repos/$REPO/issues/$PR_NUMBER/comments" --paginate \
    --jq "[.[] | select(.body | startswith(\"$MARKER\"))][0].id // empty" 2>/dev/null || true)
  # Dependabot runs get a read-only token, so a failed post must not fail the gate.
  if [[ -n "$id" ]]; then
    gh api -X PATCH "repos/$REPO/issues/comments/$id" -f body="$body" >/dev/null || echo "::warning::could not update the PR comment"
  else
    gh api "repos/$REPO/issues/$PR_NUMBER/comments" -f body="$body" >/dev/null || echo "::warning::could not post the PR comment"
  fi
  printf '%s\n' "$1" >> "$SUMMARY"
}

# Labels are read live (not from the event payload) so re-running the job
# after adding the exempt label picks it up.
labels=$(gh pr view "$PR_NUMBER" --repo "$REPO" --json labels --jq '[.labels[].name] | join(" ")')
if [[ " $labels " == *" $EXEMPT_LABEL "* ]]; then
  comment "### mabl test impact — exempt
\`$EXEMPT_LABEL\` is applied, so impacted tests were not run."
  exit 0
fi

skip=""
if [[ "${CLOUD_GATE:-enabled}" == "disabled" ]]; then
  skip="Cloud runs are paused (\`MABL_CLOUD_GATE=disabled\`)."
elif [[ "${APP_CHANGED:-true}" != "true" ]]; then
  skip="No app change in this PR."
elif [[ "${IS_DEPENDABOT:-false}" == "true" ]]; then
  skip="Dependabot PR: smoke only."
elif [[ "${IS_DRAFT:-false}" == "true" ]]; then
  skip="Draft PR: runs when it is marked ready for review."
fi
if [[ -n "$skip" ]]; then
  comment "### mabl test impact — skipped
$skip No analysis or runs."
  exit 0
fi

needs_json=${NEEDS:-}
[[ -n "$needs_json" ]] || needs_json='{}'
blocked=$(jq -r '[to_entries[] | select(.value.result != "success") | "`\(.key)` \(.value.result)"] | join(", ")' <<<"$needs_json")
if [[ -n "$blocked" ]]; then
  comment "### mabl test impact — not run
Nothing was tested for this commit: $blocked. Fix that and re-run the failed jobs."
  exit 1
fi

# The PR's mabl branch has the git branch's name. Detect it from the open-branch
# list: mabl's by-name lookup fails on "/" names.
MABL_BRANCH="$HEAD_REF"
branch_args=()
if mabl branches list -s open -l 100 -o json -w "$WORKSPACE_ID" 2>/dev/null \
    | jq -e --arg b "$MABL_BRANCH" 'any(.[]; .name == $b)' >/dev/null; then
  branch_args=(--mabl-branch "$MABL_BRANCH")
  echo "mabl branch: $MABL_BRANCH" | tee -a "$SUMMARY"
else
  echo "mabl branch: master ($MABL_BRANCH not found)" | tee -a "$SUMMARY"
fi

# Change description: the PR body's "## Change description" section (written
# by /ship), else the PR title plus changed paths.
section=$(printf '%s\n' "$PR_BODY" | awk '/^## Change description/{f=1;next} /^## /{f=0} f')
if [[ -n "${section//[[:space:]]/}" ]]; then
  printf '%s\n' "$section" > change.md
else
  { printf '%s\n\nFiles changed:\n' "$PR_TITLE"; gh pr diff "$PR_NUMBER" --repo "$REPO" --name-only; } > change.md
fi

mabl tests impact -a "$APP_ID" \
  --change-description-file change.md \
  --guidance "Every test this change could affect: tests that exercise the changed behavior first, then blast-radius tests that should still pass, especially ones asserting totals, layout or API responses in the changed areas." \
  --reference "$PR_URL" \
  --revision "$HEAD_SHA" \
  --include-plans \
  "${branch_args[@]}" \
  -o json > impact.json

session=$(jq -r '.session_id' impact.json)
# exec-pr tests already run in mabl-smoke on the same preview.
jq -c "[.tests[] | select(.run_context.enabled != false)
  | select((.run_context.labels // []) | index(\"exhibit\") | not)
  | select((.run_context.labels // []) | index(\"exec-pr\") | not)]" impact.json > eligible.json
# seed-db tests seed through mabl's DB connection, which points at production;
# previews have their own database, so those tests run only against production.
jq -c "[.[] | select((.run_context.labels // []) | index(\"seed-db\") | not)] | .[:$CAP]" eligible.json > selected.json
skipped=$(jq -r '.[] | select((.run_context.labels // []) | index("seed-db")) | "- \(.test_name)"' eligible.json)
count=$(jq 'length' selected.json)
gaps=$(jq -r '.coverage_gaps[]? | "- " + (if type == "string" then . else (.description // .area // tostring) end)' impact.json)
skipped_note=${skipped:+
**Not run on the preview** (\`seed-db\`: they seed the production database; \`type-rt\` ones run in the nightly)
$skipped}

if [[ "$count" -eq 0 ]]; then
  comment "### mabl test impact — no impacted tests
$(jq -r '.summary' impact.json)
$skipped_note
${gaps:+
**Coverage gaps**
$gaps}"
  exit 0
fi

mapfile -t ids < <(jq -r '.[].test_invariant_id' selected.json)
# Each test logs in with its plan's credentials, else its own, else the
# default demo customer.
mapfile -t creds < <(jq -r --arg d "${DEFAULT_CREDENTIALS_ID:-}" '.[]
  | (.run_context.plan_credentials_id // .run_context.defaults.credentials_id // $d) as $c
  | select($c != "")
  | "\(.test_invariant_id)=\($c)"' selected.json)
cred_args=()
[[ ${#creds[@]} -gt 0 ]] && cred_args=(--test-credentials "${creds[@]}")

mabl deployments create -a "$APP_ID" -e "$ENV_ID" \
  --test-ids "${ids[@]}" \
  --impact-session-id "$session" \
  --selection-name "PR #$PR_NUMBER impacted tests" \
  --retry-failed-tests \
  "${cred_args[@]}" \
  --app-url "$PREVIEW_URL" --api-url "$PREVIEW_URL/api" \
  --revision "$HEAD_SHA" \
  --repository-url "https://github.com/$REPO" \
  "${branch_args[@]}" ${branch_args:+--auto-branch} \
  --await-completion -o json > deployment.json || true

# Judge each selected test by its last execution, so a failure cleared by
# --retry-failed-tests counts as passed and a test that never ran counts as failed.
failed=$(jq --slurpfile d deployment.json '[.[] as $t
  | ([$d[0].execution_results.executions[]?.journey_executions[]?
      | select((.test_id | split(":")[0]) == $t.test_invariant_id)] | last)
  | select(.success != true)] | length' selected.json)
href=$(jq -r '.href // empty' deployment.json)
rows=$(jq -r --slurpfile d deployment.json '.[] as $t
  | ([$d[0].execution_results.executions[]?.journey_executions[]?
      | select((.test_id | split(":")[0]) == $t.test_invariant_id)] | last) as $r
  | ($r.app_href // "") as $u
  | "| \(if $u != "" then "[\($t.test_name)](\($u))" else $t.test_name end) | \($t.expected_outcome) | \(if $r.success == true then "passed" elif $r.success == false then "**failed**" else "not run" end) |"' selected.json)

verdict="passed"
[[ "$failed" -ne 0 ]] && verdict="failed"
hint=""
[[ "$verdict" == "failed" ]] && hint=" · a test expected to fail by design should be updated on the mabl branch \`$MABL_BRANCH\`; to waive this gate apply \`$EXEMPT_LABEL\` and re-run the job."

comment "### mabl test impact — $verdict
$(jq -r '.summary' impact.json)

| Test | Expected | Result |
|---|---|---|
$rows
$skipped_note
${gaps:+
**Coverage gaps**
$gaps}

[mabl deployment]($href)$hint"

[[ "$verdict" == "passed" ]]
