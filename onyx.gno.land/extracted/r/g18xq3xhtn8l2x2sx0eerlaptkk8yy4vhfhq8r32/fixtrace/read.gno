package fixtrace

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/g18xq3xhtn8l2x2sx0eerlaptkk8yy4vhfhq8r32/fxproof"
	"gno.land/p/nt/avl/v0"
)

// Read functions are plain (non-crossing) functions returning JSON. They are
// served through vm/qeval and never change state. Every list is paginated
// with at most maxPageSize items. The JSON shapes are validated by
// packages/shared/src/schemas.ts.

func q(s string) string { return fxproof.JSONString(s) }

func i64(n int64) string { return strconv.FormatInt(n, 10) }

func boolJSON(b bool) string {
	if b {
		return "true"
	}
	return "false"
}

func addrJSON(a address) string { return q(a.String()) }

func clampPage(offset, limit int) (int, int) {
	if offset < 0 {
		offset = 0
	}
	if limit <= 0 || limit > maxPageSize {
		limit = maxPageSize
	}
	return offset, limit
}

func assetJSON(a *Asset) string {
	var b strings.Builder
	b.WriteString(`{"id":` + q(a.ID))
	b.WriteString(`,"owner":` + addrJSON(a.Owner))
	b.WriteString(`,"category":` + q(a.Category))
	b.WriteString(`,"make":` + q(a.Make))
	b.WriteString(`,"model":` + q(a.Model))
	b.WriteString(`,"year":` + strconv.Itoa(a.Year))
	b.WriteString(`,"meterUnit":` + q(a.MeterUnit))
	b.WriteString(`,"initialMeter":` + i64(a.InitialMeter))
	b.WriteString(`,"identifierCommitment":` + q(a.Commitment))
	b.WriteString(`,"createdAt":` + i64(a.CreatedAt))
	b.WriteString(`,"createdHeight":` + i64(a.CreatedHeight))
	b.WriteString(`,"status":"active"`)
	b.WriteString(`,"owners":[`)
	for i, o := range a.Owners {
		if i > 0 {
			b.WriteByte(',')
		}
		b.WriteString(`{"owner":` + addrJSON(o.Owner) + `,"since":` + i64(o.Since) + `,"height":` + i64(o.Height) + `}`)
	}
	b.WriteString(`],"eventCount":` + strconv.Itoa(a.events.Size()))
	b.WriteString(`,"pendingTransfer":`)
	b.WriteString(pendingJSON(a))
	b.WriteByte('}')
	return b.String()
}

func pendingJSON(a *Asset) string {
	if a.Pending == nil {
		return "null"
	}
	p := a.Pending
	return `{"recipient":` + addrJSON(p.Recipient) + `,"proposedBy":` + addrJSON(p.ProposedBy) + `,"proposedAt":` + i64(p.ProposedAt) + `}`
}

func reviewState(e *Event) string {
	switch e.Type {
	case "service", "diagnostic", "correction":
		if e.AuthorRole == ownerRole {
			return "owner_authored"
		}
		if e.LatestReview == nil {
			return "pending"
		}
		return e.LatestReview.Decision
	}
	return "not_applicable"
}

func meterUnitOf(e *Event) string {
	v := assets.Get(e.AssetID)
	if v == nil {
		return "km"
	}
	return v.(*Asset).MeterUnit
}

func eventJSON(e *Event) string {
	subject := ""
	if e.Subject != "" {
		subject = e.Subject.String()
	}
	latest := ""
	if e.LatestReview != nil {
		latest = e.LatestReview.ID
	}
	var b strings.Builder
	b.WriteString(`{"assetId":` + q(e.AssetID))
	b.WriteString(`,"id":` + q(e.ID))
	b.WriteString(`,"seq":` + strconv.Itoa(e.Seq))
	b.WriteString(`,"type":` + q(e.Type))
	b.WriteString(`,"author":` + addrJSON(e.Author))
	b.WriteString(`,"authorRole":` + q(e.AuthorRole))
	b.WriteString(`,"recordedAt":` + i64(e.RecordedAt))
	b.WriteString(`,"recordedHeight":` + i64(e.RecordedHeight))
	b.WriteString(`,"occurredAt":` + i64(e.OccurredAt))
	b.WriteString(`,"meter":` + i64(e.Meter))
	b.WriteString(`,"meterUnit":` + q(meterUnitOf(e)))
	b.WriteString(`,"summary":` + q(e.Summary))
	b.WriteString(`,"evidenceHash":` + q(e.EvidenceHash))
	b.WriteString(`,"source":` + q(e.Source))
	b.WriteString(`,"serviceType":` + q(e.ServiceType))
	b.WriteString(`,"codes":` + fxproof.JSONStrings(e.Codes))
	b.WriteString(`,"decision":` + q(e.Decision))
	b.WriteString(`,"reason":` + q(e.Reason))
	b.WriteString(`,"refEventId":` + q(e.RefEventID))
	b.WriteString(`,"correctionType":` + q(e.CorrectionType))
	b.WriteString(`,"subject":` + q(subject))
	b.WriteString(`,"flags":` + fxproof.JSONStrings(e.Flags))
	b.WriteString(`,"reviewState":` + q(reviewState(e)))
	b.WriteString(`,"latestReviewId":` + q(latest))
	b.WriteString(`,"supersededBy":` + q(e.SupersededBy))
	b.WriteByte('}')
	return b.String()
}

