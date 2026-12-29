#!/usr/bin/env python3
"""Check OpenPGP validity now or at the verified tag signature time."""

import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import time

FPR = r"[0-9A-F]{40}"


def require(ok, message):
    if not ok:
        raise ValueError(message)


def run(args, data=None, env=None):
    result = subprocess.run(args, input=data, capture_output=True, env=env)
    require(result.returncode == 0, f"{args[0]} operation failed")
    return result.stdout


def gpg(home, *args, data=None):
    return run(
        ["gpg", "--no-options", "--homedir", str(home), "--batch", "--no-tty", *args],
        data,
    )


def inspect(
    home, data, primary=None, signer=None, signature_time=None, structural=False
):
    require(
        b"-----BEGIN PGP PUBLIC KEY BLOCK-----" in data, "armored public key required"
    )
    require(
        b"PRIVATE KEY" not in data and b"SECRET KEY" not in data,
        "private material forbidden",
    )
    packets = gpg(home, "--list-packets", data=data)
    require(
        b":secret key packet:" not in packets
        and b":secret sub key packet:" not in packets,
        "private packets forbidden",
    )
    gpg(home, "--import", data=data)
    require(
        not gpg(home, "--with-colons", "--list-secret-keys").strip(),
        "secret key forbidden",
    )
    listing = gpg(home, "--with-colons", "--fixed-list-mode", "--list-keys").decode()
    records = []
    pending = None
    for line in listing.splitlines():
        fields = line.split(":")
        if fields[0] in ("pub", "sub"):
            pending = fields
        elif fields[0] == "fpr" and pending:
            require(re.fullmatch(FPR, fields[9]), "invalid fingerprint")
            require(pending[1] not in ("i", "d", "n"), "invalid key")
            require("D" not in pending[11], "disabled key")
            records.append(
                (pending[0], fields[9], pending[11], pending[5], pending[6], pending[1])
            )
            pending = None
    primaries = [r for r in records if r[0] == "pub"]
    signing = [r for r in records if r[0] == "sub" and "s" in r[2]]
    require(len(primaries) == 1, "exactly one primary required")
    require(
        len(signing) == 1 and signing[0][2].lower() == "s",
        "exactly one sign-only subkey required",
    )
    others = [r for r in records if r[0] == "sub" and r not in signing]
    require(
        len(others) <= 1 and all(r[2].lower() == "e" for r in others),
        "only an optional encryption subkey is permitted",
    )
    derived_primary, derived_signer = primaries[0][1], signing[0][1]
    require(primary is None or derived_primary == primary, "primary anchor mismatch")
    require(signer is None or derived_signer == signer, "authorized signer mismatch")
    if not structural:
        moment = time.time() if signature_time is None else signature_time
        require(moment <= time.time(), "future signature time")
        for record in primaries + signing:
            require(int(record[3]) <= moment, "signature predates key")
            require(
                not record[4] or moment < int(record[4]),
                "key expired at authorization or signature time",
            )
        if signature_time is None:
            require(all(r[5] != "r" for r in records), "revoked key in public export")
        else:
            # GPG's machine interface associates each checked revocation and
            # hashed reason subpacket with its current primary/subkey record.
            signatures = gpg(
                home,
                "--with-colons",
                "--list-options",
                "show-sig-subpackets=29",
                "--check-sigs",
            ).decode()
            subject = None
            revocations = []
            rev = None
            for line in signatures.splitlines():
                f = line.split(":")
                if f[0] in ("pub", "sub", "uid", "sig", "rev"):
                    if rev is not None:
                        revocations.append(rev)
                        rev = None
                if f[0] in ("pub", "sub"):
                    subject = {"key": None, "kind": f[0], "uid": False}
                elif f[0] == "uid":
                    if subject is not None:
                        subject["uid"] = True
                elif f[0] == "fpr":
                    require(
                        subject is not None and subject["key"] is None,
                        "ambiguous revocation key block",
                    )
                    subject["key"] = f[9]
                elif f[0] == "rev":
                    rev_class = f[10].split(",", 1)[0][:2].lower()
                    if rev_class == "30":
                        require(
                            subject is not None and subject["uid"],
                            "certification revocation outside UID block",
                        )
                        continue
                    require(f[1] == "!", "unverified key revocation")
                    require(subject is not None, "revocation target block missing")
                    require(
                        not subject["uid"]
                        and (
                            (rev_class == "20" and subject["kind"] == "pub")
                            or (rev_class == "28" and subject["kind"] == "sub")
                        ),
                        "key revocation class/target mismatch",
                    )
                    # Store the pub/sub block itself: primary revocations may
                    # precede its fpr row. The rev row's fingerprint is the
                    # issuer, not necessarily the revoked subkey's identity.
                    rev = {"subject": subject, "time": int(f[5]), "reason": None}
                elif f[0] == "spk" and rev is not None and f[1] == "29":
                    require(
                        f[2] == "1" and rev["reason"] is None,
                        "unhashed or duplicate revocation reason",
                    )
                    require(
                        re.match(r"^%[0-9A-Fa-f]{2}", f[4]),
                        "malformed revocation reason",
                    )
                    rev["reason"] = int(f[4][1:3], 16)
            if rev is not None:
                revocations.append(rev)
            for r in revocations:
                r["key"] = r["subject"]["key"]
                require(
                    r["key"] in [record[1] for record in records],
                    "revocation target fingerprint missing",
                )
            relevant = [
                r for r in revocations if r["key"] in (derived_primary, derived_signer)
            ]
            for r in relevant:
                require(
                    r["reason"] in (1, 3), "compromise or unknown revocation reason"
                )
                require(moment < r["time"], "key revoked at signature time")
            for record in primaries + signing:
                # GPG propagates a primary's revoked validity to its subkeys.
                # That inherited status has no separate subkey revocation.
                inherited = (
                    record[0] == "sub"
                    and primaries[0][5] == "r"
                    and any(r["key"] == derived_primary for r in relevant)
                )
                require(
                    record[5] != "r"
                    or inherited
                    or any(r["key"] == record[1] for r in relevant),
                    "revocation metadata missing",
                )
    return derived_primary, derived_signer


