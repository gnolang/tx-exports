package backed

// Reads for the app, as compact JSON. Lists are bounded and paged.

import (
	"chain/runtime"
	"strings"
	"time"
)

const (
	maxPage   = 24
	maxRecent = 30
	maxWallet = 60
)

// StatsJSON is the board's totals and the clock of the chain.
func StatsJSON() string {
	return obj(
		"campaigns", num(lastCampaign),
		"passes", num(lastPledge),
		"drops", num(lastDrop),
		"raised", i64(totalRaised),
		"held", i64(held),
		"height", i64(runtime.ChainHeight()),
		"time", i64(time.Now().Unix()),
		"collection", q(passToken.ID()),
		"realm", q(realmSelf.String()),
	)
}

// ListJSON returns campaigns, newest first.
func ListJSON(offset, limit int) string {
	if offset < 0 {
		offset = 0
	}
	if limit <= 0 || limit > maxPage {
		limit = maxPage
	}
	var items []string
	campaigns.ReverseIterateByOffset(offset, limit, func(_ string, v any) bool {
		items = append(items, obj(v.(*campaign).summaryFields()...))
		return false
	})
	return obj("total", num(lastCampaign), "time", i64(time.Now().Unix()), "items", arr(items))
}

// CampaignJSON is everything the campaign page shows.
func CampaignJSON(id uint64) string {
	c := mustCampaign(id)
	fields := c.summaryFields()

	var updates []string
	for i := len(c.updates) - 1; i >= 0; i-- {
		u := c.updates[i]
		updates = append(updates, obj("title", q(u.title), "body", q(u.body), "at", i64(u.at), "height", i64(u.height)))
	}

	var passes []string
	c.passes.ReverseIterate("", "", func(_ string, v any) bool {
		p := mustPledge(v.(uint64))
		passes = append(passes, p.json(c))
		return len(passes) >= maxRecent
	})

	var gifts []string
	c.gifts.ReverseIterate("", "", func(_ string, v any) bool {
		g := v.(*gift)
		gifts = append(gifts, obj("backer", q(g.backer.String()), "amount", i64(g.amount),
			"message", q(g.message), "at", i64(g.at), "height", i64(g.height)))
		return len(gifts) >= maxRecent
	})

	var dropList []string
	for i := len(c.drops) - 1; i >= 0; i-- {
		dropList = append(dropList, mustDrop(c.drops[i]).json())
	}

	made, funded, failed := 0, 0, 0
	byCreator.Iterate(c.creator.String()+"/", c.creator.String()+"0", func(_ string, v any) bool {
		made++
		switch mustCampaign(v.(uint64)).state() {
		case StatusFunded:
			funded++
		case StatusFailed:
			failed++
		}
		return false
	})

	fields = append(fields,
		"story", q(c.story),
		"website", q(c.website),
		"roadmap", q(c.roadmap),
		"match", c.matchJSON(),
		"updates", arr(updates),
		"passList", arr(passes),
		"gifts", arr(gifts),
		"dropList", arr(dropList),
		"record", obj("campaigns", itoa(made), "funded", itoa(funded), "failed", itoa(failed)),
	)
	return obj(fields...)
}

// RecentJSON lists the latest passes across all campaigns.
func RecentJSON(limit int) string {
	if limit <= 0 || limit > maxRecent {
		limit = maxRecent
	}
	var items []string
	pledges.ReverseIterate("", "", func(_ string, v any) bool {
		p := v.(*pledge)
		c := mustCampaign(p.campaign)
		items = append(items, obj("id", num(p.id), "campaign", num(c.id), "title", q(c.title),
			"tier", itoa(p.tier), "tierName", q(c.tiers[p.tier].name), "edition", itoa(p.edition),
			"backer", q(p.backer.String()), "amount", i64(p.amount), "at", i64(p.at)))
		return len(items) >= limit
	})
	return obj("items", arr(items))
}

// WalletJSON is one address: the passes it holds with their rewards, what it
// has contributed, and the campaigns it created.
func WalletJSON(owner address) string {
	prefix, end := owner.String()+"/", owner.String()+"0"

	var passes []string
	owned.ReverseIterate(prefix, end, func(_ string, v any) bool {
		p := mustPledge(v.(uint64))
		c := mustCampaign(p.campaign)
		passes = append(passes, p.walletJSON(c))
		return len(passes) >= maxWallet
	})

	var moved []string // passes this address paid for but no longer holds
	var confirmed, heldBack, refundable, refunded, given int64
	byBacker.ReverseIterate(prefix, end, func(_ string, v any) bool {
		p := mustPledge(v.(uint64))
		c := mustCampaign(p.campaign)
		switch p.status(c) {
		case "confirmed":
			confirmed += p.amount
		case "held":
			heldBack += p.amount
		case "refundable":
			refundable += p.amount
		case "refunded":
			refunded += p.amount
		}
		if ownerOf(p.id) != owner && len(moved) < maxWallet {
			moved = append(moved, p.walletJSON(c))
		}
		return false
	})

	var gifts []string
	givenBy.ReverseIterate(prefix, end, func(k string, v any) bool {
		c := mustCampaign(v.(uint64))
		g := c.gifts.Get(k[len(prefix):]).(*gift)
		given += g.amount
		if len(gifts) < maxRecent {
			gifts = append(gifts, obj("campaign", num(c.id), "title", q(c.title), "amount", i64(g.amount), "at", i64(g.at)))
		}
		return false
	})

	var created []string
	byCreator.ReverseIterate(prefix, end, func(_ string, v any) bool {
		created = append(created, obj(mustCampaign(v.(uint64)).summaryFields()...))
		return len(created) >= maxPage
	})

	return obj(
		"address", q(owner.String()),
		"time", i64(time.Now().Unix()),
		"passes", arr(passes),
		"moved", arr(moved),
		"gifts", arr(gifts),
		"created", arr(created),
		"totals", obj("confirmed", i64(confirmed), "held", i64(heldBack), "refundable", i64(refundable),
			"refunded", i64(refunded), "given", i64(given)),
	)
}

