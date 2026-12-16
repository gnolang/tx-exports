package wanderhat

import (
	"strconv"
	"strings"

	"gno.land/p/g1lqmhwlz3hagn5rdqr8wz2umlqtg4n42r8sasn6/gnomeart/v0"
)

// Read-only getters. They return plain values (never pointers), so other
// realms and the website can read Wanderhat without being able to change it.

func HasGnome(addr string) bool { return gnomes.Has(addr) }

func IsHatched(addr string) bool {
	g := getGnome(addr)
	return g != nil && g.Hatched
}

// ItemsOf returns the gnome's item keys, comma separated, oldest first.
func ItemsOf(addr string) string {
	g := getGnome(addr)
	if g == nil {
		return ""
	}
	return strings.Join(g.Items, ",")
}

// StampsOf returns the stop keys the gnome has been stamped at.
func StampsOf(addr string) string {
	g := getGnome(addr)
	if g == nil {
		return ""
	}
	return strings.Join(g.Stamps, ",")
}

func StampCount(addr string) int {
	g := getGnome(addr)
	if g == nil {
		return 0
	}
	return len(g.Stamps)
}

func HasStamp(addr, stopKey string) bool { return claims.Has(addr + "/" + stopKey) }

func HasItem(addr, item string) bool {
	g := getGnome(addr)
	return g != nil && contains(g.Items, item)
}

func LevelOf(addr string) int { return gnomeart.LevelFor(StampCount(addr)) }

// TierOf returns the gnome's rarity tier name, or "" if not hatched.
func TierOf(addr string) string {
	g := getGnome(addr)
	if g == nil || !g.Hatched {
		return ""
	}
	return gnomeart.TierName(traitsOf(g).Tier)
}

func IsFounder(addr string) bool {
	g := getGnome(addr)
	return g != nil && g.Founder
}

func ClaimableOf(addr string) int64 {
	if v := claimable.Get(addr); v != nil {
		return v.(int64)
	}
	return 0
}

func FinishedCrawl(addr, id string) bool { return finished.Has(id + "/" + addr) }

// StopChecker returns the checker realm registered for a stop.
func StopChecker(key string) string {
	if st := getStop(key); st != nil {
		return st.Checker
	}
	return ""
}

func StopActive(key string) bool {
	st := getStop(key)
	return st != nil && st.Active
}

// StopsJSON lists every stop for the website.
func StopsJSON() string {
	var b strings.Builder
	b.WriteString("[")
	for i, k := range stopList {
		st := getStop(k)
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(`{"key":` + q(st.Key) + `,"name":` + q(st.Name) + `,"app":` + q(st.App) +
			`,"checker":` + q(st.Checker) + `,"item":` + q(st.Item) + `,"category":` + q(st.Category) +
			`,"how":` + q(st.How) + `,"active":` + strconv.FormatBool(st.Active) + `,"claims":` + itoa(st.Claims) + `}`)
	}
	b.WriteString("]")
	return b.String()
}

// GnomeJSON returns one gnome for the website ("null" if none).
func GnomeJSON(addr string) string {
	g := getGnome(addr)
	if g == nil {
		return "null"
	}
	tier := ""
	if g.Hatched {
		tier = gnomeart.TierName(traitsOf(g).Tier)
	}
	return `{"addr":` + q(g.Addr) + `,"hatched":` + strconv.FormatBool(g.Hatched) + `,"seed":` + q(g.Seed) +
		`,"tier":` + q(tier) + `,"founder":` + strconv.FormatBool(g.Founder) + `,"level":` + itoa(gnomeart.LevelFor(len(g.Stamps))) +
		`,"items":` + qList(g.Items) + `,"stamps":` + qList(g.Stamps) + `,"crawls":` + qList(g.Crawls) +
		`,"claimable":` + itoa64(ClaimableOf(addr)) + `}`
}

// Stats returns headline numbers: gnomes, hatched, stamps, founders, crawls.
func Stats() string {
	return `{"gnomes":` + itoa(nGnomes) + `,"hatched":` + itoa(nHatched) + `,"stamps":` + itoa(nStamps) +
		`,"founders":` + itoa(nFounders) + `,"crawls":` + itoa(len(crawlOrder)) + `,"stops":` + itoa(len(stopList)) +
		`,"realUsers":` + itoa(realUsers()) + `}`
}

func realUsers() int {
	n := nGnomes
	team.Iterate("", "", func(k string, _ any) bool {
		if gnomes.Has(k) {
			n--
		}
		return false
	})
	return n
}

func itoa(n int) string     { return strconv.Itoa(n) }
func itoa64(n int64) string { return strconv.FormatInt(n, 10) }

func q(s string) string { return strconv.Quote(s) }

func qList(l []string) string {
	parts := make([]string, len(l))
	for i, s := range l {
		parts[i] = q(s)
	}
	return "[" + strings.Join(parts, ",") + "]"
}
