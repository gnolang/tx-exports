package undercup

import (
	"strconv"
	"strings"

	"gno.land/p/nym-undercup001/cup"
	ld "gno.land/p/nym-undercup001/liarsdice"
)

// The JSON getters below are for the web client, read with vm/qeval_json.
// Every string they write is an address, a hex string or a fixed message
// from this package, so none of them needs escaping.

// TableJSON returns the full state of one table, or "null".
func TableJSON(id int) string {
	v := tables.Get(key(id))
	if v == nil {
		return "null"
	}
	return tableJSON(v.(*Table), true)
}

// LobbyJSON lists the tables still in play, then up to 20 finished ones.
func LobbyJSON() string {
	var sb strings.Builder
	sb.WriteString(`{"now":` + strconv.FormatInt(now(), 10) + `,"live":[`)
	first := true
	live.Iterate("", "", func(k string, _ any) bool {
		if !first {
			sb.WriteString(",")
		}
		first = false
		sb.WriteString(tableJSON(tables.Get(k).(*Table), false))
		return false
	})
	sb.WriteString(`],"done":[`)
	n := 0
	tables.ReverseIterate("", "", func(_ string, v any) bool {
		t := v.(*Table)
		if t.Phase != Over {
			return false
		}
		if n > 0 {
			sb.WriteString(",")
		}
		sb.WriteString(tableJSON(t, false))
		n++
		return n >= 20
	})
	sb.WriteString("]}")
	return sb.String()
}

// PlayerJSON returns a player's record and the live tables they sit at.
func PlayerJSON(player address) string {
	st := GetStats(player)
	var sb strings.Builder
	sb.WriteString(`{"games":` + strconv.Itoa(st.Games) + `,"wins":` + strconv.Itoa(st.Wins) +
		`,"bids":` + strconv.Itoa(st.Bids) + `,"calls":` + strconv.Itoa(st.Calls) +
		`,"callsRight":` + strconv.Itoa(st.CallsRight) + `,"caught":` + strconv.Itoa(st.Caught) +
		`,"won":` + strconv.FormatInt(st.Won, 10) + `,"tables":[`)
	first := true
	live.Iterate("", "", func(k string, _ any) bool {
		t := tables.Get(k).(*Table)
		if t.SeatOf(player) >= 0 {
			if !first {
				sb.WriteString(",")
			}
			first = false
			sb.WriteString(strconv.Itoa(t.ID))
		}
		return false
	})
	sb.WriteString("]}")
	return sb.String()
}

func q(s string) string { return `"` + s + `"` }

func hexOrNull(b []byte) string {
	if len(b) == 0 {
		return "null"
	}
	return q(cup.Encode(b))
}

func bidJSON(b ld.Bid) string {
	return `{"qty":` + strconv.Itoa(b.Qty) + `,"face":` + strconv.Itoa(b.Face) + `}`
}

func intsJSON(xs []int) string {
	if xs == nil {
		return "null"
	}
	parts := make([]string, len(xs))
	for i, x := range xs {
		parts[i] = strconv.Itoa(x)
	}
	return "[" + strings.Join(parts, ",") + "]"
}

func bidsJSON(bs []BidEntry) string {
	parts := make([]string, len(bs))
	for i, b := range bs {
		parts[i] = `{"seat":` + strconv.Itoa(b.Seat) + `,"qty":` + strconv.Itoa(b.Bid.Qty) + `,"face":` + strconv.Itoa(b.Bid.Face) + `}`
	}
	return "[" + strings.Join(parts, ",") + "]"
}

func tableJSON(t *Table, full bool) string {
	var sb strings.Builder
	sb.WriteString(`{"id":` + strconv.Itoa(t.ID) +
		`,"phase":` + q(t.Phase.String()) +
		`,"host":` + q(t.Host.String()) +
		`,"buyIn":` + strconv.FormatInt(t.BuyIn, 10) +
		`,"maxSeats":` + strconv.Itoa(t.MaxSeats) +
		`,"startDice":` + strconv.Itoa(t.StartDice) +
		`,"turnSecs":` + strconv.FormatInt(t.TurnSecs, 10) +
		`,"round":` + strconv.Itoa(t.Round) +
		`,"pot":` + strconv.FormatInt(t.Pot, 10) +
		`,"totalDice":` + strconv.Itoa(t.TotalDice()) +
		`,"turn":` + strconv.Itoa(t.Turn) +
		`,"winner":` + strconv.Itoa(t.Winner) +
		`,"deadline":` + strconv.FormatInt(t.Deadline, 10) +
		`,"created":` + strconv.FormatInt(t.Created, 10) +
		`,"ended":` + strconv.FormatInt(t.Ended, 10) +
		`,"now":` + strconv.FormatInt(now(), 10) +
		`,"note":` + q(endText(t.End)) +
		`,"rounds":` + strconv.Itoa(len(t.Rounds)) +
		`,"seats":[`)
	for i, s := range t.Seats {
		if i > 0 {
			sb.WriteString(",")
		}
		sb.WriteString(`{"player":` + q(s.Player.String()) + `,"dice":` + strconv.Itoa(s.Dice))
		if full {
			sb.WriteString(`,"link":` + hexOrNull([]byte(s.Link)) + `,"step":` + strconv.Itoa(s.Step) +
				`,"shown":` + strconv.FormatBool(s.Shown) + `,"out":` + strconv.FormatBool(!s.in()) +
				`,"why":` + q(outText(s.Out)))
		}
		sb.WriteString("}")
	}
	sb.WriteString("]")
	if full {
		low := ld.Lowest(t.CurrentBid(), t.TotalDice())
		sb.WriteString(`,"salt":` + hexOrNull([]byte(t.Salt)) +
			`,"label":` + q(t.label(t.Round)) +
			`,"bid":` + bidJSON(t.CurrentBid()) +
			`,"bidder":` + strconv.Itoa(t.Bidder) +
			`,"caller":` + strconv.Itoa(t.Caller) +
			`,"bids":` + bidsJSON(t.BidList()) +
			`,"lowest":` + intsJSON(low[:]) +
			`,"log":[`)
		for k, r := range t.Rounds {
			if k > 0 {
				sb.WriteString(",")
			}
			sb.WriteString(`{"round":` + strconv.Itoa(r.Round) + `,"salt":` + hexOrNull([]byte(r.Salt)) +
				`,"bid":` + bidJSON(r.CalledBid()) + `,"bidder":` + strconv.Itoa(r.Bidder) +
				`,"caller":` + strconv.Itoa(r.Caller) + `,"count":` + strconv.Itoa(r.Count) +
				`,"loser":` + strconv.Itoa(r.Loser) + `,"note":` + q(resultText(r.Result)) +
				`,"bids":` + bidsJSON(decodeBids(r.Bids)) + `,"hands":[`)
			for i := range t.Seats {
				if i > 0 {
					sb.WriteString(",")
				}
				sb.WriteString(intsJSON(r.HandOf(i)))
			}
			sb.WriteString(`],"links":[`)
			for i := range t.Seats {
				if i > 0 {
					sb.WriteString(",")
				}
				sb.WriteString(hexOrNull(r.LinkOf(i)))
			}
			sb.WriteString("]}")
		}
		sb.WriteString("]")
	}
	sb.WriteString("}")
	return sb.String()
}
