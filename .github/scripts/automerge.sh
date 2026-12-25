#!/usr/bin/env bash
# Auto-merge of the open PRs into main (HP, 2026-12-25: "toda vez que tiver algum PR ... pode mesclar tudo na
# main ... sem que eu precise ficar vindo aqui e falar para mesclar e produzir o ipa").
#
# A PR is merged when ALL of these hold:
#   * its base is main and its branch starts with claude/ (old branches such as ci/ios-ipa stay out);
#   * it has no "segurar" label (a thread or HP puts it on to keep a PR open);
#   * its last commit is at least QUIET_MIN minutes old (the thread has finished pushing);
#   * every check of its last commit passed (success, neutral or skipped; none pending, failed or cancelled);
#   * GitHub says it merges cleanly.
# A draft is marked ready first. A PR whose commits are all on main already (e.g. folded into a joint PR) is closed.
# The PR gets a comment for each outcome (merged, conflict, failed build), once per commit: the Claude thread that
# follows the PR wakes on it and goes on by itself.
# Merges made with the workflow token start no push builds, so after the merges ONE iPhone build is dispatched on
# main (apple.yml), which puts the new .ipa on the ios-latest link: one Mac build for the whole batch.
#
# DRY_RUN=1 only prints what it would do.
set -euo pipefail

REPO="${GH_REPO:?set GH_REPO=owner/name}"
QUIET_MIN="${QUIET_MIN:-30}"
DRY_RUN="${DRY_RUN:-0}"
HOLD_LABEL="${HOLD_LABEL:-segurar}"
FOOTER=$'\n\n_Rotina automática de merge (`.github/workflows/auto-merge.yml`)._'

say() { echo "[automerge] $*" >&2; }
# Something will be ready later (quiet period, checks running, re-run started): the workflow comes back for it.
WAITING_FILE="${WAITING_FILE:-}"
waiting() { [ -n "$WAITING_FILE" ] && echo "$1" >>"$WAITING_FILE"; return 0; }
run() { if [ "$DRY_RUN" = 1 ]; then say "DRY: $*"; else "$@"; fi; }

# Comment once per (PR, commit, kind): a hidden marker in the body says it was already said.
comment_once() {
  local pr="$1" sha="$2" kind="$3" text="$4" marker
  marker="<!-- automerge:${kind}:${sha} -->"
  if gh api "repos/$REPO/issues/$pr/comments?per_page=100" --jq '.[].body' | grep -qF "$marker"; then
    return 0
  fi
  run gh api -X POST "repos/$REPO/issues/$pr/comments" -f body="${text}${FOOTER}"$'\n'"${marker}" >/dev/null
}

