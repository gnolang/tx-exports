// Package hearthside is a small tavern for Gno.land: an on-chain guestbook,
// an escrow bounty board, and a tip jar, in one realm.
//
// Built for the Gnome Tavern Hackathon (DoraHacks x Gno.land).
// AI assistance disclosure: this code was drafted with AI help (Muse) and
// reviewed by a human before any deployment. See README.md.
//
// Patterns used here (crossing `cur realm` functions,
// cur.Previous().IsUserCall(), unsafe.OriginSend(),
// banker.BankerTypeRealmSend) follow the current docs.gno.land
// getting-started guide. Compile/test status is recorded in README.md.
//
// Money rules (all amounts in ugnot; 1 GNOT = 1,000,000 ugnot):
//   - PostBounty escrows exactly the ugnot sent with the call.
//   - Approve pays the full escrow to the chosen hunter. Cancel /
//     ReclaimExpired refunds the full escrow to the poster. No fees, ever.
//   - Tip adds to a tip pool only the host (the deployer) can withdraw.
//   - Accounting invariant: realm balance >= open escrow + tipsHeld.
//     Every payout updates state BEFORE the banker send
//     (checks-effects-interactions), and payable entry points require a
//     direct user call (IsUserCall) so a MsgRun script cannot be credited
//     for coins that never arrived.
package hearthside

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
)

// Denom is the only coin this realm accepts.
const Denom = "ugnot"

const (
	maxNameLen      = 32
	maxMessageLen   = 280
	maxTitleLen     = 80
	maxDetailsLen   = 500
	maxNoteLen      = 280
	renderLatest    = 20
	maxSubmissions  = 32   // per bounty; bounds Render + storage growth
	minBountyReward = 1000 // ugnot; stops 1-ugnot spam bounties
)

// Bounty statuses.
const (
	StatusOpen      = "open"
	StatusPaid      = "paid"
	StatusCancelled = "cancelled"
)

// GuestEntry is one signed line in the guestbook.
type GuestEntry struct {
	ID      int
	Signer  address
	Name    string
	Message string
	Cheers  int
	Height  int64
}

// Submission is one hunter's delivered work for a bounty.
type Submission struct {
	Hunter address
	Note   string
	Height int64
}

// Bounty is one escrowed job on the board.
type Bounty struct {
	ID           int
	Poster       address
	Title        string
	Details      string
	Reward       int64 // ugnot held in escrow while Status == open
	Status       string
	ExpiryHeight int64 // 0 = never expires
	CreatedAt    int64 // block height when posted
	Winner       address
	Submissions  []Submission
}

// TipRecord is one tip left in the jar.
type TipRecord struct {
	Tipper  address
	Amount  int64
	Message string
	Height  int64
}

var (
	host       address // deployer; the only address that may withdraw tips
	entries    []GuestEntry
	bounties   []Bounty
	tips       []TipRecord
	cheered    = make(map[string]bool) // "<entryID>:<address>" -> true
	tipsHeld   int64                   // ugnot in the tip pool, not yet withdrawn
	totalTips  int64                   // lifetime ugnot tipped
	totalPaid  int64                   // lifetime ugnot paid out to hunters
	openEscrow int64                   // ugnot currently escrowed in open bounties
)

func init(cur realm) {
	host = cur.Previous().Address()
}

// ---------------------------------------------------------------------------
// Guestbook
// ---------------------------------------------------------------------------

// SignGuestbook adds a line to the guestbook. Name 1-32 chars, message
// 1-280 chars. Markdown-breaking characters are stripped before storage.
func SignGuestbook(cur realm, name string, message string) int {
	caller := requireUserCall(cur)
	name = clean(name)
	message = clean(message)
	if len(name) == 0 || len(name) > maxNameLen {
		panic("hearthside: name must be 1-32 characters")
	}
	if len(message) == 0 || len(message) > maxMessageLen {
		panic("hearthside: message must be 1-280 characters")
	}
	id := len(entries)
	chain.Emit("GuestbookSigned", "id", strconv.Itoa(id), "signer", string(caller))
	entries = append(entries, GuestEntry{
		ID:      id,
		Signer:  caller,
		Name:    name,
		Message: message,
		Height:  runtime.ChainHeight(),
	})
	return id
}

