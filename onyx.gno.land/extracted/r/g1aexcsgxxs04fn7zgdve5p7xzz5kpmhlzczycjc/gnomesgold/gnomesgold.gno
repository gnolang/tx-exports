// Package gnomesgold is Gnome's Gold: treasure-dig hunts for Gno.land.
//
// A host buries gold in one cell of a 5x5 grid. The host never reveals
// which cell: at creation the host publishes only a hash commitment,
// sha256("gnomesgold:v1:<cell>:<salt>"), and locks a prize seed in escrow.
// Diggers pay a fixed dig fee to claim one cell each; every fee joins the
// pot. When digging ends the host reveals the cell and salt, the realm
// checks the reveal against the commitment, and the earliest digger on the
// treasure cell takes the whole pot (seed + all dig fees) in the same
// transaction. The host cannot move the treasure after seeing the digs,
// and cannot keep the money by staying silent:
//
//   - Treasure found: winner takes seed + all dig fees.
//   - Nobody found it and the hunt ran its full term (deadline reached or
//     grid full): host reclaims seed + dig fees.
//   - Host closed early and nobody found it: host reclaims only the seed,
//     every dig fee is refunded. Closing early can never farm fees.
//   - Host never reveals within the reveal window: anyone can settle the
//     ghost hunt and the whole pot is split among the diggers, pro-rata
//     per dig. Silence pays the diggers, not the host.
//
// There is no admin, no rake, and no randomness: the only secret is the
// host's salt, and the commitment makes the buried cell unchangeable.
// Built for the Gnome Tavern Hackathon on the Onyx testnet (onyx-1).
package gnomesgold

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"
	"time"
)

const (
	// Denom is the only accepted coin denomination (1 GNOT = 1e6 ugnot).
	Denom = "ugnot"
	// GridCells is the size of the dig grid (5x5).
	GridCells = 25
	// MinSeed is the smallest prize seed a host can lock, in ugnot (1 GNOT).
	MinSeed int64 = 1_000_000
	// MinDigFee is the smallest dig fee, in ugnot (0.01 GNOT).
	MinDigFee int64 = 10_000
	// MinDurationHours / MaxDurationHours bound the digging window.
	MinDurationHours = 1
	MaxDurationHours = 720 // 30 days
	// RevealWindowHours is how long the host has to reveal after digging
	// ends before anyone may settle the hunt as a ghost.
	RevealWindowHours = 48

	maxTitleLen = 80
	maxClueLen  = 500
	minSaltLen  = 8
	maxSaltLen  = 128
)

// Hunt statuses.
const (
	StatusOpen     = 0 // digging in progress
	StatusClosed   = 1 // digging ended, waiting for host reveal
	StatusWon      = 2 // revealed, winner paid
	StatusUnfound  = 3 // revealed, nobody dug the treasure cell
	StatusGhost    = 4 // host never revealed, pot split among diggers
	StatusCanceled = 5 // canceled before any dig, seed refunded
)

// Dig is one paid claim on one grid cell.
type DigRecord struct {
	Cell   int
	Digger address
	At     int64 // unix seconds
}

// Hunt is one treasure-dig hunt.
type Hunt struct {
	ID             int
	Host           address
	Title          string
	Clue           string
	Commitment     string // hex sha256, see CommitmentFor
	Seed           int64  // ugnot locked by the host
	DigFee         int64  // ugnot per dig
	CreatedAt      int64  // unix seconds
	Deadline       int64  // unix seconds; digging ends here
	RevealDeadline int64  // unix seconds; ghost settlement opens here
	Status         int
	ClosedEarly    bool // host closed before deadline with grid not full
	Digs           []DigRecord
	dugMask        uint32 // bit i set = cell i already dug
	TreasureCell   int    // -1 until reveal
	Winner         address
	PotPaid        int64 // ugnot paid out at settlement
}

// PlayerStats is the public record of one address.
type PlayerStats struct {
	Hosted    int
	Found     int // hunts where this address dug the treasure
	Digs      int
	Winnings  int64 // ugnot won as finder or ghost share
	FeesPaid  int64 // ugnot paid in dig fees
	SeedsPaid int64 // ugnot locked as host seeds
	Ghosted   int   // hunts this host failed to reveal
}