# Checks of a commit: prints "ok", "pending" or "fail:<names>".
checks_state() {
  local sha="$1" runs status
  runs=$(gh api "repos/$REPO/commits/$sha/check-runs?per_page=100" \
    --jq '[.check_runs[] | {name, status, conclusion}]')
  status=$(gh api "repos/$REPO/commits/$sha/status" --jq '[.statuses[] | {name: .context, state}]')
  local failed pending cancelled
  cancelled=$(jq -r '[.[] | select(.status == "completed" and .conclusion == "cancelled")] | length' <<<"$runs")
  failed=$(jq -r --argjson s "$status" '
      ([.[] | select(.status == "completed" and
         (.conclusion | IN("success", "neutral", "skipped", "cancelled") | not)) | .name]
       + [$s[] | select(.state == "failure" or .state == "error") | .name]) | unique | join(", ")' <<<"$runs")
  pending=$(jq -r --argjson s "$status" '
      ([.[] | select(.status != "completed")] + [$s[] | select(.state == "pending")]) | length' <<<"$runs")
  if [ -n "$failed" ]; then echo "fail:$failed"; elif [ "$pending" != 0 ]; then echo pending
  elif [ "$cancelled" != 0 ]; then echo cancelled; else echo ok; fi
}

# mergeable is computed in the background: ask a few times.
mergeable_of() {
  local pr="$1" m
  for _ in 1 2 3 4 5 6; do
    m=$(gh api "repos/$REPO/pulls/$pr" --jq '.mergeable')
    [ "$m" != null ] && { echo "$m"; return; }
    sleep 5
  done
  echo null
}

now=$(date -u +%s)
merged=()
reruns=0
MAX_RERUNS="${MAX_RERUNS:-1}"   # Mac jobs are scarce: re-run the cancelled checks of at most this many PRs per run

prs=$(gh api "repos/$REPO/pulls?state=open&base=main&sort=created&direction=asc&per_page=100" \
  --jq '.[] | select(.head.ref | startswith("claude/")) | select(.head.repo.full_name == .base.repo.full_name)
             | [.number, .head.sha, .head.ref, .draft, ([.labels[].name] | join(","))] | @tsv')

# Another open PR that already holds every commit of this one (a joint PR): prints its number.
covered_by() {
  local pr="$1" sha="$2" opr osha
  while IFS=$'\t' read -r opr osha _; do
    [ -z "${opr:-}" ] || [ "$opr" = "$pr" ] && continue
    if [ "$(gh api "repos/$REPO/compare/$osha...$sha" --jq '.ahead_by')" = 0 ]; then echo "$opr"; return; fi
  done <<<"$prs"
}

while IFS=$'\t' read -r pr sha ref draft labels; do
  [ -z "${pr:-}" ] && continue
  if [[ ",$labels," == *",$HOLD_LABEL,"* ]]; then say "#$pr: label $HOLD_LABEL, left open"; continue; fi

  # Already on main (folded into another PR): close it.
  ahead=$(gh api "repos/$REPO/compare/main...$sha" --jq '.ahead_by')
  if [ "$ahead" = 0 ]; then
    say "#$pr: every commit is on main already, closing"
    comment_once "$pr" "$sha" closed "Tudo deste PR já está na \`main\` (entrou por outro PR), então ele foi fechado."
    run gh api -X PATCH "repos/$REPO/pulls/$pr" -f state=closed >/dev/null
    continue
  fi

  committed=$(gh api "repos/$REPO/commits/$sha" --jq '.commit.committer.date')
  age_min=$(( (now - $(date -u -d "$committed" +%s)) / 60 ))
  if [ "$age_min" -lt "$QUIET_MIN" ]; then say "#$pr: last commit ${age_min} min ago, waiting"; waiting "$pr"; continue; fi

  # Folded into another open PR: that one is merged instead, and this one is closed afterwards.
  joint=$(covered_by "$pr" "$sha")
  if [ -n "$joint" ]; then say "#$pr: everything is in #$joint, which goes in instead"; continue; fi

  state=$(checks_state "$sha")
  case "$state" in
    pending) say "#$pr: checks still running"; waiting "$pr"; continue ;;
    cancelled)
      # GitHub cancels Mac jobs when the queue is full: run the cancelled jobs again instead of calling it a failure.
      if [ "$reruns" -ge "$MAX_RERUNS" ]; then say "#$pr: a check was cancelled; re-run on a later run"; waiting "$pr"; continue; fi
      reruns=$((reruns + 1))
      say "#$pr: a check was cancelled, running it again"
      for id in $(gh api "repos/$REPO/commits/$sha/check-runs?per_page=100" --jq '.check_runs[]
                    | select(.conclusion == "cancelled") | .details_url
                    | capture("/actions/runs/(?<id>[0-9]+)").id' | sort -u); do
        run gh api -X POST "repos/$REPO/actions/runs/$id/rerun-failed-jobs" >/dev/null || true
      done
      waiting "$pr"
      continue ;;
    fail:*)
      say "#$pr: checks failed (${state#fail:})"
      comment_once "$pr" "$sha" failed "A build deste PR falhou (${state#fail:}), então ele ainda não entrou na \`main\`. Corrija e faça push; a rotina mescla sozinha quando ficar verde."
      continue ;;
  esac

  m=$(mergeable_of "$pr")
  if [ "$m" = false ]; then
    say "#$pr: conflicts with main"
    comment_once "$pr" "$sha" conflict "Este PR está pronto, mas tem conflito com a \`main\`. Traga a \`main\` para o ramo \`$ref\`, resolva o conflito e faça push; a rotina mescla sozinha depois."
    continue
  fi
  [ "$m" = null ] && { say "#$pr: GitHub has not computed mergeability yet"; waiting "$pr"; continue; }

  if [ "$draft" = true ]; then run gh pr ready "$pr" --repo "$REPO"; fi
  say "#$pr: merging $sha"
  if run gh api -X PUT "repos/$REPO/pulls/$pr/merge" -f merge_method=merge -f sha="$sha" >/dev/null; then
    merged+=("$pr")
    comment_once "$pr" "$sha" merged "Mesclado na \`main\` automaticamente (build verde, sem conflito). O .ipa novo sai no link fixo https://github.com/$REPO/releases/download/ios-latest/ReelHouse.ipa quando a build do iPhone na \`main\` terminar."
  else
    say "#$pr: merge refused (main moved or a conflict appeared), next run tries again"
    waiting "$pr"
  fi
done <<<"$prs"

if [ "${#merged[@]}" -gt 0 ]; then
  say "merged: ${merged[*]}; starting one iPhone build on main"
  run gh workflow run apple.yml --repo "$REPO" --ref main
  if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then echo "Mesclados: ${merged[*]/#/#}" >>"$GITHUB_STEP_SUMMARY"; fi
else
  say "nothing merged"
fi
