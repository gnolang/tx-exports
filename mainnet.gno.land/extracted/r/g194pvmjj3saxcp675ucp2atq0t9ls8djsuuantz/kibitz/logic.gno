package kibitz

import (
	"chain"
	"strconv"
	"strings"

	"gno.land/p/g194pvmjj3saxcp675ucp2atq0t9ls8djsuuantz/kibitz/chess"
	"gno.land/p/g194pvmjj3saxcp675ucp2atq0t9ls8djsuuantz/kibitz/pool"
)

// Core logic. Every function takes the acting address and the current time
// explicitly, so tests can exercise all paths without a chain; the crossing
// functions in public.gno only add caller identity, coins and the clock.

func assertAdmin(actor address) {
	if actor != admin {
		panic("kibitz: admin only")
	}
}

func assertRelayer(actor address) {
	if actor != relayer && actor != admin {
		panic("kibitz: relayer only")
	}
}

func assertNotPaused() {
	if paused {
		panic("kibitz: paused by admin")
	}
}

// ---- games -------------------------------------------------------------

func createGame(actor address, label, mode, white, black string, startPly int, windowSec int64, now int64) int {
	assertRelayer(actor)
	assertNotPaused()
	label = clean(label, labelMaxLen)
	white = clean(white, nameMaxLen*2)
	black = clean(black, nameMaxLen*2)
	if label == "" {
		panic("kibitz: label required")
	}
	if mode != "live" && mode != "replay" {
		panic("kibitz: mode must be live or replay")
	}
	if startPly <= 0 {
		startPly = params.DefaultStartPly
	}
	if windowSec <= 0 {
		windowSec = params.BetWindowSec
	}
	if windowSec < 10 || windowSec > 3600 {
		panic("kibitz: betting window must be 10..3600 seconds")
	}
	lastGameID++
	pos := slim(chess.NewPosition())
	g := &Game{
		ID: lastGameID, Label: label, Mode: mode, White: white, Black: black,
		Pos: pos, FEN: fenAt(pos, 0), StartPly: startPly, WindowSec: windowSec,
		Status: GameLive, CreatedAt: now,
	}
	games.Set(key(g.ID), g)
	logAudit(actor, now, "CreateGame #"+strconv.Itoa(g.ID)+" "+label+" ("+mode+")")
	chain.Emit("GameCreated", "game", strconv.Itoa(g.ID), "mode", mode)
	return g.ID
}

// endGame marks a game finished (resignation, agreed draw, or abandoned
// replay). A market still waiting for a move is voided and refunded.
func endGame(actor address, gameID int, result string, now int64) {
	assertRelayer(actor)
	g := getGame(gameID)
	if g.Status != GameLive {
		panic("kibitz: game already finished")
	}
	switch result {
	case "1-0", "0-1", "1/2-1/2", "*":
	default:
		panic("kibitz: result must be 1-0, 0-1, 1/2-1/2 or *")
	}
	if g.OpenMarket != 0 {
		voidMarket(getMarket(g.OpenMarket), "game ended before the move", now)
		g.OpenMarket = 0
	}
	g.Status = GameFinished
	g.Result = result
	logAudit(actor, now, "EndGame #"+strconv.Itoa(gameID)+" "+result)
	chain.Emit("GameEnded", "game", strconv.Itoa(gameID), "result", result)
}

// ---- markets -----------------------------------------------------------

