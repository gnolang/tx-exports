package watchtower2

import (
	"strconv"
	"strings"
)

// Render lists at most 20 watches, newest first, with receipts.
func Render(path string) string {
	sb := &strings.Builder{}
	sb.WriteString("# Watchtower\n\n")
	sb.WriteString("Threshold watches over any Almanac series. ")
	sb.WriteString("Receipts pin the exact Almanac record used; corrections never rewrite them.\n\n")
	if seq == 0 {
		sb.WriteString("No watches yet.\n")
		return sb.String()
	}
	start := seq
	if start > 20 {
		start = 20
	}
	for id := seq; id > seq-start; id-- {
		w := getWatch(id)
		if w == nil {
			continue
		}
		op := "<="
		if w.AtLeast {
			op = ">="
		}
		sb.WriteString("- #" + strconv.FormatInt(w.ID, 10) + " `" + w.Series +
			"` obs " + strconv.FormatInt(w.Obs, 10) + " " + op + " " +
			strconv.FormatInt(w.Threshold, 10))
		if w.Resolved {
			sb.WriteString(" -> value " + strconv.FormatInt(w.Value, 10) +
				", met=" + strconv.FormatBool(w.Met) +
				", record #" + strconv.FormatInt(w.RecordID, 10) + "\n")
		} else {
			sb.WriteString(" -> pending\n")
		}
	}
	return sb.String()
}
