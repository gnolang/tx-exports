package quizone

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"time"
)

type Match struct {
	ID, Cat, Status, Hash string
	P1, P2, Winner        address
	Fee, CreatedAt        int64
}

var (
	op                                     address
	escrow, treasury, curation, tournament int64
	matches                                = map[string]*Match{}
	order                                  []string
)

func init(cur realm) { op = cur.Previous().Address() }

func CreateMatch(cur realm, id, cat string, fee int64) {
	if !cur.Previous().IsUserCall() || id == "" || fee <= 0 || matches[id] != nil { panic("bad match") }
	s := unsafe.OriginSend()
	if len(s) != 1 || s[0].Denom != "ugnot" || s[0].Amount != fee { panic("exact ugnot") }
	matches[id] = &Match{ID: id, Cat: cat, P1: cur.Previous().Address(), Fee: fee, Status: "waiting", CreatedAt: time.Now().Unix()}
	order = append(order, id)
	escrow += fee
	chain.Emit("MatchCreated", "id", id)
}

func JoinMatch(cur realm, id string) {
	m := matches[id]
	p2 := cur.Previous().Address()
	if !cur.Previous().IsUserCall() || m == nil || m.Status != "waiting" || p2 == m.P1 { panic("cannot join") }
	s := unsafe.OriginSend()
	if len(s) != 1 || s[0].Denom != "ugnot" || s[0].Amount != m.Fee { panic("exact ugnot") }
	m.P2, m.Status = p2, "active"
	escrow += m.Fee
	chain.Emit("MatchJoined", "id", id)
}

func SettleMatch(cur realm, id string, winner address, hash string) {
	m := matches[id]
	if !cur.Previous().IsUserCall() || cur.Previous().Address() != op || m == nil || m.Status != "active" || hash == "" { panic("denied") }
	pot := m.Fee * 2
	escrow -= pot
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	if !winner.IsValid() || winner == "" {
		m.Status, m.Hash = "refunded", hash
		b.SendCoins(cur.Address(), m.P1, chain.Coins{chain.NewCoin("ugnot", m.Fee)})
		b.SendCoins(cur.Address(), m.P2, chain.Coins{chain.NewCoin("ugnot", m.Fee)})
		return
	}
	if winner != m.P1 && winner != m.P2 { panic("bad winner") }
	pay := (pot * 8500) / 10000
	rake := pot - pay
	curCut, tournCut := (rake*3333)/10000, (rake*1667)/10000
	curation += curCut
	tournament += tournCut
	treasury += rake - curCut - tournCut
	m.Status, m.Winner, m.Hash = "settled", winner, hash
	b.SendCoins(cur.Address(), winner, chain.Coins{chain.NewCoin("ugnot", pay)})
	chain.Emit("MatchSettled", "id", id, "winner", winner.String())
}

func ClaimTimeout(cur realm, id string) {
	m := matches[id]
	c := cur.Previous().Address()
	if !cur.Previous().IsUserCall() || m == nil || (c != m.P1 && c != m.P2) || time.Now().Unix() < m.CreatedAt+86400 { panic("no refund") }
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	if m.Status == "waiting" {
		m.Status = "refunded"; escrow -= m.Fee
		b.SendCoins(cur.Address(), m.P1, chain.Coins{chain.NewCoin("ugnot", m.Fee)})
	} else if m.Status == "active" {
		m.Status = "refunded"; escrow -= m.Fee * 2
		b.SendCoins(cur.Address(), m.P1, chain.Coins{chain.NewCoin("ugnot", m.Fee)})
		b.SendCoins(cur.Address(), m.P2, chain.Coins{chain.NewCoin("ugnot", m.Fee)})
	} else { panic("finalized") }
}

func WithdrawTreasury(cur realm, to address, amt int64) {
	if !cur.Previous().IsUserCall() || cur.Previous().Address() != op || !to.IsValid() || amt <= 0 || amt > treasury { panic("denied") }
	treasury -= amt
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(cur.Address(), to, chain.Coins{chain.NewCoin("ugnot", amt)})
}

func Render(p string) string {
	s := "# QuiZone Match Escrow\n\n- Escrow: `" + strconv.FormatInt(escrow, 10) + "` ugnot\n- Treasury: `" + strconv.FormatInt(treasury, 10) + "` ugnot\n- Curation Pool: `" + strconv.FormatInt(curation, 10) + "` ugnot\n- Tournament Pool: `" + strconv.FormatInt(tournament, 10) + "` ugnot\n\n## Matches (" + strconv.Itoa(len(order)) + ")\n"
	for _, id := range order {
		m := matches[id]
		s += "- `" + m.ID + "` (" + m.Cat + ") · **" + m.Status + "**\n"
	}
	return s
}
