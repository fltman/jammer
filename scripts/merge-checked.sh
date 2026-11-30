#!/bin/zsh
# A block goes into main only after the whole suite was green for exactly what goes in (the coordinator, 2026-11-30,
# after two merges made before it; Flimmer's checked --merge).
#
#   scripts/merge-checked.sh [--no-run] <branch>
#
# The branch's tree (its content, by hash) must have a green mark in build/precommit/green/: written by a whole-suite
# run here, or by commit-checked.sh --full for the commit it made. Without one, the whole gate (scripts/precommit.sh)
# runs on the branch, under the build lock, and the mark is written only when it exits 0 and nothing in the tree changed
# while it ran. Then main is fast-forwarded to the branch, and nothing else: no merge commit, no push. --no-run refuses
# instead of running the gate. The tree must be clean (AGENTS.md, never committed, aside).
set -u
cd "$(dirname "$0")/.."
lock_tool="$(cd .. && pwd)/the-apps/tools/with-build-lock.sh"
marks=build/precommit/green

tree_hash() { local idx; idx=$(mktemp); cp .git/index "$idx" 2>/dev/null; GIT_INDEX_FILE="$idx" git add -A -- . ':!AGENTS.md' >/dev/null 2>&1; GIT_INDEX_FILE="$idx" git write-tree; rm -f "$idx"; }
dirty() { git status --porcelain --untracked-files=all | grep -v ' AGENTS.md$'; }

if [[ "${1:-}" == "--self-test" ]]; then
  # A repository of its own, with a stub gate: no mark and a red gate, a mark for other content, and a dirty tree merge
  # nothing; a green gate, and a mark for exactly the branch's content (with a gate that would fail), merge.
  st=$(mktemp -d "${TMPDIR:-/tmp}/merge-checked-selftest.XXXXXX"); trap 'rm -rf "$st"' EXIT
  printf '#!/bin/zsh\nwhile [[ $# -gt 0 && "$1" != -- ]]; do shift; done; shift; exec "$@"\n' > "$st/nolock"; chmod +x "$st/nolock"
  failed=0
  for case in red other-mark dirty no-run green marked; do
    rm -rf "$st/r"; mkdir -p "$st/r/scripts"; cd "$st/r"
    git init -q -b main; git config user.name "merge-checked self-test"; git config user.email "self-test@localhost"
    echo one > a.txt; echo build/ > .gitignore
    sed "s|^lock_tool=.*|lock_tool=$st/nolock|" "$OLDPWD/scripts/merge-checked.sh" > scripts/merge-checked.sh; chmod +x scripts/merge-checked.sh
    case $case in red|marked) gate='echo "precommit: NOT green"; exit 1' ;; *) gate='echo "precommit: green"' ;; esac
    printf '#!/bin/zsh\n%s\n' "$gate" > scripts/precommit.sh; chmod +x scripts/precommit.sh
    git add -A; git commit -qm start
    git switch -qc block; echo two > b.txt; git add b.txt; git commit -qm block
    mkdir -p build/precommit/green
    [[ $case == other-mark ]] && touch "build/precommit/green/$(git rev-parse main^{tree})"
    [[ $case == marked ]] && touch "build/precommit/green/$(git rev-parse block^{tree})"
    [[ $case == dirty ]] && echo three > a.txt
    opt=(); [[ $case == other-mark || $case == no-run ]] && opt=(--no-run)
    before=$(git rev-parse main)
    scripts/merge-checked.sh "${opt[@]}" block >/dev/null 2>&1; rc=$?
    after=$(git rev-parse main)
    case $case in
      green|marked) [[ $rc == 0 && $after == $(git rev-parse block) ]] || { echo "merge-checked self-test: $case didn't merge (rc $rc)"; failed=1; }
                    [[ -f "build/precommit/green/$(git rev-parse block^{tree})" ]] || { echo "merge-checked self-test: $case left no mark"; failed=1; } ;;
      *) [[ $rc != 0 && $after == $before ]] || { echo "merge-checked self-test: $case merged (rc $rc)"; failed=1; } ;;
    esac
    cd "$OLDPWD"
  done
  (( failed )) && exit 1
  echo "merge-checked self-test: a red gate, a mark for other content, --no-run without a mark, and a dirty tree merge nothing; a green gate, or a mark for exactly the branch's content, fast-forwards main"
  exit 0
fi

norun=0; [[ "${1:-}" == "--no-run" ]] && { norun=1; shift; }
branch="${1:-}"
[[ -n "$branch" && "$branch" != main ]] || { echo "usage: scripts/merge-checked.sh [--no-run] <branch>" >&2; exit 2; }
git rev-parse --verify -q "$branch^{commit}" >/dev/null || { echo "merge-checked: no branch $branch" >&2; exit 2; }
[[ -z "$(dirty)" ]] || { echo "merge-checked: the tree has changes; commit them (commit-checked.sh) or set them aside first:" >&2; dirty >&2; exit 2; }
git merge-base --is-ancestor main "$branch" || { echo "merge-checked: $branch doesn't contain main; main can only be fast-forwarded to it." >&2; exit 2; }
tree=$(git rev-parse "$branch^{tree}")
mkdir -p "$marks"
if [[ ! -f "$marks/$tree" ]]; then
  (( norun )) && { echo "merge-checked: no green whole-suite run for $branch's content ($tree); nothing merged." >&2; exit 1; }
  # The gate on exactly the branch: checked out, nothing else in the tree, held against the tree after it.
  [[ "$(git rev-parse --abbrev-ref HEAD)" == "$branch" ]] || git switch -q "$branch" || exit 2
  out="build/precommit/merge-checked.out"; mkdir -p build/precommit
  "$lock_tool" jammer --wait 7200 -- scripts/precommit.sh > "$out" 2>&1
  rc=$?
  tail -1 "$out"
  (( rc == 0 )) || { echo "merge-checked: the whole gate exited $rc on $branch; nothing merged (the log: $out)." >&2; exit 1; }
  [[ -z "$(dirty)" && "$(tree_hash)" == "$tree" ]] || { echo "merge-checked: the tree changed while the gate ran; nothing merged. Run it again." >&2; exit 1; }
  print -r -- "$(date +%Y-%m-%dT%H:%M:%S) $(git rev-parse "$branch") whole suite: $(tail -1 "$out")" > "$marks/$tree"
fi
git switch -q main && git merge -q --ff-only "$branch" && echo "merge-checked: main is at $(git log --oneline -1)"
