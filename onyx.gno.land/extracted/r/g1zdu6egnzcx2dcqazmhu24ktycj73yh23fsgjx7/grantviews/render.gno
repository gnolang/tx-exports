package grantviews

import (
	"strconv"
	"strings"
	"unicode"

	"gno.land/r/g1zdu6egnzcx2dcqazmhu24ktycj73yh23fsgjx7/grantrooms"
	"gno.land/r/g1zdu6egnzcx2dcqazmhu24ktycj73yh23fsgjx7/grantvendor"
)

const ledgerURL = "/r/g1zdu6egnzcx2dcqazmhu24ktycj73yh23fsgjx7/grantviews"
const roomsURL = "/r/g1zdu6egnzcx2dcqazmhu24ktycj73yh23fsgjx7/grantrooms"
const vendorURL = "/r/g1zdu6egnzcx2dcqazmhu24ktycj73yh23fsgjx7/grantvendor"
const frontend = "https://ay-obami.github.io/grant-rooms/"
const pageSize = 10

// Render reads the existing program and payment realms and formats their public records.
func Render(path string) string {
	if path == "" {
		return "# Grant Rooms ledger\n\nRead program budgets, room balances, and invoice receipts. All displayed balances are in GNOT.\n\n" +
			"- [View program #1](" + route("program", 1) + ")\n" +
			"- [Browse all programs](" + roomsURL + ")\n" +
			"- [Browse vendor invoices](" + vendorURL + ")\n" +
			"- [Open the Grant Rooms workspace](" + frontend + ")\n"
	}
	if len(path) > 64 {
		return missing()
	}
	parts := strings.Split(path, "/")
	if len(parts) != 2 && (len(parts) != 3 || parts[0] != "program") {
		return missing()
	}
	id, err := strconv.ParseInt(parts[1], 10, 64)
	if err != nil || id <= 0 {
		return missing()
	}
	switch parts[0] {
	case "program":
		start := int64(1)
		if len(parts) == 3 {
			start, err = strconv.ParseInt(parts[2], 10, 64)
			if err != nil || start <= 0 {
				return missing()
			}
		}
		return programPage(grantrooms.ReadProgram(id), start)
	case "room":
		return roomPage(grantrooms.ReadRoom(id))
	case "invoice":
		return invoicePage(grantvendor.ReadInvoice(id))
	case "receipt":
		invoice := grantvendor.ReadInvoice(id)
		if invoice.State != "paid" {
			return "# Receipt unavailable\n\nA settlement receipt appears after payment confirms.\n\n[Back to invoice](" + route("invoice", id) + ")\n"
		}
		return receiptPage(invoice, grantvendor.ReadSettlement(id))
	}
	return missing()
}

func missing() string {
	return "# Record unavailable\n\n[Back to Grant Rooms ledger](" + ledgerURL + ")\n"
}

func decimal(value int64) string {
	return strconv.FormatInt(value, 10)
}

func gnot(value int64) string {
	whole := decimal(value / 1000000)
	fraction := value % 1000000
	if fraction == 0 {
		return whole
	}
	padded := decimal(fraction + 1000000)
	return whole + "." + strings.TrimRight(padded[1:], "0")
}

func route(kind string, id int64) string {
	return ledgerURL + ":" + kind + "/" + decimal(id)
}

func programPage(program grantrooms.Program, start int64) string {
	var page strings.Builder
	page.WriteString("# " + plain(program.Name) + "\n\n")
	page.WriteString("[Grant Rooms ledger](" + ledgerURL + ") · [Browse invoices](" + vendorURL + ")\n\n")
	page.WriteString("## Room budgets\n\nAmounts are in **GNOT**. Open a room for its funding details and treasury address.\n\n")
	if program.RoomCount == 0 {
		page.WriteString("No grant rooms have been created for this program yet.\n")
	} else if start > program.RoomCount {
		return missing()
	} else {
		page.WriteString("| Grant room | Planned | Funded | Spent | Available |\n| --- | ---: | ---: | ---: | ---: |\n")
		count := program.RoomCount - start + 1
		if count > pageSize {
			count = pageSize
		}
		for offset := int64(0); offset < count; offset++ {
			id := grantrooms.ProgramRoomID(program.ID, start+offset)
			room := grantrooms.ReadRoom(id)
			balance := grantrooms.ReadRoomBalance(id)
			page.WriteString("| [" + plain(room.Name) + "](" + route("room", id) + ") | " +
				gnot(balance.Allocated) + " | " + gnot(balance.Funded) + " | " +
				gnot(balance.Spent) + " | **" + gnot(balance.Available) + "** |\n")
		}
		path := route("program", program.ID)
		if start > 1 {
			prev := start - pageSize
			if prev < 1 {
				prev = 1
			}
			page.WriteString("\n[Previous rooms](" + path + "/" + decimal(prev) + ")\n")
		}
		if count < program.RoomCount-start+1 {
			page.WriteString("\n[Next rooms](" + path + "/" + decimal(start+count) + ")\n")
		}
	}
	page.WriteString("\n## Program details\n\n- **Program ID:** " + decimal(program.ID) +
		"\n- **Type:** " + plain(program.Template) + "\n- **Funder:** `" + string(program.Owner) + "`\n\n")
	page.WriteString("[Open setup workspace](" + frontend + "setup.html) · [View original on-chain record](" + roomsURL + ":program/" + decimal(program.ID) + ")\n")
	return page.String()
}

