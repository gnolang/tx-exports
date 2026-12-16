package kibitz

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strings"
	"time"
)

// Public entry points (MsgCall). Each one is a thin wrapper: identity comes
// from cur.Previous(), coins from the call's send envelope, time from the
// block. All logic lives in logic.gno.

func now() int64 { return time.Now().Unix() }

// caller returns the address calling into the realm.
func caller(cur realm) address { return cur.Previous().Address() }

// received returns the ugnot attached to a direct wallet call. The send
// envelope is shared along the call chain, so it is only trusted for
// direct user calls (see chain/runtime/unsafe docs).
func received(cur realm) int64 {
	if !cur.Previous().IsUserCall() {
		panic("kibitz: call this directly from a wallet")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != denom || sent[0].Amount <= 0 {
		panic("kibitz: attach a single ugnot amount")
	}
	return sent[0].Amount
}

// noCoins rejects attached coins on calls that do not take payment, so
// nobody locks funds in the realm by mistake (the tx reverts instead).
func noCoins(cur realm) {
	if cur.Previous().IsUserCall() && len(unsafe.OriginSend()) > 0 {
		panic("kibitz: this call does not take coins")
	}
}

func pay(cur realm, to address, amount int64) {
	banker.NewBanker(banker.BankerTypeRealmSend, cur).
		SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin(denom, amount)))
}

// ---- bettors -----------------------------------------------------------

// Bet stakes the attached ugnot on outcome (0..2 = candidate moves, 3 = Other).
func Bet(cur realm, marketID, outcome int) {
	placeBet(caller(cur), marketID, outcome, received(cur), now())
}

// Claim pays out your winnings (or refund) for a settled market.
func Claim(cur realm, marketID int) int64 {
	noCoins(cur)
	to := caller(cur)
	amount := claim(to, marketID) // effects first
	pay(cur, to, amount)          // then the interaction
	return amount
}

// Payout sends the winnings (or refunds) of a settled market to up to max
// bettors who have not been paid yet (max 0 = all). Anyone can call it; each
// payment goes to its own bettor. Call again until it returns 0.
func Payout(cur realm, marketID, max int) int {
	noCoins(cur)
	ps := payout(marketID, max) // effects first
	for _, p := range ps {
		pay(cur, p.To, p.Amount) // then the interactions
	}
	return len(ps)
}

// Resolve settles a reported market after its dispute window. Anyone can call it.
func Resolve(cur realm, marketID int) {
	noCoins(cur)
	resolveMarket(marketID, now())
}

// Dispute claims the reported move was wrong; attach the dispute bond.
func Dispute(cur realm, marketID int, uci string) {
	openDispute(caller(cur), marketID, uci, received(cur), now())
}

// SetName sets your display name on the leaderboard.
func SetName(cur realm, name string) {
	noCoins(cur)
	setName(caller(cur), name)
}

// ---- relayer -----------------------------------------------------------

// CreateGame starts tracking a game. startPly and windowSec use the
// defaults when 0. Returns the game id.
func CreateGame(cur realm, label, mode, white, black string, startPly, windowSec int) int {
	noCoins(cur)
	return createGame(caller(cur), label, mode, white, black, startPly, int64(windowSec), now())
}

// OpenMarket opens betting on the next ply. candidatesUCI and candidatesSAN
// are comma-separated, in the same order (e.g. "g1f3,e2e4" / "Nf3,e4").
func OpenMarket(cur realm, gameID, ply int, fen, candidatesUCI, candidatesSAN string) int {
	noCoins(cur)
	return openMarket(caller(cur), gameID, ply, fen, splitList(candidatesUCI), splitList(candidatesSAN), now(), runtime.ChainHeight())
}

// ReportMove reports the real move for ply (UCI, with SAN for display) and
// when it was played (unix seconds; 0 if unknown).
func ReportMove(cur realm, gameID, ply int, uci, san string, playedAt int64) {
	noCoins(cur)
	reportMove(caller(cur), gameID, ply, uci, san, playedAt, now())
}

// Prune deletes up to max settled, fully paid markets (relayer only; their
// history stays in the game). Returns how many it deleted.
func Prune(cur realm, max int) int {
	noCoins(cur)
	return pruneSettled(caller(cur), max)
}

// EndGame finishes a game with its result (1-0, 0-1, 1/2-1/2 or *).
func EndGame(cur realm, gameID int, result string) {
	noCoins(cur)
	endGame(caller(cur), gameID, result, now())
}

// ---- admin -------------------------------------------------------------

func SetRelayer(cur realm, addr address) {
	noCoins(cur)
	setRelayer(caller(cur), addr, now())
}

func TransferAdmin(cur realm, addr address) {
	noCoins(cur)
	transferAdmin(caller(cur), addr, now())
}

func SetParams(cur realm, betWindowSec, disputeWindowSec, minBet, maxBet, disputeBond, defaultStartPly, feeBps int) {
	noCoins(cur)
	setParams(caller(cur), Params{
		BetWindowSec: int64(betWindowSec), DisputeWindowSec: int64(disputeWindowSec),
		MinBet: int64(minBet), MaxBet: int64(maxBet), DisputeBond: int64(disputeBond),
		DefaultStartPly: defaultStartPly, FeeBps: int64(feeBps),
	}, now())
}

func SetPaused(cur realm, v bool) {
	noCoins(cur)
	setPaused(caller(cur), v, now())
}

// SetReplayBets allows or forbids bets on replayed games (off on mainnet).
func SetReplayBets(cur realm, v bool) {
	noCoins(cur)
	setReplayBets(caller(cur), v, now())
}

func VoidMarket(cur realm, marketID int, reason string) {
	noCoins(cur)
	adminVoidMarket(caller(cur), marketID, reason, now())
}

// DecideDispute upholds or rejects a dispute; an upheld disputer gets the
// bond back.
func DecideDispute(cur realm, marketID int, uphold bool) {
	noCoins(cur)
	to, amount := decideDispute(caller(cur), marketID, uphold, now())
	if amount > 0 {
		pay(cur, to, amount)
	}
}

func splitList(s string) []string {
	var out []string
	for _, p := range strings.Split(s, ",") {
		if p = strings.TrimSpace(p); p != "" {
			out = append(out, p)
		}
	}
	return out
}
