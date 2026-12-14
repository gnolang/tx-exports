// Package parsheet is ParSheet: an on-chain slot-math registry with a
// built-in audit escrow, built for the Gnome Tavern hackathon on Gno.land.
//
// A slot game is usually sold on a claimed RTP ("96% RTP!") that players
// cannot check, because the reel strips and paytable stay secret. ParSheet
// flips that: a publisher registers the full math spec of a 3-reel,
// single-payline game on-chain, and the realm itself recomputes the exact
// RTP, hit frequency, max payout and variance by enumerating the
// combinatorics of the reel strips. If the claimed RTP disagrees with the
// computed one by more than 0.50 percentage points, the entry is flagged
// MISMATCH in public, forever. Entries are immutable; a corrected spec is
// a new version linked to its parent, so the history cannot be rewritten.
//
// Anyone can then fund an audit bounty for a registered game: ugnot is
// escrowed in the realm, an independent auditor submits a verdict plus a
// report URI and its SHA-256 hash, and the funder either approves payment
// or stays silent, in which case the auditor can claim after a 7-day
// review window. If nobody audits before the deadline, the funder refunds.
//
// Spec encoding (all plain strings, easy to pass via gnokey -args):
//
//	reels: "1,2,3,6,8;1,2,4,6,7;1,3,3,5,8"  per-reel symbol counts,
//	       reels separated by ';', counts aligned by symbol index
//	pay3:  "500,80,30,10,4"  payout multiple for 3-of-a-kind per symbol
//	pay2:  "0,0,0,1,0"       payout multiple for exactly-one-pair
//	                          (may be "" for no pair pays)
//
// Payouts are multiples of the total bet on the single payline; the
// highest applicable award only is paid (3-of-a-kind beats a pair).
package parsheet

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
	// verifyToleranceBps is how far a claimed RTP may drift from the
	// computed RTP (in basis points) and still count as verified.
	verifyToleranceBps = 50
	// reviewWindow is how long a funder may stay silent after an audit
	// is submitted before the auditor can claim the escrow directly.
	reviewWindowSeconds = 7 * 24 * 3600
	// minEscrowUgnot keeps dust bounties out of the board.
	minEscrowUgnot = 1000
	// maxEscrowSeconds caps how long funds can be locked in an escrow.
	maxEscrowSeconds = 90 * 24 * 3600
)

type Game struct {
	ID          int
	ParentID    int
	Version     int
	Name        string
	Publisher   address
	Reels       string
	Pay3        string
	Pay2        string
	Symbols     int
	TotalCombos int64
	RTPBps      int64
	HitBps      int64
	MaxPayout   int64
	// VarianceX10000 is Var(payout multiple) * 10000, integer-truncated.
	VarianceX10000 int64
	ClaimedBps     int64
	Verified       bool
	Commitment     string
	CreatedAt      int64
	AttestYes      int
	AttestNo       int
}

type Escrow struct {
	ID          int
	GameID      int
	Funder      address
	Auditor     address
	Amount      int64 // ugnot
	Deadline    int64 // unix seconds; audits must be submitted by then
	SubmittedAt int64
	Verdict     string // "match" | "mismatch" | "unsafe"
	ReportURI   string
	ReportHash  string // sha256 hex of the off-chain report
	Status      string // "open" | "submitted" | "paid" | "refunded"
}

var (
	games    []*Game
	escrows  []*Escrow
	attested = map[string]bool{} // "gameID:address" -> true
)

