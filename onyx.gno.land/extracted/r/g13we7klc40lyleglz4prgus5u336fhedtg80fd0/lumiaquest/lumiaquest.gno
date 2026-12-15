// Package lumiaquest is the Lumia Quest Board: an on-chain quest board for
// the Gnome Tavern Hackathon (Gno.land / DoraHacks, Dec 2026).
//
// Anyone can post a quest and stake a reward in ugnot. The stake is held in
// escrow by this realm and released only when the poster confirms the work
// is done. Hunters claim open quests, posters complete or cancel them, and
// a public leaderboard tracks renown. Everything renders as Markdown via
// gnoweb — no backend, no external database, state lives in the realm.
//
// Safety model:
//   - Coin-moving entry points are crossing functions: they take `cur realm`
//     first and derive the caller from cur.Previous(), which cannot lie.
//     PostQuest additionally requires a direct user call
//     (cur.Previous().IsUserCall()), reads the amount actually sent via
//     unsafe.OriginSend(), rejects non-ugnot denoms, and verifies the
//     stake really landed in the realm balance before recording escrow —
//     so a payment can never be faked through an intermediate realm and
//     escrow accounting can never exceed the coins held.
//   - Payouts go through a single choke point, payOut(), which sends from
//     the realm balance via the chain banker. A failed send panics and
//     reverts the whole transaction, state included.
//   - Core logic lives in plain helpers that take an explicit caller
//     address, so every rule is unit-testable without a chain.
//   - All inputs are bounded (title/details lengths, a cap of 200 active
//     quests, and a 50-quest render window) so live escrow and the public
//     page stay bounded however long the board runs, and user text is
//     escaped before it reaches the public Markdown board.
package lumiaquest

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
)

// ---------------------------------------------------------------------------
// Types
// ---------------------------------------------------------------------------

const (
	StatusOpen      = iota // posted, waiting for a hunter
	StatusClaimed          // a hunter is working on it
	StatusCompleted        // poster confirmed; escrow released
	StatusCancelled        // poster withdrew; escrow refunded
)

const (
	MaxQuests       = 200 // active quests (OPEN/CLAIMED) allowed at once
	MaxRenderQuests = 50  // quests rendered: the most recent window (display bound)
	MaxTitleLen     = 80
	MaxDetailsLen   = 500
	MinReward       = 1000 // ugnot (0.001 GNOT) — dust filter
	MaxHallShown    = 20   // Hall of Renown entries rendered (display bound)
)

// Quest is one job on the board.
type Quest struct {
	ID      int
	Poster  address
	Hunter  address // zero until claimed
	Title   string
	Details string
	Reward  int64 // ugnot held in escrow
	Status  int
}

// Patron is a tavern regular: check-ins and renown.
type Patron struct {
	Nickname string
	Visits   int64
	Renown   int64 // +1 per completed quest as hunter, +1 per quest posted that completes
}

// ---------------------------------------------------------------------------
// State (persisted by the GnoVM between transactions)
// ---------------------------------------------------------------------------

var (
	keeper      address // deployer; only address that may retire the board
	quests      []*Quest
	patrons     map[address]*Patron
	nextID      int
	activeCount int   // quests currently OPEN/CLAIMED (holding escrow)
	escrowSum   int64 // total ugnot currently locked across open/claimed quests
	paidOut     int64 // total ugnot released to hunters (lifetime)
)

func init(cur realm) {
	keeper = cur.Previous().Address()
	patrons = make(map[address]*Patron)
	nextID = 1
}

// Keeper returns the deployer address recorded at init.
func Keeper() address {
	return keeper
}

// ---------------------------------------------------------------------------
// Helpers (explicit caller — unit-testable without a chain)
// ---------------------------------------------------------------------------

func patronOf(addr address) *Patron {
	p, ok := patrons[addr]
	if !ok {
		p = &Patron{Nickname: "gnome"}
		patrons[addr] = p
	}
	return p
}

