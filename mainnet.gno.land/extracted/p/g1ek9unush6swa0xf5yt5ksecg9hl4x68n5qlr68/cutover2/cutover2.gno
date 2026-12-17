package cutover2

import (
	"strconv"
	"strings"
)

// Version is the contract any upgradeable Gno realm implements to participate
// in Blue/Green routing (both gnoweb Render and cross-realm Exec writes)
// with deterministic pre-promotion invariant verification.
type Version interface {
	VersionID() string
	Render(path string) string
	StateDigest() map[string]int64
	Routes() []string
	Exec(cur realm, caller address, action string, arg string) string
}

type RuleKind string

const (
	RuleExactMatch         RuleKind = "EXACT_MATCH"
	RuleNoDecrease         RuleKind = "NO_DECREASE"
	RuleMaxValue           RuleKind = "MAX_VALUE"
	RuleRequiredRoute      RuleKind = "REQUIRED_ROUTE"
	RuleMinBankerBalance   RuleKind = "MIN_BANKER_BALANCE"
	RuleExactBankerBalance RuleKind = "EXACT_BANKER_BALANCE"
)

type Rule struct {
	Key       string
	Kind      RuleKind
	Threshold int64
}

type Violation struct {
	Key      string
	Kind     RuleKind
	Expected string
	Actual   string
	Message  string
}

type Report struct {
	Passed       bool
	FromVersion  string
	ToVersion    string
	CheckedRules int
	Violations   []Violation
}

// Verify checks Blue vs Green using reported StateDigest and Routes.
func Verify(blue Version, green Version, rules []Rule) Report {
	return VerifyWithCoins(blue, green, nil, nil, rules)
}

// VerifyWithCoins runs deterministic shadow-invariant checks comparing active Blue (v1)
// against candidate Green (v2), including unforgeable on-chain banker coin snapshots
// read directly by the router from each version's GnoVM realm address.
func VerifyWithCoins(blue Version, green Version, blueCoins map[string]int64, greenCoins map[string]int64, rules []Rule) Report {
	fromID := "none"
	if blue != nil {
		fromID = blue.VersionID()
	}
	rep := Report{Passed: true, FromVersion: fromID, ToVersion: "nil"}

	if green == nil {
		rep.Passed = false
		rep.Violations = append(rep.Violations, Violation{
			Key: "green", Kind: "NON_NIL", Expected: "non-nil Version", Actual: "nil",
			Message: "candidate green version is nil",
		})
		return rep
	}

	rep.ToVersion = green.VersionID()
	if strings.TrimSpace(rep.ToVersion) == "" {
		rep.Passed = false
		rep.Violations = append(rep.Violations, Violation{
			Key: "version_id", Kind: "NON_EMPTY", Expected: "non-empty ID", Actual: `""`,
			Message: "candidate green version ID is empty",
		})
	}

	rep.CheckedRules++
	if strings.TrimSpace(green.Render("")) == "" {
		rep.Passed = false
		rep.Violations = append(rep.Violations, Violation{
			Key: "render_root", Kind: "NON_EMPTY_RENDER", Expected: "non-empty Render(\"\")", Actual: "empty",
			Message: "green root Render(\"\") returned empty output",
		})
	}

	var blueDigest map[string]int64
	if blue != nil {
		blueDigest = blue.StateDigest()
	}
	greenDigest := green.StateDigest()

	greenRoutes := make(map[string]bool)
	for _, rt := range green.Routes() {
		greenRoutes[rt] = true
	}

	for _, rule := range rules {
		rep.CheckedRules++
		switch rule.Kind {
		case RuleExactMatch:
			expected := rule.Threshold
			if blueDigest != nil {
				if bv, ok := blueDigest[rule.Key]; ok {
					expected = bv
				}
			}
			actual, ok := greenDigest[rule.Key]
			if !ok {
				rep.Passed = false
				rep.Violations = append(rep.Violations, Violation{
					Key: rule.Key, Kind: rule.Kind, Expected: strconv.FormatInt(expected, 10), Actual: "MISSING",
					Message: "missing conserved state key: " + rule.Key,
				})
			} else if actual != expected {
				rep.Passed = false
				rep.Violations = append(rep.Violations, Violation{
					Key: rule.Key, Kind: rule.Kind, Expected: strconv.FormatInt(expected, 10), Actual: strconv.FormatInt(actual, 10),
					Message: "state conservation drift on " + rule.Key,
				})
			}

		case RuleNoDecrease:
			minExpected := rule.Threshold
			if blueDigest != nil {
				if bv, ok := blueDigest[rule.Key]; ok && bv > minExpected {
					minExpected = bv
				}
			}
			actual, ok := greenDigest[rule.Key]
			if !ok {
				rep.Passed = false
				rep.Violations = append(rep.Violations, Violation{
					Key: rule.Key, Kind: rule.Kind, Expected: ">=" + strconv.FormatInt(minExpected, 10), Actual: "MISSING",
					Message: "missing monotonic state key: " + rule.Key,
				})
			} else if actual < minExpected {
				rep.Passed = false
				rep.Violations = append(rep.Violations, Violation{
					Key: rule.Key, Kind: rule.Kind, Expected: ">=" + strconv.FormatInt(minExpected, 10), Actual: strconv.FormatInt(actual, 10),
					Message: "monotonic regression on " + rule.Key,
				})
			}

		case RuleMaxValue:
			actual, ok := greenDigest[rule.Key]
			if !ok {
				rep.Passed = false
				rep.Violations = append(rep.Violations, Violation{
					Key: rule.Key, Kind: rule.Kind, Expected: "<=" + strconv.FormatInt(rule.Threshold, 10), Actual: "MISSING",
					Message: "missing capped state key: " + rule.Key,
				})
			} else if actual > rule.Threshold {
				rep.Passed = false
				rep.Violations = append(rep.Violations, Violation{
					Key: rule.Key, Kind: rule.Kind, Expected: "<=" + strconv.FormatInt(rule.Threshold, 10), Actual: strconv.FormatInt(actual, 10),
					Message: "risk cap exceeded on " + rule.Key,
				})
			}

		case RuleRequiredRoute:
			if !greenRoutes[rule.Key] {
				rep.Passed = false
				rep.Violations = append(rep.Violations, Violation{
					Key: rule.Key, Kind: rule.Kind, Expected: "route present", Actual: "MISSING",
					Message: "required gnoweb route dropped: /" + rule.Key,
				})
			} else if strings.TrimSpace(green.Render(rule.Key)) == "" {
				rep.Passed = false
				rep.Violations = append(rep.Violations, Violation{
					Key: rule.Key, Kind: rule.Kind, Expected: "non-empty render", Actual: "empty",
					Message: "required gnoweb route renders empty: /" + rule.Key,
				})
			}

		case RuleMinBankerBalance:
			minExpected := rule.Threshold
			if blueCoins != nil {
				if bv := blueCoins[rule.Key]; bv > minExpected {
					minExpected = bv
				}
			}
			actual := int64(0)
			if greenCoins != nil {
				actual = greenCoins[rule.Key]
			}
			if actual < minExpected {
				rep.Passed = false
				rep.Violations = append(rep.Violations, Violation{
					Key: rule.Key, Kind: rule.Kind,
					Expected: ">=" + strconv.FormatInt(minExpected, 10) + " " + rule.Key,
					Actual:   strconv.FormatInt(actual, 10) + " " + rule.Key,
					Message:  "unforgeable banker balance below floor on " + rule.Key,
				})
			}

		case RuleExactBankerBalance:
			expected := rule.Threshold
			if blueCoins != nil {
				if bv, ok := blueCoins[rule.Key]; ok && bv > 0 {
					expected = bv
				}
			}
			actual := int64(0)
			if greenCoins != nil {
				actual = greenCoins[rule.Key]
			}
			if actual != expected {
				rep.Passed = false
				rep.Violations = append(rep.Violations, Violation{
					Key: rule.Key, Kind: rule.Kind,
					Expected: strconv.FormatInt(expected, 10) + " " + rule.Key,
					Actual:   strconv.FormatInt(actual, 10) + " " + rule.Key,
					Message:  "unforgeable banker balance mismatch on " + rule.Key,
				})
			}
		}
	}

	return rep
}

