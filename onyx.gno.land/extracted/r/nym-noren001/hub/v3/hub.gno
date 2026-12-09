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
package hub

import (
	"chain"
	"chain/runtime"
	"strings"

	"gno.land/p/nt/bptree/v0"

	"gno.land/p/nym-noren001/noren/v0"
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
	// hung on it per EmaOpenWindowBlocks (about 7 minutes). Supporters are not
	// counted. Pushing 100 wishes off a wall therefore takes many wallets and
	// over an hour, or real tips, and the owner can close the wall meanwhile.
	EmaOpenPerWindow          = 10
	EmaOpenWindowBlocks int64 = 100
	// MaxSiteURL bounds the Noren site address the admin sets.
	MaxSiteURL = 100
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
	supporters int
	tipped     int64   // tips and unlocks forwarded
	withdrawn  int64   // goal money paid out
	recentLog  string  // packed recent supporters, see recents.gno
	goals      []*goal // all goals, oldest first; the last may be open
	wishes     []wish
	wishBase   int64 // tipped when the wishlist was last set
	reactions  []int
	paidLinks  []paidLink
	linkSeq    int
	emaSeq     int
	emaFirst   int    // index of the oldest chunk still kept
	pinnedLog  string // packed pinned wishes, see ema.gno
	// The wall's own settings and its count of non-supporter wishes.
	emaSupportersOnly bool
	emaOpenFrom       int64 // block the current non-supporter window began
	emaOpenCount      int   // non-supporter wishes hung in that window
}

type state struct {
	pages  *bptree.BPTree // owner address -> *page
	order  *bptree.BPTree // zero-padded opening number -> owner address (directory)
	opened int
	ema    *bptree.BPTree // e/<page>/<chunk> -> packed chunk string, see ema.gno
	admin  address
	frozen bool   // stops new goals and new paid links in this version
	site   string // the Noren site, e.g. https://noren.app; paid links unlock there
}

var st = &state{
	pages: bptree.NewBPTree32(),
	order: bptree.NewBPTree32(),
	ema:   bptree.NewBPTree32(),
	admin: address("g176nfw8ucuyrv7kpdzjqugx4zvuj8g2f8dwud5d"),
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
	p.wishes, p.wishBase = ws, p.tipped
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

// TransferAdmin hands the admin role to another address. Admin only.
func TransferAdmin(cur realm, next address) {
	refuseCoins(0, cur)
	requireAdmin(0, cur)
	if !next.IsValid() {
		panic("invalid address")
	}
	st.admin = next
	chain.Emit("AdminTransferred", "admin", next.String())
}

// callerOf returns who called the crossing function that rlm belongs to,
// after checking that rlm is that function's live realm (not a stored copy).
// SetSite sets the Noren site address (admin only). On gno.land a paid link
// sends buyers there, where the site checks the link can be delivered before
// they pay. "" means no site: gnoweb then only names the link.
func SetSite(cur realm, url string) {
	refuseCoins(0, cur)
	requireAdmin(0, cur)
	if url != "" {
		if len(url) > MaxSiteURL || !strings.HasPrefix(url, "https://") || strings.HasSuffix(url, "/") {
			panic("the site must be an https:// address without a trailing slash")
		}
		if err := noren.CheckURL(url); err != nil {
			panic("site: " + err.Error())
		}
	}
	st.site = url
	chain.Emit("SiteSet", "url", url)
}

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