// openMarket opens the market for the next ply of a game. fen must match
// the realm's own position (placement, side, castling), which proves the
// relayer and the realm agree on the game. Every candidate must be legal.
func openMarket(actor address, gameID, ply int, fen string, ucis, sans []string, now, height int64) int {
	assertRelayer(actor)
	assertNotPaused()
	g := getGame(gameID)
	if g.Status != GameLive {
		panic("kibitz: game is not live")
	}
	if ply != g.Ply+1 {
		panic("kibitz: market must be for the next ply (" + strconv.Itoa(g.Ply+1) + ")")
	}
	if ply < g.StartPly {
		panic("kibitz: markets start at ply " + strconv.Itoa(g.StartPly))
	}
	if g.OpenMarket != 0 {
		panic("kibitz: a market is already open for this game")
	}
	if chess.FENKey(fen) != chess.FENKey(g.FEN) {
		panic("kibitz: fen does not match the game position " + g.FEN)
	}
	if len(ucis) == 0 || len(ucis) > MaxCandidates || len(ucis) != len(sans) {
		panic("kibitz: need 1 to 3 candidates with one SAN label each")
	}
	outcomes := make([]Outcome, 0, len(ucis)+1)
	for i, u := range ucis {
		if !g.Pos.IsLegalUCI(u) {
			panic("kibitz: candidate " + u + " is not legal in this position")
		}
		for _, o := range outcomes {
			if o.UCI == u {
				panic("kibitz: duplicate candidate " + u)
			}
		}
		san := clean(sans[i], 10)
		if san == "" {
			san = u
		}
		outcomes = append(outcomes, Outcome{SAN: san, UCI: u})
	}
	outcomes = append(outcomes, Outcome{SAN: "Other"})
	if _, err := pool.New(len(outcomes), params.FeeBps); err != nil {
		panic("kibitz: " + err.Error())
	}
	lastMarketID++
	m := &Market{
		ID: lastMarketID, GameID: gameID, Ply: ply, FEN: g.FEN,
		WhiteToMove: ply%2 == 1, NumOuts: len(outcomes), FeeBps: params.FeeBps,
		OpenedAt: now, OpenedHeight: height, CloseAt: now + g.WindowSec,
		Status: StatusOpen, Winner: -1,
	}
	m.Outs = packOutcomes(outcomes)
	g.Prev, g.Cur = g.Cur, m // the old Prev drops out (kept only if saved)
	g.OpenMarket = m.ID
	prune(pruneBatch) // the relayer's call: freed deposits go back to it
	chain.Emit("MarketOpened", "market", strconv.Itoa(m.ID), "game", strconv.Itoa(gameID), "ply", strconv.Itoa(ply))
	return m.ID
}

func placeBet(bettor address, marketID, outcome int, amount int64, now int64) {
	assertNotPaused()
	// People only: the operator keys see each move before anyone else.
	if bettor == relayer || bettor == admin {
		panic("kibitz: the relayer and admin cannot bet")
	}
	m := getMarket(marketID)
	if m.Status != StatusOpen {
		panic("kibitz: market is " + m.Status)
	}
	if !replayBets && getGame(m.GameID).Mode == "replay" {
		panic("kibitz: replays are watch-only on this network; bet on a live game")
	}
	if now >= m.CloseAt {
		panic("kibitz: betting closed (window ended)")
	}
	if outcome < 0 || outcome >= len(m.outcomes()) {
		panic("kibitz: outcome must be 0.." + strconv.Itoa(len(m.outcomes())-1))
	}
	if amount < params.MinBet || amount > params.MaxBet {
		panic("kibitz: bet must be between " + gnot(params.MinBet) + " and " + gnot(params.MaxBet))
	}
	save(m)
	s := m.stake(bettor)
	if s == nil {
		if len(m.Stakes) >= MaxBettorsPerMarket {
			panic("kibitz: market is full (" + strconv.Itoa(MaxBettorsPerMarket) + " bettors)")
		}
		m.Stakes = append(m.Stakes, Stake{Bettor: bettor})
		s = &m.Stakes[len(m.Stakes)-1]
	}
	if err := m.book().Add(outcome, amount); err != nil { // overflow check
		panic("kibitz: " + err.Error())
	}
	m.addPool(outcome, amount)
	s.addAmt(outcome, amount)
	s.Total += amount
	getPlayer(bettor).Bets++
	chain.Emit("BetPlaced", "market", strconv.Itoa(marketID), "outcome", strconv.Itoa(outcome),
		"amount", strconv.FormatInt(amount, 10), "bettor", bettor.String())
}