// Cheer raises a mug to a guestbook entry. One cheer per address per entry,
// and you cannot cheer your own line.
func Cheer(cur realm, entryID int) int {
	caller := requireUserCall(cur)
	if entryID < 0 || entryID >= len(entries) {
		panic("hearthside: no such guestbook entry")
	}
	if entries[entryID].Signer == caller {
		panic("hearthside: you cannot cheer your own entry")
	}
	key := strconv.Itoa(entryID) + ":" + string(caller)
	if cheered[key] {
		panic("hearthside: already cheered this entry")
	}
	cheered[key] = true
	entries[entryID].Cheers++
	return entries[entryID].Cheers
}

// GuestbookCount returns how many lines the guestbook holds.
func GuestbookCount() int { return len(entries) }

// ---------------------------------------------------------------------------
// Bounty board (real escrow)
// ---------------------------------------------------------------------------

// PostBounty pins a job to the board and escrows the ugnot sent with the
// call as its reward. expiryHeight is a block height after which the poster
// may reclaim an unpaid bounty; pass 0 for no expiry.
func PostBounty(cur realm, title string, details string, expiryHeight int64) int {
	poster := requireUserCall(cur)
	reward := requirePayment()
	if reward < minBountyReward {
		panic("hearthside: bounty reward must be at least 1000 ugnot")
	}
	title = clean(title)
	details = clean(details)
	if len(title) == 0 || len(title) > maxTitleLen {
		panic("hearthside: title must be 1-80 characters")
	}
	if len(details) > maxDetailsLen {
		panic("hearthside: details must be at most 500 characters")
	}
	if expiryHeight != 0 && expiryHeight <= runtime.ChainHeight() {
		panic("hearthside: expiryHeight must be 0 or a future block height")
	}
	id := len(bounties)
	bounties = append(bounties, Bounty{
		ID:           id,
		Poster:       poster,
		Title:        title,
		Details:      details,
		Reward:       reward,
		Status:       StatusOpen,
		ExpiryHeight: expiryHeight,
		CreatedAt:    runtime.ChainHeight(),
	})
	openEscrow += reward
	chain.Emit("BountyPosted", "id", strconv.Itoa(id), "poster", string(poster),
		"reward", strconv.FormatInt(reward, 10))
	return id
}

// SubmitWork delivers work for an open bounty: a link or short note.
// One submission per hunter per bounty; the poster cannot hunt their own job.
func SubmitWork(cur realm, bountyID int, note string) int {
	hunter := requireUserCall(cur)
	b := openBounty(bountyID)
	if b.Poster == hunter {
		panic("hearthside: poster cannot submit to their own bounty")
	}
	if b.ExpiryHeight != 0 && runtime.ChainHeight() > b.ExpiryHeight {
		panic("hearthside: bounty has expired")
	}
	if len(b.Submissions) >= maxSubmissions {
		panic("hearthside: this bounty already has 32 submissions")
	}
	note = clean(note)
	if len(note) == 0 || len(note) > maxNoteLen {
		panic("hearthside: note must be 1-280 characters")
	}
	for _, s := range b.Submissions {
		if s.Hunter == hunter {
			panic("hearthside: already submitted to this bounty")
		}
	}
	b.Submissions = append(b.Submissions, Submission{
		Hunter: hunter,
		Note:   note,
		Height: runtime.ChainHeight(),
	})
	bounties[bountyID] = *b
	chain.Emit("WorkSubmitted", "bounty", strconv.Itoa(bountyID),
		"hunter", string(hunter))
	return len(b.Submissions) - 1
}