def verify(obj, pin, primary, signer):
    require(re.fullmatch(r"[0-9a-f]{40}", obj), "invalid tag object")
    with tempfile.TemporaryDirectory(prefix="limensafe-pin-") as home:
        public_pin = Path(pin).read_bytes()
        inspect(home, public_pin, primary, signer, structural=True)
        env = dict(os.environ, GNUPGHOME=home)
        # Ignore ambient GPG settings and prohibit automatic key retrieval.
        wrapper = Path(home) / "verify-gpg"
        wrapper.write_text(
            '#!/bin/sh\nexec gpg --no-options --batch --no-tty --no-auto-key-retrieve "$@"\n'
        )
        wrapper.chmod(0o700)
        result = subprocess.run(
            [
                "git",
                "-c",
                "gpg.format=openpgp",
                "-c",
                f"gpg.program={wrapper}",
                "-c",
                f"gpg.openpgp.program={wrapper}",
                "verify-tag",
                "--raw",
                obj,
            ],
            capture_output=True,
            env=env,
        )
        statuses = [
            line.split()
            for line in result.stderr.decode().splitlines()
            if line.startswith("[GNUPG:] ")
        ]
        valid = [s for s in statuses if s[1] == "VALIDSIG"]
        good = [s for s in statuses if s[1] in ("GOODSIG", "EXPKEYSIG", "REVKEYSIG")]
        require(
            len(valid) == len(good) == 1,
            "exactly one valid and good signature required",
        )
        require(
            not any(
                s[1]
                in (
                    "BADSIG",
                    "ERRSIG",
                    "EXPSIG",
                )
                for s in statuses
            ),
            "bad signature status",
        )
        require(
            valid[0][2] == signer and valid[0][-1] == primary, "unauthorized signature"
        )
        require(result.returncode in (0, 1), "tag signature verification failed")
        inspect(home, public_pin, primary, signer, signature_time=int(valid[0][4]))


if __name__ == "__main__":
    try:
        if len(sys.argv) == 6 and sys.argv[1] == "verify":
            verify(*sys.argv[2:])
        elif len(sys.argv) == 5 and sys.argv[1] == "validate":
            with tempfile.TemporaryDirectory() as home:
                inspect(home, Path(sys.argv[2]).read_bytes(), sys.argv[3], sys.argv[4])
        else:
            raise ValueError(
                "expected verify OBJECT PIN PRIMARY SIGNER or validate PIN PRIMARY SIGNER"
            )
    except (OSError, ValueError, IndexError) as error:
        sys.exit(f"error: {error}")
