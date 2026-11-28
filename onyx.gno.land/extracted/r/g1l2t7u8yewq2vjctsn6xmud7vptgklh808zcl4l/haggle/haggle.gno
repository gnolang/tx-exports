// Package haggle is an on-chain haggling market.
//
// A seller lists an item with a secret-ish floor price. A buyer locks
// their ceiling price in escrow. Two simple agents (one per side) then
// trade offers round by round, never going past the limits their humans
// set. If they meet, the seller is paid and the buyer gets the change.
// If not, the buyer gets everything back. Every round is logged, and the
// log is fingerprinted with sha256 so anyone can check it later.
package haggle

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"
)

const (
	denom     = "ugnot"
	maxRounds = 10
)

type Status string

const (
	Open      Status = "open"
	Sold      Status = "sold"
	Cancelled Status = "cancelled"
)

type Listing struct {
	ID         int
	Item       string
	Seller     address
	Floor      int64 // lowest price the seller accepts
	OpeningAsk int64 // seller agent's first ask
	AskStep    int64 // how much the seller agent drops each round
	Status     Status
	Talks      []*Talk
}

type Talk struct {
	Buyer      address
	Ceiling    int64 // highest price the buyer pays (locked in escrow)
	OpeningBid int64
	BidStep    int64
	Rounds     []string
	Deal       bool
	Price      int64
	LogHash    string
	Height     int64
}

var listings []*Listing

// ListItem puts an item up for haggling. Prices are in ugnot
// (1 GNOT = 1,000,000 ugnot). Returns the listing ID.
func ListItem(cur realm, item string, floor, openingAsk, askStep int64) int {
	item = strings.TrimSpace(item)
	if item == "" || len(item) > 80 {
		panic("item name must be 1-80 characters")
	}
	if floor <= 0 || askStep <= 0 {
		panic("floor and askStep must be positive")
	}
	if openingAsk < floor {
		panic("openingAsk must be at least the floor")
	}
	l := &Listing{
		ID:         len(listings) + 1,
		Item:       item,
		Seller:     cur.Previous().Address(),
		Floor:      floor,
		OpeningAsk: openingAsk,
		AskStep:    askStep,
		Status:     Open,
	}
	listings = append(listings, l)
	chain.Emit("Listed", "id", strconv.Itoa(l.ID), "item", item)
	return l.ID
}

// Haggle sends your buyer agent to negotiate for a listing.
// Send your ceiling price with the call (-send "<ceiling>ugnot").
// The agents negotiate right away; you get your change or a full refund.
func Haggle(cur realm, id int, openingBid, bidStep int64) string {
	if !cur.Previous().IsUserCall() {
		panic("call this directly with gnokey maketx call")
	}
	l := mustGet(id)
	if l.Status != Open {
		panic("listing is not open")
	}
	buyer := cur.Previous().Address()
	if buyer == l.Seller {
		panic("you can't haggle with yourself")
	}
	ceiling := unsafe.OriginSend().AmountOf(denom)
	if ceiling <= 0 {
		panic("send your ceiling price in ugnot with -send")
	}
	if openingBid <= 0 || bidStep <= 0 || openingBid > ceiling {
		panic("openingBid and bidStep must be positive, openingBid <= ceiling")
	}

	t := &Talk{
		Buyer:      buyer,
		Ceiling:    ceiling,
		OpeningBid: openingBid,
		BidStep:    bidStep,
		Height:     runtime.ChainHeight(),
	}
	negotiate(l, t)
	l.Talks = append(l.Talks, t)

	bnk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	me := cur.Address()
	if t.Deal {
		l.Status = Sold
		bnk.SendCoins(me, l.Seller, coins(t.Price))
		if change := ceiling - t.Price; change > 0 {
			bnk.SendCoins(me, buyer, coins(change))
		}
		chain.Emit("Deal", "id", strconv.Itoa(id), "price", fmtInt(t.Price), "hash", t.LogHash)
		return "deal at " + fmtInt(t.Price) + " ugnot, log hash " + t.LogHash
	}
	bnk.SendCoins(me, buyer, coins(ceiling))
	chain.Emit("NoDeal", "id", strconv.Itoa(id), "hash", t.LogHash)
	return "no deal, full refund, log hash " + t.LogHash
}

