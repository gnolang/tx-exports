package orgen

import (
	"chain"
	"strconv"
	"time"

	dice "gno.land/p/g1xs8g4c2fv0k5ypkhukx6k5fqs82akgp7v7pacv/dice/v0"
	"gno.land/p/g1xs8g4c2fv0k5ypkhukx6k5fqs82akgp7v7pacv/roundvote/v0"
	"gno.land/p/nt/avl/v0"
)

// The Forge: any hand may propose one encounter a day, built only from fixed
// parts. Tomorrow the Lantern House votes on today's proposals; the winner joins
// the deck with its forger's name on it.

// Proposal is one forged encounter waiting for a vote.
type Proposal struct {
	ID     int
	Day    int64
	Forger address
	Foe    int
	Band   int
	Reward int // 0: gold, n: items[n-1]
	Risk   int
	Votes  int
	Won    bool
	EncID  int
}

var (
	proposalSeq int
	pool        = []*Proposal{} // today's proposals
	poolDay     int64
	ballot      *roundvote.Round // tomorrow's vote on a past pool
	ballotProps = []*Proposal{}
	ballotDay   int64
	forgeLog    = avl.NewTree() // pad(proposal id) -> *Proposal
)

// Forge proposes an encounter from parts: foe (0-11), band (0 shallows,
// 1 deeps, 2 abyss), reward (0 gold, 1-12 an item) and risk (0 low,
// 1 medium, 2 high). One proposal per hand per day, 20 per day in all.
func Forge(cur realm, foe, band, reward, risk int) {
	caller := guardPlayer(cur)
	now := time.Now().Unix()
	catchUp(now)
	validateParts(foe, band, reward, risk)
	h := touch(caller)
	if h.LastForge == curDay+1 {
		panic("orgen: you already forged today; come back tomorrow")
	}
	if poolDay != curDay {
		pool = []*Proposal{}
		poolDay = curDay
	}
	if len(pool) >= ForgeCapPerDay {
		panic("orgen: the forge is full today (20 proposals); come back tomorrow")
	}
	proposalSeq++
	p := &Proposal{
		ID: proposalSeq, Day: curDay, Forger: caller,
		Foe: foe, Band: band, Reward: reward, Risk: risk,
	}
	pool = append(pool, p)
	forgeLog.Set(pad(p.ID), p)
	h.LastForge = curDay + 1
	h.Forged++
	forgeProposals++
	chain.Emit("Forged", "proposal", strconv.Itoa(p.ID), "forger", caller.String())
}

// ForgeVote votes for one of the proposals on today's forge ballot.
func ForgeVote(cur realm, proposal int) {
	caller := guardPlayer(cur)
	now := time.Now().Unix()
	catchUp(now)
	if ballot == nil || !ballot.Open(now) {
		panic("orgen: there is no forge vote open right now")
	}
	idx := -1
	for i, p := range ballotProps {
		if p.ID == proposal {
			idx = i
			break
		}
	}
	if idx < 0 {
		panic("orgen: proposal " + strconv.Itoa(proposal) + " is not on today's ballot")
	}
	if err := ballot.Vote(caller, idx, now); err != nil {
		if err == roundvote.ErrAlreadyVoted {
			panic("orgen: you already voted in today's forge")
		}
		panic("orgen: " + err.Error())
	}
	ballotProps[idx].Votes++
	h := touch(caller)
	h.ForgeVotes++
	chain.Emit("ForgeVoted", "proposal", strconv.Itoa(proposal), "voter", caller.String())
}

// rollForge runs at the start of a new day: it closes yesterday's ballot,
// adds the winner to the deck, and puts the last pool up for a vote.
func rollForge(now int64, today int64) {
	if ballot != nil && ballot.Expired(now) {
		pick := 0
		leaders := ballot.Leaders()
		if len(leaders) > 1 {
			s := seedFor("forge", "day:"+strconv.FormatInt(ballotDay, 10), "ballots:"+ballot.Digest())
			pick = dice.Die(s, 0, len(leaders)) - 1
		}
		if err := ballot.Close(now, pick); err != nil {
			panic("orgen: " + err.Error())
		}
		if w := ballot.Winner(); w >= 0 {
			p := ballotProps[w]
			e := buildForged(p.Foe, p.Band, p.Reward, p.Risk, p.Forger, p.ID)
			p.EncID = addEncounter(e)
			p.Won = true
			forgedInDeck++
			if h := getHand(p.Forger); h != nil {
				h.ForgeWins++
			}
			chain.Emit("ForgeWon", "proposal", strconv.Itoa(p.ID), "encounter", strconv.Itoa(p.EncID))
		}
		ballot = nil
		ballotProps = []*Proposal{}
	}
	if ballot == nil && len(pool) > 0 && poolDay < today {
		start := today * secondsPerDay
		ballot = roundvote.MustNew(len(pool), start, start+secondsPerDay)
		ballotProps = pool
		ballotDay = today
		pool = []*Proposal{}
		poolDay = today
	}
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