func questByID(id int) *Quest {
	for _, q := range quests {
		if q.ID == id {
			return q
		}
	}
	return nil
}

// The active-quest cap is enforced with the maintained activeCount
// counter (incremented on post, decremented on complete/cancel — the
// only transitions out of OPEN/CLAIMED), so posting stays O(1) however
// long the board's history grows. Completed and cancelled quests free
// their slot: MaxQuests bounds live escrow exposure, not lifetime
// history, and the board can run forever without refusing a post
// because of old, finished work. Tests cross-check the counter against
// a full scan of quest statuses.
func postQuest(caller address, title, details string, reward int64) (int, string) {
	if activeCount >= MaxQuests {
		return 0, "the board is full (" + strconv.Itoa(MaxQuests) + " active quests)"
	}
	if len(title) == 0 || len(title) > MaxTitleLen {
		return 0, "title must be 1-80 chars"
	}
	if len(details) > MaxDetailsLen {
		return 0, "details too long (max 500 chars)"
	}
	if reward < MinReward {
		return 0, "reward below minimum stake"
	}
	q := &Quest{
		ID:      nextID,
		Poster:  caller,
		Title:   title,
		Details: details,
		Reward:  reward,
		Status:  StatusOpen,
	}
	nextID++
	quests = append(quests, q)
	activeCount++
	escrowSum += reward
	return q.ID, "quest posted; reward locked in escrow"
}

func claimQuest(caller address, id int) string {
	q := questByID(id)
	if q == nil {
		return "no such quest"
	}
	if q.Status != StatusOpen {
		return "quest is not open"
	}
	if q.Poster == caller {
		return "you cannot claim your own quest"
	}
	q.Hunter = caller
	q.Status = StatusClaimed
	return "quest claimed; good hunting"
}

func unclaimQuest(caller address, id int) string {
	q := questByID(id)
	if q == nil {
		return "no such quest"
	}
	if q.Status != StatusClaimed || q.Hunter != caller {
		return "only the current hunter can give a quest back"
	}
	q.Hunter = address("")
	q.Status = StatusOpen
	return "quest returned to the board"
}

// completeQuest releases escrow to the hunter. Returns the amount to pay out
// (the crossing wrapper performs the actual coin transfer).
func completeQuest(caller address, id int) (int64, address, string) {
	q := questByID(id)
	if q == nil {
		return 0, address(""), "no such quest"
	}
	if q.Poster != caller {
		return 0, address(""), "only the poster can confirm completion"
	}
	if q.Status != StatusClaimed {
		return 0, address(""), "quest has no hunter to pay"
	}
	amount := q.Reward
	hunter := q.Hunter
	q.Status = StatusCompleted
	activeCount--
	escrowSum -= amount
	paidOut += amount
	patronOf(hunter).Renown++
	patronOf(caller).Renown++
	return amount, hunter, "quest completed; escrow released to hunter"
}

// cancelQuest refunds escrow to the poster. Only unclaimed quests can be
// cancelled, so a hunter's work can never be rug-pulled mid-quest.
func cancelQuest(caller address, id int) (int64, string) {
	q := questByID(id)
	if q == nil {
		return 0, "no such quest"
	}
	if q.Poster != caller {
		return 0, "only the poster can cancel"
	}
	if q.Status != StatusOpen {
		return 0, "claimed quests cannot be cancelled"
	}
	amount := q.Reward
	q.Status = StatusCancelled
	activeCount--
	escrowSum -= amount
	return amount, "quest cancelled; escrow refunded"
}

func checkIn(caller address, nickname string) string {
	if len(nickname) == 0 || len(nickname) > 24 {
		return "nickname must be 1-24 chars"
	}
	p := patronOf(caller)
	p.Nickname = nickname
	p.Visits++
	return "welcome to the tavern, " + nickname
}

// ---------------------------------------------------------------------------
// Crossing entry points (called via maketx call)
// ---------------------------------------------------------------------------

