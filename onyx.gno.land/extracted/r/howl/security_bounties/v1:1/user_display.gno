package security_bounties

import (
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/r/sys/users"
)

// recipientDisplay returns the markdown label for a bounty recipient. If the
// bounty has a payout address registered in r/sys/users, the account's current
// registered username is preferred over the moderator-written recipient name.
// With no payout address, a matching registered username is linked by name.
// Otherwise the stored recipient name is escaped as ordinary inline text.
func recipientDisplay(rec *bountyRecord) string {
	if rec.recipientAddr.IsValid() {
		if data := users.ResolveAddress(rec.recipientAddr); data != nil {
			return data.RenderLink("")
		}
	} else if data, _ := users.ResolveName(recipientKey(rec.recipientName)); data != nil {
		return data.RenderLink("")
	}
	return sanitize.InlineText(rec.recipientName)
}

// addressDisplay returns the markdown label for an address. If the address is
// registered in r/sys/users, its user link is shown followed by the canonical
// address in inline code. Unregistered addresses fall back to inline code.
func addressDisplay(addr address) string {
	if data := users.ResolveAddress(addr); data != nil {
		return data.RenderLink("") + " (" + sanitize.InlineCode(addr.String()) + ")"
	}
	return sanitize.InlineCode(addr.String())
}
