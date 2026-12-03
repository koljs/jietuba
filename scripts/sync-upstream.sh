#!/usr/bin/env bash
# Rebuild the clipboard edge-dock branch on top of the latest upstream master2.
#
# The feature branch is a short, linear stack of patches sitting on upstream master2.
# Syncing is therefore always the same three steps, and this script does all of them:
#
#   1. fast-forward the mirror branch (master2) to upstream
#   2. rebase the feature branch onto the new master2
#   3. stop with the conflicting file list instead of guessing
#
# It snapshots the feature branch first, so a bad rebase is one `git reset --hard` away.
# Nothing is pushed unless --push is given.
#
# Usage:
#   scripts/sync-upstream.sh                 # fetch + rebase, print the result
#   scripts/sync-upstream.sh --push          # ... and publish with --force-with-lease
#   UPSTREAM=upstream BASE=master2 FEATURE=feat/clipboard-edge-dock scripts/sync-upstream.sh
#
set -euo pipefail

UPSTREAM="${UPSTREAM:-upstream}"
BASE="${BASE:-master2}"
FEATURE="${FEATURE:-feat/clipboard-edge-dock}"
PUSH=0

for arg in "$@"; do
    case "$arg" in
        --push) PUSH=1 ;;
        -h|--help) sed -n '2,18p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) echo "unknown argument: $arg" >&2; exit 1 ;;
    esac
done

die() { echo "error: $*" >&2; exit 1; }

command -v git >/dev/null 2>&1 || die "git not found in PATH"

# --- 0. sanity ---------------------------------------------------------------
root="$(git rev-parse --show-toplevel 2>/dev/null)" || die "not inside a git repository"
cd "$root"

git rev-parse --verify --quiet "$BASE" >/dev/null || die "base branch '$BASE' does not exist"
git rev-parse --verify --quiet "$FEATURE" >/dev/null || die "feature branch '$FEATURE' does not exist"

# Only tracked changes block a rebase; an untracked scratch file is harmless.
if [ -n "$(git status --porcelain --untracked-files=no)" ]; then
    die "tracked files have uncommitted changes; commit or stash first"
fi

# --- 1. snapshot the feature branch -----------------------------------------
snap="snapshot/edge-dock-$(date +%Y%m%d-%H%M)"
git branch -f "$snap" "$FEATURE"
echo "snapshot: $snap   (roll back with: git reset --hard $snap)"

# --- 2. fetch upstream, fast-forward the mirror branch ----------------------
echo "fetching $UPSTREAM/$BASE ..."
fetch_upstream() {
    local attempt
    for attempt in 1 2 3; do
        # The proxy in front of github.com drops connections now and then; a retry is cheaper
        # than making the user re-run the whole thing.
        if git fetch "$UPSTREAM" "$BASE"; then return 0; fi
        [ "$attempt" -lt 3 ] && { echo "fetch attempt $attempt failed, retrying in 3s ..." >&2; sleep 3; }
    done
    return 1
}
fetch_upstream || {
    # SKIP_FETCH=1 works off the last known $UPSTREAM/$BASE, for a dry run or a bad network.
    if [ "${SKIP_FETCH:-0}" = "1" ]; then
        echo "fetch failed; continuing with the last known $UPSTREAM/$BASE (SKIP_FETCH=1)" >&2
    else
        die "fetch failed after 3 attempts; check proxy / network and retry"
    fi
}

up_head="$(git rev-parse "$UPSTREAM/$BASE")"
base_head="$(git rev-parse "$BASE")"
printf 'upstream %s = %s   local %s = %s\n' "$BASE" "${up_head:0:8}" "$BASE" "${base_head:0:8}"

if [ "$up_head" != "$base_head" ]; then
    git checkout "$BASE"
    if ! git merge --ff-only "$UPSTREAM/$BASE"; then
        git checkout "$FEATURE" >/dev/null 2>&1 || true
        echo "" >&2
        echo "local $BASE carries commits upstream does not have, so it cannot fast-forward." >&2
        echo "$BASE is meant to be a pure mirror. Reset it and retry:" >&2
        echo "    git branch -f $BASE $UPSTREAM/$BASE" >&2
        exit 2
    fi
    echo "$BASE fast-forwarded to ${up_head:0:8}"
else
    echo "$BASE is already at upstream head"
fi

# --- 3. rebase the feature branch -------------------------------------------
git checkout "$FEATURE"

if ! git rebase "$BASE"; then
    echo "" >&2
    echo "rebase stopped on conflicts:" >&2
    git diff --name-only --diff-filter=U >&2 || true
    echo "" >&2
    echo "resolve each file, then:" >&2
    echo "    git add <files>" >&2
    echo "    git rebase --continue" >&2
    echo "give up and keep the old branch:" >&2
    echo "    git rebase --abort   (then: git reset --hard $snap)" >&2
    exit 3
fi

echo ""
echo "rebased onto $BASE (${up_head:0:8}); patches kept:"
git log --oneline "$BASE..$FEATURE"

# --- 4. optional publish ----------------------------------------------------
if [ "$PUSH" -eq 1 ]; then
    echo ""
    echo "pushing $FEATURE ..."
    git push --force-with-lease origin "$FEATURE" \
        || die "push failed; re-run by hand once credentials / network are sorted"
    echo "pushed"
else
    echo ""
    echo "publish when ready:"
    echo "    git push --force-with-lease origin $FEATURE"
fi
