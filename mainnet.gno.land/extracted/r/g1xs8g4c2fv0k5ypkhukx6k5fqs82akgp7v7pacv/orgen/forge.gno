package orgen

import (
	"chain"
	"strconv"
	"time"

	"gno.land/p/nt/avl/v0"
)

// The Forge: any hand may forge one encounter a day, built only from fixed
// parts. It joins the deck at once and waits in its band's line. Forged
// cards come up before the deck, oldest first, with the forger's name on
// them. If it kills the hero, the forger is named on the tombstone.

// Proposal is one forged encounter and what became of it.
type Proposal struct {
	ID     int
	Day    int64
	Forger address
	Foe    int
	Band   int
	Reward int // 0: gold, n: items[n-1]
	Risk   int
	EncID  int
	Met    int // the round the hero met it, 0 while it waits
}

var (
	proposalSeq int
	forgedToday int
	forgeDay    int64
	waiting     = [][]*Proposal{{}, {}, {}} // per band, oldest first
	forgeLog    = avl.NewTree()             // pad(proposal id) -> *Proposal
)

// Forge builds an encounter from parts: foe (0-11), band (0 shallows,
// 1 deeps, 2 abyss), reward (0 gold, 1-12 an item) and risk (0 low,
// 1 medium, 2 high). It joins the deck and waits at the back of its
// band's line. One per hand per day, 20 per day in all.
func Forge(cur realm, foe, band, reward, risk int) {
	caller := guardPlayer(cur)
	now := time.Now().Unix()
	catchUp(now)
	validateParts(foe, band, reward, risk)
	h := touch(caller)
	if h.LastForge == curDay+1 {
		panic("orgen: you already forged today; come back tomorrow")
	}
	if forgeDay != curDay {
		forgeDay = curDay
		forgedToday = 0
	}
	if forgedToday >= ForgeCapPerDay {
		panic("orgen: the forge is full today (20 encounters); come back tomorrow")
	}
	proposalSeq++
	p := &Proposal{
		ID: proposalSeq, Day: curDay, Forger: caller,
		Foe: foe, Band: band, Reward: reward, Risk: risk,
	}
	p.EncID = addEncounter(buildForged(foe, band, reward, risk, caller, p.ID))
	waiting[band] = append(waiting[band], p)
	forgeLog.Set(pad(p.ID), p)
	forgedToday++
	h.LastForge = curDay + 1
	h.Forged++
	forgeProposals++
	chain.Emit("Forged",
		"proposal", strconv.Itoa(p.ID),
		"encounter", strconv.Itoa(p.EncID),
		"band", strconv.Itoa(band),
		"forger", caller.String(),
	)
}

// nextForged takes the oldest forged encounter waiting in band, if any, and
// marks it met in the round about to open.
func nextForged(band int) (int, bool) {
	line := waiting[band]
	if len(line) == 0 {
		return 0, false
	}
	p := line[0]
	waiting[band] = line[1:]
	p.Met = roundID
	forgedMet++
	if h := getHand(p.Forger); h != nil {
		h.ForgeMet++
	}
	chain.Emit("ForgedMet", "proposal", strconv.Itoa(p.ID), "round", strconv.Itoa(roundID))
	return p.EncID, true
}

func validateParts(foe, band, reward, risk int) {
	if foe < 0 || foe >= len(foes) {
		panic("orgen: foe must be between 0 and " + strconv.Itoa(len(foes)-1))
	}
	if band < 0 || band > 2 {
		panic("orgen: band must be 0 (shallows), 1 (deeps) or 2 (abyss)")
	}
	if reward < 0 || reward > len(items) {
		panic("orgen: reward must be 0 (gold) or an item between 1 and " + strconv.Itoa(len(items)))
	}
	if risk < 0 || risk > 2 {
		panic("orgen: risk must be 0 (low), 1 (medium) or 2 (high)")
	}
}

var riskVerbs = []string{"Dozes Ahead", "Bars the Way", "Hunts the Hero"}

// buildForged turns parts into a balanced encounter. Difficulty, damage and
// reward all come from this one formula, so no forged card can break the
// game.
func buildForged(foe, band, reward, risk int, forger address, proposal int) Encounter {
	f := foes[foe]
	dc := 6 + 2*risk + 2*band // 6..14 on 2d6
	dmg := clamp(f.Damage+risk+band, 1, 10)
	win := Effect{Depth: 1}
	rewardText := ""
	if reward == 0 {
		win.Gold = 2 * (risk + 1) * (band + 1)
		rewardText = "+" + strconv.Itoa(win.Gold) + " gold"
	} else {
		win.Item = reward
		rewardText = "the " + items[reward-1].Name
	}
	return Encounter{
		Title:   "A " + f.Name + " " + riskVerbs[risk],
		Text:    f.Lair,
		Band:    band,
		Forger:  forger,
		ForgeID: proposal,
		Choices: []Choice{
			check("Fight the "+f.Name, KindFight, "2d6", dc, win,
				"The "+f.Name+" falls. The hero takes "+rewardText+".",
				Effect{HP: -dmg}, "The "+f.Name+" wins this one."),
			check("Sneak past", KindSneak, "2d6", dc-1, Effect{Depth: 1},
				"Past it, quiet as a held breath.",
				Effect{HP: -((dmg + 1) / 2), Depth: 1}, "Past it, but not unseen."),
			auto("Turn back", Effect{Depth: -1}, "Up a floor. Some fights can wait."),
		},
	}
}
