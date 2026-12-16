// Package tavernquestboard is the Tavern Quest Board: an on-chain bounty
// board with escrowed rewards, built as a single Gno realm.
//
// The flow mirrors a tavern notice board, except the coin purse is real:
//
//  1. A poster pins a quest to the board and escrows the bounty (ugnot sent
//     with the PostQuest call) inside this realm. The poster cannot take it
//     back once a hunter has claimed the quest.
//  2. A hunter accepts the quest, does the work off-chain, and submits proof
//     (a link or a short text) on-chain.
//  3. The poster reviews the proof and releases the escrow to the hunter, or
//     rejects it with a reason and the hunter may try again.
//  4. Nobody can hold the purse hostage forever:
//     - if the deadline passes with no proof submitted, anyone may trigger
//     RefundExpired and the escrow returns to the poster;
//     - if proof was submitted and the poster stays silent past the review
//     window, anyone may trigger ReleaseExpired and the hunter is paid.
//
// All state lives in this realm, Render() draws the board for gnoweb, and
// every transition emits a chain event. There is no admin, no fee, and no
// upgrade key: the escrow rules above are the whole contract.
package tavernquestboard

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"
)

const (
	// denom is the native coin this board escrows. 1 GNOT = 1_000_000 ugnot.
	denom = "ugnot"

	maxTitleLen = 80
	maxDescLen  = 500
	maxProofLen = 500

	// Quest duration bounds: long enough to do real work, short enough that
	// escrow can never be locked away for years by accident.
	minDurationSeconds = 60
	maxDurationSeconds = 90 * 24 * 60 * 60 // 90 days

	// The review window is how long a poster may stay silent after proof is
	// submitted before the hunter is paid automatically. It scales with the
	// quest duration (a quarter of it), clamped to [60s, 3 days], so short
	// demo quests settle quickly and long quests give posters real time.
	minReviewSeconds = 60
	maxReviewSeconds = 3 * 24 * 60 * 60 // 3 days
)

// Status is the lifecycle state of a quest.
type Status int

const (
	StatusOpen      Status = iota // pinned, waiting for a hunter
	StatusClaimed                 // a hunter is working on it
	StatusSubmitted               // proof submitted, awaiting poster review
	StatusPaid                    // escrow released to the hunter (final)
	StatusRefunded                // escrow returned to the poster (final)
)

func (s Status) String() string {
	switch s {
	case StatusOpen:
		return "open"
	case StatusClaimed:
		return "claimed"
	case StatusSubmitted:
		return "submitted"
	case StatusPaid:
		return "paid"
	case StatusRefunded:
		return "refunded"
	}
	return "unknown"
}

// Quest is one bounty pinned to the board.
type Quest struct {
	ID          uint64
	Poster      address
	Hunter      address // zero address until claimed
	Title       string
	Description string
	Bounty      int64 // ugnot held in escrow for this quest
	Status      Status
	CreatedAt   int64 // unix seconds
	Deadline    int64 // unix seconds; proof must arrive before this
	Proof       string
	SubmittedAt int64 // unix seconds, 0 until proof is submitted
	ReviewBy    int64 // unix seconds; after this, silent poster => hunter paid
	Rejections  int
	LastReject  string
}

var (
	// self is this realm's own address, captured at deployment. Escrowed
	// bounties sit at this address until they are paid out or refunded.
	self address

	quests []*Quest // quests[id-1]; IDs start at 1 and are never reused

	// Lifetime accounting. Invariant at all times:
	//   totalEscrowed == totalPaid + totalRefunded + EscrowHeld()
	// and the realm's ugnot balance covers EscrowHeld().
	totalEscrowed int64
	totalPaid     int64
	totalRefunded int64
)

func init(cur realm) {
	self = cur.Address()
}

