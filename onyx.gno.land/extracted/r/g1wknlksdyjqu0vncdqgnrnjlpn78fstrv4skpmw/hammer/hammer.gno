package hammer

// Hammer — a sealed-bid auction where the winner pays the runner-up's bid plus one.
//
// Two things are easy to get wrong in an on-chain auction, and both are decided
// by what the contract refuses to accept:
//
//   * a bid must be hidden until bidding closes. If the bid is stored in the
//     clear, the last bidder simply reads the current best and adds one unit.
//     Hammer stores only sha256("hammer/v1|<len(nonce)>:<nonce>|<amount>"), so the
//     amount is not readable from state, and the contract has no Reveal path
//     before the seller closes the lot.
//   * the winner must not pay their own bid. First-price auctions reward bidding
//     below value and are strategy-dependent; Hammer settles at the second price:
//     the highest revealed bid wins and pays max(reserve, runner-up + 1). With a
//     single bidder the price is the reserve, and a tie at the top cannot bid the
//     winner up (the price is clamped to the winning bid itself).
//
// A bid that is never revealed does not exist: settlement only reads revealed
// bids, so an unrevealed high bid cannot set the price and cannot win.

import (
	"crypto/sha256"
	"strconv"

	"chain/runtime/unsafe"
)

// Lot is one item consigned to the hammer. Reserve is the price below which the
// lot is not sold.
type Lot struct {
	Seller  string
	Title   string
	Reserve int64
}

// Sealed is one commitment, before any reveal. Only the hash is stored.
type Sealed struct {
	By     string
	Commit string
}

// Revealed is a bid that has been opened and checked against its commitment.
type Revealed struct {
	By     string
	Amount int64
}

var (
	lots    []Lot
	seals   [][]Sealed
	opens   [][]Revealed
	closed  []bool
	settled []bool
	winner  []string
	price   []int64
)

func mustLot(id int) {
	if id < 0 || id >= len(lots) {
		panic("hammer: no such lot: " + strconv.Itoa(id))
	}
}

// commitOf is the only accepted commitment encoding. The scheme string keeps a
// commitment from being replayed under another contract's scheme, the nonce is
// length-prefixed so no nonce can be re-split, and the amount is written last as
// plain decimal digits.
func commitOf(nonce string, amount int64) string {
	pre := "hammer/v1|" + strconv.Itoa(len(nonce)) + ":" + nonce + "|" +
		strconv.FormatInt(amount, 10)
	b := sha256.Sum256([]byte(pre))
	return hexOf(b[:])
}

func hexOf(b []byte) string {
	const d = "0123456789abcdef"
	out := make([]byte, len(b)*2)
	for i, v := range b {
		out[i*2] = d[v>>4]
		out[i*2+1] = d[v&15]
	}
	return string(out)
}

// Consign lists an item and returns its lot id. The seller is the caller; the
// reserve is the lowest price that clears.
func Consign(cur realm, title string, reserve int64) int {
	if title == "" {
		panic("hammer: empty title")
	}
	if reserve < 0 {
		panic("hammer: negative reserve")
	}
	seller := unsafe.CurrentRealm().Address().String()
	lots = append(lots, Lot{Seller: seller, Title: title, Reserve: reserve})
	seals = append(seals, nil)
	opens = append(opens, nil)
	closed = append(closed, false)
	settled = append(settled, false)
	winner = append(winner, "")
	price = append(price, 0)
	return len(lots) - 1
}

// Commit seals a bid. One commitment per address per lot: a second commitment
// from the same address would make "the bid of this address" ambiguous.
func Commit(cur realm, id int, commit string) {
	mustLot(id)
	if closed[id] {
		panic("hammer: bidding is closed")
	}
	if commit == "" {
		panic("hammer: empty commitment")
	}
	by := unsafe.CurrentRealm().Address().String()
	for j := 0; j < len(seals[id]); j++ {
		if seals[id][j].By == by {
			panic("hammer: one commitment per address per lot")
		}
	}
	seals[id] = append(seals[id], Sealed{By: by, Commit: commit})
}