// PostQuest stakes the ugnot sent with the call as the quest reward.
//
// Payment verification mirrors the official disperse demo: only a direct
// user call (maketx call) may stake, because unsafe.OriginSend() describes
// the transaction-root envelope — an intermediate realm could otherwise
// consume that envelope and have escrow recorded without coins landing
// here. The balance check then proves the stake really arrived: the
// envelope is credited to this realm before execution, so the realm
// balance must cover all recorded escrow plus the new stake.
func PostQuest(cur realm, title, details string) string {
	if !cur.Previous().IsUserCall() {
		panic("only user-call (maketx call) accepted")
	}
	caller := cur.Previous().Address()
	sentCoins := unsafe.OriginSend()
	for _, c := range sentCoins {
		if c.Denom != "ugnot" {
			panic("only ugnot stakes accepted")
		}
	}
	sent := sentCoins.AmountOf("ugnot")
	if banker.NewReadonlyBanker().GetCoin(cur.Address(), "ugnot") < escrowSum+sent {
		panic("stake not received by realm")
	}
	id, msg := postQuest(caller, title, details, sent)
	if id == 0 {
		panic(msg)
	}
	return "quest #" + strconv.Itoa(id) + ": " + msg
}

func ClaimQuest(cur realm, id int) string {
	msg := claimQuest(cur.Previous().Address(), id)
	if msg != "quest claimed; good hunting" {
		panic(msg)
	}
	return msg
}

func UnclaimQuest(cur realm, id int) string {
	msg := unclaimQuest(cur.Previous().Address(), id)
	if msg != "quest returned to the board" {
		panic(msg)
	}
	return msg
}

// CompleteQuest confirms the work and pays the hunter from escrow.
func CompleteQuest(cur realm, id int) string {
	amount, hunter, msg := completeQuest(cur.Previous().Address(), id)
	if amount == 0 {
		panic(msg)
	}
	payOut(cur, hunter, amount)
	return msg
}

// CancelQuest refunds the poster's stake for an unclaimed quest.
func CancelQuest(cur realm, id int) string {
	caller := cur.Previous().Address()
	amount, msg := cancelQuest(caller, id)
	if amount == 0 {
		panic(msg)
	}
	payOut(cur, caller, amount)
	return msg
}

func CheckIn(cur realm, nickname string) string {
	msg := checkIn(cur.Previous().Address(), nickname)
	if !strings.HasPrefix(msg, "welcome") {
		panic(msg)
	}
	return msg
}

// payOut transfers ugnot held by the realm to a recipient through the
// chain banker (Gno v1.8.1 API: banker.NewBanker with
// BankerTypeRealmSend, bound to the live cur realm). It is the single
// choke point for coin movement out of escrow, so the transfer logic is
// auditable in one place. SendCoins panics on insufficient balance, which
// reverts the calling transaction atomically — escrow accounting can
// never be marked paid without the coins actually moving. Covered
// end-to-end by filetests/z_0_filetest.gno (real balance assertions).
func payOut(cur realm, to address, amount int64) {
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin("ugnot", amount)))
}

// ---------------------------------------------------------------------------
// Render — the public board (gnoweb Markdown)
// ---------------------------------------------------------------------------

func statusName(s int) string {
	switch s {
	case StatusOpen:
		return "OPEN"
	case StatusClaimed:
		return "CLAIMED"
	case StatusCompleted:
		return "COMPLETED"
	default:
		return "CANCELLED"
	}
}

// escapeMarkdown neutralizes Markdown/HTML control characters in
// user-supplied text (titles, details, nicknames) so board content can
// never inject links, images or markup into the public page. Backslash
// escapes are honored by standard Markdown renderers for ASCII
// punctuation. Storage stays faithful; escaping happens at render time.
func escapeMarkdown(s string) string {
	var b strings.Builder
	for _, r := range s {
		switch r {
		case '\\', '`', '*', '_', '{', '}', '[', ']', '(', ')', '#', '<', '>', '&', '|':
			b.WriteByte('\\')
		}
		b.WriteRune(r)
	}
	return b.String()
}

