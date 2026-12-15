package imprest

import (
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/nt/ufmt/v0"
)

// Render serves the book in gnoweb, so it reads well with no website at all.
//
//	""                             what Imprest is, live totals, recent books
//	"book/<owner>"                 suppliers, cards and the latest payments
//	"book/<owner>/page/<n>"        older payments, 20 per page
//	"book/<owner>/day/<YYYY-MM-DD>" the day sheet
//	"card/<owner>/<card>"          one card and its payments
//	"requests/<owner>"             open and closed requests
//	"rules"                        every refusal and which lock enforces it
func Render(path string) string {
	parts := strings.Split(strings.Trim(path, "/"), "/")
	switch {
	case path == "":
		return renderHome()
	case parts[0] == "rules":
		return renderRules()
	case parts[0] == "book" && len(parts) == 2:
		return renderBook(address(parts[1]), 1)
	case parts[0] == "book" && len(parts) == 4 && parts[2] == "page":
		n, err := strconv.Atoi(parts[3])
		if err != nil || n < 1 {
			n = 1
		}
		return renderBook(address(parts[1]), n)
	case parts[0] == "book" && len(parts) == 4 && parts[2] == "day":
		return renderDay(address(parts[1]), parts[3])
	case parts[0] == "card" && len(parts) == 3:
		return renderCard(address(parts[1]), address(parts[2]))
	case parts[0] == "requests" && len(parts) == 2:
		return renderRequests(address(parts[1]))
	}
	return "# Not found\n\n[Back to Imprest](" + base() + ")\n"
}

func base() string {
	return "/" + strings.TrimPrefix(unsafe.CurrentRealm().PkgPath(), "gno.land/")
}

func link(p string) string { return base() + ":" + p }

// action returns a gnoweb link that opens the signing form for fn with its
// arguments filled in. args are name, value pairs; send is in ugnot (0 for
// none). Anyone can open the form; the realm refuses everyone but the owner.
func action(fn string, send int64, args ...string) string {
	u := "$help&func=" + fn
	for i := 0; i+1 < len(args); i += 2 {
		u += "&" + args[i] + "=" + args[i+1]
	}
	if send > 0 {
		u += "&.send=" + i64toa(send) + "ugnot"
	}
	return u
}

func renderHome() string {
	var sb strings.Builder
	sb.WriteString("# Imprest\n\n")
	sb.WriteString("**Petty cash your staff can spend but can never overspend. The money stays in your wallet until they pay.**\n\n")
	sb.WriteString("An owner opens a book, lists her suppliers with a cap for each, and gives every staff member a card. ")
	sb.WriteString("A card is a session key on her own account: it can spend a set amount a day, it ends on a set date, and it can call this realm and nothing else. ")
	sb.WriteString("Staff pay listed suppliers from their phone; each payment leaves the owner's wallet and reaches the supplier in the same transaction.\n\n")
	sb.WriteString("## Live, across every book\n\n")
	sb.WriteString("| Books | Cards issued | Payments | Paid |\n|---|---|---|---|\n")
	sb.WriteString(ufmt.Sprintf("| %d | %d | %d | %s |\n\n", books.Size(), totalCards, totalCount, gnot(totalPaid)))
	sb.WriteString("## The two locks\n\n")
	sb.WriteString("- **The chain** checks the card before this code runs: today's spend (network fee included), the end date, and that the call goes to this realm only.\n")
	sb.WriteString("- **This realm** checks what the chain cannot know: the supplier is on the owner's list, the amount is within that supplier's cap, and the payment says what it was for. A card can never change the book.\n\n")
	sb.WriteString("[Every rule, and which lock enforces it](" + link("rules") + ") · [Read the source]($source) · [Open a book with your wallet](" + action("OpenBook", 0, "name", "") + ")\n\n")
	sb.WriteString("Every link that opens a signing form here fills in the call for you. Each call pays a small network fee in GNOT, and a new book or listing also locks a small storage deposit, both shown by your wallet before you sign.\n\n")
	if books.Size() > 0 {
		sb.WriteString("## Books\n\n| Book | Owner | Payments | Paid |\n|---|---|---|---|\n")
		n := 0
		books.ReverseIterate("", "", func(_ string, v any) bool {
			b := v.(*Book)
			sb.WriteString(ufmt.Sprintf("| [%s](%s) | %s | %d | %s |\n",
				md(b.Name), link("book/"+b.Owner.String()), short(b.Owner), b.NextPay, gnot(b.Paid)))
			n++
			return n >= pageSize
		})
		sb.WriteString("\n")
	}
	return sb.String()
}

