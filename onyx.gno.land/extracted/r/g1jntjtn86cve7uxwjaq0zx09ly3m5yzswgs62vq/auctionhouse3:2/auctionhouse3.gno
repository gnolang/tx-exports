// Package auctionhouse implements a sealed-bid, second-price auction as a
// Gno realm — the procurement variant of William Vickrey's 1961 mechanism,
// and the mechanism this project is named after.
//
// A sponsor escrows a payout ceiling and describes a task. Bidders seal
// their price by publishing only hash(bid|salt) — the same commit-in-secret
// primitive as the field observation seal. After the commit window closes,
// bids are cracked open together in a reveal window: nobody can tailor a
// bid to what they saw. At settlement, the lowest bid wins and is paid the
// second-lowest bid, so bidding your honest cost is the dominant strategy.
//
// The lifecycle, in block heights:
//
//	Create  ── commit window (h <= commitEnd) ── reveal window (h <= revealEnd) ── Close (anyone)
//
// Money moves by rule, not by operator goodwill:
//
//   - the winner is paid min(secondLowest, escrow) from the sponsor's escrow
//   - every validly revealed bidder gets their deposit back
//   - a committed bid that never validly reveals forfeits its deposit to the
//     sponsor — griefing has a price
//   - the sponsor receives everything left over
//
// All settlement state is deterministic on-chain state; there are no
// oracles, no keepers and no operator keys in the settlement path. Anyone
// may call Close once the reveal window is over.
package auctionhouse3

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

// denom is the only settlement currency. One GNOT is 10^6 ugnot.
const denom = "ugnot"

// minSaltLen keeps commitments brute-force resistant: the bid space is small
// (integer ugnot amounts), so the salt must carry the entropy.
const minSaltLen = 16

// maxDescription bounds board spam.
const maxDescription = 280

// maxBiddersPerAuction bounds the bid map per auction: unbounded growth is a
// storage-rent griefing vector on mainnet (audit pattern A6).
const maxBiddersPerAuction = 64

// minimum sane phase lengths, in blocks.
const minPhaseBlocks = 1

// Phase names, also used by Render.
const (
	phaseCommit = "commit"
	phaseReveal = "reveal"
	phaseClose  = "closing" // reveal window over, awaiting Close
	phaseDone   = "settled"
)

var (
	auctions avl.Tree // id (decimal string) -> *Auction
	counter  int
)

// Bid is one sealed bid and its bond.
type Bid struct {
	bidder     address
	commitment string // hex sha256(strconv(amount) + "|" + salt)
	deposit    int64  // ugnot bonded at commit time
	revealed   bool
	amount     int64 // revealed price, valid only once revealed is true
	revealKey  string
}

// Auction is one procurement auction.
type Auction struct {
	id          int
	description string
	sponsor     address
	escrow      int64 // sponsor's payout ceiling, in ugnot
	depositMin  int64 // minimum bid bond, in ugnot
	commitEnd   int64 // last height at which commits are accepted
	revealEnd   int64 // last height at which reveals are accepted
	status      string

	bids map[string]*Bid // bidder address string -> bid

	// Settlement results, set once by Close.
	winner    address // empty address if no valid reveal
	winPaid   int64   // what the winner actually received
	forfeited int64   // deposits taken from non-revealing bidders
	refunded  int64   // escrow remainder returned to the sponsor
}

// ---------------------------------------------------------------------------
// Crossing functions (the public surface)
// ---------------------------------------------------------------------------

