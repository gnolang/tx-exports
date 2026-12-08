package backed

// The pass: a GRC721 token per tier contribution. Its picture is drawn by the
// realm from the contribution it records, so it needs no server and cannot be
// swapped later.

import (
	"chain/runtime"
	"encoding/base64"
	"strings"

	"gno.land/p/nt/grc721/v0"
)

// ownerIndex keeps the holder lists right whichever path moves a pass.
type ownerIndex struct{}

func (ownerIndex) ExtensionKind() string { return "backed-owner-index" }

func (ownerIndex) OnMint(to address, tid grc721.TokenID) {
	id := passNumber(tid)
	owned.Set(to.String()+"/"+key(id), id)
}

func (ownerIndex) OnTransfer(from, to address, tid grc721.TokenID) {
	id := passNumber(tid)
	owned.Remove(from.String() + "/" + key(id))
	owned.Set(to.String()+"/"+key(id), id)
}

func (ownerIndex) OnBurn(tid grc721.TokenID) {}

// TransferPass hands a pass to another address. Rights already used by it stay
// used; the original backer stays in the record.
func TransferPass(cur realm, to address, passID uint64) {
	refuseCoins(cur)
	from := cur.Previous().Address()
	if err := passLedger.TransferFrom(from, from, to, tokenID(passID)); err != nil {
		panic(err)
	}
}

// The GRC721 surface, so that other realms and wallets can work with passes.

func Name() string        { return passToken.GetName() }
func Symbol() string      { return passToken.GetSymbol() }
func CollectionID() string { return passToken.ID() }
func TotalSupply() int64  { return passToken.TotalSupply() }

func BalanceOf(owner address) int64 {
	n, err := passToken.BalanceOf(owner)
	if err != nil {
		panic(err)
	}
	return n
}

func OwnerOf(passID uint64) address { return ownerOf(passID) }

func GetApproved(passID uint64) address {
	a, err := passToken.GetApproved(tokenID(passID))
	if err != nil {
		return address("")
	}
	return a
}

func Approve(cur realm, to address, passID uint64) {
	refuseCoins(cur)
	if err := passTeller.Approve(0, cur, to, tokenID(passID)); err != nil {
		panic(err)
	}
}

func SetApprovalForAll(cur realm, operator address, approved bool) {
	refuseCoins(cur)
	if err := passTeller.SetApprovalForAll(0, cur, operator, approved); err != nil {
		panic(err)
	}
}

func IsApprovedForAll(owner, operator address) bool { return passToken.IsApprovedForAll(owner, operator) }

func TransferFrom(cur realm, from, to address, passID uint64) {
	refuseCoins(cur)
	if err := passTeller.TransferFrom(0, cur, from, to, tokenID(passID)); err != nil {
		panic(err)
	}
}

// PassInfo is the read other realms need: what a pass stands for and whether
// the contribution behind it counts.
func PassInfo(passID uint64) (campaignID uint64, tierIndex int, confirmed bool, holder address) {
	p := mustPledge(passID)
	c := mustCampaign(p.campaign)
	return p.campaign, p.tier, p.status(c) == "confirmed", ownerOf(passID)
}

// HasPass reports whether owner holds a confirmed pass of the campaign at
// minTier (counted from 0) or above.
func HasPass(owner address, campaignID uint64, minTier int) bool {
	c := mustCampaign(campaignID)
	found := false
	owned.Iterate(owner.String()+"/", owner.String()+"0", func(_ string, v any) bool {
		p := mustPledge(v.(uint64))
		found = p.campaign == campaignID && p.tier >= minTier && p.status(c) == "confirmed"
		return found
	})
	return found
}

