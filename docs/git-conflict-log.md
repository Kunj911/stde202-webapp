<div align="center">

# Git Merge Conflict Log

**Deliberate README conflict between two monitoring branches — reproduced, resolved and verified**

[![Conflict](https://img.shields.io/badge/conflict-README.md%20%C2%B7%20UU-D22128?logo=git&logoColor=white)](#)
[![Resolved](https://img.shields.io/badge/resolved-dce6d2e-2ea44f?logo=git&logoColor=white)](#)
[![PR](https://img.shields.io/badge/merged-PR%20%235-8250df?logo=github&logoColor=white)](https://github.com/Kunj911/stde202-webapp/pull/5)
[![Evidence](https://img.shields.io/badge/evidence-captured-0b5cad?logo=readthedocs&logoColor=white)](evidence/phase5-git-conflict.txt)

[README](../README.md) · [Security](security.md) · [Troubleshooting](troubleshooting.md) · [Report](report/report.md) · [Raw transcript](evidence/phase5-git-conflict.txt)

</div>

---

| Field | Value |
|---|---|
| **Date (UTC)** | 2026-12-23T08:36:22Z |
| **Repository** | <https://github.com/Kunj911/stde202-webapp> |
| **Branches involved** | `feature/health-monitor` (HEAD `ce3ab38`) and `main` (`8b3cf53`, containing PR #4 from `docs/monitoring-runbook`) |
| **Conflicting file** | `README.md` |
| **Resolution commit** | `dce6d2e` — `merge: resolve README monitoring conflict keeping both docs` |
| **Merged via** | Pull Request #5 — <https://github.com/Kunj911/stde202-webapp/pull/5> |
| **Raw captured transcript** | [`docs/evidence/phase5-git-conflict.txt`](evidence/phase5-git-conflict.txt) |

## 1. Why the conflict happened

`docs/readme-architecture` (PR #3) merged the expanded README into `main`. Two follow-up changes then touched the **same line** of the monitoring section:

| Branch | Commit | Change to `README.md` |
|---|---|---|
| `docs/monitoring-runbook` → merged to `main` via PR #4 | `78293e9` `docs(monitor): expand monitoring cron schedule and runbook notes` | Rewrote the cron bullet as "Cron and runbook" with general runbook text and a link to `docs/evidence/` |
| `feature/health-monitor` | `ce3ab38` `docs(monitor): document health check thresholds, cron and test evidence` | Rewrote the same cron bullet with implementation details and a link to `docs/evidence/phase4-health-tests.txt` |

```mermaid
%% Branch divergence and conflict resolution between PR #4 and PR #5
gitGraph
    commit id: "b915e30 (PR #3)"
    branch docs/monitoring-runbook
    commit id: "78293e9 (README cron)"
    checkout main
    branch feature/health-monitor
    commit id: "f71578a (health_check.sh)"
    commit id: "ce3ab38 (README cron)"
    checkout main
    merge docs/monitoring-runbook id: "8b3cf53 (PR #4)"
    checkout feature/health-monitor
    merge main id: "dce6d2e (conflict resolved)"
    checkout main
    merge feature/health-monitor id: "ba34f3f (PR #5)"
```

Both branches had diverged from the same parent (`b915e30`). Git cannot auto-merge two different replacements of the same line, so it stops with a content conflict and leaves conflict markers in the working tree. The feature branch also carried the actual `scripts/health_check.sh`, its test evidence, and its monitoring commits while `main` carried the runbook wording.

## 2. Reproduction and conflict markers

From the repository root, with `feature/health-monitor` checked out and `main` updated:

```bash
git switch feature/health-monitor
git merge main
```

Observed output:

```text
Auto-merging README.md
CONFLICT (content): Merge conflict in README.md
Automatic merge failed; fix conflicts and then commit the result.
```

`git status --short --branch`:

```text
## feature/health-monitor...origin/feature/health-monitor
UU README.md
```

`git diff --name-only --diff-filter=U`:

```text
README.md
```

`git log --merge --oneline -- README.md`:

```text
78293e9 docs(monitor): expand monitoring cron schedule and runbook notes
ce3ab38 docs(monitor): document health check thresholds, cron and test evidence
```

Conflict markers left by Git (README.md lines 193–197):

```text
<<<<<<< HEAD
- **Cron:** `/etc/cron.d/webapp-healthcheck` runs the script every 5 minutes as the unprivileged `appuser` and appends results to `/var/log/webapp/health_check.log`. The health-monitor test run verified exit codes `0` (OK), `1` (WARN thresholds) and `2` (HTTP failure and disk CRIT) — see [`docs/evidence/phase4-health-tests.txt`](docs/evidence/phase4-health-tests.txt).
=======
- **Cron and runbook:** `/etc/cron.d/webapp-healthcheck` schedules the check every 5 minutes as `appuser`; cron output is suppressed because the script writes structured results to `/var/log/webapp/health_check.log`. Threshold overrides and exit-code semantics are summarised above; captured evidence is stored under [`docs/evidence/`](docs/evidence/).
>>>>>>> main
```

| Marker | Meaning in this conflict |
|---|---|
| `<<<<<<< HEAD` | Start of **our** side — the `feature/health-monitor` version |
| `=======` | Separator between the two versions |
| `>>>>>>> main` | End of **their** side — the version merged in from `main` |

> [!TIP]
> `git log --merge --oneline -- <file>` lists exactly the commits from each side that touched the conflicted file. It is the fastest way to understand *why* the same lines changed before editing.

## 3. Resolution

The two changes were complementary, not contradictory: the feature branch had the concrete exit-code test evidence and the runbook branch had the operational wording. Both were kept in a single edited bullet, and all markers were removed:

```markdown
- **Cron and runbook:** `/etc/cron.d/webapp-healthcheck` schedules the check every 5 minutes as the unprivileged `appuser` and appends structured results to `/var/log/webapp/health_check.log` (cron stdout/stderr are suppressed). The health-monitor test run verified exit codes `0` (OK), `1` (WARN thresholds) and `2` (HTTP failure and disk CRIT); threshold overrides are listed above. See captured evidence in [`docs/evidence/phase4-health-tests.txt`](docs/evidence/phase4-health-tests.txt).
```

Commands used to resolve and complete the merge:

```bash
# Edit README.md to combine both versions and remove all markers
grep -nE '^(<<<<<<<|=======|>>>>>>>)' README.md   # no output = no markers remain
git add README.md
git commit -m "merge: resolve README monitoring conflict keeping both docs"
git push origin feature/health-monitor
```

Resulting merge commit:

```text
commit dce6d2e...
Merge: ce3ab38 8b3cf53
    merge: resolve README monitoring conflict keeping both docs
```

`feature/health-monitor` was then merged to `main` through PR #5 (`mergeCommit ba34f3f`), with the resolution commit included in the PR history.

## 4. Verification after resolution

- `grep -nE '^(<<<<<<<|=======|>>>>>>>)' README.md` returned no matches.
- `git status --short --branch` showed a clean branch after committing (no `UU` or unmerged paths).
- The README monitoring section retained both the runbook/cron wording and the concrete exit-code test evidence link.
- PR #5 was merged on GitHub: state `MERGED`, URL <https://github.com/Kunj911/stde202-webapp/pull/5>.

> [!IMPORTANT]
> A resolved conflict is not finished until the merge commit exists and `git status` shows no unmerged paths. Always check for leftover markers before `git add`.

## 5. What was learned / prevention

- Frequent small PRs make conflicts small, but README sections that multiple branches edit are still a hotspot. Announce ownership of a section or split long-lived features into separate documentation files (`docs/security.md`, `docs/troubleshooting.md`) to reduce collisions.
- Always run `git fetch origin` and merge/rebase `main` before opening a PR; this surfaces conflicts locally while context is fresh rather than in review.
- Read both sides before resolving: here the conflict was a classic "both improved the same sentence" case, so dropping either side would have lost useful information. The resolution keeps the operational runbook wording plus the concrete test evidence.
- After resolving, check for leftover markers and run `git diff --check` before committing.

---

<div align="center">
<sub>STDE202 DevOps 1 · Git conflict log · <a href="../README.md">Back to README</a></sub>
</div>
