package balablu

// Game logic. Every function takes the caller (`who`) and, where time
// matters, the current unix time (`now`) as plain arguments and returns an
// error string ("" means success). The public crossing functions in
// wrappers.gno read the real caller and clock and call these, so everything
// here can be unit tested without a chain.

import "strings"

// Page is one encyclopedia entry. Body is Markdown; "[#12]" marks claim 12.
type Page struct {
	Slug     string
	Title    string
	Body     string
	Kind     string // "topic" or "project"
	Category string // e.g. "Layer 1", "Stablecoin"
	Author   address
	Version  int
	Updated  int64
}

var (
	claims      []*Claim
	pages       = map[string]*Page{}
	pageOrder   []string
	balances    = map[address]int64{}
	joined      = map[address]bool{}
	players     []address
	council     = map[address]bool{}
	councilList []address
	openBy      = map[address]int{}
	relayer     address // the server key allowed to act for guests
)

// check turns an error string into a failed transaction.
func check(err string) {
	if err != "" {
		panic(err)
	}
}

func getClaim(id int) *Claim {
	if id < 1 || id > len(claims) {
		return nil
	}
	return claims[id-1]
}

// guestAddr turns a browser guest id into its own account key. Guests can't
// sign transactions, so the relayer signs for them; their key can never
// collide with a real g1… address.
func guestAddr(id string) (address, string) {
	if len(id) < 8 || len(id) > 40 {
		return "", "bad guest id"
	}
	for _, r := range id {
		if !(r >= 'a' && r <= 'z' || r >= '0' && r <= '9') {
			return "", "bad guest id"
		}
	}
	return address("guest:" + id), ""
}

func isGuest(a address) bool { return strings.HasPrefix(string(a), "guest:") }

func validURL(url string) bool {
	return strings.HasPrefix(url, "https://") && len(url) <= 300 && !strings.ContainsAny(url, " \n\"<>")
}

func join(who address) string {
	if joined[who] {
		return "you already joined"
	}
	joined[who] = true
	balances[who] = StartPoints
	players = append(players, who)
	return ""
}

func spend(who address, amt int64) string {
	if !joined[who] {
		return "join first"
	}
	if balances[who] < amt {
		return "not enough points"
	}
	balances[who] -= amt
	return ""
}

// newClaim adds a claim without the proposer checks (used by propose,
// projects, corrections and the seed).
func newClaim(who address, kind, text, rule, slug string, prior, settles int64, settleBy string, now int64) *Claim {
	y, n := newPools(prior)
	c := &Claim{
		ID: len(claims) + 1, Text: text, Rule: rule, Kind: kind, PageSlug: slug, Author: who,
		Yes: y, No: n, Created: now, Settles: settles, SettleBy: settleBy,
		Votes: map[address]int{}, Pos: map[address]*Position{},
	}
	claims = append(claims, c)
	return c
}

func checkClaimText(text, rule string) string {
	if len(text) < 8 || len(text) > 200 {
		return "claim must be 8 to 200 characters"
	}
	if len(rule) > 400 {
		return "rule must be at most 400 characters"
	}
	return ""
}

// propose adds a claim. settles > 0 makes it a forecast: betting closes then,
// and settleBy names the source that will decide it.
func propose(who address, text, rule, slug string, prior, settles int64, settleBy string, now int64) (int, string) {
	if !joined[who] {
		return 0, "join first"
	}
	text, rule, settleBy = strings.TrimSpace(text), strings.TrimSpace(rule), strings.TrimSpace(settleBy)
	if err := checkClaimText(text, rule); err != "" {
		return 0, err
	}
	if prior < 1 || prior > 99 {
		return 0, "starting odds must be 1 to 99 percent"
	}
	if slug != "" && pages[slug] == nil {
		return 0, "unknown page: " + slug
	}
	kind := KindFact
	if settles != 0 {
		if settles <= now+3600 || settles > now+400*24*3600 {
			return 0, "a forecast must settle between 1 hour and 400 days from now"
		}
		if len(settleBy) < 3 || len(settleBy) > 120 {
			return 0, "name the source that will settle it (3 to 120 characters)"
		}
		kind = KindForecast
	}
	if !council[who] && openBy[who] >= MaxOpenBy {
		return 0, "you already have 3 open claims; wait for one to settle"
	}
	c := newClaim(who, kind, text, rule, slug, prior, settles, settleBy, now)
	openBy[who]++
	statsOf(who).Proposed++
	return c.ID, ""
}

// tradable is the claim if bets and sales are allowed right now.
func tradable(id int, now int64) (*Claim, string) {
	c := getClaim(id)
	if c == nil {
		return nil, "no such claim"
	}
	switch {
	case c.Settled():
		return nil, "this claim is already settled"
	case c.Status != StatusOpen:
		return nil, "a ruling is running on this claim; trading is paused"
	case c.Settles != 0 && now >= c.Settles:
		return nil, "betting on this forecast has closed; it settles from its source"
	}
	return c, ""
}

