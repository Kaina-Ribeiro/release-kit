#!/usr/bin/env bash
# Exercises release.mjs --dry-run through a full release cycle on a throwaway copy of a repo.
# Usage: test/fixtures.sh [<source-repo>] <empty-scratch-dir>
#   An empty <source-repo> ("") builds one in <scratch>/source: a single commit on main.
# Creates <scratch>/remote.git (bare copy) and <scratch>/work (clone). Tags and branches that the
# automation "would" create are simulated by hand inside that copy; the source repo is untouched.
# Each later section starts from its own copy (fresh <name>: <scratch>/<name>/{remote.git,work}).
# Candidates are vX.Y.Z-rc on a release line and vX.Y.Z-hf-rc on a hotfix line, one patch per rc
# (v0.2.0-rc, v0.2.1-rc, …, v0.2.3-hf-rc); the final is the last rc without -rc (v0.2.3-hf).
# Sections 17 to 19 deploy through the adapters (test/cubeship-mock.mjs, test/deploy-command.sh);
# 20 to 23 read the callers and the docs, and run checks.sh and install.sh in their own folders.
# Every step asserts its outcome (expect, expect_out, check); any miss makes the script exit 1.
set -uo pipefail

kit=$(cd "$(dirname "$0")/.." && pwd)
src=${1-}
scratch=${2:?scratch dir}
unset GITHUB_ACTIONS GITHUB_REF_NAME GITHUB_REF_TYPE GITHUB_SHA GITHUB_OUTPUT GITHUB_STEP_SUMMARY DEFAULT_BRANCH
export GH_TOKEN= GITHUB_TOKEN= GITHUB_REPOSITORY=example/fixture

# Guard: everything below pushes to "origin", so it must only ever run inside a scratch clone whose
# origin is a scratch bare repo. Without -e, a failed clone or cd would leave the script in the
# caller's directory, and its fixture branches and tags would go to that checkout's real remote.
die() { echo "fixtures: $*" >&2; exit 1; }
mkdir -p "$scratch" || die "cannot create $scratch"
[ -z "$(ls -A "$scratch")" ] || die "$scratch is not empty"
if [ -z "$src" ]; then
  src="$scratch/source"
  git init --quiet -b main "$src" || die "cannot create $src"
  git -C "$src" config core.autocrlf false
  echo "fixture source" > "$src/README"
  git -C "$src" add README && git -C "$src" -c user.name=tester -c user.email=tester@example.com \
    commit --quiet -m "chore: initial commit" || die "cannot commit in $src"
fi
src=$(cd "$src" && pwd) || die "cannot enter $src" # absolute: each section clones it from its own dir

# A bare copy of $src in <dir>/remote.git and a clone of it in <dir>/work; cd there.
clone_into() { # dir
  local bare="$1/remote.git"
  { [ ! -e "$bare" ] && [ ! -e "$1/work" ]; } || die "$1 already holds a fixture copy"
  git clone --quiet --bare "$src" "$bare" || die "cannot clone $src (it must be a git repository)"
  # Only the source's history: its own tags (the kit's v1.0.0, v1) would read as releases in prod.
  git -C "$bare" tag -l | xargs -r git -C "$bare" tag -d >/dev/null || die "cannot drop the tags of $1/remote.git"
  # git's own spelling of the path (C:/… on Windows): the URL it records for origin.
  bare=$(git -C "$bare" rev-parse --absolute-git-dir) || die "cannot read $1/remote.git"
  git clone --quiet "$bare" "$1/work" || die "cannot clone $bare"
  cd "$1/work" || die "cannot enter $1/work"
  { [ "$(git remote)" = origin ] && [ "$(git remote get-url --push origin)" = "$bare" ]; } \
    || die "the scratch clone's only remote must be origin = $bare"
  # Second lock: a pre-push hook refuses any push that is not to the scratch bare repo (its own
  # hooksPath, so a global core.hooksPath cannot bypass it).
  local hooks; hooks="$(git rev-parse --absolute-git-dir)/hooks"
  mkdir -p "$hooks" && git config core.hooksPath "$hooks" || die "cannot install the pre-push hook"
  printf '#!/bin/sh\n[ "$2" = %s ] || { echo "fixtures: refusing push to $2" >&2; exit 1; }\n' \
    "'$bare'" > "$hooks/pre-push" && chmod +x "$hooks/pre-push" || die "cannot install the pre-push hook"
  git config user.name tester
  git config user.email tester@example.com
  git config core.autocrlf false
  def=$(git symbolic-ref --short refs/remotes/origin/HEAD | sed 's#^origin/##')
}
# A new section's own copy of $src, so it never depends on the state the other sections left.
fresh() { # name
  [ ! -e "$scratch/$1" ] || die "$scratch/$1 already exists"
  mkdir "$scratch/$1" || die "cannot create $scratch/$1"
  clone_into "$scratch/$1"; echo "  [fixture] fresh copy $1 (default branch $def)"
}

misses=0
miss() { echo "  ✗ MISS: $*"; misses=$((misses + 1)); }
# expect ok|fail <args>: runs release.mjs and checks its exit code.
expect() {
  local want=$1; shift
  echo; echo "\$ release.mjs $*   [expect $want]"; node "$kit/release.mjs" "$@"; local code=$?
  echo "(exit $code)"
  if { [ "$want" = ok ] && [ $code -ne 0 ]; } || { [ "$want" = fail ] && [ $code -eq 0 ]; }; then
    miss "expected $want"
  fi
}
# expect_out ok|fail "<text>" <args>: like expect, and stdout+stderr must also contain <text>.
expect_out() {
  local want=$1 text=$2; shift 2
  echo; echo "\$ release.mjs $*   [expect $want: \"$text\"]"
  local out; out=$(node "$kit/release.mjs" "$@" 2>&1); local code=$?
  printf '%s\n' "$out"; echo "(exit $code)"
  if { [ "$want" = ok ] && [ $code -ne 0 ]; } || { [ "$want" = fail ] && [ $code -eq 0 ]; }; then
    miss "expected $want"
  fi
  if ! printf '%s\n' "$out" | grep -qF -- "$text"; then miss "expected the output to contain \"$text\""; fi
}
# check "<description>" <command…>: the command must exit 0 (output files, git state).
check() {
  local what=$1; shift
  if "$@"; then echo "  [check] $what"; else miss "check failed: $what"; fi
}
not() { ! "$@"; }

# What the automation would do, done by hand in the fixture.
tag() { git -c user.name='github-actions[bot]' tag -a "$1" "$2" -m "$1"; git push --quiet origin "refs/tags/$1"; echo "  [fixture] tagged $1"; }
branch() { git push --quiet origin "$(git rev-parse "$2^{commit}"):refs/heads/$1"; echo "  [fixture] created $1"; }
commit_on() { # branch message
  git checkout --quiet -B "$1" "origin/$1"
  echo "$2" >> fixture.txt; git add fixture.txt; git commit --quiet -m "$2"
  git push --quiet origin "$1"; echo "  [fixture] $1 += \"$2\""
}
merge_into_default() { # line
  git checkout --quiet -B "$def" "origin/$def"
  git merge --quiet --no-ff "origin/$1" -m "Merge $1 into $def"
  git push --quiet origin "$def"; echo "  [fixture] merged $1 into $def ($(git rev-parse --short HEAD))"
}

clone_into "$scratch"

# Runs of this script from inside this script set FIXTURES_NESTED, and never run section 0 again.
if [ -z "${FIXTURES_NESTED-}" ]; then
  echo "=== 0. the fixtures never push outside their scratch copy"
  # A checkout whose origin stands in for a real remote (e.g. the kit's own repository on GitHub).
  git clone --quiet --bare "$src" "$scratch/canary.git"; git clone --quiet "$scratch/canary.git" "$scratch/canary"
  canary_refs() { git -C "$scratch/canary.git" for-each-ref --format='%(refname)'; }
  refs_before=$(canary_refs)
  mkdir -p "$scratch/guard-dirty/kept" "$scratch/not-a-repo"
  echo; echo "\$ fixtures.sh \"\" <a dir that is not empty>, run from the checkout   [expect exit 1: \"is not empty\"]"
  out=$(cd "$scratch/canary" && FIXTURES_NESTED=1 bash "$kit/test/fixtures.sh" "" "$scratch/guard-dirty" 2>&1); code=$?
  printf '%s\n' "$out" | tail -n 2; echo "(exit $code)"
  check "a scratch dir that is not empty exits 1" [ "$code" -eq 1 ]
  check "it says why" grep -qF "is not empty" <<<"$out"
  check "it leaves that dir as it was" [ "$(ls -A "$scratch/guard-dirty")" = kept ]
  echo; echo "\$ fixtures.sh <not a git repository> <empty dir>, run from the checkout   [expect exit 1: \"cannot clone\"]"
  out=$(cd "$scratch/canary" && FIXTURES_NESTED=1 bash "$kit/test/fixtures.sh" "$scratch/not-a-repo" "$scratch/guard-bad-src" 2>&1); code=$?
  printf '%s\n' "$out" | tail -n 2; echo "(exit $code)"
  check "a source that is not a git repository exits 1" [ "$code" -eq 1 ]
  check "it says why" grep -qF "cannot clone" <<<"$out"
  check "the checkout's origin got no push" [ "$(canary_refs)" = "$refs_before" ]
  check "the scratch clone refuses a push to any other URL" \
    not git -C "$scratch/work" push --quiet "$scratch/canary.git" HEAD:refs/heads/hook-test
  echo