// CreateAuction opens an auction. The sponsor must attach the payout
// ceiling with -send (ugnot): it is escrowed inside the realm until
// settlement. commitBlocks and revealBlocks are window lengths in blocks.
func CreateAuction(cur realm, description string, commitBlocks, revealBlocks int64, depositMin int64) (int, string) {
	requireUserCall(cur)
	h := runtime.ChainHeight()

	description = strings.TrimSpace(description)
	require(len(description) > 0, "description must not be empty")
	require(len(description) <= maxDescription, ufmt.Sprintf("description longer than %d chars", maxDescription))
	require(commitBlocks >= minPhaseBlocks, "commit window too short")
	require(revealBlocks >= minPhaseBlocks, "reveal window too short")
	require(depositMin >= 1, "depositMin must be at least 1 ugnot")

	sponsor := cur.Previous().Address()
	sent := unsafe.OriginSend()
	require(len(sent) > 0, "attach the payout ceiling with -send (ugnot)")
	escrow := requireSingleUgnot(sent)
	require(escrow > 0, "escrow must be positive")

	a := &Auction{
		id:          counter + 1,
		description: description,
		sponsor:     sponsor,
		escrow:      escrow,
		depositMin:  depositMin,
		commitEnd:   h + commitBlocks,
		revealEnd:   h + commitBlocks + revealBlocks,
		status:      phaseCommit,
		bids:        make(map[string]*Bid),
	}

	counter++
	auctions.Set(strconv.Itoa(counter), a)
	chain.Emit("auction_created",
		"id", strconv.Itoa(counter),
		"sponsor", sponsor.String(),
		"escrow_ugnot", strconv.FormatInt(escrow, 10),
		"commit_end", strconv.FormatInt(a.commitEnd, 10),
		"reveal_end", strconv.FormatInt(a.revealEnd, 10))
	return counter, ufmt.Sprintf("auction #%d created: ceiling %s, commits close at height %d, reveals close at height %d",
		a.id, gnot(a.escrow), a.commitEnd, a.revealEnd)
}

// CommitBid seals a price. The bidder attaches a bond with -send (ugnot, at
// least the auction's depositMin) and publishes only the hex commitment
// sha256(strconv(amount) + "|" + salt). Use a high-entropy salt — the salt
// carries all the secrecy. One sealed bid per address; a committed bid that
// never validly reveals forfeits its bond.
func CommitBid(cur realm, id int, commitment string) {
	requireUserCall(cur)
	a := mustGet(id)
	h := runtime.ChainHeight()

	require(a.phaseAt(h) == phaseCommit, "commit window closed")

	commitment = strings.ToLower(strings.TrimSpace(commitment))
	require(isHex64(commitment), "commitment must be 64 hex characters")

	bidder := cur.Previous().Address()
	require(bidder != a.sponsor, "sponsor may not bid in their own auction")
	key := bidder.String()
	require(a.bids[key] == nil, "one sealed bid per address")
	require(len(a.bids) < maxBiddersPerAuction, ufmt.Sprintf("bidder cap reached (%d per auction)", maxBiddersPerAuction))

	deposit := requireSingleUgnot(unsafe.OriginSend())
	require(deposit >= a.depositMin,
		ufmt.Sprintf("bond too small: attach at least %d ugnot", a.depositMin))

	a.bids[key] = &Bid{
		bidder:     bidder,
		commitment: commitment,
		deposit:    deposit,
	}
	chain.Emit("bid_committed",
		"auction", strconv.Itoa(id),
		"bidder", bidder.String(),
		"commitment", commitment)
}

// RevealBid cracks a seal open. amount and salt must hash to the published
// commitment; a wrong attempt panics and the seal stays sealed (the bidder
// may retry correctly within the window). The revealed price must be at
// most the sponsor's escrow, so every honest bid is payable.
func RevealBid(cur realm, id int, amount int64, salt string) {
	requireUserCall(cur)
	a := mustGet(id)
	h := runtime.ChainHeight()

	require(a.phaseAt(h) == phaseReveal, "not in the reveal window")

	bidder := cur.Previous().Address()
	key := bidder.String()
	bid := a.bids[key]
	require(bid != nil, "no sealed bid from this address")
	require(!bid.revealed, "already revealed")

	require(len(salt) >= minSaltLen, ufmt.Sprintf("salt shorter than %d chars", minSaltLen))
	require(amount >= 1, "bid must be positive")
	require(amount <= a.escrow, "bid above the sponsor's escrow")

	got := commitmentOf(amount, salt)
	require(got == bid.commitment, "reveal does not match the seal")

	bid.revealed = true
	bid.amount = amount
	bid.revealKey = key
	chain.Emit("bid_revealed",
		"auction", strconv.Itoa(id),
		"bidder", bidder.String(),
		"amount_ugnot", strconv.FormatInt(amount, 10))
}