// Approve pays the full escrow to the hunter behind submission `index`.
// Poster only. State is finalised before any coin moves.
func Approve(cur realm, bountyID int, index int) {
	caller := requireUserCall(cur)
	b := openBounty(bountyID)
	if b.Poster != caller {
		panic("hearthside: only the poster can approve")
	}
	if index < 0 || index >= len(b.Submissions) {
		panic("hearthside: no such submission")
	}
	winner := b.Submissions[index].Hunter
	reward := b.Reward
	b.Status = StatusPaid
	b.Winner = winner
	bounties[bountyID] = *b
	openEscrow -= reward
	totalPaid += reward
	chain.Emit("BountyPaid", "bounty", strconv.Itoa(bountyID),
		"winner", string(winner), "reward", strconv.FormatInt(reward, 10))
	pay(cur, winner, reward)
}

// Cancel refunds the escrow to the poster. Allowed only while nobody has
// submitted yet, so hunters' work cannot be stranded unpaid by a cancel;
// after expiry the poster may reclaim regardless (ReclaimExpired).
func Cancel(cur realm, bountyID int) {
	caller := requireUserCall(cur)
	b := openBounty(bountyID)
	if b.Poster != caller {
		panic("hearthside: only the poster can cancel")
	}
	if len(b.Submissions) > 0 {
		panic("hearthside: submissions exist; approve one or wait for expiry")
	}
	refund(cur, b)
}

// ReclaimExpired refunds the escrow to the poster once the expiry height
// has passed with no approval.
func ReclaimExpired(cur realm, bountyID int) {
	caller := requireUserCall(cur)
	b := openBounty(bountyID)
	if b.Poster != caller {
		panic("hearthside: only the poster can reclaim")
	}
	if b.ExpiryHeight == 0 || runtime.ChainHeight() <= b.ExpiryHeight {
		panic("hearthside: bounty has not expired")
	}
	refund(cur, b)
}

// BountyCount returns how many bounties have ever been posted.
func BountyCount() int { return len(bounties) }

// OpenBountyCount returns how many bounties are still open for submissions.
func OpenBountyCount() int {
	n := 0
	for _, b := range bounties {
		if b.Status == StatusOpen {
			n++
		}
	}
	return n
}

// OpenEscrow returns the ugnot currently escrowed in open bounties.
func OpenEscrow() int64 { return openEscrow }

// TotalPaid returns the lifetime ugnot paid to hunters.
func TotalPaid() int64 { return totalPaid }

// GetBounty returns a one-line summary of a bounty (qeval-friendly).
func GetBounty(bountyID int) string {
	if bountyID < 0 || bountyID >= len(bounties) {
		return "no such bounty"
	}
	b := bounties[bountyID]
	return "#" + strconv.Itoa(b.ID) + " [" + b.Status + "] " + b.Title +
		" — reward " + ugnot(b.Reward) + ", submissions " +
		strconv.Itoa(len(b.Submissions)) + ", poster " + string(b.Poster)
}

// ---------------------------------------------------------------------------
// Tip jar
// ---------------------------------------------------------------------------

// Tip drops the ugnot sent with the call into the host's tip jar, with an
// optional short message.
func Tip(cur realm, message string) {
	tipper := requireUserCall(cur)
	amount := requirePayment()
	message = clean(message)
	if len(message) > maxMessageLen {
		panic("hearthside: message must be at most 280 characters")
	}
	tipsHeld += amount
	totalTips += amount
	chain.Emit("TipReceived", "tipper", string(tipper),
		"amount", strconv.FormatInt(amount, 10))
	tips = append(tips, TipRecord{
		Tipper:  tipper,
		Amount:  amount,
		Message: message,
		Height:  runtime.ChainHeight(),
	})
}

// WithdrawTips pays `amount` ugnot from the tip pool to the host. Host only.
func WithdrawTips(cur realm, amount int64) {
	caller := requireUserCall(cur)
	if string(host) == "" || caller != host {
		panic("hearthside: only the host can withdraw tips")
	}
	if amount <= 0 || amount > tipsHeld {
		panic("hearthside: amount must be between 1 and the tip pool balance")
	}
	tipsHeld -= amount
	pay(cur, host, amount)
}

// TipsHeld returns the ugnot currently sitting in the tip jar.
func TipsHeld() int64 { return tipsHeld }

