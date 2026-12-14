// SPDX-License-Identifier: GPL-3.0-or-later

package demo_store

import (
	"strconv"
	"strings"

	"gno.land/p/moul/md/v0"
	"gno.land/p/moul/mdtable/v0"
	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
)

// Render lists the catalog and the pay-then-claim commands.
func Render(path string) string {
	var b strings.Builder
	b.WriteString(md.H1(sanitize.InlineText("PACT Kit demo store")))
	if path != "" && path != "/" {
		b.WriteString(md.Paragraph("Unknown path. Showing the catalog."))
	}
	if !configured {
		b.WriteString(md.Paragraph("Registry is not configured. Call Setup once."))
		b.WriteString(md.CodeBlock(cmdSetup()))
		return b.String()
	}
	b.WriteString(md.Paragraph("Registry `" + registryName + "` on " + sanitize.InlineText(paykitPath) + "."))
	b.WriteString(md.Paragraph("Pay the store address, then Claim with the same nonce."))
	b.WriteString(md.Paragraph("Store address: " + sanitize.InlineText(StoreAddress())))
	table := mdtable.Table{Headers: []string{"Item", "Name", "Price", "Denom"}}
	for _, item := range Items() {
		table.Append([]string{
			sanitize.TableCell(item.ID),
			sanitize.TableCell(item.Name),
			sanitize.TableCell(strconv.FormatInt(item.Price, 10)),
			sanitize.TableCell(item.Denom),
		})
	}
	b.WriteString(table.String())
	b.WriteString(md.H2(sanitize.InlineText("Pay")))
	b.WriteString(md.Paragraph(md.Link("PayRegistry", linkPay())))
	b.WriteString(md.CodeBlock(cmdPay()))
	b.WriteString(md.H2(sanitize.InlineText("Claim")))
	b.WriteString(md.Paragraph(md.Link("Claim", linkClaim())))
	b.WriteString(md.CodeBlock(cmdClaim()))
	b.WriteString(md.Paragraph("Each address can claim one item per 86400-second bucket."))
	return b.String()
}

func linkPay() string {
	return txlink.Realm(paykitPath).NewLink("PayRegistry").
		AddArgs("name", registryName, "nonce", "tea-order0001", "expectedAmount", "1000000", "denom", "ugnot", "receiver", StoreAddress()).
		SetSend("1000000ugnot").
		URL()
}

func linkClaim() string {
	return txlink.Realm(pkgPath).NewLink("Claim").
		AddArgs("itemID", "tea", "nonce", "tea-order0001").
		URL()
}

func cmdSetup() string {
	return join([]string{
		"gnokey maketx call",
		"-pkgpath " + pkgPath,
		"-func Setup",
		"-args 1000000",
		"-gas-fee 1000000ugnot",
		"-gas-wanted 10000000",
		"-max-deposit 1000000ugnot",
		"-chainid <chain-id>",
		"-remote <rpc>",
		"<key>",
	})
}

func cmdPay() string {
	return join([]string{
		"gnokey maketx call",
		"-pkgpath " + paykitPath,
		"-func PayRegistry",
		"-args " + registryName,
		"-args tea-order0001",
		"-args 1000000",
		"-args ugnot",
		"-args " + StoreAddress(),
		"-send 1000000ugnot",
		"-gas-fee 1000000ugnot",
		"-gas-wanted 10000000",
		"-max-deposit 1000000ugnot",
		"-chainid <chain-id>",
		"-remote <rpc>",
		"<key>",
	})
}

func cmdClaim() string {
	return join([]string{
		"gnokey maketx call",
		"-pkgpath " + pkgPath,
		"-func Claim",
		"-args tea",
		"-args tea-order0001",
		"-gas-fee 1000000ugnot",
		"-gas-wanted 10000000",
		"-max-deposit 1000000ugnot",
		"-chainid <chain-id>",
		"-remote <rpc>",
		"<key>",
	})
}

func join(lines []string) string {
	return strings.Join(lines, " \\\n  ")
}
