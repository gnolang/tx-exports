package sealbox

import (
	"chain/runtime"
	"encoding/base64"
	"strconv"
	"strings"

	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/svg/v0"
	"gno.land/p/nt/ufmt/v0"
	"gno.land/p/g1xeju3wvf85zn2zwws7u829dtc7ztl2529q4yd5/sealbox"
)

// realmURL is this realm's path on gnoweb. scripts/set-namespace.sh rewrites
// it together with the import paths.
const realmURL = "/r/g1xeju3wvf85zn2zwws7u829dtc7ztl2529q4yd5/sealbox"

const latestShown = 10

// Render paths:
//
//	""                home: what it is, totals, latest boxes
//	"box/<id>"        one box as a card, with top-up, transfer and open links
//	"owner/<address>" boxes held by an address
func Render(path string) string {
	switch {
	case path == "":
		return renderHome()
	case strings.HasPrefix(path, "box/"):
		return renderBox(strings.TrimPrefix(path, "box/"))
	case strings.HasPrefix(path, "owner/"):
		return renderOwner(strings.TrimPrefix(path, "owner/"))
	}
	return notFound()
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Sealbox\n\n")
	b.WriteString("A box of GNOT that is a standard GRC721 NFT. Whoever holds the token owns what is inside and can open it; ")
	b.WriteString("passing it on moves the token, never the coins.\n\n")
	b.WriteString(ufmt.Sprintf("**%s** in %d unopened boxes · %d opened · minimum box %s\n\n",
		gnot(boxes.Total()), boxes.Live(), boxes.Opened(), gnot(MinSeal)))
	b.WriteString("[Seal a box](" + realmURL + "$help&func=Seal&note=&notBefore=0) — set the amount to send in your wallet.\n\n")

	b.WriteString("## Latest boxes\n\n")
	if boxes.Live() == 0 {
		b.WriteString("No unopened boxes.\n")
		return b.String()
	}
	b.WriteString("| Box | Inside | Holder | Note |\n| --- | ---: | --- | --- |\n")
	n := 0
	boxes.IterateNewest(func(x sealbox.Box) bool {
		owner, _ := token.OwnerOf(tid(x.ID))
		b.WriteString(ufmt.Sprintf("| [#%d](%s:box/%d) | %s | %s | %s |\n",
			x.ID, realmURL, x.ID, gnot(x.Amount), ownerLink(owner), cellText(x.Note)))
		n++
		return n == latestShown
	})
	return b.String()
}

func renderBox(raw string) string {
	id, err := strconv.ParseUint(raw, 10, 64)
	if err != nil || id == 0 || id > boxes.LastID() {
		return notFound()
	}
	x, ok := boxes.Get(id)
	if !ok {
		return ufmt.Sprintf("# Box #%d was opened\n\nIts token is burned and its coins went to the holder who opened it.\n\n[All boxes](%s)\n", id, realmURL)
	}
	owner, _ := token.OwnerOf(tid(id))
	height := runtime.ChainHeight()

	var b strings.Builder
	b.WriteString(ufmt.Sprintf("# Box #%d\n\n", id))
	b.WriteString(card(x, owner, height))
	b.WriteString("\n\n")
	b.WriteString(ufmt.Sprintf("- Inside: **%s**\n", gnot(x.Amount)))
	b.WriteString("- Holder: " + ownerLink(owner) + "\n")
	b.WriteString(ufmt.Sprintf("- Sealed by %s at block %d", ownerLink(x.Sealer), x.SealedAt))
	if x.TopUps > 0 {
		b.WriteString(ufmt.Sprintf(", topped up %d times", x.TopUps))
	}
	b.WriteString("\n")
	if x.NotBefore > height {
		b.WriteString(ufmt.Sprintf("- Locked until block %d (now %d)\n", x.NotBefore, height))
	}
	if x.Note != "" {
		b.WriteString("- Note: " + sanitize.InlineText(x.Note) + "\n")
	}

	t := strconv.FormatUint(id, 10)
	b.WriteString("\n## Actions\n\n")
	b.WriteString("- [Top up](" + realmURL + "$help&func=TopUp&id=" + t + ") — anyone; set the amount in your wallet\n")
	b.WriteString("- [Transfer](" + realmURL + "$help&func=TransferFrom&from=" + owner.String() + "&to=&tokenID=" + t + ") — holder or approved operator\n")
	b.WriteString("- [Open](" + realmURL + "$help&func=Open&id=" + t + ") — holder only; burns the token and pays out everything inside\n")
	return b.String()
}

