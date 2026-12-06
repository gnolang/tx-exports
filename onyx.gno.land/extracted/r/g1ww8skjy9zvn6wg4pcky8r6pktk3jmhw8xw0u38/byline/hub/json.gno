package hub

import (
	"strconv"
	"strings"
)

func jsonStr(s string) string {
	var b strings.Builder
	b.WriteByte('"')
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch c {
		case '"':
			b.WriteString(`\"`)
		case '\\':
			b.WriteString(`\\`)
		case '\n':
			b.WriteString(`\n`)
		case '\r':
			b.WriteString(`\r`)
		case '\t':
			b.WriteString(`\t`)
		default:
			if c < 0x20 {
				b.WriteString(`\u00`)
				const hex = "0123456789abcdef"
				b.WriteByte(hex[c>>4])
				b.WriteByte(hex[c&0x0f])
			} else {
				b.WriteByte(c)
			}
		}
	}
	b.WriteByte('"')
	return b.String()
}

func marshalLinksJSON(links []Link) string {
	var b strings.Builder
	b.WriteByte('[')
	for i, l := range links {
		if i > 0 {
			b.WriteByte(',')
		}
		b.WriteString(`{"label":`)
		b.WriteString(jsonStr(l.Label))
		b.WriteString(`,"url":`)
		b.WriteString(jsonStr(l.URL))
		b.WriteByte('}')
	}
	b.WriteByte(']')
	return b.String()
}

func marshalStringsJSON(items []string) string {
	var b strings.Builder
	b.WriteByte('[')
	for i, s := range items {
		if i > 0 {
			b.WriteByte(',')
		}
		b.WriteString(jsonStr(s))
	}
	b.WriteByte(']')
	return b.String()
}

func marshalProfileSummaryJSON(p *Profile) string {
	var b strings.Builder
	b.WriteString(`{"handle":`)
	b.WriteString(jsonStr(p.Handle))
	b.WriteString(`,"owner":`)
	b.WriteString(jsonStr(p.Owner.String()))
	b.WriteString(`,"displayName":`)
	b.WriteString(jsonStr(p.DisplayName))
	b.WriteString(`,"bio":`)
	b.WriteString(jsonStr(p.Bio))
	b.WriteString(`,"links":`)
	b.WriteString(marshalLinksJSON(p.Links))
	b.WriteString(`,"postCount":`)
	b.WriteString(strconv.Itoa(len(p.PostIDs)))
	b.WriteString(`,"editionCount":`)
	b.WriteString(strconv.Itoa(p.EditionCount))
	b.WriteString(`,"tipCount":`)
	b.WriteString(strconv.Itoa(p.TipCount))
	b.WriteString(`,"totalTipsUgnot":`)
	b.WriteString(strconv.FormatInt(p.TotalTipsUgnot, 10))
	b.WriteString(`,"totalSalesUgnot":`)
	b.WriteString(strconv.FormatInt(p.TotalSalesUgnot, 10))
	b.WriteString(`,"createdHeight":`)
	b.WriteString(strconv.FormatInt(p.CreatedHeight, 10))
	b.WriteString(`,"createdUnix":`)
	b.WriteString(strconv.FormatInt(p.CreatedUnix, 10))
	b.WriteByte('}')
	return b.String()
}