// reportMove applies the real move to the game after checking it is legal.
// If a market is waiting on this ply it becomes "reported", unless its
// betting window is still open: then someone may have seen the move on a
// faster feed, so the market is voided and refunded (anti-front-running).
// playedAt is when the move was actually played, as the relayer saw it on
// its feed (unix seconds). 0 or a time in the future means "now". A move
// played before betting closed voids the market even if its report arrives
// later, so a slow report cannot hide an early move.
func reportMove(actor address, gameID, ply int, uci, san string, playedAt, now int64) {
	assertRelayer(actor)
	g := getGame(gameID)
	if g.Status != GameLive {
		panic("kibitz: game is not live")
	}
	if ply != g.Ply+1 {
		panic("kibitz: expected ply " + strconv.Itoa(g.Ply+1) + ", got " + strconv.Itoa(ply))
	}
	np, err := g.Pos.PlayUCI(uci)
	if err != nil {
		panic("kibitz: " + uci + ": " + err.Error())
	}
	g.Pos = slim(np)
	g.Ply = ply
	g.FEN = fenAt(g.Pos, ply)
	g.LastUCI = uci
	g.LastSAN = clean(san, 10)
	if g.LastSAN == "" {
		g.LastSAN = uci
	}

	if g.OpenMarket != 0 {
		m := getMarket(g.OpenMarket)
		g.OpenMarket = 0
		if playedAt <= 0 || playedAt > now {
			playedAt = now
		}
		if playedAt < m.CloseAt {
			voidMarket(m, "move played before betting closed", now)
		} else {
			m.Status = StatusReported
			m.ReportedUCI = uci
			m.ReportedSAN = g.LastSAN
			m.ReportedAt = now
			m.PlayedAt = playedAt
			m.Winner = winnerIndex(m, uci)
			m.DisputeUntil = now + params.DisputeWindowSec
			chain.Emit("MoveReported", "market", strconv.Itoa(m.ID), "uci", uci, "winner", strconv.Itoa(m.Winner))
			if !m.Saved {
				// Nobody bet: nothing to dispute or pay. Settled at once.
				m.Status = StatusResolved
				m.ResolvedAt = now
				finalize(m)
			}
		}
	}

	switch g.Pos.IsFinished() {
	case chess.Checkmate:
		g.Status = GameFinished
		if ply%2 == 1 {
			g.Result = "1-0"
		} else {
			g.Result = "0-1"
		}
	case chess.Stalemate, chess.Drawn75Move, chess.Drawn5Fold:
		g.Status = GameFinished
		g.Result = "1/2-1/2"
	}
	chain.Emit("MoveApplied", "game", strconv.Itoa(gameID), "ply", strconv.Itoa(ply), "uci", uci)
}

func winnerIndex(m *Market, uci string) int {
	for i, o := range m.outcomes() {
		if o.UCI != "" && o.UCI == uci {
			return i
		}
	}
	return len(m.outcomes()) - 1 // Other
}

// resolveMarket settles a reported market once its dispute window is over.
// Anyone may call it. It assigns every bettor's payout (pull-based claims)
// and updates the leaderboard; the loop is bounded by MaxBettorsPerMarket.
func resolveMarket(marketID int, now int64) {
	m := getMarket(marketID)
	switch m.Status {
	case StatusReported:
	case StatusDisputed:
		panic("kibitz: market is disputed; waiting for the admin decision")
	default:
		panic("kibitz: market is " + m.Status + ", not reported")
	}
	if now < m.DisputeUntil {
		panic("kibitz: dispute window open for " + strconv.FormatInt(m.DisputeUntil-now, 10) + "s more")
	}
	settle(m, now)
	m.Status = StatusResolved
	m.ResolvedAt = now
	finalize(m)
	chain.Emit("MarketResolved", "market", strconv.Itoa(m.ID), "winner", strconv.Itoa(m.Winner),
		"refund", strconv.FormatBool(m.Refund))
}

func settle(m *Market, now int64) {
	s, err := m.book().Settle(m.Winner)
	if err != nil {
		panic("kibitz: " + err.Error())
	}
	m.Refund = s.Refund
	for i := range m.Stakes {
		st := &m.Stakes[i]
		a := st.Bettor
		var payout int64
		if s.Refund {
			payout = st.Total
		} else {
			payout, err = s.Payout(st.amt(m.Winner))
			if err != nil {
				panic("kibitz: " + err.Error())
			}
		}
		st.Payout = payout
		m.Distributed += payout

		pl := getPlayer(a)
		pl.Staked += st.Total
		pl.PnL += payout - st.Total
		if !s.Refund && st.amt(m.Winner) > 0 {
			pl.Wins++
		}
	}
	m.Dust = s.Distributable - m.Distributed
	totalDust += m.Dust + s.Fee
}

// voidMarket refunds every bettor in full. Leaderboard P&L is unchanged.
func voidMarket(m *Market, reason string, now int64) {
	if m.Status == StatusResolved || m.Status == StatusVoided {
		panic("kibitz: market already " + m.Status)
	}
	m.Status = StatusVoided
	m.VoidReason = reason
	m.Refund = true
	m.ResolvedAt = now
	for i := range m.Stakes {
		st := &m.Stakes[i]
		st.Payout = st.Total
		m.Distributed += st.Total
	}
	finalize(m)
	chain.Emit("MarketVoided", "market", strconv.Itoa(m.ID), "reason", reason)
}

