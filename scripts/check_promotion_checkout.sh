#!/usr/bin/env bash
# Only identify the source under test. Reconciliation and publication are separate.
set -euo pipefail

reject() {
  echo "::error::$1" >&2
  exit 1
}

[[ "$GITHUB_REPOSITORY" == Noirero/Iraukan &&
   "$GITHUB_SHA" =~ ^[0-9a-f]{40}$ && "$(git rev-parse HEAD)" == "$GITHUB_SHA" ]] ||
  reject 'Expected the exact event commit in Noirero/Iraukan.'
[[ -z "${HIRAUKAN_PROD_SIGNING_FILE:-}" && ! -e android/key.properties ]] ||
  reject 'Signing configuration must be absent during validation.'

case "$GITHUB_EVENT_NAME" in
  workflow_dispatch)
    [[ "$GITHUB_REF" == refs/heads/* && "$GITHUB_REF" != refs/heads/main &&
       "$GITHUB_REF" != refs/heads/beta && "$EXPECTED_SHA" == "$GITHUB_SHA" ]] ||
      reject 'Select the candidate branch and supply its full SHA.'
    [[ -z "$BROWSER_PR" && -z "$BETA_SHA" && "$EMULATOR_ONLY" == false ]] ||
      reject 'Do not combine promotion validation with Beta acceptance inputs.'
    source="Candidate head"
    ;;
  pull_request)
    [[ "$GITHUB_BASE_REF" == main && "$GITHUB_REF" =~ ^refs/pull/[0-9]+/merge$ &&
       "$PR_BASE" =~ ^[0-9a-f]{40}$ && "$PR_HEAD" =~ ^[0-9a-f]{40}$ ]] ||
      reject 'Expected a main pull request merge ref.'
    # Shallow checkouts still contain the original parent headers.
    parents="$(git cat-file commit HEAD | sed -n '1,/^$/s/^parent //p')"
    [[ "$parents" == "$PR_BASE"$'\n'"$PR_HEAD" ]] ||
      reject 'The tested merge does not match the event base and head.'
    source="PR merge (base $PR_BASE, head $PR_HEAD)"
    ;;
  *) reject 'Unsupported promotion validation event.' ;;
esac

echo "$source: $GITHUB_SHA · tree $(git rev-parse 'HEAD^{tree}')" | tee -a "$GITHUB_STEP_SUMMARY"
