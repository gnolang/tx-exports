// Package bountypot is a coin escrow for bounty style quests.
//
// A poster opens a pot with a title, a per finding reward and a deadline, and
// escrows ugnot in the realm. Anyone may submit a finding by publishing a hash
// of the write-up plus a URI where it can be read. The poster accepts findings
// one at a time and the realm pays the hunter from the escrow. Whatever is left
// when the poster closes the pot goes back to the poster.
//
// The realm never holds a pot's coins in a way that mixes pots: the escrow is
// tracked per pot in Budget, and every payout is checked against it, so a pot
// can never spend another pot's money.
package questpot

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"time"

	"gno.land/p/nt/ufmt/v0"
)

type Status int

const (
	StatusOpen Status = iota
	StatusClosed
)

// Finding is one submission against a pot. Hash is the sha256 of the report
// body as published, so the poster can check the file was not swapped after the
// fact. Accepted findings are paid exactly once.
type Finding struct {
	Hunter   address
	Uri      string
	Hash     string
	Accepted bool
}

// Pot is one escrowed bounty.
type Pot struct {
	ID       int
	Poster   address
	Title    string
	Reward   int64 // ugnot paid per accepted finding
	Budget   int64 // ugnot still escrowed for this pot
	Paid     int64 // ugnot already paid out
	Deadline int64 // unix seconds, no new findings after this
	Status   Status
	Findings []*Finding
}

func require(cond bool, msg string) {
	if !cond {
		panic(msg)
	}
}

var (
	pots   = []*Pot{}
	nextID = 1
)

// Open creates a pot and escrows the coins sent with the transaction.
//
// Only a direct user call is accepted. unsafe.OriginSend describes a real
// receipt at this realm only when the caller is an EOA; an intermediate realm
// can attach coins to the transaction and spend the envelope elsewhere, which
// would leave this realm crediting a payment it never received.
func Open(cur realm, title string, reward int64, deadline int64) int {
	if !cur.Previous().IsUserCall() {
		panic("only user-call (maketx call) accepted")
	}
	require(title != "", "title required")
	require(reward > 0, "reward must be positive")

	sent := unsafe.OriginSend()
	require(len(sent) == 1, "send exactly one coin type")
	require(sent[0].Denom == "ugnot", "escrow must be ugnot")
	budget := sent[0].Amount
	require(budget > 0, "escrow must be positive")
	require(reward <= budget, "reward larger than escrow")
	require(deadline > time.Now().Unix(), "deadline must be in the future")

	p := &Pot{
		ID:       nextID,
		Poster:   cur.Previous().Address(),
		Title:    title,
		Reward:   reward,
		Budget:   budget,
		Deadline: deadline,
		Status:   StatusOpen,
	}
	pots = append(pots, p)
	nextID++
	return p.ID
}

// Submit records a finding against an open pot. Anyone may submit, and the same
// hunter may submit more than once, but a finding can only be paid once.
func Submit(cur realm, id int, uri string, hash string) int {
	p := mustPot(id)
	require(p.Status == StatusOpen, "pot is closed")
	require(time.Now().Unix() < p.Deadline, "deadline has passed")
	require(uri != "", "uri required")
	require(hash != "", "hash required")

	p.Findings = append(p.Findings, &Finding{
		Hunter: cur.Previous().Address(),
		Uri:    uri,
		Hash:   hash,
	})
	return len(p.Findings) - 1
}

// Accept pays the hunter of finding index from the pot's escrow. Only the
// poster can accept, and only while the pot is open.
func Accept(cur realm, id int, index int) {
	p := mustPot(id)
	require(cur.Previous().Address() == p.Poster, "only the poster can accept")
	require(p.Status == StatusOpen, "pot is closed")
	require(index >= 0 && index < len(p.Findings), "no such finding")

	f := p.Findings[index]
	require(!f.Accepted, "finding already paid")
	require(p.Budget >= p.Reward, "escrow cannot cover the reward")

	f.Accepted = true
	p.Budget -= p.Reward
	p.Paid += p.Reward
	pay(cur, f.Hunter, p.Reward)
}

