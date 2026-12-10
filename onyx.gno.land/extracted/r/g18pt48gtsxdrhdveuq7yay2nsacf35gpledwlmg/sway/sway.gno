// Package sway is the Sway checker realm.
//
// Auditors read the code. Sway reads the power.
//
// A DAO realm that uses the Sway ledger reports its voting power here each
// time it changes. Gno tells Sway which realm is calling, so a realm can only
// report about itself. Sway works out who can pass or block proposals, keeps a
// dated history of every change in the verdict, and answers "what if"
// questions for free through Render or a read-only query.
package sway

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/g18pt48gtsxdrhdveuq7yay2nsacf35gpledwlmg/sway/power"
)

// selfLink is this realm's gnoweb path, used for links in Render.
const selfLink = "/r/g18pt48gtsxdrhdveuq7yay2nsacf35gpledwlmg/sway"

const (
	maxHistory = 100
	maxHolders = 200
	maxCause   = 120
)

type event struct {
	Seq     int
	When    string
	Cause   string
	Verdict string
	Pass    int
	Block   int
	TopBP   int64
}

type entry struct {
	Path        string
	Holders     []power.Holder
	Delegations map[string]string
	Rule        power.Threshold
	SmallGroup  int
	Last        power.Result
	History     []event
}

var (
	entries = map[string]*entry{}
	paths   []string
	seq     int
)

// Report records a realm's current voting power. Only realms can call it, and
// only about themselves: the realm path comes from Gno, not from the caller.
func Report(cur realm, holders []power.Holder, delegations map[string]string, rule power.Threshold, smallGroup int, cause string) {
	path := cur.Previous().PkgPath()
	if path == "" {
		panic("sway: only realms can report their own voting power")
	}
	if len(holders) > maxHolders {
		panic("sway: too many holders")
	}
	if len(cause) > maxCause {
		cause = cause[:maxCause]
	}

	// Copy everything so Sway keeps its own record.
	hs := make([]power.Holder, len(holders))
	copy(hs, holders)
	ds := map[string]string{}
	for _, h := range hs {
		if to, ok := delegations[h.ID]; ok {
			ds[h.ID] = to
		}
	}

	res := power.Analyze(hs, ds, rule, smallGroup)
	e, ok := entries[path]
	if !ok {
		e = &entry{Path: path}
		entries[path] = e
		paths = append(paths, path)
	}
	changed := !ok || e.Last.Verdict != res.Verdict || e.Last.PassNumber != res.PassNumber ||
		e.Last.BlockNumber != res.BlockNumber || e.Last.TopShareBP != res.TopShareBP
	e.Holders = hs
	e.Delegations = ds
	e.Rule = rule
	e.SmallGroup = smallGroup
	e.Last = res
	if changed {
		seq++
		e.History = append(e.History, event{
			Seq:     seq,
			When:    time.Now().UTC().Format("2006-01-02 15:04 UTC"),
			Cause:   cause,
			Verdict: res.Verdict,
			Pass:    res.PassNumber,
			Block:   res.BlockNumber,
			TopBP:   res.TopShareBP,
		})
		if len(e.History) > maxHistory {
			e.History = e.History[len(e.History)-maxHistory:]
		}
	}
}

// Verdict returns "red", "amber", "green" or "grey" for a realm.
// Realms that never reported are "grey". Other realms can call this before
// accepting deposits.
func Verdict(path string) string {
	e, ok := entries[path]
	if !ok {
		return power.Grey
	}
	return e.Last.Verdict
}

// WhatIf shows what would change if one member handed its votes to another.
// It changes nothing.
func WhatIf(path, from, to string) string {
	e, ok := entries[path]
	if !ok {
		return "**GREY**: " + path + " does not report to Sway, so Sway can't clear it."
	}
	d := map[string]string{}
	for k, v := range e.Delegations {
		d[k] = v
	}
	if from == to {
		delete(d, from)
	} else {
		d[from] = to
	}
	after := power.Analyze(e.Holders, d, e.Rule, e.SmallGroup)
	before := e.Last
	var sb strings.Builder
	sb.WriteString("### What if " + from + " hands its votes to " + to + "?\n\n")
	sb.WriteString("Nothing is changed by this check.\n\n")
	sb.WriteString("- Now: **" + power.Badge(before) + "**, Pass Number " + strconv.Itoa(before.PassNumber) + "\n")
	sb.WriteString("- After: **" + power.Badge(after) + "**, Pass Number " + strconv.Itoa(after.PassNumber) + "\n\n")
	if after.Verdict == power.Red && before.Verdict != power.Red {
		sb.WriteString("Warning: after this, " + after.Controllers[0].ID + " could pass proposals alone.\n\n")
	}
	sb.WriteString(power.Markdown(after, e.Rule))
	return sb.String()
}

