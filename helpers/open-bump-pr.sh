#!/usr/bin/env bash
# Propose the commits of helpers/bump-versions.py as a pull request.
#
#   BASE=main bash helpers/open-bump-pr.sh <directory with title.txt and body.md>
#
# The version watch workflow runs this script. HEAD holds the bump commits on
# top of BASE. The script pushes them to the branch version-watch/<BASE>, and
# opens or updates one pull request.
#
# It changes nothing if an open pull request already proposes the same releases,
# unless fewer steps failed this time, or if someone closed one without merging
# it. It never replaces a branch that holds a commit of someone else.
#
# It needs GH_TOKEN with write access to contents and pull requests, and
# GH_REPO, the repository as owner/name.
set -euo pipefail

: "${BASE:?set BASE to the branch that the pull request targets}"
: "${GH_REPO:?set GH_REPO to owner/name}"
input=${1:?usage: open-bump-pr.sh <directory with title.txt and body.md>}
branch="version-watch/$BASE"
# The author that helpers/bump-versions.py gives its commits.
bot='41898282+github-actions[bot]@users.noreply.github.com'

title=$(<"$input/title.txt")
marker=$(grep '^<!-- version-watch: ' "$input/body.md")
failed=$(sed -n 's/^<!-- failed-steps: \([0-9]*\) -->$/\1/p' "$input/body.md")

# Prints the numbers of the pull requests from this branch that match a jq
# condition. A fork can use the same branch name, so forks are left out.
pull_requests() {
    gh pr list --state all --limit 100 --head "$branch" --base "$BASE" \
        --json number,state,body,isCrossRepository |
        jq -r --arg marker "$marker" --argjson failed "$failed" ".[] | select(.isCrossRepository | not) | select($1) | .number"
}

# GitHub returns a body with CRLF line ends after an edit in the browser, so
# this looks for the marker anywhere in the body.
# shellcheck disable=SC2016 # $marker and $failed are jq variables.
same=$(pull_requests '(.body | contains($marker)) and (.state == "CLOSED" or
    (.state == "OPEN" and ((.body | capture("failed-steps: (?<n>[0-9]+)").n | tonumber) <= $failed)))')
if [[ -n "$same" ]]; then
    echo "Pull request #${same%%$'\n'*} already proposes these bumps, or was closed without a merge. Nothing to do."
    exit 0
fi
open=$(pull_requests '.state == "OPEN"')

old=$(git ls-remote origin "refs/heads/$branch" | cut -f1)
if [[ -n "$old" ]]; then
    git fetch --quiet origin "$old"
    commits=$(git log --format='%h %ae %ce' "HEAD..$old")
    others=$(grep -vF " $bot $bot" <<<"$commits" || true)
    # Without a commit, the here-string is one empty line.
    if [[ -n "$others" ]]; then
        echo "::error title=Version bump::$branch has commits that this workflow did not make. Merge or close its pull request, then delete the branch."
        exit 1
    fi
fi

# The lease makes the push fail if the branch moved since the check above. An
# empty value means that the branch must not exist.
git push --force-with-lease="refs/heads/$branch:$old" origin "HEAD:refs/heads/$branch"

if [[ -n "$open" ]]; then
    gh pr edit "$open" --title "$title" --body-file "$input/body.md"
else
    gh pr create --base "$BASE" --head "$branch" --title "$title" --body-file "$input/body.md"
fi
