package kibitz

import (
	"strconv"
	"strings"
	"time"
)

// Read-only JSON views for off-chain clients (relayer, web), called
// with vm/qeval, e.g. GameJSON(1). They are not crossing functions, so they
// cannot change state. All user text is cleaned on the way in, so
// strconv.Quote yields valid JSON strings.

func q(s string) string  { return strconv.Quote(s) }
func i64(v int64) string { return strconv.FormatInt(v, 10) }
func itoa(v int) string  { return strconv.Itoa(v) }
func bstr(v bool) string { return strconv.FormatBool(v) }

type jsonObj struct {
	b     strings.Builder
	first bool
}

func obj() *jsonObj { o := &jsonObj{first: true}; o.b.WriteString("{"); return o }

func (o *jsonObj) raw(k, v string) *jsonObj {
	if !o.first {
		o.b.WriteString(",")
	}
	o.first = false
	o.b.WriteString(q(k) + ":" + v)
	return o
}

func (o *jsonObj) str(k, v string) *jsonObj       { return o.raw(k, q(v)) }
func (o *jsonObj) num(k string, v int64) *jsonObj { return o.raw(k, i64(v)) }
func (o *jsonObj) done() string                   { o.b.WriteString("}"); return o.b.String() }

func arr(items []string) string { return "[" + strings.Join(items, ",") + "]" }

// ParamsJSON returns the realm parameters and roles.
func ParamsJSON() string {
	return obj().str("admin", admin.String()).str("relayer", relayer.String()).raw("paused", bstr(paused)).
		raw("replayBets", bstr(replayBets)).
		num("betWindowSec", params.BetWindowSec).num("disputeWindowSec", params.DisputeWindowSec).
		num("minBet", params.MinBet).num("maxBet", params.MaxBet).num("disputeBond", params.DisputeBond).
		num("defaultStartPly", int64(params.DefaultStartPly)).num("feeBps", params.FeeBps).
		num("now", time.Now().Unix()).num("lastGameId", int64(lastGameID)).num("lastMarketId", int64(lastMarketID)).done()
}

func gameJSON(g *Game) string {
	ids := make([]string, len(g.Saved))
	for i, id := range g.Saved {
		ids[i] = itoa(id)
	}
	return obj().num("id", int64(g.ID)).str("label", g.Label).str("mode", g.Mode).str("white", g.White).
		str("black", g.Black).str("fen", g.FEN).num("ply", int64(g.Ply)).num("startPly", int64(g.StartPly)).
		num("windowSec", g.WindowSec).str("status", g.Status).str("result", g.Result).str("lastUci", g.LastUCI).
		str("lastSan", g.LastSAN).num("openMarket", int64(g.OpenMarket)).raw("markets", arr(ids)).num("lastMarket", int64(lastOf(g))).num("historyCount", int64(g.HistN)).
		num("createdAt", g.CreatedAt).num("now", time.Now().Unix()).done()
}

func lastOf(g *Game) int {
	if g.Cur != nil {
		return g.Cur.ID
	}
	return 0
}

// HistoryJSON returns a game's finished markets, oldest first, shaped like
// MarketJSON (without bettors: see the chain's events for those).
func HistoryJSON(gameID int) string {
	g := getGame(gameID)
	var items []string
	for _, h := range g.history() {
		total := h.total()
		outs := make([]string, len(h.Outs))
		for i := range h.Outs {
			var share int64
			if total > 0 {
				share = h.Pools[i] * 10000 / total
			}
			outs[i] = obj().str("san", h.Outs[i]).str("uci", "").num("pool", h.Pools[i]).num("shareBps", share).done()
		}
		status := StatusResolved
		if h.Voided {
			status = StatusVoided
		}
		items = append(items, obj().num("id", int64(h.ID)).num("gameId", int64(g.ID)).num("ply", int64(h.Ply)).
			raw("whiteToMove", bstr(h.Ply%2 == 1)).raw("outcomes", arr(outs)).num("total", total).str("status", status).
			str("reportedSan", h.SAN).num("reportedAt", h.ReportedAt).num("winner", int64(h.Winner)).
			raw("refund", bstr(h.Refund)).num("bettorCount", int64(h.Bettors)).raw("bettors", "[]").done())
	}
	return arr(items)
}

// GameJSON returns one game, including its current FEN and market ids.
func GameJSON(id int) string { return gameJSON(getGame(id)) }

// GamesJSON returns the newest games first (at most limit, max 50).
func GamesJSON(limit int) string {
	if limit <= 0 || limit > 50 {
		limit = 50
	}
	var items []string
	games.ReverseIterate("", "", func(_ string, v any) bool {
		items = append(items, gameJSON(v.(*Game)))
		return len(items) >= limit
	})
	return arr(items)
}