// Render serves Sway's pages:
//
//	""                              overview of reporting realms
//	"check/<realm path>"            full report
//	"history/<realm path>"          dated changes in the verdict
//	"json/<realm path>"             key numbers as JSON
//	"whatif/<from>/<to>/<realm path>" free what-if check
func Render(path string) string {
	switch {
	case path == "":
		return renderHome()
	case strings.HasPrefix(path, "check/"):
		return renderCheck(strings.TrimPrefix(path, "check/"))
	case strings.HasPrefix(path, "history/"):
		return renderHistory(strings.TrimPrefix(path, "history/"))
	case strings.HasPrefix(path, "json/"):
		return renderJSON(strings.TrimPrefix(path, "json/"))
	case strings.HasPrefix(path, "whatif/"):
		parts := strings.SplitN(strings.TrimPrefix(path, "whatif/"), "/", 3)
		if len(parts) != 3 {
			return "Use whatif/<from>/<to>/<realm path>"
		}
		return WhatIf(parts[2], parts[0], parts[1])
	default:
		return "Page not found. Go to [Sway](" + selfLink + ")."
	}
}

func renderHome() string {
	var sb strings.Builder
	sb.WriteString("# Sway\n\n")
	sb.WriteString("Auditors read the code. Sway reads the power.\n\n")
	sb.WriteString("Sway shows how many members it takes to pass or block a proposal in a DAO, ")
	sb.WriteString("following every hand-over of votes. Realms report through the Sway ledger, ")
	sb.WriteString("and Gno itself confirms which realm is reporting.\n\n")
	if len(paths) == 0 {
		sb.WriteString("No realm has reported yet.\n")
		return sb.String()
	}
	sb.WriteString("## Reporting realms\n\n")
	for _, p := range paths {
		e := entries[p]
		sb.WriteString("- [" + p + "](" + selfLink + ":check/" + p + "): **" + power.Badge(e.Last) +
			"**, Pass Number " + strconv.Itoa(e.Last.PassNumber) + "\n")
	}
	return sb.String()
}

func renderCheck(p string) string {
	e, ok := entries[p]
	if !ok {
		return "# " + p + "\n\n**GREY**: this realm does not report to Sway, so Sway can't clear it.\n"
	}
	var sb strings.Builder
	sb.WriteString("# " + p + "\n\n")
	sb.WriteString(power.Markdown(e.Last, e.Rule))
	if !(e.Rule.Num == 2 && e.Rule.Den == 3) {
		alt := power.Threshold{Num: 2, Den: 3}
		r2 := power.Analyze(e.Holders, e.Delegations, alt, e.SmallGroup)
		if r2.Verdict != power.Grey {
			sb.WriteString("\nIf the rule were " + power.RuleText(alt) + ": Pass Number " + strconv.Itoa(r2.PassNumber) +
				", Block Number " + strconv.Itoa(r2.BlockNumber) + ".\n")
		}
	}
	sb.WriteString("\n[History](" + selfLink + ":history/" + p + ") · [JSON](" + selfLink + ":json/" + p + ")\n\n")
	sb.WriteString("This data is reported by the realm itself. Read its source to see how it reports.\n")
	return sb.String()
}

func renderHistory(p string) string {
	e, ok := entries[p]
	if !ok {
		return "# " + p + "\n\nNo history: this realm does not report to Sway.\n"
	}
	var sb strings.Builder
	sb.WriteString("# History: " + p + "\n\n")
	sb.WriteString("Each line is a change in the verdict, newest first.\n\n")
	for i := len(e.History) - 1; i >= 0; i-- {
		h := e.History[i]
		sb.WriteString("- #" + strconv.Itoa(h.Seq) + " " + h.When + ": **" + strings.ToUpper(h.Verdict) +
			"**, Pass " + strconv.Itoa(h.Pass) + ", Block " + strconv.Itoa(h.Block) +
			", largest share " + power.Percent(h.TopBP) + ". Cause: " + h.Cause + "\n")
	}
	return sb.String()
}

func renderJSON(p string) string {
	e, ok := entries[p]
	if !ok {
		return "{\"verdict\":\"grey\",\"reason\":\"not reporting to Sway\"}"
	}
	return power.JSON(e.Last, e.Rule)
}
