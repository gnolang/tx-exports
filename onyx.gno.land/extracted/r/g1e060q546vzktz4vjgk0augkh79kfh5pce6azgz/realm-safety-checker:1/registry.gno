package realmsafetychecker

import (
	"strconv"
	"strings"
)

// Realm Safety Checker registry.
//
// Anyone can pin a heuristic safety check of another realm here, so the
// tavern notice board is public and append-only. A score is a heuristic
// signal from reading public source, never an audit and never a guarantee.

type Check struct {
	ID       int
	Path     string
	Score    int
	Verdict  string
	Reasons  string
	Reporter string
}

var checks []Check

func RecordCheck(cur realm, path string, score int, verdict string, reasons string) int {
	if !strings.HasPrefix(path, "gno.land/r/") || len(path) > 160 {
		panic("path must be a realm path like gno.land/r/owner/name")
	}
	if score < 0 || score > 100 {
		panic("score must be between 0 and 100")
	}
	if verdict != "SAFE" && verdict != "CAUTION" && verdict != "DANGER" {
		panic("verdict must be SAFE, CAUTION or DANGER")
	}
	if len(reasons) == 0 || len(reasons) > 600 {
		panic("reasons must be 1-600 characters")
	}
	id := len(checks) + 1
	checks = append(checks, Check{
		ID:       id,
		Path:     path,
		Score:    score,
		Verdict:  verdict,
		Reasons:  reasons,
		Reporter: cur.Previous().Address().String(),
	})
	return id
}

func TotalChecks() int {
	return len(checks)
}

func LatestFor(path string) string {
	for i := len(checks) - 1; i >= 0; i-- {
		c := checks[i]
		if c.Path == path {
			return format(c)
		}
	}
	return "no check pinned for " + path
}

func format(c Check) string {
	return "#" + strconv.Itoa(c.ID) + " " + c.Path + " score=" + strconv.Itoa(c.Score) +
		" verdict=" + c.Verdict + " reporter=" + c.Reporter + " reasons=" + c.Reasons
}

func Render(path string) string {
	var b strings.Builder
	b.WriteString("# Realm Safety Checker — Tavern Notice Board\n\n")
	b.WriteString("Heuristic checks of public realm source, pinned on-chain. ")
	b.WriteString("A score is a signal, not an audit and not a guarantee.\n\n")
	b.WriteString("Checks pinned: " + strconv.Itoa(len(checks)) + "\n\n")
	start := len(checks) - 20
	if start < 0 {
		start = 0
	}
	for i := len(checks) - 1; i >= start; i-- {
		c := checks[i]
		b.WriteString("- **" + c.Verdict + " " + strconv.Itoa(c.Score) + "/100** `" + c.Path + "`\n")
		b.WriteString("  " + c.Reasons + "\n")
	}
	if len(checks) == 0 {
		b.WriteString("No checks pinned yet. Be the first to pin one.\n")
	}
	return b.String()
}