// RegisterGame publishes a slot-math spec and returns its id, the exact
// RTP in basis points computed by this realm, and whether the claimed RTP
// matches the computed one within tolerance. parentID links a new version
// to a previous entry by the same publisher (0 for a first version).
func RegisterGame(cur realm, name, reels, pay3, pay2 string, claimedRTPBps int64, parentID int) (int, int64, bool) {
	caller := requireUser(cur)
	requireValidName(name)
	if claimedRTPBps < 0 || claimedRTPBps > 20000 {
		panic("claimed RTP bps out of range 0..20000")
	}
	version := 1
	if parentID != 0 {
		parent := mustGame(parentID)
		if parent.Publisher != caller {
			panic("only the original publisher can publish a new version")
		}
		version = parent.Version + 1
	}
	m := computeMath(reels, pay3, pay2)
	diff := m.rtpBps - claimedRTPBps
	if diff < 0 {
		diff = -diff
	}
	sum := sha256.Sum256([]byte(name + "|" + reels + "|" + pay3 + "|" + pay2 + "|" + string(caller)))
	g := &Game{
		ID:             len(games) + 1,
		ParentID:       parentID,
		Version:        version,
		Name:           name,
		Publisher:      caller,
		Reels:          reels,
		Pay3:           pay3,
		Pay2:           pay2,
		Symbols:        m.symbols,
		TotalCombos:    m.totalCombos,
		RTPBps:         m.rtpBps,
		HitBps:         m.hitBps,
		MaxPayout:      m.maxPayout,
		VarianceX10000: m.varianceX10000,
		ClaimedBps:     claimedRTPBps,
		Verified:       diff <= verifyToleranceBps,
		Commitment:     hex.EncodeToString(sum[:]),
		CreatedAt:      time.Now().Unix(),
	}
	games = append(games, g)
	chain.Emit("GameRegistered", "id", strconv.Itoa(g.ID), "rtp_bps", strconv.FormatInt(g.RTPBps, 10), "verified", strconv.FormatBool(g.Verified))
	return g.ID, g.RTPBps, g.Verified
}

// ComputeMathPreview runs the exact same math as RegisterGame without
// storing anything, so publishers can check a spec before publishing.
// Returns RTP bps, hit-frequency bps and the total number of combinations.
func ComputeMathPreview(reels, pay3, pay2 string) (int64, int64, int64) {
	m := computeMath(reels, pay3, pay2)
	return m.rtpBps, m.hitBps, m.totalCombos
}

// Attest records a one-per-address public attestation that an independent
// party recomputed a game's math and agrees (or disagrees) with the
// realm's numbers. noteHash is an optional sha256 hex of an off-chain note.
func Attest(cur realm, gameID int, agree bool, noteHash string) {
	caller := requireUser(cur)
	g := mustGame(gameID)
	if caller == g.Publisher {
		panic("publisher cannot attest their own game")
	}
	if noteHash != "" {
		requireHex64(noteHash, "note hash")
	}
	key := strconv.Itoa(gameID) + ":" + string(caller)
	if attested[key] {
		panic("already attested this game")
	}
	attested[key] = true
	if agree {
		g.AttestYes++
	} else {
		g.AttestNo++
	}
	chain.Emit("Attested", "game_id", strconv.Itoa(gameID), "agree", strconv.FormatBool(agree))
}

