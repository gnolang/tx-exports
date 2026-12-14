// SPDX-License-Identifier: GPL-3.0-or-later

package paykit

import (
	"strconv"
	"strings"

	"gno.land/p/moul/md/v0"
	"gno.land/p/moul/mdtable/v0"
	"gno.land/p/moul/realmpath/v0"
	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
)

// Render serves the gnoweb dashboard.
// Paths: "" (overview), registry/<name>, registry/<name>/receipts?offset=&limit=
func Render(path string) string {
	req := realmpath.Parse(path)
	head := req.PathPart(0)
	if head == "" {
		return renderHome()
	}
	if head != "registry" {
		return renderHome() + md.Paragraph("Unknown path.")
	}
	name := req.PathPart(1)
	if name == "" || !validName(name) {
		return renderHome() + md.Paragraph("Unknown registry.")
	}
	if req.PathPart(2) == "receipts" {
		return renderReceipts(name, req)
	}
	if req.PathPart(2) != "" {
		return renderHome() + md.Paragraph("Unknown path.")
	}
	return renderRegistry(name)
}

func renderHome() string {
	var b strings.Builder
	b.WriteString(md.H1(sanitize.InlineText("PACT Kit")))
	b.WriteString(md.Paragraph("Payment registries for " + sanitize.InlineText(pkgPath) + "."))
	names := RegistryNames(100)
	table := mdtable.Table{Headers: []string{"Registry", "Admin", "Custody", "Paused", "Policy"}}
	if len(names) == 0 {
		b.WriteString(md.Paragraph("No registries yet."))
	} else {
		for _, name := range names {
			reg, ok := GetRegistry(name)
			if !ok {
				continue
			}
			policyCol := "none"
			if reg.SpecText != "" {
				policyCol = "set"
			}
			table.Append([]string{
				cell(name),
				cell(reg.Admin.String()),
				cell(boolText(reg.Custody)),
				cell(boolText(reg.Paused)),
				cell(policyCol),
			})
		}
		b.WriteString(table.String())
	}
	b.WriteString(md.H2(sanitize.InlineText("Open a registry")))
	b.WriteString(md.Paragraph(md.Link("CreateRegistry", linkCreate())))
	b.WriteString(md.CodeBlock(cmdCreate()))
	for _, name := range names {
		href := "/" + strings.TrimPrefix(pkgPath, "gno.land/") + ":registry/" + name
		b.WriteString(md.Paragraph(md.Link(name, href)))
	}
	return b.String()
}

func renderRegistry(name string) string {
	reg, ok := GetRegistry(name)
	if !ok {
		return renderHome() + md.Paragraph("Unknown registry.")
	}
	var b strings.Builder
	b.WriteString(md.H1(sanitize.InlineText(name)))
	b.WriteString(md.Paragraph(md.Link("all registries", "/"+strings.TrimPrefix(pkgPath, "gno.land/")+":")))
	info := mdtable.Table{Headers: []string{"Field", "Value"}}
	info.Append([]string{cell("admin"), cell(reg.Admin.String())})
	info.Append([]string{cell("pending admin"), cell(blank(reg.PendingAdmin.String()))})
	info.Append([]string{cell("custody"), cell(boolText(reg.Custody))})
	info.Append([]string{cell("paused"), cell(boolText(reg.Paused))})
	info.Append([]string{cell("expiry blocks"), cell(strconv.FormatInt(reg.ExpiryBlocks, 10))})
	info.Append([]string{cell("next seq"), cell(strconv.FormatInt(reg.NextSeq, 10))})
	b.WriteString(info.String())
	b.WriteString(md.H2(sanitize.InlineText("Policy")))
	if reg.SpecText == "" {
		b.WriteString(md.Paragraph("No policy."))
	} else {
		b.WriteString(md.CodeBlock(reg.SpecText))
	}
	b.WriteString(md.H2(sanitize.InlineText("Pay")))
	b.WriteString(md.Paragraph(md.Link("PayRegistry", linkPay(name))))
	b.WriteString(md.CodeBlock(cmdPay(name)))
	if reg.Custody {
		b.WriteString(md.H2(sanitize.InlineText("Withdraw")))
		b.WriteString(md.Paragraph(md.Link("Withdraw", linkWithdraw(name))))
		b.WriteString(md.CodeBlock(cmdWithdraw(name)))
	}
	b.WriteString(md.H2(sanitize.InlineText("Recent receipts")))
	b.WriteString(receiptTable(name, 0, 10))
	page := "/" + strings.TrimPrefix(pkgPath, "gno.land/") + ":registry/" + name + "/receipts"
	b.WriteString(md.Paragraph(md.Link("all receipts", page)))
	return b.String()
}

