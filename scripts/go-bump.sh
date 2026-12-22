#!/usr/bin/env bash
set -Eeuo pipefail

readonly GOVERSION_TOOL='github.com/bcomnes/goversion/v2'
readonly REQUIRED_GOVERSION='2.6.0'

fail() {
  printf 'go-bump: %s\n' "$*" >&2
  exit 1
}

is_bool() {
  [[ "$1" == 'true' || "$1" == 'false' ]]
}

require_bool() {
  is_bool "$2" || fail "$1 must be true or false, got: $2"
}

require_optional_bool() {
  [[ -z "$2" ]] && return
  require_bool "$1" "$2"
}

version_at_least() {
  local actual=${1#v}
  local required=${2#v}
  local actual_major actual_minor actual_patch required_major required_minor required_patch
  IFS=. read -r actual_major actual_minor actual_patch <<< "$actual"
  IFS=. read -r required_major required_minor required_patch <<< "$required"
  actual_patch=${actual_patch%%-*}
  required_patch=${required_patch%%-*}
  (( actual_major > required_major )) ||
    (( actual_major == required_major && actual_minor > required_minor )) ||
    (( actual_major == required_major && actual_minor == required_minor && actual_patch >= required_patch ))
}

validate_relative_path() {
  local label=$1
  local path=$2

  [[ -n "$path" ]] || fail "$label must not be empty"
  [[ "$path" != /* ]] || fail "$label must be repository-relative: $path"
  [[ "$path" != -* ]] || fail "$label must not begin with a dash: $path"
  [[ "$path" != '..' && "$path" != ../* && "$path" != */../* && "$path" != */.. ]] || fail "$label must not traverse outside the repository: $path"
  [[ "$path" != *$'\n'* && "$path" != *$'\r'* ]] || fail "$label must not contain a newline"
}

append_version_paths() {
  local label=$1
  local flag=$2
  local values=$3
  local path

  while IFS= read -r path || [[ -n "$path" ]]; do
    [[ -z "$path" ]] && continue
    validate_relative_path "$label" "$path"
    VERSION_ARGS+=("$flag" "$path")
  done <<< "$values"
}

append_publish_paths() {
  local label=$1
  local flag=$2
  local values=$3
  local path

  while IFS= read -r path || [[ -n "$path" ]]; do
    [[ -z "$path" ]] && continue
    validate_relative_path "$label" "$path"
    PUBLISH_ARGS+=("$flag" "$path")
  done <<< "$values"
}

major_of() {
  local version=${1#v}
  if [[ "$version" == 'dev' ]]; then
    printf '0\n'
    return
  fi
  version=${version%%-*}
  version=${version%%+*}
  printf '%s\n' "${version%%.*}"
}

write_output() {
  local name=$1
  local value=$2
  if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
    printf '%s=%s\n' "$name" "$value" >> "$GITHUB_OUTPUT"
  else
    printf '%s=%s\n' "$name" "$value"
  fi
}

run_goversion() {
  (cd -- "$MODULE_ROOT" && go tool "$GOVERSION_TOOL" "$@")
}

run_goversion_without_tokens() {
  (unset GH_TOKEN GITHUB_TOKEN; run_goversion "$@")
}

FAILURE_PHASE='preflight'
TARGET_VERSION=''
RELEASE_TAG=''
PUBLISH_ARGS=()
PUBLISH_OUT_FILE=''

cleanup() {
  [[ -z "$PUBLISH_OUT_FILE" ]] || rm -f "$PUBLISH_OUT_FILE"
}
trap cleanup EXIT

report_failure() {
  local status=$?
  trap - ERR
  set +e

  printf 'go-bump: failure state\n' >&2
  printf '  phase: %s\n' "$FAILURE_PHASE" >&2
  printf '  branch: %s\n' "$(git symbolic-ref --quiet --short HEAD 2>/dev/null || printf 'detached')" >&2
  printf '  head: %s\n' "$(git rev-parse HEAD 2>/dev/null || printf 'unavailable')" >&2
  [[ -z "$TARGET_VERSION" ]] || printf '  target-version: %s\n' "$TARGET_VERSION" >&2
  if [[ -n "$RELEASE_TAG" ]]; then
    printf '  expected-tag: %s\n' "$RELEASE_TAG" >&2
    local tag_commit
    tag_commit=$(git rev-list -n 1 "$RELEASE_TAG" 2>/dev/null)
    [[ -z "$tag_commit" ]] || printf '  tag-commit: %s\n' "$tag_commit" >&2
  fi
  if [[ -n "$(git status --short 2>/dev/null)" ]]; then
    printf '  worktree:\n' >&2
    git status --short >&2
  else
    printf '  worktree: clean\n' >&2
  fi
  if [[ "$FAILURE_PHASE" == 'publication' && ${#PUBLISH_ARGS[@]} -gt 0 ]]; then
    printf '  resume-workdir: %s\n' "$WORKDIR" >&2
    printf '  resume:' >&2
    printf ' %q' go tool "$GOVERSION_TOOL" "${PUBLISH_ARGS[@]}" >&2
    printf '\n' >&2
  fi
  printf 'go-bump: no commits, tags, or files were rolled back\n' >&2
  exit "$status"
}

VERSION_TYPE=${VERSION_TYPE:-}
NEW_VERSION=${NEW_VERSION:-}
WORKDIR=${WORKDIR:-.}
CONFIG=${CONFIG:-}
USE_CONFIG=${USE_CONFIG:-}
VERSION_FILE=${VERSION_FILE:-}
FILES=${FILES:-}
BUMP_FILES=${BUMP_FILES:-}
POST_BUMP=${POST_BUMP:-}
SKIP_DOCS=${SKIP_DOCS:-}
PUBLISH=${PUBLISH:-true}
PUBLISH_DRY_RUN=${PUBLISH_DRY_RUN:-false}
REMOTE=${REMOTE:-}
PROXY=${PROXY:-}
PUBLISH_TIMEOUT=${PUBLISH_TIMEOUT:-}
CREATE_RELEASE=${CREATE_RELEASE:-}
SEED_PROXY=${SEED_PROXY:-}
MAJOR_BRANCH=${MAJOR_BRANCH:-}
PRE_PUBLISH=${PRE_PUBLISH:-}
POST_PUBLISH=${POST_PUBLISH:-}
RUN_PUBLISH_HOOKS=${RUN_PUBLISH_HOOKS:-}
RELEASE_ASSETS=${RELEASE_ASSETS:-}
RELEASE_ASSETS_DIR=${RELEASE_ASSETS_DIR:-}
UPLOAD_RELEASE_ASSETS=${UPLOAD_RELEASE_ASSETS:-}
GIT_USERNAME=${GIT_USERNAME:-${GITHUB_ACTOR:-github-actions}}
GIT_EMAIL=${GIT_EMAIL:-${GITHUB_ACTOR:-github-actions}@users.noreply.github.com}
GH_TOKEN=${GH_TOKEN:-${GITHUB_TOKEN:-}}

for pair in \
  "publish:$PUBLISH" \
  "publish-dry-run:$PUBLISH_DRY_RUN"; do
  require_bool "${pair%%:*}" "${pair#*:}"
done

for pair in \
  "use-config:$USE_CONFIG" \
  "skip-docs:$SKIP_DOCS" \
  "create-release:$CREATE_RELEASE" \
  "seed-proxy:$SEED_PROXY" \
  "major-branch:$MAJOR_BRANCH" \
  "run-publish-hooks:$RUN_PUBLISH_HOOKS" \
  "upload-release-assets:$UPLOAD_RELEASE_ASSETS"; do
  require_optional_bool "${pair%%:*}" "${pair#*:}"
done

if [[ "$USE_CONFIG" == 'false' && -n "$CONFIG" ]]; then
  fail 'config cannot be set when use-config is false'
fi
if [[ "$RUN_PUBLISH_HOOKS" == 'false' && ( -n "$PRE_PUBLISH" || -n "$POST_PUBLISH" ) ]]; then
  fail 'pre-publish and post-publish cannot be set when run-publish-hooks is false'
fi
if [[ "$UPLOAD_RELEASE_ASSETS" == 'false' && ( -n "$RELEASE_ASSETS" || -n "$RELEASE_ASSETS_DIR" ) ]]; then
  fail 'release-assets and release-assets-dir cannot be set when upload-release-assets is false'
fi

if [[ "$PUBLISH" == 'false' ]]; then
  [[ "$PUBLISH_DRY_RUN" == 'false' ]] || fail 'publish-dry-run requires publish to be true'
  [[ -z "$REMOTE" ]] || fail 'remote cannot be customized when publish is false'
  [[ -z "$PROXY" ]] || fail 'proxy cannot be customized when publish is false'
  [[ -z "$PUBLISH_TIMEOUT" ]] || fail 'publish-timeout cannot be customized when publish is false'
  [[ -z "$CREATE_RELEASE" ]] || fail 'create-release cannot be customized when publish is false'
  [[ -z "$SEED_PROXY" ]] || fail 'seed-proxy cannot be customized when publish is false'
  [[ -z "$MAJOR_BRANCH" ]] || fail 'major-branch requires publish to be true'
  [[ -z "$PRE_PUBLISH" ]] || fail 'pre-publish requires publish to be true'
  [[ -z "$POST_PUBLISH" ]] || fail 'post-publish requires publish to be true'
  [[ -z "$RUN_PUBLISH_HOOKS" ]] || fail 'run-publish-hooks requires publish to be true'
  [[ -z "$RELEASE_ASSETS" ]] || fail 'release-assets requires publish to be true'
  [[ -z "$RELEASE_ASSETS_DIR" ]] || fail 'release-assets-dir requires publish to be true'
  [[ -z "$UPLOAD_RELEASE_ASSETS" ]] || fail 'upload-release-assets requires publish to be true'
fi

validate_relative_path 'workdir' "$WORKDIR"
[[ -z "$CONFIG" ]] || validate_relative_path 'config' "$CONFIG"
[[ -z "$VERSION_FILE" ]] || validate_relative_path 'version-file' "$VERSION_FILE"
[[ -z "$RELEASE_ASSETS_DIR" ]] || validate_relative_path 'release-assets-dir' "$RELEASE_ASSETS_DIR"
if [[ -n "$REMOTE" ]]; then
  [[ "$REMOTE" != -* && "$REMOTE" != *$'\n'* && "$REMOTE" != *$'\r'* ]] || fail 'remote must be a nonempty Git remote name without line breaks'
fi
if [[ -n "$PROXY" ]]; then
  [[ "$PROXY" != *$'\n'* && "$PROXY" != *$'\r'* ]] || fail 'proxy must be nonempty and contain no line breaks'
fi
if [[ -n "$PUBLISH_TIMEOUT" ]]; then
  [[ "$PUBLISH_TIMEOUT" == '0' || "$PUBLISH_TIMEOUT" =~ ^-?[0-9]+(ns|us|µs|ms|s|m|h)([0-9]+(ns|us|µs|ms|s|m|h))*$ ]] || fail "publish-timeout is not a Go duration: $PUBLISH_TIMEOUT"
fi

case "$VERSION_TYPE" in
  major|minor|patch|premajor|preminor|prepatch|prerelease)
    [[ -z "$NEW_VERSION" ]] || fail 'new-version must be empty when version-type is a concrete directive'
    VERSION_ARG=$VERSION_TYPE
    ;;
  custom)
    [[ -n "$NEW_VERSION" ]] || fail 'new-version is required when version-type is custom'
    VERSION_ARG=$NEW_VERSION
    ;;
  '')
    [[ -n "$NEW_VERSION" ]] || fail 'either version-type or new-version is required'
    VERSION_ARG=$NEW_VERSION
    ;;
  *)
    fail "unsupported version-type: $VERSION_TYPE"
    ;;
esac

[[ "$VERSION_ARG" != -* && "$VERSION_ARG" != v* && "$VERSION_ARG" != *[[:space:]]* ]] || fail "invalid version value: $VERSION_ARG"
[[ "$VERSION_ARG" != 'from-git' && "$VERSION_ARG" != 'dev' ]] || fail "$VERSION_ARG is not an action release directive"

command -v git >/dev/null || fail 'git is required'
command -v go >/dev/null || fail 'Go is required'
REPO_ROOT=$(git rev-parse --show-toplevel 2>/dev/null) || fail 'the current directory is not a Git worktree'
REPO_ROOT_PHYSICAL=$(cd -- "$REPO_ROOT" >/dev/null && pwd -P)
[[ "$REPO_ROOT_PHYSICAL" == "$(pwd -P)" ]] || fail 'go-bump must run from the repository root'
[[ -d "$WORKDIR" ]] || fail "workdir does not exist or is not a directory: $WORKDIR"
MODULE_ROOT=$(cd -- "$WORKDIR" >/dev/null && pwd -P)
[[ "$MODULE_ROOT" == "$REPO_ROOT_PHYSICAL" || "$MODULE_ROOT" == "$REPO_ROOT_PHYSICAL"/* ]] || fail "workdir resolves outside the repository: $WORKDIR"
[[ -f "$MODULE_ROOT/go.mod" ]] || fail "workdir does not contain go.mod: $WORKDIR"
BRANCH=$(git symbolic-ref --quiet --short HEAD) || fail 'an attached release branch is required; check out the intended branch explicitly'
[[ -z "$VERSION_FILE" || -f "$MODULE_ROOT/$VERSION_FILE" ]] || fail "version file does not exist in workdir: $VERSION_FILE"

for marker in MERGE_HEAD CHERRY_PICK_HEAD REVERT_HEAD; do
  [[ ! -e "$(git rev-parse --git-path "$marker")" ]] || fail "Git operation in progress: $marker"
done
[[ ! -d "$(git rev-parse --git-path rebase-merge)" && ! -d "$(git rev-parse --git-path rebase-apply)" ]] || fail 'Git rebase in progress'

TOOL_OUTPUT=$(run_goversion -version 2>/dev/null) || fail "goversion is not registered in $WORKDIR/go.mod as a Go tool; run from $WORKDIR: go get -tool $GOVERSION_TOOL@v$REQUIRED_GOVERSION"
TOOL_VERSION=${TOOL_OUTPUT##* }
version_at_least "$TOOL_VERSION" "$REQUIRED_GOVERSION" || fail "goversion v$REQUIRED_GOVERSION or newer is required, found $TOOL_VERSION; run from $WORKDIR: go get -tool $GOVERSION_TOOL@v$REQUIRED_GOVERSION"

REMOTE_URL=''
if [[ "$PUBLISH" == 'true' ]]; then
  if [[ -n "$REMOTE" ]]; then
    REMOTE_URL=$(git remote get-url "$REMOTE" 2>/dev/null) || fail "Git remote does not exist: $REMOTE"
  else
    REMOTE_URL=$(git remote get-url origin 2>/dev/null || true)
  fi
  case "$REMOTE_URL" in
    https://*)
      [[ -n "$GH_TOKEN" ]] || fail 'github-token is required for HTTPS publication'
      ;;
  esac
fi

VERSION_ARGS=()
if [[ "$USE_CONFIG" == 'false' ]]; then
  VERSION_ARGS+=(-config=)
elif [[ -n "$CONFIG" ]]; then
  VERSION_ARGS+=(-config "$CONFIG")
fi
[[ -z "$VERSION_FILE" ]] || VERSION_ARGS+=(-version-file "$VERSION_FILE")
append_version_paths 'files entry' '-file' "$FILES"
append_version_paths 'bump-files entry' '-bump-file' "$BUMP_FILES"
if [[ -n "$POST_BUMP" ]]; then
  validate_relative_path 'post-bump' "$POST_BUMP"
  [[ -x "$MODULE_ROOT/$POST_BUMP" ]] || fail "post-bump must be executable in workdir: $POST_BUMP"
  VERSION_ARGS+=(-post-bump "$POST_BUMP")
fi
[[ -z "$SKIP_DOCS" ]] || VERSION_ARGS+=("-skip-docs=$SKIP_DOCS")

printf 'go-bump: preflighting goversion %s\n' "$VERSION_ARG"
DRY_OUTPUT=$(run_goversion_without_tokens ${VERSION_ARGS[@]+"${VERSION_ARGS[@]}"} -dry "$VERSION_ARG")
OLD_VERSION=$(sed -nE 's/^Old Version:[[:space:]]+//p' <<< "$DRY_OUTPUT" | sed -n '1p')
TARGET_VERSION=$(sed -nE 's/^New Version:[[:space:]]+//p' <<< "$DRY_OUTPUT" | sed -n '1p')
TARGET_TAG=$(sed -nE 's/^Tag:[[:space:]]+//p' <<< "$DRY_OUTPUT" | sed -n '1p')
[[ -n "$OLD_VERSION" ]] || fail 'could not determine the current version from goversion dry run'
[[ -n "$TARGET_VERSION" ]] || fail 'could not determine the target version from goversion dry run'
[[ -n "$TARGET_TAG" ]] || fail 'could not determine the canonical release tag from goversion dry run'

OLD_MAJOR=$(major_of "$OLD_VERSION")
TARGET_MAJOR=$(major_of "$TARGET_VERSION")
if [[ "$OLD_MAJOR" != "$TARGET_MAJOR" && "$VERSION_ARG" != 'major' ]]; then
  fail "goversion v$REQUIRED_GOVERSION only migrates cross-major modules safely for the major directive ($OLD_VERSION -> $TARGET_VERSION)"
fi

printf 'go-bump: creating local release %s\n' "$TARGET_VERSION"
FAILURE_PHASE='local-version'
trap report_failure ERR
git config --local user.name "$GIT_USERNAME"
git config --local user.email "$GIT_EMAIL"
BUMP_OUTPUT=$(run_goversion_without_tokens ${VERSION_ARGS[@]+"${VERSION_ARGS[@]}"} "$VERSION_ARG")
printf '%s\n' "$BUMP_OUTPUT"
FAILURE_PHASE='local-verification'

ACTUAL_VERSION=$(sed -nE 's/^New Version:[[:space:]]+//p' <<< "$BUMP_OUTPUT" | tail -n 1)
[[ "$ACTUAL_VERSION" == "$TARGET_VERSION" ]] || fail "version mismatch after goversion: expected $TARGET_VERSION, got $ACTUAL_VERSION"
RELEASE_TAG=$TARGET_TAG
RELEASE_COMMIT=$(git rev-parse HEAD)
TAG_COMMIT=$(git rev-list -n 1 "$RELEASE_TAG" 2>/dev/null) || fail "expected release tag was not created: $RELEASE_TAG"
[[ "$TAG_COMMIT" == "$RELEASE_COMMIT" ]] || fail "release tag $RELEASE_TAG does not point to HEAD"
[[ "$(git symbolic-ref --quiet --short HEAD)" == "$BRANCH" ]] || fail 'the current branch changed during versioning'

write_output old-version "$OLD_VERSION"
write_output new-version "$ACTUAL_VERSION"
write_output release-tag "$RELEASE_TAG"
write_output release-commit "$RELEASE_COMMIT"
write_output release-branch "$BRANCH"
write_output published false
write_output publish-dry-run false
write_output major-branch ''

if [[ "$PUBLISH" == 'false' ]]; then
  trap - ERR
  printf 'go-bump: publication disabled; local release is ready\n'
  exit 0
fi

PUBLISH_ARGS=(publish)
if [[ "$USE_CONFIG" == 'false' ]]; then
  PUBLISH_ARGS+=(-config=)
elif [[ -n "$CONFIG" ]]; then
  PUBLISH_ARGS+=(-config "$CONFIG")
fi
[[ -z "$VERSION_FILE" ]] || PUBLISH_ARGS+=(-version-file "$VERSION_FILE")
[[ -z "$REMOTE" ]] || PUBLISH_ARGS+=(-remote "$REMOTE")
[[ -z "$PROXY" ]] || PUBLISH_ARGS+=(-proxy "$PROXY")
[[ -z "$PUBLISH_TIMEOUT" ]] || PUBLISH_ARGS+=(-timeout "$PUBLISH_TIMEOUT")
[[ "$PUBLISH_DRY_RUN" == 'true' ]] && PUBLISH_ARGS+=(-dry)
if [[ "$CREATE_RELEASE" == 'false' ]]; then
  PUBLISH_ARGS+=(-no-release=true)
elif [[ "$CREATE_RELEASE" == 'true' ]]; then
  PUBLISH_ARGS+=(-no-release=false)
fi
if [[ "$SEED_PROXY" == 'false' ]]; then
  PUBLISH_ARGS+=(-no-proxy=true)
elif [[ "$SEED_PROXY" == 'true' ]]; then
  PUBLISH_ARGS+=(-no-proxy=false)
fi
[[ -z "$MAJOR_BRANCH" ]] || PUBLISH_ARGS+=("-major-branch=$MAJOR_BRANCH")
if [[ "$RUN_PUBLISH_HOOKS" == 'false' ]]; then
  PUBLISH_ARGS+=(-pre-publish= -post-publish=)
else
  [[ -z "$PRE_PUBLISH" ]] || PUBLISH_ARGS+=(-pre-publish "$PRE_PUBLISH")
  [[ -z "$POST_PUBLISH" ]] || PUBLISH_ARGS+=(-post-publish "$POST_PUBLISH")
fi
if [[ "$UPLOAD_RELEASE_ASSETS" == 'false' ]]; then
  PUBLISH_ARGS+=(-release-asset= -release-assets-dir=)
else
  append_publish_paths 'release-assets entry' '-release-asset' "$RELEASE_ASSETS"
  [[ -z "$RELEASE_ASSETS_DIR" ]] || PUBLISH_ARGS+=(-release-assets-dir "$RELEASE_ASSETS_DIR")
fi

printf 'go-bump: delegating publication to goversion publish\n'
FAILURE_PHASE='publication'
PUBLISH_OUT_FILE=$(mktemp)
case "$REMOTE_URL" in
  https://github.com/*|https://*.github.com/*)
    GH_TOKEN="$GH_TOKEN" \
      GIT_CONFIG_COUNT=1 \
      GIT_CONFIG_KEY_0='credential.helper' \
      GIT_CONFIG_VALUE_0='!f() { echo username=x-access-token; echo password=$GH_TOKEN; }; f' \
      run_goversion "${PUBLISH_ARGS[@]}" | tee "$PUBLISH_OUT_FILE"
    ;;
  git@*|ssh://*)
    if [[ -z "$REMOTE" && "$USE_CONFIG" != 'false' && -n "$GH_TOKEN" ]] && git remote -v | grep -Eq 'https://([^/]*\.)?github\.com/'; then
      GH_TOKEN="$GH_TOKEN" \
        GIT_CONFIG_COUNT=1 \
        GIT_CONFIG_KEY_0='credential.helper' \
        GIT_CONFIG_VALUE_0='!f() { echo username=x-access-token; echo password=$GH_TOKEN; }; f' \
        run_goversion "${PUBLISH_ARGS[@]}" | tee "$PUBLISH_OUT_FILE"
    else
      printf 'go-bump: using existing SSH credentials for %s; github-token authenticates gh only\n' "${REMOTE:-origin}" >&2
      GH_TOKEN="$GH_TOKEN" run_goversion "${PUBLISH_ARGS[@]}" | tee "$PUBLISH_OUT_FILE"
    fi
    ;;
  '')
    if [[ -n "$GH_TOKEN" ]] && git remote -v | grep -Eq 'https://([^/]*\.)?github\.com/'; then
      GH_TOKEN="$GH_TOKEN" \
        GIT_CONFIG_COUNT=1 \
        GIT_CONFIG_KEY_0='credential.helper' \
        GIT_CONFIG_VALUE_0='!f() { echo username=x-access-token; echo password=$GH_TOKEN; }; f' \
        run_goversion "${PUBLISH_ARGS[@]}" | tee "$PUBLISH_OUT_FILE"
    else
      GH_TOKEN="$GH_TOKEN" run_goversion "${PUBLISH_ARGS[@]}" | tee "$PUBLISH_OUT_FILE"
    fi
    ;;
  *)
    GH_TOKEN="$GH_TOKEN" run_goversion "${PUBLISH_ARGS[@]}" | tee "$PUBLISH_OUT_FILE"
    ;;
esac

if [[ "$PUBLISH_DRY_RUN" == 'true' ]]; then
  write_output publish-dry-run true
else
  write_output published true
fi

MAJOR_LINE=$(sed -nE 's/^Major:[[:space:]]+//p' "$PUBLISH_OUT_FILE" | tail -n 1)
if [[ -n "$MAJOR_LINE" && "$MAJOR_LINE" != 'skipped' ]]; then
  MAJOR_REF=$(sed -nE 's/^(would publish |published )?(v[0-9]+)( already current)?$/\2/p' <<< "$MAJOR_LINE")
  [[ -z "$MAJOR_REF" ]] || write_output major-branch "$MAJOR_REF"
fi

trap - ERR