// PostQuest pins a new quest to the board, escrowing the ugnot sent with the
// call as its bounty. It returns the new quest ID.
//
// Must be called directly by a user (gnokey maketx call / a wallet) with
// -send <amount>ugnot: only a direct user call guarantees the sent coins
// landed at this realm's address. durationSeconds is how long hunters have
// to submit proof, between 60 seconds and 90 days.
func PostQuest(cur realm, title, description string, durationSeconds int64) uint64 {
	poster, bounty := receiveBounty(cur)
	checkText("title", title, maxTitleLen)
	checkText("description", description, maxDescLen)
	if durationSeconds < minDurationSeconds || durationSeconds > maxDurationSeconds {
		panic("durationSeconds must be between " + strconv.FormatInt(minDurationSeconds, 10) +
			" and " + strconv.FormatInt(maxDurationSeconds, 10))
	}

	now := time.Now().Unix()
	q := &Quest{
		ID:          uint64(len(quests)) + 1,
		Poster:      poster,
		Title:       title,
		Description: description,
		Bounty:      bounty,
		Status:      StatusOpen,
		CreatedAt:   now,
		Deadline:    now + durationSeconds,
	}
	quests = append(quests, q)
	totalEscrowed += bounty

	chain.Emit("QuestPosted",
		"id", strconv.FormatUint(q.ID, 10),
		"poster", poster.String(),
		"bounty", strconv.FormatInt(bounty, 10),
		"deadline", strconv.FormatInt(q.Deadline, 10),
	)
	return q.ID
}

// AcceptQuest claims an open quest for the caller. The poster cannot claim
// their own quest, and an expired quest cannot be claimed.
func AcceptQuest(cur realm, id uint64) {
	requireNoCoins()
	q := mustGet(id)
	caller := cur.Previous().Address()
	if q.Status != StatusOpen {
		panic("quest " + strconv.FormatUint(id, 10) + " is not open (status: " + q.Status.String() + ")")
	}
	if caller == q.Poster {
		panic("the poster cannot claim their own quest")
	}
	if time.Now().Unix() >= q.Deadline {
		panic("quest " + strconv.FormatUint(id, 10) + " has expired; trigger RefundExpired instead")
	}
	q.Hunter = caller
	q.Status = StatusClaimed
	chain.Emit("QuestAccepted",
		"id", strconv.FormatUint(id, 10),
		"hunter", caller.String(),
	)
}

// AbandonQuest returns a claimed quest to the board. Only the hunter who
// claimed it may abandon it, and only before proof is submitted.
func AbandonQuest(cur realm, id uint64) {
	requireNoCoins()
	q := mustGet(id)
	caller := cur.Previous().Address()
	if q.Status != StatusClaimed {
		panic("only a claimed quest can be abandoned (status: " + q.Status.String() + ")")
	}
	if caller != q.Hunter {
		panic("only the hunter who claimed this quest can abandon it")
	}
	q.Hunter = ""
	q.Status = StatusOpen
	chain.Emit("QuestAbandoned",
		"id", strconv.FormatUint(id, 10),
		"hunter", caller.String(),
	)
}

// SubmitProof records the hunter's proof of work (a link or short text) and
// starts the poster's review window. Only the claiming hunter may submit,
// and only before the deadline.
func SubmitProof(cur realm, id uint64, proof string) {
	requireNoCoins()
	q := mustGet(id)
	caller := cur.Previous().Address()
	if q.Status != StatusClaimed {
		panic("proof can only be submitted for a claimed quest (status: " + q.Status.String() + ")")
	}
	if caller != q.Hunter {
		panic("only the hunter who claimed this quest can submit proof")
	}
	checkText("proof", proof, maxProofLen)
	now := time.Now().Unix()
	if now >= q.Deadline {
		panic("the deadline has passed; proof can no longer be submitted")
	}
	q.Proof = proof
	q.SubmittedAt = now
	q.ReviewBy = now + reviewWindow(q.Deadline-q.CreatedAt)
	q.Status = StatusSubmitted
	chain.Emit("ProofSubmitted",
		"id", strconv.FormatUint(id, 10),
		"hunter", caller.String(),
		"reviewBy", strconv.FormatInt(q.ReviewBy, 10),
	)
}

// ReleaseQuest pays the escrowed bounty to the hunter. Only the poster may
// release, and only after proof has been submitted.
func ReleaseQuest(cur realm, id uint64) {
	requireNoCoins()
	q := mustGet(id)
	if cur.Previous().Address() != q.Poster {
		panic("only the poster can release the bounty")
	}
	if q.Status != StatusSubmitted {
		panic("bounty can only be released after proof is submitted (status: " + q.Status.String() + ")")
	}
	payHunter(cur, q, "released by poster")
}

