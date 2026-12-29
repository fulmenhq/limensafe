//go:build releasecrypto

package scripts

import (
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
)

func TestReleaseTagPinnedHistoricalValidity(t *testing.T) {
	script, err := filepath.Abs("release-openpgp.py")
	if err != nil {
		t.Fatal(err)
	}
	newHome := func(t *testing.T) string {
		h, err := os.MkdirTemp("/tmp", "lim-history-")
		if err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() {
			_, _ = historyRun("", historyEnv(), "gpgconf", "--homedir", h, "--kill", "all")
			if err := os.RemoveAll(h); err != nil {
				t.Error(err)
			}
		})
		return h
	}
	home := newHome(t)
	gpg := func(h, clock string, args ...string) string {
		return historyMust(t, "", historyEnv(), "gpg", append([]string{"--homedir", h, "--batch", "--yes", "--pinentry-mode", "loopback", "--passphrase", "", "--faked-system-time", clock}, args...)...)
	}
	gpg(home, "20200101T000000", "--quick-gen-key", "History Fixture <history@example.test>", "ed25519", "cert", "never")
	keys := func(h string) []string {
		var keys []string
		for _, line := range strings.Split(gpg(h, "20200101T000000", "--with-colons", "--list-keys"), "\n") {
			f := strings.Split(line, ":")
			if f[0] == "fpr" {
				keys = append(keys, f[9])
			}
		}
		return keys
	}
	primary := keys(home)[0]
	gpg(home, "20200101T000000", "--quick-add-key", primary, "ed25519", "sign", "never")
	gpg(home, "20200101T000000", "--quick-add-key", primary, "cv25519", "encr", "never")
	signer, encryption := keys(home)[1], keys(home)[2]
	secret := gpg(home, "20200101T000000", "--armor", "--export-secret-keys", primary)
	for _, name := range []string{"signer expired after signature", "primary expired after signature", "expired at signature", "expired encryption", "revoked encryption", "retired after signature", "superseded after signature", "compromise after signature", "primary compromise after signature", "primary retired after signature", "revoked before signature", "unknown revocation reason", "revoked UID certification"} {
		t.Run(name, func(t *testing.T) {
			pinHome := newHome(t)
			input := func(clock, body string, args ...string) {
				cmd := exec.Command("gpg", append([]string{"--homedir", pinHome, "--batch", "--yes", "--pinentry-mode", "loopback", "--passphrase", "", "--faked-system-time", clock}, args...)...)
				cmd.Env, cmd.Stdin = historyEnv(), strings.NewReader(body)
				if out, err := cmd.CombinedOutput(); err != nil {
					t.Fatalf("fixture: %v %s", err, out)
				}
			}
			input("20200101T000000", secret, "--import")
			clock := "20200101T010000"
			want := true
			switch name {
			case "signer expired after signature", "expired at signature":
				gpg(pinHome, "20200101T000000", "--quick-set-expire", primary, "2020-01-02", signer)
				if name == "expired at signature" {
					clock, want = "20200103T000000", false
				}
			case "primary expired after signature":
				gpg(pinHome, "20200101T000000", "--quick-set-expire", primary, "2020-01-02")
			case "expired encryption":
				gpg(pinHome, "20200101T000000", "--quick-set-expire", primary, "2020-01-02", encryption)
			case "revoked UID certification":
				uid := "Retired UID <retired@example.test>"
				gpg(pinHome, "20200101T000000", "--quick-add-uid", primary, uid)
				gpg(pinHome, "20200103T000000", "--quick-revoke-uid", primary, uid)
				listing := gpg(pinHome, "20200104T000000", "--with-colons", "--list-options", "show-sig-subpackets=29", "--check-sigs")
				if !strings.Contains(listing, ":30x,20:") ||
					(!strings.Contains(listing, "spk:29:1:1:%20") && !strings.Contains(listing, "spk:29:1:1: \n")) {
					t.Fatalf("UID revocation fixture missing class/reason: %s", listing)
				}
			default:
				reason, revTime := "3", "20200103T000000"
				if name == "superseded after signature" {
					reason = "2"
				}
				if name == "compromise after signature" || name == "primary compromise after signature" {
					reason, want = "1", false
				}
				if name == "unknown revocation reason" {
					reason, want = "0", false
				}
				if name == "revoked before signature" {
					revTime, want = "20200101T003000", false
				}
				selectKey, expectedTarget, expectedClass := "key 1\n", signer, "28"
				if strings.HasPrefix(name, "primary ") {
					selectKey, expectedTarget, expectedClass = "", primary, "20"
				}
				if name == "revoked encryption" {
					selectKey, expectedTarget = "key 2\n", encryption
				}
				input(revTime, selectKey+"revkey\ny\n"+reason+"\n\ny\nsave\n", "--command-fd", "0", "--edit-key", primary)
				// Assert the emitted OpenPGP target/class/reason, not UI menu
				// numbering. A mistaken fixture must fail before policy checks.
				listing := gpg(pinHome, "20200104T000000", "--with-colons", "--list-options", "show-sig-subpackets=29", "--check-sigs")
				current, matched := "", false
				actualReason := map[string]string{"0": "00", "1": "02", "2": "01", "3": "03"}[reason]
				for _, line := range strings.Split(listing, "\n") {
					f := strings.Split(line, ":")
					if f[0] == "fpr" {
						current = f[9]
					}
					if f[0] == "rev" {
						if current != expectedTarget || f[1] != "!" || !strings.HasPrefix(f[10], expectedClass) {
							t.Fatalf("wrong revocation target/class: %s", line)
						}
						matched = true
					}
					if f[0] == "spk" && f[1] == "29" && f[4] != "%"+actualReason {
						t.Fatalf("wrong emitted revocation reason: %s", line)
					}
				}
				if !matched {
					t.Fatal("revocation packet missing")
				}
			}
			dir := t.TempDir()
			git := func(args ...string) string { return historyMust(t, dir, historyEnv(), "git", args...) }
			git("init", "-q", "-b", "main")
			git("config", "user.name", "History Fixture")
			git("config", "user.email", "history@example.test")
			if err := os.MkdirAll(filepath.Join(dir, "docs/security"), 0o700); err != nil {
				t.Fatal(err)
			}
			historyWrite(t, filepath.Join(dir, "docs/security/release-signing-keys.asc"), gpg(pinHome, "20200104T000000", "--armor", "--export", primary)+"\n")
			if name == "revoked encryption" {
				// Export maintenance must reject the revoked encryption packet,
				// although historical tag verification ignores its revocation.
				out, err := historyRun(dir, historyEnv(), "python3", script, "validate", "docs/security/release-signing-keys.asc", primary, signer)
				if err == nil || !strings.Contains(out, "revoked key in public export") {
					t.Fatalf("maintenance did not refuse encryption revocation: %v %s", err, out)
				}
			}
			historyWrite(t, filepath.Join(dir, "VERSION"), "1.2.3\n")
			git("add", ".")
			git("commit", "-q", "-m", "historical fixture")
			wrapper := filepath.Join(home, "sign-"+strings.ReplaceAll(name, " ", "-"))
			historyWrite(t, wrapper, "#!/bin/sh\nexec gpg --faked-system-time "+clock+" \"$@\"\n")
			if err := os.Chmod(wrapper, 0o700); err != nil {
				t.Fatal(err)
			}
			// The signing keyring retains its original never-expiring binding.
			// The pin contains a verified expiry update; this permits a genuine
			// cryptographic negative signed after the pinned expiry.
			historyMust(t, dir, historyEnv("GNUPGHOME="+home), "git", "-c", "gpg.program="+wrapper, "tag", "-s", "-u", signer+"!", "--cleanup=verbatim", "v1.2.3", "-m", "Release v1.2.3\n")
			obj := git("rev-parse", "refs/tags/v1.2.3")
			pin := "docs/security/release-signing-keys.asc"
			out, err := historyRun(dir, historyEnv(), "python3", script, "verify", obj, pin, primary, signer)
			if (err == nil) != want {
				t.Fatalf("historical result want=%v err=%v %s", want, err, out)
			}
			if !want {
				reason := "compromise or unknown revocation reason"
				if name == "expired at signature" {
					reason = "key expired at authorization or signature time"
				}
				if name == "revoked before signature" {
					reason = "key revoked at signature time"
				}
				if !strings.Contains(out, reason) {
					t.Fatalf("negative did not reach intended policy %q: %s", reason, out)
				}
			}
			if name == "primary retired after signature" {
				// Fault-inject absent revocation metadata at GPG's machine-output
				// boundary while retaining its revoked primary/subkey statuses.
				missing := `import importlib.util,sys
spec=importlib.util.spec_from_file_location("pin",sys.argv[1]);m=importlib.util.module_from_spec(spec);spec.loader.exec_module(m)
original=m.gpg
def without_revocation(home,*args,**kwargs):
    data=original(home,*args,**kwargs)
    if "--check-sigs" in args:
        data=b"\n".join(line for line in data.splitlines() if not line.startswith((b"rev:",b"spk:")))+b"\n"
    return data
m.gpg=without_revocation
try: m.verify(*sys.argv[-4:])
except ValueError as error:
    assert str(error)=="revocation metadata missing",str(error)
else: raise AssertionError("missing revocation metadata accepted")
`
				historyMust(t, dir, historyEnv("LIMENSAFE_RELEASE_TAG=v1.2.3", "PYTHONDONTWRITEBYTECODE=1"), "python3", "-c", missing, script, obj, pin, primary, signer)
				badClass := `import importlib.util,sys
spec=importlib.util.spec_from_file_location("pin",sys.argv[1]);m=importlib.util.module_from_spec(spec);spec.loader.exec_module(m)
original=m.gpg
def invalid_class(home,*args,**kwargs):
    data=original(home,*args,**kwargs)
    if "--check-sigs" in args:
        rows=[]
        for line in data.decode().splitlines():
            fields=line.split(":")
            if fields[0]=="rev": fields[10]=sys.argv[2]
            rows.append(":".join(fields))
        return ("\n".join(rows)+"\n").encode()
    return data
m.gpg=invalid_class
try: m.verify(*sys.argv[-4:])
except ValueError as error:
    assert str(error)=="key revocation class/target mismatch",str(error)
else: raise AssertionError("invalid key revocation class accepted")
`
				for _, class := range []string{"", "28x,03", "ffx,03"} {
					historyMust(t, dir, historyEnv("LIMENSAFE_RELEASE_TAG=v1.2.3", "PYTHONDONTWRITEBYTECODE=1"), "python3", "-c", badClass, script, class, obj, pin, primary, signer)
				}
			}
			if name == "primary retired after signature" || name == "primary compromise after signature" {
				// Exercise the alternate GPG machine-output ordering explicitly:
				// pub -> rev -> reason -> fpr, rather than pub -> fpr -> rev.
				ordered := `import importlib.util,sys
spec=importlib.util.spec_from_file_location("pin",sys.argv[1]);m=importlib.util.module_from_spec(spec);spec.loader.exec_module(m)
original=m.gpg
def before_fpr(home,*args,**kwargs):
    data=original(home,*args,**kwargs)
    if "--check-sigs" not in args: return data
    rows=data.splitlines()
    start=next(i for i,r in enumerate(rows) if r.startswith(b"pub:"))
    stop=next(i for i in range(start+1,len(rows)) if rows[i].startswith((b"uid:",b"sub:")))
    block=rows[start:stop]
    fpr=next(r for r in block if r.startswith(b"fpr:")); block.remove(fpr)
    rev=next(i for i,r in enumerate(block) if r.startswith(b"rev:"))
    position=rev+1
    while position<len(block) and block[position].startswith(b"spk:"): position+=1
    block.insert(position,fpr)
    return b"\n".join(rows[:start]+block+rows[stop:])+b"\n"
m.gpg=before_fpr
try: m.verify(*sys.argv[-4:])
except ValueError as error:
    assert sys.argv[2]=="compromise" and str(error)=="compromise or unknown revocation reason",str(error)
else: assert sys.argv[2]=="retired","compromise accepted"
`
				policy := "retired"
				if name == "primary compromise after signature" {
					policy = "compromise"
				}
				historyMust(t, dir, historyEnv("LIMENSAFE_RELEASE_TAG=v1.2.3", "PYTHONDONTWRITEBYTECODE=1"), "python3", "-c", ordered, script, policy, obj, pin, primary, signer)
			}
		})
	}
}