// Close settles an auction after the reveal window. Anyone may call it —
// settlement is a rule, not a privilege. The lowest revealed price wins,
// ties broken by the lexicographically smaller bidder address (deterministic).
// The winner is paid the second-lowest price (their own price if they were
// the only valid reveal), capped by the escrow. Valid revealers get their
// bonds back; silent seals forfeit theirs to the sponsor; the sponsor
// receives the leftover escrow.
func Close(cur realm, id int) string {
	require(cur.IsCurrent(), "unauthorized: cur is not the caller's live realm")
	a := mustGet(id)
	h := runtime.ChainHeight()
	require(a.status != phaseDone, "already settled")
	require(a.phaseAt(h) == phaseClose, "reveal window not over yet")

	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	pkgAddr := cur.Address()

	// Gather valid reveals, lowest first; ties -> smaller address string.
	type revealed struct {
		key    string
		bidder address
		amount int64
		deposit int64
	}
	var rs []revealed
	for key, bid := range a.bids {
		if bid.revealed {
			rs = append(rs, revealed{key, bid.bidder, bid.amount, bid.deposit})
		}
	}
	// Lowest revealed price first; ties broken by the smaller bidder
	// address string, so settlement is deterministic. Insertion sort:
	// bid sets are small and on-chain clarity beats cleverness.
	for i := 1; i < len(rs); i++ {
		for j := i; j > 0; j-- {
			if rs[j].amount > rs[j-1].amount {
				break
			}
			if rs[j].amount == rs[j-1].amount && rs[j].key > rs[j-1].key {
				break
			}
			rs[j], rs[j-1] = rs[j-1], rs[j]
		}
	}

	var pay int64
	if len(rs) > 0 {
		pay = rs[0].amount
		if len(rs) > 1 {
			pay = rs[1].amount // second price
		}
		if pay > a.escrow {
			pay = a.escrow
		}
	}

	// Winner paid, valid revealers' bonds returned.
	if len(rs) > 0 {
		winner := rs[0]
		a.winner = winner.bidder
		a.winPaid = pay
		b.SendCoins(pkgAddr, winner.bidder, ugnot(pay))
	}
	for _, r := range rs {
		b.SendCoins(pkgAddr, r.bidder, ugnot(r.deposit))
	}

	// Silent seals forfeit their bonds to the sponsor.
	for _, bid := range a.bids {
		if !bid.revealed {
			a.forfeited += bid.deposit
		}
	}

	// Leftover escrow (and forfeits) back to the sponsor.
	a.refunded = a.escrow - pay
	b.SendCoins(pkgAddr, a.sponsor, ugnot(a.refunded+a.forfeited))

	a.status = phaseDone
	chain.Emit("auction_settled",
		"auction", strconv.Itoa(id),
		"winner", a.winner.String(),
		"paid_ugnot", strconv.FormatInt(pay, 10),
		"forfeited_ugnot", strconv.FormatInt(a.forfeited, 10),
		"refunded_ugnot", strconv.FormatInt(a.refunded, 10))
	return a.settlementLine()
}

// ---------------------------------------------------------------------------
// Read helpers (non-crossing; safe to call from queries and other realms)
// ---------------------------------------------------------------------------

// Describe returns a human summary of an auction for any caller.
func Describe(id int) string {
	a, ok := auctions.Get(strconv.Itoa(id)).(*Auction)
	if !ok {
		return "no such auction"
	}
	return a.String()
}

// PhaseOf reports an auction's phase at the current height.
func PhaseOf(id int) string {
	a, ok := auctions.Get(strconv.Itoa(id)).(*Auction)
	if !ok {
		return "no such auction"
	}
	return a.phaseAt(runtime.ChainHeight())
}

// Count returns how many auctions exist.
func Count() int {
	return counter
}

// ---------------------------------------------------------------------------
// Rendering (gnoweb)
// ---------------------------------------------------------------------------

