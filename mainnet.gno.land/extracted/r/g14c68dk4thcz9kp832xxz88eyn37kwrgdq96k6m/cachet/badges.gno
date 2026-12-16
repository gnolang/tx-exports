package cachet

import (
	"chain"
	"strings"

	"gno.land/p/nt/avl/v0"
)

const (
	// MaxEmailAge is how old the proof email may be when claiming a badge.
	MaxEmailAge int64 = 30 * 86400
	// MaxClockSkew tolerates email timestamps slightly ahead of block time.
	MaxClockSkew int64 = 86400
	badgeTag           = "cachet-badge:v1:"
)

// Badge records that an address proved control of a mailbox at a domain.
// The email address itself is not stored: only a hash that keeps one badge
// per mailbox.
type Badge struct {
	Addr      address
	Domain    string // domain of the signed From
	MailboxID string // hex sha256 of the normalized mailbox, for uniqueness
	KeyRef    string // "domain/selector" of the key that verified it
	Tier      string // tier of that key when the badge was claimed
	ClaimedAt int64
	EmailTime int64 // the signature's t=, 0 if absent
}

func getBadge(addr address) *Badge {
	v := badges.Get(addr.String())
	if v == nil {
		return nil
	}
	return v.(*Badge)
}

// ClaimBadge records the caller's email domain. headers is a DKIM-signed
// email from the caller to themselves (header section only) whose signed
// Subject is exactly "cachet:<caller address>", sent within MaxEmailAge.
//
// Claiming again replaces the old badge (after a job change, say). A mailbox
// backs one address at a time: claiming it for a new address removes the
// badge from the old one. The From address becomes public in the
// transaction data.
func ClaimBadge(cur realm, headers string) {
	assertCurrent(cur)
	caller := cur.Previous().Address()
	res, k := verifyBound(headers, caller)

	t := res.Sig.Timestamp
	if t != 0 {
		if t > now()+MaxClockSkew {
			panic("email timestamp is in the future")
		}
		if now()-t > MaxEmailAge {
			panic("email is older than 30 days: send a new one")
		}
	}

	mbox := sha256Hex(badgeTag + mailboxID(res.FromAddress()))
	if prev := byEmail.Get(mbox); prev != nil && prev.(address) != caller {
		removeBadge(prev.(address))
	}
	removeBadge(caller)

	b := &Badge{
		Addr: caller, Domain: res.FromDomain(), MailboxID: mbox,
		KeyRef: keyID(k.Domain, k.Selector), Tier: k.Tier, ClaimedAt: now(), EmailTime: t,
	}
	badges.Set(caller.String(), b)
	byEmail.Set(mbox, caller)
	set, ok := byDomain.Get(b.Domain).(*avl.Tree)
	if !ok {
		set = avl.NewTree()
		byDomain.Set(b.Domain, set)
	}
	set.Set(caller.String(), true)
	k.Uses++
	stats.Badges++
	chain.Emit("BadgeClaimed", "addr", caller.String(), "domain", b.Domain, "tier", b.Tier)
	record("badge", shortAddr(caller)+" verified @"+b.Domain)
}

// RevokeBadge removes the caller's own badge.
func RevokeBadge(cur realm) {
	assertCurrent(cur)
	caller := cur.Previous().Address()
	if getBadge(caller) == nil {
		panic("no badge")
	}
	removeBadge(caller)
	chain.Emit("BadgeRevoked", "addr", caller.String())
}

func removeBadge(addr address) {
	b := getBadge(addr)
	if b == nil {
		return
	}
	badges.Remove(addr.String())
	if cur := byEmail.Get(b.MailboxID); cur != nil && cur.(address) == addr {
		byEmail.Remove(b.MailboxID)
	}
	if set, ok := byDomain.Get(b.Domain).(*avl.Tree); ok {
		set.Remove(addr.String())
		if set.Size() == 0 {
			byDomain.Remove(b.Domain)
		}
	}
	stats.Badges--
}

// ---------------------------------------------------------------- read API for other realms
//
// These are plain functions: another realm imports cachet and calls them
// without crossing, e.g.
//
//	if !cachet.HasDomainSuffix(caller, ".edu") { panic("students only") }

// HasDomain reports whether addr holds a badge for domain or a subdomain of
// it: HasDomain(a, "mit.edu") is true for a badge at "csail.mit.edu".
func HasDomain(addr address, domain string) bool {
	b := getBadge(addr)
	if b == nil {
		return false
	}
	domain = strings.ToLower(strings.TrimSpace(domain))
	return b.Domain == domain || strings.HasSuffix(b.Domain, "."+domain)
}

// HasDomainSuffix reports whether addr's badge domain ends with a suffix
// such as ".edu" or ".ac.uk" (the leading dot is optional).
func HasDomainSuffix(addr address, suffix string) bool {
	b := getBadge(addr)
	if b == nil {
		return false
	}
	suffix = strings.TrimPrefix(strings.ToLower(strings.TrimSpace(suffix)), ".")
	if suffix == "" {
		return false
	}
	return b.Domain == suffix || strings.HasSuffix(b.Domain, "."+suffix)
}

// DomainOf returns addr's verified email domain, or "".
func DomainOf(addr address) string {
	if b := getBadge(addr); b != nil {
		return b.Domain
	}
	return ""
}

// BadgeTier returns the tier of the key behind addr's badge, or "".
func BadgeTier(addr address) string {
	if b := getBadge(addr); b != nil {
		return b.Tier
	}
	return ""
}

// BadgeMailbox returns an opaque ID of the mailbox behind addr's badge, or "".
// A mailbox backs one badge at a time but can move it to a new address, so a
// realm that rate-limits per person should key on this, not on the address.
func BadgeMailbox(addr address) string {
	if b := getBadge(addr); b != nil {
		return b.MailboxID
	}
	return ""
}

// BadgeSince returns when addr's badge was claimed (unix seconds), or 0.
func BadgeSince(addr address) int64 {
	if b := getBadge(addr); b != nil {
		return b.ClaimedAt
	}
	return 0
}

// DomainCount returns how many addresses hold a badge at exactly domain.
func DomainCount(domain string) int {
	if set, ok := byDomain.Get(strings.ToLower(domain)).(*avl.Tree); ok {
		return set.Size()
	}
	return 0
}

// VerifyHeaders checks a DKIM-signed header block against the registry
// without changing any state. It returns the signed From address, the key
// used ("domain/selector"), and an error message ("" when valid). The web
// app's playground calls it with a free query.
func VerifyHeaders(headers string) (from string, key string, errMsg string) {
	res, err := dkimVerify(headers)
	if err != nil {
		return "", "", err.Error()
	}
	return res.FromAddress(), keyID(res.Sig.Domain, res.Sig.Selector), ""
}

func shortAddr(a address) string {
	s := a.String()
	if len(s) < 14 {
		return s
	}
	return s[:8] + "…" + s[len(s)-4:]
}
