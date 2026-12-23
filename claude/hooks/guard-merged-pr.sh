#!/usr/bin/env bash
[ -z "$BASH_VERSION" ] && exec bash "$0" "$@"
# PreToolUse guard for Bash: refuse `git push` / `gh pr create` from a branch whose PR is
# already merged (stale branch). Cut a new branch from origin/<default> instead.
#
# Uses `gh pr list --head <branch> --state all` (API call, not the cached `gh pr view`).
# Allows when: detached HEAD, protected/default branch, an OPEN PR exists, no PR found,
# or gh/network is unavailable (fail open).

input=$(cat)
cmd=$(printf '%s' "$input" | jq -r '.tool_input.command // empty')
[ -z "$cmd" ] && exit 0

protected=${CLAUDE_PROTECTED_BRANCHES:-main master}

# First non-flag word after `git` (skips -C <dir>, -c <k=v> and other global flags).
git_subcmd() {
  while [ $# -gt 0 ]; do
    case "$1" in
      -C|-c|--git-dir|--work-tree|--namespace|--super-prefix|--config-env) shift 2 ;;
      -*) shift ;;
      *) printf '%s' "$1"; return ;;
    esac
  done
}

hit=0
pushed=""
split_cmd=${cmd//\\$'\n'/ }
split_cmd=${split_cmd//\$\(/$'\n'}
while IFS= read -r seg; do
  # shellcheck disable=SC2086
  set -f
  set -- $seg
  set +f
  # drop quotes and a leading ( or { so `git push origin "main"` / `(git push ...)` are seen plainly
  args=()
  for w in "$@"; do w=${w#[\(\{]}; w=${w//[\"\']/}; [ -n "$w" ] && args+=("$w"); done
  [ ${#args[@]} -gt 0 ] || continue
  set -- "${args[@]}"
  # skip VAR=x assignments, wrappers/keywords (up to the git or shell they run) and `sh -c`
  while [ $# -gt 0 ]; do
    case "${1##*/}" in
      [A-Za-z_]*=*) shift ;;
      env|command|exec|sudo|nohup|time|timeout|nice|stdbuf|setsid|xargs|eval|if|then|elif|else|while|until|do|'!'|pwsh|powershell|cmd)
        shift
        while [ $# -gt 0 ]; do
          case "${1##*/}" in git|sh|bash|zsh|dash) break ;; *) shift ;; esac
        done ;;
      sh|bash|zsh|dash)
        shift
        while [ $# -gt 0 ]; do
          case "$1" in
            --*) shift ;;
            -*c*) shift; break ;;
            -*) shift ;;
            *) break ;;
          esac
        done ;;
      *) break ;;
    esac
  done
  case "${1##*/}" in
    git)
      case "$(git_subcmd "${@:2}")" in
        push)
          hit=1
          # first non-flag word after `push` is the remote, the next is the refspec
          seen=0; n=0
          for w in "$@"; do
            if [ "$seen" = 0 ]; then [ "$w" = push ] && seen=1; continue; fi
            case "$w" in -*) continue ;; esac
            n=$((n + 1))
            if [ "$n" = 2 ]; then w=${w#+}; pushed=${w##*:}; fi
          done ;;
      esac ;;
    gh)  case " $* " in *" pr create"*) hit=1 ;; esac ;;
  esac
done <<EOF
$(printf '%s\n' "$split_cmd" | tr ';&|`()' '\n\n\n\n\n\n')
EOF
[ "$hit" = 1 ] || exit 0

command -v gh >/dev/null 2>&1 || exit 0
branch=$(git rev-parse --abbrev-ref HEAD 2>/dev/null) || exit 0
[ -n "$pushed" ] && [ "$pushed" != HEAD ] && branch=${pushed#refs/heads/}
[ -z "$branch" ] && exit 0
[ "$branch" = HEAD ] && exit 0
for b in $protected; do [ "$branch" = "$b" ] && exit 0; done

tmo=$(command -v timeout || command -v gtimeout || true)
states=$(${tmo:+$tmo 8} gh pr list --head "$branch" --state all --limit 5 --json state -q '.[].state' 2>/dev/null) || exit 0
printf '%s\n' "$states" | grep -q '^OPEN$' && exit 0
printf '%s\n' "$states" | grep -q '^MERGED$' || exit 0

reason="Branch '$branch' already has a merged PR. Cut a new branch from origin/<default> (git fetch origin <default>; git switch -c <new> origin/<default>) and carry the new commits over instead of pushing or opening a PR from the stale branch."
jq -cn --arg r "$reason" '{hookSpecificOutput:{hookEventName:"PreToolUse",permissionDecision:"deny",permissionDecisionReason:$r}}'