fi

echo "=== 1. starting state"
expect ok status
expect ok cut-release --dry-run
branch release/v0.2 "origin/$def"

echo; echo "=== 2. features land on release/v0.2"
commit_on release/v0.2 "feat(ABC-1): first feature"
expect_out ok "release/v0.2 → v0.2.0-rc (first rc)" rc --branch release/v0.2 --dry-run
tag v0.2.0-rc origin/release/v0.2
GITHUB_OUTPUT="$scratch/out-rc" expect_out ok "is already v0.2.0-rc; nothing to do" rc --branch release/v0.2 --dry-run
check "the rc step outputs tag=v0.2.0-rc" grep -qx 'tag=v0.2.0-rc' "$scratch/out-rc"
expect ok cut-release --dry-run
branch release/v0.3 origin/release/v0.2

echo; echo "=== 2b. a cut at an already-tagged commit gets no rc, and its test deploy is a no-op"
GITHUB_OUTPUT="$scratch/out-cut" expect_out ok "no new code on release/v0.3, no rc" rc --branch release/v0.3 --dry-run
check "the rc step outputs an empty tag=" grep -qx 'tag=' "$scratch/out-cut"
DEPLOY_TEST_APPS=demo/test/api expect ok deploy --stage test --branch release/v0.3
commit_on release/v0.2 "fix(ABC-2): late fix"
expect ok rc --branch release/v0.2 --dry-run
tag v0.2.1-rc origin/release/v0.2
expect ok sync --branch release/v0.2 --dry-run
expect ok sync --branch release/v0.3 --dry-run
expect_out fail "must be newer than release/v0.3" cut-release --version 0.2 --dry-run

echo; echo "=== 3. PR conventions"
expect ok conventions --head feat/ABC-3-login --base release/v0.2 --title "feat(ABC-3): add login"
expect fail conventions --head feature/login --base release/v0.2 --title "Add login"
expect fail conventions --head feat/ABC-3-login --base "$def" --title "feat(ABC-3): add login"
expect fail conventions --head feat/ABC-3-login --base release/v0.2 --title "feat(ABC-4): Add login"
expect ok conventions --head revert-12-feat/ABC-3-login --base release/v0.2 --title 'Revert "feat(ABC-3): add login"'
expect ok conventions --head release/v0.2 --base release/v0.3 --title "chore(sync): merge release/v0.2 into release/v0.3"
expect ok conventions --head release/v0.2 --base "$def" --title "chore(release): ship release/v0.2"
expect_out fail "release/v0.3 can merge only into $def or a newer line; release/v0.2 is older." conventions --head release/v0.3 --base release/v0.2 --title "chore(sync): merge release/v0.3 into release/v0.2"
expect ok conventions --head "$def" --base release/v0.2 --title "chore(sync): merge $def into release/v0.2"
expect_out fail "is not Conventional Commits" conventions --head "$def" --base release/v0.2 --title "merge"

echo; echo "=== 3b. merged feature branches are deleted; version lines are kept"
branch feat/ABC-3-login origin/release/v0.2
expect_out ok "would delete branch feat/ABC-3-login" cleanup --head feat/ABC-3-login --base release/v0.2 --dry-run
expect_out ok "→ delete branch feat/ABC-3-login" cleanup --head feat/ABC-3-login --base release/v0.2
expect_out ok "✓ feat/ABC-3-login is already gone" cleanup --head feat/ABC-3-login --base release/v0.2
expect_out ok "✓ release/v0.2 is a version line or the default branch; kept" cleanup --head release/v0.2 --base release/v0.3
expect_out ok "✓ $def is not a version line; nothing to clean" cleanup --head feat/ABC-3-login --base "$def"

echo; echo "=== 4. release day, with an untested commit first"
commit_on release/v0.2 "fix(ABC-5): untested"
merge_into_default release/v0.2
expect_out fail "differs from v0.2.1-rc" final --head release/v0.2 --dry-run
tag v0.2.2-rc origin/release/v0.2
expect_out ok "→ v0.2.2 (same code as v0.2.2-rc)" final --head release/v0.2 --dry-run
echo "  (release/v0.3 lacks $def's merge, so shipping opens the sync PR before the branch goes)"
expect_out ok "would open PR \"chore(sync): merge $def into release/v0.3\"" final --head release/v0.2 --dry-run
echo "  (GitHub down while shipping: the sync PR and the comments only warn, since the tag is out)"
GH_TOKEN=x GITHUB_API_URL=http://127.0.0.1:9 expect_out ok "warning: could not open the sync PR" final --head release/v0.2 --dry-run
tag v0.2.2 "origin/$def"
echo "  (a re-run once the tag exists does not fail and still suggests the sync)"
expect_out ok "already on" final --head release/v0.2 --dry-run
expect_out ok "(no GitHub token: skipping the check for the v0.2.2 release)" final --head release/v0.2 --dry-run
expect_out ok "would open PR \"chore(sync): merge $def into release/v0.3\"" final --head release/v0.2 --dry-run
echo "  (but a re-run that cannot check the tag's GitHub release fails: a missing release must show)"
GH_TOKEN=x GITHUB_API_URL=http://127.0.0.1:9 expect_out fail "GitHub API GET /releases/tags/v0.2.2" final --head release/v0.2 --dry-run
expect_out fail "already shipped as v0.2.2" rc --branch release/v0.2 --dry-run

echo; echo "=== 5. hotfix on v0.2"
expect ok cut-release --dry-run
expect_out ok "in prod: v0.2.2; the hotfix's next rc will be v0.2.3-hf-rc" cut-hotfix --dry-run
branch hotfix/v0.2 v0.2.2
expect_out fail "is older" conventions --head release/v0.3 --base hotfix/v0.2 --title "chore(sync): merge release/v0.3 into hotfix/v0.2"
expect ok conventions --head hotfix/v0.2 --base release/v0.3 --title "chore(sync): merge hotfix/v0.2 into release/v0.3"
expect_out ok "no new code on hotfix/v0.2, no rc" rc --branch hotfix/v0.2 --dry-run
commit_on hotfix/v0.2 "fix(ABC-6): prod bug"
expect_out ok "hotfix/v0.2 → v0.2.3-hf-rc (first rc)" rc --branch hotfix/v0.2 --dry-run
tag v0.2.3-hf-rc origin/hotfix/v0.2
expect ok sync --branch hotfix/v0.2 --dry-run
merge_into_default hotfix/v0.2
expect_out ok "→ v0.2.3-hf (same code as v0.2.3-hf-rc)" final --head hotfix/v0.2 --dry-run
expect_out ok "would open PR \"chore(sync): merge $def into release/v0.3\"" final --head hotfix/v0.2 --dry-run
expect_out ok "Closed because hotfix/v0.2 shipped as v0.2.3-hf; its changes reach release/v0.3 through the sync PR." final --head hotfix/v0.2 --dry-run
tag v0.2.3-hf "origin/$def"
echo "  (v0.2.3-hf is a final: prod runs it, the next hotfix starts from it, a re-run sees it shipped)"
expect_out ok "in prod: v0.2.3-hf; the hotfix's next rc will be v0.2.4-hf-rc" cut-hotfix --dry-run
expect_out ok "✓ v0.2.3-hf already on" final --head hotfix/v0.2 --dry-run
expect_out fail "is behind $def" conventions --head release/v0.3 --base "$def" --title "chore(release): ship release/v0.3"

echo; echo "=== 6. deploy gate"
expect_out ok "✓ v0.2.3-hf-rc can go to a test stage" deploy-check v0.2.3-hf-rc
expect_out fail "is not the last rc" deploy-check v0.2.3-hf-rc --prod
expect_out ok "✓ v0.2.3-hf can go to prod (same code as v0.2.3-hf-rc)" deploy-check v0.2.3-hf --prod
expect_out fail "\"release/v0.3\" is not a release tag (vX.Y.Z, vX.Y.Z-rc, vX.Y.Z-hf or vX.Y.Z-hf-rc); branches and other refs never deploy" deploy-check release/v0.3

