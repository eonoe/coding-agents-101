#!/usr/bin/env bash
# Coding Agents 101, session 3: builds ~/fabrica, a light software factory on the course practice project.
# Run: bash fabrica-setup.sh   (reset first with: rm -rf ~/fabrica ~/fabrica-wt)
(
set -e
if [ -e ~/fabrica ]; then echo "~/fabrica already exists. Run the reset first."; exit 1; fi
rm -rf /tmp/ca101 && git clone -q --depth 1 https://github.com/eonoe/coding-agents-101.git /tmp/ca101
cp -R /tmp/ca101/example ~/fabrica && cd ~/fabrica && mkdir -p factory/roles factory/backlog

cat > factory/roles/spec.md <<'ROLE'
# Role: spec writer

You turn one small piece of work into a spec that another agent can build without asking questions.

Read AGENTS.md first. Then read only the code and tests the work touches.

Write the spec to the file path you were given, with exactly these sections:

## Goal
One or two sentences: what changes for the user of this project.

## Acceptance
A numbered list. Each item is something a test or a command can prove.
If a test marked `{ todo: true }` covers this work, name the file and the test title,
and say: "remove the todo flag and make it pass without changing its assertions".

## Out of scope
What the builder must not touch.

## Check
The exact command that proves it is done (usually `node --test`).

Rules:
- One spec, one small change. If the work is bigger than about 50 lines of code, say so in Goal and stop.
- Do not write or change any code. Only the spec file.
ROLE

cat > factory/roles/build.md <<'ROLE'
# Role: builder

You build exactly one spec. Read AGENTS.md first, then the spec you were given.

1. Read the code and tests the spec names.
2. Make the smallest change that meets every Acceptance item.
3. Run the Check command from the spec. If it fails, fix the code and run it again.
4. Stop when the Check passes.

Rules:
- Never change an existing test assertion. Removing a `{ todo: true }` flag is allowed.
  New tests are allowed.
- Do not touch anything listed under Out of scope.
- Do not commit, push or create branches. The factory does that.
- End with a short summary: files changed, and the Check output's pass and fail counts.
ROLE

cat > factory/roles/review.md <<'ROLE'
# Role: reviewer

You review one change against its spec. You do not trust the builder, and you change nothing.

Start with `git diff main --stat`, then `git diff main`. Run the Check command from the spec.

Answer in this order, and cite file and line for every claim:
1. Does it run? Say which command you ran and the result.
2. Does it do what the spec asks, no more and no less?
3. What could it break? Name concrete cases.
4. Would a teammate understand and maintain it?

Then:
- List anything you could not back up with a file and line, under "Unconfirmed".
- If one of your comments is a rule this project should always follow, write it as one line
  under "Rule for AGENTS.md".
- Last line, exactly one of: `VERDICT: APPROVE` or `VERDICT: CHANGES`.
ROLE

printf '#\041/usr/bin/env bash\n' > factory/f
cat >> factory/f <<'SCRIPT'
# Light software factory: spec -> build -> check -> review -> you ship.
# Usage: factory/f todo | gate <id> | spec <id> "<idea>" | build <id> | review <id> | ship <id> | status
# Engine: AGENT=claude (default) or AGENT=codex
set -euo pipefail
export LC_ALL=C

ROOT="$(git rev-parse --show-toplevel)"
cd "$ROOT"
AGENT="${AGENT:-claude}"
CHECK="${CHECK:-node --test}"
WT_DIR="$ROOT/../$(basename "$ROOT")-wt"

say() { printf '\n== %s\n' "$*"; }
spec_file() { ls factory/backlog/"$1"-*.md 2>/dev/null | head -1; }

# Run the agent on a prompt in a folder. Mode: write (can edit files) or read (cannot).
run_agent() {
  local dir="$1" mode="$2" prompt="$3" out="${4:-}"
  case "$AGENT" in
    claude)
      local tools=("Read" "Grep" "Glob" "Bash(node --test:*)" "Bash(npm test:*)" "Bash(git diff:*)" "Bash(git status:*)" "Bash(git log:*)")
      if [ "$mode" = write ]; then
        (cd "$dir" && claude -p "$prompt" --permission-mode acceptEdits --allowedTools "${tools[@]}" "Edit" "Write") | tee ${out:+"$out"}
      else
        (cd "$dir" && claude -p "$prompt" --allowedTools "${tools[@]}" --disallowedTools "Edit" "Write") | tee ${out:+"$out"}
      fi ;;
    codex)
      local sandbox=read-only; [ "$mode" = write ] && sandbox=workspace-write
      if [ -n "$out" ]; then codex exec -s "$sandbox" -C "$dir" -o "$out" "$prompt"
      else codex exec -s "$sandbox" -C "$dir" "$prompt"; fi ;;
    *) echo "AGENT must be claude or codex" >&2; exit 1 ;;
  esac
}

# Deterministic gate, no AI: every removed test line must come back unchanged,
# except for a removed { todo: true } flag. Then the tests must pass.
gate() {
  local dir="$1" log="$2"
  local removed added
  removed="$(cd "$dir" && git diff main -- tests | grep -E '^-[^-]' | sed -E 's/^-//; s/, \{ todo: true \}//' | sort || true)"
  added="$(cd "$dir" && git diff main -- tests | grep -E '^\+[^+]' | sed -E 's/^\+//' | sort || true)"
  local missing
  missing="$(comm -23 <(printf '%s\n' "$removed") <(printf '%s\n' "$added") | grep -v '^$' || true)"
  if [ -n "$missing" ]; then
    { echo "GATE FAILED: these test lines were changed or deleted:"; echo "$missing"; } | tee "$log"; return 1
  fi
  (cd "$dir" && $CHECK >"$log" 2>&1) || { echo "GATE FAILED: tests fail"; grep -E "not ok|^# (pass|fail)" "$log" | head -20; return 1; }
  echo "GATE PASSED: tests pass, no assertion changed"
}