func roomPage(room grantrooms.Room) string {
	balance := grantrooms.ReadRoomBalance(room.ID)
	page := "# " + plain(room.Name) + "\n\n[Back to program budgets](" + route("program", room.ProgramID) + ")\n\n" +
		"## Budget\n\n- **Available to spend:** " + gnot(balance.Available) + " GNOT\n" +
		"- **Planned:** " + gnot(balance.Allocated) + " GNOT\n- **Funded:** " + gnot(balance.Funded) +
		" GNOT\n- **Spent:** " + gnot(balance.Spent) + " GNOT\n"
	if balance.Untracked > 0 {
		page += "\n**Untracked deposits:** " + gnot(balance.Untracked) + " GNOT. These funds are outside the approved budget.\n"
	}
	if balance.Shortfall > 0 {
		page += "\n**Treasury shortfall:** " + gnot(balance.Shortfall) + " GNOT. Available funds reflect the lower native balance.\n"
	}
	return page + "\n## Room details\n\n- **Room ID:** " + decimal(room.ID) + "\n- **Team:** " + plain(room.Team) +
		"\n- **Assigned manager:** `" + string(room.Manager) + "`\n- **Treasury address:** `" + string(room.Treasury) + "`\n\n" +
		"[Browse invoices](" + vendorURL + ") · [Open payments workspace](" + frontend + "payments.html) · [View original room record](" + roomsURL + ":room/" + decimal(room.ID) + ")\n"
}

func invoicePage(invoice grantvendor.Invoice) string {
	id := decimal(invoice.ID)
	page := "# Invoice " + plain(invoice.Reference) + "\n\n[Browse invoices](" + vendorURL + ")\n\n" +
		"## Payment terms\n\n- **Amount:** " + gnot(invoice.Amount) + " GNOT\n" +
		"- **Status:** " + plain(invoice.State) + "\n- **Invoice ID:** " + id +
		"\n- **Authorized treasury:** `" + string(invoice.Room) + "`\n- **Vendor recipient:** `" + string(invoice.Recipient) + "`\n\n"
	if invoice.State == "paid" {
		page += "[View settlement receipt](" + route("receipt", invoice.ID) + ") · "
	}
	return page + "[Open invoice in Grant Rooms](" + frontend + "payments.html?invoice=" + id + ") · [View original invoice record](" + vendorURL + ":invoice/" + id + ")\n"
}

func receiptPage(invoice grantvendor.Invoice, receipt grantvendor.Settlement) string {
	id := decimal(invoice.ID)
	return "# Payment receipt · " + plain(invoice.Reference) + "\n\n[Back to invoice](" + route("invoice", invoice.ID) + ")\n\n" +
		"**The vendor received " + gnot(receipt.Amount) + " GNOT.**\n\n## Settlement details\n\n" +
		"- **Paying treasury:** `" + string(receipt.Room) + "`\n- **Vendor recipient:** `" + string(receipt.Recipient) + "`\n" +
		"- **Confirmed block:** " + decimal(receipt.Height) + "\n\n" +
		"[Open verified transaction in Grant Rooms](" + frontend + "payments.html?invoice=" + id + ") · [View original receipt](" + vendorURL + ":receipt/" + id + ")\n"
}

// Escape Markdown syntax in user-supplied labels.
func plain(label string) string {
	var out strings.Builder
	for _, char := range strings.Join(strings.Fields(label), " ") {
		if unicode.IsControl(char) {
			continue
		}
		if char <= '~' && (unicode.IsPunct(char) || unicode.IsSymbol(char)) {
			out.WriteString("&#" + strconv.Itoa(int(char)) + ";")
		} else {
			out.WriteRune(char)
		}
	}
	return out.String()
}