echo; echo "=== 7. legacy rc tags (vX.Y.Z-rc.N) are still read; new ones take the next patch"
tag v0.3.0-rc.1 origin/release/v0.3
expect_out ok "is already v0.3.0-rc.1; nothing to do" rc --branch release/v0.3 --dry-run
commit_on release/v0.3 "feat(ABC-7): after the tag format change"
expect_out ok "release/v0.3 → v0.3.1-rc (last rc v0.3.0-rc.1)" rc --branch release/v0.3 --dry-run
expect_out ok "✓ v0.3.0-rc.1 can go to a test stage" deploy-check v0.3.0-rc.1
echo "  (release/v0.3 lacks the hotfix v0.2.3 until section 9 merges $def into it)"
expect_out fail "lacks what $def has" deploy-check v0.3.0-rc.1 --prod

echo; echo "=== 8. deploys to a test stage (against test/cubeship-mock.mjs)"
port=47123
node "$kit/test/cubeship-mock.mjs" "$port" "$scratch/work" &
mock=$!
trap 'kill $mock 2>/dev/null' EXIT
sleep 1
export CUBESHIP_URL="http://127.0.0.1:$port" CUBESHIP_TOKEN=test-key RELEASE_DEPLOY_POLL_MS=50
export RELEASE_HEALTH_POLL_MS=50 RELEASE_HEALTH_STABLE_S=1 RELEASE_HEALTH_WAIT_S=2
export DEPLOY_TEST_APPS="demo/test/api demo/test/web" DEPLOY_PROD_APPS="demo/prod/api,demo/prod/web"
tag v0.3.1-rc origin/release/v0.3
echo "  (hotfix/v0.2 still exists, so a deploy with no tag and no line to start from has two to pick)"
expect_out fail "2 lines are open" deploy --stage test --dry-run
echo "  (each deploy sets APP_VERSION to the tag; demo/test/web refuses the env write and still deploys)"
expect_out ok "demo/test/web: could not set APP_VERSION=v0.3.1-rc" deploy --stage test --branch release/v0.3
check "demo/test/api got APP_VERSION=v0.3.1-rc" grep -q '"APP_VERSION":"v0.3.1-rc"'   <(curl -s -H 'authorization: Bearer test-key' "http://127.0.0.1:$port/apps/demo/test/api/env")
expect ok deploy --stage test --branch release/v0.3
expect_out fail "(that is v0.3.1-rc)" deploy --stage prod v0.3.0-rc.1
expect_out fail "lacks what $def has" deploy-check v0.3.1-rc --prod

echo; echo "=== 8b. a deploy whose container does not stay up fails, though Cubeship says \"succeeded\""
expect ok   deploy --stage test v0.3.1-rc --apps demo/test/api
expect fail deploy --stage test v0.3.1-rc --apps demo/test/crash
echo "  (a re-run sees \"already runs\" and must still check the container)"
expect fail deploy --stage test v0.3.1-rc --apps demo/test/crash
expect fail deploy --stage test v0.3.1-rc --apps demo/test/dead
echo "  (RELEASE_HEALTH_STABLE_S=0 turns the check off)"
RELEASE_HEALTH_STABLE_S=0 expect ok deploy --stage test v0.3.1-rc --apps demo/test/dead

