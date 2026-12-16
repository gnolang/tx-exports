package almanac

import (
	"strconv"
	"strings"
	"time"
)

const pageSize = 10

func selfLink(path string) string {
	// RealmPath is "gno.land/r/..."; web links are "/r/...:path".
	return "/" + strings.TrimPrefix(RealmPath, "gno.land/") + ":" + path
}

func fmtTime(t int64) string {
	return time.Unix(t, 0).UTC().Format("2006-01-02 15:04:05 UTC")
}

func stationLine() string {
	return StationName + " on the " + WaterName + " — water level (" + Parameter +
		") in " + Unit + " above the station gauge datum (gauge zero " + GaugeZero +
		"). Source: " + SourceName + ", station " + StationNumber +
		". One sample every 15 minutes; times below are exact observation times."
}

// Render serves the archive home page ("") and one observation page
// ("obs/<rootID>", optionally "obs/<rootID>/<afterAnnotationID>" for the
// next page of annotations). Every list is bounded to pageSize rows.
func Render(path string) string {
	if path == "" {
		return renderHome()
	}
	parts := strings.Split(path, "/")
	if len(parts) >= 2 && parts[0] == "obs" {
		id, err := strconv.ParseInt(parts[1], 10, 64)
		if err != nil || id <= 0 {
			return "# Almanac\n\nBad observation id.\n"
		}
		var after int64
		if len(parts) >= 3 {
			after, err = strconv.ParseInt(parts[2], 10, 64)
			if err != nil || after < 0 {
				return "# Almanac\n\nBad annotation cursor.\n"
			}
		}
		return renderObs(id, after)
	}
	return "# Almanac\n\nUnknown page. [Archive home](" + selfLink("") + ")\n"
}

func renderHome() string {
	out := "# Almanac — Kaub river-level archive\n\n" + stationLine() + "\n\n"
	out += "The first reading posted for an exact time is canonical forever. " +
		"Later claims are annotations; they never rewrite the root, so a realm " +
		"that pinned a reading can always show the evidence it used.\n\n"
	out += "## Latest readings\n\n"
	n := 0
	tree.ReverseIterate("T/", "T/~", func(key string, value any) bool {
		root := getEntry(value.(int64))
		if root == nil {
			return false
		}
		out += "- [" + fmtTime(root.ObservedAt) + "](" + selfLink("obs/"+strconv.FormatInt(root.ID, 10)) +
			") — **" + strconv.FormatInt(root.CM, 10) + " cm** (root #" +
			strconv.FormatInt(root.ID, 10) + ")\n"
		n++
		return n >= pageSize
	})
	if n == 0 {
		out += "No readings posted yet.\n"
	}
	out += "\nSource endpoint: " + SourceURL + "\n"
	return out
}

func renderObs(id int64, after int64) string {
	e := getEntry(id)
	if e == nil {
		return "# Almanac\n\nNo entry #" + strconv.FormatInt(id, 10) + ".\n"
	}
	if e.RootID != e.ID {
		// Annotations live on their root's page.
		return renderObs(e.RootID, 0)
	}
	out := "# Kaub reading — " + fmtTime(e.ObservedAt) + "\n\n"
	out += stationLine() + "\n\n"
	out += "- **Canonical value: " + strconv.FormatInt(e.CM, 10) + " cm** (root #" +
		strconv.FormatInt(e.ID, 10) + ")\n"
	out += "- Observed at: " + fmtTime(e.ObservedAt) + " (Unix " +
		strconv.FormatInt(e.ObservedAt, 10) + ")\n"
	out += "- Posted by: " + e.Caller.String() + " at " + fmtTime(e.IncludedAt) + "\n"
	out += "- Source-bytes sha256: `" + e.Digest + "`\n"
	out += "- Check it yourself: " + SourceURL + "\n\n"

	out += "## Later claims about this reading\n\n"
	out += "Equal value = corroboration. Different value = proposed correction " +
		"(not an official source revision). Claims never change the canonical value above.\n\n"

	start := "A/" + pad(id) + "/"
	if after > 0 {
		start = "A/" + pad(id) + "/" + pad(after+1)
	}
	shown := 0
	var lastShown int64
	more := false
	tree.Iterate(start, "A/"+pad(id)+"/~", func(key string, value any) bool {
		if shown >= pageSize {
			more = true
			return true
		}
		a := getEntry(value.(int64))
		if a == nil {
			return false
		}
		kind := "corroborates"
		if a.CM != e.CM {
			kind = "proposes correction to"
		}
		out += "- Claim #" + strconv.FormatInt(a.ID, 10) + ": " + kind + " **" +
			strconv.FormatInt(a.CM, 10) + " cm** — by " + a.Caller.String() +
			" at " + fmtTime(a.IncludedAt) + ", digest `" + a.Digest + "`\n"
		shown++
		lastShown = a.ID
		return false
	})
	if shown == 0 && after == 0 {
		out += "No claims yet.\n"
	}
	if more {
		out += "\n[More claims](" + selfLink("obs/"+strconv.FormatInt(id, 10)+"/"+
			strconv.FormatInt(lastShown, 10)) + ")\n"
	}
	out += "\n[Archive home](" + selfLink("") + ")\n"
	return out
}
