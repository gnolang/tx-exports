// Package finalleaders is a realm deployed from a key that did not post the claims it reads (our second key,
// not tavern or the treasury). It shows what any realm can do with a claim checked by p/claimcheck: it reads
// the claims of gno.land/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/checked/ecology through typed cross-realm
// calls (ecology.ClaimJSON, and the league's Get for a program's name) and records a world's population leader
// at a generation only when the claim behind it is Final.
//
// What a reading realm sees:
//   - Open: posted less than 300 blocks ago and not struck. It may still be struck, so nothing is recorded yet.
//   - Struck: a challenge re-ran one interval and showed it wrong. Never recorded.
//   - Void: built on a struck claim. Never recorded.
//   - Final: its window passed and nothing struck it or a claim it is built on. Recorded.
//
// Anyone may call Record; a claim is recorded once.
package finalleaders

import (
	"chain/runtime"
	"encoding/hex"
	"strconv"
	"strings"

	eco "gno.land/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/checked/ecology"
	clean "gno.land/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/ecoleague/v1"
	noisy "gno.land/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/noisy/league"
)

// Leader is one record: the program with the largest share at the end of a Final population claim.
type Leader struct {
	Claim  int
	World  string // clean or noisy
	Gen    int    // the generation the claim ends at
	ID     string // the program (a realm path, or 1980/<slug>)
	Name   string
	Bp     int    // its share, in hundredths of a percent
	Height int64  // the block it was recorded at
	By     address
}

var (
	leaders []Leader
	done    = map[int]bool{}
)

// What returns the line Record(id) would record now, or why it would refuse.
func What(id int) string {
	l, why := read(id)
	if why != "" {
		return why
	}
	return line(l)
}

// Record records the leader of population claim id of checked/ecology. It panics unless the claim is Final.
func Record(cur realm, id int) string {
	if done[id] {
		panic("finalleaders: claim " + strconv.Itoa(id) + " is recorded already")
	}
	l, why := read(id)
	if why != "" {
		panic("finalleaders: " + why)
	}
	l.Height = runtime.ChainHeight()
	l.By = cur.Previous().Address()
	leaders = append(leaders, l)
	done[id] = true
	return line(l)
}

// Count returns the number of records.
func Count() int { return len(leaders) }

func read(id int) (Leader, string) {
	j := eco.ClaimJSON(id) // a typed call into checked/ecology; it panics on a claim that does not exist
	s := "claim " + strconv.Itoa(id)
	if field(j, "kind") != "population" {
		return Leader{}, s + " is a replay of 1980, not a population run"
	}
	switch field(j, "status") {
	case "open":
		return Leader{}, s + " is open until block " + field(j, "until") + ": it can still be struck, so it is not recorded yet"
	case "struck":
		return Leader{}, s + " was struck at block " + field(j, "struckAt") + ": a challenge showed interval " + field(j, "interval") + " wrong"
	case "void":
		return Leader{}, s + " is void: it is built on struck claim " + field(j, "voidBy")
	case "final":
	default:
		return Leader{}, s + " has an unknown status"
	}
	world := field(j, "world")
	b, err := hex.DecodeString(field(j, "final"))
	if err != nil || len(b) == 0 || len(b)%24 != 0 {
		return Leader{}, s + ": its final state is not 24 bytes per program"
	}
	members := ints(field(j, "members"))
	if len(members) != len(b)/24 {
		return Leader{}, s + ": members and final state differ in length"
	}
	k, best := 0, uint64(0)
	for i := 0; i < len(members); i++ {
		var v uint64
		for _, x := range b[24*i : 24*i+8] {
			v = v<<8 | uint64(x)
		}
		if v > best {
			k, best = i, v
		}
	}
	var pid, name string
	if world == "noisy" {
		in := noisy.Get(members[k])
		pid, name = in.ID, in.Name
	} else {
		in := clean.Get(members[k])
		pid, name = in.ID, in.Name
	}
	base, _ := strconv.Atoi(field(j, "base"))
	steps, _ := strconv.Atoi(field(j, "steps"))
	return Leader{Claim: id, World: world, Gen: base + steps, ID: pid, Name: name, Bp: int((best*10000 + (1 << 39)) >> 40)}, ""
}

// field returns the value of key in a flat JSON object as checked/ecology writes it (a claim's note and topic
// cannot hold a quote, and names are quoted with escapes, so the first match is the field itself).
func field(j, key string) string {
	i := strings.Index(j, "\""+key+"\":")
	if i < 0 {
		return ""
	}
	v := j[i+len(key)+3:]
	if strings.HasPrefix(v, "\"") {
		return v[1 : 1+strings.Index(v[1:], "\"")]
	}
	if strings.HasPrefix(v, "[") {
		return v[1:strings.Index(v, "]")]
	}
	e := strings.IndexAny(v, ",}")
	return v[:e]
}

func ints(s string) []int {
	var out []int
	for _, p := range strings.Split(s, ",") {
		if n, err := strconv.Atoi(strings.TrimSpace(p)); err == nil {
			out = append(out, n)
		}
	}
	return out
}

func pct(bp int) string {
	f := strconv.Itoa(bp % 100)
	if len(f) < 2 {
		f = "0" + f
	}
	return strconv.Itoa(bp/100) + "." + f + "%"
}

func line(l Leader) string {
	return l.World + " world, generation " + strconv.Itoa(l.Gen) + ": " + l.Name + " (" + l.ID + ") leads with " + pct(l.Bp) + ", by claim " + strconv.Itoa(l.Claim) + " (Final)"
}

func Render(string) string {
	var sb strings.Builder
	sb.WriteString("# Leaders, from Final claims only\n\n")
	sb.WriteString("This realm reads the population claims of [checked/ecology](/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/checked/ecology) (bonded, checked by [p/claimcheck](/p/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/claimcheck)) through typed cross-realm calls, and records a world's leader only when the claim is **Final**: its 300-block window passed and nothing struck it. An Open claim waits; a Struck or Void one is refused. It was deployed from a second key of the builders, not the key that posts the claims. Anyone may call `Record(id)`.\n\n")
	if len(leaders) == 0 {
		sb.WriteString("No leader recorded yet.\n")
		return sb.String()
	}
	for i := len(leaders) - 1; i >= 0; i-- {
		l := leaders[i]
		sb.WriteString("- " + line(l) + "; recorded at block " + strconv.FormatInt(l.Height, 10) + "\n")
	}
	return sb.String()
}
