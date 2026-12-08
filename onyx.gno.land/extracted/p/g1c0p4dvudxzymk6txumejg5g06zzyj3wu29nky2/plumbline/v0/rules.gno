package plumbline

// Rule describes one check.
type Rule struct {
	ID       string
	Severity Severity // the highest severity the rule reports
	Title    string
	Why      string
}

var rules = []Rule{
	{"PL001", Error, "Unclosed code fence", "An open fence turns the rest of the page into code."},
	{"PL002", Warning, "Heading level skips", "Jumping from # to ### breaks the outline and the table of contents."},
	{"PL003", Info, "More than one level-1 heading", "gnoweb already shows the realm path as the title."},
	{"PL004", Error, "Empty link or image", "A link with no destination goes nowhere; one with no text cannot be seen."},
	{"PL005", Error, "Script or data link scheme", "javascript:, vbscript: and data: links are unsafe and are refused by gnoweb."},
	{"PL006", Error, "Image problems", "gnoweb rejects data: images other than svg; images need alt text."},
	{"PL007", Warning, "Malformed realm link", "Package paths are lowercase letters, digits, underscore and hyphen, up to 256 bytes."},
	{"PL008", Error, "Table shape", "A header and delimiter row with different widths are not drawn as a table."},
	{"PL009", Error, "Raw HTML", "Raw HTML is left out unless gnoweb runs in unsafe mode; script-like tags are never wanted."},
	{"PL010", Error, "gno-columns structure", "Columns must open, split and close on their own lines; the old ||| separator was removed."},
	{"PL011", Warning, "gno-* nesting too deep", "gnoweb stops at four nested gno-* blocks."},
	{"PL012", Error, "Invisible or control characters", "Bidirectional overrides and zero-width characters can hide or reorder text."},
	{"PL013", Warning, "Size budget", "Large Render results are slow to fetch and draw."},
	{"PL014", Warning, "Empty document", "An empty Render result shows a blank page, often a missing route."},
	{"PL015", Info, "Plain http link", "https links avoid mixed-content and tampering."},
	{"PL016", Warning, "Unknown alert type", "gnoweb draws unknown alert words as info."},
}

// Rules returns a copy of the rule list.
func Rules() []Rule {
	out := make([]Rule, len(rules))
	copy(out, rules)
	return out
}

// RuleByID looks a rule up by its ID.
func RuleByID(id string) (Rule, bool) {
	for _, r := range rules {
		if r.ID == id {
			return r, true
		}
	}
	return Rule{}, false
}