func renderOwner(raw string) string {
	addr := address(raw)
	if !addr.IsValid() {
		return notFound()
	}
	var b strings.Builder
	b.WriteString(ufmt.Sprintf("# Boxes held by %s\n\n", short(addr)))
	var sum int64
	var rows []string
	// Walks every live box: fine for a page, never used in a transaction.
	boxes.IterateNewest(func(x sealbox.Box) bool {
		if owner, _ := token.OwnerOf(tid(x.ID)); owner == addr {
			rows = append(rows, ufmt.Sprintf("| [#%d](%s:box/%d) | %s | %s |", x.ID, realmURL, x.ID, gnot(x.Amount), cellText(x.Note)))
			sum += x.Amount
		}
		return false
	})
	if len(rows) == 0 {
		b.WriteString("No boxes.\n")
		return b.String()
	}
	b.WriteString(ufmt.Sprintf("%d boxes holding %s.\n\n", len(rows), gnot(sum)))
	b.WriteString("| Box | Inside | Note |\n| --- | ---: | --- |\n")
	b.WriteString(strings.Join(rows, "\n") + "\n")
	return b.String()
}

// card draws the box as an SVG gift card.
// card is the box card as a markdown image, for gnoweb pages.
func card(x sealbox.Box, owner address, height int64) string {
	return cardCanvas(x, owner, height).Render("Sealbox #" + strconv.FormatUint(x.ID, 10))
}

// cardDataURI is the same card as a data: URI, which wallets such as Adena
// use directly as the NFT image.
func cardDataURI(x sealbox.Box, owner address, height int64) string {
	svgText := cardCanvas(x, owner, height).String()
	return "data:image/svg+xml;base64," + base64.StdEncoding.EncodeToString([]byte(svgText))
}

func cardCanvas(x sealbox.Box, owner address, height int64) *svg.Canvas {
	// Paper card with the Sealbox mark: a wax seal over a red band, the band
	// drawn as an S. Fonts are generic families so wallets render it as is.
	c := svg.NewCanvas(360, 200)
	c.AddStyle("text", "font-family:Georgia,'Times New Roman',serif")
	c.AddStyle(".id", "font-family:ui-monospace,Menlo,monospace;font-size:11px;letter-spacing:1.5px")
	c.AddStyle(".big", "font-size:34px")
	c.AddStyle(".note", "font-size:14px;font-style:italic")
	c.AddStyle(".small", "font-family:Helvetica,Arial,sans-serif;font-size:11px")
	c.AddStyle(".band", "fill:none;stroke:#c8281e;stroke-width:7.6;stroke-linejoin:round")
	c.Append(
		svg.NewRectangle(0, 0, 360, 200, "#f2eadb"),
		svg.NewRectangle(262, 0, 28, 200, "#c8281e"),
		svg.NewPath(sealOutline, "#c8281e"),
		svg.NewPath("M253.7 80.6 L295.4 77.7 L298.3 119.4 L256.6 122.3Z", "#f2eadb"),
		svg.NewPath("M299.3 84.7 L269.7 86.7 A6.8 6.8 0 0 0 270.7 100.4 L281.3 99.6 A6.8 6.8 0 0 1 282.3 113.3 L252.7 115.3", "none").WithClass("band"),
		svg.NewText(22, 36, "SEALBOX #"+strconv.FormatUint(x.ID, 10), "#c8281e").WithClass("id"),
		svg.NewText(22, 82, gnot(x.Amount), "#1b1512").WithClass("big"),
	)
	if x.Note != "" {
		c.Append(svg.NewText(22, 114, xmlText("“"+clip(x.Note, 26)+"”"), "#3a2f28").WithClass("note"))
	}
	status, color := "ready to open", "#6b5d52"
	if x.NotBefore > height {
		status, color = "locked until block "+strconv.FormatInt(x.NotBefore, 10), "#c8281e"
	}
	c.Append(
		svg.NewText(22, 162, "held by "+short(owner), "#6b5d52").WithClass("small"),
		svg.NewText(22, 180, status, color).WithClass("small"),
	)
	return c
}

