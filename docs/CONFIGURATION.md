# Configuration

Every setting the automation reads, where it is set, and whether it's required.
No value here is a secret; secrets are only ever named, never written down.

## GitHub repository settings

Set under **Settings → Secrets and variables → Actions**.

| Name | Kind | Used by | Required | Purpose |
| --- | --- | --- | :-: | --- |
| `CF_API_TOKEN` | secret | `provision.yml` | ✅ | Cloudflare token scoped to devis.im: **Zone → DNS → Edit** and **Zone → Email Routing Rules → Edit**. |
| `CF_ZONE_ID` | secret | `provision.yml` | ✅ | Cloudflare zone ID of devis.im. |
| `CF_ACCOUNT_ID` | secret | `provision.yml` | — | Passed to the job; `provision.rb` does not read it today. |
| `EMAIL_FORM_URL` | variable | `provision.yml` | — | Public URL of the email form, linked in the post-merge comment. Unset → no comment. |
| `GITHUB_TOKEN` | built-in | all workflows | ✅ | Reads PR files, posts the validation/email comments, opens blocklist issues. |

Branch protection on `main` requires the `validate`, `rspec` and `worker` checks
and one approval (review is requested from `@cdrrazan` via `CODEOWNERS`).

## Script environment (`scripts/*.rb`)

The workflows set these. To run a script locally, copy
[`.env.example`](../.env.example) to `.env` and export it.

| Variable | Script | Required | Default | Purpose |
| --- | --- | :-: | --- | --- |
| `ZONE_NAME` | provision, blocklist | — | `devis.im` | Apex zone to act on / check. |
| `REPO` | all | — | — | `owner/repo` for GitHub API calls. |
| `GH_TOKEN` | all | — | — | GitHub token. Without it (or `REPO`), comments and issues are skipped. |
| `CF_API_TOKEN` | provision | ✅ | — | See above. Missing → the run aborts. |
| `CF_ZONE_ID` | provision | ✅ | — | See above. Missing → the run aborts. |
| `BEFORE_SHA` | provision | — | — | Start of the push range. Empty or all zeros → every domain file is treated as added. |
| `AFTER_SHA` | provision | — | `HEAD` | End of the push range. |
| `EMAIL_FORM_URL` | provision | — | — | See above. |
| `CHANGED_FILES_JSON` | validate | ✅ | — | Path to a JSON array of `{filename, status}` for the PR. |
| `PR_AUTHOR` | validate | ✅ | — | PR author login; must equal `owner.github`. |
| `BASE_SHA` | validate | — | — | PR base commit, to read the prior state of edited or deleted files. Always set in CI: empty means the taken-name and owner checks can't see the existing file. |
| `PR_NUMBER` | validate | — | — | PR to post the sticky comment on. |
| `COMMENT_PATH` | validate | — | `comment.md` | Where the comment body is written. |

## Policy constants

| Constant | Where | Value | Meaning |
| --- | --- | --- | --- |
| `MAX_NAMES_PER_OWNER` | `scripts/validate-claim.rb` | `2` | Names one `owner.github` may hold. Edits to existing files are exempt. |
| reserved names | `reserved.json` | list | Names that can't be claimed (DNS infra, RFC 2142 roles, brand words). |
| claim contract | `schema.json` | JSON Schema draft-07 | What a claim file may contain. Change it together with the README field table and `CONTRIBUTING.md`. |

## Worker (`worker/`)

Non-secret values live in [`worker/wrangler.toml`](../worker/wrangler.toml) under `[vars]`:

| Variable | Purpose |
| --- | --- |
| `ZONE_NAME` | Zone the routing rules are created in (`devis.im`). |
| `GH_RAW_BASE` | Base URL for reading merged claims from `main`. |
| `ALLOWED_ORIGIN` | CORS origin of the form (`https://claim.devis.im`). |
| `GH_CLIENT_ID` | Public client ID of the GitHub OAuth App. Also set in `worker/public/index.html`. |

Secrets, set with `wrangler secret put <NAME>` (locally in `worker/.dev.vars`,
template in [`worker/.dev.vars.example`](../worker/.dev.vars.example)):

| Secret | Purpose |
| --- | --- |
| `CF_API_TOKEN` | Same scopes as above **plus Account → Email Routing Addresses → Edit**. |
| `CF_ACCOUNT_ID` | Account that owns the destination addresses. |
| `CF_ZONE_ID` | Zone ID of devis.im. |
| `TURNSTILE_SECRET` | Server-side Turnstile key. |
| `GH_CLIENT_SECRET` | GitHub OAuth App client secret. |

The form (`worker/public/index.html`) also hard-codes the Turnstile **site key**
and `WORKER_URL` (`https://api.devis.im`).