func adminVoidMarket(actor address, marketID int, reason string, now int64) {
	assertAdmin(actor)
	m := getMarket(marketID)
	if m.Dispute != nil && !m.Dispute.Decided {
		panic("kibitz: decide the dispute first")
	}
	voidMarket(m, "admin: "+clean(reason, reasonMaxLen), now)
	if g := getGame(m.GameID); g.OpenMarket == m.ID {
		g.OpenMarket = 0
	}
	logAudit(actor, now, "VoidMarket #"+strconv.Itoa(marketID)+" "+reason)
}

// claim marks the caller's payout as paid and returns it; the caller sends
// the coins afterwards (checks-effects-interactions).
func claim(bettor address, marketID int) int64 {
	m := getMarket(marketID)
	if m.Status != StatusResolved && m.Status != StatusVoided {
		panic("kibitz: market not settled yet (" + m.Status + ")")
	}
	st := m.stake(bettor)
	if st == nil {
		panic("kibitz: no bet in this market")
	}
	if st.Claimed {
		panic("kibitz: already claimed")
	}
	if st.Payout <= 0 {
		panic("kibitz: nothing to claim (bet lost)")
	}
	st.Claimed = true
	m.Paid += st.Payout
	chain.Emit("Claimed", "market", strconv.Itoa(marketID), "bettor", bettor.String(),
		"amount", strconv.FormatInt(st.Payout, 10))
	return st.Payout
}

// Payment is one transfer Payout owes.
type Payment struct {
	To     address
	Amount int64
}

// payout marks up to max unpaid winners (or refunds) of a settled market
// as paid and returns the transfers to make. Anyone may call it, but the
// money only ever goes to each stake's own bettor, so the relayer can pay
// everyone right after resolution and nobody has to claim. It walks the
// stakes from a stored cursor, so repeated calls finish the market in
// bounded steps; Claim stays available for anyone it has not reached.
func payout(marketID, max int) []Payment {
	m := getMarket(marketID)
	if m.Status != StatusResolved && m.Status != StatusVoided {
		panic("kibitz: market not settled yet (" + m.Status + ")")
	}
	if max <= 0 || max > MaxBettorsPerMarket {
		max = MaxBettorsPerMarket
	}
	var out []Payment
	for m.PayCursor < len(m.Stakes) && len(out) < max {
		st := &m.Stakes[m.PayCursor]
		m.PayCursor++
		if st.Claimed || st.Payout <= 0 {
			continue
		}
		st.Claimed = true
		m.Paid += st.Payout
		out = append(out, Payment{st.Bettor, st.Payout})
		chain.Emit("Claimed", "market", strconv.Itoa(marketID), "bettor", st.Bettor.String(),
			"amount", strconv.FormatInt(st.Payout, 10), "auto", "true")
	}
	return out
}

// unpaid reports whether a settled market still owes anyone a payout.
func (m *Market) unpaid() bool {
	return (m.Status == StatusResolved || m.Status == StatusVoided) && m.Paid < m.Distributed
}

func setReplayBets(actor address, v bool, now int64) {
	assertAdmin(actor)
	replayBets = v
	logAudit(actor, now, "SetReplayBets "+strconv.FormatBool(v))
}

// ---- disputes ----------------------------------------------------------

func openDispute(by address, marketID int, uci string, bond, now int64) {
	assertNotPaused()
	m := getMarket(marketID)
	if m.Status != StatusReported {
		panic("kibitz: only a reported market can be disputed (market is " + m.Status + ")")
	}
	if now >= m.DisputeUntil {
		panic("kibitz: dispute window closed")
	}
	if bond != params.DisputeBond {
		panic("kibitz: attach exactly " + gnot(params.DisputeBond) + " as bond")
	}
	if _, err := chess.ParseUCI(uci); err != nil {
		panic("kibitz: " + err.Error())
	}
	if uci == m.ReportedUCI {
		panic("kibitz: that is the reported move")
	}
	if !m.Saved {
		panic("kibitz: nobody bet on this market, so there is nothing to dispute")
	}
	m.Dispute = &DisputeInfo{By: by, UCI: uci, Bond: bond, At: now}
	m.Status = StatusDisputed
	logAudit(by, now, "Dispute market #"+strconv.Itoa(marketID)+": real move was "+uci)
	chain.Emit("Disputed", "market", strconv.Itoa(marketID), "uci", uci, "by", by.String())
}