func grantJSON(g *Grant) string {
	revokedBy := ""
	if g.RevokedBy != "" {
		revokedBy = g.RevokedBy.String()
	}
	return `{"technician":` + addrJSON(g.Technician) +
		`,"grantedBy":` + addrJSON(g.GrantedBy) +
		`,"grantedAt":` + i64(g.GrantedAt) +
		`,"revokedAt":` + i64(g.RevokedAt) +
		`,"revokedBy":` + q(revokedBy) +
		`,"revokeReason":` + q(g.RevokeReason) +
		`,"active":` + boolJSON(g.Active) + `}`
}

func page(total, offset int, items []string) string {
	return `{"total":` + strconv.Itoa(total) + `,"offset":` + strconv.Itoa(offset) + `,"items":[` + strings.Join(items, ",") + `]}`
}

func lookupAsset(id string) *Asset {
	v := assets.Get(id)
	if v == nil {
		return nil
	}
	return v.(*Asset)
}

// GetAsset returns the asset JSON, or null when it does not exist.
func GetAsset(id string) string {
	a := lookupAsset(id)
	if a == nil {
		return "null"
	}
	return assetJSON(a)
}

// ListAssets pages through all passports, newest first.
func ListAssets(offset, limit int) string {
	offset, limit = clampPage(offset, limit)
	items := []string{}
	assetOrder.ReverseIterateByOffset(offset, limit, func(_ string, v any) bool {
		items = append(items, assetJSON(lookupAsset(v.(string))))
		return false
	})
	return page(assetOrder.Size(), offset, items)
}

func listIndexed(idx *avl.Tree, key string, offset, limit int) string {
	offset, limit = clampPage(offset, limit)
	items := []string{}
	v := idx.Get(key)
	if v == nil {
		return page(0, offset, items)
	}
	sub := v.(*avl.Tree)
	sub.IterateByOffset(offset, limit, func(id string, _ any) bool {
		items = append(items, assetJSON(lookupAsset(id)))
		return false
	})
	return page(sub.Size(), offset, items)
}

// ListAssetsByOwner lists passports currently owned by owner.
func ListAssetsByOwner(owner string, offset, limit int) string {
	return listIndexed(byOwner, owner, offset, limit)
}

// ListAssetsByTechnician lists passports where technician holds an active grant.
func ListAssetsByTechnician(technician string, offset, limit int) string {
	return listIndexed(byTechnician, technician, offset, limit)
}

// ListIncomingTransfers lists passports with a pending transfer to recipient.
func ListIncomingTransfers(recipient string, offset, limit int) string {
	return listIndexed(byRecipient, recipient, offset, limit)
}

// ListEvents pages through an asset's history in recording order.
func ListEvents(assetID string, offset, limit int) string {
	offset, limit = clampPage(offset, limit)
	a := lookupAsset(assetID)
	items := []string{}
	if a == nil {
		return page(0, offset, items)
	}
	a.events.IterateByOffset(offset, limit, func(_ string, v any) bool {
		items = append(items, eventJSON(v.(*Event)))
		return false
	})
	return page(a.events.Size(), offset, items)
}

// GetEvent returns one event by id, or null.
func GetEvent(eventID string) string {
	v := eventIndex.Get(eventID)
	if v == nil {
		return "null"
	}
	return eventJSON(v.(*Event))
}

// GetPermissions returns the owner and the full grant history.
func GetPermissions(assetID string) string {
	a := lookupAsset(assetID)
	if a == nil {
		return "null"
	}
	items := make([]string, 0, len(a.Grants))
	for _, g := range a.Grants {
		items = append(items, grantJSON(g))
	}
	return `{"assetId":` + q(a.ID) + `,"owner":` + addrJSON(a.Owner) + `,"grants":[` + strings.Join(items, ",") + `]}`
}

// GetTransfer returns the pending transfer, or null.
func GetTransfer(assetID string) string {
	a := lookupAsset(assetID)
	if a == nil {
		return "null"
	}
	return pendingJSON(a)
}

// VerifyRecord checks that an event exists on the asset and whether a
// locally computed evidence digest equals the digest recorded on-chain.
// The file itself never leaves the verifier's device.
func VerifyRecord(assetID, eventID, evidenceHash string) string {
	found := false
	recorded := false
	matches := false
	state := ""
	flags := []string{}
	if v := eventIndex.Get(eventID); v != nil {
		e := v.(*Event)
		if e.AssetID == assetID {
			found = true
			recorded = e.EvidenceHash != ""
			h := strings.ToLower(strings.TrimSpace(evidenceHash))
			matches = recorded && h == e.EvidenceHash
			state = reviewState(e)
			flags = e.Flags
		}
	}
	return `{"found":` + boolJSON(found) +
		`,"assetId":` + q(assetID) +
		`,"eventId":` + q(eventID) +
		`,"evidenceRecorded":` + boolJSON(recorded) +
		`,"evidenceMatches":` + boolJSON(matches) +
		`,"reviewState":` + q(state) +
		`,"flags":` + fxproof.JSONStrings(flags) + `}`
}

