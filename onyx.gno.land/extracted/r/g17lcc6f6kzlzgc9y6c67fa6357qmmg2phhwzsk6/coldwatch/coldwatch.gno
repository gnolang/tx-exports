// Package coldwatch is a public, owner-controlled ledger of electricity readings
// for cold rooms. Each site belongs to the address that registered it, and only
// that address can post readings. A reading above the site's threshold over its
// running average (after 3 readings) is flagged and an event is emitted.
package coldwatch

import (
	"chain"
	"strconv"
	"strings"
)

const (
	minReadings      = 3
	maxSiteName      = 32
	maxReadings      = 200
	maxSites         = 100
	defaultThreshold = 50 // percent above the running average
	minThreshold     = 10
	maxThreshold     = 500
)

type site struct {
	name      string
	owner     address
	threshold int64
	readings  []int64
	flagged   []int
}

var sites []*site

func find(name string) *site {
	for _, s := range sites {
		if s.name == name {
			return s
		}
	}
	return nil
}

func average(r []int64) int64 {
	if len(r) == 0 {
		return 0
	}
	var sum int64
	for _, v := range r {
		sum += v
	}
	return sum / int64(len(r))
}

func validateName(name string) string {
	if name == "" || len(name) > maxSiteName {
		return "site name must be 1 to 32 characters"
	}
	if strings.ContainsAny(name, "\n|[]():") {
		return "site name contains forbidden characters"
	}
	return ""
}

func validateThreshold(pct int64) string {
	if pct < minThreshold || pct > maxThreshold {
		return "threshold must be between 10 and 500 percent"
	}
	return ""
}

// isAnomaly reports whether wh is more than pct percent above the average of prior readings.
func isAnomaly(prior []int64, wh, pct int64) bool {
	if len(prior) < minReadings {
		return false
	}
	return wh*100 > average(prior)*(100+pct)
}

func ownerCheck(s *site, caller address) string {
	if s.owner != caller {
		return "only the site owner can report"
	}
	return ""
}

// Register creates a site owned by the caller. thresholdPct is the percentage
// above the running average that counts as an anomaly (0 selects the default, 50).
func Register(cur realm, siteName string, thresholdPct int64) {
	if !cur.IsCurrent() {
		panic("spoofed realm")
	}
	caller := cur.Previous().Address()
	siteName = strings.TrimSpace(siteName)
	if msg := validateName(siteName); msg != "" {
		panic(msg)
	}
	if thresholdPct == 0 {
		thresholdPct = defaultThreshold
	}
	if msg := validateThreshold(thresholdPct); msg != "" {
		panic(msg)
	}
	if find(siteName) != nil {
		panic("site already registered")
	}
	if len(sites) >= maxSites {
		panic("registry is full")
	}
	sites = append(sites, &site{name: siteName, owner: caller, threshold: thresholdPct})
	chain.Emit("SiteRegistered", "site", siteName, "owner", caller.String())
}

// Report records a reading in watt-hours. Only the site owner may call it.
// It returns true when the reading is an anomaly.
func Report(cur realm, siteName string, wh int64) bool {
	if !cur.IsCurrent() {
		panic("spoofed realm")
	}
	caller := cur.Previous().Address()
	s := find(strings.TrimSpace(siteName))
	if s == nil {
		panic("unknown site: register it first")
	}
	if msg := ownerCheck(s, caller); msg != "" {
		panic(msg)
	}
	if wh <= 0 {
		panic("reading must be positive")
	}
	if len(s.readings) >= maxReadings {
		panic("site is full")
	}
	anomaly := isAnomaly(s.readings, wh, s.threshold)
	s.readings = append(s.readings, wh)
	if anomaly {
		s.flagged = append(s.flagged, len(s.readings)-1)
		chain.Emit("Anomaly", "site", s.name, "wh", strconv.FormatInt(wh, 10),
			"average", strconv.FormatInt(average(s.readings[:len(s.readings)-1]), 10))
	}
	return anomaly
}

// Render lists all sites, or one site when path is its name.
func Render(path string) string {
	if path != "" {
		s := find(path)
		if s == nil {
			return "# Unknown site\n"
		}
		out := "# " + s.name + "\n\nOwner: " + s.owner.String() + "  \nThreshold: " +
			strconv.FormatInt(s.threshold, 10) + "% above the running average\n\n" +
			"| # | Wh | Status |\n|---|---|---|\n"
		flagged := map[int]bool{}
		for _, i := range s.flagged {
			flagged[i] = true
		}
		for i, v := range s.readings {
			st := "ok"
			if flagged[i] {
				st = "ANOMALY"
			}
			out += "| " + strconv.Itoa(i+1) + " | " + strconv.FormatInt(v, 10) + " | " + st + " |\n"
		}
		return out
	}
	out := "# Coldwatch\n\nCold-room electricity ledger. Each site is owned by the address that registered it. Open a site with the path suffix :<site>.\n\n"
	if len(sites) == 0 {
		return out + "No site yet.\n"
	}
	out += "| Site | Readings | Average Wh | Anomalies | Threshold |\n|---|---|---|---|---|\n"
	for _, s := range sites {
		out += "| " + s.name + " | " +
			strconv.Itoa(len(s.readings)) + " | " + strconv.FormatInt(average(s.readings), 10) +
			" | " + strconv.Itoa(len(s.flagged)) + " | " + strconv.FormatInt(s.threshold, 10) + "% |\n"
	}
	return out
}