// RejectProof sends a submitted quest back to the hunter with a reason, so
// they can fix the work and submit again before the deadline. Only the
// poster may reject. Rejecting does not move any coins.
func RejectProof(cur realm, id uint64, reason string) {
	requireNoCoins()
	q := mustGet(id)
	if cur.Previous().Address() != q.Poster {
		panic("only the poster can reject proof")
	}
	if q.Status != StatusSubmitted {
		panic("only submitted proof can be rejected (status: " + q.Status.String() + ")")
	}
	checkText("reason", reason, maxProofLen)
	q.Proof = ""
	q.SubmittedAt = 0
	q.ReviewBy = 0
	q.Rejections++
	q.LastReject = reason
	q.Status = StatusClaimed
	chain.Emit("ProofRejected",
		"id", strconv.FormatUint(id, 10),
		"poster", q.Poster.String(),
		"rejections", strconv.Itoa(q.Rejections),
	)
}

// CancelQuest takes an unclaimed quest off the board and refunds the bounty
// to the poster. Only the poster may cancel, and only while no hunter has
// claimed the quest: once claimed, the escrow is committed until the
// deadline rules settle it.
func CancelQuest(cur realm, id uint64) {
	requireNoCoins()
	q := mustGet(id)
	if cur.Previous().Address() != q.Poster {
		panic("only the poster can cancel this quest")
	}
	if q.Status != StatusOpen {
		panic("only an unclaimed quest can be cancelled (status: " + q.Status.String() + ")")
	}
	refundPoster(cur, q, "cancelled by poster")
}

// RefundExpired returns the bounty to the poster when the deadline has
// passed and no proof is awaiting review (quest still open or claimed).
// Anyone may trigger it; the coins always go to the poster. This is the
// board's auto-refund: escrow can never be stranded by an absent hunter.
func RefundExpired(cur realm, id uint64) {
	requireNoCoins()
	q := mustGet(id)
	if q.Status != StatusOpen && q.Status != StatusClaimed {
		panic("only an open or claimed quest can be refunded on expiry (status: " + q.Status.String() + ")")
	}
	if time.Now().Unix() < q.Deadline {
		panic("quest " + strconv.FormatUint(id, 10) + " has not expired yet")
	}
	refundPoster(cur, q, "deadline passed without proof")
}

// ReleaseExpired pays the hunter when proof was submitted and the poster
// stayed silent past the review window. Anyone may trigger it; the coins
// always go to the hunter. A poster cannot take the work and keep the purse.
func ReleaseExpired(cur realm, id uint64) {
	requireNoCoins()
	q := mustGet(id)
	if q.Status != StatusSubmitted {
		panic("only a quest with submitted proof can be released on expiry (status: " + q.Status.String() + ")")
	}
	if time.Now().Unix() < q.ReviewBy {
		panic("the poster's review window has not ended yet")
	}
	payHunter(cur, q, "poster silent past review window")
}

// QuestCount returns how many quests have ever been posted.
func QuestCount() uint64 {
	return uint64(len(quests))
}

// EscrowHeld returns the ugnot currently locked in escrow for unsettled
// quests. The realm's balance always covers at least this amount.
func EscrowHeld() int64 {
	return totalEscrowed - totalPaid - totalRefunded
}

// RealmBalance returns the ugnot actually held at this realm's address.
func RealmBalance() int64 {
	return banker.NewReadonlyBanker().GetCoin(self, denom)
}

// Stats returns the board's lifetime accounting as one line of text.
func Stats() string {
	return "quests=" + strconv.FormatUint(QuestCount(), 10) +
		" escrowed=" + strconv.FormatInt(totalEscrowed, 10) + "ugnot" +
		" paid=" + strconv.FormatInt(totalPaid, 10) + "ugnot" +
		" refunded=" + strconv.FormatInt(totalRefunded, 10) + "ugnot" +
		" held=" + strconv.FormatInt(EscrowHeld(), 10) + "ugnot"
}

// QuestInfo returns one quest as Markdown (the same card Render shows).
func QuestInfo(id uint64) string {
	q := get(id)
	if q == nil {
		return "Quest " + strconv.FormatUint(id, 10) + " not found."
	}
	return questCard(q, true)
}

