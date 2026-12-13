# Changelog

All notable changes to the devis.im registry automation, schema and Worker are
documented here. Individual name claims (`domains/*.json`) are not listed — the
git history of `domains/` is their record.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).
No version has been tagged yet; everything shipped so far sits under `Unreleased`.

## [Unreleased]

### Added

- Claim registry: one `domains/<name>.json` per name, validated against `schema.json`, with `reserved.json` for names that can't be claimed.
- Validation Action (`validate.yml` + `scripts/validate-claim.rb`): one file per PR, filename = name, owner = PR author, reserved/taken checks, per-owner cap of 2 names, record sanity (no IP CNAMEs, public IPs only, no `URL` records yet). Posts one sticky pass/fail comment.
- Provisioning Action (`provision.yml` + `scripts/provision.rb`): idempotent Cloudflare DNS reconcile on merge, teardown on delete, and a PR comment (with QR code) linking the private email form when `email.enabled`.
- Email-intake Worker (`worker/`) at `claim.devis.im`: GitHub OAuth ownership proof, Turnstile, verified destination address, routing rule created only once the destination is verified. Stores nothing.
- Landing page for the apex `devis.im` (`site/`).
- Weekly blocklist monitor (`blocklist.yml` + `scripts/blocklist-check.rb`) and operator runbooks for abuse triage and email reputation.
- Repo standards: code of conduct, changelog, `.editorconfig`, `.gitattributes`, Standard Ruby linting, CI, Dependabot, pinned tool versions, `.env.example`, architecture/configuration/deployment docs.

[Unreleased]: https://github.com/cdrrazan/denizens/commits/main
