// METEOR RUSH leaderboard realm v2 (Onyx testnet).
// CODE + TESTS + ESTIMATE ONLY. NOT DEPLOYED. Live realm is v1
// (.../meteor); this would deploy as .../meteor2 and the frontend
// would switch REALM_PKGPATH to it and drop the player argument.
//
// v2 change: SubmitScore takes NO player address. The player is the
// tx caller (cur.Previous().Address(), must be a user tx). A signed
// tx can only record a score under its own signer, so impersonation
// is gone. The SCORE itself is still client-reported: v2 proves who
// signed, not that the run happened. True run verification needs a
// replay commitment or a server check, out of scope here.
// Package path is set at deploy time (gno.land/r/<deploy-address>/meteor2).
//
// Phase 7 adds two paid features, same caller + payment pattern as
// Arena Fantasy (live, proven): BuyCharacter (Raven 50 GNOT, Zero
// 100 GNOT, Astra free) and PayContinue (10 GNOT buys one continue
// credit, spent by resuming a lost run at the same level). Payments
// are verified with unsafe.OriginSend() paired with
// cur.Previous().IsUserCall(), per the stdlib security guidance:
// IsUserCall is true only for a direct EOA call, where the -send
// coins are guaranteed to have landed at this realm.
package meteor2

import (
	"chain"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/nt/ufmt/v0"
)

const (
	maxBoard = 10
	maxScore = 1000000
	// Phase 7 prices, in ugnot (1 GNOT = 1,000,000 ugnot).
	priceRaven    = 50_000_000 // 50 GNOT
	priceZero     = 100_000_000 // 100 GNOT
	continuePrice = 10_000_000 // 10 GNOT per continue
)

// scoreEntry is one run on a board.
type scoreEntry struct {
	Player    string
	Score     int
	Character string
	DayID     string // "" for classic runs, "METEOR-YYYY-MM-DD" for daily
}

var (
	top   []scoreEntry
	daily map[string][]scoreEntry
	// Phase 7: paid characters. owned[address][character] is true
	// once that address bought the character. Astra is free and is
	// never stored here; Owns() answers true for astra always.
	owned map[string]map[string]bool
	// Phase 7: continue credits. continues[address] counts paid
	// continues not yet spent. The app resumes the run right after
	// the PayContinue tx lands; the count is the audit trail (and
	// lets a refresh offer the credit again instead of losing it).
	continues map[string]int
)

func init() {
	daily = make(map[string][]scoreEntry)
	owned = make(map[string]map[string]bool)
	continues = make(map[string]int)
}

// validCharacter reports whether c is one of the three playable characters.
func validCharacter(c string) bool {
	return c == "astra" || c == "raven" || c == "zero"
}

// validDayID reports whether d is empty (classic) or a daily id
// ("METEOR-2026-11-30").
func validDayID(d string) bool {
	if d == "" {
		return true
	}
	if len(d) != 17 || !strings.HasPrefix(d, "METEOR-") {
		return false
	}
	for i, c := range d[7:] {
		if i == 4 || i == 7 {
			if c != '-' {
				return false
			}
		} else if c < '0' || c > '9' {
			return false
		}
	}
	return true
}

// upsert keeps only a player's best score on a board, sorted best
// first and capped at maxBoard entries.
func upsert(board []scoreEntry, e scoreEntry) []scoreEntry {
	for i, old := range board {
		if old.Player == e.Player {
			if e.Score <= old.Score {
				return board // already have this or better
			}
			board[i] = e
			return sortBoard(board)
		}
	}
	board = append(board, e)
	return sortBoard(board)
}

// sortBoard orders best first and trims to maxBoard entries.
func sortBoard(board []scoreEntry) []scoreEntry {
	for i := 1; i < len(board); i++ {
		for j := i; j > 0 && board[j].Score > board[j-1].Score; j-- {
			board[j], board[j-1] = board[j-1], board[j]
		}
	}
	if len(board) > maxBoard {
		board = board[:maxBoard]
	}
	return board
}

// SubmitScore records a run under the TX CALLER's address. The
// caller is read on chain, never from an argument, so a signed tx
// can only record a score for its own signer. dayID is "" for a
// classic run or "METEOR-YYYY-MM-DD" for a daily run.
func SubmitScore(cur realm, score int, character string, dayID string) {
	if !cur.Previous().IsUserCall() {
		panic("submit must come from a user tx")
	}
	submitScore(cur.Previous().Address().String(), score, character, dayID)
}

// submitScore is the internal, testable core: validate + keep only a
// player's best score per board. Unit tests call this directly with
// explicit addresses (the same pattern as the Tap Dojo battle2
// tests); a unit test cannot be a tx, so the caller binding in
// SubmitScore above is proven by code review and must be proven live
// after deploy (first real submit must land under the wallet's own
// address).
func submitScore(player string, score int, character string, dayID string) {
	if player == "" || len(player) > 64 {
		panic("invalid player")
	}
	if score <= 0 || score > maxScore {
		panic("invalid score")
	}
	if !validCharacter(character) {
		panic("invalid character")
	}
	if !validDayID(dayID) {
		panic("invalid day id")
	}
	if dayID == "" {
		top = upsert(top, scoreEntry{player, score, character, ""})
		return
	}
	board := daily[dayID]
	daily[dayID] = upsert(board, scoreEntry{player, score, character, dayID})
}