// decideDispute is the MVP dispute resolution: the admin decides. If upheld,
// the market winner follows the disputed move and the bond is returned;
// otherwise the bond is forfeited. Either way the market becomes resolvable
// at once. The game position is not rewound; a relayer that reported a
// wrong move should end the game (documented trust assumption).
func decideDispute(actor address, marketID int, uphold bool, now int64) (refundTo address, refund int64) {
	assertAdmin(actor)
	m := getMarket(marketID)
	if m.Status != StatusDisputed || m.Dispute == nil {
		panic("kibitz: market is not disputed")
	}
	d := m.Dispute
	d.Decided = true
	d.Upheld = uphold
	m.Status = StatusReported
	m.DisputeUntil = now
	if uphold {
		m.ReportedUCI = d.UCI
		m.ReportedSAN = d.UCI
		m.Winner = winnerIndex(m, d.UCI)
		refundTo, refund = d.By, d.Bond
	} else {
		forfeitedBonds += d.Bond
	}
	logAudit(actor, now, "DecideDispute market #"+strconv.Itoa(marketID)+" upheld="+strconv.FormatBool(uphold))
	chain.Emit("DisputeDecided", "market", strconv.Itoa(marketID), "upheld", strconv.FormatBool(uphold))
	return refundTo, refund
}

// ---- admin & profile -----------------------------------------------------

func setRelayer(actor, addr address, now int64) {
	assertAdmin(actor)
	if !addr.IsValid() {
		panic("kibitz: invalid address")
	}
	relayer = addr
	logAudit(actor, now, "SetRelayer "+addr.String())
}

func transferAdmin(actor, addr address, now int64) {
	assertAdmin(actor)
	if !addr.IsValid() {
		panic("kibitz: invalid address")
	}
	admin = addr
	logAudit(actor, now, "TransferAdmin "+addr.String())
}

func setParams(actor address, p Params, now int64) {
	assertAdmin(actor)
	switch {
	case p.BetWindowSec < 10 || p.BetWindowSec > 3600:
		panic("kibitz: bet window must be 10..3600s")
	case p.DisputeWindowSec < 0 || p.DisputeWindowSec > 86400:
		panic("kibitz: dispute window must be 0..86400s")
	case p.MinBet <= 0 || p.MaxBet < p.MinBet:
		panic("kibitz: need 0 < min bet <= max bet")
	case p.DisputeBond <= 0:
		panic("kibitz: dispute bond must be positive")
	case p.DefaultStartPly < 1:
		panic("kibitz: start ply must be >= 1")
	case p.FeeBps < 0 || p.FeeBps > 1000:
		panic("kibitz: fee must be 0..1000 bps")
	}
	params = p
	logAudit(actor, now, "SetParams window="+strconv.FormatInt(p.BetWindowSec, 10)+"s dispute="+
		strconv.FormatInt(p.DisputeWindowSec, 10)+"s bets="+gnot(p.MinBet)+".."+gnot(p.MaxBet)+
		" bond="+gnot(p.DisputeBond)+" startPly="+strconv.Itoa(p.DefaultStartPly)+" fee="+strconv.FormatInt(p.FeeBps, 10)+"bps")
}

func setPaused(actor address, v bool, now int64) {
	assertAdmin(actor)
	paused = v
	logAudit(actor, now, "SetPaused "+strconv.FormatBool(v))
}

func setName(actor address, name string) {
	n := clean(name, nameMaxLen)
	if n == "" {
		panic("kibitz: name must contain letters or digits")
	}
	getPlayer(actor).Name = n
}

// ---- history and pruning ----------------------------------------------

// pruneBatch bounds how many settled markets one relayer call deletes.
const pruneBatch = 5

// finalize writes a finished market to its game's history, once.
func finalize(m *Market) {
	if m.Final {
		return
	}
	m.Final = true
	g := getGame(m.GameID)
	if g.Hist != "" {
		g.Hist += "|"
	}
	g.Hist += histEntry(m)
	g.HistN++
}

