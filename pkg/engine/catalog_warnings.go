package engine

import "slices"

// CatalogWarning describes a catalog with no blocking rule or a possible
// catch-all allowlist entry. IDs still require output redaction.
type CatalogWarning struct {
	CatalogID, Visibility, BlockThreshold string
	Entities, Allowed, BelowThreshold     int
	NoBlocker                             bool
	PossibleCatchAllID                    string
}

// CatalogWarnings returns at most one diagnostic per loaded catalog.
func (s *Scanner) CatalogWarnings() []CatalogWarning {
	warnings := slices.Clone(s.warnings)
	for i := range warnings {
		w := &warnings[i]
		w.CatalogID = s.warningID(w.CatalogID)
		if w.PossibleCatchAllID != "" {
			w.PossibleCatchAllID = s.warningID(w.PossibleCatchAllID)
		}
	}
	return warnings
}

// The output redactor handles literal aliases and tokens. Mask IDs matched
// by entity regexes too, including those from later catalogs.
func (s *Scanner) warningID(id string) string {
	for _, r := range s.entities {
		for _, re := range r.regexes {
			if re.MatchString(id) {
				return "<redacted>"
			}
		}
	}
	return id
}

func (r coRule) appliesAt(visibility string) bool {
	return len(r.applyIn) == 0 || r.applyIn[visibility]
}

func (r coRule) allTermsMatchable(matchable map[string]bool) bool {
	for _, term := range r.terms {
		if !matchable[term] {
			return false
		}
	}
	return len(r.terms) > 0
}

func (s *Scanner) checkCatalog(id string, entities []entityRule, combos []coRule, entries []allowRule) {
	w := CatalogWarning{CatalogID: id, Visibility: s.visibility, BlockThreshold: s.blockThreshold, Entities: len(entities), NoBlocker: true}
	// Low-severity matches can still contribute to a blocking combination.
	matchable := make(map[string]bool)
	for _, r := range entities {
		if s.isAllowed(r) {
			w.Allowed++
			continue
		}
		if len(r.literals) == 0 && len(r.regexes) == 0 {
			continue
		}
		if s.decisionForSeverity(r.severity) == DecisionBlock {
			w.NoBlocker = false
			continue
		}
		w.BelowThreshold++
		if w.NoBlocker && len(combos) > 0 {
			matchable[r.id] = true
		}
	}
	if w.NoBlocker {
		for _, r := range combos {
			if r.appliesAt(s.visibility) && s.decisionForSeverity(r.severity) == DecisionBlock &&
				r.allTermsMatchable(matchable) {
				w.NoBlocker = false
				break
			}
		}
	}
	for i := range entries {
		// Probe one entry at a time. Several narrow entries must not combine
		// into evidence for a single catch-all.
		probe := Scanner{allowlist: entries[i : i+1]}
		if probe.coversAllProbes() {
			w.PossibleCatchAllID = entries[i].id
			break
		}
	}
	if w.NoBlocker || w.PossibleCatchAllID != "" {
		s.warnings = append(s.warnings, w)
	}
}

func (s *Scanner) coversAllProbes() bool {
	for _, text := range []string{"Juniper", "842019", "file-name / test.txt"} {
		if coveredBy(0, len(text), s.allowSpans(text)) == "" {
			return false
		}
	}
	return true
}
