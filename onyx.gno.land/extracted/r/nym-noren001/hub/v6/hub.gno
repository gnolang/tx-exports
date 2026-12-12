// Package hub is the Noren hub (暖簾): the one realm where every Noren page
// takes tips, holds goal pledges, keeps its supporters and seals, its wishlist,
// its ema wall of wishes, its reactions and its paid links.
//
// Fans call the hub directly from a wallet, so every action is a transaction to
// this realm. Page owners open their page here once; their home realm at
// gno.land/r/<name>/home shows the blocks this hub renders for them.
//
// Money rules:
//   - Tips and paid-link unlocks are forwarded to the page owner in the same
//     transaction. The hub keeps nothing.
//   - Goal pledges are held until the owner withdraws a goal that reached its
//     target, or each backer takes their pledge back from a missed or cancelled
//     goal. Nobody, including the hub admin, can move held pledges otherwise.
//   - Every paying function accepts coins only from a wallet calling directly,
//     and every other function refuses attached coins.
//   - An owner could still top up their own goal from another wallet. Each goal
//     shows its number of backers and its largest single pledge, so fans can
//     see how a goal was funded.
//   - A goal that reached its target but was never withdrawn becomes
//     refundable WithdrawGraceBlocks after its deadline, so pledges are never
//     stuck behind a lost key.
//
// hub/v4 (DECISIONS.md ADR-33) added the page card other realms can show, a
// timelocked site setting and a two-step admin handover, and a limit of one
// open-wall wish per visiting wallet per window.
//
// hub/v5 (ADR-38) fixes what the 2026-12-11 audit found: support means money
// the page kept (a refunded pledge no longer counts), a pledge names the goal
// it backs, goals still holding pledges stay listed, goals live in a tree,
// running totals, the wishlist fills from tips only, a proposed site can be
// withdrawn, and the wish cooldown is exact.
//
// hub/v6 (ADR-40) lets a page that moves keep what its visitors see: its
// supporter count, its recent support and its ema wall come along from hub/v5
// and hub/v4 when the owner opens it here. It counts supporters and seals from
// hub/v5 (and, through it, hub/v4 and hub/v3) as well as its own.
package hub

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/nt/bptree/v0"

	"gno.land/p/nym-noren001/noren/v2"
)

const (
	// MinUgnot is the smallest tip, pledge, goal or paid-link price: 0.01 GNOT.
	MinUgnot int64 = 10_000
	// MaxUgnot bounds any single amount so additions never overflow.
	MaxUgnot int64 = 1_000_000_000_000_000
	// MinGoalBlocks and MaxGoalBlocks bound a goal's length (about 7 minutes to
	// about 180 days at onyx's ~4.4 s blocks).
	MinGoalBlocks int64 = 100
	MaxGoalBlocks int64 = 3_600_000
	// RecentSize is how many recent supporters a page remembers.
	RecentSize = 10
	// EmaChunkSize and EmaChunks bound the ema wall: at most 100 wishes are kept,
	// the oldest chunk is dropped (and its deposit released) when a new one opens.
	EmaChunkSize = 20
	EmaChunks    = 5
	// MaxPinned is how many wishes an owner can pin.
	MaxPinned = 3
	// EmaCooldownBlocks is how long a fan waits between two wishes on one page.
	EmaCooldownBlocks int64 = 10
	// EmaOpenPerWindow wishes from wallets that do not support a page can be
	// hung on it per EmaOpenWindowBlocks (about 7 minutes), each such wallet
	// one per window, so a single wallet cannot use up the budget. Supporters
	// are not counted, and the owner can close the wall meanwhile.
	EmaOpenPerWindow          = 10
	EmaOpenWindowBlocks int64 = 100
	// SiteDelayBlocks is how long a proposed site address waits, shown on every
	// page with paid links, before it applies: about two days at ~4.4 s blocks.
	SiteDelayBlocks int64 = 39_272
	// WithdrawGraceBlocks is how long after its deadline the owner of a goal
	// that reached its target can still withdraw it: about 30 days. After that,
	// backers can take their pledges back.
	WithdrawGraceBlocks int64 = 590_000
	// MaxSiteURL bounds the Noren site address the admin sets.
	MaxSiteURL = 100
	// MaxSettling is how many earlier goals still holding pledges a page lists
	// (GetPage Settling and the page's refund lines); older ones stay refundable.
	MaxSettling = 10
)