func renderBook(owner address, page int) string {
	v := books.Get(owner.String())
	if v == nil {
		return "# No book\n\nThis address has not opened a book. [Back](" + base() + ")\n"
	}
	b := v.(*Book)
	var sb strings.Builder
	sb.WriteString("# " + md(b.Name) + "\n\n")
	sb.WriteString(ufmt.Sprintf("Owner `%s` · %d payments · %s paid · [today's sheet](%s) · [requests](%s)\n\n",
		b.Owner.String(), b.NextPay, gnot(b.Paid), link("book/"+owner.String()+"/day/"+today()), link("requests/"+owner.String())))
	if b.OpenReqs > 0 {
		sb.WriteString(ufmt.Sprintf("> **%d open request(s)** wait for the owner. [See them](%s)\n\n", b.OpenReqs, link("requests/"+owner.String())))
	}
	sb.WriteString("## Suppliers\n\n")
	if b.Suppliers.Size() == 0 {
		sb.WriteString("None listed yet.\n\n")
	} else {
		sb.WriteString("| Supplier | Address | Cap per payment | Paid | Payments | Owner |\n|---|---|---|---|---|---|\n")
		b.Suppliers.Iterate("", "", func(_ string, v any) bool {
			s := v.(*Supplier)
			sb.WriteString(ufmt.Sprintf("| %s | `%s` | %s | %s | %d | [remove](%s) |\n", md(s.Name), short(s.Addr), gnot(s.Cap), gnot(s.Paid), s.Count,
				action("RemoveSupplier", 0, "addr", s.Addr.String())))
			return false
		})
		sb.WriteString("\n")
	}
	sb.WriteString("## Cards\n\n")
	if b.Cards.Size() == 0 {
		sb.WriteString("No cards issued yet.\n\n")
	} else {
		sb.WriteString("| Card | Holder | State | Paid | Payments | Owner |\n|---|---|---|---|---|---|\n")
		b.Cards.Iterate("", "", func(_ string, v any) bool {
			c := v.(*Card)
			state, act := "active", "[retire]("+action("RetireCard", 0, "cardAddr", c.Addr.String())+")"
			if c.Retired {
				state, act = "retired", "none"
			}
			sb.WriteString(ufmt.Sprintf("| [%s](%s) | %s | %s | %s | %d | %s |\n",
				short(c.Addr), link("card/"+owner.String()+"/"+c.Addr.String()), md(c.Label), state, gnot(c.Paid), c.Count, act))
			return false
		})
		sb.WriteString("\n")
	}
	sb.WriteString("**Owner tools:** [list a supplier](" + action("AddSupplier", 0, "addr", "", "name", "", "capUgnot", "") + ")" +
		" · cards are issued from the Imprest website, because a card is a session key that the owner's wallet creates and registers in one transaction.\n\n")
	sb.WriteString("## Payments\n\n")
	if b.NextPay == 0 {
		sb.WriteString("None yet.\n")
		return sb.String()
	}
	writePaymentTable(&sb, b, func(cb func(p *Payment) bool) {
		b.Payments.ReverseIterateByOffset((page-1)*pageSize, pageSize, func(_ string, v any) bool {
			return cb(v.(*Payment))
		})
	})
	pages := (b.NextPay + pageSize - 1) / pageSize
	if pages > 1 {
		sb.WriteString(ufmt.Sprintf("\nPage %d of %d", page, pages))
		if page > 1 {
			sb.WriteString(" · [newer](" + link(ufmt.Sprintf("book/%s/page/%d", owner.String(), page-1)) + ")")
		}
		if page < pages {
			sb.WriteString(" · [older](" + link(ufmt.Sprintf("book/%s/page/%d", owner.String(), page+1)) + ")")
		}
		sb.WriteString("\n")
	}
	return sb.String()
}