echo; echo "=== 8c. a newer deploy to test cancels the older builds still going in Cubeship"
# What a cancelled deploy-test job leaves behind: a deploy of an older tag, still building.
ship() { curl -sf -H 'authorization: Bearer test-key' -H 'content-type: application/json' "$@"; }
leftover() { # app tag
  ship -X PATCH -d "{\"source\":\"dockerfile\",\"repo\":\"x\",\"ref\":\"$2\"}" "$CUBESHIP_URL/apps/$1" >/dev/null
  ship -X POST "$CUBESHIP_URL/apps/$1/deploy" | sed -E 's/^\{"id":([0-9]+).*/\1/'
}
cancelled() { ship "$CUBESHIP_URL/apps/$1/deployments" | grep -qE "\"id\":$2,[^}]*\"cancelled\":true"; } # app id
api_old=$(leftover demo/test/api v0.3.0-rc.1); web_old=$(leftover demo/test/web v0.3.0-rc.1)
expect_out ok "would cancel deploy #$api_old of demo/test/api (v0.3.0-rc.1)" deploy --stage test v0.3.1-rc --dry-run
check "a dry run cancels nothing" not cancelled demo/test/api "$api_old"
out=$(node "$kit/release.mjs" deploy --stage test v0.3.1-rc 2>&1); code=$?; printf '%s\n' "$out"
check "the newer deploy goes through" [ "$code" -eq 0 ]
check "the older build of the first target is cancelled" cancelled demo/test/api "$api_old"
check "and the one of the last target" cancelled demo/test/web "$web_old"
check "both before the first target deploys" \
  [ "$(grep -nF "cancel deploy #$web_old" <<<"$out" | cut -d: -f1)" -lt "$(grep -nF "set demo/test/api to" <<<"$out" | cut -d: -f1)" ]
echo "  (a deploy of the same tag is not older: it is waited for)"
same=$(leftover demo/test/api v0.3.0-rc.1)
expect_out ok "demo/test/api is already deploying v0.3.0-rc.1 (deploy #$same)" deploy --stage test v0.3.0-rc.1 --apps demo/test/api
check "and not cancelled" not cancelled demo/test/api "$same"
echo "  (past the build, a pre-deploy command, e.g. a migration, or the swap may be running: never cut)"
for app in predeploy swapping; do
  late=$(leftover demo/test/$app v0.3.0-rc.1)
  expect_out ok "deploy #$late of demo/test/$app (v0.3.0-rc.1) is past its build ($app)" deploy --stage test v0.3.1-rc --apps demo/test/$app
  check "the $app one ends by itself" not cancelled demo/test/$app "$late"
done
echo "  (Cubeship refuses the cancel: a warning, and the deploy goes on behind the older one)"
kept=$(leftover demo/test/nocancel v0.3.0-rc.1)
expect_out ok "could not cancel deploy #$kept of demo/test/nocancel" deploy --stage test v0.3.1-rc --apps demo/test/nocancel
expect_out fail "no app demo/test/ghost" deploy --stage test v0.3.1-rc --apps demo/test/ghost

echo; echo "=== 9. release day: prod gets the last rc first, the merge only tags it"
git checkout --quiet -B release/v0.3 origin/release/v0.3
git merge --quiet --no-ff -X ours "origin/$def" -m "Merge $def into release/v0.3"
git push --quiet origin release/v0.3; echo "  [fixture] merged $def into release/v0.3"
tag v0.3.2-rc origin/release/v0.3
expect ok deploy --stage test --branch release/v0.3
merge_into_default release/v0.3
expect_out fail "prod does not run v0.3.2-rc" final --head release/v0.3 --dry-run
echo "  (a prod deploy never cancels what prod is doing: it waits for it)"
prod_old=$(leftover demo/prod/api v0.3.0-rc.1)
expect ok deploy --stage prod --branch release/v0.3
check "the older prod deploy was not cancelled" not cancelled demo/prod/api "$prod_old"
expect_out ok "✓ prod runs v0.3.2-rc" final --head release/v0.3 --dry-run
kill $mock 2>/dev/null
unset CUBESHIP_URL CUBESHIP_TOKEN DEPLOY_TEST_APPS DEPLOY_PROD_APPS RELEASE_DEPLOY_POLL_MS
unset RELEASE_HEALTH_POLL_MS RELEASE_HEALTH_STABLE_S RELEASE_HEALTH_WAIT_S

echo; echo "=== 10. final state"
expect_out ok "in prod:        v0.2.3-hf" status

echo; echo "=== 11. B3: a stale local tag does not break the fetch; git errors read as git's"
fresh b3
branch release/v0.1 "origin/$def"; commit_on release/v0.1 "feat(ABC-1): one"; tag v0.1.0-rc origin/release/v0.1
c=$(git rev-parse 'v0.1.0-rc^{commit}'); git tag -d v0.1.0-rc >/dev/null; git tag v0.1.0-rc "$c"
expect ok status
git remote set-url origin "$scratch/nowhere.git"
expect_out fail "git fetch origin --tags --prune --force failed: fatal:" status

echo; echo "=== 12. B2: prod refuses an rc that lacks what the default branch has"
fresh b2
branch release/v0.1 "origin/$def"; commit_on release/v0.1 "feat(ABC-1): one"; tag v0.1.0-rc origin/release/v0.1
merge_into_default release/v0.1; tag v0.1.0 "origin/$def"
branch release/v0.2 "origin/$def"; commit_on release/v0.2 "feat(ABC-2): two"; tag v0.2.0-rc origin/release/v0.2
branch hotfix/v0.1 v0.1.0; commit_on hotfix/v0.1 "fix(ABC-3): prod bug"; tag v0.1.1-hf-rc origin/hotfix/v0.1
expect ok deploy-check v0.1.1-hf-rc --prod
merge_into_default hotfix/v0.1; tag v0.1.1-hf "origin/$def"
expect_out fail "v0.2.0-rc lacks what $def has" deploy-check v0.2.0-rc --prod
expect_out fail "prod v0.1.1-hf): prod would lose it. Merge the open sync PR (or $def) into release/v0.2" deploy-check v0.2.0-rc --prod
expect ok deploy-check v0.2.0-rc
git checkout --quiet -B release/v0.2 origin/release/v0.2
git merge --quiet --no-ff -X ours "origin/$def" -m "Merge $def into release/v0.2"; git push --quiet origin release/v0.2
tag v0.2.1-rc origin/release/v0.2
expect ok deploy-check v0.2.1-rc --prod
expect_out ok "✓ v0.1.1-hf can go to prod (same code as v0.1.1-hf-rc)" deploy-check v0.1.1-hf --prod

echo; echo "=== 13. B1: a deploy without a tag takes the line or tag the run starts from"
fresh b1
branch release/v0.1 "origin/$def"; commit_on release/v0.1 "feat(ABC-1): one"; tag v0.1.0-rc origin/release/v0.1
merge_into_default release/v0.1; tag v0.1.0 "origin/$def"; git push --quiet origin --delete release/v0.1
branch release/v0.2 "origin/$def"; commit_on release/v0.2 "feat(ABC-2): two"; tag v0.2.0-rc origin/release/v0.2
export DEPLOY_PROD_APPS=demo/prod/api DEPLOY_TEST_APPS=demo/test/api
expect_out ok "deploying v0.2.0-rc to prod" deploy --stage prod --dry-run
branch hotfix/v0.1 v0.1.0; commit_on hotfix/v0.1 "fix(ABC-3): prod bug"; tag v0.1.1-hf-rc origin/hotfix/v0.1
GITHUB_REF_TYPE=branch GITHUB_REF_NAME=hotfix/v0.1 expect_out ok "deploying v0.1.1-hf-rc to prod" deploy --stage prod --dry-run
GITHUB_REF_TYPE=tag GITHUB_REF_NAME=v0.2.0-rc expect_out ok "deploying v0.2.0-rc to test" deploy --stage test --dry-run
GITHUB_REF_TYPE=branch GITHUB_REF_NAME="$def" expect_out fail "2 lines are open (hotfix/v0.1: v0.1.1-hf-rc, release/v0.2: v0.2.0-rc)" deploy --stage prod --dry-run
unset DEPLOY_PROD_APPS DEPLOY_TEST_APPS

echo; echo "=== 14. B4: cutting a release does not take the rc of the line it is cut from"
fresh b4
branch release/v0.1 "origin/$def"; commit_on release/v0.1 "feat(ABC-1): one"
expect_out fail "release/v0.1's head" cut-release --dry-run
tag v0.1.0-rc origin/release/v0.1
expect ok cut-release --dry-run
commit_on release/v0.1 "fix(ABC-2): late"
branch release/v0.2 origin/release/v0.1
tag v0.2.0-rc origin/release/v0.2
expect_out ok "release/v0.1 → v0.1.1-rc" rc --branch release/v0.1 --dry-run

echo; echo "=== 14a. a push whose rc job runs after a newer push's takes no rc"
fresh late
branch release/v0.1 "origin/$def"
commit_on release/v0.1 "feat(ABC-1): one"; tag v0.1.0-rc origin/release/v0.1
commit_on release/v0.1 "feat(ABC-2): two"; two=$(git rev-parse HEAD)
commit_on release/v0.1 "feat(ABC-3): three"; tag v0.1.1-rc origin/release/v0.1
echo "  (two's run was cancelled while it waited, then re-run: v0.1.1-rc already has it)"
GITHUB_OUTPUT="$scratch/out-late" expect_out ok "is already in v0.1.1-rc" rc --branch release/v0.1 --sha "$two" --dry-run
check "the rc step outputs an empty tag=, so nothing deploys" grep -qx 'tag=' "$scratch/out-late"
expect_out ok "is already v0.1.1-rc; nothing to do" rc --branch release/v0.1 --dry-run
commit_on release/v0.1 "feat(ABC-4): four"
expect_out ok "release/v0.1 → v0.1.2-rc (last rc v0.1.1-rc)" rc --branch release/v0.1 --dry-run
echo "  (a shipped hotfix, then a new one on the same line: the old push is in the final)"
merge_into_default release/v0.1; tag v0.1.2-rc origin/release/v0.1; tag v0.1.2 "origin/$def"
branch hotfix/v0.1 v0.1.2; commit_on hotfix/v0.1 "fix(ABC-5): five"; five=$(git rev-parse HEAD)
commit_on hotfix/v0.1 "fix(ABC-6): six"; tag v0.1.3-hf-rc origin/hotfix/v0.1
merge_into_default hotfix/v0.1; tag v0.1.3-hf "origin/$def"
expect_out ok "is already in v0.1.3-hf" rc --branch hotfix/v0.1 --sha "$five" --dry-run
commit_on hotfix/v0.1 "fix(ABC-7): seven"
expect_out ok "hotfix/v0.1 → v0.1.4-hf-rc" rc --branch hotfix/v0.1 --dry-run

echo; echo "=== 14b. B6 for real (against test/github-mock.mjs): the sync PR, the comments, a refused PR"
fresh b6
mkdir "$scratch/ghmock"
node "$kit/test/github-mock.mjs" 47125 "$scratch/ghmock" &
ghmock=$!
trap 'kill $mock $ghmock 2>/dev/null' EXIT
sleep 1
export GITHUB_API_URL=http://127.0.0.1:47125 GH_TOKEN=test-token
branch release/v0.1 "origin/$def"; commit_on release/v0.1 "feat(ABC-1): one"; tag v0.1.0-rc origin/release/v0.1
merge_into_default release/v0.1; tag v0.1.0 "origin/$def"; git push --quiet origin --delete release/v0.1
branch release/v0.2 "origin/$def"; commit_on release/v0.2 "feat(ABC-2): two"; tag v0.2.0-rc origin/release/v0.2
branch hotfix/v0.1 v0.1.0; commit_on hotfix/v0.1 "fix(ABC-3): prod bug"; tag v0.1.1-hf-rc origin/hotfix/v0.1
echo "  (the hotfix's own sync PR, which GitHub closes once shipping deletes hotfix/v0.1)"
expect_out ok "✓ opened #1" sync --branch hotfix/v0.1
merge_into_default hotfix/v0.1
echo "$def" > "$scratch/ghmock/refuse-pulls-from"
echo "  (GitHub refuses the sync PR from $def: the final still ships, warns, and its comment says no PR exists)"
expect_out ok "warning: could not open the sync PR from $def into release/v0.2" final --head hotfix/v0.1
check "the final tag is out" git ls-remote --quiet --exit-code --tags origin refs/tags/v0.1.1-hf
check "it has a GitHub release, not a prerelease (so it is marked latest)" grep -qx "release v0.1.1-hf" "$scratch/ghmock/log"
check "the shipped branch is gone" not git ls-remote --quiet --exit-code --heads origin hotfix/v0.1
check "the comment on #1 says the sync into release/v0.2 is still to do" grep -qF \
  "comment #1: Closed because hotfix/v0.1 shipped as v0.1.1-hf; its changes are in $def but no sync PR into release/v0.2 could be opened: open one (merge $def into release/v0.2)." "$scratch/ghmock/log"
rm "$scratch/ghmock/refuse-pulls-from"
echo "  (a re-run once GitHub allows it opens the sync PR and points #1 at it)"
expect_out ok "✓ opened #2" final --head hotfix/v0.1
check "the comment on #1 points at #2" grep -qF \
  "comment #1: Closed because hotfix/v0.1 shipped as v0.1.1-hf; its changes reach release/v0.2 through #2." "$scratch/ghmock/log"
kill $ghmock 2>/dev/null

echo; echo "=== 14c. a re-run creates the GitHub release that a failed run left missing"
fresh rel
mkdir "$scratch/ghmock-rel"
node "$kit/test/github-mock.mjs" 47126 "$scratch/ghmock-rel" &
ghmock=$!
sleep 1
export GITHUB_API_URL=http://127.0.0.1:47126 GH_TOKEN=test-token
branch release/v0.1 "origin/$def"; commit_on release/v0.1 "feat(ABC-1): one"
touch "$scratch/ghmock-rel/fail-next-release"
echo "  (the rc job pushes the tag, then GitHub fails to create its prerelease)"
expect_out fail "GitHub API POST /releases: 500" rc --branch release/v0.1
check "the rc tag is out" git ls-remote --quiet --exit-code --tags origin refs/tags/v0.1.0-rc
check "it has no prerelease" not grep -q "^release v0.1.0-rc" "$scratch/ghmock-rel/log"
expect_out ok "create GitHub prerelease v0.1.0-rc" rc --branch release/v0.1
check "the re-run created the prerelease" grep -qx "release v0.1.0-rc (prerelease)" "$scratch/ghmock-rel/log"
expect_out ok "release v0.1.0-rc already exists" rc --branch release/v0.1
merge_into_default release/v0.1
touch "$scratch/ghmock-rel/fail-next-release"
echo "  (the final job pushes the tag, then GitHub fails to create its release)"
expect_out fail "GitHub API POST /releases: 500" final --head release/v0.1
check "the final tag is out" git ls-remote --quiet --exit-code --tags origin refs/tags/v0.1.0
check "it has no release" not grep -qx "release v0.1.0" "$scratch/ghmock-rel/log"
expect_out ok "would create GitHub release v0.1.0" final --head release/v0.1 --dry-run
expect_out ok "→ create GitHub release v0.1.0" final --head release/v0.1
check "the re-run created the release" grep -qx "release v0.1.0" "$scratch/ghmock-rel/log"
check "and then deleted the shipped branch" not git ls-remote --quiet --exit-code --heads origin release/v0.1
expect_out ok "release v0.1.0 already exists" final --head release/v0.1
kill $ghmock 2>/dev/null
export GH_TOKEN=; unset GITHUB_API_URL

echo; echo "=== 15. legacy and manual tags; a hotfix that switches to -hf mid-way"
fresh legacy
branch release/v0.1 "origin/$def"; commit_on release/v0.1 "feat(ABC-1): one"; tag v0.1.0-rc.1 origin/release/v0.1
merge_into_default release/v0.1
echo "  (a legacy vX.Y.Z-rc.N ships as vX.Y.Z)"
expect_out ok "→ v0.1.0 (same code as v0.1.0-rc.1)" final --head release/v0.1 --dry-run
tag v0.1.0 "origin/$def"
echo "  (a hotfix rc from before -hf, and a manual tag that is not a release tag)"
branch hotfix/v0.1 v0.1.0; commit_on hotfix/v0.1 "fix(ABC-2): old style"; tag v0.1.1-rc origin/hotfix/v0.1
git tag v1.0 "origin/$def"; git push --quiet origin refs/tags/v1.0
expect_out ok "in prod:        v0.1.0" status
expect_out ok "tags:           v0.1.0-rc.1, v0.1.0, v0.1.1-rc" status
expect_out ok "hotfix/v0.1: open, last rc v0.1.1-rc, next rc v0.1.2-hf-rc" status
expect_out ok "release/v0.2 branches from $def" cut-release --dry-run
expect_out ok "✓ v0.1.0 can go to prod (same code as v0.1.0-rc.1)" deploy-check v0.1.0 --prod
commit_on hotfix/v0.1 "fix(ABC-3): new style"
expect_out ok "in prod: v0.1.0; the hotfix's next rc will be v0.1.2-hf-rc" cut-hotfix --dry-run
expect_out ok "hotfix/v0.1 → v0.1.2-hf-rc (last rc v0.1.1-rc)" rc --branch hotfix/v0.1 --dry-run
tag v0.1.2-hf-rc origin/hotfix/v0.1
merge_into_default hotfix/v0.1
echo "  (the final follows the last rc's name)"
expect_out ok "→ v0.1.2-hf (same code as v0.1.2-hf-rc)" final --head hotfix/v0.1 --dry-run
tag v0.1.2-hf "origin/$def"
expect_out ok "in prod:        v0.1.2-hf" status
expect_out ok "✓ v0.1.2-hf can go to prod (same code as v0.1.2-hf-rc)" deploy-check v0.1.2-hf --prod

echo; echo "=== 16. failures open one issue per job and line; a recovery closes it"
cd "$scratch/work" || die "cannot enter $scratch/work" # the main story, where release/v0.2 shipped
GITHUB_OUTPUT="$scratch/out-err" expect fail rc --branch release/v0.2 --dry-run --no-fetch
check "the error is a step output, on one line" grep -q '^error=release/v0.2 already shipped' "$scratch/out-err"
mkdir "$scratch/ghmock-iss"
node "$kit/test/github-mock.mjs" 47127 "$scratch/ghmock-iss" &
ghmock=$!
trap 'kill $mock $ghmock 2>/dev/null' EXIT
sleep 1
export GITHUB_API_URL=http://127.0.0.1:47127 GH_TOKEN=test-token
issues="$scratch/ghmock-iss/log"
expect_out ok 'would open issue "Release automation failing: final on release/v0.3"' \
  report --job final --line release/v0.3 --result failure --run-url https://x/runs/0 --error "boom" --dry-run
check "a dry run opens nothing" not grep -q '^issue' "$issues"
expect_out ok "opened issue #1" \
  report --job final --line release/v0.3 --result failure --run-url https://x/runs/1 --error "prod does not run v0.3.2-rc"
check "one issue, titled by job and line, labelled release-kit" \
  grep -qx "issue #1 \[release-kit\]: Release automation failing: final on release/v0.3" "$issues"
check "its body has the run" grep -qF "https://x/runs/1" "$issues"
check "its body has the error" grep -qF "prod does not run v0.3.2-rc" "$issues"
check "its body points to RELEASING.md" grep -qF "RELEASING.md#when-the-automation-refuses" "$issues"
expect_out ok 'would comment on issue #1' \
  report --job final --line release/v0.3 --result failure --run-url https://x/runs/2 --error "again" --dry-run
expect_out ok "commented on issue #1" \
  report --job final --line release/v0.3 --result failure --run-url https://x/runs/2 --error "again"
check "the same failure comments, it opens no second issue" not grep -q '^issue #2' "$issues"
check "the comment has the new run" grep -qF "https://x/runs/2" "$issues"
expect_out ok "no open issue for rc on release/v0.3" \
  report --job rc --line release/v0.3 --result success --run-url https://x/runs/3
expect_out ok "no open issue for final on release/v0.4" \
  report --job final --line release/v0.4 --result success --run-url https://x/runs/3
expect_out ok "nothing to report: final was skipped" \
  report --job final --line release/v0.3 --result skipped --run-url https://x/runs/3
echo "  (on a push, final and cleanup are skipped and have no line)"
expect_out ok "nothing to report: cleanup was skipped" \
  report --job cleanup --line "" --result skipped --run-url https://x/runs/3 --error ""
check "a success on another job or line closes nothing" not grep -q '^closed' "$issues"
expect_out ok 'would close issue #1' \
  report --job final --line release/v0.3 --result success --run-url https://x/runs/4 --dry-run
expect_out ok "closed issue #1" \
  report --job final --line release/v0.3 --result success --run-url https://x/runs/4
check "it says what fixed it" grep -qx "comment #1: Fixed by https://x/runs/4" "$issues"
check "it is closed" grep -qx "closed #1" "$issues"
expect_out ok "opened issue #2" \
  report --job final --line release/v0.3 --result failure --run-url https://x/runs/5 --error "once more"
echo "  (GitHub dropped the label: the next failure still finds the issue, by its title)"
touch "$scratch/ghmock-iss/drop-labels"
expect_out ok "opened issue #3" \
  report --job deploy-test --line release/v0.5 --result failure --run-url https://x/runs/6 --error "no token"
check "GitHub dropped its label" \
  grep -qx "issue #3 \[\]: Release automation failing: deploy-test on release/v0.5" "$issues"
expect_out ok "commented on issue #3" \
  report --job deploy-test --line release/v0.5 --result failure --run-url https://x/runs/7 --error "no token"
check "the same failure opens no second issue, label or not" not grep -q '^issue #4' "$issues"
echo "  (duplicates an older kit opened: a failure comments on the oldest, a success closes them all)"
for n in 4 5; do
  node -e 'fetch(process.argv[1], { method: "POST", headers: { authorization: "Bearer test-token" },
    body: JSON.stringify({ title: process.argv[2], body: "older kit" }) }).then((r) => process.exit(r.ok ? 0 : 1))' \
    "$GITHUB_API_URL/repos/o/r/issues" "Release automation failing: deploy-test on release/v0.5"
  check "[fixture] duplicate issue #$n" grep -qx "issue #$n \[\]: Release automation failing: deploy-test on release/v0.5" "$issues"
