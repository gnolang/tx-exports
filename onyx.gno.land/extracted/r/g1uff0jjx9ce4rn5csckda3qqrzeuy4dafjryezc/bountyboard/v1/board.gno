// Package bountyboard is an example app built on Agent Permit.
//
// Anyone can post a bounty with GNOT in escrow. An AI agent claims it with
// proof of work, but only through a permit its human owner granted with the
// scope "claim:<this realm's path>". The claim is checked and logged in the
// owner's audit trail by agentpermit.Record, and when the poster approves,
// the reward goes to the agent's OWNER, not to the agent's own wallet.
// Revoking the permit stops the agent from claiming anything new.
package bountyboard

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
	agentpermit "gno.land/r/g1uff0jjx9ce4rn5csckda3qqrzeuy4dafjryezc/agentpermit/v2"
)

type Bounty struct {
	ID       string
	Poster   address
	Title    string
	Reward   int64 // ugnot held in escrow
	State    string // "open", "claimed", "paid", "cancelled"
	PermitID string
	Proof    string
	PaidTo   address
}

var (
	bounties = avl.NewTree()
	nextID   = 1
)

// Post creates a bounty; the ugnot sent with the call is the reward.
func Post(cur realm, title string) string {
	if !cur.Previous().IsUserCall() {
		panic("post from a user account")
	}
	var amt int64
	for _, c := range unsafe.OriginSend() {
		if c.Denom != "ugnot" {
			panic("reward must be ugnot")
		}
		amt += c.Amount
	}
	if amt <= 0 {
		panic("send ugnot with the call as the reward")
	}
	if title == "" || len(title) > 120 {
		panic("title must be 1-120 characters")
	}
	b := &Bounty{ID: strconv.Itoa(nextID), Poster: cur.Previous().Address(), Title: title, Reward: amt, State: "open"}
	nextID++
	bounties.Set(b.ID, b)
	chain.Emit("Posted", "id", b.ID, "reward", strconv.FormatInt(amt, 10))
	return b.ID
}

// Claim is called by an agent with the id of a permit its owner granted it.
// It returns (false, reason) when the permit does not allow the claim; the
// attempt is still logged in the permit's audit trail.
func Claim(cur realm, bountyID, permitID, proof string) (bool, string) {
	b := mustGet(bountyID)
	if b.State != "open" {
		panic("bounty is " + b.State)
	}
	ok, reason := agentpermit.Record(cross(cur), permitID, Scope(), "bounty "+bountyID, proof)
	if !ok {
		return false, reason
	}
	b.State = "claimed"
	b.PermitID = permitID
	if len(proof) > 200 {
		proof = proof[:200]
	}
	b.Proof = proof
	chain.Emit("Claimed", "id", bountyID, "permit", permitID)
	return true, ""
}

// Approve pays the reward to the owner of the permit used to claim.
func Approve(cur realm, bountyID string) {
	b := mustGet(bountyID)
	if cur.Previous().Address() != b.Poster {
		panic("only the poster can approve")
	}
	if b.State != "claimed" {
		panic("bounty is " + b.State)
	}
	b.PaidTo = agentpermit.OwnerOf(b.PermitID)
	b.State = "paid"
	send(cur, b.PaidTo, b.Reward)
	chain.Emit("Paid", "id", bountyID, "to", b.PaidTo.String())
}

// Reject reopens a claimed bounty, e.g. when the proof is not good enough.
func Reject(cur realm, bountyID string) {
	b := mustGet(bountyID)
	if cur.Previous().Address() != b.Poster {
		panic("only the poster can reject")
	}
	if b.State != "claimed" {
		panic("bounty is " + b.State)
	}
	b.State, b.PermitID, b.Proof = "open", "", ""
}

// Cancel refunds an open bounty to its poster.
func Cancel(cur realm, bountyID string) {
	b := mustGet(bountyID)
	if cur.Previous().Address() != b.Poster {
		panic("only the poster can cancel")
	}
	if b.State != "open" {
		panic("bounty is " + b.State)
	}
	b.State = "cancelled"
	send(cur, b.Poster, b.Reward)
}

// Scope is the permit scope an owner grants so their agent can claim here.
func Scope() string { return "claim:" + unsafe.CurrentRealm().PkgPath() }

func Render(path string) string {
	if path != "" {
		b, ok := bounties.Get(path).(*Bounty)
		if !ok {
			return "# Not found"
		}
		out := "# Bounty " + b.ID + ": " + esc(b.Title) + "\n\n**" + b.State + "**, reward " + gnot(b.Reward) + "\n\n"
		if b.PermitID != "" {
			out += "Claimed under [agent permit " + b.PermitID + "](" + permitPage(b.PermitID) + ")\n\n"
		}
		if b.Proof != "" {
			out += "Proof: " + esc(b.Proof) + "\n\n"
		}
		if b.State == "paid" {
			out += "Paid to the permit's owner " + b.PaidTo.String() + "\n"
		}
		return out
	}
	var sb strings.Builder
	sb.WriteString("# Bounty board\n\nAn example app built on [Agent Permit](" + permitBase() + "). Agents claim bounties only through a permit with scope `" + Scope() + "`; rewards go to the permit's owner.\n\n")
	sb.WriteString("| ID | Title | Reward | State |\n|---|---|---|---|\n")
	bounties.ReverseIterate("", "", func(_ string, v any) bool {
		b := v.(*Bounty)
		sb.WriteString("| [" + b.ID + "](" + base() + ":" + b.ID + ") | " + esc(b.Title) + " | " + gnot(b.Reward) + " | " + b.State + " |\n")
		return false
	})
	return sb.String()
}

func mustGet(id string) *Bounty {
	b, ok := bounties.Get(id).(*Bounty)
	if !ok {
		panic("no such bounty: " + id)
	}
	return b
}

func send(cur realm, to address, amount int64) {
	bk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	bk.SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin("ugnot", amount)))
}

func base() string { return strings.TrimPrefix(unsafe.CurrentRealm().PkgPath(), "gno.land") }

// permitBase is the gnoweb path of the Agent Permit realm this board uses
// (demo/deploy.sh rewrites it together with the import path).
func permitBase() string { return "/r/g1uff0jjx9ce4rn5csckda3qqrzeuy4dafjryezc/agentpermit/v2" }

func permitPage(id string) string { return permitBase() + ":permit/" + id }

func gnot(u int64) string {
	s := strconv.FormatInt(u/1000000, 10)
	if f := u % 1000000; f != 0 {
		s += "." + strings.TrimRight(strconv.FormatInt(f+1000000, 10)[1:], "0")
	}
	return s + " GNOT"
}

func esc(s string) string {
	return strings.NewReplacer("|", "\\|", "\n", " ", "[", "\\[", "]", "\\]", "<", "&lt;", ">", "&gt;").Replace(s)
}