// FundAudit escrows the ugnot attached to this call (-send) as an audit
// bounty for a registered game. deadlineUnix is the last moment an audit
// may be submitted. Returns the escrow id.
func FundAudit(cur realm, gameID int, deadlineUnix int64) int {
	// OriginSend only describes a real receipt for a direct user call;
	// an intermediate realm could otherwise fake the payment envelope.
	caller := requireUser(cur)
	mustGame(gameID)
	now := time.Now().Unix()
	if deadlineUnix < now+3600 || deadlineUnix > now+maxEscrowSeconds {
		panic("deadline must be 1h..90d in the future")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != "ugnot" || sent[0].Amount < minEscrowUgnot {
		panic("attach at least 1000ugnot with -send")
	}
	e := &Escrow{
		ID:       len(escrows) + 1,
		GameID:   gameID,
		Funder:   caller,
		Amount:   sent[0].Amount,
		Deadline: deadlineUnix,
		Status:   "open",
	}
	escrows = append(escrows, e)
	chain.Emit("AuditFunded", "escrow_id", strconv.Itoa(e.ID), "game_id", strconv.Itoa(gameID), "amount_ugnot", strconv.FormatInt(e.Amount, 10))
	return e.ID
}

// SubmitAudit claims an open escrow with an audit verdict. The auditor
// must be independent: neither the funder nor the game publisher.
func SubmitAudit(cur realm, escrowID int, verdict, reportURI, reportHash string) {
	caller := requireUser(cur)
	e := mustEscrow(escrowID)
	if e.Status != "open" {
		panic("escrow is not open")
	}
	if time.Now().Unix() > e.Deadline {
		panic("audit deadline passed")
	}
	g := mustGame(e.GameID)
	if caller == e.Funder || caller == g.Publisher {
		panic("auditor must be independent of funder and publisher")
	}
	if verdict != "match" && verdict != "mismatch" && verdict != "unsafe" {
		panic("verdict must be match, mismatch or unsafe")
	}
	requireValidURI(reportURI)
	requireHex64(reportHash, "report hash")
	e.Auditor = caller
	e.Verdict = verdict
	e.ReportURI = reportURI
	e.ReportHash = reportHash
	e.SubmittedAt = time.Now().Unix()
	e.Status = "submitted"
	chain.Emit("AuditSubmitted", "escrow_id", strconv.Itoa(e.ID), "verdict", verdict)
}

// ApproveAudit releases the escrow to the auditor. Funder only.
func ApproveAudit(cur realm, escrowID int) {
	caller := requireUser(cur)
	e := mustEscrow(escrowID)
	if caller != e.Funder {
		panic("only the funder can approve")
	}
	if e.Status != "submitted" {
		panic("no submitted audit to approve")
	}
	payout(cur, e, e.Auditor, "paid")
}

// ClaimAfterReview lets the auditor collect if the funder stayed silent
// for the whole 7-day review window after submission.
func ClaimAfterReview(cur realm, escrowID int) {
	caller := requireUser(cur)
	e := mustEscrow(escrowID)
	if caller != e.Auditor {
		panic("only the auditor can claim")
	}
	if e.Status != "submitted" {
		panic("no submitted audit to claim")
	}
	if time.Now().Unix() < e.SubmittedAt+reviewWindowSeconds {
		panic("review window not over yet")
	}
	payout(cur, e, e.Auditor, "paid")
}

// RefundAudit returns the escrow to the funder when the deadline passed
// with no audit submitted.
func RefundAudit(cur realm, escrowID int) {
	caller := requireUser(cur)
	e := mustEscrow(escrowID)
	if caller != e.Funder {
		panic("only the funder can refund")
	}
	if e.Status != "open" {
		panic("escrow is not open")
	}
	if time.Now().Unix() <= e.Deadline {
		panic("deadline not passed yet")
	}
	payout(cur, e, e.Funder, "refunded")
}

// GameCount returns how many game specs are registered.
func GameCount() int { return len(games) }

// EscrowCount returns how many audit escrows exist.
func EscrowCount() int { return len(escrows) }

// GetGame returns a one-line summary of a registered game.
func GetGame(id int) string {
	g := mustGame(id)
	return gameSummary(g)
}

// GetEscrow returns a one-line summary of an audit escrow.
func GetEscrow(id int) string {
	e := mustEscrow(id)
	return escrowSummary(e)
}

// --- internals ---

func requireUser(cur realm) address {
	if !cur.Previous().IsUserCall() {
		panic("only direct user calls (gnokey maketx call) accepted")
	}
	return cur.Previous().Address()
}

func payout(cur realm, e *Escrow, to address, status string) {
	// Effects before interaction: mark settled first so the same escrow
	// can never pay twice.
	e.Status = status
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin("ugnot", e.Amount)))
	chain.Emit("EscrowSettled", "escrow_id", strconv.Itoa(e.ID), "status", status, "amount_ugnot", strconv.FormatInt(e.Amount, 10))
}

func mustGame(id int) *Game {
	if id < 1 || id > len(games) {
		panic("unknown game id")
	}
	return games[id-1]
}

func mustEscrow(id int) *Escrow {
	if id < 1 || id > len(escrows) {
		panic("unknown escrow id")
	}
	return escrows[id-1]
}

type mathResult struct {
	symbols        int
	totalCombos    int64
	rtpBps         int64
	hitBps         int64
	maxPayout      int64
	varianceX10000 int64
}