func marketJSON(m *Market) string {
	outs := make([]string, len(m.outcomes()))
	for i, o := range m.outcomes() {
		outs[i] = obj().str("san", o.SAN).str("uci", o.UCI).num("pool", m.book().Stake(i)).
			num("shareBps", m.book().ShareBps(i)).done()
	}
	bettors := make([]string, 0, len(m.Stakes))
	for i := range m.Stakes {
		st := &m.Stakes[i]
		a := st.Bettor
		amts := make([]string, len(m.outcomes()))
		for i := range amts {
			amts[i] = i64(st.amt(i))
		}
		pl := getPlayerView(a)
		bettors = append(bettors, obj().str("addr", a.String()).str("name", pl.Name).
			raw("amounts", arr(amts)).num("total", st.Total).num("payout", st.Payout).
			raw("claimed", bstr(st.Claimed)).done())
	}
	o := obj().num("id", int64(m.ID)).num("gameId", int64(m.GameID)).num("ply", int64(m.Ply)).str("fen", m.FEN).
		raw("whiteToMove", bstr(m.WhiteToMove)).raw("outcomes", arr(outs)).num("total", m.book().Total()).
		num("openedAt", m.OpenedAt).num("closeAt", m.CloseAt).str("status", m.Status).
		raw("bettingOpen", bstr(m.Status == StatusOpen && time.Now().Unix() < m.CloseAt)).
		str("reportedUci", m.ReportedUCI).str("reportedSan", m.ReportedSAN).num("reportedAt", m.ReportedAt).num("playedAt", m.PlayedAt).
		num("winner", int64(m.Winner)).num("disputeUntil", m.DisputeUntil).raw("refund", bstr(m.Refund)).
		num("distributed", m.Distributed).num("paid", m.Paid).num("dust", m.Dust).str("voidReason", m.VoidReason).
		raw("bettors", arr(bettors)).num("now", time.Now().Unix())
	if d := m.Dispute; d != nil {
		o.raw("dispute", obj().str("by", d.By.String()).str("uci", d.UCI).num("bond", d.Bond).num("at", d.At).
			raw("decided", bstr(d.Decided)).raw("upheld", bstr(d.Upheld)).done())
	}
	return o.done()
}

// MarketJSON returns one market with outcomes, pools and every bettor.
func MarketJSON(id int) string { return marketJSON(getMarket(id)) }

// ClaimableJSON lists settled markets (among the newest 300) where addr has
// an unclaimed payout: [{"market":id,"amount":ugnot}].
func ClaimableJSON(addr string) string {
	var items []string
	recentMarkets(300, func(m *Market) bool {
		if m.Status == StatusResolved || m.Status == StatusVoided {
			if st := m.stake(address(addr)); st != nil && !st.Claimed && st.Payout > 0 {
				items = append(items, obj().num("market", int64(m.ID)).num("amount", st.Payout).done())
			}
		}
		return false
	})
	return arr(items)
}

// ResolvableJSON lists reported markets whose dispute window has passed
// (among the newest 300), for whoever wants to call Resolve.
func ResolvableJSON() string {
	var items []string
	t := time.Now().Unix()
	recentMarkets(300, func(m *Market) bool {
		if m.Status == StatusReported && t >= m.DisputeUntil {
			items = append(items, itoa(m.ID))
		}
		return false
	})
	return arr(items)
}

// UnpaidJSON lists settled markets (among the newest 300) that still owe
// someone a payout, for whoever wants to call Payout.
func UnpaidJSON() string {
	var items []string
	recentMarkets(300, func(m *Market) bool {
		if m.unpaid() {
			items = append(items, itoa(m.ID))
		}
		return false
	})
	return arr(items)
}

// LeaderboardJSON returns every player's realized record.
func LeaderboardJSON() string {
	var items []string
	players.Iterate("", "", func(_ string, v any) bool {
		p := v.(*Player)
		items = append(items, obj().str("addr", p.Addr.String()).str("name", p.Name).
			num("pnl", p.PnL).num("staked", p.Staked).num("bets", int64(p.Bets)).num("wins", int64(p.Wins)).done())
		return false
	})
	return obj().raw("players", arr(items)).done()
}

// getPlayerView reads a player without creating one (queries must not write).
func getPlayerView(a address) *Player {
	if v := players.Get(a.String()); v != nil {
		return v.(*Player)
	}
	return &Player{Addr: a}
}
