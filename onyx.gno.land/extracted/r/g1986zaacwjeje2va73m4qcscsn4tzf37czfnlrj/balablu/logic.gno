package balablu

// Game logic. Every function takes the caller (`who`) as a plain argument
// and returns an error string ("" means success). The public crossing
// functions in wrappers.gno read the real caller and call these, so all of
// this can be unit tested without a chain.

import (
	"chain/runtime"
	"strings"
)

// Page is one encyclopedia entry. Body is Markdown; "[#12]" marks claim 12.
type Page struct {
	Slug    string
	Title   string
	Body    string
	Author  address
	Version int
	Updated int64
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

func height() int64 { return runtime.ChainHeight() }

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

func join(who address) string {
	if joined[who] {
		return "you already joined"
	}
	joined[who] = true
	balances[who] = StartPoints
	players = append(players, who)
	return ""
}

func propose(who address, text, rule, slug string, prior int64) (int, string) {
	if !joined[who] {
		return 0, "join first"
	}
	text = strings.TrimSpace(text)
	rule = strings.TrimSpace(rule)
	if len(text) < 8 || len(text) > 200 {
		return 0, "claim must be 8 to 200 characters"
	}
	if len(rule) > 400 {
		return 0, "rule must be at most 400 characters"
	}
	if prior < 1 || prior > 99 {
		return 0, "starting odds must be 1 to 99 percent"
	}
	if slug != "" && pages[slug] == nil {
		return 0, "unknown page: " + slug
	}
	if !council[who] && openBy[who] >= MaxOpenBy {
		return 0, "you already have 3 open claims; wait for one to settle"
	}
	y, n := newPools(prior)
	c := &Claim{
		ID: len(claims) + 1, Text: text, Rule: rule, PageSlug: slug, Author: who,
		Yes: y, No: n, Created: height(),
		Votes: map[address]int{}, Pos: map[address]*Position{},
	}
	claims = append(claims, c)
	openBy[who]++
	return c.ID, ""
}

func openClaim(id int) (*Claim, string) {
	c := getClaim(id)
	if c == nil {
		return nil, "no such claim"
	}
	if c.Status != StatusOpen {
		return nil, "this claim is already settled"
	}
	return c, ""
}

func bet(who address, id int, yes bool, amt int64) (int64, string) {
	c, err := openClaim(id)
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
	return shares, ""
}

// sell cashes out shares early, at today's odds.
func sell(who address, id int, yes bool, shares int64) (int64, string) {
	c, err := openClaim(id)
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
	c.Yes, c.No = ny, nn
	if yes {
		p.Yes -= shares
	} else {
		p.No -= shares
	}
	balances[who] += out
	return out, ""
}

func addSource(who address, id int, url, quote string) string {
	c, err := openClaim(id)
	if err != "" {
		return err
	}
	if !joined[who] {
		return "join first"
	}
	if !strings.HasPrefix(url, "https://") || len(url) > 300 || strings.ContainsAny(url, " \n\"<>") {
		return "the source must be one https:// link"
	}
	quote = strings.TrimSpace(quote)
	if len(quote) < 10 || len(quote) > 400 {
		return "the quote must be 10 to 400 characters"
	}
	if len(c.Sources) >= MaxSources {
		return "this claim already has 5 sources"
	}
	for _, s := range c.Sources {
		if s.URL == url {
			return "that link is already a source"
		}
	}
	c.Sources = append(c.Sources, &Source{URL: url, Quote: quote, By: who})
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
	council[member] = true
	councilList = append(councilList, member)
	return ""
}

func councilNeed() int { return len(councilList)/2 + 1 }

func vote(who address, id int, fact bool) string {
	if !council[who] {
		return "council only"
	}
	c, err := openClaim(id)
	if err != "" {
		return err
	}
	if fact {
		c.Votes[who] = StatusFact
	} else {
		c.Votes[who] = StatusBalablu
	}
	f, b := c.tally()
	need := councilNeed()
	if f >= need {
		c.Status = StatusFact
	} else if b >= need {
		c.Status = StatusBalablu
	}
	if c.Status != StatusOpen {
		c.Resolved = height()
		if openBy[c.Author] > 0 {
			openBy[c.Author]--
		}
	}
	return ""
}

func (c *Claim) tally() (fact, bla int) {
	for _, v := range c.Votes {
		if v == StatusFact {
			fact++
		} else if v == StatusBalablu {
			bla++
		}
	}
	return
}

func collect(who address, id int) (int64, string) {
	c := getClaim(id)
	if c == nil {
		return 0, "no such claim"
	}
	if c.Status == StatusOpen {
		return 0, "the council has not settled this claim yet"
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
	return pay, ""
}

func setPage(who address, slug, title, body string) string {
	if !council[who] {
		return "council only"
	}
	if len(slug) < 2 || len(slug) > 40 {
		return "slug must be 2 to 40 characters"
	}
	for _, r := range slug {
		if !(r >= 'a' && r <= 'z' || r >= '0' && r <= '9' || r == '-') {
			return "slug may only use a-z, 0-9 and -"
		}
	}
	if title == "" || len(title) > 80 || body == "" || len(body) > 8000 {
		return "title (1-80) and body (1-8000 characters) are required"
	}
	p := pages[slug]
	if p == nil {
		p = &Page{Slug: slug}
		pages[slug] = p
		pageOrder = append(pageOrder, slug)
	}
	p.Title, p.Body, p.Author = title, body, who
	p.Version++
	p.Updated = height()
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
