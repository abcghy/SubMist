#!/bin/sh
# Claims an issue: creates branch issue-<number>, a draft pull request and a separate working copy next to this one.
# Two people or agents cannot claim the same issue, because GitHub only lets one of them create the branch.
# Usage: scripts/claim.sh <issue number>
set -eu
number=${1:?usage: scripts/claim.sh <issue number>}
case $number in *[!0-9]*) echo "not an issue number: $number" >&2; exit 2 ;; esac
root=$(git rev-parse --path-format=absolute --git-common-dir)
root=${root%/.git}
branch=issue-$number copy=$root-$number

issue=$(gh issue view "$number" --json state,title,labels,blockedBy --jq '[.state, ([.labels[].name] | index("ready") != null), ([.blockedBy.nodes[]? | select(.state == "OPEN") | "#\(.number)"] | join(" ")), .title] | join("\t")')
state=$(printf %s "$issue" | cut -f1) ready=$(printf %s "$issue" | cut -f2)
blockers=$(printf %s "$issue" | cut -f3) title=$(printf %s "$issue" | cut -f4-)
[ "$state" = OPEN ] || { echo "#$number is closed" >&2; exit 1; }
[ "$ready" = true ] || { echo "#$number is not labelled 'ready', so it is not up for grabs yet" >&2; exit 1; }
[ -z "$blockers" ] || { echo "#$number is waiting for $blockers" >&2; exit 1; }
[ ! -e "$copy" ] || { echo "$copy already exists" >&2; exit 1; }

git fetch --quiet origin main
start=$(git commit-tree 'origin/main^{tree}' -p origin/main -m "Start #$number")
# The empty lease means: only if the branch does not exist yet.
git push --quiet --force-with-lease="refs/heads/$branch:" origin "$start:refs/heads/$branch" || { echo "#$number is already taken" >&2; exit 1; }
git fetch --quiet origin "$branch"
git worktree add --quiet -b "$branch" "$copy" "origin/$branch"
{ echo "Closes #$number"; echo; sed 1,2d "$root/.github/pull_request_template.md"; } |
  gh pr create --draft --base main --head "$branch" --title "$title" --body-file -
echo "$copy"