// histEntry is "id~ply~san~reportedAt~winner~status~refund~bettors~outs",
// outs only for markets that took bets: "SAN`pool^SAN`pool...". clean()
// never lets '|', '~', '^' or '`' into a SAN.
func histEntry(m *Market) string {
	st := "r"
	if m.Status == StatusVoided {
		st = "v"
	}
	rf := "0"
	if m.Refund {
		rf = "1"
	}
	e := strconv.Itoa(m.ID) + "~" + strconv.Itoa(m.Ply) + "~" + m.ReportedSAN + "~" + strconv.FormatInt(m.ReportedAt, 10) +
		"~" + strconv.Itoa(m.Winner) + "~" + st + "~" + rf + "~" + strconv.Itoa(len(m.Stakes)) + "~"
	if len(m.Stakes) > 0 {
		outs := m.outcomes()
		parts := make([]string, len(outs))
		for i, o := range outs {
			parts[i] = o.SAN + "`" + strconv.FormatInt(m.pool(i), 10)
		}
		e += strings.Join(parts, "^")
	}
	return e
}

// deletable: settled, written to history, everyone paid, no open dispute.
func (m *Market) deletable() bool {
	return m.Final && (m.Status == StatusResolved || m.Status == StatusVoided) && m.Paid >= m.Distributed &&
		(m.Dispute == nil || m.Dispute.Decided)
}

// prune deletes up to max settled, fully paid markets from the saved tree,
// oldest first, releasing their storage deposit to the caller. Only relayer
// calls prune: on Gno.land a freed deposit goes to whoever frees it, so a
// public prune would let anyone collect deposits others paid.
func prune(max int) int {
	var del []*Market
	n := 0
	saved.Iterate("", "", func(_ string, v any) bool {
		if m := v.(*Market); m.deletable() {
			del = append(del, m)
		}
		n++
		return len(del) >= max || n >= 4*max
	})
	for _, m := range del {
		saved.Remove(key(m.ID))
		g := getGame(m.GameID)
		for i, id := range g.Saved {
			if id == m.ID {
				g.Saved = append(g.Saved[:i:i], g.Saved[i+1:]...)
				break
			}
		}
		chain.Emit("MarketPruned", "market", strconv.Itoa(m.ID))
	}
	return len(del)
}

func pruneSettled(actor address, max int) int {
	assertRelayer(actor)
	if max <= 0 || max > 50 {
		max = 50
	}
	return prune(max)
}

// ---- helpers -------------------------------------------------------------

// slim drops the position's move history, keeping only its parity: the
// engine reads Moves just for whose turn it is (and the FEN move number,
// which fenAt writes from the ply instead). On chain every stored Move is
// its own object, so a full history (and NewPosition's 80-move preallocation)
// cost tens of KB of storage deposit per game.
func slim(p chess.Position) chess.Position {
	if n := len(p.Moves); n%2 == 1 {
		p.Moves = []chess.Move{p.Moves[n-1]}
	} else {
		p.Moves = nil
	}
	return p
}

// fenAt encodes p with the full-move number for ply plies played.
func fenAt(p chess.Position, ply int) string {
	parts := strings.Fields(p.EncodeFEN())
	if len(parts) == 6 {
		parts[5] = strconv.Itoa(ply/2 + 1)
	}
	return strings.Join(parts, " ")
}

func logAudit(actor address, now int64, msg string) {
	auditSeq++
	audit.Set(key(auditSeq), strconv.FormatInt(now, 10)+"|"+actor.String()+"|"+msg)
	if old := auditSeq - auditKeep; old > 0 {
		audit.Remove(key(old))
	}
}

// clean keeps a conservative ASCII subset so user text is safe inside
// markdown, SVG and JSON, and trims it to max bytes.
func clean(s string, max int) string {
	var b strings.Builder
	for i := 0; i < len(s) && b.Len() < max; i++ {
		c := s[i]
		ok := (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') ||
			strings.IndexByte(" +-=.,:;%/#!?@()'", c) >= 0
		if ok {
			b.WriteByte(c)
		} else if c == '\n' || c == '\t' {
			b.WriteByte(' ')
		}
	}
	return strings.TrimSpace(b.String())
}

// gnot formats ugnot as GNOT with up to 6 decimals, without floats.
func gnot(ugnot int64) string {
	neg := ugnot < 0
	if neg {
		ugnot = -ugnot
	}
	whole := strconv.FormatInt(ugnot/1_000_000, 10)
	frac := ugnot % 1_000_000
	s := whole
	if frac != 0 {
		f := strconv.FormatInt(frac, 10)
		for len(f) < 6 {
			f = "0" + f
		}
		s += "." + strings.TrimRight(f, "0")
	}
	if neg {
		s = "-" + s
	}
	return s + " GNOT"
}
