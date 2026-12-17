// Package neighbours reports facts for realms that other teams built, so that
// articles can make claims about them. It only reads their public getters, and
// those teams had nothing to change.
//
// One of them, Almanac, brings in readings from outside the chain: whoever posts
// one names the source and its hash. Kini then shows which realm said it, as for
// every fact.
package neighbours

import (
	"strconv"
	"strings"
	"time"

	"gno.land/r/g177z3rnj4p6kch7vlc4ea6z2ny2qj8yu5e04uzg/ariadne"
	"gno.land/r/g188r9satdtuxv3e80s388nl8qkrtuarc78p23m9/almanacdb"
	bell "gno.land/r/g1vnnne2qlv0uxesvga7tqse7dhen4jt0sra2cp5/bell/v4"
	guildhall "gno.land/r/nym-ololade001/guildhall/v2"
	"gno.land/r/nym-kiniapp001/kini/v5"
)

const rhine = "rhine-kaub" // the series in Almanac

type entry struct{ name, what, from string }

var entries = []entry{
	{"rhine-kaub-cm", "Water level of the Rhine at Kaub, in cm", "/r/g188r9satdtuxv3e80s388nl8qkrtuarc78p23m9/almanacdb:series/" + rhine},
	{"guildhall-escrow", "GNOT that waits in quests on Guildhall", "/r/nym-ololade001/guildhall/v2"},
	{"guildhall-paid", "GNOT that Guildhall has paid out", "/r/nym-ololade001/guildhall/v2"},
	{"guildhall-quests", "Quests ever posted on Guildhall", "/r/nym-ololade001/guildhall/v2"},
	{"ariadne-packages", "Packages that Ariadne has indexed", "/r/g177z3rnj4p6kch7vlc4ea6z2ny2qj8yu5e04uzg/ariadne"},
	{"bellcote-watches", "Alerts that people keep on Bellcote", "/r/g1vnnne2qlv0uxesvga7tqse7dhen4jt0sra2cp5/bell/v4"},
}

// Report reports one fact. Anyone may call it.
func Report(cur realm, name string) {
	value, note, err := read(name)
	if err != "" {
		panic(err)
	}
	kini.RecordWithNote(cross(cur), name, value, note)
}

// read returns the value of a fact now, or why there is none.
func read(name string) (value, note, err string) {
	switch name {
	case "rhine-kaub-cm":
		return level()
	case "guildhall-escrow":
		return gnot(field(guildhall.TotalsJSON(), "escrow"))
	case "guildhall-paid":
		return gnot(field(guildhall.TotalsJSON(), "paid"))
	case "guildhall-quests":
		return whole(field(guildhall.TotalsJSON(), "size"))
	case "ariadne-packages":
		return whole(field(ariadne.Stats(), "packages"))
	case "bellcote-watches":
		return whole(field(bell.StatsJSON(), "watches"))
	}
	return "", "", "no such fact: " + name
}

// level reads the newest reading of the river. One that Almanac itself would call
// too old is refused, so it cannot come back here as if it were new.
func level() (value, note, err string) {
	seen, n, _, _, ok := almanacdb.GetLatest(rhine)
	decimals, _, _, _, maxAge, known := almanacdb.GetSeriesRules(rhine)
	if !ok || !known {
		return "", "", "Almanac has no reading yet"
	}
	if age := time.Now().Unix() - seen; age > maxAge {
		return "", "", "the newest reading is " + strconv.FormatInt(age/3600, 10) + " hours old"
	}
	return scale(n, decimals), "read at " + time.Unix(seen, 0).UTC().Format(time.RFC3339), ""
}

func gnot(ugnot string) (value, note, err string) {
	n, bad := strconv.ParseInt(ugnot, 10, 64)
	if bad != nil || n < 0 {
		return "", "", "the realm did not give a number"
	}
	return scale(n, 6), "", ""
}

func whole(s string) (value, note, err string) {
	if _, bad := strconv.ParseInt(s, 10, 64); bad != nil {
		return "", "", "the realm did not give a number"
	}
	return s, "", ""
}

// scale writes n divided by 10 to the power of decimals, without a float.
func scale(n, decimals int64) string {
	sign := ""
	if n < 0 {
		sign, n = "-", -n
	}
	s := strconv.FormatInt(n, 10)
	if decimals < 1 {
		return sign + s
	}
	for int64(len(s)) <= decimals {
		s = "0" + s
	}
	at := len(s) - int(decimals)
	return sign + strings.TrimSuffix(s[:at]+"."+strings.TrimRight(s[at:], "0"), ".")
}

// field returns the number under name in a flat JSON object, with or without
// quotes, or "" if it is not there.
func field(json, name string) string {
	_, rest, ok := strings.Cut(json, `"`+name+`":`)
	if !ok {
		return ""
	}
	rest = strings.TrimPrefix(strings.TrimSpace(rest), `"`)
	end := 0
	for end < len(rest) && (rest[end] == '-' || (rest[end] >= '0' && rest[end] <= '9')) {
		end++
	}
	return rest[:end]
}

// Render shows what would be reported right now.
func Render(_ string) string {
	self := "/r/nym-kiniapp001/neighbours/v5"
	out := "# Kini neighbours\n\nRead live from realms that other teams built:\n\n| What | Now | |\n|---|---|---|\n"
	for _, e := range entries {
		value, _, err := read(e.name)
		if err != "" {
			value = err
		}
		out += "| [" + e.what + "](" + e.from + ") | " + value + " | [Report it](" + self + "$help&func=Report&name=" + e.name + ") |\n"
	}
	return out
}