// computeMath enumerates the exact combinatorics of a 3-reel spec.
// For each symbol: ways3 = c1*c2*c3; ways2 (exactly one pair) counts the
// three choices of which reel shows a different symbol. Every outcome is
// counted once, under its highest award.
func computeMath(reels, pay3, pay2 string) mathResult {
	reelParts := strings.Split(reels, ";")
	if len(reelParts) != 3 {
		panic("reels must have exactly 3 reels separated by ;")
	}
	var counts [3][]int64
	var lengths [3]int64
	symbols := -1
	for r := 0; r < 3; r++ {
		counts[r] = parseCSV(reelParts[r], "reel counts")
		if symbols == -1 {
			symbols = len(counts[r])
			if symbols < 2 || symbols > 12 {
				panic("symbols must be 2..12")
			}
		} else if len(counts[r]) != symbols {
			panic("all reels must list the same number of symbols")
		}
		for _, c := range counts[r] {
			if c < 0 || c > 64 {
				panic("symbol count per reel must be 0..64")
			}
			lengths[r] += c
		}
		if lengths[r] < 5 || lengths[r] > 64 {
			panic("reel length must be 5..64 stops")
		}
	}
	p3 := parseCSV(pay3, "pay3")
	if len(p3) != symbols {
		panic("pay3 must list one payout per symbol")
	}
	var p2 []int64
	if pay2 == "" {
		p2 = make([]int64, symbols)
	} else {
		p2 = parseCSV(pay2, "pay2")
		if len(p2) != symbols {
			panic("pay2 must list one payout per symbol")
		}
	}
	var maxPayout int64
	for s := 0; s < symbols; s++ {
		if p3[s] < 0 || p3[s] > 100000 || p2[s] < 0 || p2[s] > 100000 {
			panic("payouts must be 0..100000x")
		}
		if p3[s] > maxPayout {
			maxPayout = p3[s]
		}
		if p2[s] > maxPayout {
			maxPayout = p2[s]
		}
	}
	if maxPayout == 0 {
		panic("at least one payout must be positive")
	}
	total := lengths[0] * lengths[1] * lengths[2]
	var weighted, weightedSq, hitWays int64
	for s := 0; s < symbols; s++ {
		c1, c2, c3 := counts[0][s], counts[1][s], counts[2][s]
		ways3 := c1 * c2 * c3
		ways2 := c1*c2*(lengths[2]-c3) + c1*(lengths[1]-c2)*c3 + (lengths[0]-c1)*c2*c3
		weighted += ways3*p3[s] + ways2*p2[s]
		weightedSq += ways3*p3[s]*p3[s] + ways2*p2[s]*p2[s]
		if p3[s] > 0 {
			hitWays += ways3
		}
		if p2[s] > 0 {
			hitWays += ways2
		}
	}
	rtpBps := weighted * 10000 / total
	// Var(X)*10000 = E[X^2]*10000 - (RTPbps^2)/10000, integer-truncated.
	variance := weightedSq*10000/total - rtpBps*rtpBps/10000
	if variance < 0 {
		variance = 0
	}
	return mathResult{
		symbols:        symbols,
		totalCombos:    total,
		rtpBps:         rtpBps,
		hitBps:         hitWays * 10000 / total,
		maxPayout:      maxPayout,
		varianceX10000: variance,
	}
}

func parseCSV(s, what string) []int64 {
	if s == "" {
		panic(what + " must not be empty")
	}
	parts := strings.Split(s, ",")
	out := make([]int64, len(parts))
	for i, p := range parts {
		v, err := strconv.ParseInt(strings.TrimSpace(p), 10, 64)
		if err != nil {
			panic(what + " must be comma-separated integers")
		}
		out[i] = v
	}
	return out
}

func requireValidName(name string) {
	if len(name) < 3 || len(name) > 48 {
		panic("name must be 3..48 characters")
	}
	for _, ch := range name {
		ok := ch >= 'a' && ch <= 'z' || ch >= 'A' && ch <= 'Z' || ch >= '0' && ch <= '9' ||
			ch == ' ' || ch == '-' || ch == '_' || ch == '.' || ch == '(' || ch == ')'
		if !ok {
			panic("name may only contain letters, digits, space, - _ . ( )")
		}
	}
}