// DropJSON is one reward drop.
func DropJSON(id uint64) string { return mustDrop(id).json() }

func (c *campaign) summaryFields() []string {
	var tiers []string
	for _, t := range c.tiers {
		tiers = append(tiers, obj("name", q(t.name), "price", i64(t.price), "supply", itoa(t.supply),
			"minted", itoa(t.minted), "raised", i64(t.raised), "perks", q(t.perks)))
	}
	return []string{
		"id", num(c.id),
		"title", q(c.title),
		"summary", q(c.summary),
		"category", q(c.category),
		"model", q(c.model),
		"art", q(c.art),
		"creator", q(c.creator.String()),
		"recipient", q(c.recipient.String()),
		"goal", i64(c.goal),
		"raised", i64(c.raised),
		"matched", i64(c.matched),
		"refunded", i64(c.refunded),
		"withdrawn", i64(c.withdrawn),
		"backers", itoa(c.backers.Size()),
		"passes", itoa(c.passes.Size()),
		"drops", itoa(len(c.drops)),
		"createdAt", i64(c.createdAt),
		"deadline", i64(c.deadline),
		"state", q(c.state()),
		"finalized", boolean(c.status != StatusLive),
		"tiers", arr(tiers),
	}
}

func (c *campaign) matchJSON() string {
	m := c.match
	if m == nil {
		return "null"
	}
	return obj("sponsor", q(m.sponsor.String()), "name", q(m.name), "budget", i64(m.budget),
		"used", i64(m.used), "returned", i64(m.returned))
}

func (p *pledge) json(c *campaign) string {
	return obj("id", num(p.id), "tier", itoa(p.tier), "edition", itoa(p.edition), "backer", q(p.backer.String()),
		"holder", q(ownerOf(p.id).String()), "amount", i64(p.amount), "at", i64(p.at), "height", i64(p.height),
		"status", q(p.status(c)))
}

func (p *pledge) walletJSON(c *campaign) string {
	holder := ownerOf(p.id)
	var rewards []string
	for _, id := range c.drops {
		d := mustDrop(id)
		amount, state := int64(0), "none"
		if cl, ok := d.claims.Get(key(p.id)).(*claim); ok {
			amount, state = cl.amount, "claimed"
		} else if v, reason := d.rewardFor(p.id); reason == "" {
			amount, state = v, "open"
		} else if p.id <= d.snapshot && !p.refunded && d.perTier[p.tier] > 0 {
			amount, state = d.perTier[p.tier], "closed"
		}
		rewards = append(rewards, obj("drop", num(d.id), "title", q(d.title), "symbol", q(d.symbol),
			"decimals", itoa(d.decimals), "amount", i64(amount), "state", q(state), "deadline", i64(d.deadline)))
	}
	t := c.tiers[p.tier]
	return obj("id", num(p.id), "campaign", num(c.id), "title", q(c.title), "art", q(c.art), "category", q(c.category),
		"model", q(c.model), "state", q(c.state()), "deadline", i64(c.deadline), "tier", itoa(p.tier), "tierName", q(t.name),
		"perks", q(t.perks), "edition", itoa(p.edition), "supply", itoa(t.supply), "amount", i64(p.amount),
		"backer", q(p.backer.String()), "holder", q(holder.String()), "at", i64(p.at), "height", i64(p.height),
		"status", q(p.status(c)), "rewards", arr(rewards))
}

func (d *drop) json() string {
	var per []string
	for _, v := range d.perTier {
		per = append(per, i64(v))
	}
	return obj("id", num(d.id), "campaign", num(d.campaign), "title", q(d.title), "token", q(d.token),
		"symbol", q(d.symbol), "decimals", itoa(d.decimals), "perTier", arr(per), "snapshot", num(d.snapshot),
		"eligible", itoa(d.eligible), "claimed", itoa(d.claimed), "pool", i64(d.pool), "paid", i64(d.paid),
		"returned", i64(d.returned), "openedAt", i64(d.openedAt), "deadline", i64(d.deadline),
		"open", boolean(time.Now().Unix() < d.deadline))
}

// A small JSON writer. Values passed to obj and arr are already encoded.

func obj(pairs ...string) string {
	var b strings.Builder
	b.WriteByte('{')
	for i := 0; i+1 < len(pairs); i += 2 {
		if i > 0 {
			b.WriteByte(',')
		}
		b.WriteString(q(pairs[i]))
		b.WriteByte(':')
		b.WriteString(pairs[i+1])
	}
	b.WriteByte('}')
	return b.String()
}

func arr(items []string) string { return "[" + strings.Join(items, ",") + "]" }

func boolean(v bool) string {
	if v {
		return "true"
	}
	return "false"
}

// q encodes a string. Stored text holds no control characters except newlines.
func q(s string) string {
	s = strings.ReplaceAll(s, `\`, `\\`)
	s = strings.ReplaceAll(s, `"`, `\"`)
	s = strings.ReplaceAll(s, "\n", `\n`)
	s = strings.ReplaceAll(s, "\t", `\t`)
	return `"` + s + `"`
}
