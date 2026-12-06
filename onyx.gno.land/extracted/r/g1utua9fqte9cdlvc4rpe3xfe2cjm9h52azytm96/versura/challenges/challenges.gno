// Package challenges lets a sponsor put extra money behind one project of a Versura round, on a condition:
//
//	"I add <bonus> to this project if it earns at least <minMatch> of matching."
//
// The bonus is locked here when the challenge is created, before the round is finalized. After the round is
// paid out, anyone can settle it. If the project's FINAL match reached the threshold the bonus goes to the
// project's payout address; if not, the whole bonus goes back to the sponsor. Nothing else can move the money.
//
// The condition uses the project's final match, which already reflects any allowlist weights or approvals the
// round used, so it is not a raw head count. It does not prove the backers are distinct people.
// Only ugnot, only direct user calls. It reads the Versura v4 realm and holds only the bonuses it was given.
package challenges

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
	versura "gno.land/r/g1utua9fqte9cdlvc4rpe3xfe2cjm9h52azytm96/versura/v4"
)

const denom = "ugnot"

// MaxPerRound bounds the challenges on one round, so settlement and Render stay cheap.
const MaxPerRound = 20

// Challenge is one conditional bonus.
type Challenge struct {
	ID        int
	RoundID   int
	ProjectID int
	Sponsor   address
	Bonus     uint64 // ugnot locked in this realm
	MinMatch  uint64 // ugnot: the project's final match must reach this
	Settled   bool
	Met       bool   // meaningful once Settled
	Paid      uint64 // ugnot sent out at settlement
}

var (
	all     = avl.NewTree() // padded id -> *Challenge
	byRound = avl.NewTree() // padded round id -> *avl.Tree of padded challenge id -> true
	nextID  = 1
)

func pad(i int) string {
	s := strconv.Itoa(i)
	for len(s) < 8 {
		s = "0" + s
	}
	return s
}

func get(id int) *Challenge {
	v := all.Get(pad(id))
	if v == nil {
		panic("challenges: challenge not found")
	}
	return v.(*Challenge)
}

func sentUgnot() uint64 {
	coins := unsafe.OriginSend()
	if len(coins) == 0 {
		return 0
	}
	if len(coins) != 1 || coins[0].Denom != denom {
		panic("challenges: only ugnot is accepted")
	}
	if coins[0].Amount < 0 {
		panic("challenges: negative amount")
	}
	return uint64(coins[0].Amount)
}

// payoutOf reads the project's payout address from the Versura v4 project page (the LAST marker on the page is
// the real one: the description is printed before it and the donor table after it holds only addresses and numbers).
func payoutOf(roundID, projectID int) address {
	page := versura.Render("round/" + strconv.Itoa(roundID) + "/project/" + strconv.Itoa(projectID))
	const marker = "Payout address: `"
	i := strings.LastIndex(page, marker)
	if i < 0 {
		panic("challenges: could not read the project's payout address")
	}
	rest := page[i+len(marker):]
	j := strings.Index(rest, "`")
	if j < 0 {
		panic("challenges: could not read the project's payout address")
	}
	a := address(rest[:j])
	if !a.IsValid() {
		panic("challenges: could not read the project's payout address")
	}
	return a
}

// CreateChallenge locks the attached ugnot as a bonus for one project, payable if the project's final match is at
// least minMatch (ugnot). The round must not be finalized yet and the project must exist. There is no way to cancel:
// the bonus goes to the project or comes back to the sponsor at settlement.
func CreateChallenge(cur realm, roundID, projectID int, minMatch uint64) int {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("challenges: only user calls (maketx call) are accepted")
	}
	bonus := sentUgnot()
	if bonus == 0 {
		panic("challenges: send the bonus in ugnot")
	}
	if minMatch == 0 {
		panic("challenges: minMatch must be above 0")
	}
	status, _, _, _, _, projects := versura.RoundInfo(roundID)
	if status != "Open" {
		panic("challenges: the round is already finalized")
	}
	if projectID < 1 || projectID > projects {
		panic("challenges: project not found")
	}
	payoutOf(roundID, projectID) // fails now if the payout address cannot be read, not at settlement
	rk := pad(roundID)
	var set *avl.Tree
	if v := byRound.Get(rk); v != nil {
		set = v.(*avl.Tree)
	} else {
		set = avl.NewTree()
		byRound.Set(rk, set)
	}
	if set.Size() >= MaxPerRound {
		panic("challenges: too many challenges on this round")
	}
	id := nextID
	nextID++
	c := &Challenge{ID: id, RoundID: roundID, ProjectID: projectID, Sponsor: prev.Address(), Bonus: bonus, MinMatch: minMatch}
	all.Set(pad(id), c)
	set.Set(pad(id), true)
	chain.Emit("ChallengeCreated", "challenge", strconv.Itoa(id), "round", strconv.Itoa(roundID),
		"project", strconv.Itoa(projectID), "bonus", strconv.FormatUint(bonus, 10), "minMatch", strconv.FormatUint(minMatch, 10))
	return id
}

