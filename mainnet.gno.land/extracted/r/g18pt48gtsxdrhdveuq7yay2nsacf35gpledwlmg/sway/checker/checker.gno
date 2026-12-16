// Package checker is the Sway checker realm.
//
// Auditors read the code. Sway reads the power.
//
// A DAO realm that keeps its votes in the Sway ledger reports its voting power
// here each time it changes. Gno tells Sway which realm is calling, so a realm
// can only report about itself. Sway works out who can pass or block
// proposals, keeps a dated history of every change in the verdict, and
// answers "what if" questions for free through Render or a read-only query.
package checker

import (
	"net/url"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g18pt48gtsxdrhdveuq7yay2nsacf35gpledwlmg/sway/power"
	"gno.land/p/g18pt48gtsxdrhdveuq7yay2nsacf35gpledwlmg/sway/view"
)

// selfLink is this realm's gnoweb path, used for links in Render.
const selfLink = "/r/g18pt48gtsxdrhdveuq7yay2nsacf35gpledwlmg/sway/checker"

// webPage is Sway's page for people who have never used Gno.
const webPage = "https://sway-guard.vercel.app"

const (
	maxHistory = 100
	maxHolders = 200
	maxCause   = 120
	maxName    = 40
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
	Name        string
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

// cleanName keeps a display name short and plain: letters, digits, spaces,
// '-', '_' and '.'. Anything else is dropped, so a name cannot add markdown.
func cleanName(s string) string {
	var sb strings.Builder
	for _, r := range s {
		ok := (r >= 'a' && r <= 'z') || (r >= 'A' && r <= 'Z') || (r >= '0' && r <= '9') ||
			r == ' ' || r == '-' || r == '_' || r == '.'
		if ok && sb.Len() < maxName {
			sb.WriteRune(r)
		}
	}
	return strings.TrimSpace(sb.String())
}

// Report records a realm's current voting power. Only realms can call it, and
// only about themselves: the realm path comes from Gno, not from the caller.
func Report(cur realm, name string, holders []power.Holder, delegations map[string]string, rule power.Threshold, smallGroup int, cause string) {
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
	e.Name = cleanName(name)
	if e.Name == "" {
		e.Name = view.Name(path)
	}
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
// Realms that never reported are "grey". Any realm can call this before it
// acts, for example to pause payouts while a DAO is red.
func Verdict(path string) string {
	e, ok := entries[path]
	if !ok {
		return power.Grey
	}
	return e.Last.Verdict
}

// order lists a DAO's members in their steady order, so colours stay put.
func (e *entry) order() []string {
	ids := make([]string, len(e.Holders))
	for i, h := range e.Holders {
		ids[i] = h.ID
	}
	return ids
}

// WhatIf shows what would change if one member handed its votes to another.
// It changes nothing.
func WhatIf(path, from, to string) string {
	e, ok := entries[path]
	if !ok {
		return "> [!NOTE] GREY\n> This realm does not report to Sway, so Sway cannot clear it.\n"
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
	sb.WriteString("# What if " + from + " hands its votes to " + to + "?\n\n")
	sb.WriteString(e.Name + ". Nothing is changed by this check.\n\n")
	sb.WriteString("Now: " + view.Dot(before.Verdict) + " **" + view.Word(before.Verdict) + "**, " +
		strconv.Itoa(before.PassNumber) + " to pass a proposal.\n\n")
	sb.WriteString("After: " + view.Dot(after.Verdict) + " **" + view.Word(after.Verdict) + "**, " +
		strconv.Itoa(after.PassNumber) + " to pass a proposal.\n\n")
	if after.Verdict == power.Red && before.Verdict != power.Red {
		sb.WriteString("> [!CAUTION] Takeover\n> After this, " + after.Controllers[0].ID +
			" could pass proposals alone. With the Sway guard on, the ledger refuses this hand-over.\n\n")
	} else {
		sb.WriteString(view.Verdict(after) + "\n")
	}
	if after.Verdict != power.Grey {
		sb.WriteString(view.Bar(after, e.Rule, e.order()) + "\n")
		sb.WriteString(view.Holders(after) + "\n")
	}
	sb.WriteString(view.Button("Back to the check", selfLink+":check/"+path) + "\n")
	return sb.String()
}

// Render serves Sway's pages:
//
//	""                                   all reporting DAOs
//	"json"                               all reporting DAOs as JSON
//	"check/<realm path>"                 full report
//	"history/<realm path>"               dated changes in the verdict
//	"json/<realm path>"                  key numbers as JSON
//	"whatif/<from>/<to>/<realm path>"    free what-if check
//	"whatif?dao=<path>&from=<a>&to=<b>"  the same, from the form on a check page
func Render(path string) string {
	switch {
	case path == "":
		return renderHome()
	case path == "json":
		return renderList()
	case strings.HasPrefix(path, "check/"):
		return renderCheck(strings.TrimPrefix(path, "check/"))
	case strings.HasPrefix(path, "history/"):
		return renderHistory(strings.TrimPrefix(path, "history/"))
	case strings.HasPrefix(path, "json/"):
		return renderJSON(strings.TrimPrefix(path, "json/"))
	case strings.HasPrefix(path, "whatif?"):
		q, err := url.ParseQuery(strings.TrimPrefix(path, "whatif?"))
		if err != nil || q.Get("dao") == "" || q.Get("from") == "" || q.Get("to") == "" {
			return "Fill in who hands over and who receives. Go back to [Sway](" + selfLink + ")."
		}
		return WhatIf(q.Get("dao"), strings.TrimSpace(q.Get("from")), strings.TrimSpace(q.Get("to")))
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
	sb.WriteString("**Sway stops quiet takeovers in Gno DAOs.** Auditors read the code. Sway reads the power.\n\n")
	sb.WriteString("For every DAO below, Sway shows how many members it takes to pass a proposal, following every hand-over of votes. ")
	sb.WriteString("With the Sway guard on, the DAO refuses any hand-over that would let one member decide alone. ")
	sb.WriteString("Each DAO reports for itself, and Gno confirms which realm is reporting.\n\n")
	sb.WriteString(view.Button("Try the takeover in your browser", webPage) + "\n\n")
	if len(paths) == 0 {
		sb.WriteString("No DAO has reported yet.\n")
		return sb.String()
	}
	sb.WriteString("## DAOs that report to Sway\n\n")
	// Cards, at most four per row.
	for start := 0; start < len(paths); start += 4 {
		end := start + 4
		if end > len(paths) {
			end = len(paths)
		}
		cards := []string{}
		for _, p := range paths[start:end] {
			e := entries[p]
			card := "**[" + e.Name + "](" + selfLink + ":check/" + p + ")**\n\n" +
				view.Dot(e.Last.Verdict) + " " + view.Word(e.Last.Verdict) + "\n\n"
			if e.Last.Verdict != power.Grey {
				card += strconv.Itoa(e.Last.PassNumber) + " to pass a proposal\n"
			}
			cards = append(cards, card)
		}
		sb.WriteString("<gno-columns>\n" + strings.Join(cards, "<gno-columns-sep>\n") + "</gno-columns>\n\n")
	}
	sb.WriteString("## Use Sway from another realm\n\n")
	sb.WriteString("Any realm can ask Sway before it acts. It is a plain import and a read:\n\n")
	sb.WriteString("```go\nif checker.Verdict(\"gno.land/r/<your-dao>\") == \"red\" {\n\tpanic(\"payouts paused: one member can pass proposals alone\")\n}\n```\n")
	return sb.String()
}

func renderCheck(p string) string {
	e, ok := entries[p]
	if !ok {
		return "# Not reporting\n\n`" + p + "`\n\n> [!NOTE] GREY\n> This realm does not report to Sway, so Sway cannot clear it.\n"
	}
	r := e.Last
	var sb strings.Builder
	sb.WriteString("# " + e.Name + "\n\n")
	sb.WriteString("`" + p + "`\n\n")
	sb.WriteString(view.Verdict(r) + "\n")
	if r.Verdict == power.Grey {
		sb.WriteString(r.Reason + "\n")
		return sb.String()
	}
	sb.WriteString(view.Bar(r, e.Rule, e.order()) + "\n")
	sb.WriteString(view.Stats(r) + "\n")
	sb.WriteString("A proposal passes with " + power.RuleText(e.Rule) + ". No quorum, abstentions or vetoes are modelled.\n\n")

	sb.WriteString("## Who holds the votes\n\n")
	sb.WriteString(view.Holders(r) + "\n")
	sb.WriteString("Smallest group that can pass a proposal: **" + names(r.PassGroup) + "**. ")
	sb.WriteString("Smallest group that can block one: **" + names(r.BlockGroup) + "**.\n\n")
	if !(e.Rule.Num == 2 && e.Rule.Den == 3) {
		alt := power.Threshold{Num: 2, Den: 3}
		r2 := power.Analyze(e.Holders, e.Delegations, alt, e.SmallGroup)
		if r2.Verdict != power.Grey {
			sb.WriteString("If the rule were " + power.RuleText(alt) + ": " + strconv.Itoa(r2.PassNumber) +
				" to pass, " + strconv.Itoa(r2.BlockNumber) + " to block.\n\n")
		}
	}

	sb.WriteString("## What if?\n\n")
	sb.WriteString("Check a hand-over before anyone makes it. Nothing is changed.\n\n")
	sb.WriteString("<gno-form path=\"whatif\">\n")
	sb.WriteString("<gno-input name=\"from\" placeholder=\"Who hands over, e.g. di\" />\n")
	sb.WriteString("<gno-input name=\"to\" placeholder=\"Who receives, e.g. bob\" />\n")
	sb.WriteString("<gno-input name=\"dao\" value=\"" + p + "\" readonly=\"true\" description=\"DAO\" />\n")
	sb.WriteString("</gno-form>\n\n")

	sb.WriteString(view.Button("History", selfLink+":history/"+p) + "\n")
	sb.WriteString(view.Button("JSON", selfLink+":json/"+p) + "\n")
	sb.WriteString(view.Button("DAO page", "/"+strings.TrimPrefix(p, "gno.land/")) + "\n\n")
	sb.WriteString("This data is reported by the DAO itself; Gno confirms which realm sent it. Read the DAO's source to see how it reports.\n")
	return sb.String()
}

func names(cs []power.Controller) string {
	ids := []string{}
	for _, c := range cs {
		ids = append(ids, c.ID)
	}
	return strings.Join(ids, ", ")
}

func renderHistory(p string) string {
	e, ok := entries[p]
	if !ok {
		return "# Not reporting\n\n`" + p + "`\n\nNo history: this realm does not report to Sway.\n"
	}
	var sb strings.Builder
	sb.WriteString("# History: " + e.Name + "\n\n")
	sb.WriteString("Each line is a change in the verdict, newest first. Times are block times in UTC.\n\n")
	for i := len(e.History) - 1; i >= 0; i-- {
		h := e.History[i]
		sb.WriteString("- " + view.Dot(h.Verdict) + " **" + view.Word(h.Verdict) + "** · " + h.When +
			" · " + strconv.Itoa(h.Pass) + " to pass, " + strconv.Itoa(h.Block) + " to block, largest share " +
			power.Percent(h.TopBP) + ". " + h.Cause + "\n")
	}
	sb.WriteString("\n" + view.Button("Back to the check", selfLink+":check/"+p) + "\n")
	return sb.String()
}

// renderList lists every reporting DAO as JSON. Names hold only letters,
// digits, spaces, '-', '_' and '.', and paths come from Gno, so no escaping
// is needed.
func renderList() string {
	var sb strings.Builder
	sb.WriteString("[")
	for i, p := range paths {
		e := entries[p]
		if i > 0 {
			sb.WriteString(",")
		}
		sb.WriteString("{\"path\":\"" + p + "\",\"name\":\"" + e.Name + "\",\"verdict\":\"" + e.Last.Verdict +
			"\",\"pass\":" + strconv.Itoa(e.Last.PassNumber) + ",\"block\":" + strconv.Itoa(e.Last.BlockNumber) + "}")
	}
	sb.WriteString("]")
	return sb.String()
}

func renderJSON(p string) string {
	e, ok := entries[p]
	if !ok {
		return "{\"verdict\":\"grey\",\"reason\":\"not reporting to Sway\"}"
	}
	return power.JSON(e.Last, e.Rule)
}