const (
	filmURL = "https://youtu.be/LL6YIwrm9B0"
	repoURL = "https://github.com/sneldao/vickrey"
)

// Render draws the auction house. "" is the board; "N" is auction N.
func Render(path string) string {
	path = strings.TrimPrefix(path, "/")
	h := runtime.ChainHeight()

	if path == "" {
		return renderBoard(h)
	}
	id, err := strconv.Atoi(path)
	if err != nil {
		return "404: not an auction id"
	}
	a, ok := auctions.Get(path).(*Auction)
	if !ok || a.id != id {
		return "404: no such auction"
	}
	return a.renderDetail(h)
}

func renderBoard(h int64) string {
	var b strings.Builder
	b.WriteString("# The Auction House\n")
	b.WriteString("### Sealed bids. Second price. Money moves by rule.\n\n")
	b.WriteString("A sponsor escrows a payout ceiling and describes a task. Bidders seal a price — ")
	b.WriteString("publishing only `sha256(\"<amount>|<salt>\")` and a bond. When the wax cracks ")
	b.WriteString("the bids open together; the lowest bid wins and is paid the **second-lowest**, ")
	b.WriteString("so bidding your honest cost is the winning strategy. Silent seals forfeit their ")
	b.WriteString("bonds. There is no operator and no admin key: anyone may settle.\n\n")
	b.WriteString(ufmt.Sprintf("[Demo film](%s) · [Source + tests](%s) · Onyx testnet · height %d\n\n", filmURL, repoURL, h))

	// Live auctions first: activity is the invitation.
	var liveRows []string
	auctions.IterateByOffset(0, auctions.Size(), func(_ string, value any) bool {
		a := value.(*Auction)
		if ph := a.phaseAt(h); ph == phaseCommit || ph == phaseReveal {
			rev := 0
			for _, bid := range a.bids {
				if bid.revealed {
					rev++
				}
			}
			liveRows = append(liveRows, ufmt.Sprintf("- **[Auction #%d](:%d)** — %s · **%s** · ceiling %s · %d sealed, %d revealed · closes at height %d\n",
				a.id, a.id, mdEscape(a.description), a.phaseStamp(h), gnot(a.escrow), len(a.bids), rev, a.phaseEnds(h)))
		}
		return false
	})
	if len(liveRows) > 0 {
		b.WriteString("## Live now\n\n")
		for _, row := range liveRows {
			b.WriteString(row)
		}
		b.WriteString("\n")
	}

	b.WriteString("## Auctions\n\n")
	size := auctions.Size()
	if size == 0 {
		return b.String() + "No auctions yet. Be the first sponsor: `CreateAuction` with `-send` (the escrow ceiling)."
	}
	b.WriteString("| # | Task | Phase | Ceiling | Seals | Revealed |\n")
	b.WriteString("|---|------|-------|---------|-------|----------|\n")
	start := 0
	if size > 20 {
		start = size - 20
	}
	var rows []string
	auctions.IterateByOffset(start, size-start, func(_ string, value any) bool {
		a := value.(*Auction)
		rev := 0
		for _, bid := range a.bids {
			if bid.revealed {
				rev++
			}
		}
		rows = append(rows, ufmt.Sprintf("| [%d](:%d) | %s | %s | %s | %d | %d |\n",
			a.id, a.id, mdEscape(a.description), a.phaseStamp(h), gnot(a.escrow), len(a.bids), rev))
		return false
	})
	for i := len(rows) - 1; i >= 0; i-- {
		b.WriteString(rows[i])
	}

	b.WriteString(takePartBlock())
	return b.String()
}

