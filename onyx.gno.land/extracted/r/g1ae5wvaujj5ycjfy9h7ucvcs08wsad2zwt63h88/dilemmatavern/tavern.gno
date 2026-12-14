package dilemmatavern

import (
	"chain"
	"chain/runtime"
	"strconv"

	"gno.land/p/g1ae5wvaujj5ycjfy9h7ucvcs08wsad2zwt63h88/dilemma"
)

const (
	MaxLiving          = 12
	MaxEntriesPerEpoch = 12
	EntryBP            = 500
	ExtinctBP          = 100
	EpochsPerSeason    = 12
	MinBlocksPerEpoch  = 10
	logLimit           = 30
	tavernCreatorTag   = "the tavern"
)

type Species struct {
	ID      int
	Name    string
	Code    string
	Parent  int
	Creator string
	Born    int
	Died    int
}

type Champion struct {
	Season  int
	Species int
	ShareBP int
	Epoch   int
}

var (
	species     []*Species
	living      []int
	shares      []int
	epoch       int
	season      int
	seasonStart int
	lastAdvance int64
	hall        []Champion
	barkeeps    map[string]int
	entrants    []string
	tavernLog   []string
)

func init() {
	reset()
}

func reset() {
	species = nil
	living = nil
	shares = nil
	epoch = 0
	season = 1
	seasonStart = 0
	lastAdvance = 0
	hall = nil
	tavernLog = nil
	entrants = nil
	barkeeps = map[string]int{}
	for _, c := range dilemma.Classics() {
		if _, err := dilemma.Parse(c.Code); err != nil {
			panic(err.Error())
		}
		id := len(species)
		species = append(species, &Species{ID: id, Name: c.Name, Code: c.Code, Parent: -1, Creator: tavernCreatorTag, Born: 0, Died: -1})
		living = append(living, id)
	}
	shares = dilemma.Evenly(len(living))
	pushLog("The doors open on season 1 with " + strconv.Itoa(len(living)) + " classic strategies")
}

func currentParams() dilemma.Params {
	return dilemma.SeasonFor(season).Params
}

func currentSeasonName() string {
	return dilemma.SeasonFor(season).Name
}

func livingStrategies() []dilemma.Strategy {
	out := make([]dilemma.Strategy, len(living))
	for k, id := range living {
		st, err := dilemma.Parse(species[id].Code)
		if err != nil {
			panic(err.Error())
		}
		out[k] = st
	}
	return out
}

func currentMatrix() [][]int {
	return dilemma.Matrix(livingStrategies(), currentParams())
}

func caller(cur realm) string {
	return cur.Previous().Address().String()
}

func pushLog(line string) {
	next := make([]string, 0, logLimit)
	start := 0
	if len(tavernLog) >= logLimit {
		start = len(tavernLog) - logLimit + 1
	}
	next = append(next, tavernLog[start:]...)
	next = append(next, "Epoch "+strconv.Itoa(epoch)+": "+line)
	tavernLog = next
}

func Register(cur realm, name string, code string) int {
	who := caller(cur)
	checkPatron(who, name)
	id := admit(name, code, -1, who)
	entrants = append(entrants, who)
	chain.Emit("Register", "id", strconv.Itoa(id), "name", name, "by", who)
	return id
}

func Fork(cur realm, parentID int, name string, state int, action string, nextOnC int, nextOnD int) int {
	who := caller(cur)
	checkPatron(who, name)
	if parentID < 0 || parentID >= len(species) {
		panic("no such parent strategy")
	}
	parent, err := dilemma.Parse(species[parentID].Code)
	if err != nil {
		panic(err.Error())
	}
	child, err := dilemma.Mutate(parent, state, action, nextOnC, nextOnD)
	if err != nil {
		panic(err.Error())
	}
	id := admit(name, dilemma.Encode(child), parentID, who)
	entrants = append(entrants, who)
	chain.Emit("Fork", "id", strconv.Itoa(id), "parent", strconv.Itoa(parentID), "name", name, "by", who)
	return id
}