// reviewWindow scales the poster's review time with the quest duration.
func reviewWindow(duration int64) int64 {
	w := duration / 4
	if w < minReviewSeconds {
		return minReviewSeconds
	}
	if w > maxReviewSeconds {
		return maxReviewSeconds
	}
	return w
}

// receiveBounty validates the payment envelope of a PostQuest call and
// returns the poster and the escrowed amount.
//
// The two checks are a pair. unsafe.OriginSend() describes what the
// transaction attached, not what this realm received: only when the previous
// realm is a plain user call (no intermediate realm, no maketx run script)
// are those coins guaranteed to have landed at this realm's address.
func receiveBounty(cur realm) (address, int64) {
	if !cur.Previous().IsUserCall() {
		panic("PostQuest must be called directly by a user (maketx call / wallet), not through another realm")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != denom || sent[0].Amount <= 0 {
		panic("send ugnot, and only ugnot, with the call to escrow the bounty (e.g. -send 1000000ugnot)")
	}
	return cur.Previous().Address(), sent[0].Amount
}

// requireNoCoins rejects coins attached to non-payable calls, so ugnot can
// never get stuck in the realm outside a quest's escrow accounting.
func requireNoCoins() {
	if len(unsafe.OriginSend()) != 0 {
		panic("do not send coins with this call; only PostQuest takes a bounty")
	}
}

// payHunter settles a quest by paying its bounty to the hunter. State is
// updated before the transfer; if the transfer fails the whole transaction
// aborts and nothing changes.
func payHunter(cur realm, q *Quest, how string) {
	q.Status = StatusPaid
	totalPaid += q.Bounty
	pay(cur, q.Hunter, q.Bounty)
	chain.Emit("QuestPaid",
		"id", strconv.FormatUint(q.ID, 10),
		"hunter", q.Hunter.String(),
		"bounty", strconv.FormatInt(q.Bounty, 10),
		"how", how,
	)
}

// refundPoster settles a quest by returning its bounty to the poster.
func refundPoster(cur realm, q *Quest, how string) {
	q.Status = StatusRefunded
	totalRefunded += q.Bounty
	pay(cur, q.Poster, q.Bounty)
	chain.Emit("QuestRefunded",
		"id", strconv.FormatUint(q.ID, 10),
		"poster", q.Poster.String(),
		"bounty", strconv.FormatInt(q.Bounty, 10),
		"how", how,
	)
}

// pay moves ugnot out of this realm's own address. A BankerTypeRealmSend
// banker can only spend the current realm's balance, which is exactly the
// escrow purse.
func pay(cur realm, to address, amount int64) {
	if amount == 0 {
		return
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin(denom, amount)))
}

func get(id uint64) *Quest {
	if id == 0 || id > uint64(len(quests)) {
		return nil
	}
	return quests[id-1]
}

func mustGet(id uint64) *Quest {
	q := get(id)
	if q == nil {
		panic("quest " + strconv.FormatUint(id, 10) + " not found")
	}
	return q
}

// checkText enforces non-empty, length-capped, control-character-free text
// for anything a user pins to the board.
func checkText(field, s string, maxLen int) {
	if len(s) == 0 {
		panic(field + " must not be empty")
	}
	if len(s) > maxLen {
		panic(field + " is too long: at most " + strconv.Itoa(maxLen) + " bytes")
	}
	if !utf8.ValidString(s) {
		panic(field + " must be valid UTF-8")
	}
	for _, c := range s {
		if c < 0x20 || c == 0x7f {
			panic(field + " must not contain control characters")
		}
	}
}

// escapeMD neutralizes Markdown in user-supplied text so a quest title can
// never break out of its card or inject links/images into the board page.
func escapeMD(s string) string {
	r := strings.NewReplacer(
		`\`, `\\`,
		"`", "\\`",
		"*", `\*`,
		"_", `\_`,
		"[", `\[`,
		"]", `\]`,
		"(", `\(`,
		")", `\)`,
		"<", `\<`,
		">", `\>`,
		"#", `\#`,
		"|", `\|`,
	)
	return r.Replace(s)
}