// Reaction kinds, in display order.
var reactionKinds = []string{"sakura", "sparkle", "matcha", "party"}

var reactionEmoji = map[string]string{"sakura": "🌸", "sparkle": "✨", "matcha": "🍵", "party": "🎉"}

// Goal states as stored. "succeeded" and "failed" are derived (see goalStatus).
const (
	goalOpen      = "open"
	goalWithdrawn = "withdrawn"
	goalCancelled = "cancelled"
)

type recent struct {
	fan   address
	ugnot int64
	msg   string // escaped markdown
	at    int64
	kind  string // tip, pledge or unlock
}

type goal struct {
	id       int
	title    string // escaped markdown
	target   int64
	deadline int64 // last block height that accepts pledges
	raised   int64 // total ever pledged
	refunded int64 // total paid back to backers
	backers  int   // distinct wallets that pledged
	largest  int64 // the largest amount one wallet has pledged
	state    string
}

type wish struct {
	name string // escaped markdown
	icon string
	cost int64
}

type paidLink struct {
	id         string
	seq        int    // unique per page, so a re-added id starts with no unlocks
	label      string // escaped markdown
	price      int64
	secretHash string // hex SHA-256 the unlock service checks; the URL is never stored
	unlocks    int
}

// openWish is a wish from a wallet that does not support the page, kept while
// it counts toward the open wall's window.
type openWish struct {
	fan address
	at  int64
}

// card is what a page shows of its owner to other realms (SetCard): the
// fields of the owner's home page, validated by noren/v2.
type card struct {
	name, bio, avatar, theme, social string
}

type emaEntry struct {
	id     int
	fan    address
	text   string // escaped markdown
	at     int64
	hidden bool
}

type page struct {
	owner      address
	unit       string
	price      int64 // ugnot per unit
	thanks     string
	listed     bool
	openedAt   int64
	supporters int    // supporters first counted on this hub
	carried    int    // supporters counted on earlier hubs when the page moved here (carry.gno)
	tipped     int64  // tips and unlocks forwarded
	withdrawn  int64  // goal money paid out
	recentLog  string // packed recent supporters, see recents.gno
	goalCount  int    // goals ever set; each is in st.goals under goalKey
	current    *goal  // the latest goal, or nil
	settling   []int  // earlier goals whose backers still have pledges to take back
	wishes     []wish
	tips       int64 // tips only (not unlocks): what the wishlist fills from
	wishBase   int64 // tips when the wishlist was last set
	reactions  []int
	paidLinks  []paidLink
	linkSeq    int
	emaSeq     int
	emaFirst   int    // index of the oldest chunk still kept
	pinnedLog  string // packed pinned wishes, see ema.gno
	// The wall's own settings and its count of non-supporter wishes.
	emaSupportersOnly bool
	emaOpenFrom       int64      // block the current non-supporter window began
	emaOpenCount      int        // non-supporter wishes hung in that window
	emaOpenLog        []openWish // those wishes, at most EmaOpenPerWindow
	card              *card
}

type state struct {
	pages  *bptree.BPTree // owner address -> *page
	order  *bptree.BPTree // zero-padded opening number -> owner address (directory)
	opened int
	ema    *bptree.BPTree // e/<page>/<chunk> -> packed chunk string, see ema.gno
	goals  *bptree.BPTree // goalKey(owner, id) -> *goal
	// Running totals for the whole hub (Totals): money sent to owners, pledges
	// held now, distinct (page, fan) supports, and wishes hung.
	totalSent int64
	totalHeld int64
	supports  int
	wishes    int
	admin     address
	frozen    bool   // stops new goals and new paid links in this version
	site      string // the Noren site, e.g. https://noren.app; paid links unlock there
	// A proposed site address and the block it applies from (0: none).
	pendingSite string
	siteAt      int64
	// The address offered the admin role, until it accepts (ProposeAdmin).
	pendingAdmin address
}

var st = &state{
	pages: bptree.NewBPTree32(),
	order: bptree.NewBPTree32(),
	ema:   bptree.NewBPTree32(),
	goals: bptree.NewBPTree32(),
	admin: address("g176nfw8ucuyrv7kpdzjqugx4zvuj8g2f8dwud5d"),
}

// goalKey orders a page's goals by number in the goals tree.
func goalKey(owner string, id int) string {
	return owner + "/" + strings.Repeat("0", 8-len(strconv.Itoa(id))) + strconv.Itoa(id)
}

