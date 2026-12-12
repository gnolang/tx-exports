package hub

import (
	"chain/runtime"
	"strings"

	"gno.land/p/nym-noren001/noren/v2"

	prev "gno.land/r/nym-noren001/hub/v5"
	"gno.land/r/sys/users"
)

// Reads for the Noren app (through vm/qeval_json) and for other realms. Every
// getter returns copies; nothing returns a pointer into the hub's state.

// IsSupporter reports whether fan has paid page and kept it paid (a tip, an
// unlock, or a pledge not taken back), on this hub or on hub/v5 before it
// (which counts hub/v4 and hub/v3). Other realms can import the hub and call
// it to give supporters a perk.
func IsSupporter(page, fan string) bool {
	if _, ok := getRecord("s/"+page+"/", fan); ok {
		return true
	}
	return prev.IsSupporter(page, fan)
}

// Support returns how many times fan paid page, the ugnot paid in total, and
// the block height of the first payment, counting hub/v5, v4 and v3 too. All zero when
// fan never paid.
func Support(page, fan string) (count int, totalUgnot int64, firstHeight int64) {
	if f, ok := getRecord("s/"+page+"/", fan); ok {
		count, totalUgnot, firstHeight = int(atoi64(f[0])), atoi64(f[1]), atoi64(f[2])
	}
	c, t, first := prev.Support(page, fan)
	if c > 0 {
		count, totalUgnot = count+c, totalUgnot+t
		if firstHeight == 0 || first < firstHeight {
			firstHeight = first
		}
	}
	return count, totalUgnot, firstHeight
}

// SupportedPages returns every page fan supports (the pages whose seal fan
// holds), on this hub or on hub/v5, v4 and v3, each once, in no particular order.
func SupportedPages(fan string) []string {
	out := ownSupportedPages(fan)
	seen := map[string]bool{}
	for _, p := range out {
		seen[p] = true
	}
	for _, p := range prev.SupportedPages(fan) {
		if !seen[p] {
			seen[p] = true
			out = append(out, p)
		}
	}
	return out
}

// Card returns page's card for other realms to show: the owner's photo, name,
// curtain, bio, social links and a link to the page, as set with SetCard.
// "" when the page has no card yet.
func Card(page string) string {
	p := getPage(page)
	if p == nil || p.card == nil {
		return ""
	}
	c := p.card
	handle := NameOf(page)
	if handle == "" {
		handle = page
	}
	return noren.Card(noren.FromSlots(c.name, c.bio, c.avatar, c.theme, "", c.social, ""), handle)
}

// PendingSite returns a proposed site address and the block it applies from,
// or "" and 0.
func PendingSite() (url string, at int64) {
	return st.pendingSite, st.siteAt
}

// PendingAdmin returns the address offered the admin role, or "".
func PendingAdmin() string {
	return st.pendingAdmin.String()
}

func ownSupportedPages(fan string) []string {
	out := []string{}
	prefix := "f/" + fan + "/"
	buckets.Iterate(prefix, prefix+"~", func(_ string, v any) bool {
		for _, line := range strings.Split(v.(string), "\n") {
			if i := strings.Index(line, "|"); i > 0 {
				out = append(out, line[:i])
			}
		}
		return false
	})
	return out
}

// HasUnlocked reports whether fan has unlocked page's paid link id. The Noren
// unlock service reads it before revealing a link.
func HasUnlocked(page, id, fan string) bool {
	p := getPage(page)
	if p == nil {
		return false
	}
	i := findPaidLink(p, id)
	if i < 0 {
		return false
	}
	_, ok := getRecord(unlockPrefix(p, p.paidLinks[i]), fan)
	return ok
}

// HasPage reports whether page has opened a Noren page.
func HasPage(page string) bool {
	return getPage(page) != nil
}

// RecentView is one recent payment.
type RecentView struct {
	Fan     string
	Ugnot   int64
	Message string // escaped markdown
	Height  int64
	Kind    string
}

// GoalView describes one goal.
type GoalView struct {
	ID            int
	Title         string // escaped markdown
	TargetUgnot   int64
	RaisedUgnot   int64
	RefundedUgnot int64
	Backers       int
	LargestUgnot  int64 // the largest amount one wallet has pledged
	Deadline      int64
	Status        string // open, succeeded, failed, withdrawn or cancelled
}