// Close ends bidding. Only the seller may close; after this the only writes left
// on the lot are reveals and settlement.
func Close(cur realm, id int) {
	mustLot(id)
	if closed[id] {
		panic("hammer: lot already closed")
	}
	if unsafe.CurrentRealm().Address().String() != lots[id].Seller {
		panic("hammer: only the seller can close the lot")
	}
	closed[id] = true
}

// Reveal opens a previously sealed bid. It must be after Close and it must
// reproduce the commitment byte for byte; a wrong amount or a wrong nonce is
// rejected rather than recorded.
func Reveal(cur realm, id int, nonce string, amount int64) {
	mustLot(id)
	if !closed[id] {
		panic("hammer: reveal before close")
	}
	if settled[id] {
		panic("hammer: lot already settled")
	}
	if amount < 0 {
		panic("hammer: negative bid")
	}
	by := unsafe.CurrentRealm().Address().String()
	k := -1
	for j := 0; j < len(seals[id]); j++ {
		if seals[id][j].By == by {
			k = j
		}
	}
	if k < 0 {
		panic("hammer: no commitment from this address")
	}
	for j := 0; j < len(opens[id]); j++ {
		if opens[id][j].By == by {
			panic("hammer: already revealed")
		}
	}
	if commitOf(nonce, amount) != seals[id][k].Commit {
		panic("hammer: reveal does not match the commitment")
	}
	opens[id] = append(opens[id], Revealed{By: by, Amount: amount})
}

// Settle fixes the outcome. Anyone may call it once the lot is closed; it reads
// only revealed bids. Highest revealed bid wins; the price is the reserve, or
// one unit above the second-highest revealed bid, whichever is higher, and never
// more than the winning bid itself (a tie at the top cannot bid the winner up).
func Settle(cur realm, id int) {
	mustLot(id)
	if !closed[id] {
		panic("hammer: settle before close")
	}
	if settled[id] {
		panic("hammer: lot already settled")
	}
	best := int64(-1)
	second := int64(-1)
	who := ""
	for j := 0; j < len(opens[id]); j++ {
		a := opens[id][j].Amount
		if a > best {
			second = best
			best = a
			who = opens[id][j].By
		} else if a > second {
			second = a
		}
	}
	settled[id] = true
	if best < 0 || best < lots[id].Reserve {
		// no revealed bid, or the best one did not clear the reserve
		return
	}
	p := lots[id].Reserve
	if second+1 > p {
		p = second + 1
	}
	if p > best {
		p = best
	}
	winner[id] = who
	price[id] = p
}

// ---- reads ----------------------------------------------------------------

func LotCount() int { return len(lots) }

func SellerOf(id int) string {
	if id < 0 || id >= len(lots) {
		return ""
	}
	return lots[id].Seller
}

func TitleOf(id int) string {
	if id < 0 || id >= len(lots) {
		return ""
	}
	return lots[id].Title
}

func ReserveOf(id int) int64 {
	if id < 0 || id >= len(lots) {
		return 0
	}
	return lots[id].Reserve
}

func IsClosed(id int) bool {
	if id < 0 || id >= len(lots) {
		return false
	}
	return closed[id]
}

func IsSettled(id int) bool {
	if id < 0 || id >= len(lots) {
		return false
	}
	return settled[id]
}

func SealCount(id int) int {
	if id < 0 || id >= len(lots) {
		return 0
	}
	return len(seals[id])
}

func SealOf(id, j int) string {
	if id < 0 || id >= len(lots) || j < 0 || j >= len(seals[id]) {
		return ""
	}
	return seals[id][j].Commit
}

func SealBy(id, j int) string {
	if id < 0 || id >= len(lots) || j < 0 || j >= len(seals[id]) {
		return ""
	}
	return seals[id][j].By
}

func RevealCount(id int) int {
	if id < 0 || id >= len(lots) {
		return 0
	}
	return len(opens[id])
}

func BidOf(id, j int) int64 {
	if id < 0 || id >= len(lots) || j < 0 || j >= len(opens[id]) {
		return 0
	}
	return opens[id][j].Amount
}

