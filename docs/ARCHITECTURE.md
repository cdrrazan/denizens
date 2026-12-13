# Architecture

How the devis.im registry turns a pull request into a live subdomain and an
email alias. There is no database and no dashboard: **the `main` branch of this
repo is the state**, and four pieces of automation act on it.

## Components

| Component | Code | Runs on | Talks to |
| --- | --- | --- | --- |
| Claim files | `domains/*.json`, `schema.json`, `reserved.json` | git | — |
| Validator | `scripts/validate-claim.rb` (`Validator`) | GitHub Actions, `pull_request` | GitHub API (PR comment) |
| Provisioner | `scripts/provision.rb` (`Provisioner`) | GitHub Actions, push to `main` touching `domains/**` | Cloudflare DNS + Email Routing API, GitHub API |
| Email-intake Worker | `worker/src/index.ts` | Cloudflare Workers (`api.devis.im`) | Turnstile, GitHub OAuth + raw files, Cloudflare Email Routing API |
| Email form | `worker/public/` | Cloudflare Pages (`claim.devis.im`, `noindex`) | the Worker |
| Landing page | `site/` | Cloudflare Pages (`devis.im`) | — |
| Blocklist monitor | `scripts/blocklist-check.rb` | GitHub Actions, weekly cron | public DNS (DNSBLs), GitHub API (issue) |

```mermaid
flowchart LR
    subgraph GitHub
        PR(["PR adds domains/name.json"]) --> V["validate.yml<br/>Validator"]
        V -- "sticky comment" --> PR
        PR -- "maintainer merges" --> M[("main")]
        M --> P["provision.yml<br/>Provisioner"]
        C["blocklist.yml<br/>weekly cron"]
    end
    subgraph Cloudflare
        DNS[("DNS records<br/>name.devis.im")]
        ER[("Email Routing<br/>name@devis.im")]
        F["claim.devis.im<br/>Pages form"] --> W["api.devis.im<br/>Worker"]
    end
    P -- "reconcile / teardown" --> DNS
    P -- "teardown rule on delete" --> ER
    P -- "comment: form link + QR" --> PR
    W -- "reads merged claim" --> M
    W -- "destination + rule" --> ER
    C -- "issue on real listing" --> M
```

## Data flow

### 1. Claim (pull request)

1. Contributor adds one file, `domains/<name>.json`.
2. `validate.yml` collects the PR's changed files via the GitHub API into
   `changed.json` and runs `Validator`.
3. `Validator` checks the file against `schema.json` (via `json_schemer`) and
   enforces the policy rules the schema can't express: one file per PR, filename
   = name, name free and not reserved, `owner.github` = PR author, only the owner
   may edit or delete, at most `MAX_NAMES_PER_OWNER` (2) names per owner, and
   record sanity (no `URL` records, no IP in a `CNAME`, public IPs only).
4. It writes one sticky comment (marker `<!-- denizens-validation -->`) and
   updates it in place on every push.

### 2. Provision (merge)

1. `provision.yml` runs on push to `main` when `domains/**` changed, serialized
   by the `provision` concurrency group so merges never race on DNS.
2. `Provisioner` diffs `BEFORE_SHA..AFTER_SHA` with `--no-renames` so every file
   is its own claim event.
3. Added/modified → reconcile DNS for `<name>.devis.im`: look up existing records,
   delete stale ones, create missing ones, patch `proxied`. Re-running is a no-op.
4. Deleted → tear down every DNS record for the name and any `name@devis.im`
   routing rule.
5. Added with `email.enabled: true` → comment on the merged PR with the form
   link (and a QR code), if `EMAIL_FORM_URL` is set.
6. One bad file is logged and recorded but never stops the batch; the run exits
   non-zero at the end if anything failed.

### 3. Email setup (private, after merge)

The forwarding address **never touches this repo**. The contributor opens
`claim.devis.im`, signs in with GitHub (popup OAuth), passes Turnstile and
submits name + address. The Worker:

1. verifies the Turnstile token server-side,
2. fetches `GH_RAW_BASE/<name>.json` to confirm the claim is merged and
   email-enabled, and reads `owner.github`,
3. exchanges the OAuth code and requires the signed-in login to equal
   `owner.github` (403 otherwise),
4. creates a destination address in Cloudflare (idempotent) — a new address
   gets a verification email, and the Worker answers "click the link, then
   submit again",
5. on a submit where the destination is already verified, creates or updates
   the `name@devis.im` routing rule (idempotent),
6. stores nothing; the OAuth token is discarded.

See [`worker/README.md`](../worker/README.md) for the full flow.

### 4. Monitoring

`blocklist.yml` runs `scripts/blocklist-check.rb` every Monday at 06:00 UTC. It
queries Spamhaus DBL, SURBL and URIBL for devis.im. Resolver-blocked sentinel
answers are reported as *unknown*, never as a listing. A real listing exits 1 and
opens a tracking issue. Runbooks: [`abuse-triage.md`](./abuse-triage.md),
[`email-reputation.md`](./email-reputation.md).

## Design rules

- **Forwarding addresses never appear in the repo**, its logs, or PR comments.
- **All provisioning is idempotent**: re-running on the same name updates, never
  duplicates.
- **Every PR file is untrusted** until validation passes; the validate workflow
  uses `pull_request` (not `pull_request_target`), so fork PRs get a read-only
  token and no secrets.
- **No wildcard DNS**: an unclaimed `name.devis.im` returns NXDOMAIN.
- Ruby automation is stdlib-first (`provision.rb` and `blocklist-check.rb` need
  no gems); the Worker is the only TypeScript in the repo.