// WishView is one wishlist item and how much of it is covered.
type WishView struct {
	Name         string // escaped markdown
	Icon         string
	CostUgnot    int64
	CoveredUgnot int64
}

// PaidLinkView describes a paid link without its secret.
type PaidLinkView struct {
	ID         string
	Label      string // escaped markdown
	PriceUgnot int64
	SecretHash string
	Unlocks    int
}

// EmaView is one wish on a wall.
type EmaView struct {
	ID     int
	Fan    string
	Text   string // escaped markdown
	Height int64
	Hidden bool
	Pinned bool
}

// PageView is everything the app shows about a page.
type PageView struct {
	Owner          string
	Unit           string
	PriceUgnot     int64
	Thanks         string // escaped markdown
	Listed         bool
	OpenedAt       int64
	Supporters     int
	TippedUgnot    int64
	WithdrawnUgnot int64
	Reactions      []int // sakura, sparkle, matcha, party
	Recent         []RecentView
	Goal           GoalView // zero value when the page has never set a goal
	Goals          int
	Wishes         []WishView
	PaidLinks      []PaidLinkView
	EmaCount       int
	Height         int64
	// Added in v3, after the v2 fields so clients reading by position keep working.
	EmaSupportersOnly bool
	// Added in v5: earlier goals whose backers still have pledges to take back.
	Settling []GoalView
}

// TotalsView is the whole hub at a glance (the Noren landing's live numbers).
type TotalsView struct {
	Pages     int
	SentUgnot int64 // tips, unlocks and withdrawn goals, forwarded to owners
	HeldUgnot int64 // pledges the hub holds right now
	Supports  int   // distinct (page, supporter) pairs
	Wishes    int   // wishes ever hung
}

// Totals returns the hub's running totals, kept as payments happen, so the
// read costs the same however many pages there are.
func Totals() TotalsView {
	return TotalsView{Pages: st.opened, SentUgnot: st.totalSent, HeldUgnot: st.totalHeld, Supports: st.supports, Wishes: st.wishes}
}

func goalView(g *goal) GoalView {
	return GoalView{ID: g.id, Title: g.title, TargetUgnot: g.target, RaisedUgnot: g.raised,
		RefundedUgnot: g.refunded, Backers: g.backers, LargestUgnot: g.largest, Deadline: g.deadline, Status: goalStatus(g)}
}

// wishViews spreads the tips (not paid-link sales) received since the
// wishlist was set over its items, in order.
func wishViews(p *page) []WishView {
	pool := p.tips - p.wishBase
	out := make([]WishView, 0, len(p.wishes))
	for _, w := range p.wishes {
		covered := w.cost
		if pool < w.cost {
			covered = pool
		}
		if covered < 0 {
			covered = 0
		}
		pool -= covered
		out = append(out, WishView{Name: w.name, Icon: w.icon, CostUgnot: w.cost, CoveredUgnot: covered})
	}
	return out
}

// GetPage returns a copy of page's state. ok is false if page has no Noren page.
func GetPage(page string) (view PageView, ok bool) {
	p := getPage(page)
	if p == nil {
		return PageView{}, false
	}
	v := PageView{Owner: page, Unit: p.unit, PriceUgnot: p.price, Thanks: p.thanks, Listed: p.listed,
		OpenedAt: p.openedAt, Supporters: supporterCount(p), TippedUgnot: p.tipped, WithdrawnUgnot: p.withdrawn,
		Goals: p.goalCount, EmaCount: p.emaSeq, Height: runtime.ChainHeight(), EmaSupportersOnly: p.emaSupportersOnly}
	v.Reactions = append([]int{}, p.reactions...)
	for _, r := range recentsOf(p) {
		v.Recent = append(v.Recent, RecentView{Fan: r.fan.String(), Ugnot: r.ugnot, Message: r.msg, Height: r.at, Kind: r.kind})
	}
	if g := currentGoal(p); g != nil {
		v.Goal = goalView(g)
	}
	for _, id := range p.settling {
		if g := goalOf(p, id); g != nil {
			v.Settling = append(v.Settling, goalView(g))
		}
	}
	v.Wishes = wishViews(p)
	for _, l := range p.paidLinks {
		v.PaidLinks = append(v.PaidLinks, PaidLinkView{ID: l.id, Label: l.label, PriceUgnot: l.price, SecretHash: l.secretHash, Unlocks: l.unlocks})
	}
	return v, true
}

