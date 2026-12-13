<!--
Claiming a name? One PR adds exactly one file: domains/<yourname>.json
See CONTRIBUTING.md. The automated check posts a pass/fail comment — fix
anything it flags and push again.

Changing the automation, Worker, site, or docs instead? Delete the "Claim"
sections and fill in "Code or docs change" at the bottom.
-->

## Claim

Name claimed: `____.devis.im`

## Checklist

- [ ] This PR adds (or edits/deletes) **exactly one** file under `domains/`.
- [ ] The filename is lowercase `[a-z0-9-]`, no leading/trailing hyphen.
- [ ] `owner.github` is **my** GitHub username (matches the author of this PR).
- [ ] The file validates against [`schema.json`](../schema.json) (kept `"$schema": "../schema.json"` at the top).
- [ ] The name is not already taken and is not in [`reserved.json`](../reserved.json).
- [ ] I used `CNAME` **or** `A`/`AAAA`, not both.
- [ ] I did **not** put my private forwarding email anywhere in the file. (`owner.email`, if set, is a *public* contact only.)

## Notes (optional)

<!-- Anything a reviewer should know. Never paste your forwarding address here. -->

---

## Code or docs change

<!-- Only for PRs that are not a name claim. -->

**Summary:** <!-- what changed and why -->

**Type:** <!-- feat · fix · refactor · docs · chore · ci · build · test -->

- [ ] Specs added or updated, and passing (`bundle exec rspec`, `cd worker && npm test`).
- [ ] Linter clean (`bundle exec standardrb`, `cd worker && npm run typecheck`).
- [ ] Docs updated if behaviour, config or commands changed (README, `docs/`, `.env.example`).
- [ ] `CHANGELOG.md` `Unreleased` entry added for user-facing changes.
- [ ] No secrets, tokens, or forwarding addresses anywhere in the diff.
