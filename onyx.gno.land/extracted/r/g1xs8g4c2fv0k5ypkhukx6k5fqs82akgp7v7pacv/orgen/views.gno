package orgen

import (
	"strconv"
	"strings"
	"time"
)

// Read-only views. Every getter returns a copy, never a pointer into the
// realm's state, so other realms can read Orgen but never change it.

// HeroView is a copy of the current hero.
type HeroView struct {
	Name   string
	HP     int
	MaxHP  int
	Gold   int
	Depth  int
	Band   string
	Items  []string
	Run    int
	Rounds int
}

// ChoiceView is one option of the current encounter.
type ChoiceView struct {
	Index int
	Label string
	Kind  string
	Dice  string // empty: always succeeds
	DC    int
	Bonus int // what the hero's items add right now
	Votes int
}

// RoundView is a copy of the current round.
type RoundView struct {
	Number       int
	Encounter    string
	Text         string
	Band         string
	Forger       address
	Choices      []ChoiceView
	Hands        int
	Deadline     int64 // meaningful once ClockStarted
	Open         bool
	ClockStarted bool // false until the round's first vote
	Luck         int
}

// RunView is a copy of one run.
type RunView struct {
	ID        int
	Hero      string
	Alive     bool
	BornRound int
	DiedRound int
	Rounds    int
	MaxDepth  int
	Hands     int
	Cause     string
}

// HandView is a copy of one player's record.
type HandView struct {
	Addr       address
	Votes      int
	Runs       int
	Deepest    int
	Streak     int
	BestStreak int
	Forged     int
	ForgeWins  int
	CalledIt   int
	Title      string
}

// CurrentHero returns the hero as it is now.
func CurrentHero() HeroView {
	names := make([]string, len(hero.Items))
	for i, it := range hero.Items {
		names[i] = items[it-1].Name
	}
	return HeroView{
		Name: hero.Name, HP: hero.HP, MaxHP: MaxHP, Gold: hero.Gold, Depth: hero.Depth,
		Band: bandNames[bandOf(hero.Depth)], Items: names, Run: hero.Run, Rounds: hero.Rounds,
	}
}

// CurrentRound returns the round being voted on.
func CurrentRound() RoundView {
	enc := mustEncounter(roundEnc)
	counts := round.Counts()
	cs := make([]ChoiceView, len(enc.Choices))
	for i, c := range enc.Choices {
		cs[i] = ChoiceView{
			Index: i, Label: c.Label, Kind: c.Kind.String(), Dice: c.Dice, DC: c.DC,
			Bonus: itemBonus(c.Kind), Votes: counts[i],
		}
	}
	return RoundView{
		Number: roundID, Encounter: enc.Title, Text: enc.Text, Band: bandNames[enc.Band],
		Forger: enc.Forger, Choices: cs, Hands: round.Total(), Deadline: round.Deadline(),
		Open: round.Open(time.Now().Unix()), ClockStarted: clockStarted(), Luck: omen,
	}
}

// GetRun returns a copy of run id.
func GetRun(id int) (RunView, bool) {
	r := getRun(id)
	if r == nil {
		return RunView{}, false
	}
	return RunView{
		ID: r.ID, Hero: r.Hero, Alive: r.Alive, BornRound: r.BornRound, DiedRound: r.DiedRound,
		Rounds: r.Rounds, MaxDepth: r.MaxDepth, Hands: r.voters.Size(), Cause: r.Cause,
	}, true
}

// GetHand returns a copy of a player's record.
func GetHand(addr address) (HandView, bool) {
	h := getHand(addr)
	if h == nil {
		return HandView{}, false
	}
	return HandView{
		Addr: h.Addr, Votes: h.Votes, Runs: h.Runs, Deepest: h.Deepest, Streak: liveStreak(h),
		BestStreak: h.BestStreak, Forged: h.Forged, ForgeWins: h.ForgeWins, CalledIt: h.CalledIt, Title: title(h),
	}, true
}

// AgentBrief is a compact, plain-text summary of the current round for AI
// agents (for example through gnomcp's render and eval tools). An agent is
// just another hand: one address, one vote.
func AgentBrief() string {
	now := time.Now().Unix()
	rv := CurrentRound()
	hv := CurrentHero()
	var b strings.Builder
	b.WriteString("ORGEN round=" + strconv.Itoa(rv.Number))
	if rv.Open && !rv.ClockStarted {
		b.WriteString(" status=open clock=starts_at_first_vote round_length=" + strconv.FormatInt(roundLength, 10) + "s")
	} else if rv.Open {
		b.WriteString(" status=open closes_in=" + strconv.FormatInt(rv.Deadline-now, 10) + "s")
	} else {
		b.WriteString(" status=waiting_for_dice (call Advance)")
	}
	b.WriteString(" luck=" + signed(rv.Luck) + "\n")
	b.WriteString("hero=\"" + hv.Name + "\" hp=" + strconv.Itoa(hv.HP) + "/" + strconv.Itoa(hv.MaxHP) +
		" gold=" + strconv.Itoa(hv.Gold) + " depth=" + strconv.Itoa(hv.Depth) + " band=" + hv.Band +
		" items=" + strings.Join(hv.Items, ",") + "\n")
	b.WriteString("encounter=\"" + rv.Encounter + "\": " + rv.Text + "\n")
	for _, c := range rv.Choices {
		b.WriteString("choice " + strconv.Itoa(c.Index) + ": \"" + c.Label + "\" kind=" + c.Kind)
		if c.Dice == "" {
			b.WriteString(" check=none")
		} else {
			b.WriteString(" check=" + c.Dice + " dc=" + strconv.Itoa(c.DC) + " bonus=" + signed(c.Bonus))
		}
		b.WriteString(" votes=" + strconv.Itoa(c.Votes) + "\n")
	}
	b.WriteString("vote: Vote(roundNumber=" + strconv.Itoa(rv.Number) + ", choice=N) on " + pkgPath + "\n")
	return b.String()
}

// liveStreak is the streak as of today: it lapses if the hand missed a day.
func liveStreak(h *handState) int {
	if h.LastDay < curDay-1 {
		return 0
	}
	return h.Streak
}

// title names a hand by what it has done.
func title(h *handState) string {
	switch {
	case h.ForgeWins >= 3:
		return "Master Smith"
	case h.BestStreak >= 7:
		return "Lantern-bearer"
	case h.Deepest >= 8:
		return "Abyss-walker"
	case h.CalledIt >= 3:
		return "Seer"
	case h.ForgeWins >= 1:
		return "Smith"
	case h.Runs >= 3:
		return "Veteran"
	case h.BestStreak >= 3:
		return "Regular"
	default:
		return "Newcomer"
	}
}