// Host returns the tavern host (the deployer).
func Host() address { return host }

// Stats returns a one-line summary of the whole tavern (qeval-friendly).
func Stats() string {
	return "guestbook " + strconv.Itoa(len(entries)) +
		" · bounties " + strconv.Itoa(len(bounties)) +
		" · open escrow " + ugnot(openEscrow) +
		" · paid to hunters " + ugnot(totalPaid) +
		" · tips held " + ugnot(tipsHeld) +
		" · lifetime tips " + ugnot(totalTips)
}

// ---------------------------------------------------------------------------
// Render (gnoweb)
// ---------------------------------------------------------------------------

// Render serves the tavern pages: "" home, "guestbook", "bounties",
// "bounty/<id>", "tips", "leaderboard".
func Render(path string) string {
	switch {
	case path == "":
		return renderHome()
	case path == "guestbook":
		return renderGuestbook()
	case path == "bounties":
		return renderBounties()
	case path == "tips":
		return renderTips()
	case path == "leaderboard":
		return renderLeaderboard()
	case strings.HasPrefix(path, "bounty/"):
		id, err := strconv.Atoi(strings.TrimPrefix(path, "bounty/"))
		if err != nil || id < 0 || id >= len(bounties) {
			return "# Hearthside\n\nNo such bounty. [Back to the board](bounties)\n"
		}
		return renderBounty(bounties[id])
	default:
		return "# Hearthside\n\nThat corner of the tavern does not exist. " +
			"[Home]() · [Guestbook](guestbook) · [Bounty board](bounties)\n"
	}
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Hearthside — a tavern on Gno.land\n\n")
	b.WriteString("Sign the guestbook, pin a bounty with real escrow, " +
		"or leave a tip in the jar. Every line below is realm state, " +
		"written by a transaction.\n\n")
	b.WriteString("**" + Stats() + "**\n\n")
	b.WriteString("- [Guestbook](guestbook) — who has been by\n")
	b.WriteString("- [Bounty board](bounties) — open jobs, escrowed in ugnot\n")
	b.WriteString("- [Tip jar](tips) — leave something for the host\n")
	b.WriteString("- [Leaderboard](leaderboard) — most-cheered lines, paid hunters\n\n")
	b.WriteString("## How to use the Actions tab\n\n")
	b.WriteString("1. **SignGuestbook(name, message)** — sign the guestbook.\n")
	b.WriteString("2. **Cheer(entryID)** — raise a mug (not your own line).\n")
	b.WriteString("3. **PostBounty(title, details, expiryHeight)** with ugnot sent — " +
		"the reward is escrowed in this realm until you Approve a submission " +
		"or Cancel/ReclaimExpired refunds it.\n")
	b.WriteString("4. **SubmitWork(bountyID, note)** — deliver work, e.g. a link.\n")
	b.WriteString("5. **Tip(message)** with ugnot sent — fill the jar.\n\n")
	b.WriteString("## Latest in the guestbook\n\n")
	writeEntries(&b, renderLatest)
	b.WriteString("\n## Open bounties\n\n")
	writeOpenBounties(&b)
	return b.String()
}

func renderGuestbook() string {
	var b strings.Builder
	b.WriteString("# Guestbook\n\n[Home]() · [Bounty board](bounties)\n\n")
	if len(entries) > 50 {
		b.WriteString("_Showing the latest 50 of " +
			strconv.Itoa(len(entries)) + " lines._\n\n")
	}
	writeEntries(&b, 50)
	return b.String()
}

func renderTips() string {
	var b strings.Builder
	b.WriteString("# Tip jar\n\n[Home]() · [Guestbook](guestbook)\n\n")
	b.WriteString("In the jar now: **" + ugnot(tipsHeld) + "** · lifetime: **" +
		ugnot(totalTips) + "** · host: `" + string(host) + "`\n\n")
	b.WriteString("Leave a tip with **Tip(message)** and ugnot sent with the call. " +
		"Only the host can withdraw, never more than the pool.\n\n")
	if len(tips) == 0 {
		b.WriteString("_The jar is empty. Be the first to clink._\n")
		return b.String()
	}
	shown := 0
	for i := len(tips) - 1; i >= 0 && shown < renderLatest; i-- {
		t := tips[i]
		line := "- `" + string(t.Tipper) + "` tipped " + ugnot(t.Amount)
		if t.Message != "" {
			line += " — " + t.Message
		}
		b.WriteString(line + "\n")
		shown++
	}
	return b.String()
}

