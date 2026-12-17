// Package senjatide is a community flood-height gauge for Gno.land.
// Neighbours report water height (cm) at a named station; the realm
// publishes the median, rejecting reports >30cm from the median so one
// bad or malicious report cannot trigger a false alarm. No coins are
// held or moved: this is a public-safety information realm.
package senjatide

import (
	"sort"
	"strconv"
	"strings"
)

type Report struct {
	Reporter string
	Cm       int
}

var stations = map[string][]Report{}

// Submit records (or replaces) one report per reporter per station.
func Submit(_ realm, station, reporter string, cm int) string {
	if station == "" || reporter == "" || cm < 0 || cm > 500 {
		panic("invalid report")
	}
	list := stations[station]
	for i, r := range list {
		if r.Reporter == reporter {
			list[i].Cm = cm
			stations[station] = list
			return Status(station)
		}
	}
	stations[station] = append(list, Report{Reporter: reporter, Cm: cm})
	return Status(station)
}

func median(xs []int) int {
	s := append([]int{}, xs...)
	sort.Ints(s)
	m := len(s) / 2
	if len(s)%2 == 1 {
		return s[m]
	}
	return (s[m-1] + s[m]) / 2
}

// Status returns "value|level|used|rejected" for a station.
func Status(station string) string {
	list := stations[station]
	if len(list) == 0 {
		return "no reports"
	}
	cms := make([]int, len(list))
	for i, r := range list {
		cms[i] = r.Cm
	}
	med := median(cms)
	kept := []int{}
	for _, cm := range cms {
		d := cm - med
		if d < 0 {
			d = -d
		}
		if d <= 30 {
			kept = append(kept, cm)
		}
	}
	value := median(kept)
	level := "AMAN"
	if value >= 100 {
		level = "AWAS"
	} else if value >= 50 {
		level = "SIAGA"
	} else if value >= 20 {
		level = "WASPADA"
	}
	return strconv.Itoa(value) + "|" + level + "|" +
		strconv.Itoa(len(kept)) + "|" + strconv.Itoa(len(list)-len(kept))
}

// Render is the gnoweb page: every station with its alert level.
func Render(path string) string {
	var b strings.Builder
	b.WriteString("# Senja Tide Gauge\n\nCommunity flood-height reports, median-filtered on-chain.\n\n")
	if len(stations) == 0 {
		b.WriteString("No stations yet. Submit the first report.\n")
	}
	for name := range stations {
		b.WriteString("- **" + name + "**: " + Status(name) + "\n")
	}
	return b.String()
}