// sealOutline is the wax edge of the Sealbox mark (brand/icon.svg), scaled
// and placed for the 360x200 card.
const sealOutline = "M315.0 97.3 C314.8 99.2 314.3 101.1 314.1 103.0 C313.9 105.0 314.1 106.9 313.8 108.8 C313.4 110.7 312.6 112.5 312.0 114.4 C311.5 116.3 311.3 118.3 310.6 120.2 C309.9 122.1 309.1 124.1 307.8 125.6 C306.4 127.1 304.2 127.8 302.6 128.9 C300.9 130.0 299.4 131.2 297.7 132.2 C296.0 133.1 294.3 134.0 292.5 134.7 C290.7 135.4 288.9 135.8 287.1 136.6 C285.3 137.4 283.6 138.9 281.7 139.4 C279.9 140.0 277.7 140.0 275.8 139.8 C273.9 139.6 271.9 138.7 270.0 138.3 C268.1 137.8 266.2 137.6 264.4 136.8 C262.7 136.1 261.1 134.9 259.4 134.0 C257.7 133.2 255.9 132.6 254.1 131.8 C252.2 131.0 250.0 130.6 248.4 129.5 C246.8 128.3 245.7 126.4 244.6 124.8 C243.4 123.2 242.3 121.5 241.5 119.7 C240.6 117.9 239.9 116.0 239.4 114.1 C239.0 112.2 239.3 110.2 238.8 108.3 C238.4 106.4 237.4 104.6 236.9 102.7 C236.5 100.8 236.0 98.8 236.1 96.8 C236.2 94.9 237.0 92.9 237.5 91.0 C238.1 89.1 238.4 87.1 239.3 85.4 C240.2 83.7 241.8 82.2 243.0 80.7 C244.3 79.3 245.7 78.1 246.8 76.5 C247.9 74.9 248.4 72.8 249.6 71.3 C250.8 69.7 252.4 68.5 253.9 67.3 C255.5 66.1 257.1 64.9 258.9 64.0 C260.6 63.1 262.5 62.1 264.4 61.7 C266.3 61.4 268.5 62.0 270.5 62.0 C272.4 61.9 274.3 61.7 276.2 61.5 C278.1 61.3 280.1 60.8 282.1 60.9 C284.0 61.0 286.0 61.7 287.9 62.2 C289.8 62.6 292.0 62.8 293.7 63.7 C295.5 64.5 297.1 65.9 298.5 67.3 C299.9 68.8 300.7 70.8 301.9 72.3 C303.2 73.8 304.8 74.9 306.0 76.3 C307.3 77.7 308.4 79.3 309.5 80.9 C310.5 82.5 311.5 84.2 312.5 85.9 C313.4 87.6 314.8 89.3 315.3 91.2 C315.7 93.1 315.2 95.3 315.0 97.3Z"

// clip shortens s to n characters, adding "…" when it cuts.
func clip(s string, n int) string {
	r := []rune(s)
	if len(r) <= n {
		return s
	}
	return string(r[:n-1]) + "…"
}

// xmlText escapes user text placed inside the SVG, which the svg package
// writes verbatim.
func xmlText(s string) string {
	s = strings.ReplaceAll(s, "&", "&amp;")
	s = strings.ReplaceAll(s, "<", "&lt;")
	s = strings.ReplaceAll(s, ">", "&gt;")
	s = strings.ReplaceAll(s, `"`, "&quot;")
	return strings.ReplaceAll(s, "'", "&apos;")
}

// gnot formats ugnot as GNOT with up to six decimals.
func gnot(u int64) string {
	whole := strconv.FormatInt(u/1000000, 10)
	frac := u % 1000000
	if frac == 0 {
		return whole + " GNOT"
	}
	f := strconv.FormatInt(frac+1000000, 10)[1:]
	return whole + "." + strings.TrimRight(f, "0") + " GNOT"
}

func ownerLink(a address) string {
	if a == "" {
		return "nobody"
	}
	return ufmt.Sprintf("[%s](%s:owner/%s)", short(a), realmURL, a)
}

// cellText makes a note safe inside a table cell.
func cellText(s string) string { return sanitize.TableCell(s) }

func short(a address) string {
	s := a.String()
	if len(s) <= 12 {
		return s
	}
	return s[:6] + "…" + s[len(s)-4:]
}

func notFound() string {
	return "# Not found\n\n[All boxes](" + realmURL + ")\n"
}