func requireValidURI(uri string) {
	if len(uri) < 12 || len(uri) > 200 || !strings.HasPrefix(uri, "https://") {
		panic("report URI must be an https:// URL up to 200 chars")
	}
	for _, ch := range uri {
		ok := ch >= 'a' && ch <= 'z' || ch >= 'A' && ch <= 'Z' || ch >= '0' && ch <= '9' ||
			strings.ContainsRune(":/._-~?=&%#+", ch)
		if !ok {
			panic("report URI contains unsupported characters")
		}
	}
}

func requireHex64(s, what string) {
	if len(s) != 64 {
		panic(what + " must be 64 hex characters (sha256)")
	}
	for _, ch := range s {
		ok := ch >= '0' && ch <= '9' || ch >= 'a' && ch <= 'f'
		if !ok {
			panic(what + " must be lowercase hex")
		}
	}
}

func bpsToPct(bps int64) string {
	whole := bps / 100
	frac := bps % 100
	if frac < 10 {
		return strconv.FormatInt(whole, 10) + ".0" + strconv.FormatInt(frac, 10) + "%"
	}
	return strconv.FormatInt(whole, 10) + "." + strconv.FormatInt(frac, 10) + "%"
}

func gameSummary(g *Game) string {
	status := "MISMATCH"
	if g.Verified {
		status = "VERIFIED"
	}
	return "#" + strconv.Itoa(g.ID) + " " + g.Name + " v" + strconv.Itoa(g.Version) +
		" | computed RTP " + bpsToPct(g.RTPBps) + " vs claimed " + bpsToPct(g.ClaimedBps) +
		" | " + status + " | hit " + bpsToPct(g.HitBps) +
		" | max " + strconv.FormatInt(g.MaxPayout, 10) + "x" +
		" | attest +" + strconv.Itoa(g.AttestYes) + "/-" + strconv.Itoa(g.AttestNo)
}

func escrowSummary(e *Escrow) string {
	s := "escrow #" + strconv.Itoa(e.ID) + " for game #" + strconv.Itoa(e.GameID) +
		" | " + strconv.FormatInt(e.Amount, 10) + "ugnot | " + e.Status +
		" | funder " + string(e.Funder)
	if e.Status == "submitted" || e.Status == "paid" {
		s += " | auditor " + string(e.Auditor) + " | verdict " + e.Verdict
	}
	return s
}

// Render serves the registry board. Paths: "" (board), "game/<id>",
// "escrow/<id>", "help". All user-supplied strings were charset-validated
// at write time, so they are safe to embed in markdown.
func Render(path string) string {
	if path == "help" {
		return renderHelp()
	}
	if strings.HasPrefix(path, "game/") {
		id, err := strconv.Atoi(path[5:])
		if err != nil || id < 1 || id > len(games) {
			return "# ParSheet\n\nUnknown game."
		}
		return renderGame(games[id-1])
	}
	if strings.HasPrefix(path, "escrow/") {
		id, err := strconv.Atoi(path[7:])
		if err != nil || id < 1 || id > len(escrows) {
			return "# ParSheet\n\nUnknown escrow."
		}
		return renderEscrow(escrows[id-1])
	}
	return renderBoard()
}

func renderBoard() string {
	out := "# ParSheet — Slot Math Registry & Audit Escrow\n\n"
	out += "Publish a slot game's full math spec; this realm recomputes the exact RTP on-chain and flags claims that do not match. Fund an audit bounty in ugnot escrow and let an independent auditor check the numbers.\n\n"
	out += "**" + strconv.Itoa(len(games)) + " games registered, " + strconv.Itoa(len(escrows)) + " audit escrows.**\n\n"
	if len(games) == 0 {
		out += "No games yet. Be the first: see `help`.\n"
	}
	start := 0
	if len(games) > 20 {
		start = len(games) - 20
	}
	for i := len(games) - 1; i >= start; i-- {
		out += "- " + gameSummary(games[i]) + "\n"
	}
	if len(escrows) > 0 {
		out += "\n## Audit escrows\n\n"
		estart := 0
		if len(escrows) > 20 {
			estart = len(escrows) - 20
		}
		for i := len(escrows) - 1; i >= estart; i-- {
			out += "- " + escrowSummary(escrows[i]) + "\n"
		}
	}
	out += "\nPaths: `game/<id>`, `escrow/<id>`, `help`.\n"
	return out
}