// EscapeMarkdown prevents user strings from breaking Markdown tables or injecting HTML/links.
func EscapeMarkdown(s string) string {
	s = strings.ReplaceAll(s, "\r", " ")
	s = strings.ReplaceAll(s, "\n", " ")
	s = strings.ReplaceAll(s, "|", "\\|")
	s = strings.ReplaceAll(s, "[", "\\[")
	s = strings.ReplaceAll(s, "]", "\\]")
	s = strings.ReplaceAll(s, "<", "&lt;")
	s = strings.ReplaceAll(s, ">", "&gt;")
	return strings.TrimSpace(s)
}

func FormatReport(rep Report) string {
	var b strings.Builder
	status := "PASS"
	if !rep.Passed {
		status = "BLOCKED"
	}
	b.WriteString("**Status:** `" + status + "` | **Transition:** `" + EscapeMarkdown(rep.FromVersion) + " -> " + EscapeMarkdown(rep.ToVersion) + "` | **Checks:** " + strconv.Itoa(rep.CheckedRules) + "\n\n")
	if len(rep.Violations) == 0 {
		b.WriteString("All deterministic shadow & banker invariants passed.\n")
		return b.String()
	}
	b.WriteString("| Key | Rule | Expected | Actual | Reason |\n")
	b.WriteString("| :--- | :--- | :--- | :--- | :--- |\n")
	for _, v := range rep.Violations {
		b.WriteString("| `" + EscapeMarkdown(v.Key) + "` | `" + string(v.Kind) + "` | `" + EscapeMarkdown(v.Expected) + "` | `" + EscapeMarkdown(v.Actual) + "` | " + EscapeMarkdown(v.Message) + " |\n")
	}
	return b.String()
}
