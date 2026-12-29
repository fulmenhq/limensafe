# Public release verification

Release identity is committed in the signed tag target. A published-tag
verification reads the OpenPGP public pin, tagger identity, signing subkey,
fingerprint anchors, minisign public key, and release declaration as inert
blobs from that target. It does not use a working-tree copy, an ambient keyring,
or a public-key locator.

`LIMENSAFE_GPG_PRIMARY_FINGERPRINT` is the independently approved, full
OpenPGP primary fingerprint. The exact signing subkey is recorded in
`config/release/signing-subkey.txt` and carries `!` only when selecting the
signing key. `LIMENSAFE_DECERNOR_BIN` is an absolute, regular executable path
to the digest-pinned checker. No `PATH` fallback is accepted.

The maintainer's local tag ceremony runs on clean, synchronized `main` with
additional signing environment. It is separate from published-tag verification.
From a trusted operator checkout, a verifier checks a published tag with:

```sh
LIMENSAFE_RELEASE_TAG=vX.Y.Z \
LIMENSAFE_GPG_PRIMARY_FINGERPRINT='<approved-primary-fingerprint>' \
LIMENSAFE_DECERNOR_BIN=/absolute/path/to/decernor \
make release-verify-published-tag
```

The release workflow verifies the committed tag identity and produces a
read-only workflow artifact. It creates no draft and has no signing authority.
The maintainer verifies the remote tag, artifact, draft, and publication state
independently. The draft is reconciled against the tagged asset declaration in
both directions before publication. Post-publication verification checks the
immutable release, retained pre-publication record, signatures, and package
registry parity.

Historical releases without committed anchors retain their original provenance.
They are never retroactively re-signed or used as a replacement trust root.
