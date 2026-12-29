# Release tooling conformance to PDR-0008 and PDR-0010

| Field                 | Value                                                   |
| --------------------- | ------------------------------------------------------- |
| Status                | Pending v0.2.1 publication and independent verification |
| Repository            | `fulmenhq/limensafe`                                    |
| Standards             | PDR-0008 and PDR-0010                                   |
| First covered release | `v0.2.1`                                                |

## Effective publication profile

`config/release/release-assets.json`, read from the verified tagged commit,
declares the canonical tag pattern, explicit stable-release intent, source
archive disclaimer, registry order, and exact asset set. v0.2.1 declares five
raw binaries. The Intel macOS binary is retired. Existing consumer names for
Linux and Windows binaries remain unchanged.

The release tag is explicit through `LIMENSAFE_RELEASE_TAG`. Generic
`RELEASE_TAG` is refused. `LIMENSAFE_DECERNOR_BIN` must identify an absolute,
regular executable of the committed minimum checker version. Tag verification
reads `tagger-identity.txt`, `signing-subkey.txt`, and the OpenPGP pin from the
signed target commit. `LIMENSAFE_GPG_PRIMARY_FINGERPRINT` names the approved
full primary fingerprint for verification, while the committed signing subkey
remains a distinct selector. The release workflow verifies those controls and builds
artifacts with read-only permissions. It creates no draft and holds no signing
material.

The maintainer creates a draft after verifying the tag and CI artifact binding,
signs manifests, reconciles the exact remote draft asset set, and reads the
draft back before publication. The retained pre-publication record is created
outside the checkout with exclusive creation, no symlink traversal, and mode
`0600`. Its default location is
`$HOME/.local/state/limensafe/releases/<tag>.json`.

Only organization administrators may bypass the protection on `refs/tags/v*`.
Creation, update, deletion, and force-push are restricted. The maintainer
independently checks `LIMENSAFE_EXPECTED_TAG_OBJECT` and
`LIMENSAFE_EXPECTED_COMMIT` against the IDs recorded at tag push.
`LIMENSAFE_PREPUBLISH_RECORD` selects an external record path.
`LIMENSAFE_RELEASE_LATEST` and `LIMENSAFE_RELEASE_PRERELEASE` must agree with
the tagged declaration when supplied.

Promotion requires immutable releases enabled at ceremony time. The ceremony
records distinct outcomes for staged-but-unpublished, publication failure, and
published-but-verification-failed. Only a post-publication read-back with the
recorded digests, release identity, tag binding, intent, signatures, and
immutability evidence is complete.

Both publication and independent staging run `gh release verify`, validate
the attestation against the release, tag and asset inventory, and run
`gh release verify-asset` for each downloaded file.

The publication script reports these outcomes. Make may map a nonzero
script exit code to its own failure code. Read the printed `STATUS` as well.

| Exit | Status                          | Meaning                                          |
| ---- | ------------------------------- | ------------------------------------------------ |
| 0    | `COMPLETE`                      | Published and verified                           |
| 1    | `NO_ACTION`                     | Stopped before promotion                         |
| 3    | `STAGED_UNPUBLISHED`            | Retained record written, no promotion attempted  |
| 4    | `PUBLICATION_FAILED`            | Promotion failed and the release remains a draft |
| 5    | `PUBLISHED_VERIFICATION_FAILED` | Published, read-back failed                      |
| 6    | `PUBLICATION_STATE_UNKNOWN`     | Promotion outcome could not be established       |

## Verification commands

```sh
# Tag and workflow artifact verification
LIMENSAFE_RELEASE_TAG=vX.Y.Z make release-preflight
LIMENSAFE_RELEASE_TAG=vX.Y.Z make release-prepare-tag-message
LIMENSAFE_RELEASE_TAG=vX.Y.Z make release-tag
LIMENSAFE_RELEASE_TAG=vX.Y.Z make release-verify-tag
LIMENSAFE_RELEASE_TAG=vX.Y.Z make release-push-tag
LIMENSAFE_RELEASE_TAG=vX.Y.Z make release-verify-remote-tag
LIMENSAFE_RELEASE_TAG=vX.Y.Z make release-verify-published-tag
LIMENSAFE_RELEASE_TAG=vX.Y.Z make release-find-run

# Maintainer-only staging and publication
LIMENSAFE_RELEASE_TAG=vX.Y.Z make release-download
LIMENSAFE_RELEASE_TAG=vX.Y.Z make release-create-draft
LIMENSAFE_RELEASE_TAG=vX.Y.Z make release-sign
LIMENSAFE_RELEASE_TAG=vX.Y.Z make release-export-keys
LIMENSAFE_RELEASE_TAG=vX.Y.Z make release-verify-keys
LIMENSAFE_RELEASE_TAG=vX.Y.Z make release-notes
LIMENSAFE_RELEASE_TAG=vX.Y.Z make release-verify-signatures
LIMENSAFE_RELEASE_TAG=vX.Y.Z make release-upload-provenance
LIMENSAFE_RELEASE_TAG=vX.Y.Z make release-publish

# Independent published-state and distribution verification
LIMENSAFE_RELEASE_TAG=vX.Y.Z make release-stage-published
LIMENSAFE_RELEASE_TAG=vX.Y.Z make release-verify-registries
```

## Distribution order

After `release-stage-published` reports complete, verify each surface in this
order.

1. Go module proxy and checksum database for `github.com/fulmenhq/limensafe`
2. `fulmenhq/homebrew-tap`
3. `fulmenhq/scoop-bucket`

## Deliberate deviations

The pre-publication record defaults to an operator state directory outside the
checkout. This strengthens the PDR-0010 requirement that the record is
retained outside release source staging.

`scripts/release-openpgp.py` uses GnuPG to validate key and signature
validity, including historical expiry and revocation timing. Decernor remains
the sole fingerprint anchor checker. The independently approved
`LIMENSAFE_GPG_PRIMARY_FINGERPRINT` can only add a refusal. It never
replaces the committed public pin or authorizes another signing subkey.