func getPage(owner string) *page {
	if v := st.pages.Get(owner); v != nil {
		return v.(*page)
	}
	return nil
}

func mustPage(owner string) *page {
	p := getPage(owner)
	if p == nil {
		panic("there is no Noren page for " + owner)
	}
	return p
}

func checkAmount(n int64) {
	if n < MinUgnot {
		panic("the amount must be at least 0.01 GNOT")
	}
	if n > MaxUgnot {
		panic("the amount is too large")
	}
}

func checkText(s string, max int, what string) string {
	if err := noren.CheckLine(s, max); err != nil {
		panic(what + ": " + err.Error())
	}
	return noren.Text(s)
}

func checkOptionalText(s string, max int, what string) string {
	if s == "" {
		return ""
	}
	return checkText(s, max, what)
}

// OpenPage opens the caller's page, or updates its settings if it is open.
// unit is a tip unit key (matcha, onigiri, dango, ramen, coffee), price is the
// ugnot one unit costs, thanks is the note fans see after paying, and listed
// puts the page in the Noren directory.
func OpenPage(cur realm, unit string, price int64, thanks string, listed bool) {
	refuseCoins(0, cur)
	owner := callerOf(0, cur)
	if _, err := noren.UnitByKey(unit); err != nil {
		panic(err.Error())
	}
	checkAmount(price)
	note := checkOptionalText(thanks, noren.MaxThanksLen, "thank-you note")
	p := getPage(owner.String())
	if p == nil {
		p = &page{owner: owner, openedAt: runtime.ChainHeight(), reactions: make([]int, len(reactionKinds))}
		carryFrom(p)
		st.opened++
		st.order.Set(padded(st.opened), owner.String())
		chain.Emit("PageOpened", "page", owner.String())
	} else {
		chain.Emit("PageUpdated", "page", owner.String())
	}
	p.unit, p.price, p.thanks, p.listed = unit, price, note, listed
	st.pages.Set(owner.String(), p)
}

// SetWishes replaces the caller's wishlist. Each line is
// "<name>\t<icon>\t<cost in ugnot>". Tips received from now on fill the items
// in order.
func SetWishes(cur realm, list string) {
	refuseCoins(0, cur)
	p := mustPage(callerOf(0, cur).String())
	var ws []wish
	if list != "" {
		lines := strings.Split(list, "\n")
		if len(lines) > noren.MaxWishes {
			panic("a wishlist holds at most 10 items")
		}
		for _, line := range lines {
			f := strings.Split(line, "\t")
			if len(f) != 3 {
				panic("each wish is: name, icon, cost")
			}
			name := checkText(f[0], noren.MaxWishName, "wish")
			if !isSlug(f[1], 16) {
				panic("unknown wish icon")
			}
			cost := atoi64Arg(f[2])
			checkAmount(cost)
			ws = append(ws, wish{name: name, icon: f[1], cost: cost})
		}
	}
	p.wishes, p.wishBase = ws, p.tips
	chain.Emit("WishesSet", "page", p.owner.String())
}

// SetFrozen stops (or resumes) new goals and new paid links in this version
// of the hub. It never touches held pledges: refunds and withdrawals keep
// working. Admin only.
func SetFrozen(cur realm, frozen bool) {
	refuseCoins(0, cur)
	requireAdmin(0, cur)
	st.frozen = frozen
	chain.Emit("Frozen", "frozen", boolStr(frozen))
}

// ProposeAdmin offers the admin role to next, who takes it with AcceptAdmin.
// A mistyped address therefore never locks the hub. Proposing again replaces
// the offer; proposing the current admin withdraws it. Admin only.
func ProposeAdmin(cur realm, next address) {
	refuseCoins(0, cur)
	requireAdmin(0, cur)
	if !next.IsValid() {
		panic("invalid address")
	}
	if next == st.admin {
		st.pendingAdmin = ""
	} else {
		st.pendingAdmin = next
	}
	chain.Emit("AdminProposed", "admin", next.String())
}

// AcceptAdmin takes the admin role offered to the caller by ProposeAdmin.
func AcceptAdmin(cur realm) {
	refuseCoins(0, cur)
	caller := callerOf(0, cur)
	if st.pendingAdmin == "" || caller != st.pendingAdmin {
		panic("the admin role was not offered to you")
	}
	st.admin, st.pendingAdmin = caller, ""
	chain.Emit("AdminTransferred", "admin", caller.String())
}

