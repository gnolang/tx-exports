// Package sightglass keeps public checks over other realms' live state.
//
// A check is a small function written in its author's own realm and
// registered from that realm's init, so its source is public. Anyone can
// see a check's live verdict on its page without a wallet, record a run in
// a transaction to pin the verdict at the current block height, or call
// Healthy from another realm to gate an action on it.
package sightglass

import (
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

const (
	keepRecent = 32  // recorded runs kept per check, newest last
	keepFlips  = 256 // verdict changes kept per check
	maxName    = 80
	maxDesc    = 400
	maxMsg     = 280
)

// Run is one recorded run of a check.
type Run struct {
	Height int64
	OK     bool
	Msg    string
	Caller address
}

type check struct {
	id        int
	name      string
	desc      string
	realm     string
	fn        func() (bool, string)
	runs      int
	recent    []Run
	flips     []Run
	firstFail *Run
}

var (
	checks = avl.NewTree() // key(id) -> *check
	count  int
)

func key(id int) string { return ufmt.Sprintf("%06d", id) }

func get(id int) *check {
	v := checks.Get(key(id))
	if v == nil {
		panic(ufmt.Sprintf("sightglass: no check %d", id))
	}
	return v.(*check)
}

func clip(s string, n int) string {
	if len(s) <= n {
		return s
	}
	return s[:n] + "…"
}

// Register adds a check and returns its id. Call it from a realm's code,
// usually its init, so the check's source sits at that realm's path.
func Register(cur realm, name, desc string, fn func() (bool, string)) int {
	prev := cur.Previous()
	if !prev.IsCode() {
		panic("sightglass: register checks from a realm's code")
	}
	if fn == nil {
		panic("sightglass: nil check")
	}
	if strings.TrimSpace(name) == "" {
		panic("sightglass: empty name")
	}
	count++
	checks.Set(key(count), &check{
		id:    count,
		name:  clip(name, maxName),
		desc:  clip(desc, maxDesc),
		realm: prev.PkgPath(),
		fn:    fn,
	})
	return count
}

// eval runs a check and clips its message. A check that panics aborts
// the whole transaction: Gno doesn't let a panic cross a realm boundary,
// so there is nothing to recover here.
func eval(c *check) (bool, string) {
	ok, msg := c.fn()
	return ok, clip(msg, maxMsg)
}

// Status runs a check now, without recording anything.
func Status(id int) (bool, string) { return eval(get(id)) }

// Healthy runs a check now and reports whether it passes. Other realms can
// call it to refuse an action while a check fails.
func Healthy(id int) bool {
	ok, _ := eval(get(id))
	return ok
}

// Preview runs a check now and returns its verdict as text.
func Preview(id int) string {
	ok, msg := Status(id)
	return verdict(ok) + ": " + msg
}

// RecordRun runs a check and pins the verdict at the current block height.
func RecordRun(cur realm, id int) string {
	c := get(id)
	ok, msg := eval(c)
	r := Run{Height: runtime.ChainHeight(), OK: ok, Msg: msg, Caller: cur.Previous().Address()}
	if c.runs == 0 || c.recent[len(c.recent)-1].OK != ok {
		c.flips = append(c.flips, r)
		if len(c.flips) > keepFlips {
			c.flips = c.flips[len(c.flips)-keepFlips:]
		}
	}
	if !ok && c.firstFail == nil {
		f := r
		c.firstFail = &f
	}
	c.recent = append(c.recent, r)
	if len(c.recent) > keepRecent {
		c.recent = c.recent[len(c.recent)-keepRecent:]
	}
	c.runs++
	return verdict(ok) + ": " + msg
}

// Count returns how many checks are registered.
func Count() int { return count }

func verdict(ok bool) string {
	if ok {
		return "PASS"
	}
	return "FAIL"
}

func sourceLink(path string) string {
	return ufmt.Sprintf("[%s](%s$source)", path, strings.TrimPrefix(path, "gno.land"))
}

// Render shows the list of checks with their recorded verdicts, or, at
// "check/<id>", one check run live.
func Render(path string) string {
	if strings.HasPrefix(path, "check/") {
		id, err := strconv.Atoi(strings.TrimPrefix(path, "check/"))
		if err != nil {
			return "# Not found\n\nNo check with that number."
		}
		return renderCheck(get(id))
	}
	return renderList()
}

func renderList() string {
	var sb strings.Builder
	sb.WriteString("# Sightglass\n\nPublic checks on what realms really hold. Each check is a few lines of Go-style code in its author's realm. Open one to run it live.\n\n")
	sb.WriteString("| # | Check | Last recorded | Source |\n|---|---|---|---|\n")
	checks.Iterate("", "", func(_ string, v any) bool {
		c := v.(*check)
		last := "not recorded yet"
		if c.runs > 0 {
			r := c.recent[len(c.recent)-1]
			last = ufmt.Sprintf("**%s** at block %d", verdict(r.OK), r.Height)
		}
		sb.WriteString(ufmt.Sprintf("| %d | [%s](:check/%d) | %s | %s |\n", c.id, c.name, c.id, last, sourceLink(c.realm)))
		return false
	})
	return sb.String()
}

func renderCheck(c *check) string {
	var sb strings.Builder
	ok, msg := eval(c)
	sb.WriteString(ufmt.Sprintf("# %s\n\n%s\n\n", c.name, c.desc))
	sb.WriteString(ufmt.Sprintf("## Right now: %s\n\n%s\n\n", verdict(ok), msg))
	sb.WriteString(ufmt.Sprintf("Source: %s\n\n", sourceLink(c.realm)))
	if c.firstFail != nil {
		f := c.firstFail
		sb.WriteString(ufmt.Sprintf("First recorded failure: block %d, %s\n\n", f.Height, f.Msg))
	}
	sb.WriteString(ufmt.Sprintf("## Recorded runs (%d in all, last %d shown)\n\n", c.runs, len(c.recent)))
	for i := len(c.recent) - 1; i >= 0; i-- {
		r := c.recent[i]
		sb.WriteString(ufmt.Sprintf("- block %d: **%s** %s (by %s)\n", r.Height, verdict(r.OK), r.Msg, r.Caller.String()))
	}
	return sb.String()
}
