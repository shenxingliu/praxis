#!/usr/bin/env bash
#
# setup-repo.sh — provision the self-hosted `confluence` git origin on srv1855007.
#
#   bare origin : /home/jim/repos/confluence.git
#   working copy: /home/jim/confluence   (remote `origin` -> the bare repo)
#
# Run this ON the server, as jim. It is idempotent: re-running it repairs
# drift (missing remote, wrong URL, missing hook) without destroying anything.
#
# Nothing here force-updates your files. The optional post-receive deploy hook
# (--deploy-on-push) is off by default and refuses to touch a dirty work tree.

set -euo pipefail

# ---------------------------------------------------------------- defaults --

BARE_REPO="${BARE_REPO:-/home/jim/repos/confluence.git}"
WORK_TREE="${WORK_TREE:-/home/jim/confluence}"
BRANCH="${BRANCH:-main}"
REMOTE="${REMOTE:-origin}"
EXPECT_HOST="${EXPECT_HOST:-srv1855007}"

DEPLOY_ON_PUSH=0
FORCE_HOST=0
FORCE_HOOK=0
DRY_RUN=0

usage() {
  cat <<EOF
Usage: $(basename "$0") [options]

Options:
  --bare PATH          Bare origin repo      (default: $BARE_REPO)
  --work-tree PATH     Working copy          (default: $WORK_TREE)
  --branch NAME        Default branch        (default: $BRANCH)
  --remote NAME        Remote name           (default: $REMOTE)
  --deploy-on-push     Install a post-receive hook that syncs the working copy
                       on push. Off by default — only correct when the working
                       copy is a deploy target, NOT where you edit code.
  --force-hook         Overwrite a pre-existing post-receive hook (a backup is
                       kept alongside it).
  --expect-host NAME   Refuse to run unless the hostname matches
                       (default: $EXPECT_HOST; empty string disables the check)
  --force-host         Skip the hostname check.
  --dry-run            Print what would happen; change nothing.
  -h, --help           This text.
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --bare)         BARE_REPO="${2:?--bare needs a path}"; shift 2 ;;
    --work-tree)    WORK_TREE="${2:?--work-tree needs a path}"; shift 2 ;;
    --branch)       BRANCH="${2:?--branch needs a name}"; shift 2 ;;
    --remote)       REMOTE="${2:?--remote needs a name}"; shift 2 ;;
    --expect-host)  EXPECT_HOST="${2-}"; shift 2 ;;
    --deploy-on-push) DEPLOY_ON_PUSH=1; shift ;;
    --force-hook)   FORCE_HOOK=1; shift ;;
    --force-host)   FORCE_HOST=1; shift ;;
    --dry-run)      DRY_RUN=1; shift ;;
    -h|--help)      usage; exit 0 ;;
    *) echo "unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
done

# ----------------------------------------------------------------- output --

if [ -t 1 ]; then
  B=$'\033[1m'; DIM=$'\033[2m'; RED=$'\033[31m'; YEL=$'\033[33m'; GRN=$'\033[32m'; N=$'\033[0m'
else
  B=""; DIM=""; RED=""; YEL=""; GRN=""; N=""
fi

step() { printf '%s==>%s %s\n' "$B" "$N" "$*"; }
info() { printf '    %s\n' "$*"; }
ok()   { printf '    %s✓%s %s\n' "$GRN" "$N" "$*"; }
warn() { printf '    %s!%s %s\n' "$YEL" "$N" "$*" >&2; }
die()  { printf '%serror:%s %s\n' "$RED" "$N" "$*" >&2; exit 1; }

# Run a mutating command, or just show it under --dry-run.
run() {
  if [ "$DRY_RUN" -eq 1 ]; then
    printf '    %sdry-run:%s %s\n' "$DIM" "$N" "$*"
  else
    "$@"
  fi
}

# ------------------------------------------------------------- preflight ---

step "Preflight"

command -v git >/dev/null 2>&1 || die "git is not installed or not on PATH."
info "git $(git --version | awk '{print $3}')"

if [ -n "$EXPECT_HOST" ] && [ "$FORCE_HOST" -eq 0 ]; then
  actual_host="$(hostname -s 2>/dev/null || hostname)"
  if [ "$actual_host" != "$EXPECT_HOST" ]; then
    die "hostname is '$actual_host', expected '$EXPECT_HOST'.
       This script writes to $BARE_REPO and $WORK_TREE — running it on the
       wrong machine is not what you want. Pass --force-host to override, or
       --expect-host '' to drop the check."
  fi
  info "host $actual_host"
