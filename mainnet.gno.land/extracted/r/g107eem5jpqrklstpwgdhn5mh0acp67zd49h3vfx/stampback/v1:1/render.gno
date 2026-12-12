package stampback

import (
	"net/url"
	"strconv"
	"strings"

	"gno.land/p/nt/markdown/sanitize/v0"
)

// realmPath is where this realm is deployed; links on its pages point here.
const realmPath = "gno.land/r/g107eem5jpqrklstpwgdhn5mh0acp67zd49h3vfx/stampback/v1"

// webPath is realmPath as gnoweb serves it.
const webPath = "/r/g107eem5jpqrklstpwgdhn5mh0acp67zd49h3vfx/stampback/v1"

// Storage price on gno.land: 100 ugnot per stored byte (vm param storage_price).
const ugnotPerByte = 100

// cardOverhead is the measured storage of one postcard beyond its key and
// record strings (the AVL node and its bookkeeping), in bytes. The golden
// filetests measure it; the README publishes how far a single pickup can
// stray from this estimate.
const cardOverhead = 2048

// allPageSize is how many postcards one page of the full listing scans.
const allPageSize = 50

// Render serves the realm's pages. Every route parses its input strictly;
// anything it does not recognise gets a short "not found" page. User text
// is always escaped with p/nt/markdown/sanitize before it is written out.
func Render(req string) string {
	route, rawQuery, _ := strings.Cut(req, "?")
	query, err := url.ParseQuery(rawQuery)
	if err != nil {
		return notFound("That link has a malformed query string.")
	}
	switch {
	case route == "":
		return renderHome()
	case route == "hook":
		return renderHook()
	case route == "all":
		return renderAll(query.Get("page"))
	case route == "inbox":
		return renderInbox(query.Get("addr"))
	case strings.HasPrefix(route, "to/"):
		parts := strings.Split(route[len("to/"):], "/")
		switch len(parts) {
		case 1:
			return renderInbox(parts[0])
		case 2:
			return renderCard(parts[0], parts[1])
		}
	}
	return notFound("There is no page at that address.")
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Stampback\n\n")
	b.WriteString("Postcards whose stamp is collected by the person they are addressed to.\n\n")
	b.WriteString("Leaving a postcard stores about " + strconv.Itoa(estimateBytes(40+64)) +
		" bytes in this realm, so the chain locks a storage deposit from the sender: " +
		"100 ugnot per byte, ≈ " + gnot(estimateBytes(40+64)) + " for a 64-byte message. " +
		"Picking the postcard up deletes it, and the chain refunds the deposit for the freed bytes " +
		"to the account that signs the pickup. Before expiry, only the addressee can sign it.\n\n")
	b.WriteString("Senders pay per collected postcard; stamps nobody collects go home: after expiry the sender can take a postcard back, and " +
		strconv.Itoa(GraceHours) + " hours later anyone can sweep it and keep its refund.\n\n")

	waiting := nPosted - nPickedUp - nReclaimed - nSwept
	b.WriteString("| waiting | picked up | taken back | swept | posted in total |\n")
	b.WriteString("|---:|---:|---:|---:|---:|\n")
	b.WriteString("| " + strconv.Itoa(waiting) + " | " + strconv.Itoa(nPickedUp) + " | " + strconv.Itoa(nReclaimed) +
		" | " + strconv.Itoa(nSwept) + " | " + strconv.Itoa(nPosted) + " |\n\n")

	b.WriteString("## Open an inbox\n\n")
	b.WriteString("<gno-form path=\"inbox\">\n")
	b.WriteString("  <gno-input name=\"addr\" placeholder=\"g1... address\" />\n")
	b.WriteString("</gno-form>\n\n")

	b.WriteString("## Send a postcard\n\n")
	b.WriteString("Up to " + strconv.Itoa(MaxTextBytes) + " bytes. It expires after the hours you choose (" +
		strconv.Itoa(MinTTLHours) + " to " + strconv.Itoa(MaxTTLHours) + "). Your wallet shows the storage deposit before you sign.\n\n")
	b.WriteString("<gno-form exec=\"Post\">\n")
	b.WriteString("  <gno-input name=\"to\" placeholder=\"addressee, g1...\" />\n")
	b.WriteString("  <gno-textarea name=\"text\" placeholder=\"your message\" rows=\"4\" />\n")
	b.WriteString("  <gno-input name=\"ttlHours\" type=\"number\" placeholder=\"hours until it expires, e.g. 72\" />\n")
	b.WriteString("</gno-form>\n\n")

	b.WriteString("## Rules\n\n")
	b.WriteString("| who | may delete a postcard | and receives |\n|---|---|---|\n")
	b.WriteString("| the addressee | any time, with `PickUp` | the refund for its bytes |\n")
	b.WriteString("| the sender (accounts only) | after it expires, with `Reclaim` | the refund for its bytes |\n")
	b.WriteString("| anyone | " + strconv.Itoa(GraceHours) + " hours after it expires, with `Sweep` | the refund for its bytes |\n\n")
	b.WriteString("An inbox holds at most " + strconv.Itoa(InboxCap) + " waiting postcards, at most " +
		strconv.Itoa(SenderCap) + " of them from one sender. Each function except `Notify` must be called directly by an account.\n\n")
	b.WriteString("[Every waiting postcard](" + webPath + ":all) · [Leave postcards from your realm](" + webPath + ":hook)\n")
	return b.String()
}

