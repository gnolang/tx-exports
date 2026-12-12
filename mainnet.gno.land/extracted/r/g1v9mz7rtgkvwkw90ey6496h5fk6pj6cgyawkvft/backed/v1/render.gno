package backed

import (
	"strconv"

	core "gno.land/p/g1v9mz7rtgkvwkw90ey6496h5fk6pj6cgyawkvft/dokimi/v1"
	"gno.land/p/nt/markdown/sanitize/v0"
	registry "gno.land/r/g1v9mz7rtgkvwkw90ey6496h5fk6pj6cgyawkvft/dokimi/v1"
)

const (
	// listLimit is how many claims the page shows, newest first.
	listLimit = 50

	// registryWeb is the Dokimi registry's address on gnoweb.
	registryWeb = "/r/g1v9mz7rtgkvwkw90ey6496h5fk6pj6cgyawkvft/dokimi/v1"
)

// Render draws the board for gnoweb.
func Render(_ string) string {
	out := "# Backed\n\n"
	out += "**A claim here is only as good as the experiment behind it.**\n\n"
	out += "This is a small example of a realm built on [Dokimi](" + registryWeb + "). "
	out += "Every claim points at one Dokimi experiment. The board asks the Dokimi registry for the verdict each time this page is drawn, "
	out += "and marks a claim as backed only when that experiment was closed with its locked target met.\n\n"

	out += "## Claims\n\n"
	if claims.Size() == 0 {
		out += "None yet.\n\n"
	} else {
		out += "| # | Claim | Experiment | Measured change | Dokimi verdict | Standing |\n"
		out += "|---|---|---|---|---|---|\n"
		claims.ReverseIterateByOffset(0, listLimit, func(_ string, value any) bool {
			c := value.(*Claim)
			exp := strconv.FormatUint(c.experiment, 10)
			change := "n/a"
			if lift, ok := registry.LiftOf(c.experiment); ok {
				change = core.FormatBps(lift)
			}
			out += "| " + strconv.FormatUint(c.id, 10)
			out += " | " + sanitize.TableCell(c.text)
			out += " | [Experiment " + exp + "](" + registryWeb + ":" + exp + ")"
			out += " | " + change
			out += " | " + verdictLabel(registry.Status(c.experiment))
			out += " | " + standingLabel(standingOf(c.experiment)) + " |\n"
			return false
		})
		out += "\n"
		if claims.Size() > listLimit {
			out += "Showing the newest " + strconv.Itoa(listLimit) + " of " + strconv.Itoa(claims.Size()) + ".\n\n"
		}
	}

	out += "## Post a claim\n\n"
	out += "Only the account that owns a Dokimi experiment can post a claim about it.\n\n"
	out += "<gno-form exec=\"Post\">\n"
	out += "<gno-input name=\"experiment\" type=\"text\" placeholder=\"Experiment number\" description=\"The number of your experiment in the Dokimi registry\" required=\"true\" />\n"
	out += "<gno-input name=\"text\" type=\"text\" placeholder=\"Claim\" description=\"One line saying what you claim the experiment shows\" required=\"true\" />\n"
	out += "</gno-form>\n\n"

	out += "## How it uses Dokimi\n\n"
	out += "- `registry.OwnerOf(id)` decides who may post a claim.\n"
	out += "- `registry.Status(id)` and `registry.LiftOf(id)` supply the verdict and the measured change shown above.\n"
	out += "- The rules package supplies the outcome names and the number format.\n\n"
	out += "The board stores no verdicts. Other realms can call `IsBacked(id)` here before acting on a claim.\n"
	return out
}

// verdictLabel renders a registry status in plain words.
func verdictLabel(status string) string {
	switch core.Outcome(status) {
	case core.Met:
		return "Target met"
	case core.Missed:
		return "Target missed"
	case core.Inconclusive:
		return "Inconclusive"
	}
	return "Still open"
}

// standingLabel renders a standing in plain words.
func standingLabel(s string) string {
	switch s {
	case Backed:
		return "**Backed**"
	case Unbacked:
		return "Not backed"
	}
	return "Waiting"
}
