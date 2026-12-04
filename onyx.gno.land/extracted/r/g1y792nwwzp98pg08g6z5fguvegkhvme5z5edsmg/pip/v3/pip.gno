// Package pip is a virtual gnome pet that lives entirely on-chain.
//
// Pip — your pocket gnome on Gno. You hatch a little gnome in this
// realm. Block time makes it hungry, bored and tired: every stat decays
// 1 point per 10 minutes of chain time, evaluated lazily whenever the
// pet is read or cared for. Feed it, play with it and let it rest to
// keep it happy. It grows through life stages (Baby → Grown → Elder).
// If you go quiet too long — any stat at 0 and no care for over 24
// hours — the pet becomes abandoned, and any stranger can adopt it.
// The pet is alive only while somebody cares for it.
//
// Design choices (all documented in README.md):
//   - One pet per address. Free care actions: no ugnot, no fees,
//     no treasury. The game is the care loop, not an economy.
//   - Decay is lazy: nothing ticks in the background, no keeper bot,
//     no server. Stats are computed from LastUpdate (block time of
//     the last care/adoption) on every read, and persisted on every
//     write. A write resets LastUpdate to now, so at most 599 seconds
//     of decay can be "lost" per interaction — a fair trade for a
//     simple, auditable rule.
//   - 60-second cooldown per action per pet stops instant
//     care-farming while staying demo-friendly.
//   - Stage is derived from age + CareCount, never stored.
//   - Abandonment is derived too: any stat at 0 AND more than 24h
//     since the last care. The owner can always revive an abandoned
//     pet by caring for it; a stranger can adopt it (stats reset to
//     60/60/60, name and CareCount kept).
//   - Time is block time: time.Now(), the same primitive used by
//     HeirRealm's check-in timer.
//
// Caller authentication follows the HeirRealm pattern: mutating
// functions require cur.Previous().IsUserCall(), so only direct
// wallet calls can adopt or care for a pet.
package pip

