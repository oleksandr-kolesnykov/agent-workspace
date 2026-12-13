# Shared worktree helpers for batch-ralph, manual-worktree and ralph-once.
# Sourced, not executed: the caller sets ROOT to the main checkout. They agree
# here on where a slug's checkouts live, so a runner never works in a folder the
# start did not create.
#
# A slug's worktree set is worktrees/<slug>/repos/<name>, one per repo in
# workspace.json. It sits inside the workspace, because path-scoped rules and
# the deny rules do not reach a path outside it. It holds component repos only:
# tickets, PRDs, rules, hooks and scripts are read from the main checkout, so a
# change there is seen on the next iteration.
#
# What a stack needs on top comes from each repo's config: `install` installs
# dependencies, `copyFiles` names untracked files to copy from the main clone,
# and `envSetup` and `envTeardown` give the epic its own resources, such as a
# test database or a port. Those two run in the repo's worktree with EPIC_NAME,
# EPIC_SLOT and EPIC_WORKTREE set. The slot is the lowest free number from 1,
# held from the first envSetup until clean.

# Slugs become directory names and branch names, and an envSetup may build a
# name from one. Kept short, so such a name is not cut by a system's limit.
MAX_SLUG_LENGTH=48

# Slugs become directory names and branch names. Reject anything that could
# escape the worktrees directory.
valid_slug() {
  [[ "$1" =~ ^[a-z0-9]([a-z0-9-]*[a-z0-9])?$ && "${#1}" -le "$MAX_SLUG_LENGTH" ]]
}

# Status has to find the same directory start created.
worktrees_root() {
  printf '%s/worktrees' "$ROOT"
}

worktree_path() {
  printf '%s/%s' "$(worktrees_root)" "$1"
}

# The repo names, one per line. A broken config stops the caller with the
# reader's own message instead of an empty set.
config_repos() {
  "$ROOT/scripts/config.sh" repos
}

# One field of one repo, empty when it is not set.
#
# @param $1 the repo name
# @param $2 the field
config_field() {
  "$ROOT/scripts/config.sh" field "$1" "$2"
}

# Where a slug keeps what start has finished, so a second start or a rerun
# repeats only what failed. Hidden from status, which reads only slug folders.
state_dir() {
  printf '%s/.batch-ralph/%s' "$(worktree_path "$1")" "$2"
}

# Branch from the checkout you started in. An existing feat/<slug> is added
# as-is: a second start must not reset a branch an agent is already using.
add_worktree() {
  local repo="$1" dest="$2" slug="$3"
  local branch="feat/$slug"
  if git -C "$repo" show-ref --verify --quiet "refs/heads/$branch"; then
    git -C "$repo" worktree add "$dest" "$branch"
    return $?
  fi
  if git -C "$repo" show-ref --verify --quiet "refs/remotes/origin/$branch"; then
    git -C "$repo" worktree add --track -b "$branch" "$dest" "origin/$branch"
    return $?
  fi
  git -C "$repo" worktree add -b "$branch" "$dest" HEAD
  return $?
}

# An existing worktree is left in place. Adding it again would fail, and
# moving the branch would reset an agent that is already using it. A linked
# worktree stores .git as a file and can still grow another worktree.
ensure_worktree() {
  local repo="$1" dest="$2" slug="$3"
  if [[ ! -d "$repo/.git" && ! -f "$repo/.git" ]]; then
    printf 'ralph-worktree: %s is not a git repo\n' "$repo" >&2
    return 1
  fi
  if [[ -e "$dest/.git" ]]; then
    return 0
  fi
  if [[ -e "$dest" ]]; then
    printf 'ralph-worktree: %s exists and is not a worktree\n' "$dest" >&2
    return 1
  fi
  mkdir -p "$(dirname "$dest")" || return 1
  add_worktree "$repo" "$dest" "$slug"
}

# Untracked files such as env files are not in a new worktree. A copy already
# there stays: an envSetup may have written the epic's own values into it. A
# missing source is reported and skipped, because one absent file should not
# cost the epic its run.
#
# @param $1 the repo name
# @param $2 the main clone
# @param $3 the worktree
copy_files() {
  local name="$1" repo="$2" dest="$3" files file
  files="$(config_field "$name" copyFiles)" || return 1
  while IFS= read -r file; do
    [[ -n "$file" ]] || continue
    if [[ ! -e "$repo/$file" ]]; then
      printf 'ralph-worktree: %s has no %s to copy, skipped\n' "repos/$name" "$file" >&2
      continue
    fi
    [[ -e "$dest/$file" ]] && continue
    mkdir -p "$(dirname "$dest/$file")" || return 1
    cp -pR "$repo/$file" "$dest/$file" || return 1
  done <<< "$files"
}