fi

if [ "$(id -u)" -eq 0 ]; then
  warn "running as root — the repos will be owned by root, not jim."
  warn "if that is wrong, re-run as: sudo -u jim $0 $*"
fi

# git >= 2.28 understands --initial-branch/-b on `git init`; older versions
# get an init + symbolic-ref instead (same result, one extra step).
git_supports_initial_branch=0
git_ver="$(git --version | awk '{print $3}')"
git_major="${git_ver%%.*}"; git_rest="${git_ver#*.}"; git_minor="${git_rest%%.*}"
if [ "${git_major:-0}" -gt 2 ] || { [ "${git_major:-0}" -eq 2 ] && [ "${git_minor:-0}" -ge 28 ]; }; then
  git_supports_initial_branch=1
fi

[ "$DRY_RUN" -eq 1 ] && info "${DIM}dry run — nothing will be written${N}"

# ------------------------------------------------------- 1. the bare repo ---

step "Bare origin: $BARE_REPO"

if [ -e "$BARE_REPO" ]; then
  [ -d "$BARE_REPO" ] || die "$BARE_REPO exists and is not a directory."
  if [ "$(git -C "$BARE_REPO" rev-parse --is-bare-repository 2>/dev/null || echo false)" != "true" ]; then
    die "$BARE_REPO exists but is not a bare git repository. Move it aside first."
  fi
  ok "already a bare repo — leaving it alone"
else
  run mkdir -p "$(dirname "$BARE_REPO")"
  if [ "$git_supports_initial_branch" -eq 1 ]; then
    run git init --bare --initial-branch="$BRANCH" "$BARE_REPO"
  else
    run git init --bare "$BARE_REPO"
    run git -C "$BARE_REPO" symbolic-ref HEAD "refs/heads/$BRANCH"
  fi
  ok "created"
fi

# HEAD on a bare repo decides what a fresh `git clone` checks out.
if [ "$DRY_RUN" -eq 0 ]; then
  current_head="$(git -C "$BARE_REPO" symbolic-ref --short HEAD 2>/dev/null || echo '')"
  if [ "$current_head" != "$BRANCH" ]; then
    git -C "$BARE_REPO" symbolic-ref HEAD "refs/heads/$BRANCH"
    ok "default branch set to $BRANCH (was ${current_head:-unset})"
  else
    ok "default branch is $BRANCH"
  fi
fi

# -------------------------------------------------- 2. post-receive hook ----

HOOK="$BARE_REPO/hooks/post-receive"
HOOK_MARKER="# managed-by: ops/confluence/setup-repo.sh"

if [ "$DEPLOY_ON_PUSH" -eq 1 ]; then
  step "Deploy hook: $HOOK"

  if [ -e "$HOOK" ] && ! grep -qF "$HOOK_MARKER" "$HOOK" 2>/dev/null; then
    if [ "$FORCE_HOOK" -eq 1 ]; then
      run cp -p "$HOOK" "$HOOK.bak"
      warn "existing hook backed up to $HOOK.bak"
    else
      die "$HOOK already exists and was not written by this script.
       Inspect it, then re-run with --force-hook to replace it (a .bak is kept)."
    fi
  fi

  if [ "$DRY_RUN" -eq 1 ]; then
    info "${DIM}dry-run: write post-receive hook (deploys $BRANCH into $WORK_TREE)${N}"
  else
    mkdir -p "$(dirname "$HOOK")"
    cat > "$HOOK" <<HOOKEOF
#!/usr/bin/env bash
$HOOK_MARKER
#
# Sync the working copy after a push to $BRANCH.
# Skips (never clobbers) a work tree with uncommitted changes.
set -euo pipefail

# Hooks run with GIT_DIR pointing at the bare repo — clear it before
# operating on another repository.
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_QUARANTINE_PATH

WORK_TREE="$WORK_TREE"
BRANCH="$BRANCH"
REMOTE="$REMOTE"