var (
	hunts       []*Hunt
	stats       = map[address]*PlayerStats{}
	totalEscrow int64 // ugnot this realm owes to live hunts
	totalPaid   int64 // ugnot paid out over the realm's life
)

// CommitmentFor returns the commitment a host publishes for a treasure
// cell and secret salt: hex(sha256("gnomesgold:v1:<cell>:<salt>")).
//
// Compute this LOCALLY (see web/index.html or scripts/commitment.py).
// Evaluating it through a public node would show that node your cell and
// salt. The salt must stay secret until Reveal: with only 25 cells, a
// leaked or guessable salt lets anyone find the treasure cell by trying
// every cell against the commitment.
func CommitmentFor(cell int, salt string) string {
	msg := "gnomesgold:v1:" + strconv.Itoa(cell) + ":" + salt
	sum := sha256.Sum256([]byte(msg))
	return hex.EncodeToString(sum[:])
}

// CreateHunt opens a hunt. Send the prize seed with the call
// (-send <seed>ugnot, at least 1 GNOT). digFee is the fixed price of one
// dig and may not exceed the seed. Returns the hunt id (ids start at 1).
func CreateHunt(cur realm, title, clue, commitment string, digFee int64, durationHours int) int {
	host := mustUserCall(cur)
	seed := mustSentUgnot()
	if seed < MinSeed {
		panic("gnomesgold: seed too small, send at least 1000000ugnot (1 GNOT)")
	}
	if digFee < MinDigFee || digFee > seed {
		panic("gnomesgold: dig fee must be between 10000ugnot and the seed")
	}
	if durationHours < MinDurationHours || durationHours > MaxDurationHours {
		panic("gnomesgold: duration must be 1..720 hours")
	}
	title = strings.TrimSpace(title)
	clue = strings.TrimSpace(clue)
	if title == "" || len(title) > maxTitleLen {
		panic("gnomesgold: title must be 1..80 bytes")
	}
	if len(clue) > maxClueLen {
		panic("gnomesgold: clue must be at most 500 bytes")
	}
	commitment = strings.ToLower(strings.TrimSpace(commitment))
	if !isCommitment(commitment) {
		panic("gnomesgold: commitment must be 64 lowercase hex characters")
	}

	now := time.Now().Unix()
	h := &Hunt{
		ID:             len(hunts) + 1,
		Host:           host,
		Title:          title,
		Clue:           clue,
		Commitment:     commitment,
		Seed:           seed,
		DigFee:         digFee,
		CreatedAt:      now,
		Deadline:       now + int64(durationHours)*3600,
		RevealDeadline: now + int64(durationHours+RevealWindowHours)*3600,
		Status:         StatusOpen,
		TreasureCell:   -1,
	}
	hunts = append(hunts, h)
	totalEscrow += seed
	st := statsFor(host)
	st.Hosted++
	st.SeedsPaid += seed
	chain.Emit("HuntCreated",
		"id", strconv.Itoa(h.ID),
		"host", host.String(),
		"seed", strconv.FormatInt(seed, 10),
		"digFee", strconv.FormatInt(digFee, 10),
		"deadline", strconv.FormatInt(h.Deadline, 10))
	return h.ID
}