func (a *Auction) renderDetail(h int64) string {
	var b strings.Builder
	b.WriteString(ufmt.Sprintf("# Auction #%d — %s\n\n", a.id, mdEscape(a.description)))
	b.WriteString(ufmt.Sprintf("**%s** — %s\n\n", a.phaseAt(h), a.phaseGloss(h)))
	b.WriteString("| | |\n|---|---|\n")
	b.WriteString(ufmt.Sprintf("| Sponsor | `%s` |\n", a.sponsor))
	b.WriteString(ufmt.Sprintf("| Payout ceiling | %s |\n", gnot(a.escrow)))
	b.WriteString(ufmt.Sprintf("| Minimum bond | %s |\n", gnot(a.depositMin)))
	b.WriteString(ufmt.Sprintf("| Commits close at | height %d |\n", a.commitEnd))
	b.WriteString(ufmt.Sprintf("| Reveals close at | height %d (now %d) |\n\n", a.revealEnd, h))

	b.WriteString("## Seals\n\n")
	if len(a.bids) == 0 {
		b.WriteString("No bids yet. The first seal is the start of a market.\n")
	} else {
		b.WriteString("| Bidder | Seal | Bond | State |\n")
		b.WriteString("|--------|------|------|-------|\n")
		for _, key := range sortedBidderKeys(a) {
			bid := a.bids[key]
			state := "silent"
			if bid.revealed {
				state = ufmt.Sprintf("revealed %s", gnot(bid.amount))
			}
			b.WriteString(ufmt.Sprintf("| `%s` | `%s…` | %s | %s |\n",
				bid.bidder, bid.commitment[:12], gnot(bid.deposit), state))
		}
		b.WriteString("\nA seal is a commitment: `sha256(\"<amount>|<salt>\")`. Prices exist only inside the wax until the reveal window.\n")
	}

	b.WriteString("\n## Settlement\n\n")
	if a.status == phaseDone {
		if a.winner == "" {
			b.WriteString(ufmt.Sprintf("> **Settled by rule — no winner.**\n>\n> No seal was validly opened, so every bond was forfeit to the sponsor (%s) and the escrow returned intact (%s).\n\n",
				gnot(a.forfeited), gnot(a.refunded)))
		} else {
			b.WriteString(ufmt.Sprintf("> **Settled by rule.** Winner `%s` paid **%s** — the second price.\n>\n> Forfeited bonds: %s · escrow refunded to sponsor: %s · every valid bond returned.\n\n",
				a.winner, gnot(a.winPaid), gnot(a.forfeited), gnot(a.refunded)))
		}
	} else {
		b.WriteString("Not settled yet. Once the reveal window closes, anyone may call `Close` — settlement is a public rule, not a privilege.\n")
	}

	b.WriteString(takePartBlock())
	return b.String()
}

func takePartBlock() string {
	var b strings.Builder
	b.WriteString("\n---\n\n## How to take part\n\n")
	b.WriteString("Onyx testnet — GNOT here has no value. Two ways in:\n\n")
	b.WriteString("1. **gnoweb**: open an auction and use the **Actions** tab — `CommitBid(id, commitment)` with the bond attached, then `RevealBid(id, amount, salt)` once the phase flips to *cracked*.\n")
	b.WriteString("2. **gnokey**: `maketx call -func CommitBid -args <id> -args <commitment> -send <bond>`; see `realm/README.md` in the source for the full walkthrough.\n\n")
	b.WriteString("The commitment is the hex string `sha256(\"<amount>|<salt>\")` with `amount` in ugnot and a salt of at least 16 characters.\n")
	return b.String()
}

func (a *Auction) phaseEnds(h int64) int64 {
	switch a.phaseAt(h) {
	case phaseCommit:
		return a.commitEnd
	case phaseReveal:
		return a.revealEnd
	}
	return a.revealEnd
}

func gnot(amount int64) string {
	if amount%1000000 == 0 {
		return ufmt.Sprintf("%d GNOT", amount/1000000)
	}
	return ufmt.Sprintf("%d.%06d GNOT", amount/1000000, amount%1000000)
}

// ---------------------------------------------------------------------------
// Internals
// ---------------------------------------------------------------------------

func (a *Auction) phaseAt(h int64) string {
	switch {
	case a.status == phaseDone:
		return phaseDone
	case h <= a.commitEnd:
		return phaseCommit
	case h <= a.revealEnd:
		return phaseReveal
	default:
		return phaseClose
	}
}

func (a *Auction) phaseStamp(h int64) string {
	switch a.phaseAt(h) {
	case phaseCommit:
		return "sealed"
	case phaseReveal:
		return "cracked"
	case phaseClose:
		return "closing"
	default:
		return "settled"
	}
}