func renderGame(g *Game) string {
	status := "MISMATCH — claimed RTP does not match the math"
	if g.Verified {
		status = "VERIFIED — claimed RTP matches the math"
	}
	out := "# " + g.Name + " (game #" + strconv.Itoa(g.ID) + ", version " + strconv.Itoa(g.Version) + ")\n\n"
	out += "- Status: **" + status + "**\n"
	out += "- Computed RTP: **" + bpsToPct(g.RTPBps) + "** (" + strconv.FormatInt(g.RTPBps, 10) + " bps)\n"
	out += "- Claimed RTP: " + bpsToPct(g.ClaimedBps) + "\n"
	out += "- Hit frequency: " + bpsToPct(g.HitBps) + "\n"
	out += "- Max payout: " + strconv.FormatInt(g.MaxPayout, 10) + "x bet\n"
	out += "- Variance x10000: " + strconv.FormatInt(g.VarianceX10000, 10) + "\n"
	out += "- Combinations: " + strconv.FormatInt(g.TotalCombos, 10) + " over " + strconv.Itoa(g.Symbols) + " symbols\n"
	out += "- Publisher: " + string(g.Publisher) + "\n"
	if g.ParentID != 0 {
		out += "- Previous version: game #" + strconv.Itoa(g.ParentID) + "\n"
	}
	out += "- Attestations: +" + strconv.Itoa(g.AttestYes) + " / -" + strconv.Itoa(g.AttestNo) + "\n"
	out += "- Commitment (sha256): `" + g.Commitment + "`\n\n"
	out += "## Math spec\n\n"
	out += "- Reels (symbol counts per reel): `" + g.Reels + "`\n"
	out += "- Paytable 3-of-a-kind (x bet): `" + g.Pay3 + "`\n"
	out += "- Paytable exactly-one-pair (x bet): `" + g.Pay2 + "`\n"
	return out
}

func renderEscrow(e *Escrow) string {
	out := "# Audit escrow #" + strconv.Itoa(e.ID) + "\n\n"
	out += "- Game: #" + strconv.Itoa(e.GameID) + "\n"
	out += "- Amount: " + strconv.FormatInt(e.Amount, 10) + " ugnot\n"
	out += "- Status: **" + e.Status + "**\n"
	out += "- Funder: " + string(e.Funder) + "\n"
	out += "- Submit deadline (unix): " + strconv.FormatInt(e.Deadline, 10) + "\n"
	if e.Status == "submitted" || e.Status == "paid" {
		out += "- Auditor: " + string(e.Auditor) + "\n"
		out += "- Verdict: **" + e.Verdict + "**\n"
		out += "- Report: " + e.ReportURI + "\n"
		out += "- Report sha256: `" + e.ReportHash + "`\n"
	}
	return out
}

func renderHelp() string {
	return "# ParSheet — how to use\n\n" +
		"Register a game (spec encoding: per-reel symbol counts separated by `;`, paytables per symbol):\n\n" +
		"`RegisterGame(name, reels, pay3, pay2, claimedRTPBps, parentID)`\n\n" +
		"Example reels `1,2,3,6,8;1,2,4,6,7;1,3,3,5,8`, pay3 `500,80,30,10,4`, pay2 `0,0,0,1,0` computes to 93.90% RTP.\n\n" +
		"- `ComputeMathPreview(reels, pay3, pay2)` — check math before publishing\n" +
		"- `FundAudit(gameID, deadlineUnix)` with `-send <amount>ugnot` — escrow an audit bounty\n" +
		"- `SubmitAudit(escrowID, verdict, reportURI, reportHash)` — verdict: match, mismatch or unsafe\n" +
		"- `ApproveAudit(escrowID)` — funder releases payment\n" +
		"- `ClaimAfterReview(escrowID)` — auditor collects after 7 silent days\n" +
		"- `RefundAudit(escrowID)` — funder refunds if nobody audited in time\n" +
		"- `Attest(gameID, agree, noteHash)` — one public attestation per address\n"
}
