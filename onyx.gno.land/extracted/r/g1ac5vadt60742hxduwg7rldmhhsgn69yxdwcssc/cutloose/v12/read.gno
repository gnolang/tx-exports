package cutloose

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1ac5vadt60742hxduwg7rldmhhsgn69yxdwcssc/rigging/v12"
)

// realmPath is this realm's path as gnoweb links it.
const realmPath = "/r/g1ac5vadt60742hxduwg7rldmhhsgn69yxdwcssc/cutloose/v12"

// Rig describes the rig under a key as the realm sees it, as JSON: every thing
// with whether the rig still reaches it and what it holds now, every rope with
// whether it is cut, and the hidden holds. The chain's own answer about what
// was deleted is the object lookup, not this.
func Rig(token string) string {
	return rigFor(token).JSON(token)
}

// Levels lists the seven levels and today's day number, as JSON.
func Levels() string {
	day := time.Now().Unix() / 86400
	out := `{"day":` + strconv.FormatInt(day, 10) + `,"levels":[`
	for l := 1; l <= rigging.MaxLevel; l++ {
		if l > 1 {
			out += ","
		}
		out += rigging.LevelJSON(rigging.LevelShape(l, day))
	}
	return out + "]}"
}

// Limits reports the daily budget and what is left today, as JSON.
func Limits() string {
	day := time.Now().Unix() / 86400
	left, ghostLeft := perDay, ghostPerDay
	if day == today {
		left, ghostLeft = perDay-usedTotal, ghostPerDay-usedGhost
	}
	if left < 0 {
		left = 0
	}
	if ghostLeft < 0 {
		ghostLeft = 0
	}
	return `{"day":` + strconv.FormatInt(day, 10) +
		`,"perKey":` + strconv.Itoa(perToken) +
		`,"perDay":` + strconv.Itoa(perDay) +
		`,"leftToday":` + strconv.Itoa(left) +
		`,"ghostLeftToday":` + strconv.Itoa(ghostLeft) + `}`
}

// Stranded reports how many pairs of twins this realm holds on the chain for
// good, as JSON: pairs a cut left with nothing above them. They are never
// untied, so the count only grows.
func Stranded() string {
	return `{"pairs":` + strconv.Itoa(stranded) + "}"
}

// House returns the address that may act on short tokens.
func House() string {
	return house.String()
}

// Render draws the rigging on gno.land. Paths:
//
//	""                  the rafters tonight and the list of levels
//	"level/3"           one level as it hangs before any cut
//	"rig/<key>"         a rig as the realm sees it now
//	"?t=<key>"          the same, by query
func Render(path string) string {
	route, query := path, ""
	if i := strings.Index(path, "?"); i >= 0 {
		route, query = path[:i], path[i+1:]
	}
	route = strings.Trim(route, "/")
	switch {
	case route == "" && query == "":
		return renderHome()
	case strings.HasPrefix(route, "level/"):
		n, err := strconv.Atoi(strings.TrimPrefix(route, "level/"))
		if err != nil || n < 1 || n > rigging.MaxLevel {
			return "# No such level\n\nLevels run from 1 to " + strconv.Itoa(rigging.MaxLevel) + ".\n"
		}
		return renderLevel(n)
	case strings.HasPrefix(route, "rig/"):
		return renderRig(strings.TrimPrefix(route, "rig/"))
	case route == "" || route == "rig":
		for _, kv := range strings.Split(query, "&") {
			if strings.HasPrefix(kv, "t=") {
				return renderRig(strings.TrimPrefix(kv, "t="))
			}
		}
	}
	return "# Not found\n\nTry the [home page](" + realmPath + ").\n"
}

func renderHome() string {
	day := time.Now().Unix() / 86400
	out := "# Cut Loose\n\n" +
		"Cut one rope, and gno.land decides what falls. This program never deletes an object: a cut only lets go of a rope, and the chain sweeps away whatever nothing holds any more.\n\n" +
		"Things hang from hooks and from each other. `Cut` lets go of one rope with a single assignment. At the end of the transaction the chain removes every object that nothing holds, and keeps every object that something still holds.\n\n" +
		"## Levels\n\n"
	for l := 1; l <= rigging.MaxLevel; l++ {
		s := rigging.LevelShape(l, day)
		out += "- [" + strconv.Itoa(l) + ". " + s.Name + "](" + realmPath + ":level/" + strconv.Itoa(l) + ") " + s.Blurb + "\n"
	}
	return out
}

func renderLevel(n int) string {
	day := time.Now().Unix() / 86400
	s := rigging.LevelShape(n, day)
	all := make([]bool, len(s.Things))
	for i := range all {
		all[i] = true
	}
	return "# Level " + strconv.Itoa(n) + ": " + s.Name + "\n\n" + s.Blurb + "\n\n" +
		"![level " + strconv.Itoa(n) + "](" + rigging.DataURI(rigging.Draw(s, 0, all)) + ")\n\n" +
		"## Things and ropes\n\n" + rigging.Describe(s, 0, nil) +
		"\n[All levels](" + realmPath + ")\n"
}

func renderRig(token string) string {
	v := rigs.Get(token)
	if v == nil {
		return "# No rig\n\nThere is no rig under that key.\n"
	}
	rg := v.(*rigging.Rig)
	s := rg.Shape()
	reached := rg.Reached(s)
	cuts := 0
	for i := range s.Ropes {
		if rg.IsCut(i) {
			cuts++
		}
	}
	head := "# " + s.Name + "\n\n"
	if cuts > 0 {
		if rg.Level == rigging.NightlyLevel {
			head += "Tonight mixes these rules: " + strings.Join(rigging.RuleNames(s), ", ") + ". " + s.Lesson + "\n\n"
		} else {
			head += "The rule it shows: " + s.Title + ". " + s.Lesson + "\n\n"
		}
	}
	return head +
		"Level " + strconv.Itoa(rg.Level) + ". Ropes cut: " + strconv.Itoa(cuts) + " of " + strconv.Itoa(len(s.Ropes)) + ".\n\n" +
		"![rig](" + rigging.DataURI(rigging.Draw(s, rg.CutMask, reached)) + ")\n\n" +
		"## What the realm still reaches\n\n" + rigging.Describe(s, rg.CutMask, reached) +
		"\nA thing marked not reached has no line of ropes up to a hook and is listed in no place. The chain removes it unless it is held by another thing in a loop of things that hold each other. A lookup of its object number proves it either way.\n"
}