func renderInbox(rawAddr string) string {
	to, ok := parseAddress(rawAddr)
	if !ok {
		return notFound("That is not a valid gno.land address.")
	}
	var b strings.Builder
	b.WriteString("# Inbox of `" + string(to) + "`\n\n")
	n := 0
	start, end := inboxRange(to)
	cards.Iterate(start, end, func(k string, v any) bool {
		if n == 0 {
			b.WriteString("Only `" + string(to) + "` can pick these up. Picking one up deletes it and refunds its stamp to that account.\n\n")
		}
		n++
		writeCard(&b, decode(k, v.(string)), false)
		return n >= InboxCap
	})
	if n == 0 {
		b.WriteString("No postcards are waiting here.\n\n")
	}
	b.WriteString("[Home](" + webPath + ")\n")
	return b.String()
}

func renderCard(rawAddr, rawID string) string {
	to, ok := parseAddress(rawAddr)
	if !ok {
		return notFound("That is not a valid gno.land address.")
	}
	id, err := strconv.ParseUint(rawID, 10, 64)
	if err != nil || id == 0 {
		return notFound("A postcard number is a whole number from 1 up.")
	}
	raw := cards.Get(keyOf(to, id))
	if raw == nil {
		return notFound("Postcard #" + strconv.FormatUint(id, 10) + " is not waiting in that inbox: it was never sent there, or it has been picked up, taken back or swept.")
	}
	var b strings.Builder
	b.WriteString("# Postcard #" + strconv.FormatUint(id, 10) + "\n\n")
	writeCard(&b, decode(keyOf(to, id), raw.(string)), true)
	b.WriteString("[Inbox](" + webPath + ":to/" + string(to) + ") · [Home](" + webPath + ")\n")
	return b.String()
}

func renderAll(rawPage string) string {
	page := 1
	if rawPage != "" {
		p, err := strconv.Atoi(rawPage)
		if err != nil || p < 1 || p > 1000000 {
			return notFound("A page number is a whole number from 1 up.")
		}
		page = p
	}
	waiting := cards.Size()
	var b strings.Builder
	b.WriteString("# Every waiting postcard\n\n")
	b.WriteString(strconv.Itoa(waiting) + " waiting, by addressee. Page " + strconv.Itoa(page) + ".\n\n")
	b.WriteString("| postcard | to | from | expires | state |\n|---|---|---|---|---|\n")
	t := now()
	cards.IterateByOffset((page-1)*allPageSize, allPageSize, func(k string, v any) bool {
		c := decode(k, v.(string))
		b.WriteString("| [#" + strconv.FormatUint(c.id, 10) + "](" + cardLink(c) + ") | `" + string(c.to) + "` | " +
			senderCell(c) + " | " + stamp(c.expires) + " | " + stateOf(c, t) + " |\n")
		return false
	})
	b.WriteString("\n")
	if page > 1 {
		b.WriteString("[Previous page](" + webPath + ":all?page=" + strconv.Itoa(page-1) + ") ")
	}
	if page*allPageSize < waiting {
		b.WriteString("[Next page](" + webPath + ":all?page=" + strconv.Itoa(page+1) + ")")
	}
	b.WriteString("\n\n[Home](" + webPath + ")\n")
	return b.String()
}

func renderHook() string {
	var b strings.Builder
	b.WriteString("# Leave postcards from your realm\n\n")
	b.WriteString("A realm can leave a postcard with `Notify`, for example to tell a buyer that an order shipped:\n\n")
	b.WriteString("```go\nimport \"" + realmPath + "\"\n\n")
	b.WriteString("func Ship(cur realm, buyer address) {\n\t// ...\n\tstampback.Notify(cross(cur), buyer, \"Your order shipped.\", 72)\n}\n```\n\n")
	b.WriteString("- The postcard names your realm's package path as its sender.\n")
	b.WriteString("- The account that signed the outer transaction pays its deposit, because the chain charges new storage to the signer. Tell your users.\n")
	b.WriteString("- Nobody can reclaim a realm's postcard. If the addressee does not pick it up, anyone may sweep it " +
		strconv.Itoa(GraceHours) + " hours after it expires.\n")
	b.WriteString("- `Notify` refuses calls from accounts and from `maketx run` scripts. Accounts use `Post`.\n")
	b.WriteString("- `Get(to, id)` and `Waiting(to)` read postcards without changing anything.\n")
	b.WriteString("- A working example: [shop](" + strings.TrimSuffix(webPath, "/v1") + "/shop), a realm that leaves each buyer a postcard.\n\n")
	b.WriteString("[Home](" + webPath + ")\n")
	return b.String()
}

