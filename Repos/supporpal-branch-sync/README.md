# GitLab Branch Sync

Merges a source branch (`master`) forward into downstream branches
(`develop`, `staging`, `release`) of another GitLab project, whenever that
project triggers this pipeline.

> This README describes the pipeline as defined in `.gitlab-ci.proposed.yml`
> (with the allowlist). Once it replaces `.gitlab-ci.yml`, this is the
> current behaviour.

---

## How it works

```
target project                         gitlab-branch-sync (this repo)
--------------                         ------------------------------
push to master
  └─ job calls trigger API  ─────────►  sync-code job (rules: source == trigger)
                                          1. validate variables + allowlist
                                          2. clone target project with GIT_SYNC_TOKEN
                                          3. for each target branch:
                                               missing        → SKIP
                                               already merged → OK
                                               merge cleanly  → push → SYNC
                                               conflict       → FAIL (no push)
                                               push rejected  → FAIL
                                          4. exit 1 if any target FAILED
```

Properties:

- **Merge, never force.** Targets get a normal merge commit. Nothing is
  rebased or force-pushed. If someone pushes to a target while the job is
  running, the push is rejected and that target is reported as `FAIL`.
- **One sync per project at a time.** `resource_group: sync-<project path>`
  serialises runs for the same target project.
- **Conflicts are left to humans.** A conflicting target is skipped; the
  others are still synced.
- **Token never in a URL or log.** It is supplied to git through a temporary
  `GIT_ASKPASS` script that is removed on exit.

---

## Setup guide

### 1. Create the push token

Create a **project access token** on the target project (or a **group access
token** on `macallan` if several projects are synced):

| Setting | Value |
|---|---|
| Role | lowest role allowed to push to `develop`, `staging`, `release` |
| Scopes | `write_repository` only |
| Expiry | set one, and record who rotates it |

Check **Settings → Repository → Protected branches** on the target project:
the token's role must be in *Allowed to push* for every target branch,
otherwise the job reports `FAIL <branch> — push refused`.

### 2. Store the token in this project

In **gitlab-branch-sync → Settings → CI/CD → Variables**, add:

| Key | Value | Flags |
|---|---|---|
| `GIT_SYNC_TOKEN` | the token from step 1 | Masked (or Masked and hidden) |

If you mark it **Protected**, the trigger must run on a protected ref
(`master` is normally protected).

### 3. Create a pipeline trigger token

In **gitlab-branch-sync → Settings → CI/CD → Pipeline trigger tokens**, add a
token. Store it in the **target** project as a masked CI variable, for
example `SYNC_TRIGGER_TOKEN`.

### 4. Call the trigger from the target project

Add a job to the target project's `.gitlab-ci.yml` that runs after a push to
`master`:

```yaml
trigger-branch-sync:
  stage: .post
  rules:
    - if: '$CI_PIPELINE_SOURCE == "push" && $CI_COMMIT_BRANCH == "master"'
  script:
    - >
      curl --fail --silent --show-error -X POST
      -F "token=${SYNC_TRIGGER_TOKEN}"
      -F "ref=master"
      -F "variables[TARGET_GITLAB_HOST]=${CI_SERVER_HOST}"
      -F "variables[TARGET_PROJECT_PATH]=${CI_PROJECT_PATH}"
      -F "variables[SYNC_SOURCE]=master"
      "${CI_API_V4_URL}/projects/macallan%2Fgitlab-branch-sync/trigger/pipeline"
```

Notes:

- The job image needs `curl`.
- `ref=master`: the pipeline definition lives on `master` in this repo.
- Use the **trigger API with a trigger token**, as above. The `trigger:`
  keyword (multi-project pipeline) or a `CI_JOB_TOKEN` call produces
  `CI_PIPELINE_SOURCE=pipeline`, and the `sync-code` job will not run.

### 5. Test it

Trigger once by hand from your shell, then watch the pipeline in
**gitlab-branch-sync → Build → Pipelines**:

```bash
curl --fail -X POST \
  -F "token=<trigger token>" \
  -F "ref=master" \
  -F "variables[TARGET_GITLAB_HOST]=gl.owvn.org" \
  -F "variables[TARGET_PROJECT_PATH]=macallan/<project>" \
  -F "variables[SYNC_SOURCE]=master" \
  "https://gl.owvn.org/api/v4/projects/macallan%2Fgitlab-branch-sync/trigger/pipeline"
```

---

## Variables

| Variable | Required | Default | Allowed values | Purpose |
|---|---|---|---|---|
| `GIT_SYNC_TOKEN` | yes | — | — | push token (CI/CD variable, never passed in the trigger) |
| `TARGET_GITLAB_HOST` | yes | — | `gl.owvn.org` | GitLab host of the target project |
| `TARGET_PROJECT_PATH` | yes | — | `macallan/*` | target project path, e.g. `macallan/frontend` |
| `SYNC_SOURCE` | yes | — | `master` | branch merged from |
| `SYNC_TARGETS` | no | `develop staging release` | any of those three | space-separated branches merged into |
| `GIT_AUTHOR_NAME` / `GIT_AUTHOR_EMAIL` | no | `gitlab-sync` / `gitlab-sync@gitlab` | — | identity on merge commits |

To sync only some branches, pass e.g. `-F "variables[SYNC_TARGETS]=develop staging"`.

### Changing the allowlist

The allowed values are hard-coded at the top of the job script, on purpose:
trigger variables can override any CI/CD variable, but not the script text.

```sh
ALLOWED_HOST="gl.owvn.org"
ALLOWED_GROUP="macallan"
ALLOWED_SOURCES="master"
ALLOWED_TARGETS="develop staging release"
```

Widening them goes through a merge request on this repo.

---

## Reading the job log

| Line | Meaning | Action |
|---|---|---|
| `SYNC <branch> — <src> -> <new>` | merged and pushed | none |
| `OK <branch> — up to date` | source already contained in target | none |
| `SKIP <branch> — not on origin` | branch does not exist in the target project | create it, or drop it from `SYNC_TARGETS` |
| `FAIL <branch> — conflict` | merge failed; nothing pushed | merge by hand (below) |
| `FAIL <branch> — push refused` | protected branch or concurrent push | check token role / re-trigger |
| `ERROR … — not allowed` / `invalid` | allowlist rejected the input | fix the trigger variables |
| `… is required` | a required variable is missing | pass it in the trigger |

The job exits `1` if any branch `FAIL`ed, so the pipeline shows red.

---

## Troubleshooting

**Conflict on a target branch** — resolve it manually, then the next run is `OK`:

```bash
git fetch origin
git switch staging && git pull --ff-only
git merge origin/master        # resolve conflicts, commit
git push origin staging
```

**Job never starts** — check that the caller uses the trigger API (step 4)
and `ref=master`, and that a runner with tag `macallan_fe` is online.

**`git: 'sh' is not a git command`** — the runner is using the `alpine/git`
entrypoint; `image.entrypoint: [""]` must be set.

**`unable to auto-detect email address`** — `git config user.*` must run
inside the cloned `repo/` directory, after `cd repo`.

**Authentication failed** — token expired, revoked, or missing
`write_repository`; rotate it and update `GIT_SYNC_TOKEN`.

---

## Security

- `GIT_SYNC_TOKEN` can push to every target branch. Keep its scope to
  `write_repository`, give it an expiry, and rotate it if it is ever printed.
- Anyone holding the pipeline trigger token can start a sync. The allowlist
  limits what they can target; keep the trigger token in masked variables only.
- Never put a token in a git remote URL (`https://oauth2:<token>@…`); use a
  credential helper or SSH.