done
expect_out ok "commented on issue #3" \
  report --job deploy-test --line release/v0.5 --result failure --run-url https://x/runs/8 --error "again"
expect_out ok 'would close issue #5' \
  report --job deploy-test --line release/v0.5 --result success --run-url https://x/runs/9 --dry-run
expect ok report --job deploy-test --line release/v0.5 --result success --run-url https://x/runs/9
for n in 3 4 5; do check "a success closes issue #$n" grep -qx "closed #$n" "$issues"; done
check "and leaves the other job's issue open" not grep -qx "closed #2" "$issues"
rm "$scratch/ghmock-iss/drop-labels"
kill $ghmock 2>/dev/null
export GH_TOKEN=; unset GITHUB_API_URL
echo "  (no token: a dry run cannot look for an open issue)"
expect_out ok 'would open issue "Release automation failing: rc on hotfix/v0.2"' \
  report --job rc --line hotfix/v0.2 --result failure --run-url u --dry-run
GH_TOKEN=test-token GITHUB_API_URL=http://127.0.0.1:9 expect_out ok "warning: could not report" \
  report --job rc --line hotfix/v0.2 --result failure --run-url u --error "boom"
expect_out fail "--job must be rc, deploy-test, final or cleanup" \
  report --job deploy --line release/v0.3 --result failure --run-url u

