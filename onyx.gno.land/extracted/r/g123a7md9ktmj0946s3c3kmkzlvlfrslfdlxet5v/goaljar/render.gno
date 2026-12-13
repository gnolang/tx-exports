package goaljar

import (
	"chain/runtime"
	"strconv"
	"strings"

	jar "gno.land/p/g123a7md9ktmj0946s3c3kmkzlvlfrslfdlxet5v/goaljar"
)

// renderPrefix is this realm's gnoweb path prefix, used to build
// links between pages. It changes with the deployment namespace
// (phase 2 deploys under the creator's own address).
const renderPrefix = "/r/g123a7md9ktmj0946s3c3kmkzlvlfrslfdlxet5v/goaljar"

// Render serves the realm's gnoweb pages:
//
//	""        jar index
//	"<id>"    one jar's page: progress bar, totals, contributors
func Render(path string) string {
	path = strings.Trim(path, "/ ")
	if path == "" {
		return renderIndex()
	}
	id, err := strconv.Atoi(path)
	if err != nil {
		return "# GoalJar\n\nUnknown page: `" + path + "`\n\n[Back to all jars](" + renderPrefix + ")\n"
	}
	j, ok := jars[id]
	if !ok {
		return "# GoalJar\n\nJar #" + strconv.Itoa(id) + " does not exist.\n\n[Back to all jars](" + renderPrefix + ")\n"
	}
	return renderJar(j)
}

func renderIndex() string {
	var b strings.Builder
	b.WriteString("# GoalJar — on-chain savings jars\n\n")
	b.WriteString("Create a jar with a GNOT goal and a deadline. Anyone can chip in. ")
	b.WriteString("Reach the goal and the creator releases the pot; miss it by the deadline ")
	b.WriteString("and every contributor takes their own money back.\n\n")
	if jarCount == 0 {
		b.WriteString("_No jars yet. Create the first one!_\n")
		return b.String()
	}
	b.WriteString("## Jars\n\n")
	now := runtime.ChainHeight()
	for id := 1; id <= jarCount; id++ {
		j := jars[id]
		b.WriteString("- [")
		b.WriteString(j.Name())
		b.WriteString("](")
		b.WriteString(renderPrefix)
		b.WriteString(":")
		b.WriteString(strconv.Itoa(id))
		b.WriteString(") — ")
		b.WriteString(j.ProgressBar(20))
		b.WriteString(" ")
		b.WriteString(strconv.FormatInt(j.ProgressPercent(), 10))
		b.WriteString("% — ")
		b.WriteString(fmtGNOT(j.Raised()))
		b.WriteString(" / ")
		b.WriteString(fmtGNOT(j.Target()))
		b.WriteString(" GNOT — _")
		b.WriteString(j.Status(now))
		b.WriteString("_\n")
	}
	return b.String()
}

func renderJar(j *jar.Jar) string {
	now := runtime.ChainHeight()
	var b strings.Builder
	b.WriteString("# GoalJar: ")
	b.WriteString(j.Name())
	b.WriteString("\n\n")
	b.WriteString(j.ProgressBar(25))
	b.WriteString("  **")
	b.WriteString(strconv.FormatInt(j.ProgressPercent(), 10))
	b.WriteString("%**\n\n")
	b.WriteString("- **Raised:** ")
	b.WriteString(fmtGNOT(j.Raised()))
	b.WriteString(" GNOT (")
	b.WriteString(strconv.FormatInt(j.Raised(), 10))
	b.WriteString(" ugnot)\n")
	b.WriteString("- **Target:** ")
	b.WriteString(fmtGNOT(j.Target()))
	b.WriteString(" GNOT\n")
	b.WriteString("- **In the jar now:** ")
	b.WriteString(fmtGNOT(j.Pot()))
	b.WriteString(" GNOT\n")
	b.WriteString("- **Creator:** ")
	b.WriteString(j.Creator())
	b.WriteString("\n")
	b.WriteString("- **Status:** ")
	b.WriteString(j.Status(now))
	b.WriteString("\n")
	b.WriteString("- **Deadline:** block ")
	b.WriteString(strconv.FormatInt(j.Deadline(), 10))
	if now < j.Deadline() {
		b.WriteString(" (")
		b.WriteString(strconv.FormatInt(j.Deadline()-now, 10))
		b.WriteString(" blocks left, current block ")
		b.WriteString(strconv.FormatInt(now, 10))
		b.WriteString(")\n")
	} else {
		b.WriteString(" (passed)\n")
	}

	contributors := j.Contributors()
	b.WriteString("\n## Contributors (")
	b.WriteString(strconv.Itoa(len(contributors)))
	b.WriteString(")\n\n")
	if len(contributors) == 0 {
		b.WriteString("_Nobody has chipped in yet._\n")
	}
	for _, addr := range contributors {
		b.WriteString("- ")
		b.WriteString(addr)
		b.WriteString(" — ")
		b.WriteString(fmtGNOT(j.ContributionOf(addr)))
		b.WriteString(" GNOT")
		if j.IsRefunded(addr) {
			b.WriteString(" _(refunded)_")
		}
		b.WriteString("\n")
	}

	b.WriteString("\n## How to use\n\n")
	switch j.Status(now) {
	case "open", "funded":
		b.WriteString("Chip in with `gnokey maketx call` on `ChipIn` (path `")
		b.WriteString(strconv.Itoa(j.ID()))
		b.WriteString("`), sending any amount of ugnot.\n")
	case "expired":
		b.WriteString("The deadline passed and the goal was missed. Contributors can call `Refund` to take back exactly what they put in.\n")
	case "released":
		b.WriteString("The goal was reached and the pot has been released to the creator.\n")
	}
	b.WriteString("\n[Back to all jars](")
	b.WriteString(renderPrefix)
	b.WriteString(")\n")
	return b.String()
}

// fmtGNOT renders an ugnot amount as a GNOT decimal string:
// 1500000 -> "1.5", 1000000 -> "1", 250000 -> "0.25".
func fmtGNOT(ugnot int64) string {
	whole := ugnot / 1_000_000
	frac := ugnot % 1_000_000
	if frac == 0 {
		return strconv.FormatInt(whole, 10)
	}
	// Zero-pad the fraction to 6 digits, then trim trailing zeros.
	fs := strconv.FormatInt(frac+1_000_000, 10)[1:]
	fs = strings.TrimRight(fs, "0")
	return strconv.FormatInt(whole, 10) + "." + fs
}