func renderDay(owner address, day string) string {
	v := books.Get(owner.String())
	if v == nil {
		return "# No book\n"
	}
	b := v.(*Book)
	var sb strings.Builder
	sb.WriteString("# " + md(b.Name) + ": " + md(day) + "\n\n")
	var total int64
	count := 0
	perCard := map[string]int64{}
	perSupplier := map[string]int64{}
	var cardOrder, supplierOrder []string
	b.ByDay.Iterate(day+"/", day+"0", func(_ string, v any) bool {
		p := v.(*Payment)
		total += p.Amount
		count++
		ck, sk := p.Card.String(), p.Supplier.String()
		if _, ok := perCard[ck]; !ok {
			cardOrder = append(cardOrder, ck)
		}
		if _, ok := perSupplier[sk]; !ok {
			supplierOrder = append(supplierOrder, sk)
		}
		perCard[ck] += p.Amount
		perSupplier[sk] += p.Amount
		return false
	})
	sb.WriteString(ufmt.Sprintf("**%d payments · %s spent** · [back to the book](%s)\n\n", count, gnot(total), link("book/"+owner.String())))
	if count == 0 {
		sb.WriteString("Nothing paid on this day.\n")
		return sb.String()
	}
	sb.WriteString("## By card\n\n| Card | Holder | Spent |\n|---|---|---|\n")
	for _, ck := range cardOrder {
		label := ""
		if cv := b.Cards.Get(ck); cv != nil {
			label = cv.(*Card).Label
		}
		sb.WriteString(ufmt.Sprintf("| %s | %s | %s |\n", short(address(ck)), md(label), gnot(perCard[ck])))
	}
	sb.WriteString("\n## By supplier\n\n| Supplier | Spent |\n|---|---|\n")
	for _, sk := range supplierOrder {
		sb.WriteString(ufmt.Sprintf("| %s | %s |\n", supplierName(b, address(sk)), gnot(perSupplier[sk])))
	}
	sb.WriteString("\n## Lines\n\n")
	writePaymentTable(&sb, b, func(cb func(p *Payment) bool) {
		b.ByDay.Iterate(day+"/", day+"0", func(_ string, v any) bool { return cb(v.(*Payment)) })
	})
	return sb.String()
}

func renderCard(owner, card address) string {
	v := books.Get(owner.String())
	if v == nil {
		return "# No book\n"
	}
	b := v.(*Book)
	cv := b.Cards.Get(card.String())
	if cv == nil {
		return "# No such card in this book\n"
	}
	c := cv.(*Card)
	var sb strings.Builder
	state := "active"
	if c.Retired {
		state = "retired"
	}
	sb.WriteString("# Card: " + md(c.Label) + "\n\n")
	sb.WriteString(ufmt.Sprintf("Book [%s](%s) · card `%s` · %s · issued at block %d · %d payments · %s paid\n\n",
		md(b.Name), link("book/"+owner.String()), c.Addr.String(), state, c.Issued, c.Count, gnot(c.Paid)))
	sb.WriteString("The daily float, end date and allowed realm of this card live in the chain's session account at `auth/accounts/" +
		owner.String() + "/session/" + c.Addr.String() + "`.\n\n")
	sb.WriteString("## Latest payments\n\n")
	writePaymentTable(&sb, b, func(cb func(p *Payment) bool) {
		n := 0
		b.Payments.ReverseIterate("", "", func(_ string, v any) bool {
			p := v.(*Payment)
			if p.Card != card {
				return false
			}
			n++
			return cb(p) || n >= pageSize
		})
	})
	return sb.String()
}

func renderRequests(owner address) string {
	v := books.Get(owner.String())
	if v == nil {
		return "# No book\n"
	}
	b := v.(*Book)
	var sb strings.Builder
	sb.WriteString("# Requests: " + md(b.Name) + "\n\n")
	sb.WriteString("A card files a request when it needs a supplier that is not listed, or more than a supplier's cap. Only the owner can pay it.\n\n")
	if b.NextReq == 0 {
		sb.WriteString("No requests yet. [Back to the book](" + link("book/"+owner.String()) + ")\n")
		return sb.String()
	}
	sb.WriteString("| # | From card | Supplier | Amount | For | State |\n|---|---|---|---|---|---|\n")
	b.Requests.ReverseIterate("", "", func(_ string, v any) bool {
		r := v.(*Request)
		state := r.Status
		if r.Status == "open" {
			id := itoa(r.ID)
			state = "open: [approve](" + action("Approve", r.Amount, "id", id, "listSupplier", "false", "capUgnot", "0") + ")" +
				" · [approve and list](" + action("Approve", r.Amount, "id", id, "listSupplier", "true", "capUgnot", i64toa(r.Amount)) + ")" +
				" · [decline](" + action("Decline", 0, "id", id) + ")"
		}
		sb.WriteString(ufmt.Sprintf("| %d | %s | %s `%s` | %s | %s | %s |\n",
			r.ID, short(r.Card), md(r.Name), short(r.Supplier), gnot(r.Amount), md(r.Purpose), state))
		return false
	})
	sb.WriteString("\n[Back to the book](" + link("book/"+owner.String()) + ")\n")
	return sb.String()
}

