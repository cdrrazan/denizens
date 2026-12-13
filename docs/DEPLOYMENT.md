# Deployment

devis.im has four deploy targets. The GitHub Actions deploy themselves on merge;
the three Cloudflare pieces are deployed by hand with Wrangler.

| Target | Source | Where it runs | How it deploys |
| --- | --- | --- | --- |
| Registry automation | `.github/workflows/`, `scripts/` | GitHub Actions | Automatically, from `main` |
| Email-intake Worker | `worker/src/` | Cloudflare Workers → `api.devis.im` | `cd worker && npm run deploy` |
| Email form | `worker/public/` | Cloudflare Pages project `denizens-email-form` → `claim.devis.im` | `npx wrangler pages deploy …` from the repo root |
| Landing page | `site/` | Cloudflare Pages → `devis.im` | Manual Pages project (no build) |

All Cloudflare deploys need an authenticated Wrangler (`npx wrangler login`) on
the account that owns devis.im.

## Registry automation (GitHub Actions)

Nothing to deploy: workflows on `main` are live. Before the first run, set the
repository secrets and variables listed in [`CONFIGURATION.md`](./CONFIGURATION.md)
(`CF_API_TOKEN`, `CF_ZONE_ID`, `EMAIL_FORM_URL`).

To re-run provisioning for a merge, re-run the failed **Provision claim** job;
it is idempotent and serialized by the `provision` concurrency group.

## Email-intake Worker

```sh
cd worker
npm ci
npm run typecheck && npm test
npm run deploy          # wrangler deploy, uses worker/wrangler.toml
```

Secrets are set once per environment with `wrangler secret put <NAME>` — see
[`CONFIGURATION.md`](./CONFIGURATION.md#worker-worker) and
[`worker/README.md`](../worker/README.md) for the GitHub OAuth App setup.

## Email form (Pages)

Run **from the repo root** (so Wrangler doesn't pick up the Worker's `wrangler.toml`):

```sh
npx wrangler pages deploy worker/public --project-name denizens-email-form --branch main
```

`--branch main` is required; without it the upload lands on a preview URL and
`claim.devis.im` keeps serving the old build.

## Landing page

`site/` is plain HTML with no build step. Deploy it as its own Pages project with
the build output directory `site` and the custom domain `devis.im`. Full steps in
[`site/README.md`](../site/README.md). Keep it separate from the `noindex` email
form project.

## DNS and email (one-time, already done)

devis.im is on Cloudflare with Email Routing live (MX, SPF, DKIM) and the
reserved role addresses (`abuse`, `postmaster`, `admin`, `security`) forwarding
to the operator inbox. There is no wildcard record: unclaimed names return
NXDOMAIN. The DMARC ramp and Google Postmaster setup are manual — see
[`email-reputation.md`](./email-reputation.md).