func renderLeaderboard() string {
	var b strings.Builder
	b.WriteString("# Leaderboard\n\n[Home]() · [Bounty board](bounties)\n\n")
	b.WriteString("## Most-cheered guestbook lines\n\n")
	best := -1
	for i, e := range entries {
		if best < 0 || e.Cheers > entries[best].Cheers {
			best = i
		}
	}
	if best < 0 || entries[best].Cheers == 0 {
		b.WriteString("_No cheers yet. Sign the guestbook and earn one._\n")
	} else {
		e := entries[best]
		b.WriteString("- **" + e.Name + "**: " + e.Message + " — " +
			strconv.Itoa(e.Cheers) + " cheer(s)\n")
	}
	b.WriteString("\n## Hunters paid\n\n")
	paid := 0
	for _, bt := range bounties {
		if bt.Status == StatusPaid {
			b.WriteString("- `" + string(bt.Winner) + "` earned " +
				ugnot(bt.Reward) + " for [#" + strconv.Itoa(bt.ID) + " " +
				bt.Title + "](bounty/" + strconv.Itoa(bt.ID) + ")\n")
			paid++
		}
	}
	if paid == 0 {
		b.WriteString("_No bounty has been paid yet. Post one, hunt one._\n")
	}
	return b.String()
}

func renderBounties() string {
	var b strings.Builder
	b.WriteString("# Bounty board\n\n[Home]() · [Guestbook](guestbook)\n\n")
	b.WriteString("Rewards are escrowed in this realm when a bounty is " +
		"posted and paid in full on approval. No fees.\n\n")
	if len(bounties) == 0 {
		b.WriteString("_No bounties yet. Pin the first one._\n")
		return b.String()
	}
	for i := len(bounties) - 1; i >= 0; i-- {
		bt := bounties[i]
		b.WriteString("- [#" + strconv.Itoa(bt.ID) + " " + bt.Title +
			"](bounty/" + strconv.Itoa(bt.ID) + ") — " + displayStatus(bt) +
			", " + ugnot(bt.Reward) + ", " +
			strconv.Itoa(len(bt.Submissions)) + " submission(s)\n")
	}
	return b.String()
}

func renderBounty(bt Bounty) string {
	var b strings.Builder
	b.WriteString("# Bounty #" + strconv.Itoa(bt.ID) + ": " + bt.Title + "\n\n")
	b.WriteString("[Home]() · [Bounty board](bounties)\n\n")
	b.WriteString("- Status: **" + displayStatus(bt) + "**\n")
	b.WriteString("- Reward (escrowed): **" + ugnot(bt.Reward) + "**\n")
	b.WriteString("- Poster: `" + string(bt.Poster) + "`\n")
	b.WriteString("- Posted at block height: " +
		strconv.FormatInt(bt.CreatedAt, 10) + "\n")
	if bt.ExpiryHeight != 0 {
		b.WriteString("- Expires at block height: " +
			strconv.FormatInt(bt.ExpiryHeight, 10) + "\n")
	}
	if string(bt.Winner) != "" {
		b.WriteString("- Winner: `" + string(bt.Winner) + "`\n")
	}
	if bt.Details != "" {
		b.WriteString("\n" + bt.Details + "\n")
	}
	b.WriteString("\n## Submissions\n\n")
	if len(bt.Submissions) == 0 {
		b.WriteString("_None yet._\n")
	}
	for i, s := range bt.Submissions {
		b.WriteString(strconv.Itoa(i) + ". `" + string(s.Hunter) + "` — " +
			s.Note + "\n")
	}
	return b.String()
}