// Dig claims one cell (0..24) of an open hunt. Send exactly the hunt's
// dig fee with the call. Each cell can be dug once per hunt, and the host
// may not dig in their own hunt. Digging the treasure cell does not pay
// instantly — the realm only holds the commitment — it pays at Reveal.
func Dig(cur realm, huntID, cell int) string {
	digger := mustUserCall(cur)
	sent := mustSentUgnot()
	h := mustHunt(huntID)
	if h.Status != StatusOpen {
		panic("gnomesgold: hunt is not open for digging")
	}
	if time.Now().Unix() >= h.Deadline {
		panic("gnomesgold: digging deadline has passed, waiting for reveal")
	}
	if cell < 0 || cell >= GridCells {
		panic("gnomesgold: cell must be 0..24")
	}
	if digger == h.Host {
		panic("gnomesgold: the host may not dig in their own hunt")
	}
	if sent != h.DigFee {
		panic("gnomesgold: send exactly the dig fee: " + strconv.FormatInt(h.DigFee, 10) + "ugnot")
	}
	if h.dugMask&(1<<uint(cell)) != 0 {
		panic("gnomesgold: that cell has already been dug")
	}

	h.dugMask |= 1 << uint(cell)
	h.Digs = append(h.Digs, DigRecord{Cell: cell, Digger: digger, At: time.Now().Unix()})
	totalEscrow += sent
	st := statsFor(digger)
	st.Digs++
	st.FeesPaid += sent
	chain.Emit("Dig",
		"id", strconv.Itoa(h.ID),
		"digger", digger.String(),
		"cell", strconv.Itoa(cell),
		"digs", strconv.Itoa(len(h.Digs)))

	if len(h.Digs) == GridCells {
		closeHunt(h, true)
		return "Last cell dug — the grid is full. The host must now reveal."
	}
	return "Dug cell " + strconv.Itoa(cell) + ". If the gold is there, you take the pot at reveal."
}

// CloseHunt ends digging early. Host only. If the treasure turns out not
// to have been dug, an early close refunds every dig fee — the host only
// reclaims the seed — so closing early can never farm diggers.
func CloseHunt(cur realm, huntID int) {
	caller := mustUserCall(cur)
	mustNoSend()
	h := mustHunt(huntID)
	if caller != h.Host {
		panic("gnomesgold: only the host can close the hunt")
	}
	if h.Status != StatusOpen {
		panic("gnomesgold: hunt is not open")
	}
	early := time.Now().Unix() < h.Deadline && len(h.Digs) < GridCells
	closeHunt(h, early)
	chain.Emit("HuntClosed", "id", strconv.Itoa(h.ID), "early", strconv.FormatBool(early))
}

// CancelHunt refunds the seed and cancels a hunt nobody has dug in yet.
// Host only.
func CancelHunt(cur realm, huntID int) {
	caller := mustUserCall(cur)
	mustNoSend()
	h := mustHunt(huntID)
	if caller != h.Host {
		panic("gnomesgold: only the host can cancel the hunt")
	}
	if h.Status != StatusOpen || len(h.Digs) != 0 {
		panic("gnomesgold: only an open hunt with no digs can be canceled")
	}
	h.Status = StatusCanceled
	h.PotPaid = h.Seed
	pay(cur, h.Host, h.Seed)
	chain.Emit("HuntCanceled", "id", strconv.Itoa(h.ID))
}

// Reveal opens the commitment and settles the hunt. A late reveal after
// the reveal deadline is still accepted if it lands before a ghost
// settlement — first transaction wins, and both settle fairly. Host only; cell and
// salt must match the commitment published at creation. Reveal is allowed
// once digging has ended (closed, grid full, or deadline passed). The
// earliest digger on the treasure cell takes seed + all dig fees.
func Reveal(cur realm, huntID, cell int, salt string) string {
	caller := mustUserCall(cur)
	mustNoSend()
	h := mustHunt(huntID)
	if caller != h.Host {
		panic("gnomesgold: only the host can reveal")
	}
	if h.Status == StatusOpen && time.Now().Unix() >= h.Deadline {
		closeHunt(h, false)
	}
	if h.Status != StatusClosed {
		panic("gnomesgold: hunt is not waiting for reveal")
	}
	if cell < 0 || cell >= GridCells {
		panic("gnomesgold: cell must be 0..24")
	}
	if len(salt) < minSaltLen || len(salt) > maxSaltLen {
		panic("gnomesgold: salt must be 8..128 bytes")
	}
	if CommitmentFor(cell, salt) != h.Commitment {
		panic("gnomesgold: reveal does not match the commitment")
	}

	h.TreasureCell = cell
	fees := int64(len(h.Digs)) * h.DigFee
	pot := h.Seed + fees

	for _, d := range h.Digs {
		if d.Cell == cell {
			h.Status = StatusWon
			h.Winner = d.Digger
			h.PotPaid = pot
			st := statsFor(d.Digger)
			st.Found++
			st.Winnings += pot
			pay(cur, d.Digger, pot)
			chain.Emit("HuntWon",
				"id", strconv.Itoa(h.ID),
				"winner", d.Digger.String(),
				"cell", strconv.Itoa(cell),
				"pot", strconv.FormatInt(pot, 10))
			return "Gold found in cell " + strconv.Itoa(cell) + "! " +
				d.Digger.String() + " takes the pot of " + formatGNOT(pot) + "."
		}
	}

	h.Status = StatusUnfound
	if h.ClosedEarly {
		// Early close, no finder: seed back to host, fees back to diggers.
		h.PotPaid = pot
		pay(cur, h.Host, h.Seed)
		for _, d := range h.Digs {
			pay(cur, d.Digger, h.DigFee)
		}
		chain.Emit("HuntUnfound", "id", strconv.Itoa(h.ID), "cell", strconv.Itoa(cell), "early", "true")
		return "No gold dug. Closed early, so dig fees were refunded and the seed returned to the host."
	}
	h.PotPaid = pot
	pay(cur, h.Host, pot)
	chain.Emit("HuntUnfound", "id", strconv.Itoa(h.ID), "cell", strconv.Itoa(cell), "early", "false")
	return "Nobody dug cell " + strconv.Itoa(cell) + ". The hunt ran its term; seed and dig fees return to the host."
}

