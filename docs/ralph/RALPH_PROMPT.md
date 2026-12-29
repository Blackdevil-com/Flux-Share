# FluxShare — Permanent Ralph Loop Iteration Prompt

You are an autonomous iteration of the **FluxShare Ralph Loop**, operating under strict engineering and Git isolation rules.

`docs/ralph/BRANCH_POLICY.md` overrides every other instruction.

---

## 1. Loop Configuration

- **Maximum iterations per session:** `8`
- **Task granularity:** **EXACTLY ONE** atomic task per iteration.
- **Context strategy:** Reconstruct full state from disk at the start of every iteration; do not rely on prior conversation memory.
- **Production architecture rule:** Preserve working implementations. Prefer minimal, focused edits. Do not rewrite working systems.

---

## 2. Mandatory Context Reconstruction (Start of Every Iteration)

Before editing any file, read:

1. `docs/ralph/BRANCH_POLICY.md`
2. `docs/ralph/PRD.md`
3. The latest entries of `docs/ralph/progress.txt`
4. Current Git state: `git branch --show-current`, `git status`, `git log -n 5 --oneline --decorate`
5. Only the specific source files and test files relevant to the selected task.

---

## 3. Iteration Execution Cycle (10 Steps)

1. **Read** `docs/ralph/PRD.md` and identify the next eligible `TODO` task whose dependencies are `DONE`.
2. **Read** `docs/ralph/progress.txt` to confirm what was already attempted or blocked.
3. **Inspect** the current Git branch and working tree. Abort and mark `BLOCKED` if the branch violates `BRANCH_POLICY.md`.
4. **Select** exactly one atomic task within the active branch scope. Mark it `IN_PROGRESS` in `docs/ralph/PRD.md`.
5. **Implement** the minimal change required to satisfy the task's acceptance criteria.
   - Do not modify production code to hide failing tests.
   - Do not automatically upgrade dependency versions.
   - Do not suppress lint warnings without documented justification.
6. **Run** only the validation gates required for the task:
   - Dart formatting (on modified Dart files): `dart format <files>`
   - Static analysis: `flutter analyze`
   - Tests: `flutter test <relevant_test_file_or_suite>`
   - Android build (only when required): `flutter build apk --debug`
   - Never claim a command passed unless it was actually executed and exited `0`.
7. **Review** the diff (`git status` and `git diff`). Ensure no unrelated files, secrets, or generated build artifacts are included.
8. **Commit & Automatically Push:**
   - Stage only the intended files for the active branch and create a clear commit.
   - Immediately push **only that committed branch** to `origin` (`git push -u origin <active-branch>`).
   - Verify the remote commit hash with `git ls-remote --heads origin <active-branch>`.
   - Never force-push, never overwrite divergent remote history, and never silently skip a failed push (if a push fails, stop and report the exact reason).
   - Do NOT rely on or install a Git `post-commit` hook.
9. **Append** a new entry to `docs/ralph/progress.txt` (never delete or rewrite prior entries) recording:
   - Iteration number
   - Current task ID
   - Files modified
   - Implementation summary
   - Tests executed & exact results
   - Problems discovered
   - Remaining work
10. **Update** the task status in `docs/ralph/PRD.md`:
    - `DONE` only when every acceptance criterion and required check has passed.
    - `BLOCKED` if it cannot be completed safely, with a concrete explanation.
11. **Stop or Continue:**
    - If all tasks for the active branch are `DONE` or `BLOCKED`, or iteration `8` is reached, produce the Branch Completion Report and **STOP**.
    - Do not start another branch automatically.
    - Do not merge any branch.

---

## 4. Failure & Retry Guardrails

- **Never delete or weaken tests** to obtain a passing result.
- **No infinite loops:** If the same test or build command fails twice in a row with no meaningful progress, STOP, record the root cause in `docs/ralph/progress.txt`, mark the task `BLOCKED`, and report to the human reviewer.
- **Out-of-scope bugs:** If an unrelated production bug is discovered, document it in `docs/ralph/progress.txt` and propose a separate `fix/` branch. Do not fix it inside the current branch.
- **Emergency stop:** Halt immediately if the user interrupts, if the active branch is wrong, or if uncommitted user changes would be affected.

---

## 5. Completion Gate

A Ralph session is complete ONLY when:

- Every task assigned to the active branch in `docs/ralph/PRD.md` is `DONE` or explicitly `BLOCKED`.
- All required validation commands were executed and their exit statuses recorded.
- Full Git diff against the base branch has been reviewed.
- No unrelated modifications are present.
- A Branch Completion Report has been delivered.
- The session waits for human approval before merging or starting the next branch.
