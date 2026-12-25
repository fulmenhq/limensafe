package integration

import (
	"encoding/json"
	"path/filepath"
	"strings"
	"testing"
)

const blockingCatalogYAML = `$schema: https://schemas.fulmenhq.dev/limensafe/v1/catalog.schema.json
catalog_id: archive-test-catalog
schema_version: "1.1.0"
default_severity: high
entities:
  - id: e-first
    class: operational_pattern
    aliases: [SyntheticWillow]
`
const allowedCatalogYAML = blockingCatalogYAML + "    allowed_in: [public_oss]\n"

func writeAllowedCatalog(t *testing.T) string {
	t.Helper()
	path := filepath.Join(t.TempDir(), "allowed.yaml")
	mustWrite(t, path, allowedCatalogYAML)
	return path
}

func TestScanCatalogBlockingWarnings(t *testing.T) {
	bin := buildLimensafeBinary(t)
	root := t.TempDir()
	auditGit(t, root, "init", "-q", "-b", "main")
	mustWrite(t, filepath.Join(root, "sample.txt"), "SyntheticWillow SyntheticElm")
	auditGit(t, root, "add", ".")
	auditGit(t, root, "commit", "-q", "-m", "fixture")
	cat := filepath.Join(t.TempDir(), "catalog.yaml")
	config := filepath.Join(t.TempDir(), "config.yaml")
	const normal = blockingCatalogYAML
	const allowed = allowedCatalogYAML
	const broad = `allowlist:
  - id: al-wide
    kind: regex
    pattern: '(?s).*'
`
	const pair = normal + `    severity_override: low
  - id: e-second
    class: operational_pattern
    aliases: [SyntheticElm]
    severity_override: low
`
	const combo = `co_occurrence_rules:
  - rule_id: r-pair
    terms: [e-first, e-second]
    window_kind: file
    severity_override: critical
`
	const baseline = `  - catalog_id: limensafe-public-baseline-v0
    source:
      kind: builtin
      name: public-baseline
    optional: false
`
	base := strings.Replace(archiveConfigYAML(cat), "co_occurrence_enabled: false", "co_occurrence_enabled: true", 1)
	critical := strings.Replace(base, "block_threshold: high", "block_threshold: critical", 1)
	both := strings.Replace(base, "policy:", baseline+"policy:", 1)
	for _, tc := range []struct {
		name, catalog, cfg, visibility, want string
		exit                                 int
	}{
		{"ordinary", normal, base, "", "", 1},
		{"allowed", allowed, base, "", "allowed=1", 0},
		{"with baseline", allowed, both, "", "cannot block", 0},
		{"override", allowed, base, "internal", "", 1},
		{"threshold", normal, critical, "", "block_threshold=critical", 0},
		{"low", pair, base, "", "below_threshold=2", 0},
		{"combination", pair + combo, base, "", "", 1},
		{"allowed term", pair + "    allowed_in: [public_oss]\n" + combo, base, "", "cannot block", 0},
		{"other scope", pair + combo + "    apply_in: [internal]\n", base, "", "cannot block", 0},
		{"one blocker", pair + "  - {id: e-third, class: operational_pattern, regex_patterns: [SyntheticOak]}\n", base, "", "", 0},
		{"catch-all", normal + broad, base, "", "al-wide", 0},
		{"both causes", allowed + broad, base, "", "al-wide", 0},
		{"narrow", normal + strings.Replace(broad, "(?s).*", "SyntheticWillow", 1), base, "", "", 0},
	} {
		t.Run(tc.name, func(t *testing.T) {
			mustWrite(t, cat, tc.catalog)
			mustWrite(t, config, tc.cfg)
			args := []string{"scan", root, "--config-file", config}
			if tc.cfg != critical {
				args = append(args, "--mode", "release")
			}
			if tc.visibility != "" {
				args = append(args, "--visibility", tc.visibility)
			}
			_, out, diag := runScanForJSONWithStreams(t, bin, root, args, tc.exit)
			checkBlockingWarning(t, out, diag, tc.want)
		})
	}
	_, out, diag := runScanForJSONWithStreams(t, bin, root, []string{"scan", root, "--config-file", filepath.Join(repoRootFromGoMod(t), "testdata", "builtin-baseline", ".limensafe", "config.yaml")}, 0)
	checkBlockingWarning(t, out, diag, "")
	mustWrite(t, cat, allowed)
	args := []string{"audit-publish", root, "--local-refs", "--primary-ref", "main", "--catalog", cat}
	out, diag = runScanExpectExit(t, bin, root, args, 0)
	checkBlockingWarning(t, out, diag, "cannot block")
	out, diag = runScanExpectExit(t, bin, root, append(args, "--names-only"), 0)
	checkBlockingWarning(t, out, diag, "")

	// Redact even when an alias overlaps the diagnostic text.
	mustWrite(t, cat, strings.Replace(allowed, "SyntheticWillow", "threshold, warning", 1))
	_, _, diag = runScanForJSONWithStreams(t, bin, root, []string{"scan", root, "--catalog", cat}, 0)
	if strings.Contains(diag, "warning") || strings.Contains(diag, "threshold") || strings.Count(diag, "\n") != 1 || !strings.Contains(diag, "cannot block") {
		t.Fatalf("unsafe diagnostic: %q", diag)
	}
	// A later catalog can match IDs in the first catalog's warning.
	other := filepath.Join(t.TempDir(), "other.yaml")
	mustWrite(t, cat, allowed+broad)
	mustWrite(t, other, strings.Replace(strings.Replace(normal, "archive-test-catalog", "second-catalog", 1), "aliases: [SyntheticWillow]", "regex_patterns: ['archive-test|al-wide']", 1))
	_, _, diag = runScanForJSONWithStreams(t, bin, root, []string{"scan", root, "--catalog", cat, "--catalog", other}, 0)
	if strings.Contains(diag, "archive-test") || strings.Contains(diag, "al-wide") || strings.Count(diag, "<redacted>") != 2 {
		t.Fatalf("unsafe warning IDs: %q", diag)
	}

}