// formatGNOT renders ugnot as a human GNOT amount, e.g. 1500000 -> "1.5 GNOT".
func formatGNOT(ugnot int64) string {
	whole := ugnot / 1000000
	frac := ugnot % 1000000
	if frac == 0 {
		return strconv.FormatInt(whole, 10) + " GNOT"
	}
	fracStr := strconv.FormatInt(frac+1000000, 10)[1:] // zero-padded to 6
	fracStr = strings.TrimRight(fracStr, "0")
	return strconv.FormatInt(whole, 10) + "." + fracStr + " GNOT"
}

func formatTime(unix int64) string {
	if unix == 0 {
		return "-"
	}
	return time.Unix(unix, 0).UTC().Format("2006-01-02 15:04 UTC")
}

// shortAddr trims a g1 address for display: g1qyqs...0aavc
func shortAddr(a address) string {
	s := a.String()
	if len(s) <= 14 {
		return s
	}
	return s[:6] + "..." + s[len(s)-5:]
}

// questCard renders one quest. detail=true includes description and proof.
func questCard(q *Quest, detail bool) string {
	var b strings.Builder
	b.WriteString("### Quest #" + strconv.FormatUint(q.ID, 10) + ": " + escapeMD(q.Title) + "\n\n")
	b.WriteString("- **Bounty:** " + formatGNOT(q.Bounty) + " (" + strconv.FormatInt(q.Bounty, 10) + " ugnot, escrowed)\n")
	b.WriteString("- **Status:** " + q.Status.String() + "\n")
	b.WriteString("- **Poster:** `" + q.Poster.String() + "`\n")
	if q.Hunter != "" {
		b.WriteString("- **Hunter:** `" + q.Hunter.String() + "`\n")
	}
	b.WriteString("- **Deadline:** " + formatTime(q.Deadline) + "\n")
	if detail {
		b.WriteString("\n" + escapeMD(q.Description) + "\n")
		if q.Proof != "" {
			b.WriteString("\n**Proof:** " + escapeMD(q.Proof) + "\n")
			b.WriteString("\nPoster review by: " + formatTime(q.ReviewBy) +
				" (after that, anyone may call `ReleaseExpired` and the hunter is paid).\n")
		}
		if q.Rejections > 0 {
			b.WriteString("\nProof rejected " + strconv.Itoa(q.Rejections) +
				" time(s). Last reason: " + escapeMD(q.LastReject) + "\n")
		}
	}
	return b.String()
}

// Render draws the board for gnoweb.
//
//   - "" or "board": open quests first, then work in progress, then settled.
//   - "quest/<id>": one quest in full.
//   - "hall": hunter leaderboard (quests completed, GNOT earned).
//   - "help": how to post, claim, prove, and settle a quest.
func Render(path string) string {
	switch {
	case path == "" || path == "board":
		return renderBoard()
	case path == "hall":
		return renderHall()
	case path == "help":
		return renderHelp()
	case strings.HasPrefix(path, "quest/"):
		id, err := strconv.ParseUint(strings.TrimPrefix(path, "quest/"), 10, 64)
		if err != nil {
			return "# Tavern Quest Board\n\nUnknown quest path. Try `quest/1`."
		}
		return "# Tavern Quest Board\n\n" + QuestInfo(id)
	default:
		return "# Tavern Quest Board\n\nUnknown page. Pages: board (default), `quest/<id>`, `hall`, `help`."
	}
}

func renderBoard() string {
	var b strings.Builder
	b.WriteString("# Tavern Quest Board\n\n")
	b.WriteString("Pin a quest, escrow the bounty, and let a hunter earn it. " +
		"Every coin below is locked in this realm until the quest settles: " +
		"paid to the hunter on proof, or refunded to the poster on expiry. " +
		"No admin, no fee, no hostage purse.\n\n")
	b.WriteString("**Board:** " + strconv.FormatUint(QuestCount(), 10) + " quest(s) posted, " +
		formatGNOT(EscrowHeld()) + " currently in escrow, " +
		formatGNOT(totalPaid) + " paid to hunters, " +
		formatGNOT(totalRefunded) + " refunded to posters.\n\n")
	b.WriteString("New here? Open the `help` page. Hunters: see the `hall` page.\n")

	sections := []struct {
		title  string
		status Status
	}{
		{"Open quests — claim one", StatusOpen},
		{"Claimed — work in progress", StatusClaimed},
		{"Proof submitted — awaiting poster review", StatusSubmitted},
		{"Settled — paid", StatusPaid},
		{"Settled — refunded", StatusRefunded},
	}
	for _, sec := range sections {
		var cards []string
		for _, q := range quests {
			if q.Status == sec.status {
				cards = append(cards, questCard(q, false))
			}
		}
		if len(cards) == 0 {
			continue
		}
		b.WriteString("\n## " + sec.title + "\n\n")
		// Newest first within a section.
		for i := len(cards) - 1; i >= 0; i-- {
			b.WriteString(cards[i] + "\n")
		}
	}
	if len(quests) == 0 {
		b.WriteString("\n_The board is empty. Be the first to pin a quest: call `PostQuest` with ugnot attached._\n")
	}
	return b.String()
}