import (
	"strconv"
	"strings"
	"time"

	"chain"
	"chain/banker"
	"chain/runtime"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

// DecayIntervalSeconds is how often each stat drops by 1 point:
// 1 point per 600 seconds (10 minutes) of chain time.
const DecayIntervalSeconds = 600

// CareCooldownSeconds is the wait between two uses of the same care
// action on the same pet.
const CareCooldownSeconds = 60

// CareAmount is how many points one care action restores.
const CareAmount = 20

// MaxStat is the cap for every stat.
const MaxStat = 100

// AdoptStats is what an adopted (previously abandoned) pet's stats
// reset to: a fresh start, but not a full one.
const AdoptStats = 60

// MaxNameLen is the longest a pet's name may be, in bytes.
const MaxNameLen = 24

// AbandonAfterSeconds is how long a pet must be neglected — any stat
// at 0 and no care — before it counts as abandoned: 24 hours.
const AbandonAfterSeconds = 24 * 60 * 60

// GrownAgeSeconds / GrownCareCount: a pet becomes Grown once it is
// at least a day old and has been cared for 10 times.
const GrownAgeSeconds = 24 * 60 * 60
const GrownCareCount = 10

// ElderAgeSeconds / ElderCareCount: a pet becomes Elder once it is
// at least a week old and has been cared for 50 times.
const ElderAgeSeconds = 7 * 24 * 60 * 60
const ElderCareCount = 50

// DaySeconds is one UTC day, in seconds. Streaks count UTC days:
// a day number is block time / 86400.
const DaySeconds = 86400

// MaxDiaryEntries is how many events the diary keeps: the last 8,
// newest first.
const MaxDiaryEntries = 8

// TreatModulo is the surprise-treat rule: on Feed, if
// (block height + petID) % 4 == 0, Pip finds a mushroom.
const TreatModulo = 4

// TreatBonus is the Happiness bonus for finding a mushroom.
const TreatBonus = 5

// GoldenMushroomCost is the exact ugnot fee for BuyGoldenMushroom.
const GoldenMushroomCost = 100

// GoldenMushroomBonus is the Happiness boost from BuyGoldenMushroom.
const GoldenMushroomBonus = 10

// RepaintPixelCost is the exact ugnot fee for RepaintPixel.
const RepaintPixelCost = 10

// HatSize is the width/height of the 8x8 pixel-art hat grid.
const HatSize = 8

// HatColors is the number of palette colors (0-7).
const HatColors = 8

var (
	pets    avl.Tree // pet ID (string) -> *Pet
	nextPet int64
)

// Pet is one pocket gnome.
type Pet struct {
	ID                 int64
	Name               string
	Owner              address
	BornAt             time.Time
	LastUpdate         time.Time // block time of the last care/adoption; decay is computed from it
	Hunger             int64     // 0–100
	Happiness          int64     // 0–100
	Energy             int64     // 0–100
	CareCount          int64
	Abandoned          bool
	LastFed            time.Time // per-action cooldowns
	LastPlayed         time.Time
	LastRested         time.Time
	LastGoldenMushroom time.Time
	LastCareDay        int64     // UTC day number (block time / 86400) of the last care
	Streak             int64     // consecutive days of care
	Diary              string    // last 8 events, newest first, "\n"-separated
	LastStage          string    // stage at the last recorded evolution event
	Hat                [64]uint8 // 8x8 pixel-art hat (color indices 0-7)
}

// Stage returns the pet's life stage, derived from age and CareCount:
// Baby (under a day old, or under 10 cares), Grown (a day old and
// 10+ cares), Elder (a week old and 50+ cares).
func (p Pet) Stage() string {
	age := time.Now().Sub(p.BornAt)
	if age >= ElderAgeSeconds*time.Second && p.CareCount >= ElderCareCount {
		return "Elder"
	}
	if age >= GrownAgeSeconds*time.Second && p.CareCount >= GrownCareCount {
		return "Grown"
	}
	return "Baby"
}

// Status returns a one-line mood for the pet page.
func (p Pet) Status() string {
	if p.Abandoned {
		return "Abandoned - adopt me!"
	}
	if p.Hunger == 0 || p.Happiness == 0 || p.Energy == 0 {
		return "Lonely - needs care"
	}
	min := p.Hunger
	lowest := "Hungry!"
	if p.Happiness < min {
		min = p.Happiness
		lowest = "Lonely - needs care"
	}
	if p.Energy < min {
		min = p.Energy
		lowest = "Sleepy!"
	}
	if min < 25 {
		return lowest
	}
	return "Happy"
}

// view returns a copy of the pet with decay applied up to now and
// Abandoned derived. It never writes state, so it is safe to call
// from GetPet and Render (read-only queries).
func view(p *Pet) Pet {
	cp := *p
	now := time.Now()
	if now.After(cp.LastUpdate) {
		elapsed := now.Sub(cp.LastUpdate)
		steps := int64(elapsed/time.Second) / DecayIntervalSeconds
		if steps > 0 {
			cp.Hunger = clampStat(cp.Hunger - steps)
			cp.Happiness = clampStat(cp.Happiness - steps)
			cp.Energy = clampStat(cp.Energy - steps)
		}
	}
	if cp.Hunger == 0 || cp.Happiness == 0 || cp.Energy == 0 {
		if now.Sub(cp.LastUpdate) > AbandonAfterSeconds*time.Second {
			cp.Abandoned = true
		}
	}
	return cp
}

// AdoptPet hatches a new pet with the given name. One live pet per
// address: if you already own a live pet, adopt nothing — care for
// the one you have. (Owning only an abandoned pet does not block
// you; the old pet stays up for adoption.) New pets start with full
// stats: 100/100/100.
func AdoptPet(cur realm, name string) int64 {
	if !cur.Previous().IsUserCall() {
		panic("pip: only direct wallet calls may adopt a pet")
	}
	if len(name) == 0 {
		panic("pip: give your gnome a name")
	}
	if len(name) > MaxNameLen {
		panic("pip: name is too long (max 24 characters)")
	}
	owner := cur.Previous().Address()
	if livePetOf(owner) >= 0 {
		panic("pip: you already have a pet — care for it instead")
	}
	now := time.Now()
	nextPet++
	p := &Pet{
		ID:         nextPet,
		Name:       name,
		Owner:      owner,
		BornAt:     now,
		LastUpdate: now,
		Hunger:     MaxStat,
		Happiness:  MaxStat,
		Energy:     MaxStat,
		LastStage:  "Baby",
		Hat:        defaultHat(nextPet),
	}
	diaryAdd(p, ufmt.Sprintf("Day %d: %s hatched", ageDay(p, now), name))
	pets.Set(strconv.FormatInt(p.ID, 10), p)
	return p.ID
}

// Feed restores Hunger by 20 (capped at 100). Owner only, and only
// once per 60 seconds. Caring for an abandoned pet revives it.
func Feed(cur realm, petID int64) int64 {
	return care(cur, petID, "feed")
}

// Play restores Happiness by 20 (capped at 100). Owner only, and
// only once per 60 seconds. Caring for an abandoned pet revives it.
func Play(cur realm, petID int64) int64 {
	return care(cur, petID, "play")
}

// Rest restores Energy by 20 (capped at 100). Owner only, and only
// once per 60 seconds. Caring for an abandoned pet revives it.
func Rest(cur realm, petID int64) int64 {
	return care(cur, petID, "rest")
}

// care is the shared implementation of Feed / Play / Rest. It applies
// decay first (persisted), then the action, then resets LastUpdate to
// now. Returns the new value of the stat the action restores.
func care(cur realm, petID int64, action string) int64 {
	if !cur.Previous().IsUserCall() {
		panic("pip: only direct wallet calls may care for a pet")
	}
	p := mustGetPet(petID)
	caller := cur.Previous().Address()
	if caller != p.Owner {
		panic("pip: only the pet's owner can care for it")
	}
	now := time.Now()
	var last time.Time
	switch action {
	case "feed":
		last = p.LastFed
	case "play":
		last = p.LastPlayed
	case "rest":
		last = p.LastRested
	default:
		panic("pip: unknown care action")
	}
	if !last.IsZero() && now.Sub(last) < CareCooldownSeconds*time.Second {
		panic("pip: that action is still cooling down — wait a minute")
	}
	v := view(p)
	// Persist the decayed stats, then apply the action.
	p.Hunger = v.Hunger
	p.Happiness = v.Happiness
	p.Energy = v.Energy
	p.LastUpdate = now
	wasAbandoned := v.Abandoned
	p.Abandoned = false // caring revives an abandoned pet
	p.CareCount++
	// Daily care streak: a new UTC day after yesterday extends the
	// streak; a gap resets it to 1; same-day care leaves it alone.
	today := dayNumber(now)
	if p.LastCareDay == today {
		// Same day: streak unchanged.
	} else {
		if p.LastCareDay == today-1 {
			p.Streak++
		} else {
			p.Streak = 1
		}
		diaryAdd(p, ufmt.Sprintf("Day %d: %s", ageDay(p, now), dailyAdventure(p.ID, today)))
	}
	p.LastCareDay = today
	if wasAbandoned {
		diaryAdd(p, ufmt.Sprintf("Day %d: %s was abandoned", ageDay(p, now), p.Name))
		diaryAdd(p, ufmt.Sprintf("Day %d: %s was revived by its owner", ageDay(p, now), p.Name))
	}
	switch action {
	case "feed":
		p.Hunger = clampStat(p.Hunger + CareAmount)
		p.LastFed = now
		// Surprise treat, Feed only: (block height + petID) % 4 == 0
		// means Pip found a mushroom — +5 Happiness and a diary line.
		if treatFound(runtime.ChainHeight(), p.ID) {
			p.Happiness = clampStat(p.Happiness + TreatBonus)
			diaryAdd(p, ufmt.Sprintf("Day %d: %s found a mushroom!", ageDay(p, now), p.Name))
		}
		noteEvolution(p, now)
		pets.Set(strconv.FormatInt(p.ID, 10), p)
		return p.Hunger
	case "play":
		p.Happiness = clampStat(p.Happiness + CareAmount)
		p.LastPlayed = now
		noteEvolution(p, now)
		pets.Set(strconv.FormatInt(p.ID, 10), p)
		return p.Happiness
	default: // rest
		p.Energy = clampStat(p.Energy + CareAmount)
		p.LastRested = now
		noteEvolution(p, now)
		pets.Set(strconv.FormatInt(p.ID, 10), p)
		return p.Energy
	}
}

// AdoptAbandoned lets a stranger adopt a pet whose owner went quiet:
// any stat at 0 and no care for over 24 hours. Ownership transfers,
// stats reset to 60/60/60, the name and CareCount are kept, and the
// pet is no longer abandoned. The owner cannot adopt their own pet —
// owners revive by caring for it instead. One live pet per address,
// so a stranger who already has a live pet cannot adopt either.
func AdoptAbandoned(cur realm, petID int64) int64 {
	if !cur.Previous().IsUserCall() {
		panic("pip: only direct wallet calls may adopt a pet")
	}
	p := mustGetPet(petID)
	caller := cur.Previous().Address()
	if caller == p.Owner {
		panic("pip: the owner cannot adopt their own pet — care for it to revive it")
	}
	if !view(p).Abandoned {
		panic("pip: this pet is not abandoned — only abandoned pets can be adopted")
	}
	if livePetOf(caller) >= 0 {
		panic("pip: you already have a pet — care for it instead")
	}
	p.Owner = caller
	p.Hunger = AdoptStats
	p.Happiness = AdoptStats
	p.Energy = AdoptStats
	p.Abandoned = false
	p.LastUpdate = time.Now()
	p.LastFed = time.Time{}
	p.LastPlayed = time.Time{}
	p.LastRested = time.Time{}
	p.LastGoldenMushroom = time.Time{}
	// A new owner starts a new streak (day 1); the diary keeps its
	// history, with the abandonment and adoption added on top.
	now := time.Now()
	p.Streak = 1
	p.LastCareDay = dayNumber(now)
	diaryAdd(p, ufmt.Sprintf("Day %d: %s was abandoned", ageDay(p, now), p.Name))
	diaryAdd(p, ufmt.Sprintf("Day %d: %s was adopted by %s", ageDay(p, now), p.Name, truncAddr(caller)))
	pets.Set(strconv.FormatInt(p.ID, 10), p)
	return p.ID
}

// GetPet returns a copy of the pet with decay applied up to now.
// Read-only: callable as a query, no transaction needed.
func GetPet(petID int64) Pet {
	return view(mustGetPet(petID))
}

// PetCount returns the number of pets ever adopted.
func PetCount() int64 {
	return nextPet
}

// MyPet returns the ID of the caller's live (non-abandoned) pet,
// or -1 if they have none. An abandoned pet does not count: it
// belongs to whoever cares for it next.
func MyPet(owner address) int64 {
	return livePetOf(owner)
}

// livePetOf returns the ID of owner's live pet, or -1.
func livePetOf(owner address) int64 {
	for i := int64(1); i <= nextPet; i++ {
		v := pets.Get(strconv.FormatInt(i, 10))
		if v == nil {
			continue
		}
		p := v.(*Pet)
		if p.Owner == owner && !view(p).Abandoned {
			return p.ID
		}
	}
	return -1
}

// mustGetPet loads a pet by ID or panics.
func mustGetPet(id int64) *Pet {
	v := pets.Get(strconv.FormatInt(id, 10))
	if v == nil {
		panic("pip: unknown pet ID")
	}
	return v.(*Pet)
}

// clampStat keeps a stat inside 0–100.
func clampStat(s int64) int64 {
	if s < 0 {
		return 0
	}
	if s > MaxStat {
		return MaxStat
	}
	return s
}

// dayNumber returns the UTC day number of t: block time / 86400.
// Streaks count UTC days.
func dayNumber(t time.Time) int64 {
	return t.Unix() / DaySeconds
}

// ageDay returns the pet's day number since hatching, starting at 1.
// Diary entries use this number: "Day 1: Pip hatched".
func ageDay(p *Pet, now time.Time) int64 {
	return int64(now.Sub(p.BornAt)/time.Second)/DaySeconds + 1
}

// diaryAdd prepends an event to the pet's diary (newest first) and
// caps the diary at MaxDiaryEntries entries.
func diaryAdd(p *Pet, event string) {
	if p.Diary == "" {
		p.Diary = event
		return
	}
	entries := append([]string{event}, strings.Split(p.Diary, "\n")...)
	if len(entries) > MaxDiaryEntries {
		entries = entries[:MaxDiaryEntries]
	}
	p.Diary = strings.Join(entries, "\n")
}

// diaryList returns the diary entries, newest first.
func diaryList(p *Pet) []string {
	if p.Diary == "" {
		return nil
	}
	return strings.Split(p.Diary, "\n")
}

// treatFound reports whether a Feed at the given block height finds
// a mushroom: (block height + petID) % 4 == 0. Deterministic on
// purpose, so the demo can plan around it and tests can predict it.
func treatFound(height, petID int64) bool {
	return (height+petID)%TreatModulo == 0
}

// noteEvolution records a diary event when the pet's stage changed
// since the last recorded evolution (age and care count both count:
// a pet can cross an age threshold while neglected, and the event is
// recorded at the next care). Call before saving the pet.
func noteEvolution(p *Pet, now time.Time) {
	stage := p.Stage()
	if stage != p.LastStage {
		diaryAdd(p, ufmt.Sprintf("Day %d: %s grew into %s", ageDay(p, now), p.Name, stage))
		p.LastStage = stage
	}
}

// BuyGoldenMushroom lets the pet's owner buy a golden mushroom for
// exactly 100ugnot, boosting Happiness by 10 (capped at 100) on its
// own 60-second cooldown. The 100ugnot stays in the realm.
func BuyGoldenMushroom(cur realm, petID int64) int64 {
	if !cur.Previous().IsUserCall() {
		panic("pip: only direct wallet calls may buy a golden mushroom")
	}
	p := mustGetPet(petID)
	if cur.Previous().Address() != p.Owner {
		panic("pip: only the pet's owner can care for it")
	}
	b := banker.NewBanker(banker.BankerTypeOriginSend, cur)
	b.SendCoins(cur.Address(), cur.Address(), chain.NewCoins(chain.NewCoin("ugnot", GoldenMushroomCost)))
	now := time.Now()
	if !p.LastGoldenMushroom.IsZero() && now.Sub(p.LastGoldenMushroom) < CareCooldownSeconds*time.Second {
		panic("pip: golden mushroom is still cooling down — wait a minute")
	}
	v := view(p)
	p.Hunger = v.Hunger
	p.Happiness = clampStat(v.Happiness + GoldenMushroomBonus)
	p.Energy = v.Energy
	p.Abandoned = false
	p.LastUpdate = now
	p.LastGoldenMushroom = now
	diaryAdd(p, "Pip found a golden mushroom!")
	pets.Set(strconv.FormatInt(p.ID, 10), p)
	return p.Happiness
}

// RepaintPixel lets the pet's owner repaint one cell (x, y in 0-7) of
// the 8x8 hat grid to color (0-7) for exactly 10ugnot.
func RepaintPixel(cur realm, petID int64, x, y, color int) {
	if !cur.Previous().IsUserCall() {
		panic("pip: only direct wallet calls may repaint")
	}
	if x < 0 || x >= HatSize || y < 0 || y >= HatSize {
		panic("pip: pixel coordinates must be 0-7")
	}
	if color < 0 || color >= HatColors {
		panic("pip: color must be 0-7")
	}
	p := mustGetPet(petID)
	if cur.Previous().Address() != p.Owner {
		panic("pip: only the pet's owner can repaint its hat")
	}
	b := banker.NewBanker(banker.BankerTypeOriginSend, cur)
	b.SendCoins(cur.Address(), cur.Address(), chain.NewCoins(chain.NewCoin("ugnot", RepaintPixelCost)))
	p.Hat[y*HatSize+x] = uint8(color)
	pets.Set(strconv.FormatInt(p.ID, 10), p)
}

// defaultHat generates a deterministic 8x8 hat pattern from petID.
func defaultHat(petID int64) [64]uint8 {
	var hat [64]uint8
	state := uint64(petID)*6364136223846793005 + 1442695040888963407
	for i := 0; i < 64; i++ {
		state = state*6364136223846793005 + 1442695040888963407
		hat[i] = uint8((state >> 32) % HatColors)
	}
	return hat
}

var adventures = [16]string{
	"Pip chased fireflies through the mossy woods.",
	"Pip napped inside a hollow oak stump.",
	"Pip traded pebbles for acorns at the tavern.",
	"Pip skipped flat stones across the forest stream.",
	"Pip found a shiny brass button in the clover.",
	"Pip shared a berry tart with two hedgehogs.",
	"Pip wore a fern leaf as a rain hat.",
	"Pip hummed a tune to a sleepy badger.",
	"Pip spotted a rainbow over the gnome village.",
	"Pip built a tiny bridge out of twigs.",
	"Pip brewed pine-needle tea by the campfire.",
	"Pip raced a snail and cheered it on.",
	"Pip discovered a patch of glowing toadstools.",
	"Pip waved at a passing owl at dusk.",
	"Pip polished his boots with morning dew.",
	"Pip counted stars from the tallestroot.",
}

// dailyAdventure deterministically picks an adventure line from petID and day.
func dailyAdventure(petID, day int64) string {
	h := uint64(petID)*6364136223846793005 ^ uint64(day)*1442695040888963407
	h ^= h >> 33
	h *= 0xff51afd7ed558ccd
	h ^= h >> 33
	return adventures[h%uint64(len(adventures))]
}