func writeCard(b *strings.Builder, c card, single bool) {
	t := now()
	b.WriteString("### Postcard #" + strconv.FormatUint(c.id, 10) + " from " + senderCell(c) + "\n\n")
	b.WriteString(quoteText(c.text))
	bytes := estimateBytes(len(c.text) + len(c.from))
	b.WriteString("Posted " + stamp(c.posted) + " · expires " + stamp(c.expires) +
		" · stamp ≈ " + strconv.Itoa(bytes) + " bytes ≈ " + gnot(bytes) + "\n\n")
	b.WriteString("State: " + stateOf(c, t) + "\n\n")

	pick := webPath + "$help&func=PickUp&id=" + strconv.FormatUint(c.id, 10)
	b.WriteString("[Pick up](" + pick + "): only `" + string(c.to) + "` can sign this.")
	if t >= c.expires && c.kind == byAccount {
		b.WriteString(" [Take back](" + webPath + "$help&func=Reclaim&to=" + string(c.to) + "&id=" + strconv.FormatUint(c.id, 10) +
			"): only the sender can sign this.")
	}
	if t >= c.expires+GraceHours*3600 {
		b.WriteString(" [Sweep](" + webPath + "$help&func=Sweep&to=" + string(c.to) + "&id=" + strconv.FormatUint(c.id, 10) +
			"): anyone can sign this.")
	}
	if !single {
		b.WriteString(" [Details](" + cardLink(c) + ")")
	}
	b.WriteString("\n\n")
}

// quoteText writes postcard text as a quote of plain lines. Each line goes
// through sanitize.InlineText, so links, images, headings, tables, HTML and
// gnoweb tags all show as the characters that were typed. A postcard is
// plain text; line breaks are kept.
func quoteText(text string) string {
	var b strings.Builder
	for _, line := range strings.Split(sanitize.NormalizeBreaks(text), "\n") {
		b.WriteString("> " + sanitize.InlineText(line) + "  \n")
	}
	b.WriteString("\n")
	return b.String()
}

func stateOf(c card, t int64) string {
	switch {
	case t < c.expires:
		return "waiting for the addressee"
	case t < c.expires+GraceHours*3600 && c.kind == byAccount:
		return "expired: the sender can take it back"
	case t < c.expires+GraceHours*3600:
		return "expired: anyone can sweep it from " + stamp(c.expires+GraceHours*3600)
	default:
		return "expired: anyone can sweep it"
	}
}

func senderCell(c card) string {
	if c.kind == byRealm {
		// A package path is validated by the chain when the realm is added,
		// but it is still written out escaped.
		return "realm " + sanitize.InlineCode(c.from)
	}
	return "`" + c.from + "`"
}

func cardLink(c card) string {
	return webPath + ":to/" + string(c.to) + "/" + strconv.FormatUint(c.id, 10)
}

// parseAddress accepts only a valid bech32 address with the g prefix.
func parseAddress(s string) (address, bool) {
	if len(s) != 40 || !strings.HasPrefix(s, "g1") {
		return "", false
	}
	a := address(s)
	if !a.IsValid() {
		return "", false
	}
	return a, true
}

// estimateBytes is the expected storage of a postcard whose sender and text
// together are n bytes long.
func estimateBytes(n int) int {
	const keyLen = 40 + 1 + idDigits
	const fixedRecord = 1 + 1 + 1 + 10 + 1 + 10 + 1 // kind, separators, two timestamps
	return cardOverhead + keyLen + fixedRecord + n
}

// gnot formats a byte count as its deposit in GNOT, to three decimals.
func gnot(bytes int) string {
	milli := (bytes*ugnotPerByte + 500) / 1000 // in 0.001 GNOT
	return strconv.Itoa(milli/1000) + "." + pad3(milli%1000) + " GNOT"
}

func pad3(n int) string {
	s := strconv.Itoa(n)
	return strings.Repeat("0", 3-len(s)) + s
}

func notFound(why string) string {
	return "# Not found\n\n" + why + "\n\n[Home](" + webPath + ")\n"
}