func BidderOf(id, j int) string {
	if id < 0 || id >= len(lots) || j < 0 || j >= len(opens[id]) {
		return ""
	}
	return opens[id][j].By
}

func WinnerOf(id int) string {
	if id < 0 || id >= len(lots) {
		return ""
	}
	return winner[id]
}

func PriceOf(id int) int64 {
	if id < 0 || id >= len(lots) {
		return 0
	}
	return price[id]
}

// CommitOf lets a bidder compute the commitment the contract will accept, from
// the same code path that checks it.
func CommitOf(nonce string, amount int64) string { return commitOf(nonce, amount) }

// ---- view -----------------------------------------------------------------

func Render(path string) string {
	s := "# Hammer\n\n"
	s += "A sealed-bid auction settled at the second price. Bids are stored as hashes;\n"
	s += "after the seller closes the lot each bidder reveals nonce and amount, the\n"
	s += "highest revealed bid wins, and the winner pays the runner-up's bid plus one\n"
	s += "(or the reserve, if that is higher).\n\n"
	s += "* lots: " + strconv.Itoa(len(lots)) + "\n\n"
	if len(lots) == 0 {
		s += "No lots yet.\n"
		return s
	}
	if path != "" {
		id, err := strconv.Atoi(path)
		if err != nil || id < 0 || id >= len(lots) {
			s += "No lot `" + path + "`.\n"
			return s
		}
		s += lotSection(id)
		return s
	}
	s += "| lot | title | reserve | state | sealed | revealed | winner | price |\n"
	s += "| --- | --- | --- | --- | --- | --- | --- | --- |\n"
	for id := 0; id < len(lots); id++ {
		s += "| " + strconv.Itoa(id) + " | " + lots[id].Title + " | " +
			strconv.FormatInt(lots[id].Reserve, 10) + " | " + stateOf(id) + " | " +
			strconv.Itoa(len(seals[id])) + " | " + strconv.Itoa(len(opens[id])) + " | " +
			shortOf(winner[id]) + " | " + strconv.FormatInt(price[id], 10) + " |\n"
	}
	s += "\nOnly revealed bids are read at settlement: an unrevealed bid neither wins\n"
	s += "nor sets the price.\n"
	return s
}

func lotSection(id int) string {
	s := "## lot " + strconv.Itoa(id) + " — " + lots[id].Title + "\n\n"
	s += "* seller: " + lots[id].Seller + "\n"
	s += "* reserve: " + strconv.FormatInt(lots[id].Reserve, 10) + "\n"
	s += "* state: " + stateOf(id) + "\n"
	s += "* sealed bids: " + strconv.Itoa(len(seals[id])) + "\n"
	s += "* revealed bids: " + strconv.Itoa(len(opens[id])) + "\n\n"
	if len(seals[id]) > 0 {
		s += "| sealed by | commitment |\n| --- | --- |\n"
		for j := 0; j < len(seals[id]); j++ {
			s += "| " + shortOf(seals[id][j].By) + " | " + seals[id][j].Commit + " |\n"
		}
		s += "\n"
	}
	if len(opens[id]) > 0 {
		s += "| revealed by | bid |\n| --- | --- |\n"
		for j := 0; j < len(opens[id]); j++ {
			s += "| " + shortOf(opens[id][j].By) + " | " +
				strconv.FormatInt(opens[id][j].Amount, 10) + " |\n"
		}
		s += "\n"
	}
	if settled[id] {
		if winner[id] == "" {
			s += "Settled: passed in (no revealed bid cleared the reserve).\n"
		} else {
			s += "Settled: winner " + winner[id] + " pays " +
				strconv.FormatInt(price[id], 10) + " — the runner-up's bid plus one.\n"
		}
	}
	return s
}

func stateOf(id int) string {
	if settled[id] {
		if winner[id] == "" {
			return "passed in"
		}
		return "sold"
	}
	if closed[id] {
		return "closed, revealing"
	}
	return "open for sealed bids"
}

func shortOf(a string) string {
	if len(a) <= 12 {
		return a
	}
	return a[:6] + "…" + a[len(a)-4:]
}