func historyEnv(extra ...string) []string {
	var env []string
	for _, kv := range os.Environ() {
		key := strings.SplitN(kv, "=", 2)[0]
		if strings.HasPrefix(key, "LIMENSAFE_") || strings.HasPrefix(key, "GIT_") || key == "GNUPGHOME" || key == "CI" {
			continue
		}
		env = append(env, kv)
	}
	return append(append(env, "GIT_CONFIG_NOSYSTEM=1", "GIT_CONFIG_GLOBAL=/dev/null", "GIT_TERMINAL_PROMPT=0"), extra...)
}

func historyRun(dir string, env []string, program string, args ...string) (string, error) {
	cmd := exec.Command(program, args...)
	cmd.Dir, cmd.Env = dir, env
	out, err := cmd.CombinedOutput()
	return string(out), err
}

func historyMust(t *testing.T, dir string, env []string, program string, args ...string) string {
	t.Helper()
	out, err := historyRun(dir, env, program, args...)
	if err != nil {
		t.Fatalf("%s %v: %v\n%s", program, args, err, out)
	}
	return strings.TrimSpace(out)
}

func historyWrite(t *testing.T, path, body string) {
	t.Helper()
	if err := os.WriteFile(path, []byte(body), 0o600); err != nil {
		t.Fatal(err)
	}
}
