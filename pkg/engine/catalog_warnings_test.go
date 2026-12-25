package engine

import (
	"testing"

	"github.com/fulmenhq/limensafe/pkg/catalog"
)

func TestCatalogWarningsUseCompiledMatchers(t *testing.T) {
	c := &catalog.Catalog{
		CatalogID: "example",
		Entities: []catalog.Entity{
			{ID: "first", Aliases: []string{"   "}},
			{ID: "second", Tokens: []string{"sample"}, SeverityOverride: "low"},
		},
		CoOccurrenceRules: []catalog.CoOccurrenceRule{{Terms: []string{"first", "second"}, SeverityOverride: "critical"}},
	}
	s, err := NewScanner([]*catalog.Catalog{c}, "")
	if err != nil {
		t.Fatal(err)
	}
	warnings := s.CatalogWarnings()
	if len(warnings) != 1 || !warnings[0].NoBlocker || warnings[0].BelowThreshold != 1 {
		t.Fatalf("warnings = %+v", warnings)
	}
}

func TestCatalogWarningRequiresFullCoverageByOneEntry(t *testing.T) {
	c := &catalog.Catalog{
		CatalogID: "example",
		Entities:  []catalog.Entity{{ID: "first", Aliases: []string{"sample"}}},
		Allowlist: []catalog.AllowlistEntry{
			{ID: "partial", Kind: catalog.AllowlistKindRegex, Pattern: "."},
			{ID: "words", Kind: catalog.AllowlistKindRegex, Pattern: "[a-zA-Z]+"},
			{ID: "numbers", Kind: catalog.AllowlistKindRegex, Pattern: "[0-9]+"},
			{ID: "paths", Kind: catalog.AllowlistKindRegex, Pattern: ".*/.*"},
		},
	}
	s, err := NewScanner([]*catalog.Catalog{c}, "")
	if err != nil {
		t.Fatal(err)
	}
	if warnings := s.CatalogWarnings(); len(warnings) != 0 {
		t.Fatalf("warnings = %+v", warnings)
	}
}