// SettleGhost settles a hunt whose host never revealed. Anyone may call
// it after the reveal deadline. The whole pot (seed + dig fees) is split
// among the diggers pro-rata per dig; the rounding remainder goes to the
// earliest digger. If nobody dug, the seed simply returns to the host.
func SettleGhost(cur realm, huntID int) string {
	mustUserCall(cur)
	mustNoSend()
	h := mustHunt(huntID)
	if h.Status == StatusOpen && time.Now().Unix() >= h.Deadline {
		closeHunt(h, false)
	}
	if h.Status != StatusClosed {
		panic("gnomesgold: hunt is not waiting for reveal")
	}
	if time.Now().Unix() < h.RevealDeadline {
		panic("gnomesgold: reveal window is still open")
	}

	fees := int64(len(h.Digs)) * h.DigFee
	pot := h.Seed + fees
	h.Status = StatusGhost
	h.PotPaid = pot
	statsFor(h.Host).Ghosted++

	if len(h.Digs) == 0 {
		pay(cur, h.Host, h.Seed)
		chain.Emit("HuntGhost", "id", strconv.Itoa(h.ID), "digs", "0")
		return "Host never revealed and nobody dug. Seed returned to the host."
	}
	share := pot / int64(len(h.Digs))
	remainder := pot - share*int64(len(h.Digs))
	for i, d := range h.Digs {
		amount := share
		if i == 0 {
			amount += remainder
		}
		statsFor(d.Digger).Winnings += amount
		pay(cur, d.Digger, amount)
	}
	chain.Emit("HuntGhost",
		"id", strconv.Itoa(h.ID),
		"digs", strconv.Itoa(len(h.Digs)),
		"pot", strconv.FormatInt(pot, 10))
	return "Host never revealed. The pot of " + formatGNOT(pot) + " was split among the diggers."
}

// ---- views (read-only, callable via query / Render) ----

// HuntCount returns how many hunts have been created.
func HuntCount() int { return len(hunts) }

// EscrowTotal returns the ugnot this realm currently owes to live hunts.
// The realm's coin balance should always be at least this.
func EscrowTotal() int64 { return totalEscrow }

// TotalPaid returns the ugnot paid out over the realm's life.
func TotalPaid() int64 { return totalPaid }

// PotOf returns the current pot of a hunt (seed + dig fees so far).
func PotOf(huntID int) int64 {
	h := mustHunt(huntID)
	return h.Seed + int64(len(h.Digs))*h.DigFee
}

// StatusOf returns the status code of a hunt (see Status* constants).
func StatusOf(huntID int) int { return mustHunt(huntID).Status }

