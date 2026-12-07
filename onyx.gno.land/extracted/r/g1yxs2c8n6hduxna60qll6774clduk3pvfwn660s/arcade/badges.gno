package arcade

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
)

// BadgeDef is one badge and the values its four tiers need (see badges_gen.gno).
//
// Kinds: family (distinct quests completed in that family), streak (best quest streak),
// best (the best single run), month (days flown in that month of the season),
// season (months of the season flown in), chain (on-chain activity).
// Lower means a smaller value is better (a rank).
type BadgeDef struct {
	ID    string
	Name  string
	Kind  string
	Steps []int
	Lower bool
}

// Badge is a badge a pilot holds: its tier (0 Bronze .. 3 Platinum) and the value behind it.
type Badge struct {
	ID    string
	Name  string
	Tier  int
	Value int
}

var TierNames = []string{"Bronze", "Silver", "Gold", "Platinum"}

func defOf(id string) *BadgeDef {
	for i := range badgeDefs {
		if badgeDefs[i].ID == id {
			return &badgeDefs[i]
		}
	}
	return nil
}

// TierFor returns the tier a value reaches for a badge (0-3), or -1 if none.
func TierFor(id string, v int) int {
	d := defOf(id)
	if d == nil {
		return -1
	}
	t := -1
	for _, n := range d.Steps {
		if (d.Lower && v > 0 && v <= n) || (!d.Lower && v >= n) {
			t++
		}
	}
	return t
}

// monthBadge is the month badge for a UTC day number ("m202612"), or "" outside the season.
func monthBadge(day int) string {
	if day < SeasonStartDay || day >= SeasonStartDay+SeasonDays {
		return ""
	}
	return "m" + time.Unix(int64(day)*86400, 0).UTC().Format("200601")
}

// ---- per-pilot badge values ----

func (p *Pilot) value(id string) int {
	if p.Values == nil {
		return 0
	}
	if v, ok := p.Values.Get(id).(int); ok {
		return v
	}
	return 0
}

func (p *Pilot) setValue(id string, v int) {
	if p.Values == nil {
		p.Values = avl.NewTree()
	}
	p.Values.Set(id, v)
}

func (p *Pilot) raise(id string, v int) {
	if v > p.value(id) {
		p.setValue(id, v)
	}
}

// recordDays counts each new day flown toward its month badge, and each new month toward Full Season.
func (p *Pilot) recordDays(days []int) {
	if p.Days == nil {
		p.Days = avl.NewTree()
	}
	for _, d := range days {
		key := strconv.Itoa(d)
		if p.Days.Has(key) {
			continue
		}
		p.Days.Set(key, true)
		if m := monthBadge(d); m != "" && defOf(m) != nil {
			p.setValue(m, p.value(m)+1)
			if p.value(m) == 1 {
				p.setValue("season", p.value("season")+1)
			}
		}
	}
}

// recordQuests counts each quest once toward its family badge. Returns how many were new.
func (p *Pilot) recordQuests(quests []questDone) int {
	if p.Quests == nil {
		p.Quests = avl.NewTree()
	}
	added := 0
	for _, q := range quests {
		d := defOf(q.family)
		if d == nil || d.Kind != "family" || p.Quests.Has(q.id) {
			continue
		}
		p.Quests.Set(q.id, q.family)
		p.setValue(q.family, p.value(q.family)+1)
		added++
	}
	return added
}

// recordFeats keeps the best single-run values (the same rules as runFeats in quests.js).
func (p *Pilot) recordFeats(meters, nearMisses, livesUsed, zone int) {
	p.raise("graze", nearMisses)
	if livesUsed == 0 {
		p.raise("ghost", meters)
	}
	if meters >= 1000 {
		p.raise("hairs", nearMisses*1000/meters)
	}
	z := zone
	if z > 5 {
		z = 5
	}
	p.raise("explorer", z)
	if zone > 5 {
		p.raise("looper", zone)
	}
}

// BadgesFor lists the badges a pilot holds, in the game's order.
func BadgesFor(p *Pilot) []Badge {
	out := []Badge{}
	if p == nil {
		return out
	}
	for _, d := range badgeDefs {
		v := p.value(d.ID)
		switch d.ID {
		case "chain":
			v = p.Runs
		case "topgun":
			v = p.BestRank
		}
		if t := TierFor(d.ID, v); t >= 0 {
			out = append(out, Badge{ID: d.ID, Name: d.Name, Tier: t, Value: v})
		}
	}
	return out
}

// BadgesOf returns a pilot's badges as "id:tier:value" joined by commas, for apps and other realms.
func BadgesOf(addr address) string {
	parts := []string{}
	for _, b := range BadgesFor(get(addr)) {
		parts = append(parts, b.ID+":"+strconv.Itoa(b.Tier)+":"+strconv.Itoa(b.Value))
	}
	return strings.Join(parts, ",")
}

// QuestsDoneOf returns how many distinct season quests a pilot has on-chain.
func QuestsDoneOf(addr address) int {
	if p := get(addr); p != nil && p.Quests != nil {
		return p.Quests.Size()
	}
	return 0
}