// Close ends the pot and returns whatever is left in the escrow to the poster.
// It can be called at any time by the poster; the deadline only stops new
// findings from arriving, it does not force the pot open.
func Close(cur realm, id int) {
	p := mustPot(id)
	require(cur.Previous().Address() == p.Poster, "only the poster can close")
	require(p.Status == StatusOpen, "pot is already closed")

	p.Status = StatusClosed
	remainder := p.Budget
	p.Budget = 0
	pay(cur, p.Poster, remainder)
}

// PotsCount returns how many pots have been opened.
func PotsCount() int { return len(pots) }

// FindingsCount returns how many findings a pot has received.
func FindingsCount(id int) int { return len(mustPot(id).Findings) }

// GetBudget returns the ugnot still escrowed for a pot.
func GetBudget(id int) int64 { return mustPot(id).Budget }

// GetPaid returns the ugnot already paid out of a pot.
func GetPaid(id int) int64 { return mustPot(id).Paid }

// IsAccepted reports whether a finding has been paid.
func IsAccepted(id int, index int) bool {
	p := mustPot(id)
	require(index >= 0 && index < len(p.Findings), "no such finding")
	return p.Findings[index].Accepted
}

// GetHunter returns the hunter of a finding.
func GetHunter(id int, index int) address {
	p := mustPot(id)
	require(index >= 0 && index < len(p.Findings), "no such finding")
	return p.Findings[index].Hunter
}

func pay(cur realm, to address, amount int64) {
	if amount == 0 {
		return
	}
	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	banker_.SendCoins(cur.Address(), to, chain.Coins{{Denom: "ugnot", Amount: amount}})
}

func mustPot(id int) *Pot {
	for _, p := range pots {
		if p.ID == id {
			return p
		}
	}
	panic("pot not found")
}

func statusStr(s Status) string {
	if s == StatusOpen {
		return "open"
	}
	return "closed"
}

// Render lists the pots, or one pot and its findings when a pot id is given.
func Render(path string) string {
	if path == "" {
		out := "# Bounty pots\n\n"
		out += "Escrowed bounties on Gno.land. Open a pot with `Open`, submit a finding with `Submit`.\n\n"
		for _, p := range pots {
			out += ufmt.Sprintf("- pot %d: %s, %d ugnot per finding, %d ugnot escrowed, %s\n",
				p.ID, p.Title, p.Reward, p.Budget, statusStr(p.Status))
		}
		if len(pots) == 0 {
			out += "No pots yet.\n"
		}
		return out
	}

	id, err := strconv.Atoi(path)
	if err != nil {
		return "bad pot id\n"
	}
	p := mustPot(id)

	out := ufmt.Sprintf("# Pot %d: %s\n\n", p.ID, p.Title)
	out += ufmt.Sprintf("- poster: %s\n", p.Poster.String())
	out += ufmt.Sprintf("- reward: %d ugnot per accepted finding\n", p.Reward)
	out += ufmt.Sprintf("- escrow left: %d ugnot\n", p.Budget)
	out += ufmt.Sprintf("- paid out: %d ugnot\n", p.Paid)
	out += ufmt.Sprintf("- deadline: %s\n", time.Unix(p.Deadline, 0).UTC().Format(time.RFC3339))
	out += ufmt.Sprintf("- status: %s\n\n", statusStr(p.Status))
	out += ufmt.Sprintf("## Findings (%d)\n\n", len(p.Findings))
	for i, f := range p.Findings {
		state := "pending"
		if f.Accepted {
			state = "paid"
		}
		out += ufmt.Sprintf("%d. %s by %s, %s, hash %s\n", i, state, f.Hunter.String(), f.Uri, f.Hash)
	}
	return out
}