while read -r _old _new ref; do
  [ "\$ref" = "refs/heads/\$BRANCH" ] || continue

  if [ ! -d "\$WORK_TREE/.git" ]; then
    echo "post-receive: \$WORK_TREE is not a git working copy — skipping deploy" >&2
    exit 0
  fi

  if [ -n "\$(git -C "\$WORK_TREE" status --porcelain)" ]; then
    echo "post-receive: \$WORK_TREE has uncommitted changes — skipping deploy" >&2
    echo "post-receive: commit or stash there, then re-push to deploy." >&2
    exit 0
  fi

  git -C "\$WORK_TREE" fetch --quiet "\$REMOTE" "\$BRANCH"
  git -C "\$WORK_TREE" checkout --quiet -B "\$BRANCH" "\$REMOTE/\$BRANCH"
  echo "post-receive: \$WORK_TREE -> \$(git -C "\$WORK_TREE" rev-parse --short HEAD)"
done
HOOKEOF
    chmod +x "$HOOK"
    ok "installed"
  fi
else
  if [ -e "$HOOK" ] && grep -qF "$HOOK_MARKER" "$HOOK" 2>/dev/null; then
    step "Deploy hook: $HOOK"
    warn "a hook from a previous run is still installed."
    warn "delete it if you no longer want push-to-deploy: rm $HOOK"
  fi
fi

# -------------------------------------------------- 3. the working copy -----

step "Working copy: $WORK_TREE"

next_steps=""

if [ ! -e "$WORK_TREE" ]; then
  run git clone --branch "$BRANCH" "$BARE_REPO" "$WORK_TREE" 2>/dev/null \
    || run git clone "$BARE_REPO" "$WORK_TREE"
  # Cloning an empty repo leaves HEAD unborn; point it at $BRANCH.
  if [ "$DRY_RUN" -eq 0 ]; then
    git -C "$WORK_TREE" symbolic-ref HEAD "refs/heads/$BRANCH"
  fi
  ok "cloned from the bare repo"
  next_steps="add your files, then: git -C $WORK_TREE add -A && git -C $WORK_TREE commit -m 'Initial commit' && git -C $WORK_TREE push -u $REMOTE $BRANCH"

elif [ ! -d "$WORK_TREE" ]; then
  die "$WORK_TREE exists and is not a directory."

elif [ -d "$WORK_TREE/.git" ] || git -C "$WORK_TREE" rev-parse --git-dir >/dev/null 2>&1; then
  ok "already a git repository — adopting it"
  existing_url="$(git -C "$WORK_TREE" remote get-url "$REMOTE" 2>/dev/null || echo '')"
  if [ -z "$existing_url" ]; then
    run git -C "$WORK_TREE" remote add "$REMOTE" "$BARE_REPO"
    ok "remote '$REMOTE' -> $BARE_REPO"
  elif [ "$existing_url" != "$BARE_REPO" ]; then
    warn "remote '$REMOTE' currently points at $existing_url"
    run git -C "$WORK_TREE" remote set-url "$REMOTE" "$BARE_REPO"
    ok "remote '$REMOTE' repointed to $BARE_REPO (was $existing_url)"
  else
    ok "remote '$REMOTE' already correct"
  fi
  next_steps="git -C $WORK_TREE push -u $REMOTE $BRANCH"

else
  # A directory with files but no git metadata — initialize in place.
  # Deliberately does not commit: what belongs in the first commit is yours to decide.
  if [ "$git_supports_initial_branch" -eq 1 ]; then
    run git -C "$WORK_TREE" init -b "$BRANCH"
  else
    run git -C "$WORK_TREE" init
    run git -C "$WORK_TREE" symbolic-ref HEAD "refs/heads/$BRANCH"
  fi
  run git -C "$WORK_TREE" remote add "$REMOTE" "$BARE_REPO"
  ok "initialized in place on $BRANCH, remote '$REMOTE' -> $BARE_REPO"
  warn "existing files were left untracked — nothing was committed for you."
  next_steps="review, then: git -C $WORK_TREE add -A && git -C $WORK_TREE commit -m 'Initial commit' && git -C $WORK_TREE push -u $REMOTE $BRANCH"
fi

# ------------------------------------------------------------- 4. report ----

step "Done"
info "bare origin : $BARE_REPO"
info "working copy: $WORK_TREE"
info "branch      : $BRANCH"
[ "$DEPLOY_ON_PUSH" -eq 1 ] && info "deploy hook : $HOOK"

if [ "$DRY_RUN" -eq 0 ]; then
  echo
  info "Verify:"
  info "  git -C $WORK_TREE remote -v"
  info "  git -C $BARE_REPO branch -a"
fi

if [ -n "$next_steps" ]; then
  echo
  info "Next:"
  info "  $next_steps"
fi

echo
info "Clone from elsewhere:"
info "  git clone ${EXPECT_HOST:-srv1855007}:$BARE_REPO confluence"
