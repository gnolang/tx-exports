package idox_appraisal

import (
	"strings"

	"gno.land/p/nt/ufmt/v0"
)

func Render(path string) string {
	if path == "feed" {
		out := ""
		appraisals.Iterate("", "", func(_ string, val any) bool {
			p := val.(*PropertyAppraisal)
			out += ufmt.Sprintf("PROPERTY|%s|%s|%s|%d|%d\n",
				p.LocationID, p.Jurisdiction, p.Owner.String(), len(p.Records), p.TotalVerifiedSpend)
			return false
		})
		return out
	}
	if strings.HasPrefix(path, "property/") {
		loc := strings.TrimPrefix(path, "property/")
		return renderPropertyDetail(getAppraisal(loc))
	}
	return renderRegistryHome()
}

func renderRegistryHome() string {
	out := "# Idox v2 — Property Appraisal Registry\n\n"
	out += "_Immutable, location-bound construction, inspection & capital-improvement history. Records transfer with the property at closing or refinance._\n\n"
	if appraisals.Size() == 0 {
		return out + "_No properties registered yet._\n"
	}
	out += "| Location ID | Jurisdiction | Owner | Verified Spend | Records |\n"
	out += "| :--- | :--- | :--- | :--- | :--- |\n"
	appraisals.Iterate("", "", func(_ string, val any) bool {
		p := val.(*PropertyAppraisal)
		out += ufmt.Sprintf("| [%s](:property/%s) | `%s` | `%s` | %d ugnot | %d |\n",
			p.LocationID, p.LocationID, p.Jurisdiction, p.Owner.String(), p.TotalVerifiedSpend, len(p.Records))
		return false
	})
	return out
}

func renderPropertyDetail(p *PropertyAppraisal) string {
	out := ufmt.Sprintf("# Property Appraisal — `%s`\n\n", p.LocationID)
	out += ufmt.Sprintf("- **Jurisdiction:** `%s` | **Owner:** `%s`\n", p.Jurisdiction, p.Owner.String())
	out += ufmt.Sprintf("- **Parcel Digest:** `%s` | **Verified Capital Spend:** %d ugnot\n", p.ParcelHash, p.TotalVerifiedSpend)
	if p.X402Slug != "" {
		out += ufmt.Sprintf("- **Gated Appraisal Dossier (x402):** `/api/x402/%s`\n", p.X402Slug)
	}
	out += "\n## Verified Rehab & Inspection Ledger\n\n"
	if len(p.Records) == 0 {
		return out + "_No records appended yet._\n"
	}
	out += "| Block | Kind | Pool | Title | Contractor | Badge | Spend | Inspector | Proof |\n"
	out += "| :--- | :--- | :--- | :--- | :--- | :--- | :--- | :--- | :--- |\n"
	for _, r := range p.Records {
		insp := "-"
		if r.InspectorID != "" {
			insp = r.InspectorID
		}
		out += ufmt.Sprintf("| %d | `%s` | #%d | %s | `%s` | `%s` | %d | `%s` | `%s` |\n",
			r.BlockHeight, r.Kind, r.PoolID, r.Title, r.Contractor.String(), r.RequiredBadge, r.AmountUgnot, insp, r.ProofHash)
	}
	return out
}