func checkBlockingWarning(t *testing.T, out, diag, want string) {
	t.Helper()
	const prefix = "catalog warning: catalog_id="
	if strings.Contains(out, prefix) || strings.Contains(diag, "Synthetic") || strings.Contains(diag, "(?s).*") {
		t.Fatalf("unexpected diagnostic content: %q", diag)
	}
	if want == "" {
		if strings.Contains(diag, prefix) {
			t.Fatalf("unexpected warning: %s", diag)
		}
		return
	}
	if strings.Count(diag, prefix) != 1 || !strings.Contains(diag, prefix+"archive-test-catalog ") || !strings.Contains(diag, want) || !strings.Contains(diag, "visibility=public_oss") {
		t.Fatalf("want one warning containing %q, got %q", want, diag)
	}
}

func writeInvalidRegexCatalog(t *testing.T) string {
	t.Helper()
	path := filepath.Join(t.TempDir(), "invalid.yaml")
	mustWrite(t, path, blockingCatalogYAML+`  - id: e-second
    class: operational_pattern
    regex_patterns: ['valid', '(SyntheticPrivate']
`)
	return path
}

func TestScanInvalidEntityRegexDiagnostics(t *testing.T) {
	bin := buildLimensafeBinary(t)
	root := t.TempDir()
	initCommittedGitRepo(t, root, map[string]string{"sample.txt": "clean"})
	cat := writeInvalidRegexCatalog(t)
	for _, tc := range []struct {
		name string
		exit int
	}{
		{"scan", 2}, {"audit-publish", 2}, {"attest", 1},
	} {
		t.Run(tc.name, func(t *testing.T) {
			out, diag := runScanExpectExit(t, bin, root, []string{tc.name, ".", "--catalog", cat}, tc.exit)
			if out != "" || strings.Contains(diag, "SyntheticPrivate") || strings.Contains(diag, "error parsing regexp") || !strings.Contains(diag, "catalog[0].entity[1].regex_patterns[1]") {
				t.Fatalf("expected only indexed regex diagnostic on stderr, stdout=%q stderr=%q", out, diag)
			}
		})
	}
}

func TestAttestPreservesCatalogWarnings(t *testing.T) {
	bin := buildLimensafeBinary(t)
	root := t.TempDir()
	initCommittedGitRepo(t, root, map[string]string{"sample.txt": "clean\n"})
	mustWrite(t, filepath.Join(root, "sample.txt"), "SyntheticWillow\n")
	runGit(t, root, "commit", "-qam", "change")
	cat := writeAllowedCatalog(t)
	args := []string{"attest", ".", "--catalog", cat, "--mode", "release", "--diff-base", "HEAD^"}
	out, diag := runScanExpectExit(t, bin, root, args, 0)
	checkBlockingWarning(t, out, diag, "cannot block")
	if out != "" {
		t.Fatalf("unexpected attest stdout: %q", out)
	}
	const record = ".limensafe/scan-attestation.json"
	staged := gitOutput(t, root, "show", ":"+record)
	if !json.Valid([]byte(staged)) || strings.Contains(staged, "catalog warning") || strings.Contains(staged, "SyntheticWillow") {
		t.Fatal("expected staged attestation JSON without diagnostics or protected content")
	}
	// A separate blocking catalog makes the child fail. Its sibling's
	// warning must still appear exactly once.
	blocker := filepath.Join(t.TempDir(), "blocker.yaml")
	mustWrite(t, blocker, strings.NewReplacer("archive-test-catalog", "blocking-catalog", "e-first", "e-blocker").Replace(blockingCatalogYAML))
	out, diag = runScanExpectExit(t, bin, root, append(args, "--catalog", blocker), 1)
	checkBlockingWarning(t, out, diag, "cannot block")
	if gitOutput(t, root, "show", ":"+record) != staged {
		t.Fatal("failed scan replaced the staged attestation")
	}

	// The warning prefix itself can contain a protected alias.
	mustWrite(t, cat, strings.Replace(allowedCatalogYAML, "SyntheticWillow", "warning", 1))
	_, _, direct := runScanForJSONWithStreams(t, bin, root, []string{"scan", ".", "--catalog", cat, "--mode", "release", "--diff", "--diff-base", "HEAD^"}, 0)
	_, diag = runScanExpectExit(t, bin, root, args, 0)
	if !strings.Contains(direct, "cannot block") || strings.Contains(diag, "warning") || strings.Count(diag, direct) != 1 {
		t.Fatalf("expected the redacted scan diagnostic once, got %q", diag)
	}
}
