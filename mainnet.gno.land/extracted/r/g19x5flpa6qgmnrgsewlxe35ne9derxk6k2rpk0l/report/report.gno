// Package report is a living report: an application realm that cites LivingGraph results on chain.
//
// Its author cites a compute method, and the realm records the run itself, so the citation is a run whose
// runner is this realm. Rendering replays every cited run and checks it against the latest revision of its
// data, so the report says by itself when a figure it quotes has since been corrected.
package report

import (
	"strconv"
	"strings"

	"gno.land/r/g1z9jymvxrar74mxa0xv5043a9ey6zld9yrpqg0e/compute"
	"gno.land/r/g1z9jymvxrar74mxa0xv5043a9ey6zld9yrpqg0e/dataset"
)

const maxCitations = 50

type citation struct {
	Method string
	Run    int
	Note   string
}

var owner address
var citations []citation

func init(cur realm) {
	if caller := cur.Previous(); caller.IsUser() {
		owner = caller.Address()
	}
}

// Cite records a run of a compute method as this realm and keeps a short note. Only the author may cite.
func Cite(cur realm, method, note string) int {
	caller := cur.Previous()
	if !caller.IsUser() || caller.Address() != owner {
		panic("only the report's author can cite")
	}
	if len(note) == 0 || len(note) > 280 || strings.ContainsAny(note, "\n\r") {
		panic("a note is one line of at most 280 bytes")
	}
	if len(citations) >= maxCitations {
		panic("the report is full")
	}
	run := compute.Record(cross(cur), method)
	citations = append(citations, citation{Method: method, Run: run, Note: note})
	return run
}

// Owner returns the report's author.
func Owner() address { return owner }

func Render(cur realm, path string) string {
	out := "# A living report\n\nEvery figure here is a LivingGraph run recorded by this realm. " +
		"Each time this page renders, the run is replayed on its pinned revision and recomputed on the latest one.\n\n"
	if len(citations) == 0 {
		return out + "Nothing cited yet.\n"
	}
	for i, c := range citations {
		source, version, unit := compute.Pin(c.Method)
		recorded, matches := compute.Reproduce(cross(cur), c.Run)
		latest := dataset.Latest(source)
		out += "## " + strconv.Itoa(i+1) + ". " + c.Note + "\n\n"
		out += "**" + Format(recorded) + label(unit) + "** from `" + c.Method + "` on " + source + " v" + strconv.Itoa(version) +
			", run " + strconv.Itoa(c.Run) + ". "
		if matches {
			out += "Replayed in Gno: match.\n\n"
		} else {
			out += "Replayed in Gno: **mismatch**.\n\n"
		}
		if latest == version {
			out += "> No newer revision of " + source + ".\n\n"
			continue
		}
		current := compute.Drift(cross(cur), c.Method)
		if current == recorded {
			out += "> " + source + " has revision v" + strconv.Itoa(latest) + " now; the result is unchanged.\n\n"
		} else {
			out += "> **The data was corrected after this was cited.** On v" + strconv.Itoa(latest) + " the same method gives " +
				Format(current) + label(unit) + " (" + signed(current-recorded) + ").\n\n"
		}
	}
	return out
}

// Format writes milli-units as a decimal with three places, such as 1234500 as 1234.500.
func Format(milli int64) string {
	sign := ""
	if milli < 0 {
		sign, milli = "-", -milli
	}
	fraction := strconv.FormatInt(milli%1000, 10)
	return sign + strconv.FormatInt(milli/1000, 10) + "." + strings.Repeat("0", 3-len(fraction)) + fraction
}

func signed(milli int64) string {
	if milli > 0 {
		return "+" + Format(milli)
	}
	return Format(milli)
}

func label(unit string) string {
	if strings.HasPrefix(unit, "unit:") {
		return " " + unit[5:]
	}
	return ""
}