# The stamp is written after a clean exit. A second start must not run an
# install under a live agent, and an interrupted install runs again.
#
# @param $1 the slug
# @param $2 the repo name
# @param $3 the worktree
install_dependencies() {
  local slug="$1" name="$2" dest="$3" command stamp
  command="$(config_field "$name" install)" || return 1
  [[ -n "$command" ]] || return 0
  stamp="$(state_dir "$slug" installed)/$name"
  [[ -f "$stamp" ]] && return 0
  if ! (cd "$dest" && bash -c "$command"); then
    printf 'ralph-worktree: install for repos/%s failed: %s\n' "$name" "$command" >&2
    return 1
  fi
  mkdir -p "$(dirname "$stamp")" || return 1
  : > "$stamp"
}

# Hidden, so status does not read it as a slug. One file per taken slot,
# holding the slug: creating the file is atomic, so two starts in two terminals
# cannot take the same slot.
slot_claims_dir() {
  printf '%s/.slots' "$(worktrees_root)"
}

# Empty when the slug holds no slot.
claimed_slot() {
  local claim
  for claim in "$(slot_claims_dir)"/*; do
    [[ -f "$claim" ]] || continue
    if [[ "$(cat "$claim")" == "$1" ]]; then
      basename "$claim"
      return 0
    fi
  done
}

# A slug keeps its slot for its life: what its envSetup made is named after it.
claim_slot() {
  local slug="$1" claims slot
  slot="$(claimed_slot "$slug")"
  if [[ -n "$slot" ]]; then
    printf '%s' "$slot"
    return 0
  fi
  claims="$(slot_claims_dir)"
  mkdir -p "$claims" || return 1
  slot=1
  until (set -C; printf '%s\n' "$slug" > "$claims/$slot") 2>/dev/null; do
    # A claim that failed with no file there is not a taken slot, so stop
    # instead of counting up forever.
    if [[ ! -e "$claims/$slot" ]]; then
      printf 'ralph-worktree: cannot claim a slot in %s\n' "$claims" >&2
      return 1
    fi
    slot=$((slot + 1))
  done
  printf '%s' "$slot"
}

# The claim goes last in clean, so a clean that fails part way can run again
# with the same slot.
free_slot() {
  local slot
  slot="$(claimed_slot "$1")"
  [[ -n "$slot" ]] || return 0
  rm -f "$(slot_claims_dir)/$slot"
}

# Runs one repo's envSetup or envTeardown in its worktree, with the epic's
# name, slot and worktree path, and names the command when it fails.
#
# @param $1 the field, envSetup or envTeardown
# @param $2 the repo name
# @param $3 the worktree
# @param $4 the slug
# @param $5 the slot
run_env_command() {
  local field="$1" name="$2" dest="$3" slug="$4" slot="$5" command
  command="$(config_field "$name" "$field")" || return 1
  [[ -n "$command" ]] || return 0
  if ! (cd "$dest" && EPIC_NAME="$slug" EPIC_SLOT="$slot" EPIC_WORKTREE="$dest" bash -c "$command"); then
    printf 'ralph-worktree: %s for repos/%s failed: %s\n' "$field" "$name" "$command" >&2
    return 1
  fi
}

# True when any repo sets envSetup or envTeardown. With both empty a slug
# takes no slot and nothing extra runs.
has_env_commands() {
  local repos name
  repos="$(config_repos)" || return 1
  while IFS= read -r name; do
    if [[ -n "$(config_field "$name" envSetup)" || -n "$(config_field "$name" envTeardown)" ]]; then
      return 0
    fi
  done <<< "$repos"
  return 1
}

# envSetup runs once per repo per epic: a stamp marks the ones that passed, so a
# rerun after a failure repeats only the failed ones.
setup_env() {
  local slug="$1" repos name dest slot stamp
  has_env_commands || return 0
  repos="$(config_repos)" || return 1
  slot="$(claim_slot "$slug")" || return 1
  while IFS= read -r name; do
    stamp="$(state_dir "$slug" env-ready)/$name"
    [[ -f "$stamp" ]] && continue
    dest="$(worktree_path "$slug")/repos/$name"
    run_env_command envSetup "$name" "$dest" "$slug" "$slot" || return 1
    mkdir -p "$(dirname "$stamp")" || return 1
    : > "$stamp"
  done <<< "$repos"
}

# Runs before the worktrees go, because envTeardown runs inside them. A failure
# keeps everything, so the clean can run again; a teardown may therefore run
# more than once. A slug with no slot never reached envSetup, for example after
# a failed install, so it has nothing to undo: a teardown given an empty slot
# would fail and leave that slug impossible to clean.
teardown_env() {
  local slug="$1" repos name dest slot
  has_env_commands || return 0
  slot="$(claimed_slot "$slug")"
  [[ -n "$slot" ]] || return 0
  repos="$(config_repos)" || return 1
  while IFS= read -r name; do
    dest="$(worktree_path "$slug")/repos/$name"
    [[ -e "$dest/.git" ]] || continue
    run_env_command envTeardown "$name" "$dest" "$slug" "$slot" || return 1
  done <<< "$repos"
}

# Every checkout is read before any goes, so a refused clean leaves the set
# whole: one dirty repo must not cost a second window the other checkouts and
# their dependencies.
refuse_dirty_worktrees() {
  local slug="$1" repos name dest
  repos="$(config_repos)" || return 1
  while IFS= read -r name; do
    dest="$(worktree_path "$slug")/repos/$name"
    [[ -e "$dest/.git" ]] || continue
    if [[ -n "$(git -C "$dest" status --porcelain)" ]]; then
      printf 'ralph-worktree: commit or discard the changes in %s, then clean again\n' "$dest" >&2
      return 1
    fi
  done <<< "$repos"
}

# Without --force, so uncommitted work stops the clean instead of going with the
# folder. The feat/<slug> branches stay: commits on them may not be pushed yet.
remove_worktree_set() {
  local slug="$1" repos name dest
  repos="$(config_repos)" || return 1
  while IFS= read -r name; do
    dest="$(worktree_path "$slug")/repos/$name"
    [[ -e "$dest/.git" ]] || continue
    git -C "$ROOT/repos/$name" worktree remove "$dest" || return 1
  done <<< "$repos"
}

# Everything clean undoes, in the order that lets a failed clean run again:
# the checks first, the teardown while the worktrees exist, the slot last.
clean_worktree_set() {
  local slug="$1"
  refuse_dirty_worktrees "$slug" || return 1
  teardown_env "$slug" || return 1
  remove_worktree_set "$slug" || return 1
  free_slot "$slug"
}

# Everything a session needs in a slug's checkouts, safe to run again on a set
# that already exists. Every worktree is ready before any envSetup runs, so a
# setup may read a neighbour's checkout.
prepare_worktree_set() {
  local slug="$1" repos name dest
  repos="$(config_repos)" || return 1
  while IFS= read -r name; do
    dest="$(worktree_path "$slug")/repos/$name"
    ensure_worktree "$ROOT/repos/$name" "$dest" "$slug" || return 1
    copy_files "$name" "$ROOT/repos/$name" "$dest" || return 1
    install_dependencies "$slug" "$name" "$dest" || return 1
  done <<< "$repos"
  setup_env "$slug"
}

# The checkout a ticket runs in, from its target repo ("workspace" or
# "repos/<name>"). A worktree set holds no workspace, and scripts and docs have
# one writer, so a workspace ticket refuses to run with a worktree set.
target_checkout() {
  local target_repo="$1"
  if [[ -z "${RALPH_WORKTREE:-}" ]]; then
    if [[ "$target_repo" == "workspace" ]]; then
      printf '%s' "$ROOT"
      return 0
    fi
    printf '%s/%s' "$ROOT" "$target_repo"
    return 0
  fi
  if [[ "$target_repo" == "workspace" ]]; then
    printf 'ralph-once: a workspace ticket runs only on the main checkout, and RALPH_WORKTREE is %s\n' "$RALPH_WORKTREE" >&2
    return 1
  fi
  if [[ ! -d "$RALPH_WORKTREE/$target_repo" ]]; then
    printf 'ralph-once: no checkout at %s/%s\n' "$RALPH_WORKTREE" "$target_repo" >&2
    return 1
  fi
  printf '%s/%s' "$RALPH_WORKTREE" "$target_repo"
}
