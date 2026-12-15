// Package heavenlypeak is a murim cultivation game that lives entirely
// inside one Gno realm. Three sects fight over the Heavenly Peak.
// Cultivators go into seclusion to gather qi, emerge to bank it, ambush
// rivals who stay in too long, guard their sect-mates, and break through
// the seven stages of cultivation. The realm's Render page is the game
// screen: no frontend, no server, no database.
package heavenlypeak

import (
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

// ---------------------------------------------------------------------------
// World constants
// ---------------------------------------------------------------------------

const (
	SectHua   = "hua"
	SectTang  = "tang"
	SectDemon = "demon"

	ascensionStage = 6

	woundBlocks        int64 = 50 // blocks a wounded cultivator must rest
	failedAmbushTaxPct int64 = 10 // percent of banked qi a failed ambusher pays
	maxChronicle             = 40
	minNameLen               = 3
	maxNameLen               = 16
)

var stageNames = []string{
	"Mortal",
	"Body Tempering",
	"Qi Condensation",
	"Foundation Establishment",
	"Core Formation",
	"Nascent Soul",
	"Heavenly Ascension",
}

// breakthroughCost[i] is the banked qi needed to break from stage i to i+1.
var breakthroughCost = []int64{60, 150, 300, 550, 900, 1400}

var sectOrder = []string{SectHua, SectTang, SectDemon}

var sectNames = map[string]string{
	SectHua:   "Mount Hua Sect",
	SectTang:  "Tang Clan",
	SectDemon: "Heavenly Demon Cult",
}

var sectColors = map[string]string{
	SectHua:   "#E8739A",
	SectTang:  "#47B35A",
	SectDemon: "#C8203A",
}

// ---------------------------------------------------------------------------
// State
// ---------------------------------------------------------------------------

type Cultivator struct {
	Addr          address
	Name          string
	Sect          string
	Stage         int
	Banked        int64
	SecludedSince int64 // 0 when not in seclusion
	WoundedUntil  int64
	Guarding      string // lower-case name of the sect-mate being guarded
	GuardSince    int64
	AmbushWins    int
	AmbushLosses  int
	JoinedAt      int64
	AscendedAt    int64
}

type steleEntry struct {
	Name   string
	Sect   string
	Height int64
}

var (
	byAddr     avl.Tree // address string -> *Cultivator
	byName     avl.Tree // lower-case name -> *Cultivator
	chronicle  []string
	stele      []steleEntry
	totalEvent int
)

// ---------------------------------------------------------------------------
// Actions (each is a transaction a player signs)
// ---------------------------------------------------------------------------

// Join enters the murim. sect must be "hua", "tang" or "demon".
func Join(_ realm, name string, sect string) {
	caller := unsafe.PreviousRealm().Address()
	if getByAddr(caller) != nil {
		panic("you have already joined the murim")
	}
	name = strings.TrimSpace(name)
	checkName(name)
	sect = strings.ToLower(strings.TrimSpace(sect))
	if _, ok := sectNames[sect]; !ok {
		panic("unknown sect: choose hua, tang or demon")
	}
	key := strings.ToLower(name)
	if byName.Has(key) {
		panic("that name is already known in the murim")
	}
	now := runtime.ChainHeight()
	c := &Cultivator{
		Addr:     caller,
		Name:     name,
		Sect:     sect,
		JoinedAt: now,
	}
	byAddr.Set(caller.String(), c)
	byName.Set(key, c)
	record(ufmt.Sprintf("**%s** swore allegiance to the %s.", name, sectNames[sect]))
}

// Seclude starts closed-door cultivation. Qi gathers every block.
func Seclude(_ realm) {
	c := mustSelf(unsafe.PreviousRealm().Address())
	now := runtime.ChainHeight()
	mustBeAble(c, now)
	if c.SecludedSince != 0 {
		panic("you are already in seclusion")
	}
	if c.Stage >= ascensionStage {
		panic("you have already ascended")
	}
	c.Guarding = ""
	c.SecludedSince = now
	record(ufmt.Sprintf("**%s** entered closed-door cultivation.", c.Name))
}

// Emerge ends seclusion and banks the qi gathered. Staying in past your
// meridians' capacity causes qi deviation: half the qi is lost and you
// are wounded.
func Emerge(_ realm) {
	c := mustSelf(unsafe.PreviousRealm().Address())
	now := runtime.ChainHeight()
	if c.SecludedSince == 0 {
		panic("you are not in seclusion")
	}
	qi, deviated := pendingQi(c, now)
	c.Banked += qi
	c.SecludedSince = 0
	if deviated {
		c.WoundedUntil = now + woundBlocks
		record(ufmt.Sprintf("**%s** stayed too long and suffered qi deviation, salvaging %d qi.", c.Name, qi))
		return
	}
	record(ufmt.Sprintf("**%s** emerged from seclusion with %d qi.", c.Name, qi))
}

// Breakthrough spends banked qi to rise one stage.
func Breakthrough(_ realm) {
	c := mustSelf(unsafe.PreviousRealm().Address())
	now := runtime.ChainHeight()
	mustBeAble(c, now)
	if c.SecludedSince != 0 {
		panic("emerge from seclusion before attempting a breakthrough")
	}
	if c.Stage >= ascensionStage {
		panic("there is nothing above Heavenly Ascension")
	}
	cost := breakthroughCost[c.Stage]
	if c.Banked < cost {
		panic(ufmt.Sprintf("you need %d banked qi to break through, you have %d", cost, c.Banked))
	}
	c.Banked -= cost
	c.Stage++
	c.Guarding = ""
	if c.Stage == ascensionStage {
		c.AscendedAt = now
		stele = append(stele, steleEntry{Name: c.Name, Sect: c.Sect, Height: now})
		record(ufmt.Sprintf("Heaven's lightning fell nine times. **%s** of the %s has reached **Heavenly Ascension**!", c.Name, sectNames[c.Sect]))
		return
	}
	record(ufmt.Sprintf("**%s** broke through to **%s**.", c.Name, stageNames[c.Stage]))
}

// Guard stands watch over a sect-mate who is in seclusion, adding half
// your power to their defense until they emerge or you act again.
func Guard(_ realm, target string) {
	c := mustSelf(unsafe.PreviousRealm().Address())
	now := runtime.ChainHeight()
	mustBeAble(c, now)
	if c.SecludedSince != 0 {
		panic("you cannot guard while in seclusion")
	}
	t := mustByName(target)
	if t.Addr == c.Addr {
		panic("you cannot guard yourself")
	}
	if t.Sect != c.Sect {
		panic("you can only guard members of your own sect")
	}
	if t.SecludedSince == 0 {
		panic(t.Name + " is not in seclusion")
	}
	c.Guarding = strings.ToLower(t.Name)
	c.GuardSince = now
	record(ufmt.Sprintf("**%s** stands guard outside **%s**'s cultivation cave.", c.Name, t.Name))
}

// Ambush attacks a rival from another sect who is in seclusion. If your
// power beats their defense you steal half of their unbanked qi and break
// their seclusion. If not, you are wounded and pay them part of your qi.
func Ambush(_ realm, target string) {
	c := mustSelf(unsafe.PreviousRealm().Address())
	now := runtime.ChainHeight()
	mustBeAble(c, now)
	if c.SecludedSince != 0 {
		panic("you cannot leave seclusion to ambush; emerge first")
	}
	t := mustByName(target)
	if t.Addr == c.Addr {
		panic("you cannot ambush yourself")
	}
	if t.Sect == c.Sect {
		panic("attacking your own sect is forbidden")
	}
	if t.SecludedSince == 0 {
		panic(t.Name + " is not in seclusion")
	}
	c.Guarding = ""

	attack := power(c)
	defense := defensePower(t, now)
	if attack > defense {
		qi, _ := pendingQi(t, now)
		loot := qi / 2
		c.Banked += loot
		c.AmbushWins++
		t.SecludedSince = 0
		record(ufmt.Sprintf("**%s** ambushed **%s** (%d vs %d), shattered the seclusion and stole %d qi.", c.Name, t.Name, attack, defense, loot))
		return
	}
	tax := c.Banked * failedAmbushTaxPct / 100
	c.Banked -= tax
	t.Banked += tax
	c.AmbushLosses++
	c.WoundedUntil = now + woundBlocks
	record(ufmt.Sprintf("**%s** ambushed **%s** but was repelled (%d vs %d), losing %d qi.", c.Name, t.Name, attack, defense, tax))
}

// ---------------------------------------------------------------------------
// Rules
// ---------------------------------------------------------------------------

// qiPerBlock grows with stage: higher realms draw heaven and earth faster.
func qiPerBlock(stage int) int64 {
	return int64(2 + stage)
}

// capacity is how much qi a cultivator can hold in one seclusion before
// their meridians overflow.
func capacity(stage int) int64 {
	if stage >= ascensionStage {
		return 0
	}
	return breakthroughCost[stage] * 2
}

// pendingQi returns the qi gathered in the current seclusion and whether
// the cultivator has passed their capacity (qi deviation).
func pendingQi(c *Cultivator, now int64) (int64, bool) {
	if c.SecludedSince == 0 || now <= c.SecludedSince {
		return 0, false
	}
	raw := (now - c.SecludedSince) * qiPerBlock(c.Stage)
	limit := capacity(c.Stage)
	if raw > limit {
		return limit / 2, true
	}
	return raw, false
}

// power is a cultivator's fighting strength.
func power(c *Cultivator) int64 {
	return int64(c.Stage+1)*100 + c.Banked/5
}

// defensePower is a secluded cultivator's power plus half the power of
// every sect-mate who started guarding them during this seclusion.
func defensePower(t *Cultivator, now int64) int64 {
	total := power(t)
	for _, g := range guardsOf(t, now) {
		total += power(g) / 2
	}
	return total
}

func guardsOf(t *Cultivator, now int64) []*Cultivator {
	var out []*Cultivator
	if t.SecludedSince == 0 {
		return out
	}
	key := strings.ToLower(t.Name)
	byAddr.Iterate("", "", func(_ string, v any) bool {
		g := v.(*Cultivator)
		if g.Guarding == key && g.GuardSince >= t.SecludedSince && g.SecludedSince == 0 && g.WoundedUntil <= now {
			out = append(out, g)
		}
		return false
	})
	return out
}

func sectScore(sect string) (int, int64, int) {
	stages, banked, members := 0, int64(0), 0
	byAddr.Iterate("", "", func(_ string, v any) bool {
		c := v.(*Cultivator)
		if c.Sect == sect {
			stages += c.Stage
			banked += c.Banked
			members++
		}
		return false
	})
	return stages, banked, members
}

// peakHolder returns the sect with the most total stages (banked qi breaks
// ties). Empty when nobody has cultivated yet.
func peakHolder() string {
	best := ""
	var bestStages int
	var bestBanked int64
	for _, s := range sectOrder {
		st, bk, m := sectScore(s)
		if m == 0 || (st == 0 && bk == 0) {
			continue
		}
		if best == "" || st > bestStages || (st == bestStages && bk > bestBanked) {
			best, bestStages, bestBanked = s, st, bk
		}
	}
	return best
}

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

func mustSelf(caller address) *Cultivator {
	c := getByAddr(caller)
	if c == nil {
		panic("you have not joined the murim yet: call Join first")
	}
	return c
}

func mustBeAble(c *Cultivator, now int64) {
	if c.WoundedUntil > now {
		panic(ufmt.Sprintf("you are wounded and must rest %d more blocks", c.WoundedUntil-now))
	}
}

func mustByName(name string) *Cultivator {
	v := byName.Get(strings.ToLower(strings.TrimSpace(name)))
	if v == nil {
		panic("no cultivator named " + name)
	}
	return v.(*Cultivator)
}

func getByAddr(a address) *Cultivator {
	v := byAddr.Get(a.String())
	if v == nil {
		return nil
	}
	return v.(*Cultivator)
}

func checkName(name string) {
	if len(name) < minNameLen || len(name) > maxNameLen {
		panic(ufmt.Sprintf("name must be %d to %d characters", minNameLen, maxNameLen))
	}
	for _, r := range name {
		ok := (r >= 'a' && r <= 'z') || (r >= 'A' && r <= 'Z') || (r >= '0' && r <= '9') || r == '_' || r == '-'
		if !ok {
			panic("name may only use letters, numbers, _ and -")
		}
	}
}

func record(line string) {
	totalEvent++
	entry := "`#" + strconv.Itoa(totalEvent) + " · block " + strconv.FormatInt(runtime.ChainHeight(), 10) + "` " + line
	chronicle = append(chronicle, entry)
	if len(chronicle) > maxChronicle {
		chronicle = chronicle[len(chronicle)-maxChronicle:]
	}
}