// mustExactPayment panics unless the sent coins are exactly `want`
// ugnot and nothing else (Arena Fantasy pattern, live).
func mustExactPayment(sent chain.Coins, want int64) {
	if len(sent) != 1 || sent[0].Denom != "ugnot" || sent[0].Amount != want {
		panic(ufmt.Sprintf("payment must be exactly %d ugnot", want))
	}
}

// characterPrice returns the price of a paid character. Astra is
// free, so it has no price here; buying it panics in buyCharacter.
func characterPrice(character string) (int64, bool) {
	if character == "raven" {
		return priceRaven, true
	}
	if character == "zero" {
		return priceZero, true
	}
	return 0, false
}

// BuyCharacter sells Raven (50 GNOT) or Zero (100 GNOT) to the tx
// caller. Astra is free and cannot be bought. The payment must be
// exactly the price, sent with the call.
func BuyCharacter(cur realm, character string) {
	runtime.AssertOriginCall()
	if !cur.Previous().IsUserCall() {
		panic("must be called directly by a user")
	}
	buyCharacter(cur.Previous().Address().String(), character, unsafe.OriginSend())
}

// buyCharacter is the internal, testable core: validate + record
// ownership. Unit tests call this directly with explicit addresses
// and coin values; the caller binding + payment check in
// BuyCharacter above are proven by code review and must be proven
// live after deploy (first real buy must land under the wallet's
// own address, with the exact price).
func buyCharacter(player string, character string, sent chain.Coins) {
	if player == "" || len(player) > 64 {
		panic("invalid player")
	}
	if character == "astra" {
		panic("astra is free")
	}
	price, listed := characterPrice(character)
	if !listed {
		panic("invalid character")
	}
	if Owns(player, character) {
		panic("already owned")
	}
	mustExactPayment(sent, price)
	if owned[player] == nil {
		owned[player] = make(map[string]bool)
	}
	owned[player][character] = true
}

// PayContinue buys one continue credit for 10 GNOT, sent with the
// call. The app resumes the lost run at the same level right after
// this tx lands; the credit count is the on-chain record.
func PayContinue(cur realm) {
	runtime.AssertOriginCall()
	if !cur.Previous().IsUserCall() {
		panic("must be called directly by a user")
	}
	payContinue(cur.Previous().Address().String(), unsafe.OriginSend())
}

// payContinue is the internal, testable core.
func payContinue(player string, sent chain.Coins) {
	if player == "" || len(player) > 64 {
		panic("invalid player")
	}
	mustExactPayment(sent, continuePrice)
	continues[player] += 1
}

// Owns reports whether an address can play a character. Astra is
// free for everyone; Raven and Zero need a BuyCharacter first.
func Owns(addr string, character string) bool {
	if character == "astra" {
		return true
	}
	if !validCharacter(character) {
		return false
	}
	return owned[addr] != nil && owned[addr][character]
}

// ContinueCredits returns how many paid continues an address holds.
func ContinueCredits(addr string) int {
	return continues[addr]
}

// GetTop returns the all-time top 10 (best first).
func GetTop() []scoreEntry {
	return top
}

// GetDaily returns the top 10 for one daily challenge day (best first).
func GetDaily(dayID string) []scoreEntry {
	return daily[dayID]
}

// Render prints a board as plain text.
// "" -> all-time top 10; "daily/METEOR-YYYY-MM-DD" -> that day's top 10.
// "owns/<address>/<character>" -> "yes" or "no".
// "continues/<address>" -> the continue credit count.
func Render(path string) string {
	if path == "" {
		return renderBoard("Meteor Rush leaderboard", top)
	}
	if strings.HasPrefix(path, "daily/") {
		dayID := path[len("daily/"):]
		if !validDayID(dayID) {
			return "bad day id, use METEOR-YYYY-MM-DD"
		}
		return renderBoard("Daily board "+dayID, daily[dayID])
	}
	if strings.HasPrefix(path, "owns/") {
		rest := path[len("owns/"):]
		parts := strings.Split(rest, "/")
		if len(parts) != 2 || parts[0] == "" || !validCharacter(parts[1]) {
			return "bad owns path, use owns/<address>/<character>"
		}
		if Owns(parts[0], parts[1]) {
			return "yes"
		}
		return "no"
	}
	if strings.HasPrefix(path, "continues/") {
		addr := path[len("continues/"):]
		if addr == "" {
			return "bad continues path, use continues/<address>"
		}
		return strconv.Itoa(ContinueCredits(addr))
	}
	return "Meteor Rush leaderboard\n\nPaths:\n  (empty) all-time top 10\n  daily/METEOR-YYYY-MM-DD that day's top 10\n  owns/<address>/<character> yes or no\n  continues/<address> continue credits"
}

func renderBoard(title string, board []scoreEntry) string {
	out := title + "\n"
	if len(board) == 0 {
		return out + "No runs yet. Be the first.\n"
	}
	for i, e := range board {
		out += strconv.Itoa(i+1) + ". " + e.Player + " " + strconv.Itoa(e.Score) + " " + e.Character + "\n"
	}
	return out
}