func bet(who address, id int, yes bool, amt int64, now int64) (int64, string) {
	c, err := tradable(id, now)
	if err != "" {
		return 0, err
	}
	if !joined[who] {
		return 0, "join first"
	}
	if amt < 1 || amt > MaxBet {
		return 0, "a bet must be 1 to 500 points"
	}
	if balances[who] < amt {
		return 0, "not enough points"
	}
	shares, ny, nn := c.quoteBuy(yes, amt)
	if shares < 1 {
		return 0, "bet too small to buy a share"
	}
	balances[who] -= amt
	c.Yes, c.No = ny, nn
	c.Volume += amt
	p := c.Pos[who]
	if p == nil {
		p = &Position{}
		c.Pos[who] = p
		c.Traders = append(c.Traders, who)
	}
	if yes {
		p.Yes += shares
	} else {
		p.No += shares
	}
	p.Cost += amt
	return shares, ""
}

// sell cashes out shares early, at today's odds.
func sell(who address, id int, yes bool, shares int64, now int64) (int64, string) {
	c, err := tradable(id, now)
	if err != "" {
		return 0, err
	}
	p := c.Pos[who]
	if p == nil {
		return 0, "you have no position here"
	}
	have := p.No
	if yes {
		have = p.Yes
	}
	if shares < 1 || shares > have {
		return 0, "you can't sell more shares than you have"
	}
	out, ny, nn := c.quoteSell(yes, shares)
	if out < 1 {
		return 0, "too few shares to sell"
	}
	// the cost of the shares sold, in proportion to everything held
	costPart := p.Cost * shares / (p.Yes + p.No)
	c.Yes, c.No = ny, nn
	if yes {
		p.Yes -= shares
	} else {
		p.No -= shares
	}
	p.Cost -= costPart
	balances[who] += out
	addProfit(who, out-costPart, now)
	return out, ""
}

func collect(who address, id int, now int64) (int64, string) {
	c := getClaim(id)
	if c == nil {
		return 0, "no such claim"
	}
	if !c.Settled() {
		return 0, "this claim has not settled yet"
	}
	p := c.Pos[who]
	if p == nil {
		return 0, "you have no position here"
	}
	if p.Collected {
		return 0, "already collected"
	}
	p.Collected = true
	pay := c.valueOf(p)
	balances[who] += pay
	if c.Status != StatusVoid {
		addProfit(who, pay-p.Cost, now)
	}
	p.Cost = 0
	return pay, ""
}

func addSource(who address, id int, url, quote string) string {
	c := getClaim(id)
	if c == nil {
		return "no such claim"
	}
	if c.Settled() {
		return "this claim is already settled"
	}
	if !joined[who] {
		return "join first"
	}
	return attachSource(c, who, url, quote)
}

func attachSource(c *Claim, who address, url, quote string) string {
	if !validURL(url) {
		return "the source must be one https:// link"
	}
	quote = strings.TrimSpace(quote)
	if len(quote) < 10 || len(quote) > 400 {
		return "the quote must be 10 to 400 characters"
	}
	for _, s := range c.Sources {
		if s.URL == url {
			return "" // already there: fine
		}
	}
	if len(c.Sources) >= MaxSources {
		return "this claim already has 8 sources"
	}
	c.Sources = append(c.Sources, &Source{URL: url, Quote: quote, By: who})
	statsOf(who).Sources++
	return ""
}

func addCouncil(who, member address) string {
	if len(councilList) > 0 && !council[who] {
		return "council only"
	}
	if isGuest(member) || string(member) == "" {
		return "a council member needs a real address"
	}
	if council[member] {
		return "already on the council"
	}
	if len(councilList) >= MaxCouncil {
		return "the council is full"
	}
	council[member] = true
	councilList = append(councilList, member)
	return ""
}

func councilNeed() int { return len(councilList)/2 + 1 }

func setPage(who address, slug, title, body, kind, category string, now int64) string {
	if !council[who] {
		return "council only"
	}
	return writePage(who, slug, title, body, kind, category, now)
}

func validSlug(slug string) bool {
	if len(slug) < 2 || len(slug) > 40 {
		return false
	}
	for _, r := range slug {
		if !(r >= 'a' && r <= 'z' || r >= '0' && r <= '9' || r == '-') {
			return false
		}
	}
	return true
}

func writePage(who address, slug, title, body, kind, category string, now int64) string {
	if !validSlug(slug) {
		return "slug must be 2 to 40 characters of a-z, 0-9 and -"
	}
	if title == "" || len(title) > 80 || body == "" || len(body) > 8000 {
		return "title (1-80) and body (1-8000 characters) are required"
	}
	if kind != "topic" && kind != "project" {
		return "kind must be topic or project"
	}
	if len(category) > 40 {
		return "category must be at most 40 characters"
	}
	p := pages[slug]
	if p == nil {
		p = &Page{Slug: slug}
		pages[slug] = p
		pageOrder = append(pageOrder, slug)
	}
	p.Title, p.Body, p.Kind, p.Category, p.Author = title, body, kind, category, who
	p.Version++
	p.Updated = now
	return ""
}

func setRelayer(who, r address) string {
	if !council[who] {
		return "council only"
	}
	relayer = r
	return ""
}

// netWorth = free points + uncollected positions at today's odds.
func netWorth(who address) int64 {
	total := balances[who]
	for _, c := range claims {
		p := c.Pos[who]
		if p != nil && !p.Collected {
			total += c.valueOf(p)
		}
	}
	return total
}