func marshalPostJSON(p *Post, includeBody bool) string {
	var b strings.Builder
	b.WriteString(`{"id":`)
	b.WriteString(strconv.FormatUint(p.ID, 10))
	b.WriteString(`,"slug":`)
	b.WriteString(jsonStr(p.Slug))
	b.WriteString(`,"authorHandle":`)
	b.WriteString(jsonStr(p.AuthorHandle))
	b.WriteString(`,"authorAddr":`)
	b.WriteString(jsonStr(p.AuthorAddr.String()))
	b.WriteString(`,"title":`)
	b.WriteString(jsonStr(p.Title))
	b.WriteString(`,"summary":`)
	b.WriteString(jsonStr(p.Summary))
	if includeBody {
		b.WriteString(`,"body":`)
		b.WriteString(jsonStr(p.Body))
	}
	b.WriteString(`,"tags":`)
	b.WriteString(marshalStringsJSON(p.Tags))
	b.WriteString(`,"priceUgnot":`)
	b.WriteString(strconv.FormatInt(p.PriceUgnot, 10))
	b.WriteString(`,"maxSupply":`)
	b.WriteString(strconv.FormatInt(p.MaxSupply, 10))
	b.WriteString(`,"mintedCount":`)
	b.WriteString(strconv.FormatInt(p.MintedCount, 10))
	b.WriteString(`,"totalEarnedUgnot":`)
	b.WriteString(strconv.FormatInt(p.TotalEarnedUgnot, 10))
	b.WriteString(`,"coAuthor":`)
	b.WriteString(jsonStr(p.CoAuthor.String()))
	b.WriteString(`,"coAuthorBps":`)
	b.WriteString(strconv.FormatInt(p.CoAuthorBps, 10))
	b.WriteString(`,"createdHeight":`)
	b.WriteString(strconv.FormatInt(p.CreatedHeight, 10))
	b.WriteString(`,"createdUnix":`)
	b.WriteString(strconv.FormatInt(p.CreatedUnix, 10))
	b.WriteString(`,"version":`)
	b.WriteString(strconv.Itoa(p.Version))
	b.WriteString(`,"contentHash":`)
	b.WriteString(jsonStr(p.ContentHash))
	b.WriteByte('}')
	return b.String()
}

func marshalEditionJSON(e *Edition) string {
	var b strings.Builder
	b.WriteString(`{"tokenId":`)
	b.WriteString(strconv.FormatUint(e.TokenID, 10))
	b.WriteString(`,"postId":`)
	b.WriteString(strconv.FormatUint(e.PostID, 10))
	b.WriteString(`,"serial":`)
	b.WriteString(strconv.FormatInt(e.Serial, 10))
	b.WriteString(`,"minter":`)
	b.WriteString(jsonStr(e.Minter.String()))
	b.WriteString(`,"collector":`)
	b.WriteString(jsonStr(e.Collector.String()))
	b.WriteString(`,"paidUgnot":`)
	b.WriteString(strconv.FormatInt(e.PaidUgnot, 10))
	b.WriteString(`,"referrer":`)
	b.WriteString(jsonStr(e.Referrer.String()))
	b.WriteString(`,"version":`)
	b.WriteString(strconv.Itoa(e.Version))
	b.WriteString(`,"contentHash":`)
	b.WriteString(jsonStr(e.ContentHash))
	b.WriteString(`,"mintedHeight":`)
	b.WriteString(strconv.FormatInt(e.MintedHeight, 10))
	b.WriteString(`,"mintedUnix":`)
	b.WriteString(strconv.FormatInt(e.MintedUnix, 10))
	b.WriteByte('}')
	return b.String()
}

func marshalTipJSON(t *Tip) string {
	var b strings.Builder
	b.WriteString(`{"id":`)
	b.WriteString(strconv.FormatUint(t.ID, 10))
	b.WriteString(`,"creatorHandle":`)
	b.WriteString(jsonStr(t.CreatorHandle))
	b.WriteString(`,"sender":`)
	b.WriteString(jsonStr(t.Sender.String()))
	b.WriteString(`,"amountUgnot":`)
	b.WriteString(strconv.FormatInt(t.AmountUgnot, 10))
	b.WriteString(`,"message":`)
	b.WriteString(jsonStr(t.Message))
	b.WriteString(`,"createdHeight":`)
	b.WriteString(strconv.FormatInt(t.CreatedHeight, 10))
	b.WriteString(`,"createdUnix":`)
	b.WriteString(strconv.FormatInt(t.CreatedUnix, 10))
	b.WriteByte('}')
	return b.String()
}