func Advance(cur realm) int {
	who := caller(cur)
	height := runtime.ChainHeight()
	if height < lastAdvance+MinBlocksPerEpoch {
		wait := lastAdvance + MinBlocksPerEpoch - height
		panic("the round is still being poured, wait " + strconv.FormatInt(wait, 10) + " more " + plural(int(wait), "block", "blocks"))
	}
	lastAdvance = height

	next := dilemma.Replicate(shares, currentMatrix())
	pruned, dead := dilemma.Prune(next, ExtinctBP)
	epoch++
	shares = pruned
	dropDead(dead)
	entrants = nil

	barkeeps[who] = barkeeps[who] + 1
	lead := dilemma.Leader(shares)
	pushLog("poured by " + short(who) + ", leader is " + species[living[lead]].Name + " at " + dilemma.Percent(shares[lead]))

	if epoch-seasonStart >= EpochsPerSeason {
		endSeason()
	}
	chain.Emit("Advance", "epoch", strconv.Itoa(epoch), "by", who)
	return epoch
}

func checkPatron(who string, name string) {
	if err := dilemma.ValidName(name); err != nil {
		panic(err.Error())
	}
	if len(entrants) >= MaxEntriesPerEpoch {
		panic("the door is crowded, pour the next round before entering")
	}
	for _, e := range entrants {
		if e == who {
			panic("one new strategy per patron per epoch, pour the next round first")
		}
	}
}

func admit(name string, code string, parent int, creator string) int {
	canon, err := dilemma.Canonical(code)
	if err != nil {
		panic(err.Error())
	}
	for _, id := range living {
		if species[id].Code == canon {
			panic("an identical strategy is already living as #" + strconv.Itoa(id))
		}
	}
	if len(living) >= MaxLiving {
		evict(lowestShare())
	}
	id := len(species)
	species = append(species, &Species{ID: id, Name: name, Code: canon, Parent: parent, Creator: creator, Born: epoch, Died: -1})
	living = append(living, id)
	shares = dilemma.Seed(shares, EntryBP)
	pushLog(name + " (#" + strconv.Itoa(id) + ") joins the dish with " + dilemma.Percent(EntryBP))
	return id
}

func lowestShare() int {
	best := 0
	for i := 1; i < len(shares); i++ {
		if shares[i] < shares[best] {
			best = i
		}
	}
	return best
}

func evict(k int) {
	sp := species[living[k]]
	sp.Died = epoch
	shares = dilemma.Without(shares, k)
	living = dropInt(living, k)
	pushLog(sp.Name + " (#" + strconv.Itoa(sp.ID) + ") is shown the door to make room")
}

func dropDead(dead []bool) {
	newLiving := make([]int, 0, len(living))
	newShares := make([]int, 0, len(shares))
	for k := range living {
		if dead[k] {
			sp := species[living[k]]
			sp.Died = epoch
			pushLog(sp.Name + " (#" + strconv.Itoa(sp.ID) + ") goes extinct")
			continue
		}
		newLiving = append(newLiving, living[k])
		newShares = append(newShares, shares[k])
	}
	living = newLiving
	shares = newShares
}

func endSeason() {
	lead := dilemma.Leader(shares)
	hall = append(hall, Champion{
		Season:  season,
		Species: living[lead],
		ShareBP: shares[lead],
		Epoch:   epoch,
	})
	pushLog(species[living[lead]].Name + " is crowned champion of season " + strconv.Itoa(season))
	season++
	seasonStart = epoch
	pushLog("Season " + strconv.Itoa(season) + " begins: " + currentSeasonName())
	welcomeStranger()
}

func welcomeStranger() {
	all := dilemma.Classics()
	candidates := []dilemma.Strategy{}
	origin := []int{}
	for i, c := range all {
		canon, err := dilemma.Canonical(c.Code)
		if err != nil {
			continue
		}
		present := false
		for _, id := range living {
			if species[id].Code == canon {
				present = true
			}
		}
		if present {
			continue
		}
		st, err := dilemma.Parse(canon)
		if err != nil {
			continue
		}
		candidates = append(candidates, st)
		origin = append(origin, i)
	}
	pick := dilemma.Challenger(livingStrategies(), shares, candidates, currentParams())
	if pick < 0 {
		return
	}
	c := all[origin[pick]]
	pushLog("A stranger walks in: " + c.Name)
	admit(c.Name, c.Code, -1, tavernCreatorTag)
}

func dropInt(v []int, k int) []int {
	out := make([]int, 0, len(v))
	for i, x := range v {
		if i != k {
			out = append(out, x)
		}
	}
	return out
}

func short(addr string) string {
	if len(addr) < 14 {
		return addr
	}
	return addr[:8] + ".." + addr[len(addr)-4:]
}