func renderReceipts(name string, req *realmpath.Request) string {
	reg, ok := GetRegistry(name)
	if !ok {
		return renderHome() + md.Paragraph("Unknown registry.")
	}
	offset := atoiClamp(req.Query.Get("offset"), 0)
	limit := atoiClamp(req.Query.Get("limit"), maxPage)
	if limit <= 0 || limit > maxPage {
		limit = maxPage
	}
	var b strings.Builder
	b.WriteString(md.H1(sanitize.InlineText(name + " receipts")))
	back := "/" + strings.TrimPrefix(pkgPath, "gno.land/") + ":registry/" + name
	b.WriteString(md.Paragraph(md.Link("registry", back)))
	b.WriteString(md.Paragraph("Admin " + sanitize.InlineText(reg.Admin.String()) + "."))
	b.WriteString(receiptTable(name, offset, limit))
	if offset > 0 {
		prev := offset - limit
		if prev < 0 {
			prev = 0
		}
		b.WriteString(md.Paragraph(md.Link("previous", receiptPage(name, prev, limit))))
	}
	rows := Receipts(name, offset, limit)
	if len(rows) == limit {
		b.WriteString(md.Paragraph(md.Link("next", receiptPage(name, offset+limit, limit))))
	}
	return b.String()
}

func receiptTable(name string, offset, limit int) string {
	rows := Receipts(name, offset, limit)
	if len(rows) == 0 {
		return md.Paragraph("No receipts on this page.")
	}
	table := mdtable.Table{Headers: []string{"Seq", "Nonce", "Payer", "Receiver", "Amount", "Denom", "Height", "Expires"}}
	for _, rc := range rows {
		exp := "never"
		if rc.ExpiresHeight != 0 {
			exp = strconv.FormatInt(rc.ExpiresHeight, 10)
		}
		table.Append([]string{
			cell(strconv.FormatInt(rc.Seq, 10)),
			cell(rc.Nonce),
			cell(rc.Payer.String()),
			cell(rc.Receiver.String()),
			cell(strconv.FormatInt(rc.Amount, 10)),
			cell(rc.Denom),
			cell(strconv.FormatInt(rc.Height, 10)),
			cell(exp),
		})
	}
	return table.String()
}

func cell(s string) string { return sanitize.TableCell(s) }

func boolText(v bool) string {
	if v {
		return "yes"
	}
	return "no"
}

func blank(s string) string {
	if s == "" {
		return "-"
	}
	return s
}

func atoiClamp(s string, def int) int {
	if s == "" {
		return def
	}
	n, err := strconv.Atoi(s)
	if err != nil || n < 0 || n > 1_000_000 {
		return def
	}
	return n
}

func realmLink() txlink.Realm { return txlink.Realm(pkgPath) }

func linkCreate() string {
	return realmLink().NewLink("CreateRegistry").
		AddArgs("name", "shop", "custody", "false", "expiryBlocks", "100000").
		URL()
}

func linkPay(name string) string {
	return realmLink().NewLink("PayRegistry").
		AddArgs("name", name, "nonce", "order-0001", "expectedAmount", "1000", "denom", "ugnot", "receiver", "g1...").
		SetSend("1000ugnot").
		URL()
}

func linkWithdraw(name string) string {
	return realmLink().NewLink("Withdraw").
		AddArgs("name", name, "denom", "ugnot", "amount", "1000", "to", "g1...").
		URL()
}

func receiptPage(name string, offset, limit int) string {
	return "/" + strings.TrimPrefix(pkgPath, "gno.land/") + ":registry/" + name + "/receipts?offset=" + strconv.Itoa(offset) + "&limit=" + strconv.Itoa(limit)
}

func cmdCreate() string {
	return joinCmd([]string{
		"gnokey maketx call",
		"-pkgpath " + pkgPath,
		"-func CreateRegistry",
		"-args shop",
		"-args false",
		"-args 100000",
		"-gas-fee 1000000ugnot",
		"-gas-wanted 10000000",
		"-max-deposit 1000000ugnot",
		"-chainid <chain-id>",
		"-remote <rpc>",
		"<key>",
	})
}

func cmdPay(name string) string {
	return joinCmd([]string{
		"gnokey maketx call",
		"-pkgpath " + pkgPath,
		"-func PayRegistry",
		"-args " + name,
		"-args <nonce>",
		"-args <amount>",
		"-args ugnot",
		"-args <receiver>",
		"-send <amount>ugnot",
		"-gas-fee 1000000ugnot",
		"-gas-wanted 10000000",
		"-max-deposit 1000000ugnot",
		"-chainid <chain-id>",
		"-remote <rpc>",
		"<key>",
	})
}

func cmdWithdraw(name string) string {
	return joinCmd([]string{
		"gnokey maketx call",
		"-pkgpath " + pkgPath,
		"-func Withdraw",
		"-args " + name,
		"-args ugnot",
		"-args <amount>",
		"-args <to>",
		"-gas-fee 1000000ugnot",
		"-gas-wanted 10000000",
		"-max-deposit 1000000ugnot",
		"-chainid <chain-id>",
		"-remote <rpc>",
		"<key>",
	})
}

func joinCmd(lines []string) string {
	return strings.Join(lines, " \\\n  ")
}
