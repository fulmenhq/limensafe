# Release verification

Limensafe is in the Ed25519-only state. The annotated Git tag carries an
OpenPGP signature over the tag contents, including the target commit.
Each of `SHA256SUMS` and `SHA512SUMS` carries two detached signatures,
OpenPGP (`.asc`) and minisign (`.minisig`). Each signed manifest covers the
five raw binaries. The release attestation covers the declared release assets.

Release trust material is committed with the release source. A verifier obtains
the OpenPGP public pin, minisign public key, fingerprint anchors, tagger
identity, and authorized signing subkey from the verified tagged commit. It
does not trust a working-tree copy or a public key delivered alongside a
downloaded signature.

The designated anchor verifier is `decernor` 0.1.9 or newer. Ceremony commands
take it only through `LIMENSAFE_DECERNOR_BIN`, an absolute executable path.
There is no `PATH` fallback. The committed release declaration is
[`config/release/release-assets.json`](../../config/release/release-assets.json).
It defines the exact verified asset set for a tag, including five raw platform
executables, manifests, signatures, public trust material, anchors, and release
notes. Forge-generated source archives are outside that verified set.
`LIMENSAFE_GPG_PRIMARY_FINGERPRINT` names the approved full OpenPGP primary
fingerprint for public-material and pinned-tag verification. The signing subkey
is separately committed and always carries the `!` selector where needed.

Use `config/release/signing-subkey.txt` as the authoritative subkey selector.
`keys/authorized-signer.txt` mirrors the fingerprint without the trailing
`!` for compatibility. Both are checked during identity installation.
For published tags, the signature must predate primary and signer expiry.
Compromise or an unknown revocation reason invalidates the signature even
if reported later. Retirement or supersession after signing is permitted.

From a trusted operator checkout, independently approved primary fingerprint,
and explicit Decernor path, verify a published tag without trusting the current
working tree for release identity.

```sh
LIMENSAFE_RELEASE_TAG=vX.Y.Z \
LIMENSAFE_GPG_PRIMARY_FINGERPRINT='<approved-primary-fingerprint>' \
LIMENSAFE_DECERNOR_BIN=/absolute/path/to/decernor \
make release-verify-published-tag
```

`make release-verify-tag` is the maintainer's local ceremony check on the
clean `main` checkout. It requires the additional ceremony environment and is
not a detached consumer-verification command.

A passing tag workflow does not authorize a release.
The tag workflow has read-only authority. It verifies the signed tag, builds
the verified commit on native platform cells, and uploads a workflow artifact.
It does not sign, create a GitHub Release, or publish packages. Maintainer
ceremony verifies the remote tag and the staged draft before promotion.

After an immutable publication, `make release-stage-published` downloads and
verifies the release into a clean directory. `make release-verify-registries`
then checks Go module proxy and checksum-database records, Homebrew, and Scoop
against the staged digests. The package managers must reference the declared
raw binaries byte-for-byte. They do not rebuild, wrap, archive, or mutate the
release assets.

Historical releases without these committed anchors remain historical. Their
public keys and assets are never retroactively treated as a replacement trust
root. See [the conformance record](decisions/PDR-0008-PDR-0010-release-conformance.md)
and [`RELEASE_CHECKLIST.md`](../../RELEASE_CHECKLIST.md) for the ceremony.
