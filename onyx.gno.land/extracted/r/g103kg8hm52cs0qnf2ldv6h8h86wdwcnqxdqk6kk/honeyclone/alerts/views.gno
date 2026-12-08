package alerts

import (
	"strconv"
	"strings"
	"time"
)

// Check tells what one circle knows about a version of code: alert, disputed,
// retracted, nothing, no agreement, testing or unknown. None of them means safe.
func Check(circleID, tree string) string {
	key := circleID + "|" + tree
	if !files.Has(key) {
		return "unknown"
	}
	r := files.Get(key).(*file).last()
	if r.state == "" {
		return "testing"
	}
	return r.state
}

// Blocked reports whether one of the circles (separated by commas) has an
// alert. Other realms call this before they accept some code. An undecided or
// challenged alert still blocks: stopping is fast, reopening is slow.
func Blocked(circleIDs, tree string) bool {
	for _, id := range strings.Split(circleIDs, ",") {
		if s := Check(id, tree); s == "alert" || s == "disputed" {
			return true
		}
	}
	return false
}

func HasCircle(id string) bool { return circles.Has(id) }
func Owed() int64              { return owed }

func Credit(who string) int64 {
	if !credits.Has(who) {
		return 0
	}
	return credits.Get(who).(int64)
}

// Circle gives a circle as JSON. Every value has a checked format.
func Circle(id string) string {
	c := findCircle(id)
	return `{"id":"` + c.id + `","bond":` + i64(c.bond) + `,"alerts":` + strconv.Itoa(c.alerts) +
		`,"witnesses":["` + strings.Join(c.witnesses, `","`) + `"],"arbiters":["` + strings.Join(c.arbiters, `","`) + `"]}`
}

// Code gives the last round about a version of code as JSON.
func Code(circleID, tree string) string {
	if !files.Has(circleID + "|" + tree) {
		return "null"
	}
	r := files.Get(circleID + "|" + tree).(*file).last()
	out := `{"circle":"` + circleID + `","tree":"` + tree + `","round":` + strconv.Itoa(r.number) +
		`,"phase":"` + r.Phase(now()) + `","state":"` + Check(circleID, tree) + `","facts":"` + r.Result() +
		`","people":["` + strings.Join(r.People(), `","`) + `"],"bondsHeld":` + strconv.FormatBool(r.bondsHeld) +
		`,"closedAt":` + i64(r.closedAt) + `,"now":` + i64(now()) + `,"block":` + i64(block()) + `,"challenge":`
	if c := r.challenge; c != nil {
		return out + `{"by":"` + c.by + `","reason":"` + c.reason + `","at":` + i64(c.at) + `,"votes":` + strconv.Itoa(len(c.votes)) + `,"over":"` + c.over + `"}}`
	}
	return out + "null}"
}

// Recent lists the last alerts, newest first, as JSON.
func Recent() string {
	out := []string{}
	for i := len(recent) - 1; i >= 0; i-- {
		p := strings.Split(recent[i], "|")
		out = append(out, Code(p[0], p[1]))
	}
	return "[" + strings.Join(out, ",") + "]"
}

func Render(path string) string {
	if p := strings.Split(path, "|"); len(p) == 2 && files.Has(path) {
		return page(p[0], p[1])
	}
	if path != "" {
		return "# Not found\n\nNothing is recorded here. This does not mean that the code is safe.\n"
	}
	out := "# Honeyclone alerts\n\nSome code tried to steal bait: invented keys and wallets. Three people saw the same thing, apart from each other.\n\n" +
		"* An alert talks about **one exact version** of code, not about its author.\n" +
		"* Nothing here ever means **safe**.\n" +
		"* This realm has no owner. Nobody can delete an alert.\n\n" +
		"Circles: " + strconv.Itoa(circles.Size()) + "\n\n## Last alerts\n\n| Code | State | What it did |\n| --- | --- | --- |\n"
	for i := len(recent) - 1; i >= 0; i-- {
		p := strings.Split(recent[i], "|")
		r := files.Get(recent[i]).(*file).last()
		out += "| `" + p[1][:12] + "` | " + r.state + " | `" + r.Result() + "` |\n"
	}
	return out
}

func page(circleID, tree string) string {
	r := files.Get(circleID + "|" + tree).(*file).last()
	out := "# Code " + tree[:12] + "\n\nState: **" + Check(circleID, tree) + "**\n\nFull fingerprint: `" + tree + "`\n\nCircle: `" + circleID + "`\n\n"
	if r.Result() != "" {
		out += "What the witnesses saw: `" + r.Result() + "`\n\n"
	}
	if r.closedAt > 0 {
		out += "Decided: " + time.Unix(r.closedAt, 0).UTC().Format("2006-01-02 15:04") + " UTC\n\n"
	}
	out += "People in this round: " + strconv.Itoa(r.Size()) + "\n"
	if r.challenge != nil {
		s := r.challenge.over
		if s == "" {
			s = "waiting for the arbiters"
		}
		out += "\nChallenge: **" + s + "**\n"
	}
	return out
}

func i64(v int64) string { return strconv.FormatInt(v, 10) }