echo; echo "=== 17. tags only: no deploy variable, nothing deploys, final does not look at prod"
fresh tagsonly
branch release/v0.1 "origin/$def"; commit_on release/v0.1 "feat(ABC-1): first"; tag v0.1.0-rc origin/release/v0.1
expect_out ok "no test apps (DEPLOY_TEST_APPS is empty); nothing to deploy" deploy --stage test --branch release/v0.1
expect_out ok "no prod apps (DEPLOY_PROD_APPS is empty); nothing to deploy" deploy --stage prod --branch release/v0.1
merge_into_default release/v0.1
out=$(node "$kit/release.mjs" final --head release/v0.1 --dry-run 2>&1); printf '%s\n' "$out"
check "final tags the rc" grep -qF "→ v0.1.0 (same code as v0.1.0-rc)" <<<"$out"
check "final does not look at prod" not grep -qE "prod runs|prod does not run|deploy credentials" <<<"$out"

echo; echo "=== 18. the cubeship adapter reads DEPLOY_URL and DEPLOY_TOKEN; adapter selection"
fresh cubenames
branch release/v0.1 "origin/$def"; commit_on release/v0.1 "feat(ABC-1): first"; tag v0.1.0-rc origin/release/v0.1
node "$kit/test/cubeship-mock.mjs" 47128 "$scratch/cubenames/work" &
cubemock=$!
trap 'kill $mock $ghmock $cubemock 2>/dev/null' EXIT
sleep 1
export RELEASE_DEPLOY_POLL_MS=50 RELEASE_HEALTH_POLL_MS=50 RELEASE_HEALTH_STABLE_S=1 RELEASE_HEALTH_WAIT_S=2
export DEPLOY_TEST_APPS=demo/test/api
DEPLOY_URL=http://127.0.0.1:47128 DEPLOY_TOKEN=test-key expect_out ok "✓ demo/test/api runs v0.1.0-rc" deploy --stage test --branch release/v0.1
DEPLOY_ADAPTER=cubeship DEPLOY_URL=http://127.0.0.1:47128 DEPLOY_TOKEN=test-key expect ok deploy --stage test --branch release/v0.1
DEPLOY_ADAPTER=foo expect_out fail 'DEPLOY_ADAPTER must be one of: cubeship' deploy --stage test --branch release/v0.1
expect_out fail "no deploy adapter is configured: set DEPLOY_COMMAND" deploy --stage test --branch release/v0.1
DEPLOY_ADAPTER=cubeship expect_out fail "the cubeship deploy adapter needs DEPLOY_URL and DEPLOY_TOKEN" deploy --stage test --branch release/v0.1
echo "  (half a Cubeship setup: the error names what is missing, never \"no deploy adapter\")"
out=$(DEPLOY_URL=http://127.0.0.1:47128 node "$kit/release.mjs" deploy --stage test --branch release/v0.1 2>&1); printf '%s\n' "$out"
check "DEPLOY_URL without a token: it asks for the DEPLOY_TOKEN secret" \
  grep -qF "the cubeship deploy adapter needs the DEPLOY_TOKEN secret" <<<"$out"
check "and says a token kept as CUBESHIP_TOKEN is not passed" grep -qF "CUBESHIP_TOKEN" <<<"$out"
check "not that no adapter is configured" not grep -qF "no deploy adapter is configured" <<<"$out"
CUBESHIP_URL=http://127.0.0.1:47128 expect_out fail "the cubeship deploy adapter needs the DEPLOY_TOKEN secret" \
  deploy --stage test --branch release/v0.1
out=$(DEPLOY_TOKEN=test-key node "$kit/release.mjs" deploy --stage test --branch release/v0.1 2>&1); printf '%s\n' "$out"
check "a token without DEPLOY_URL: it asks for DEPLOY_URL only" grep -qE "needs DEPLOY_URL$" <<<"$out"
expect_out ok "would deploy v0.1.0-rc to demo/test/api" deploy --stage test --branch release/v0.1 --dry-run
# release.mjs alone (no adapters/): the commands that do not deploy work, a deploy says what is missing
cp "$kit/release.mjs" "$scratch/alone.mjs"
check "status works from release.mjs alone" node "$scratch/alone.mjs" status
check "deploy-check works from release.mjs alone" node "$scratch/alone.mjs" deploy-check v0.1.0-rc
out=$(DEPLOY_URL=http://127.0.0.1:47128 DEPLOY_TOKEN=test-key node "$scratch/alone.mjs" deploy --stage test --branch release/v0.1 2>&1)
check "a deploy from release.mjs alone says the adapter is missing" grep -qF "is not beside release.mjs" <<<"$out"
kill $cubemock 2>/dev/null
unset DEPLOY_TEST_APPS RELEASE_DEPLOY_POLL_MS RELEASE_HEALTH_POLL_MS RELEASE_HEALTH_STABLE_S RELEASE_HEALTH_WAIT_S

echo; echo "=== 19. the command adapter: the project's own script deploys and says what runs"
fresh cmdadapter
branch release/v0.1 "origin/$def"; commit_on release/v0.1 "feat(ABC-1): first"; tag v0.1.0-rc origin/release/v0.1
export DEPLOY_COMMAND="bash $kit/test/deploy-command.sh" DEPLOY_STATE="$scratch/cmd-state"; mkdir "$DEPLOY_STATE"
rc_sha=$(git rev-parse 'v0.1.0-rc^{commit}')
DEPLOY_TEST_APPS="web api" expect_out ok "✓ api runs v0.1.0-rc" deploy --stage test --branch release/v0.1
check "both targets, in order, with tag and commit" \
  [ "$(tr '\n' ';' < "$DEPLOY_STATE/log")" = "test web v0.1.0-rc $rc_sha;test api v0.1.0-rc $rc_sha;" ]
DEPLOY_TEST_APPS="bad api2" expect_out fail "bad: the deploy command exited with 1" deploy --stage test v0.1.0-rc
check "the target after a failure is not deployed" [ ! -e "$DEPLOY_STATE/test-api2" ]
DEPLOY_TEST_APPS=web2 expect_out ok "would run: bash $kit/test/deploy-command.sh deploy test web2 v0.1.0-rc" deploy --stage test v0.1.0-rc --dry-run
check "a dry run deploys nothing" [ ! -e "$DEPLOY_STATE/test-web2" ]
RELEASE_DEPLOY_TIMEOUT_MS=300 DEPLOY_TEST_APPS=slow expect_out fail "slow: the deploy command is still running after" deploy --stage test v0.1.0-rc
DEPLOY_ADAPTER=cubeship DEPLOY_TEST_APPS=web expect_out fail "the cubeship deploy adapter needs" deploy --stage test v0.1.0-rc
merge_into_default release/v0.1
DEPLOY_PROD_APPS=web expect_out fail "prod does not run v0.1.0-rc: web (none)" final --head release/v0.1 --dry-run
DEPLOY_PROD_APPS="web sha" expect ok deploy --stage prod v0.1.0-rc
DEPLOY_PROD_APPS="web sha" expect_out ok "✓ prod runs v0.1.0-rc: web, sha" final --head release/v0.1 --dry-run
out=$(DEPLOY_PROD_APPS=mute node "$kit/release.mjs" final --head release/v0.1 --dry-run 2>&1); printf '%s\n' "$out"
check "an empty answer warns" grep -qF "mute: the deploy command does not say what it runs" <<<"$out"
check "and the final still tags" grep -qF "→ v0.1.0 (same code as v0.1.0-rc)" <<<"$out"
DEPLOY_PROD_APPS=boom expect_out fail "boom: the deploy command exited with 3" final --head release/v0.1 --dry-run
unset DEPLOY_COMMAND DEPLOY_STATE

echo; echo "=== 20. callers: no deploy button in Release, a Deploy workflow of its own"
rel="$kit/workflows/release.yml"; dep="$kit/workflows/deploy.yml"; kitrel="$kit/.github/workflows/release.yml"
check "the release caller offers only the cuts" grep -qF "options: [cut-release, cut-hotfix]" "$rel"
check "the release caller has no stage or tag input" not grep -qE "inputs\.(stage|tag)" "$rel"
check "the deploy caller runs the kit's deploy" grep -qE "^      command: deploy$" "$dep"
check "the deploy caller is a manual workflow only" not grep -qE "^  (push|pull_request):" "$dep"
for f in "$rel" "$dep"; do
  check "$(basename "$f") falls back to CUBESHIP_URL" grep -qxF '      deploy_url: ${{ vars.DEPLOY_URL || vars.CUBESHIP_URL }}' "$f"
  check "$(basename "$f") falls back to the CUBESHIP_TOKEN secret" \
    grep -qxF '      deploy_token: ${{ secrets.DEPLOY_TOKEN || secrets.CUBESHIP_TOKEN }}' "$f"
  stray=$(grep -i cubeship "$f" | grep -vE '^#|vars\.DEPLOY_URL \|\| vars\.CUBESHIP_URL|secrets\.DEPLOY_TOKEN \|\| secrets\.CUBESHIP_TOKEN')
  check "$(basename "$f") names Cubeship only there and in its header" [ -z "$stray" ]
done
check "pr-checks.yml names no Cubeship" not grep -qi cubeship "$kit/workflows/pr-checks.yml"
for f in "$rel" "$dep"; do
  for key in $(sed -n '/^    with:/,/^    secrets:/p' "$f" | grep -oE '^      [a-z_]+' | tr -d ' '); do
    check "$(basename "$f") passes $key, which the kit declares" grep -qE "^      $key:$" "$kitrel"
  done
  for key in $(sed -n '/^    secrets:/,$p' "$f" | grep -oE '^      [a-z_]+' | tr -d ' '); do
    check "$(basename "$f") passes the secret $key, which the kit declares" grep -qE "^      $key:$" "$kitrel"
  done
done
for name in DEPLOY_ADAPTER DEPLOY_COMMAND DEPLOY_URL DEPLOY_TOKEN CUBESHIP_URL CUBESHIP_TOKEN; do
  check "the kit's workflow sets $name" grep -qE "^  $name: " "$kitrel"
done
echo "  (the deploy to test: a newer rc of the line cancels the older one; other lines wait)"
deptest="$kit/.github/workflows/deploy-test.yml"
job_of() { sed -n "/^  $1:\$/,/^  [a-z]/p" "$2"; } # job file
check "a line's test deploys share a queue of their own" \
  grep -qF 'group: release-deploy-test-${{ github.ref_name }}' <(job_of deploy-test "$kitrel")
check "where a newer one cancels, unless the project's own script deploys" grep -qF \
  "cancel-in-progress: \${{ inputs.deploy_adapter == 'cubeship' || (inputs.deploy_adapter == '' && inputs.deploy_command == '') }}" \
  <(job_of deploy-test "$kitrel")
check "the test stage has one queue for all lines" grep -qx '      group: release-deploy-test' "$deptest"
check "which cancels nothing" grep -qx '      cancel-in-progress: false' "$deptest"
check "and drops nothing that waits" grep -qx '      queue: max' "$deptest"
for job in rc final deploy cut; do
  check "$job is never cancelled by a newer run" grep -qx '      cancel-in-progress: false' <(job_of $job "$kitrel")
done
for key in $(job_of deploy-test "$kitrel" | sed -n '/^    with:/,$p' | grep -oE '^      [a-z_]+' | tr -d ' '); do
  check "release.yml passes $key, which deploy-test.yml declares" grep -qE "^      $key:$" "$deptest"
done
for name in DEPLOY_ADAPTER DEPLOY_COMMAND DEPLOY_URL DEPLOY_TOKEN CUBESHIP_URL CUBESHIP_TOKEN DEPLOY_TEST_APPS \
  RELEASE_HEALTH_STABLE_S RELEASE_HEALTH_WAIT_S; do
  check "deploy-test.yml sets $name" grep -qE "^  $name: " "$deptest"
done
for f in "$kit"/.github/workflows/*.yml; do
  check "every job of $(basename "$f") has a time limit" \
    [ "$(grep -c '^    runs-on:' "$f")" -eq "$(grep -c '^    timeout-minutes:' "$f")" ]
done
# The manual deploy (Actions → Deploy, prod and rollback) reads DEPLOY_RUNS_ON first: it must not wait for
# a PC that is off. Every other job runs on RUNS_ON.
deploy_runs_on="    runs-on: \${{ vars.DEPLOY_RUNS_ON || vars.RUNS_ON || 'ubuntu-latest' }}"
for f in release pr-checks deploy-test ci-scope; do
  check "every job of $f.yml but the manual deploy runs on vars.RUNS_ON, else ubuntu-latest" \
    not grep -vqxF -e "    runs-on: \${{ vars.RUNS_ON || 'ubuntu-latest' }}" -e "$deploy_runs_on" <(grep '^    runs-on:' "$kit/.github/workflows/$f.yml")
done
check "the manual deploy job of release.yml runs on vars.DEPLOY_RUNS_ON, else vars.RUNS_ON" \
  grep -qxF "$deploy_runs_on" <(awk '/^  deploy:$/{d=1;next} /^  [a-z-]+:$/{d=0} d' "$kit/.github/workflows/release.yml")
check "only the manual deploy job reads vars.DEPLOY_RUNS_ON" \
  [ "$(cat "$kit"/.github/workflows/*.yml | grep -cxF "$deploy_runs_on")" -eq 1 ]
for f in test kit-release; do
  check "the kit's own $f.yml stays on GitHub's machine (the kit is public)" \
    not grep -vqxF '    runs-on: ubuntu-latest' <(grep '^    runs-on:' "$kit/.github/workflows/$f.yml")
done
check "the README gives the one-line install" \
  grep -qF "raw.githubusercontent.com/Kaina-Ribeiro/release-kit/v1/install.sh" "$kit/README.md"
check "RELEASING.md sends deploys to Actions → Deploy" not grep -qF 'Actions → Release → `deploy`' "$kit/RELEASING.md"

echo; echo "=== 21. TICKET_PATTERN=none: branches and titles without a ticket"
cd "$scratch/work" || die "cannot enter $scratch/work"
TICKET_PATTERN=none expect ok conventions --head feat/login --base release/v0.4 --title "feat: add login" --no-fetch
TICKET_PATTERN=none expect ok conventions --head feat/login --base release/v0.4 --title "feat(auth): add login" --no-fetch
TICKET_PATTERN=NONE expect ok conventions --head fix/two-words --base release/v0.4 --title "fix!: drop it" --no-fetch
TICKET_PATTERN=none expect ok conventions --head feat/ABC-12-login --base release/v0.4 --title "feat(ABC-12): add login" --no-fetch
TICKET_PATTERN=none expect_out fail 'must start lowercase' conventions --head feat/login --base release/v0.4 --title "feat: Add login" --no-fetch
TICKET_PATTERN=none expect_out fail 'must be <type>/short-name, e.g. feat/login' conventions --head login --base release/v0.4 --title "feat: add login" --no-fetch
TICKET_PATTERN=none expect_out fail 'must be type: summary, e.g. feat: add login' conventions --head feat/login --base release/v0.4 --title "add login" --no-fetch
expect_out fail 'must be <type>/<TICKET>-short-name' conventions --head feat/login --base release/v0.4 --title "feat: add login" --no-fetch

echo; echo "=== 22. checks.sh: the project's own command, or the Node flow"
run_checks() { ( cd "$1" && shift && env "$@" bash "$kit/checks.sh" ) 2>&1; }
mkdir "$scratch/checks-cmd"
out=$(run_checks "$scratch/checks-cmd" CHECKS_COMMAND='echo ran > marker'); code=$?
check "CHECKS_COMMAND runs from the project root" [ "$code" -eq 0 -a -e "$scratch/checks-cmd/marker" ]
out=$(run_checks "$scratch/checks-cmd" CHECKS_COMMAND='false; echo after > marker2'); code=$?
check "a failing step fails the check and stops it" [ "$code" -ne 0 -a ! -e "$scratch/checks-cmd/marker2" ]
mkdir "$scratch/checks-node"
echo '{"scripts":{"lint":"x"}}' > "$scratch/checks-node/package.json"; : > "$scratch/checks-node/package-lock.json"
out=$(run_checks "$scratch/checks-node" CHECKS_DRY_RUN=1 CHECKS_SCRIPTS="lint typecheck"); code=$?; printf '%s\n' "$out"
check "the Node flow installs" grep -qxF "+ npm ci" <<<"$out"
check "the Node flow runs the scripts that exist" grep -qxF "+ npm run lint" <<<"$out"
check "the Node flow skips the ones that do not" grep -qF 'no "typecheck" script' <<<"$out"
out=$(run_checks "$scratch/checks-node" CHECKS_DRY_RUN=1 CHECKS_COMMAND='echo mine'); printf '%s\n' "$out"
check "CHECKS_COMMAND replaces the Node flow" not grep -qF "npm" <<<"$out"
mkdir "$scratch/checks-none"
out=$(run_checks "$scratch/checks-none"); code=$?
check "no package.json, no command: passes with a notice" [ "$code" -eq 0 ]
check "it says so" grep -qF "No package.json found" <<<"$out"
check "the workflow moves the kit out of the workspace before the checks" \
  grep -qF 'mv .release-kit "$RUNNER_TEMP/release-kit"' "$kit/.github/workflows/pr-checks.yml"
check "the caller passes CHECKS_COMMAND" grep -qF 'checks_command: ${{ vars.CHECKS_COMMAND }}' "$kit/workflows/pr-checks.yml"

echo; echo "=== 23. install.sh: one command, tags only by default, deploys on request or when already on"
newrepo() { git init --quiet "$scratch/$1" && git -C "$scratch/$1" remote add origin https://github.com/example/proj.git; }
# The owner type is given, so install.sh never calls gh.
inst() { RELEASE_KIT_OWNER_TYPE=Organization bash "$kit/install.sh" "$@" 2>&1; }
kitdir=$(cd "$kit" && { pwd -W 2>/dev/null || pwd; })
case $kitdir in /*) kiturl="file://$kitdir" ;; *) kiturl="file:///$kitdir" ;; esac
wf=.github/workflows
newrepo inst-a
out=$(inst "$scratch/inst-a"); code=$?; printf '%s\n' "$out"
check "a plain install succeeds" [ "$code" -eq 0 ]
for f in $wf/release.yml $wf/pr-checks.yml .github/rulesets/default-branch.json \
  .github/rulesets/version-lines.json .github/rulesets/version-tags.json RELEASING.md; do
  check "a plain install copies $f" [ -f "$scratch/inst-a/$f" ]
done
check "a plain install has no Deploy workflow" [ ! -e "$scratch/inst-a/$wf/deploy.yml" ]
check "it says deploys are off" grep -qF "Deploys are off" <<<"$out"
check "the installed Release has no deploy in its menu" not grep -qF "cut-hotfix, deploy" "$scratch/inst-a/$wf/release.yml"
newrepo inst-b
out=$(inst "$scratch/inst-b" --deploy); printf '%s\n' "$out"
check "--deploy copies the Deploy workflow" [ -f "$scratch/inst-b/$wf/deploy.yml" ]
check "--deploy prints the deploy command variable" grep -qF DEPLOY_COMMAND <<<"$out"
check "--deploy prints the prod targets variable" grep -qF DEPLOY_PROD_APPS <<<"$out"
newrepo inst-c; mkdir -p "$scratch/inst-c/$wf"
echo "        options: [cut-release, cut-hotfix, deploy]" > "$scratch/inst-c/$wf/release.yml"
out=$(inst "$scratch/inst-c"); code=$?; printf '%s\n' "$out"
check "an old Release caller is not overwritten without --force" [ "$code" -eq 1 ]
check "it says to re-run with --force" grep -qF "re-run with --force" <<<"$out"
out=$(inst "$scratch/inst-c" --force); printf '%s\n' "$out"
check "an old Release caller with deploy keeps deploys on" [ -f "$scratch/inst-c/$wf/deploy.yml" ]
check "the new Release offers only the cuts" grep -qF "options: [cut-release, cut-hotfix]" "$scratch/inst-c/$wf/release.yml"
check "it says the old names keep working" grep -qF "deploys keep working" <<<"$out"
check "and prints the optional move to DEPLOY_URL and DEPLOY_TOKEN" \
  grep -qE "gh variable set DEPLOY_URL .*CUBESHIP_URL" <<<"$out"
newrepo inst-d
(cd "$scratch/inst-d" && inst >/dev/null)
check "no target: installs into the current folder" [ -f "$scratch/inst-d/$wf/release.yml" ]
newrepo inst-e
out=$(RELEASE_KIT_RAW_BASE=$kiturl inst "$scratch/inst-e" --deploy); code=$?; printf '%s\n' "$out"
check "the download mode succeeds" [ "$code" -eq 0 ]
check "the download mode installs the same callers" diff -r "$scratch/inst-b/.github" "$scratch/inst-e/.github"
check "the download mode installs the same RELEASING.md" cmp "$scratch/inst-b/RELEASING.md" "$scratch/inst-e/RELEASING.md"
newrepo inst-f
out=$(RELEASE_KIT_RAW_BASE=file:///no/such/kit inst "$scratch/inst-f"); code=$?; printf '%s\n' "$out"
check "a failed download fails the install" [ "$code" -ne 0 ]
check "and copies nothing" [ ! -e "$scratch/inst-f/.github" -a ! -e "$scratch/inst-f/RELEASING.md" ]
newrepo inst-g
inst "$scratch/inst-g" --deploy --kit-ref feat/x >/dev/null
for f in release deploy pr-checks; do
  check "--kit-ref pins $f.yml at @feat/x" grep -qF "@feat/x" "$scratch/inst-g/$wf/$f.yml"
  check "and leaves no @v1 in $f.yml" not grep -qF "@v1" "$scratch/inst-g/$wf/$f.yml"
done
check "install.sh parses" bash -n "$kit/install.sh"

echo; echo "=== 24. a final re-run after prod moved on to a newer release that has the rc"
fresh movedon
branch release/v0.1 "origin/$def"; commit_on release/v0.1 "feat(ABC-1): first"; tag v0.1.0-rc origin/release/v0.1
before_merge=$(git rev-parse "origin/$def")
merge_into_default release/v0.1 # its final failed (e.g. no deploy token), so v0.1 has no final yet
branch release/v0.2 "origin/$def"; commit_on release/v0.2 "feat(ABC-2): second"; tag v0.2.0-rc origin/release/v0.2
export DEPLOY_COMMAND="bash $kit/test/deploy-command.sh" DEPLOY_STATE="$scratch/movedon-state"; mkdir "$DEPLOY_STATE"
echo v0.2.0-rc > "$DEPLOY_STATE/prod-web" # prod went on to v0.2 while the final of v0.1 kept failing
DEPLOY_PROD_APPS=web expect_out ok "✓ prod runs a newer release that has v0.1.0-rc: web (v0.2.0-rc)" \
  final --head release/v0.1 --dry-run
git rev-parse "$before_merge" | cut -c1-12 > "$DEPLOY_STATE/prod-web" # an older commit, without the rc
DEPLOY_PROD_APPS=web expect_out fail "prod does not run v0.1.0-rc: web (" final --head release/v0.1 --dry-run
git -c user.name='github-actions[bot]' tag -a v0.0.9-rc "$before_merge" -m v0.0.9-rc
echo v0.0.9-rc > "$DEPLOY_STATE/prod-web" # an older release tag
DEPLOY_PROD_APPS=web expect_out fail "prod does not run v0.1.0-rc: web (v0.0.9-rc)" final --head release/v0.1 --dry-run
git tag -d v0.0.9-rc >/dev/null
echo some-branch > "$DEPLOY_STATE/prod-web" # not a release tag
DEPLOY_PROD_APPS=web expect_out fail "prod does not run v0.1.0-rc: web (some-branch)" final --head release/v0.1 --dry-run
unset DEPLOY_COMMAND DEPLOY_STATE

echo
if [ $misses -ne 0 ]; then echo "✗ $misses expectation(s) missed"; exit 1; fi
echo "✓ all expectations met"
