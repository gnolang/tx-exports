// Package gnosec2 is an on-chain audit-finding board for Gno realms.
//
// Anyone can post a finding against a realm path. The finding moves through a
// small lifecycle on-chain: open -> acknowledged -> fixed (or dismissed).
// v1 holds no coins and pays no bounties; it is a public record, not an escrow.
package gnosec2

// Finding is one audit finding posted against a Gno realm.
type Finding struct {
	ID          int
	Realm       string // realm path, e.g. gno.land/r/alice/demo
	Title       string
	Severity    string // Critical | High | Medium | Low | Info
	Description string
	Reporter    address
	Status      string // open | acknowledged | fixed | dismissed
}

var (
	findings []Finding
	nextID   int
)

func init() {
	nextID = 1
}

// validSeverity reports whether s is an accepted severity label.
func validSeverity(s string) bool {
	switch s {
	case "Critical", "High", "Medium", "Low", "Info":
		return true
	default:
		return false
	}
}

// validStatus reports whether s is an accepted lifecycle status.
func validStatus(s string) bool {
	switch s {
	case "open", "acknowledged", "fixed", "dismissed":
		return true
	default:
		return false
	}
}

// PostFinding records a new finding and returns its ID.
// It panics (aborting the transaction) on invalid input.
func PostFinding(cur realm, realmPath, title, severity, description string) int {
	if realmPath == "" {
		panic("realm path is required")
	}
	if title == "" {
		panic("title is required")
	}
	if !validSeverity(severity) {
		panic("severity must be Critical, High, Medium, Low or Info")
	}
	id := nextID
	nextID++
	findings = append(findings, Finding{
		ID:          id,
		Realm:       realmPath,
		Title:       title,
		Severity:    severity,
		Description: description,
		Reporter:    cur.Previous().Address(),
		Status:      "open",
	})
	return id
}

// GetFinding returns the finding with the given ID.
// It panics if no finding has that ID.
func GetFinding(id int) Finding {
	for _, f := range findings {
		if f.ID == id {
			return f
		}
	}
	panic("finding not found")
}

// ListFindings returns all findings, oldest first.
func ListFindings() []Finding {
	return findings
}

// CountBySeverity returns how many findings carry the given severity.
func CountBySeverity(severity string) int {
	n := 0
	for _, f := range findings {
		if f.Severity == severity {
			n++
		}
	}
	return n
}

// CountByStatus returns how many findings carry the given status.
func CountByStatus(status string) int {
	n := 0
	for _, f := range findings {
		if f.Status == status {
			n++
		}
	}
	return n
}

// Acknowledge marks a finding as seen. Anyone may acknowledge; the reporter
// is the one who later marks it fixed or dismissed.
func Acknowledge(cur realm, id int) {
	for i := range findings {
		if findings[i].ID == id {
			if findings[i].Status != "open" {
				panic("only an open finding can be acknowledged")
			}
			findings[i].Status = "acknowledged"
			return
		}
	}
	panic("finding not found")
}

// MarkFixed marks a finding fixed. Only the original reporter may do this.
func MarkFixed(cur realm, id int) {
	for i := range findings {
		if findings[i].ID == id {
			if findings[i].Reporter != cur.Previous().Address() {
				panic("only the reporter can mark a finding fixed")
			}
			if findings[i].Status != "open" && findings[i].Status != "acknowledged" {
				panic("only an open or acknowledged finding can be marked fixed")
			}
			findings[i].Status = "fixed"
			return
		}
	}
	panic("finding not found")
}

// Dismiss marks a finding dismissed (not valid, or won't fix).
// Only the original reporter may do this.
func Dismiss(cur realm, id int) {
	for i := range findings {
		if findings[i].ID == id {
			if findings[i].Reporter != cur.Previous().Address() {
				panic("only the reporter can dismiss a finding")
			}
			if findings[i].Status != "open" && findings[i].Status != "acknowledged" {
				panic("only an open or acknowledged finding can be dismissed")
			}
			findings[i].Status = "dismissed"
			return
		}
	}
	panic("finding not found")
}

// TotalFindings returns the number of findings ever posted.
func TotalFindings() int {
	return len(findings)
}