// displayStatus labels an open-but-past-expiry bounty as expired, which is
// what a visitor actually needs to know before hunting it.
func displayStatus(bt Bounty) string {
	if bt.Status == StatusOpen && bt.ExpiryHeight != 0 &&
		runtime.ChainHeight() > bt.ExpiryHeight {
		return "expired (poster may reclaim)"
	}
	return bt.Status
}

func writeEntries(b *strings.Builder, limit int) {
	if len(entries) == 0 {
		b.WriteString("_Nobody has signed yet. Be the first._\n")
		return
	}
	shown := 0
	for i := len(entries) - 1; i >= 0 && shown < limit; i-- {
		e := entries[i]
		b.WriteString("- **" + e.Name + "** (`" + string(e.Signer) + "`): " +
			e.Message + " — " + strconv.Itoa(e.Cheers) + " cheer(s)\n")
		shown++
	}
}

func writeOpenBounties(b *strings.Builder) {
	found := false
	for i := len(bounties) - 1; i >= 0; i-- {
		if bounties[i].Status != StatusOpen {
			continue
		}
		found = true
		bt := bounties[i]
		b.WriteString("- [#" + strconv.Itoa(bt.ID) + " " + bt.Title +
			"](bounty/" + strconv.Itoa(bt.ID) + ") — " + ugnot(bt.Reward) + "\n")
	}
	if !found {
		b.WriteString("_No open bounties right now._\n")
	}
}

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

// requireUserCall authenticates a direct wallet call and returns the caller.
// IsUserCall (not IsUser) is required before trusting OriginSend: in a
// MsgRun script the sent coins stay with the sender while OriginSend still
// reports them.
func requireUserCall(cur realm) address {
	if !cur.IsCurrent() {
		panic("hearthside: realm is not current")
	}
	if !cur.Previous().IsUserCall() {
		panic("hearthside: call this directly from your wallet")
	}
	return cur.Previous().Address()
}

// requirePayment reads the coin envelope of a payable call: exactly one
// denom, ugnot, amount > 0. The chain has already moved these coins into
// this realm's account for a direct user call.
func requirePayment() int64 {
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != Denom || sent[0].Amount <= 0 {
		panic("hearthside: send ugnot with this call")
	}
	return sent[0].Amount
}

func openBounty(bountyID int) *Bounty {
	if bountyID < 0 || bountyID >= len(bounties) {
		panic("hearthside: no such bounty")
	}
	b := bounties[bountyID]
	if b.Status != StatusOpen {
		panic("hearthside: bounty is not open")
	}
	return &b
}

func refund(cur realm, b *Bounty) {
	reward := b.Reward
	poster := b.Poster
	b.Status = StatusCancelled
	bounties[b.ID] = *b
	openEscrow -= reward
	pay(cur, poster, reward)
}

// pay sends ugnot out of this realm's own account. Callers must finalise
// state before calling pay.
func pay(cur realm, to address, amount int64) {
	banker.NewBanker(banker.BankerTypeRealmSend, cur).
		SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin(Denom, amount)))
}

// clean trims space and strips characters that would break the Markdown
// Render pages or smuggle links into the guestbook.
func clean(s string) string {
	var b strings.Builder
	for _, r := range strings.TrimSpace(s) {
		switch r {
		case '\n', '\r', '\t':
			b.WriteRune(' ')
		case '|', '`', '[', ']', '<', '>', '#', '!':
			// dropped; underscores/parentheses survive so URLs in
			// submission notes stay intact, and without [ ] no
			// Markdown link can be smuggled in
			// dropped
		default:
			b.WriteRune(r)
		}
	}
	return strings.TrimSpace(b.String())
}

// ugnot formats an amount for humans: whole GNOT when it divides evenly,
// otherwise raw ugnot so no precision is ever hidden.
func ugnot(amount int64) string {
	if amount != 0 && amount%1_000_000 == 0 {
		return strconv.FormatInt(amount/1_000_000, 10) + " GNOT (" +
			strconv.FormatInt(amount, 10) + " ugnot)"
	}
	return strconv.FormatInt(amount, 10) + " ugnot"
}