// hallOrder returns patron addresses sorted for the Hall of Renown:
// renown descending, address ascending as a deterministic tie-break.
func hallOrder() []address {
	addrs := make([]address, 0, len(patrons))
	for addr := range patrons {
		addrs = append(addrs, addr)
	}
	// Insertion sort: patron counts are small and this avoids any
	// dependency beyond the standard library already imported.
	for i := 1; i < len(addrs); i++ {
		for j := i; j > 0; j-- {
			a, c := addrs[j-1], addrs[j]
			ra, rc := patrons[a].Renown, patrons[c].Renown
			if rc > ra || (rc == ra && c.String() < a.String()) {
				addrs[j-1], addrs[j] = c, a
			} else {
				break
			}
		}
	}
	return addrs
}

// Render is the gnoweb entry point (path is ignored: the board is a
// single page). The signature matches every realm in the Gno v1.8.1
// examples — gnoweb only invokes Render(path string).
func Render(_ string) string {
	var b strings.Builder
	b.WriteString("# Lumia Quest Board\n\n")
	b.WriteString("An on-chain quest board at the Gnome Tavern. Post a quest, stake GNOT, ")
	b.WriteString("and the realm holds it in escrow until the work is confirmed done.\n\n")
	b.WriteString("- Quests posted: " + strconv.Itoa(len(quests)) + "\n")
	b.WriteString("- Active quests: " + strconv.Itoa(activeCount) + "\n")
	b.WriteString("- Escrow locked: " + strconv.FormatInt(escrowSum, 10) + " ugnot\n")
	b.WriteString("- Paid to hunters: " + strconv.FormatInt(paidOut, 10) + " ugnot\n")
	b.WriteString("- Patrons checked in: " + strconv.Itoa(len(patrons)) + "\n\n")
	b.WriteString("## Quests\n\n")
	if len(quests) == 0 {
		b.WriteString("_No quests yet. Post the first one: `PostQuest(title, details)` with ugnot attached._\n")
	}
	// Render only the most recent window so the public page stays
	// bounded however long the board's history grows. Counters above
	// always report lifetime totals; quest lookup by ID is unaffected.
	start := 0
	if len(quests) > MaxRenderQuests {
		start = len(quests) - MaxRenderQuests
		b.WriteString("_Showing the " + strconv.Itoa(MaxRenderQuests) + " most recent of " + strconv.Itoa(len(quests)) + " quests._\n\n")
	}
	for _, q := range quests[start:] {
		b.WriteString("### #" + strconv.Itoa(q.ID) + " " + escapeMarkdown(q.Title) + " [" + statusName(q.Status) + "]\n\n")
		b.WriteString(escapeMarkdown(q.Details) + "\n\n")
		b.WriteString("- Reward: " + strconv.FormatInt(q.Reward, 10) + " ugnot\n")
		b.WriteString("- Poster: `" + q.Poster.String() + "`\n")
		if q.Status != StatusOpen {
			b.WriteString("- Hunter: `" + q.Hunter.String() + "`\n")
		}
		b.WriteString("\n")
	}
	b.WriteString("## Hall of Renown\n\n")
	shown := 0
	for _, addr := range hallOrder() {
		if shown >= MaxHallShown {
			break
		}
		p := patrons[addr]
		b.WriteString("- **" + escapeMarkdown(p.Nickname) + "** (`" + addr.String() + "`): " +
			strconv.FormatInt(p.Renown, 10) + " renown, " +
			strconv.FormatInt(p.Visits, 10) + " visits\n")
		shown++
	}
	b.WriteString("\n---\nBuilt for the Gnome Tavern Hackathon (Gno.land, Dec 2026). Testnet only — testnet GNOT has no mainnet value.\n")
	return b.String()
}
