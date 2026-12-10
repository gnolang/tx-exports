package rubrictest

import (
	"chain"
	"strings"
)

// Rater areas. A rater can choose which domains they are willing to be drawn
// for. With no choice made (the default) a rater is open to every domain, as
// before. Once a rater lists areas, they are drawn only for cases in those
// domains. Expert badges still apply on top: an experts-only case seats only
// badge holders who also listed that domain (or listed nothing).
//
// If too few raters have opted into a domain, its cases wait for more
// (the draw does not fall back to raters who opted out) and the requester
// can reclaim the reward after ReclaimBlocks, exactly as for experts-only
// cases.

var areaSetters int // raters with a non-empty areas list

func initAreas() { areaSetters = 0 }

// inArea reports whether who is open to cases in domain.
func inArea(who address, domain string) bool {
	r := getRater(who)
	if r == nil || len(r.areas) == 0 {
		return true
	}
	for _, a := range r.areas {
		if a == domain {
			return true
		}
	}
	return false
}

// areaPool lists the registered raters open to domain (all of them listed
// explicitly, for use as a draw list).
func areaPool(domain string) []address {
	var out []address
	raters.Iterate("", "", func(k string, _ any) bool {
		if a := address(k); inArea(a, domain) {
			out = append(out, a)
		}
		return false
	})
	return out
}

// SetAreas chooses the domains you are open to, as a comma-separated list
// such as "general,coding". An empty list means every domain.
func SetAreas(cur realm, areas string) {
	caller := cur.Previous().Address()
	noCoins(cur)
	r := getRater(caller)
	if r == nil {
		panic("register as a rater first")
	}
	var list []string
	seen := map[string]bool{}
	if strings.TrimSpace(areas) != "" {
		for _, p := range strings.Split(areas, ",") {
			p = strings.TrimSpace(p)
			if !isDomain(p) {
				panic("unknown domain: " + p)
			}
			if !seen[p] {
				seen[p] = true
				list = append(list, p)
			}
		}
	}
	if len(r.areas) == 0 && len(list) > 0 {
		areaSetters++
	} else if len(r.areas) > 0 && len(list) == 0 {
		areaSetters--
	}
	r.areas = list
	chain.Emit("SetAreas", "rater", caller.String(), "areas", strings.Join(list, ","))
}

// AreasOf returns the domains a rater is open to (empty means every domain).
func AreasOf(who address) []string {
	if r := getRater(who); r != nil {
		return r.areas
	}
	return nil
}
