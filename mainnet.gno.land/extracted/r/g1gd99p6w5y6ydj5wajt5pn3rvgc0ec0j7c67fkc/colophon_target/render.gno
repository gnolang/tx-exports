package colophon_target

import (
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/ufmt/v0"
)

func governorRoute(suffix string) string {
	rel := strings.TrimPrefix(authorizedGovernor, runtime.ChainDomain())
	if suffix == "" {
		return rel
	}
	return rel + ":" + suffix
}

// Render serves a publication-grade gnoweb ledger of live protocol parameters
// and their immutable cross-realm Colophon ratification receipts.
func Render(path string) string {
	var b strings.Builder
	b.WriteString("# Colophon Governed Target Realm\n\n")
	b.WriteString("> Independent protocol realm whose live parameters mutate **only** via Interrealm v2 `cross(cur)` calls from an executed Colophon living-specification Patch PR.\n\n")
	b.WriteString(ufmt.Sprintf(
		"- **Target Realm:** `%s`\n- **Authorized Governor:** [%s](%s)\n- **Chain Height:** `%d`\n- **Cross-Realm Receipts:** `%d`\n\n",
		targetPkgPath,
		authorizedGovernor,
		governorRoute(""),
		runtime.ChainHeight(),
		len(receipts),
	))

	b.WriteString("## Live Protocol Parameters\n\n")
	b.WriteString("| Parameter | Live Value | Safe Bounds | Last Ratifying Spec / PR | Updated Block |\n")
	b.WriteString("|---|---|---|---|---|\n")
	for _, k := range paramOrder {
		p := params.Get(k).(*GovernedParam)
		bounds := "free"
		if p.IsIntBounds {
			bounds = ufmt.Sprintf("[%d, %d]", p.MinVal, p.MaxVal)
		}
		prov := "Genesis seed"
		if p.LastPRID > 0 {
			prov = ufmt.Sprintf(
				"[Spec #%d (v%d)](%s) · [PR #%d](%s)",
				p.LastSpecID,
				p.LastSpecVersion,
				governorRoute("spec/"+strconv.FormatInt(p.LastSpecID, 10)),
				p.LastPRID,
				governorRoute("pr/"+strconv.FormatInt(p.LastPRID, 10)),
			)
		}
		b.WriteString(ufmt.Sprintf(
			"| `%s` | **`%s`** | `%s` | %s | `%d` |\n",
			sanitize.TableCell(p.Key),
			sanitize.TableCell(p.Value),
			bounds,
			prov,
			p.LastUpdatedHeight,
		))
	}

	b.WriteString("\n## Cross-Realm Execution Provenance Ledger\n\n")
	if len(receipts) == 0 {
		b.WriteString("_No cross-realm mutations executed yet. Ratify and execute an executable Patch PR in [Colophon](" + governorRoute("") + ") to observe atomic dual-realm state transition._\n")
		return b.String()
	}

	b.WriteString("| Receipt | Block | Parameter | Mutation | Spec Version | Ratifying PR | Governor Realm |\n")
	b.WriteString("|---|---|---|---|---|---|---|\n")
	for i := len(receipts) - 1; i >= 0; i-- {
		r := receipts[i]
		b.WriteString(ufmt.Sprintf(
			"| `#%d` | `%d` | `%s` | `%s` -> **`%s`** | [Spec #%d v%d](%s) | [PR #%d](%s) | `%s` |\n",
			r.ReceiptID,
			r.BlockHeight,
			sanitize.TableCell(r.ParamKey),
			sanitize.TableCell(r.OldVal),
			sanitize.TableCell(r.NewVal),
			r.SpecID,
			r.SpecVersion,
			governorRoute("spec/"+strconv.FormatInt(r.SpecID, 10)),
			r.PRID,
			governorRoute("pr/"+strconv.FormatInt(r.PRID, 10)),
			sanitize.TableCell(r.GovernorPkgPath),
		))
	}
	return b.String()
}