func renderRules() string {
	return "# The rules of a card\n\n" +
		"Every refusal below is enforced either by the chain, before this realm runs, or by this realm. Neither can be switched off by a card.\n\n" +
		"| A card tries to | Refused by | With |\n|---|---|---|\n" +
		"| spend more than today's float, network fee included | the chain (session `SpendLimit`, `SpendPeriod`) | session spend limit exceeded |\n" +
		"| pay after its end date | the chain (session `ExpiresAt`) | session expired |\n" +
		"| call any other realm, send coins directly or run a script | the chain (session `AllowPaths`) | message not allowed for session |\n" +
		"| create, change or revoke sessions or upload code | the chain (always denied for sessions) | message not allowed for session |\n" +
		"| pay a supplier that is not listed | this realm | `" + ErrUnlistedSupplier.Error() + "` |\n" +
		"| pay more than the supplier's cap | this realm | `" + ErrOverCap.Error() + "` |\n" +
		"| pay without saying what for | this realm | `" + ErrNoPurpose.Error() + "` |\n" +
		"| attach a different amount than it records | this realm | `" + ErrSendMismatch.Error() + "` |\n" +
		"| call through another realm | this realm | `" + ErrNotDirect.Error() + "` |\n" +
		"| list a supplier, issue or retire a card, approve or decline | this realm | `" + ErrCardCannotManage.Error() + "` |\n" +
		"| pay after the owner retired it | this realm (and the chain, once revoked) | `" + ErrRetiredCard.Error() + "` |\n" +
		"| pay from a key that is not a card of this book | this realm | `" + ErrUnknownCard.Error() + "` |\n\n" +
		"The checks live in [card.gno]($source&file=card.gno), [owner.gno]($source&file=owner.gno) and [money.gno]($source&file=money.gno).\n\n" +
		"[Back to Imprest](" + base() + ")\n"
}

func writePaymentTable(sb *strings.Builder, b *Book, each func(cb func(p *Payment) bool)) {
	sb.WriteString("| # | Day | Card | Supplier | Amount | For | Receipt |\n|---|---|---|---|---|---|---|\n")
	each(func(p *Payment) bool {
		who := short(p.Card)
		if p.ViaOwner {
			who += " (approved by owner)"
		}
		rc := "none"
		if p.Receipt != "" {
			rc = "`" + p.Receipt[:12] + "`"
		}
		sb.WriteString(ufmt.Sprintf("| %d | %s | %s | %s | %s | %s | %s |\n",
			p.Seq, p.Day, who, supplierName(b, p.Supplier), gnot(p.Amount), md(p.Purpose), rc))
		return false
	})
}

func supplierName(b *Book, a address) string {
	if v := b.Suppliers.Get(a.String()); v != nil {
		return md(v.(*Supplier).Name)
	}
	return "`" + short(a) + "`"
}

func short(a address) string {
	s := a.String()
	if len(s) <= 14 {
		return s
	}
	return s[:8] + "…" + s[len(s)-4:]
}

// gnot formats ugnot as GNOT with up to six decimals.
func gnot(u int64) string {
	whole := u / 1_000_000
	frac := u % 1_000_000
	if frac == 0 {
		return i64toa(whole) + " GNOT"
	}
	f := i64toa(frac)
	for len(f) < 6 {
		f = "0" + f
	}
	f = strings.TrimRight(f, "0")
	return i64toa(whole) + "." + f + " GNOT"
}

// md escapes text written by owners and cards so it cannot break a table or
// add links to the page.
func md(s string) string {
	var sb strings.Builder
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch c {
		case '|', '[', ']', '<', '>', '*', '_', '`', '\\', '#', '!', '(', ')':
			sb.WriteByte('\\')
		}
		sb.WriteByte(c)
	}
	return sb.String()
}