// ProposeSite proposes the Noren site address (admin only). On gno.land a paid
// link sends buyers there, where the site checks the link can be delivered
// before they pay. The address applies SiteDelayBlocks later, through
// ApplySite, and every page shows the coming change meanwhile, so a stolen
// admin key cannot quietly send every buyer to another site. Proposing again
// restarts the wait.
func ProposeSite(cur realm, url string) {
	refuseCoins(0, cur)
	requireAdmin(0, cur)
	if len(url) > MaxSiteURL || !strings.HasPrefix(url, "https://") || strings.HasSuffix(url, "/") {
		panic("the site must be an https:// address without a trailing slash")
	}
	if err := noren.CheckURL(url); err != nil {
		panic("site: " + err.Error())
	}
	st.pendingSite, st.siteAt = url, runtime.ChainHeight()+SiteDelayBlocks
	chain.Emit("SiteProposed", "url", url, "at", i64(st.siteAt))
}

// ApplySite makes the proposed site address current once its wait is over.
// Anyone can call it.
func ApplySite(cur realm) {
	refuseCoins(0, cur)
	if st.pendingSite == "" {
		panic("no site address is waiting")
	}
	if runtime.ChainHeight() < st.siteAt {
		panic("the new site address applies from block " + i64(st.siteAt))
	}
	st.site, st.pendingSite, st.siteAt = st.pendingSite, "", 0
	chain.Emit("SiteSet", "url", st.site)
}

// ClearSite removes the site address and any proposed one at once (admin
// only). Without a site, gnoweb only names paid links, which is always safe.
func ClearSite(cur realm) {
	refuseCoins(0, cur)
	requireAdmin(0, cur)
	st.site, st.pendingSite, st.siteAt = "", "", 0
	chain.Emit("SiteSet", "url", "")
}

// CancelSite withdraws a proposed site address before it applies, leaving the
// live one as it is (admin only). Without it, the only way to stop a wrong or
// hostile proposal would be ClearSite, which also takes the live site down.
func CancelSite(cur realm) {
	refuseCoins(0, cur)
	requireAdmin(0, cur)
	if st.pendingSite == "" && st.siteAt == 0 {
		panic("no site change is waiting")
	}
	st.pendingSite, st.siteAt = "", 0
	chain.Emit("SiteCancelled")
}

// SetCard sets the card other realms show for the caller's page (Card): the
// same name, bio, photo, curtain and social links as the owner's home page,
// which other realms cannot import (home realms are private). The Noren
// editor sends it with every publish that changes them.
func SetCard(cur realm, name, bio, avatar, theme, social string) {
	refuseCoins(0, cur)
	p := mustPage(callerOf(0, cur).String())
	for _, kv := range [][2]string{{noren.SlotName, name}, {noren.SlotBio, bio}, {noren.SlotAvatar, avatar}, {noren.SlotTheme, theme}, {noren.SlotSocial, social}} {
		if err := noren.CheckSlot(kv[0], kv[1]); err != nil {
			panic(kv[0] + ": " + err.Error())
		}
	}
	p.card = &card{name: name, bio: bio, avatar: avatar, theme: theme, social: social}
	chain.Emit("CardSet", "page", p.owner.String())
}

// callerOf returns who called the crossing function that rlm belongs to,
// after checking that rlm is that function's live realm (not a stored copy).

func callerOf(_ int, rlm realm) address {
	if !rlm.IsCurrent() {
		panic("invalid realm")
	}
	return rlm.Previous().Address()
}

func requireAdmin(_ int, rlm realm) {
	if callerOf(0, rlm) != st.admin {
		panic("only the hub admin can do this")
	}
}

func isSlug(s string, max int) bool {
	if s == "" || len(s) > max {
		return false
	}
	for _, r := range s {
		if !(r >= 'a' && r <= 'z' || r >= '0' && r <= '9' || r == '-') {
			return false
		}
	}
	return true
}

func atoi64Arg(s string) int64 {
	n := int64(0)
	if s == "" || len(s) > 18 {
		panic("invalid number")
	}
	for _, r := range s {
		if r < '0' || r > '9' {
			panic("invalid number")
		}
		n = n*10 + int64(r-'0')
	}
	return n
}

func padded(n int) string {
	s := i64(int64(n))
	for len(s) < 10 {
		s = "0" + s
	}
	return s
}

func boolStr(b bool) string {
	if b {
		return "true"
	}
	return "false"
}
