package bounties

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
)

type Submission struct {
	Hunter address
	Link   string
}

type Bounty struct {
	ID          int
	Poster      address
	Title       string
	Description string
	Reward      chain.Coins
	Subs        []Submission
	Winner      address
	Closed      bool
}

var bounties []*Bounty

// CreateBounty posts a task. Send GNOT with the call: it is held as the reward.
func CreateBounty(cur realm, title, description string) int {
	if strings.TrimSpace(title) == "" {
		panic("title is required")
	}
	reward := unsafe.OriginSend()
	if len(reward) == 0 {
		panic("send GNOT with the call as the reward")
	}
	b := &Bounty{
		ID:          len(bounties),
		Poster:      cur.Previous().Address(),
		Title:       title,
		Description: description,
		Reward:      reward,
	}
	bounties = append(bounties, b)
	return b.ID
}

// Submit adds your work (a link to a repo, doc or demo) to an open bounty.
func Submit(cur realm, id int, link string) {
	b := mustOpen(id)
	if strings.TrimSpace(link) == "" {
		panic("link is required")
	}
	hunter := cur.Previous().Address()
	if hunter == b.Poster {
		panic("you can't submit to your own bounty")
	}
	b.Subs = append(b.Subs, Submission{Hunter: hunter, Link: link})
}

// PickWinner pays the reward to the chosen submission. Poster only.
func PickWinner(cur realm, id int, subIndex int) {
	b := mustOpen(id)
	mustBePoster(cur, b)
	if subIndex < 0 || subIndex >= len(b.Subs) {
		panic("no such submission")
	}
	b.Winner = b.Subs[subIndex].Hunter
	b.Closed = true
	pay(cur, b.Winner, b.Reward)
}

// Cancel closes a bounty with no winner and refunds the poster.
func Cancel(cur realm, id int) {
	b := mustOpen(id)
	mustBePoster(cur, b)
	b.Closed = true
	pay(cur, b.Poster, b.Reward)
}

// payFn is the payout hook. Tests stub it to record payouts without
// moving real coins. It is nil on-chain, where pay() sends via the banker.
var payFn func(to address, coins chain.Coins)

func pay(cur realm, to address, coins chain.Coins) {
	if payFn != nil {
		payFn(to, coins)
		return
	}
	bnk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	bnk.SendCoins(cur.Address(), to, coins)
}

func mustOpen(id int) *Bounty {
	if id < 0 || id >= len(bounties) {
		panic("bounty not found")
	}
	b := bounties[id]
	if b.Closed {
		panic("bounty is closed")
	}
	return b
}

func mustBePoster(cur realm, b *Bounty) {
	if cur.Previous().Address() != b.Poster {
		panic("only the poster can do that")
	}
}

// Render shows the board as a page: "" lists all bounties, "3" shows bounty 3.
func Render(path string) string {
	if path == "" {
		if len(bounties) == 0 {
			return "# Bounty Board\n\nNo bounties yet. Call CreateBounty to post one."
		}
		out := "# Bounty Board\n\n"
		for i := len(bounties) - 1; i >= 0; i-- {
			b := bounties[i]
			status := "Open"
			if b.Closed {
				status = "Closed"
			}
			out += "- [#" + strconv.Itoa(b.ID) + " " + b.Title + "](:" + strconv.Itoa(b.ID) + ")" +
				" · " + b.Reward.String() + " · " + status +
				" · " + strconv.Itoa(len(b.Subs)) + " submissions\n"
		}
		return out
	}

	id, err := strconv.Atoi(path)
	if err != nil || id < 0 || id >= len(bounties) {
		return "# Not found"
	}
	b := bounties[id]
	out := "# " + b.Title + "\n\n" + b.Description + "\n\n"
	out += "**Reward:** " + b.Reward.String() + "\n\n"
	out += "**Posted by:** " + b.Poster.String() + "\n\n"
	if b.Winner != "" {
		out += "**Winner:** " + b.Winner.String() + "\n\n"
	}
	out += "## Submissions\n\n"
	if len(b.Subs) == 0 {
		out += "None yet.\n"
	}
	for i, s := range b.Subs {
		out += strconv.Itoa(i) + ". " + s.Link + " by " + s.Hunter.String() + "\n"
	}
	return out
}