// Settle pays out or refunds a challenge once its round has been paid out. Anyone can call it. If the project's
// final match reached minMatch the bonus goes to the project's payout address, otherwise back to the sponsor.
func Settle(cur realm, id int) {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("challenges: only user calls (maketx call) are accepted")
	}
	c := get(id)
	if c.Settled {
		panic("challenges: already settled")
	}
	status, _, _, _, _, _ := versura.RoundInfo(c.RoundID)
	if status != "Distributed" {
		panic("challenges: the round has not been paid out yet")
	}
	_, _, _, match := versura.ProjectInfo(c.RoundID, c.ProjectID)
	met := match >= c.MinMatch
	to := c.Sponsor
	if met {
		to = payoutOf(c.RoundID, c.ProjectID)
	}
	// effects first, then the bank send
	c.Settled = true
	c.Met = met
	c.Paid = c.Bonus
	chain.Emit("ChallengeSettled", "challenge", strconv.Itoa(id), "met", strconv.FormatBool(met), "to", to.String())
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.Coins{chain.NewCoin(denom, int64(c.Bonus))})
}

// ChallengeInfo is a read-only summary of one challenge.
func ChallengeInfo(id int) (roundID, projectID int, sponsor address, bonus, minMatch uint64, settled, met bool) {
	c := get(id)
	return c.RoundID, c.ProjectID, c.Sponsor, c.Bonus, c.MinMatch, c.Settled, c.Met
}

// ChallengeCount returns how many challenges exist.
func ChallengeCount() int { return nextID - 1 }

// ChallengesJSON lists a round's challenges as JSON (amounts in ugnot).
func ChallengesJSON(roundID int) string {
	b := "["
	first := true
	if v := byRound.Get(pad(roundID)); v != nil {
		v.(*avl.Tree).Iterate("", "", func(k string, _ any) bool {
			id, _ := strconv.Atoi(strings.TrimLeft(k, "0"))
			c := get(id)
			if !first {
				b += ","
			}
			first = false
			b += "{\"id\":" + strconv.Itoa(c.ID) + ",\"project\":" + strconv.Itoa(c.ProjectID) + ",\"sponsor\":" + strconv.Quote(c.Sponsor.String()) +
				",\"bonus\":" + strconv.FormatUint(c.Bonus, 10) + ",\"minMatch\":" + strconv.FormatUint(c.MinMatch, 10) +
				",\"settled\":" + strconv.FormatBool(c.Settled) + ",\"met\":" + strconv.FormatBool(c.Met) + "}"
			return false
		})
	}
	return b + "]"
}

func gnot(u uint64) string {
	whole, frac := u/1_000_000, u%1_000_000
	s := strconv.FormatUint(whole, 10)
	if frac == 0 {
		return s + " GNOT"
	}
	f := strconv.FormatUint(frac, 10)
	for len(f) < 6 {
		f = "0" + f
	}
	return s + "." + strings.TrimRight(f, "0") + " GNOT"
}

// Render serves markdown: "" explains the realm, "round/<id>" lists a round's challenges.
func Render(path string) string {
	parts := strings.Split(strings.Trim(path, "/"), "/")
	if len(parts) == 2 && parts[0] == "round" {
		r, err := strconv.Atoi(parts[1])
		if err != nil {
			return "# Not found\n"
		}
		out := "# Sponsor challenges\n\nRound " + strconv.Itoa(r) + ".\n\n"
		n := 0
		if v := byRound.Get(pad(r)); v != nil {
			v.(*avl.Tree).Iterate("", "", func(k string, _ any) bool {
				id, _ := strconv.Atoi(strings.TrimLeft(k, "0"))
				c := get(id)
				state := "open"
				if c.Settled {
					state = "refunded to the sponsor"
					if c.Met {
						state = "paid to the project"
					}
				}
				out += "- Project " + strconv.Itoa(c.ProjectID) + ": **" + gnot(c.Bonus) + "** if its final match reaches " + gnot(c.MinMatch) + " (" + state + ")\n"
				n++
				return false
			})
		}
		if n == 0 {
			out += "No challenges on this round.\n"
		}
		return out
	}
	return "# Versura sponsor challenges\n\nA sponsor locks a bonus behind one project of an open round: the bonus is paid to the project if its final match reaches a threshold, " +
		"and otherwise comes back to the sponsor. Anyone can settle after the round is paid out. The condition uses the weighted match, not a raw head count.\n"
}