// PassSVG draws the pass.
func PassSVG(passID uint64) string {
	p := mustPledge(passID)
	c := mustCampaign(p.campaign)
	t := c.tiers[p.tier]
	skin := skins[p.tier]

	var b strings.Builder
	b.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" width="600" height="840" viewBox="0 0 600 840" font-family="Helvetica,Arial,sans-serif">`)
	b.WriteString(`<defs><linearGradient id="g" x1="0" y1="0" x2="1" y2="1">` + skin.stops + `</linearGradient></defs>`)
	// The card, with the round bite on its right edge that is the Backed mark.
	b.WriteString(`<path d="M44 0H556a44 44 0 0 1 44 44V336a84 84 0 0 0 0 168V796a44 44 0 0 1-44 44H44a44 44 0 0 1-44-44V44A44 44 0 0 1 44 0Z" fill="url(#g)"/>`)
	b.WriteString(`<path transform="translate(48 50) scale(.9)" d="M8 0H36a8 8 0 0 1 8 8V19a9 9 0 0 0 0 18V48a8 8 0 0 1-8 8H8a8 8 0 0 1-8-8V8A8 8 0 0 1 8 0Z" fill="#ff4d1f"/>`)
	b.WriteString(svgText(100, 88, 34, "700", skin.ink, "Backed"))
	b.WriteString(svgText(48, 232, 92, "800", skin.ink, t.name))
	b.WriteString(svgText(48, 292, 30, "400", skin.soft, "No. "+itoa(p.edition)+supplyLabel(t)))
	title := wrap(c.title, 26)
	for i, line := range title {
		b.WriteString(svgText(48, 548+i*48, 40, "600", skin.ink, line))
	}
	b.WriteString(svgText(48, 700, 60, "700", skin.ink, gnot(p.amount)+" GNOT"))
	b.WriteString(`<path d="M48 736H552" stroke="` + skin.ink + `" stroke-width="2" stroke-dasharray="2 10" stroke-linecap="round"/>`)
	b.WriteString(svgText(48, 786, 24, "400", skin.soft, "Pass "+num(p.id)+"  ·  block "+i64(p.height)+"  ·  test chain "+runtime.ChainID()))
	if p.refunded {
		b.WriteString(`<g transform="rotate(-18 300 420)"><rect x="110" y="376" width="380" height="88" rx="12" fill="none" stroke="#ff4d1f" stroke-width="8"/>`)
		b.WriteString(`<text x="300" y="438" text-anchor="middle" font-size="54" font-weight="800" fill="#ff4d1f">REFUNDED</text></g>`)
	}
	b.WriteString(`</svg>`)
	return b.String()
}

// TokenURI is the pass metadata as a self-contained data URI.
func TokenURI(passID uint64) string {
	p := mustPledge(passID)
	c := mustCampaign(p.campaign)
	t := c.tiers[p.tier]
	meta := obj(
		"name", q(t.name+" No. "+itoa(p.edition)+" — "+c.title),
		"description", q("A Backed pass: proof of a "+gnot(p.amount)+" GNOT contribution on the "+runtime.ChainID()+" test chain. "+t.perks),
		"image", q("data:image/svg+xml;base64,"+base64.StdEncoding.EncodeToString([]byte(PassSVG(passID)))),
		"attributes", arr([]string{
			attr("Campaign", q(num(c.id))),
			attr("Tier", q(t.name)),
			attr("Edition", itoa(p.edition)),
			attr("Amount (ugnot)", i64(p.amount)),
			attr("Original backer", q(p.backer.String())),
			attr("Status", q(p.status(c))),
		}),
	)
	return "data:application/json;base64," + base64.StdEncoding.EncodeToString([]byte(meta))
}

func attr(name, rawValue string) string { return obj("trait_type", q(name), "value", rawValue) }

type skin struct{ stops, ink, soft string }

var skins = []skin{
	{`<stop offset="0" stop-color="#f6f1e6"/><stop offset="1" stop-color="#e9e0cd"/>`, "#17120f", "#6d635a"},
	{`<stop offset="0" stop-color="#cfe2ff"/><stop offset="1" stop-color="#9cc0fb"/>`, "#0d1f45", "#3d5488"},
	{`<stop offset="0" stop-color="#eceef1"/><stop offset=".5" stop-color="#b3b8c1"/><stop offset="1" stop-color="#e4e6ea"/>`, "#15171c", "#4a5059"},
	{`<stop offset="0" stop-color="#17120f"/><stop offset=".55" stop-color="#2a1c33"/><stop offset=".8" stop-color="#0f3a3c"/><stop offset="1" stop-color="#17120f"/>`, "#fbf7f0", "#c8bdb4"},
}

func supplyLabel(t *tier) string {
	if t.supply == 0 {
		return ""
	}
	return " of " + itoa(t.supply)
}

func svgText(x, y, size int, weight, fill, s string) string {
	return `<text x="` + itoa(x) + `" y="` + itoa(y) + `" font-size="` + itoa(size) + `" font-weight="` + weight +
		`" fill="` + fill + `">` + escapeXML(s) + `</text>`
}

func escapeXML(s string) string {
	s = strings.ReplaceAll(s, "&", "&amp;")
	s = strings.ReplaceAll(s, "<", "&lt;")
	s = strings.ReplaceAll(s, ">", "&gt;")
	return strings.ReplaceAll(s, `"`, "&quot;")
}

// wrap breaks a title into at most two lines of about width characters.
func wrap(s string, width int) []string {
	var lines []string
	line := ""
	for _, word := range strings.Fields(s) {
		if line != "" && len([]rune(line+" "+word)) > width {
			lines = append(lines, line)
			line = word
			continue
		}
		if line != "" {
			line += " "
		}
		line += word
	}
	if line != "" {
		lines = append(lines, line)
	}
	if len(lines) > 2 {
		lines = []string{lines[0], lines[1] + "…"}
	}
	return lines
}
