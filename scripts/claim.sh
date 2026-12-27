#!/bin/sh
# Claims an issue: creates branch issue-<number> and a draft pull request, then gets a working copy ready.
# Inside a working copy that a tool such as Orca has made, it uses that one. In the main copy it makes a new one next to it.
# Two people or agents cannot claim the same issue, because GitHub only lets one of them create the branch.
# Usage: scripts/claim.sh <issue number>
set -eu
number=${1:?usage: scripts/claim.sh <issue number>}
case $number in *[!0-9]*) echo "not an issue number: $number" >&2; exit 2 ;; esac
branch=issue-$number
here=$(git rev-parse --show-toplevel)
main=$(git rev-parse --path-format=absolute --git-common-dir)
main=${main%/.git}
if [ "$here" = "$main" ]; then copy=$main-$number; else copy=$here; fi

issue=$(gh issue view "$number" --json state,title,labels,blockedBy --jq '[.state, ([.labels[].name] | index("ready") != null), ([.blockedBy.nodes[]? | select(.state == "OPEN") | "#\(.number)"] | join(" ")), .title] | join("\t")')
state=$(printf %s "$issue" | cut -f1) ready=$(printf %s "$issue" | cut -f2)
blockers=$(printf %s "$issue" | cut -f3) title=$(printf %s "$issue" | cut -f4-)
[ "$state" = OPEN ] || { echo "#$number is closed" >&2; exit 1; }
[ "$ready" = true ] || { echo "#$number is not labelled 'ready', so it is not up for grabs yet" >&2; exit 1; }
[ -z "$blockers" ] || { echo "#$number is waiting for $blockers" >&2; exit 1; }

git fetch --quiet origin main
if [ "$copy" = "$here" ]; then
  # Never move work that is already here onto the new branch.
  [ -z "$(git status --porcelain)" ] || { echo "$here has uncommitted changes" >&2; exit 1; }
  git merge-base --is-ancestor HEAD origin/main || { echo "$here has commits that are not on main" >&2; exit 1; }
elif [ -e "$copy" ]; then
  echo "$copy already exists" >&2; exit 1
fi
if git show-ref --quiet "refs/heads/$branch"; then echo "a local branch $branch already exists" >&2; exit 1; fi

# The random text makes every claim a different commit. Otherwise two claims in the same second would be identical and both succeed.
start=$(git commit-tree 'origin/main^{tree}' -p origin/main -m "Start #$number" -m "Claim: $(uuidgen)")
# The empty lease means: only if the branch does not exist yet.
git push --quiet --force-with-lease="refs/heads/$branch:" origin "$start:refs/heads/$branch" || { echo "#$number is already taken" >&2; exit 1; }
git fetch --quiet origin "$branch"
if [ "$copy" = "$here" ]; then
  git switch --quiet -c "$branch" --track "origin/$branch"
else
  git worktree add --quiet -b "$branch" "$copy" "origin/$branch"
fi
{ echo "Closes #$number"; echo; sed 1,2d "$copy/.github/pull_request_template.md"; } |
  gh pr create --draft --base main --head "$branch" --title "$title" --body-file -
echo "$copy"
