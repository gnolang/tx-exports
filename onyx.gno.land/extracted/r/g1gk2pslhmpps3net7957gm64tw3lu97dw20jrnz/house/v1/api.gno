package house

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1gk2pslhmpps3net7957gm64tw3lu97dw20jrnz/sealedauction/v1"
)

// JSON views for web clients, served through Render:
//
//	"api/lots"      the latest lots, newest first (no per-bid detail)
//	"api/lot/<id>"  one lot with its bids
//
// Nothing here is secret: it is exactly what the board shows.

const apiMaxLots = 30

func lotsJSON() string {
	now := time.Now()
	var sb strings.Builder
	sb.WriteString(`{"now":` + strconv.FormatInt(now.Unix(), 10) + `,"house":` + strconv.Quote(selfAddr.String()) + `,"lots":[`)
	n := 0
	lots.ReverseIterate("", "", func(_ string, v any) bool {
		if n > 0 {
			sb.WriteString(",")
		}
		writeLotJSON(&sb, v.(*Lot), now, false)
		n++
		return n >= apiMaxLots
	})
	sb.WriteString("]}")
	return sb.String()
}

func lotJSON(id string) string {
	lot := GetLot(id)
	if lot == nil {
		return "null"
	}
	var sb strings.Builder
	writeLotJSON(&sb, lot, time.Now(), true)
	return sb.String()
}

func writeLotJSON(sb *strings.Builder, lot *Lot, now time.Time, withBids bool) {
	a := lot.Auction
	ph := a.Phase(now)
	leader, leading, _ := a.Leading()
	r := a.Result()
	realmPath := lot.Collection
	if i := strings.LastIndex(realmPath, "."); i > 0 {
		realmPath = realmPath[:i]
	}

	sb.WriteString(`{"id":` + strconv.Quote(a.ID))
	sb.WriteString(`,"collection":` + strconv.Quote(lot.Collection))
	sb.WriteString(`,"realm":` + strconv.Quote(realmPath))
	sb.WriteString(`,"token":` + strconv.Quote(string(lot.TokenID)))
	sb.WriteString(`,"seller":` + strconv.Quote(a.Seller.String()))
	sb.WriteString(`,"reserve":` + strconv.FormatInt(a.Reserve, 10))
	sb.WriteString(`,"vickrey":` + strconv.FormatBool(a.Vickrey))
	sb.WriteString(`,"standard":` + strconv.FormatBool(a.StandardDeposits))
	sb.WriteString(`,"phase":` + strconv.Quote(phaseKey(ph)))
	sb.WriteString(`,"commitEnd":` + strconv.FormatInt(a.CommitEnd.Unix(), 10))
	sb.WriteString(`,"revealEnd":` + strconv.FormatInt(a.RevealEnd.Unix(), 10))
	sb.WriteString(`,"bids":` + strconv.Itoa(a.BidCount()))
	sb.WriteString(`,"revealed":` + strconv.Itoa(a.RevealedCount()))
	if ph == sealedauction.PhaseReveal || ph == sealedauction.PhaseSettleable {
		sb.WriteString(`,"leader":` + strconv.Quote(leader.String()) + `,"leading":` + strconv.FormatInt(leading, 10))
	}
	if ph == sealedauction.PhaseSettled {
		sb.WriteString(`,"sold":` + strconv.FormatBool(r.HasWinner))
		sb.WriteString(`,"winner":` + strconv.Quote(r.Winner.String()))
		sb.WriteString(`,"price":` + strconv.FormatInt(r.Price, 10))
	}
	if withBids {
		sb.WriteString(`,"bidList":[`)
		first := true
		a.IterateBids(func(b sealedauction.Bid) bool {
			if !first {
				sb.WriteString(",")
			}
			first = false
			sb.WriteString(`{"bidder":` + strconv.Quote(b.Bidder.String()))
			sb.WriteString(`,"deposit":` + strconv.FormatInt(b.Deposit, 10))
			sb.WriteString(`,"revealed":` + strconv.FormatBool(b.Revealed))
			if b.Revealed {
				sb.WriteString(`,"amount":` + strconv.FormatInt(b.Amount, 10))
			}
			sb.WriteString(`,"claimed":` + strconv.FormatBool(b.Claimed) + "}")
			return false
		})
		sb.WriteString("]")
	}
	sb.WriteString("}")
}

func phaseKey(p sealedauction.Phase) string {
	switch p {
	case sealedauction.PhaseCommit:
		return "commit"
	case sealedauction.PhaseReveal:
		return "reveal"
	case sealedauction.PhaseSettleable:
		return "settle"
	case sealedauction.PhaseSettled:
		return "settled"
	case sealedauction.PhaseCancelled:
		return "cancelled"
	}
	return "unknown"
}