func (a *Auction) phaseGloss(h int64) string {
	switch a.phaseAt(h) {
	case phaseCommit:
		return "bids stay secrets until the wax cracks; send only a commitment and a bond"
	case phaseReveal:
		return "the wax is cracked; reveals only, no new seals"
	case phaseClose:
		return "both windows are over; anyone may settle it with `Close`"
	default:
		return "the rule has run; money has moved"
	}
}

func (a *Auction) settlementLine() string {
	if a.winner == "" {
		return ufmt.Sprintf("No winner. Forfeited bonds: %d ugnot; escrow refunded: %d ugnot.",
			a.forfeited, a.refunded)
	}
	return ufmt.Sprintf("Winner `%s` paid **%d GNOT** (%d ugnot) — the second price. Forfeited bonds: %d ugnot; escrow refunded to sponsor: %d ugnot.",
		a.winner, a.winPaid/1e6, a.winPaid, a.forfeited, a.refunded)
}

func (a *Auction) String() string {
	return ufmt.Sprintf("auction #%d (%q), sponsor %s, escrow %d ugnot, phase %s, %d seals",
		a.id, a.description, a.sponsor, a.escrow, a.phaseAt(runtime.ChainHeight()), len(a.bids))
}

// commitmentOf is the canonical seal: sha256 over "<amount>|<salt>".
func commitmentOf(amount int64, salt string) string {
	sum := sha256.Sum256([]byte(strconv.FormatInt(amount, 10) + "|" + salt))
	return hex.EncodeToString(sum[:])
}

func isHex64(s string) bool {
	if len(s) != 64 {
		return false
	}
	_, err := hex.DecodeString(s)
	return err == nil
}

func requireSingleUgnot(sent chain.Coins) int64 {
	require(len(sent) == 1, "attach exactly one coin (ugnot)")
	require(sent[0].Denom == denom, "only ugnot is accepted")
	return sent[0].Amount
}

func requireUserCall(cur realm) {
	require(cur.IsCurrent(), "unauthorized: cur is not the caller's live realm")
	require(cur.Previous().IsUserCall(), "only a direct user call (gnokey call) is accepted")
}

func ugnot(amount int64) chain.Coins {
	return chain.Coins{{Denom: denom, Amount: amount}}
}

func mustGet(id int) *Auction {
	a, ok := auctions.Get(strconv.Itoa(id)).(*Auction)
	if !ok {
		panic("unknown auction ID")
	}
	return a
}

// mdEscape keeps user-supplied text inert in gnoweb markdown: no injected
// links, images, headings, emphasis or table breaks (audit pattern
// render-markdown).
func mdEscape(s string) string {
	s = strings.ReplaceAll(s, "\n", " ")
	replacer := strings.NewReplacer(
		"\\", "\\\\",
		"`", "\\`",
		"*", "\\*",
		"_", "\\_",
		"{", "\\{",
		"}", "\\}",
		"[", "\\[",
		"]", "\\]",
		"(", "\\(",
		")", "\\)",
		"#", "\\#",
		"+", "\\+",
		"-", "\\-",
		".", "\\.",
		"!", "\\!",
		"|", "\\|",
		"<", "\\<",
		">", "\\>",
	)
	return replacer.Replace(s)
}

// sortedBidderKeys returns bidder addresses in a deterministic order so that
// Render output is identical on every node (audit pattern render-map-iteration:
// Go map iteration order is randomized).
func sortedBidderKeys(a *Auction) []string {
	keys := make([]string, 0, len(a.bids))
	for key := range a.bids {
		keys = append(keys, key)
	}
	// insertion sort: bid sets are small and this keeps the realm free of
	// dependencies; ties are impossible because keys are unique.
	for i := 1; i < len(keys); i++ {
		for j := i; j > 0; j-- {
			if keys[j] >= keys[j-1] {
				break
			}
			keys[j], keys[j-1] = keys[j-1], keys[j]
		}
	}
	return keys
}

func require(check bool, msg string) {
	if !check {
		panic(msg)
	}
}
