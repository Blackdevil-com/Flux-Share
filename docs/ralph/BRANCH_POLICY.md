# FluxShare — Ralph Loop Branch Policy

**Priority:** This policy overrides ALL autonomous execution instructions, prompts, and loop iterations.

---

## 1. Protected & Untouchable Branches

The following existing branches MUST NEVER be modified, committed to, rebased, deleted, renamed, or force-pushed by any Ralph session:

- `master` *(long-term stable branch)*
- `clone` *(current temporary integration baseline at `0f8a3c0`)*
- `docs/fluxshare-project-audit` *(completed Phase 0 audit at `0c2563c`)*
- `test/android-baseline` *(completed Phase 1 Android baseline at `3567afb`)*
- `docs/ralph-loop-integration` *(completed Ralph workflow setup at `dbed255`)*

Any future approved `main` or `dev` branch must also be added to this protected list.

---

## 2. One Branch = One Ralph Session

- Every Ralph Loop session operates on **EXACTLY ONE** dedicated development branch.
- The loop may complete multiple small, atomic tasks that belong to the active branch's scope.
- The loop MUST NOT switch to another task's branch during an active session.
- The loop MUST NOT begin a new feature, refactor, or platform implementation on the same branch.

### Branch Naming Conventions

| Work Type | Format | Example |
|---|---|---|
| New feature | `feature/short-description` | `feature/adaptive-ucb1-scheduler` |
| Bug fix | `fix/short-description` | `fix/peer-discovery-timeout` |
| Cross-platform | `platform/os-name` | `platform/windows-support` |
| Refactor | `refactor/short-description` | `refactor/platform-abstraction` |
| Performance | `perf/short-description` | `perf/adaptive-peer-concurrency` |
| Testing | `test/short-description` | `test/android-baseline` |
| Documentation | `docs/short-description` | `docs/ralph-loop-integration` |
| Security | `security/short-description` | `security/local-network-hardening` |

---

## 3. Pre-Iteration Git Checks

Before every iteration, the agent MUST verify:

1. `git branch --show-current` matches the single active branch defined in `docs/ralph/PRD.md`.
2. `git status` shows no unexpected unrelated or user-owned uncommitted changes.
3. No protected branch (`master`, `clone`, `docs/fluxshare-project-audit`) is checked out.

If the active branch does not match, or unexpected uncommitted changes exist, **STOP immediately** and mark the current task `BLOCKED` in `docs/ralph/PRD.md`.

---

## 4. Forbidden Git Operations

- **NEVER** merge any branch automatically (`git merge`, PR auto-merge).
- **NEVER** commit directly to `master`, `clone`, `main`, or `dev`.
- **NEVER** force-push (`git push --force` / `--force-with-lease`).
- **NEVER** run `git reset --hard`, `git clean -fd`, or discard uncommitted changes without explicit human permission.
- **NEVER** stash or overwrite user modifications.
- **NEVER** combine unrelated tasks or fixes into one branch.

---

## 5. Mandatory Automatic Push After Every Commit

**Every successful commit MUST be followed by an automatic push of that committed branch to `origin`.**

Required sequence for every commit:

1. Verify the current branch matches the active task branch (never a protected branch).
2. Inspect changes and stage only intended files.
3. Run the required validation checks.
4. Create the commit with a clear message.
5. Immediately push **only the branch that was just committed** to `origin` (`git push -u origin <active-branch>` or `git push origin <active-branch>`).
6. Verify that the remote branch points to the new commit (`git ls-remote --heads origin <active-branch>`).
7. Report both the commit hash and the remote push verification.

Safety rules:

- **NEVER** force-push.
- **NEVER** overwrite divergent remote history.
- **NEVER** silently skip a failed push — if a push fails, report the exact reason and **STOP** for user intervention.
- **NEVER** push unrelated branches during an ordinary commit.
- **Do NOT** install a Git `post-commit` hook that could push unvalidated intermediate commits; pushing is an explicit mandatory step in the documented workflow.
- Preserve all branch isolation and protected-branch rules; never automatically merge or delete branches.

---

## 6. Session Completion Hand-Off

When all tasks in `docs/ralph/PRD.md` for the active branch are `DONE` or `BLOCKED`:

1. Review the complete diff against the base branch (`git diff <base>..HEAD`).
2. Confirm no unrelated files, secrets, or large build artifacts are staged or committed.
3. Generate a Branch Completion Report.
4. **STOP** and wait for human review and manual merge approval.