// GetGoal returns one of page's goals by its number.
func GetGoal(page string, id int) (view GoalView, ok bool) {
	p := getPage(page)
	if p == nil {
		return GoalView{}, false
	}
	g := goalOf(p, id)
	if g == nil {
		return GoalView{}, false
	}
	return goalView(g), true
}

// PledgeOf returns the ugnot fan still has held in page's goal id.
func PledgeOf(page string, id int, fan string) int64 {
	f, ok := getRecord("q/"+page+"/"+i64(int64(id))+"/", fan)
	if !ok {
		return 0
	}
	return atoi64(f[0])
}

// Ema returns up to count of page's newest wishes, pinned ones first, hidden
// ones included and flagged.
func Ema(page string, count int) []EmaView {
	p := getPage(page)
	if p == nil {
		return nil
	}
	if count < 1 || count > EmaChunkSize*EmaChunks {
		count = EmaChunkSize
	}
	out := []EmaView{}
	seen := map[int]bool{}
	for _, e := range pinnedOf(p) {
		out = append(out, EmaView{ID: e.id, Fan: e.fan.String(), Text: e.text, Height: e.at, Hidden: e.hidden, Pinned: true})
		seen[e.id] = true
	}
	for _, e := range newestEntries(p, count) {
		if !seen[e.id] {
			out = append(out, EmaView{ID: e.id, Fan: e.fan.String(), Text: e.text, Height: e.at, Hidden: e.hidden})
		}
	}
	return out
}

// StreetView is one listed page on the Noren street (Discover).
type StreetView struct {
	Owner       string
	Unit        string
	PriceUgnot  int64
	Supporters  int
	TippedUgnot int64
	Reactions   int
	OpenedAt    int64
	HasGoal     bool
}

// Street returns up to count listed pages in the order they opened, starting
// at cursor (0 for the first call), and the cursor for the next call (0 when
// there are no more). One call reads at most 4 × count pages, so its cost is
// bounded however many pages are unlisted; a short result with a non-zero
// next cursor only means the scan stopped there.
func Street(cursor, count int) (pages []StreetView, next int) {
	if count < 1 || count > 50 {
		count = 20
	}
	if cursor < 0 {
		cursor = 0
	}
	out := []StreetView{}
	scanned := 0
	st.order.IterateByOffset(cursor, count*4, func(_ string, v any) bool {
		scanned++
		if p := getPage(v.(string)); p != nil && p.listed {
			reactions := 0
			for _, n := range p.reactions {
				reactions += n
			}
			out = append(out, StreetView{
				Owner: p.owner.String(), Unit: p.unit, PriceUgnot: p.price, Supporters: supporterCount(p),
				TippedUgnot: p.tipped, Reactions: reactions, OpenedAt: p.openedAt, HasGoal: hasOpenGoal(p),
			})
		}
		return len(out) >= count
	})
	if cursor+scanned < st.order.Size() {
		next = cursor + scanned
	}
	return out, next
}

// hasOpenGoal reports whether the page has a goal that still takes pledges.
func hasOpenGoal(p *page) bool {
	g := currentGoal(p)
	return g != nil && acceptsPledges(g)
}

// Site is the Noren site address paid links send buyers to ("" if unset).
func Site() string {
	return st.site
}

// Frozen reports whether this hub version still takes new goals and paid links.
func Frozen() bool {
	return st.frozen
}

// Admin returns the hub admin's address.
func Admin() string {
	return st.admin.String()
}

// AddressOf returns the address registered under a gno.land name, or "".
func AddressOf(name string) string {
	u, _ := users.ResolveName(name)
	if u == nil || u.IsDeleted() {
		return ""
	}
	return u.Addr().String()
}

// NameOf returns the current gno.land name of addr, or "".
func NameOf(addr string) string {
	if !address(addr).IsValid() {
		return ""
	}
	u := users.ResolveAddress(address(addr))
	if u == nil || u.IsDeleted() {
		return ""
	}
	return u.Name()
}