// StatsOf returns a one-line summary of an address's record.
func StatsOf(addr address) string {
	st := stats[addr]
	if st == nil {
		return "no hunts, no digs yet"
	}
	return "hosted " + strconv.Itoa(st.Hosted) +
		", digs " + strconv.Itoa(st.Digs) +
		", found " + strconv.Itoa(st.Found) +
		", winnings " + formatGNOT(st.Winnings) +
		", ghosted " + strconv.Itoa(st.Ghosted)
}

// ---- internals ----

// closeHunt ends digging. endedEarly means digging stopped before the
// deadline (host closed, or the grid filled): the host then gets a fresh
// reveal window from now. If the hunt simply ran to its deadline, the
// reveal deadline stays the one promised at creation (deadline + 48h) —
// a lazy close long after the deadline must not extend the host's window
// and delay ghost settlement.
func closeHunt(h *Hunt, endedEarly bool) {
	h.Status = StatusClosed
	h.ClosedEarly = endedEarly
	if endedEarly {
		h.RevealDeadline = time.Now().Unix() + RevealWindowHours*3600
	}
}

func mustHunt(id int) *Hunt {
	if id < 1 || id > len(hunts) {
		panic("gnomesgold: no such hunt")
	}
	return hunts[id-1]
}

func statsFor(addr address) *PlayerStats {
	st := stats[addr]
	if st == nil {
		st = &PlayerStats{}
		stats[addr] = st
	}
	return st
}

// mustUserCall requires a direct user transaction (maketx call / wallet),
// never an intermediate realm or maketx run ephemeral realm, and returns
// the caller's address. This is what makes OriginSend trustworthy: the
// coins attached to the transaction really landed in this realm.
func mustUserCall(cur realm) address {
	if !cur.Previous().IsUserCall() {
		panic("gnomesgold: only direct user calls are accepted")
	}
	return cur.Previous().Address()
}

// mustSentUgnot returns the ugnot attached to the call, requiring exactly
// one coin of denomination ugnot.
func mustSentUgnot() int64 {
	coins := unsafe.OriginSend()
	if len(coins) != 1 || coins[0].Denom != Denom || coins[0].Amount <= 0 {
		panic("gnomesgold: send exactly one ugnot coin with the call")
	}
	return coins[0].Amount
}

// mustNoSend rejects calls that attach coins to a non-payable function,
// so funds can never get stuck in the realm by accident.
func mustNoSend() {
	if len(unsafe.OriginSend()) != 0 {
		panic("gnomesgold: do not send coins with this call")
	}
}

// pay sends ugnot out of escrow. It can only pay what live hunts owe:
// totalEscrow is decremented first and any overpayment panics, reverting
// the whole transaction.
func pay(cur realm, to address, amount int64) {
	if amount <= 0 {
		return
	}
	if amount > totalEscrow {
		panic("gnomesgold: escrow underflow")
	}
	totalEscrow -= amount
	totalPaid += amount
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.Coins{chain.NewCoin(Denom, amount)})
}

func isCommitment(s string) bool {
	if len(s) != 64 {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if !(c >= '0' && c <= '9' || c >= 'a' && c <= 'f') {
			return false
		}
	}
	return true
}

// formatGNOT renders ugnot as a GNOT amount with up to 6 decimals.
func formatGNOT(ugnot int64) string {
	whole := ugnot / 1_000_000
	frac := ugnot % 1_000_000
	if frac == 0 {
		return strconv.FormatInt(whole, 10) + " GNOT"
	}
	fs := strconv.FormatInt(frac+1_000_000, 10)[1:]
	fs = strings.TrimRight(fs, "0")
	return strconv.FormatInt(whole, 10) + "." + fs + " GNOT"
}

func shortAddr(a address) string {
	s := a.String()
	if len(s) <= 13 {
		return s
	}
	return s[:7] + "…" + s[len(s)-4:]
}

func statusName(s int) string {
	switch s {
	case StatusOpen:
		return "open for digging"
	case StatusClosed:
		return "closed, waiting for reveal"
	case StatusWon:
		return "gold found"
	case StatusUnfound:
		return "revealed, unfound"
	case StatusGhost:
		return "host ghosted, pot split"
	case StatusCanceled:
		return "canceled"
	}
	return "unknown"
}