func renderHall() string {
	type tally struct {
		hunter    address
		completed int
		earned    int64
	}
	var tallies []*tally
	for _, q := range quests {
		if q.Status != StatusPaid {
			continue
		}
		var found *tally
		for _, t := range tallies {
			if t.hunter == q.Hunter {
				found = t
				break
			}
		}
		if found == nil {
			found = &tally{hunter: q.Hunter}
			tallies = append(tallies, found)
		}
		found.completed++
		found.earned += q.Bounty
	}
	// Simple insertion sort by earnings, descending (board sizes are small).
	for i := 1; i < len(tallies); i++ {
		for j := i; j > 0 && tallies[j].earned > tallies[j-1].earned; j-- {
			tallies[j], tallies[j-1] = tallies[j-1], tallies[j]
		}
	}

	var b strings.Builder
	b.WriteString("# Hall of Hunters\n\n")
	if len(tallies) == 0 {
		b.WriteString("_No quest has been paid yet. The first name here earns the first bragging rights._\n")
		return b.String()
	}
	b.WriteString("| Rank | Hunter | Quests completed | Earned |\n")
	b.WriteString("| --- | --- | --- | --- |\n")
	for i, t := range tallies {
		b.WriteString("| " + strconv.Itoa(i+1) + " | `" + shortAddr(t.hunter) + "` | " +
			strconv.Itoa(t.completed) + " | " + formatGNOT(t.earned) + " |\n")
	}
	return b.String()
}

func renderHelp() string {
	return "# How the Tavern Quest Board works\n\n" +
		"## For posters\n\n" +
		"1. Call `PostQuest(title, description, durationSeconds)` **with ugnot attached** " +
		"(`-send 1000000ugnot` = 1 GNOT). The bounty is escrowed in this realm the moment the quest is pinned.\n" +
		"2. A hunter claims the quest and later submits proof (a link or text).\n" +
		"3. Call `ReleaseQuest(id)` to pay the hunter, or `RejectProof(id, reason)` to send it back for fixes.\n" +
		"4. Changed your mind before anyone claims it? `CancelQuest(id)` refunds you in full.\n" +
		"5. If you go silent after proof arrives, the hunter is paid automatically once the review window ends " +
		"(anyone may call `ReleaseExpired(id)`). Review promptly.\n\n" +
		"## For hunters\n\n" +
		"1. Pick an open quest and call `AcceptQuest(id)`. You cannot claim your own quest.\n" +
		"2. Do the work, then `SubmitProof(id, proof)` before the deadline. Proof is public and permanent, " +
		"so link to the work rather than pasting secrets.\n" +
		"3. The poster releases the bounty, or rejects with a reason and you may resubmit.\n" +
		"4. Poster silent past the review window? Anyone may call `ReleaseExpired(id)` and you are paid.\n" +
		"5. Cannot finish? `AbandonQuest(id)` puts the quest back on the board.\n\n" +
		"## The escrow rules (no exceptions)\n\n" +
		"- Bounties are held by this realm, never by the poster, hunter, or any admin.\n" +
		"- Deadline passes with no proof: `RefundExpired(id)` returns the bounty to the poster. Anyone may trigger it.\n" +
		"- Proof submitted, poster silent past the review window: `ReleaseExpired(id)` pays the hunter. Anyone may trigger it.\n" +
		"- Once a quest is claimed, the poster cannot cancel or reclaim the bounty early.\n" +
		"- There is no fee. The hunter receives the full bounty.\n"
}
