# Release Checklist

This checklist is the v0.2.1 release procedure. It implements the repository
profile in [PDR-0008 and PDR-0010 conformance](docs/security/decisions/PDR-0008-PDR-0010-release-conformance.md).

## Roles and authority

- The devlead prepares reviewed source, release notes, tests, and the
  attestation. Devlead does not create tags, sign, publish, or alter release
  settings.
- The maintainer independently verifies the tag, CI artifact, staged draft,
  and published state. The maintainer performs signing, draft creation, and
  promotion.
- The release workflow has read-only authority. It verifies a signed tag and
  uploads build artifacts. It never signs, creates a draft, publishes, or
  updates package registries.
- Immutable releases are enabled by the maintainer at the ceremony. The `v*`
  ruleset is admin-only. Workflow checks confirm the committed release shape
  and do not delegate release authority.

## Pre-release source and self-scan

- [ ] Version, release notes, changelog, and public documentation are reviewed
      and merged through the normal PR process.
- [ ] `make check-all`, `make bootstrap-smoke`, integration tests, and
      `make pr-final` pass from a clean checkout.
- [ ] A fresh clone passes `make check-all`.
- [ ] The maintainer performs the required deep scan with an out-of-tree
      catalog. Catalog locations, vocabulary, findings, and triage records
      remain outside the repository.
- [ ] The publish surface is inspected for protected data, internal routing
      details, local paths, and stale template material. For a visibility flip
      or history rewrite, run `limensafe audit-publish --remote origin --mode release`
      with the approved external catalog and `--visibility public_oss`.
      Require exit 0 and `summary.publish_safe` true. Check `summary.coverage`.
      Only skips within explicit ceilings can be acknowledged. Coverage
      gaps fail the gate even with zero findings.
- [ ] `LIMENSAFE_RELEASE_TAG` is set explicitly to canonical `vX.Y.Z`.
      Generic `RELEASE_TAG` is rejected.

## Maintainer setup

Use a clean `main` checkout with canonical HTTPS origin. Install Git, GitHub CLI
with release verification support, Python 3 with PyYAML, jq, GnuPG, minisign,
and Decernor 0.1.9 or newer. Set these values in the maintainer environment.

| Variable                                          | Value                                                         |
| ------------------------------------------------- | ------------------------------------------------------------- |
| `LIMENSAFE_DECERNOR_BIN`                          | Absolute path to the trusted executable                       |
| `LIMENSAFE_GPG_PRIMARY_FINGERPRINT`               | Independently approved primary fingerprint                    |
| `LIMENSAFE_PGP_KEY_ID`                            | Approved uppercase signing subkey fingerprint followed by `!` |
| `LIMENSAFE_GPG_HOMEDIR`                           | Isolated keyring outside the checkout                         |
| `LIMENSAFE_MINISIGN_KEY`                          | Private key path outside the checkout                         |
| `LIMENSAFE_TAGGER_NAME`, `LIMENSAFE_TAGGER_EMAIL` | Approved public tagger identity                               |
| `LIMENSAFE_TAG_MESSAGE_DIR`                       | Absolute external directory ending in the release tag         |

For initial identity setup, supply the approved public file through
`LIMENSAFE_MINISIGN_PUB`. Use `make release-export-pin` only when the OpenPGP
export is absent. Run `make release-validate-pin` and `make release-insert-anchors`
and review all public files in a separate commit before tagging. Stop if
existing material disagrees. Keep private keys outside Git.

## Tag and workflow artifact

The maintainer uses an absolute `LIMENSAFE_DECERNOR_BIN` and the approved
`LIMENSAFE_GPG_PRIMARY_FINGERPRINT`. The exact signing subkey and tagger
identity come from the verified tagged commit.

```sh
LIMENSAFE_RELEASE_TAG=vX.Y.Z make release-prepare-tag-message
```

- [ ] Complete and review the tag message and attribution footer before
      starting the final scan. Enable immutable releases before
      `release-preflight`, which requires them.
- [ ] Once the release pack has merged and the maintainer is ready, create
      a branch from the updated `main`. Run `make limensafe-attest` with the
      public baseline. Commit only `.limensafe/scan-attestation.json`, run
      `make limensafe-verify`, and open a separate attestation-only PR.
      The pack's squash merge changes the commit the scan must cover.
- [ ] Keep `main` frozen except for that PR until the tag is pushed. After
      checks pass, squash-merge the attestation PR and update the clean
      `main` checkout. Verify that its parent is the scanned commit and
      only the attestation changed.
- [ ] Finish within **60 minutes of the scan**, including PR checks, merge,
      `release-preflight`, `release-tag`, and `release-push-tag`. Each of
      those three targets checks freshness. If time expires or the source
      changes, stop and repeat the attestation process on the updated source.
      Do not push a tag made against an earlier commit.

