package scripts

import (
	"os"
	"strings"
	"testing"

	"gopkg.in/yaml.v3"
)

func TestReleaseTagPinnedArtifactPredecessor(t *testing.T) {
	data, err := os.ReadFile("../.github/workflows/release.yml")
	if err != nil {
		t.Fatal(err)
	}
	var workflow struct {
		Permissions map[string]string `yaml:"permissions"`
		Jobs        map[string]struct {
			Needs       any               `yaml:"needs"`
			If          string            `yaml:"if"`
			Permissions map[string]string `yaml:"permissions"`
			Steps       []struct {
				Run      string                 `yaml:"run"`
				Uses     string                 `yaml:"uses"`
				Continue bool                   `yaml:"continue-on-error"`
				With     map[string]interface{} `yaml:"with"`
			} `yaml:"steps"`
		} `yaml:"jobs"`
	}
	if err := yaml.Unmarshal(data, &workflow); err != nil {
		t.Fatal(err)
	}
	if len(workflow.Permissions) != 1 || workflow.Permissions["contents"] != "read" {
		t.Fatal("release workflow must use read-only repository contents")
	}
	for name, job := range workflow.Jobs {
		if len(job.Permissions) != 1 || job.Permissions["contents"] != "read" {
			t.Fatalf("release job %s must use read-only repository contents", name)
		}
	}
	verify, exists := workflow.Jobs["verify-signature"]
	if !exists {
		t.Fatal("verification job missing")
	}
	verified := false
	for _, step := range verify.Steps {
		if !step.Continue && strings.Contains(step.Run, "./scripts/verify-pinned-tag.sh\n") &&
			strings.Contains(step.Run, "./scripts/release-verify-committed-anchors.sh\n") {
			verified = true
		}
	}
	if !verified {
		t.Fatal("mandatory verification step missing")
	}
	const releaseTagGuard = "startsWith(github.ref, 'refs/tags/v')"
	build := workflow.Jobs["build-native"]
	if build.Needs != "verify-signature" || build.If != releaseTagGuard {
		t.Fatal("native build may bypass failed verification")
	}
	assemble := workflow.Jobs["assemble-artifacts"]
	needs, ok := assemble.Needs.([]any)
	if !ok || len(needs) != 2 || needs[0] != "verify-signature" || needs[1] != "build-native" ||
		assemble.If != releaseTagGuard {
		t.Fatal("artifact assembly must depend on verification and native builds")
	}
	uploads := 0
	for _, step := range assemble.Steps {
		if strings.HasPrefix(step.Uses, "actions/upload-artifact@") &&
			step.With["name"] == "release-artifacts-${{ github.ref_name }}" &&
			step.With["if-no-files-found"] == "error" && !step.Continue {
			uploads++
		}
	}
	if uploads != 1 {
		t.Fatal("expected one gated release workflow artifact upload")
	}
}