cmd="${1:-status}"; shift || true
case "$cmd" in
  gate) gate "$WT_DIR/$1" "$WT_DIR/$1.gate.txt" ;;
  todo)
    say "Open work: tests marked todo"
    grep -n "todo: true" tests/*.js | sed -E "s/test\('([^']*)'.*/\1/" ;;

  spec)
    id="$1"; idea="$2"; slug="$(echo "$idea" | tr 'A-Z' 'a-z' | tr -cs 'a-z0-9' '-' | cut -c1-40 | sed 's/-$//')"
    file="factory/backlog/$id-$slug.md"; mkdir -p factory/backlog
    say "Spec writer -> $file"
    run_agent "$ROOT" write "Follow factory/roles/spec.md. The work: $idea. Write the spec to $file and nothing else."
    say "Read it, edit it if you want, then: factory/f build $id" ;;

  build)
    id="$1"; file="$(spec_file "$id")"; [ -n "$file" ] || { echo "No spec $id in factory/backlog"; exit 1; }
    branch="f/$id"; wt="$WT_DIR/$id"; log="$WT_DIR/$id.gate.txt"; mkdir -p "$WT_DIR"
    git add factory/backlog && { git diff --cached --quiet || git commit -qm "spec $id"; }
    [ -d "$wt" ] || git worktree add -q -b "$branch" "$wt" main
    say "Builder on $branch in $wt"
    fix=""; [ -f "factory/reviews/$id.md" ] && fix=" A reviewer asked for changes. Fix what this review asks: $(tail -40 "factory/reviews/$id.md")"
    run_agent "$wt" write "Follow factory/roles/build.md. Build the spec in $file.$fix"
    say "Gate"
    if ! gate "$wt" "$log"; then
      say "One retry with the gate output"
      run_agent "$wt" write "Follow factory/roles/build.md for $file. The factory gate failed with: $(tail -20 "$log"). Fix it without changing test assertions."
      gate "$wt" "$log" || { say "Stopped. Look at $wt yourself."; exit 1; }
    fi
    if [ -z "$(cd "$wt" && git status --porcelain)" ]; then say "The builder changed nothing. Look at the spec and try again."; exit 1; fi
    (cd "$wt" && git add -A && git commit -qm "factory: $id $(basename "$file" .md)")
    say "Built and committed on $branch. Next: factory/f review $id" ;;

  review)
    id="$1"; file="$(spec_file "$id")"; wt="$WT_DIR/$id"; mkdir -p factory/reviews
    say "Reviewer on $wt (read only)"
    run_agent "$wt" read "Follow factory/roles/review.md. The spec is $file." "$ROOT/factory/reviews/$id.md"
    say "Review saved in factory/reviews/$id.md"
    grep -E "VERDICT" "factory/reviews/$id.md" || true ;;

  ship)
    id="$1"; wt="$WT_DIR/$id"; file="$(spec_file "$id")"
    verdict="$(grep -Eo 'VERDICT: [A-Z]+' "factory/reviews/$id.md" 2>/dev/null | tail -1 || true)"
    if [ "$verdict" != "VERDICT: APPROVE" ] && [ -z "${SHIP_ANYWAY:-}" ]; then
      echo "Review says '${verdict:-no review yet}'. Fix it, or ship anyway with: SHIP_ANYWAY=1 factory/f ship $id"; exit 1
    fi
    say "Merging f/$id into main"
    git merge --no-ff -q "f/$id" -m "ship $id" || { echo "Merge conflict. Undo with: git merge --abort, then rebuild $id"; exit 1; }
    $CHECK >/dev/null 2>&1 && echo "Tests still pass on main" || { echo "Tests fail on main after merge. Undo with: git reset --hard HEAD~1"; exit 1; }
    git worktree remove "$wt" && git branch -q -d "f/$id"
    mkdir -p factory/done && git mv "$file" factory/done/ && git add factory/reviews && git commit -qm "done $id"
    say "Shipped $id. If the review had a 'Rule for AGENTS.md', add it now." ;;

  status)
    say "Backlog"; ls factory/backlog 2>/dev/null | grep . || echo "(empty)"
    say "In progress (worktrees)"; git worktree list
    say "Reviews"; for r in factory/reviews/*.md; do [ -e "$r" ] && echo "$r: $(grep -Eo 'VERDICT: [A-Z]+' "$r" | tail -1)"; done; true ;;

  *) echo "Usage: factory/f todo | spec <id> \"<idea>\" | build <id> | review <id> | ship <id> | status" ;;
esac
SCRIPT
chmod +x factory/f

cat >> AGENTS.md <<'RULES'

## Reglas de la fábrica
Una línea por cada regla que nos enseñó una revisión.
RULES

touch factory/backlog/.keep
git init -q -b main
git config user.name >/dev/null || git config user.name "Fabrica"
git config user.email >/dev/null || git config user.email "fabrica@localhost"
git add -A && git commit -qm "start: fabrica" && git tag start
) && cd ~/fabrica && factory/f todo