```sh
LIMENSAFE_RELEASE_TAG=vX.Y.Z make release-preflight
LIMENSAFE_RELEASE_TAG=vX.Y.Z make release-tag
LIMENSAFE_RELEASE_TAG=vX.Y.Z make release-verify-tag
# Inspect the tag object and commit independently. Authorize the push separately.
LIMENSAFE_RELEASE_TAG=vX.Y.Z make release-push-tag
LIMENSAFE_RELEASE_TAG=vX.Y.Z make release-verify-remote-tag
LIMENSAFE_RELEASE_TAG=vX.Y.Z make release-verify-published-tag
LIMENSAFE_RELEASE_TAG=vX.Y.Z make release-find-run
```

- [ ] Confirm the annotated tag object, peeled commit, GitHub signature, and
      committed public identity match the independently reviewed values.
- [ ] Confirm the read-only tag workflow completed successfully for that exact
      tag object and its five native build cells.
- [ ] Set `LIMENSAFE_RELEASE_RUN_ID` and `LIMENSAFE_RELEASE_RUN_ATTEMPT` to
      the reviewed values from `release-find-run`. Use the object and commit
      recorded at push for `LIMENSAFE_EXPECTED_TAG_OBJECT` and
      `LIMENSAFE_EXPECTED_COMMIT`. Download only the verified workflow artifact.

```sh
LIMENSAFE_RELEASE_TAG=vX.Y.Z make release-download
```

The download verifies `ci-provenance.txt` inside the digest-checked archive
against the tag object, commit, run ID and attempt. This file stays out of
the staging directory and the published assets.

The release declaration closes the artifact set. It includes five raw binaries
for Linux amd64 and arm64, macOS arm64, and Windows amd64 and arm64. The
Intel macOS binary is retired. Consumer-visible Linux and Windows asset names
remain stable.

## Draft verification and promotion

The maintainer creates a draft only after downloading the verified CI artifact.
No command replaces existing assets. The publication record is created at
`$HOME/.local/state/limensafe/releases/<tag>.json`, outside the checkout, with
exclusive creation and mode `0600`.

```sh
LIMENSAFE_RELEASE_TAG=vX.Y.Z make release-create-draft
LIMENSAFE_RELEASE_TAG=vX.Y.Z make release-sign
LIMENSAFE_RELEASE_TAG=vX.Y.Z make release-export-keys
LIMENSAFE_RELEASE_TAG=vX.Y.Z make release-verify-keys
LIMENSAFE_RELEASE_TAG=vX.Y.Z make release-notes
LIMENSAFE_RELEASE_TAG=vX.Y.Z make release-verify-signatures
LIMENSAFE_RELEASE_TAG=vX.Y.Z make release-upload-provenance
LIMENSAFE_RELEASE_TAG=vX.Y.Z make release-publish
```

- [ ] The draft contains exactly the declared assets. Missing, duplicate, and
      unexpected assets stop the ceremony.
- [ ] Downloaded draft bytes match the manifests and the committed public keys,
      anchors, and release notes.
- [ ] Both minisign and OpenPGP signatures verify. OpenPGP signatures are a
      required part of this profile.
- [ ] The pre-publication record binds the verified tag object, commit,
      declaration revision, intent, release identity, asset names, sizes, and
      digests.
- [ ] Immutable-release and tag-protection preflight passes immediately before
      promotion.

## Published-state and distribution verification

```sh
LIMENSAFE_RELEASE_TAG=vX.Y.Z make release-stage-published
LIMENSAFE_RELEASE_TAG=vX.Y.Z make release-verify-registries
```

- [ ] The published release is not a draft, is immutable, retains its verified
      tag and intent, and matches the retained record byte-for-byte.
- [ ] `release-stage-published` verifies release attestations, every asset,
      manifests, signatures, committed public blobs, and the record from a
      clean staging directory. For a consumer install, verify both signatures
      on each manifest using the tagged keys, then compare the downloaded
      binary’s SHA-256 and SHA-512 digests with its exact manifest entries
      before running `limensafe version`.
- [ ] Registry verification completes in order for the Go module proxy and
      checksum database, `fulmenhq/homebrew-tap`, and `fulmenhq/scoop-bucket`.
      Each package surface uses the declared raw binary digest.

## Failure and correction

Do not bypass a failed guard, replace an asset, move a tag, reuse a published
tag, or regenerate the pre-publication record to match a changed release.
Retain the original record and treat a mismatch as an independently reviewable
failure. Retry missing provenance files with `make release-upload-provenance`
only before the record exists. If publication stopped after recording and
the release is confirmed to remain a draft, use
`scripts/release-publish.sh --resume "$LIMENSAFE_RELEASE_TAG" dist/release`.
The original record must match. Resolve unknown publication state before any
retry. A published correction requires a new release tag
and a new complete ceremony. Security incidents and suspected leaks stay out of
the public repository and follow `REPOSITORY_SAFETY_PROTOCOLS.md`.

If record creation fails and the script confirms that no record remains,
it removes its own lock. Correct the cause and retry from the unchanged draft.
If the lock remains, preserve the staging directory and reconcile the release
state and external record before proceeding. After `STATUS=COMPLETE` and
independent published verification, retain the external record, confirm
`dist/release.prepublish.lock` names that record, tag and release ID, then
remove only that marker before running `make release-clean`.