// Stats returns real counts of stored passports and events.
func Stats() string {
	return `{"assets":` + strconv.Itoa(assets.Size()) + `,"events":` + strconv.Itoa(totalEvents) + `}`
}

// ---------------------------------------------------------------- Render

func fmtTime(ts int64) string {
	return time.Unix(ts, 0).UTC().Format("2006-01-02 15:04 UTC")
}

func shortAddr(a address) string {
	s := a.String()
	if len(s) < 14 {
		return s
	}
	return s[:8] + "…" + s[len(s)-4:]
}

func eventLine(e *Event) string {
	md := fxproof.EscapeMarkdown
	line := "| " + strconv.Itoa(e.Seq) + " | " + fmtTime(e.RecordedAt) + " | " + md(e.Type)
	detail := ""
	switch e.Type {
	case "service":
		detail = md(e.ServiceType) + ": " + md(e.Summary)
	case "diagnostic":
		detail = "codes: " + md(strings.Join(e.Codes, ", ")) + " (" + md(e.Source) + ")"
	case "review":
		detail = md(e.Decision) + " " + md(e.RefEventID)
	case "correction":
		detail = md(e.CorrectionType) + ": " + md(e.Summary)
	default:
		if e.Subject != "" {
			detail = shortAddr(e.Subject)
		}
	}
	return line + " | " + detail + " | " + i64(e.Meter) + " | " + md(reviewState(e)) + " | " + md(strings.Join(e.Flags, " ")) + " |\n"
}

// Render shows a public, read-only summary for gnoweb. Paths: "" lists the
// newest passports; "<asset id>" shows one passport.
func Render(path string) string {
	path = strings.TrimSpace(path)
	if path == "" {
		var b strings.Builder
		b.WriteString("# FIXTRACE equipment passports\n\n")
		b.WriteString("Append-only service and diagnostic history for vehicles and generators. ")
		b.WriteString("A record shows which wallet submitted what and when; it does not establish legal title, roadworthiness, true mileage or that work physically occurred.\n\n")
		b.WriteString("Passports: " + strconv.Itoa(assets.Size()) + " · Events: " + strconv.Itoa(totalEvents) + "\n\n")
		if assets.Size() == 0 {
			b.WriteString("No passports have been registered yet.\n")
			return b.String()
		}
		b.WriteString("| Passport | Category | Make / model | Year | Events |\n|---|---|---|---|---|\n")
		assetOrder.ReverseIterateByOffset(0, renderRecentAssets, func(_ string, v any) bool {
			a := lookupAsset(v.(string))
			b.WriteString("| " + a.ID + " | " + a.Category + " | " + fxproof.EscapeMarkdown(a.Make) + " " + fxproof.EscapeMarkdown(a.Model) + " | " + strconv.Itoa(a.Year) + " | " + strconv.Itoa(a.events.Size()) + " |\n")
			return false
		})
		return b.String()
	}
	if !fxproof.IsAssetID(path) {
		return "# Not found\n\nThat is not a FIXTRACE passport ID.\n"
	}
	a := lookupAsset(path)
	if a == nil {
		return "# Not found\n\nNo passport with this ID exists on this chain.\n"
	}
	var b strings.Builder
	b.WriteString("# Passport " + a.ID + "\n\n")
	b.WriteString("- Category: " + a.Category + "\n")
	b.WriteString("- Make / model: " + fxproof.EscapeMarkdown(a.Make) + " " + fxproof.EscapeMarkdown(a.Model) + " (" + strconv.Itoa(a.Year) + ")\n")
	b.WriteString("- Meter unit: " + a.MeterUnit + "\n")
	b.WriteString("- Owner wallet: " + a.Owner.String() + "\n")
	b.WriteString("- Registered: " + fmtTime(a.CreatedAt) + " (block " + i64(a.CreatedHeight) + ")\n")
	if a.Commitment != "" {
		b.WriteString("- Identifier commitment: `" + a.Commitment + "`\n")
	}
	if a.Pending != nil {
		b.WriteString("- Pending transfer to: " + a.Pending.Recipient.String() + "\n")
	}
	b.WriteString("\n## Recent events\n\n")
	b.WriteString("| # | Recorded | Type | Detail | Meter | Review | Flags |\n|---|---|---|---|---|---|---|\n")
	n := a.events.Size()
	start := n - renderRecentEvents
	if start < 0 {
		start = 0
	}
	a.events.IterateByOffset(start, renderRecentEvents, func(_ string, v any) bool {
		b.WriteString(eventLine(v.(*Event)))
		return false
	})
	b.WriteString("\nFlags are rule-based prompts for human review, not findings of fraud.\n")
	return b.String()
}