// Cancel lets the seller take an open listing down.
func Cancel(cur realm, id int) {
	l := mustGet(id)
	if cur.Previous().Address() != l.Seller {
		panic("only the seller can cancel")
	}
	if l.Status != Open {
		panic("listing is not open")
	}
	l.Status = Cancelled
}

// negotiate runs the two agents. Each round the seller agent asks and
// the buyer agent bids, each conceding one step but never past its
// human's limit. They settle at the midpoint once the bid meets the ask.
func negotiate(l *Listing, t *Talk) {
	for r := 0; r < maxRounds; r++ {
		ask := l.OpeningAsk - int64(r)*l.AskStep
		if ask < l.Floor {
			ask = l.Floor
		}
		bid := t.OpeningBid + int64(r)*t.BidStep
		if bid > t.Ceiling {
			bid = t.Ceiling
		}
		line := "round " + strconv.Itoa(r+1) + ": ask " + fmtInt(ask) + ", bid " + fmtInt(bid)
		if bid >= ask {
			t.Deal = true
			t.Price = (ask + bid) / 2
			line += " -> deal at " + fmtInt(t.Price)
			t.Rounds = append(t.Rounds, line)
			break
		}
		t.Rounds = append(t.Rounds, line)
	}
	if !t.Deal {
		t.Rounds = append(t.Rounds, "no deal after "+strconv.Itoa(maxRounds)+" rounds")
	}
	t.LogHash = hashLog(l.ID, t)
}

func hashLog(id int, t *Talk) string {
	data := "listing " + strconv.Itoa(id) + "|buyer " + t.Buyer.String() + "|" + strings.Join(t.Rounds, "|")
	sum := sha256.Sum256([]byte(data))
	return hex.EncodeToString(sum[:])
}

// VerifyLog recomputes the hash of a negotiation so anyone can check it.
func VerifyLog(id, talk int) bool {
	l := mustGet(id)
	if talk < 1 || talk > len(l.Talks) {
		panic("no such negotiation")
	}
	t := l.Talks[talk-1]
	return hashLog(id, t) == t.LogHash
}

func mustGet(id int) *Listing {
	if id < 1 || id > len(listings) {
		panic("no listing with that ID")
	}
	return listings[id-1]
}

func coins(n int64) chain.Coins { return chain.NewCoins(chain.NewCoin(denom, n)) }

func fmtInt(n int64) string { return strconv.FormatInt(n, 10) }

// Render shows the market in gnoweb. Path "" lists everything,
// a number like "1" shows one listing with its negotiation logs.
func Render(path string) string {
	if path == "" {
		if len(listings) == 0 {
			return "# Haggle\n\nNo listings yet. Be the first: call ListItem.\n"
		}
		out := "# Haggle\n\nAgents haggle, the chain keeps score.\n\n| ID | Item | Status | Opening ask | Talks |\n|---|---|---|---|---|\n"
		for _, l := range listings {
			out += "| [" + strconv.Itoa(l.ID) + "](:" + strconv.Itoa(l.ID) + ") | " + l.Item + " | " + string(l.Status) + " | " + fmtInt(l.OpeningAsk) + " | " + strconv.Itoa(len(l.Talks)) + " |\n"
		}
		return out
	}
	id, err := strconv.Atoi(path)
	if err != nil || id < 1 || id > len(listings) {
		return "Listing not found."
	}
	l := listings[id-1]
	out := "# " + l.Item + "\n\nListing " + strconv.Itoa(l.ID) + " by " + l.Seller.String() + "\n\nStatus: **" + string(l.Status) + "**, opening ask " + fmtInt(l.OpeningAsk) + " ugnot\n"
	for i, t := range l.Talks {
		out += "\n## Negotiation " + strconv.Itoa(i+1) + "\n\nBuyer " + t.Buyer.String() + " at block " + fmtInt(t.Height) + "\n\n"
		for _, r := range t.Rounds {
			out += "- " + r + "\n"
		}
		if t.Deal {
			out += "\nResult: deal at **" + fmtInt(t.Price) + " ugnot**\n"
		} else {
			out += "\nResult: no deal, buyer refunded\n"
		}
		out += "\nLog hash: `" + t.LogHash + "`\n"
	}
	return out
}
