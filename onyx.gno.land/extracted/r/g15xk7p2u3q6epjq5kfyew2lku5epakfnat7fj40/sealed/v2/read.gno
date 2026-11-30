package sealed

import (
	"strconv"
	"strings"

	"gno.land/r/nt/grc20reg/v0"
)

// Read functions for frontends and verifiers (v2). All return JSON.
//
// Number encoding: ids, counts and Unix timestamps are JSON numbers. Token
// amounts and ugnot amounts are JSON strings of plain base-10 digits
// ("2400000"), because they are int64 and JavaScript numbers lose precision
// above 2^53. No formatting, no separators.
//
// Unrevealed bids never expose more than their commitment and deposit, which
// are public on chain anyway.

const maxPage = 50

// AuctionCount returns how many auctions exist. Ids run from 1 to AuctionCount().
func AuctionCount() int { return auctions.Size() }

// GetAuction returns one auction as a JSON object (see auctionJSON).
func GetAuction(id uint64) string {
	return auctionJSON(mustGetAuction(id), nowUnix())
}

// GetAuctions returns a page of auctions, newest first:
// {"total":N,"offset":O,"auctions":[...]}. limit is capped at 50.
func GetAuctions(offset, limit int) string {
	offset, limit = page(offset, limit)
	now := nowUnix()
	items := []string{}
	auctions.ReverseIterateByOffset(offset, limit, func(_ string, v any) bool {
		items = append(items, auctionJSON(v.(*Auction), now))
		return false
	})
	return `{"total":` + strconv.Itoa(auctions.Size()) + `,"offset":` + strconv.Itoa(offset) +
		`,"auctions":[` + strings.Join(items, ",") + `]}`
}

// GetBid returns one bidder's bid and its outcome as JSON, or
// {"exists":false} if that address has no bid in the auction.
func GetBid(id uint64, bidder address) string {
	a := mustGetAuction(id)
	b := a.getBid(bidder)
	if b == nil {
		return `{"exists":false}`
	}
	return bidJSON(a, b)
}

// GetBids returns a page of bids in bidder address order:
// {"total":N,"offset":O,"bids":[...]}. limit is capped at 50.
func GetBids(id uint64, offset, limit int) string {
	a := mustGetAuction(id)
	offset, limit = page(offset, limit)
	items := []string{}
	a.bids.IterateByOffset(offset, limit, func(_ string, v any) bool {
		items = append(items, bidJSON(a, v.(*Bid)))
		return false
	})
	return `{"total":` + strconv.Itoa(a.bids.Size()) + `,"offset":` + strconv.Itoa(offset) +
		`,"bids":[` + strings.Join(items, ",") + `]}`
}

func page(offset, limit int) (int, int) {
	if offset < 0 {
		offset = 0
	}
	if limit <= 0 || limit > maxPage {
		limit = maxPage
	}
	return offset, limit
}

// auctionJSON fields:
//
//	id, address (realm address sellers approve), seller, token, symbol,
//	decimals, supply, reservePrice, commitEnd, revealEnd, createdAt, now,
//	phase, sealedBids, revealedBids, settled, clearingPrice, sold, unsold,
//	raised, forfeits, burned, sellerClaimed
func auctionJSON(a *Auction, now int64) string {
	symbol, decimals := a.Token, 0
	if t := grc20reg.Get(a.Token); t != nil {
		symbol, decimals = t.GetSymbol(), t.GetDecimals()
	}
	var j jsonObj
	j.num("id", int64(a.ID))
	j.str("address", realmAddr.String())
	j.str("seller", a.Seller.String())
	j.str("token", a.Token)
	j.str("symbol", symbol)
	j.num("decimals", int64(decimals))
	j.amt("supply", a.Supply)
	j.amt("reservePrice", a.ReservePrice)
	j.num("commitEnd", a.CommitEnd)
	j.num("revealEnd", a.RevealEnd)
	j.num("createdAt", a.CreatedAt)
	j.num("now", now)
	j.str("phase", a.phaseAt(now).String())
	j.num("sealedBids", int64(a.bids.Size()))
	j.num("revealedBids", int64(a.numRevealed))
	j.boolean("settled", a.settled)
	j.amt("clearingPrice", a.clearingPrice)
	j.amt("sold", a.sold)
	j.amt("unsold", a.Supply-a.sold)
	j.amt("raised", a.raised)
	j.amt("forfeits", a.forfeits)
	j.amt("burned", a.burned)
	j.boolean("sellerClaimed", a.sellerClaimed)
	return j.String()
}

// bidJSON fields:
//
//	exists, bidder, commitment, deposit, revealed, price, amount, salt,
//	claimed, filled, cost, refund, forfeitShare, forfeit, payout, status
//
// price, amount and salt are "0"/"0"/"" until the bid is revealed.
func bidJSON(a *Auction, b *Bid) string {
	o := a.outcomeOf(b)
	var j jsonObj
	j.boolean("exists", true)
	j.str("bidder", b.Bidder.String())
	j.str("commitment", b.Commitment)
	j.amt("deposit", b.Deposit)
	j.boolean("revealed", b.Revealed)
	j.amt("price", b.Price)
	j.amt("amount", b.Amount)
	j.str("salt", b.Salt)
	j.boolean("claimed", b.Claimed)
	j.amt("filled", o.Filled)
	j.amt("cost", o.Cost)
	j.amt("refund", o.Refund)
	j.amt("forfeitShare", o.ForfeitShare)
	j.amt("forfeit", o.Forfeit)
	j.amt("payout", o.Payout())
	j.str("status", o.Status)
	return j.String()
}

// ---------------------------------------------------------------------------
// A tiny JSON object writer (no reflection in Gno).

type jsonObj struct{ parts []string }

func (j *jsonObj) raw(k, v string)       { j.parts = append(j.parts, jsonQuote(k)+":"+v) }
func (j *jsonObj) str(k, v string)       { j.raw(k, jsonQuote(v)) }
func (j *jsonObj) num(k string, v int64) { j.raw(k, strconv.FormatInt(v, 10)) }
func (j *jsonObj) amt(k string, v int64) { j.raw(k, `"`+strconv.FormatInt(v, 10)+`"`) }
func (j *jsonObj) boolean(k string, v bool) {
	j.raw(k, strconv.FormatBool(v))
}
func (j jsonObj) String() string { return "{" + strings.Join(j.parts, ",") + "}" }

// jsonQuote escapes a string for JSON: quotes, backslashes and control
// characters; other UTF-8 passes through.
func jsonQuote(s string) string {
	var sb strings.Builder
	sb.WriteByte('"')
	for _, r := range s {
		switch {
		case r == '"':
			sb.WriteString(`\"`)
		case r == '\\':
			sb.WriteString(`\\`)
		case r < 0x20:
			sb.WriteString(`\u00`)
			sb.WriteByte("0123456789abcdef"[r>>4])
			sb.WriteByte("0123456789abcdef"[r&0xf])
		default:
			sb.WriteRune(r)
		}
	}
	sb.WriteByte('"')
	return sb.String()
}
