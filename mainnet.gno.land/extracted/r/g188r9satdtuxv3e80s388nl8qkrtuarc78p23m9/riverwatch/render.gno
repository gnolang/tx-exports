package riverwatch

import (
	"strconv"
	"strings"
	"time"

	almanac "gno.land/r/g188r9satdtuxv3e80s388nl8qkrtuarc78p23m9/almanac"
)

const pageSize = 10

func selfLink(path string) string {
	return "/" + strings.TrimPrefix(RealmPath, "gno.land/") + ":" + path
}

func almanacLink(path string) string {
	return "/" + strings.TrimPrefix(almanac.RealmPath, "gno.land/") + ":" + path
}

func fmtTime(t int64) string {
	return time.Unix(t, 0).UTC().Format("2006-01-02 15:04:05 UTC")
}

func watchLine(w *watch) string {
	line := "- [Watch #" + strconv.FormatInt(w.ID, 10) + "](" +
		selfLink("watch/"+strconv.FormatInt(w.ID, 10)) + ") — Kaub at " +
		fmtTime(w.T) + ", threshold " + strconv.FormatInt(w.ThresholdCM, 10) + " cm: "
	if !w.Resolved {
		return line + "**pending**\n"
	}
	result := "not met"
	if w.Met {
		result = "met"
	}
	return line + "**" + result + "** (" + strconv.FormatInt(w.CM, 10) +
		" cm, root #" + strconv.FormatInt(w.RootID, 10) + ")\n"
}

// Render serves the watch home page ("", latest pageSize watches) and one
// watch page ("watch/<id>") showing the pinned evidence in plain language.
func Render(path string) string {
	if path == "" {
		out := "# River Watch — Kaub threshold watches\n\n"
		out += "Each watch commits, before the fact, to a question about the " +
			"Kaub gauge level at one exact time. Resolution reads only the " +
			"canonical [Almanac](" + almanacLink("") + ") root for that time and " +
			"pins it here forever; later claims about the reading cannot change " +
			"the receipt. Demonstration only — not a navigation or safety advisory.\n\n"
		out += "## Latest watches\n\n"
		n := 0
		tree.ReverseIterate("W/", "W/~", func(key string, value any) bool {
			out += watchLine(value.(*watch))
			n++
			return n >= pageSize
		})
		if n == 0 {
			out += "No watches opened yet.\n"
		}
		return out
	}
	parts := strings.Split(path, "/")
	if len(parts) == 2 && parts[0] == "watch" {
		id, err := strconv.ParseInt(parts[1], 10, 64)
		if err != nil || id <= 0 {
			return "# River Watch\n\nBad watch id.\n"
		}
		return renderWatch(id)
	}
	return "# River Watch\n\nUnknown page. [Watch home](" + selfLink("") + ")\n"
}

func renderWatch(id int64) string {
	w := getWatch(id)
	if w == nil {
		return "# River Watch\n\nNo watch #" + strconv.FormatInt(id, 10) + ".\n"
	}
	out := "# Watch #" + strconv.FormatInt(w.ID, 10) + " — Kaub at " + fmtTime(w.T) + "\n\n"
	out += "Question committed at " + fmtTime(w.OpenedAt) + " by " + w.Opener.String() +
		": will the Kaub gauge level at " + fmtTime(w.T) + " (Unix " +
		strconv.FormatInt(w.T, 10) + ") be at least " +
		strconv.FormatInt(w.ThresholdCM, 10) + " cm?\n\n"
	if !w.Resolved {
		out += "**Pending.** No canonical Almanac reading for that exact time " +
			"has been used yet. Anyone may resolve this watch once the reading " +
			"is posted; adjacent samples never count.\n"
		out += "\n[Almanac archive](" + almanacLink("") + ") · [Watch home](" + selfLink("") + ")\n"
		return out
	}
	result := "No — threshold not met."
	if w.Met {
		result = "Yes — threshold met."
	}
	out += "## " + result + "\n\n"
	out += "The reading this decision used: **" + strconv.FormatInt(w.CM, 10) +
		" cm** at " + fmtTime(w.ObservedAt) + ", Almanac root #" +
		strconv.FormatInt(w.RootID, 10) + " — [open the pinned observation](" +
		almanacLink("obs/"+strconv.FormatInt(w.RootID, 10)) + ").\n\n"
	out += "- Comparison: " + strconv.FormatInt(w.CM, 10) + " cm >= " +
		strconv.FormatInt(w.ThresholdCM, 10) + " cm is " + strconv.FormatBool(w.Met) + "\n"
	out += "- Resolved by " + w.Resolver.String() + " at " + fmtTime(w.ResolvedAt) + "\n"
	out += "- Later claims about root #" + strconv.FormatInt(w.RootID, 10) +
		" are listed on its Almanac page; they cannot change this receipt.\n"
	out += "\n[Watch home](" + selfLink("") + ")\n"
	return out
}
