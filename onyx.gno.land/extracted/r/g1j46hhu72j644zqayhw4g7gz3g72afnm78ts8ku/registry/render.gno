package registry

import (
	"strconv"
	"strings"

	"gno.land/p/g1j46hhu72j644zqayhw4g7gz3g72afnm78ts8ku/blueprint"
)

// Render serves the gnoweb Markdown + SVG UI for RealmWorkbench Registry.
func Render(path string) string {
	clean := strings.Trim(path, "/")
	if clean == "" {
		return renderHome()
	}
	if strings.HasPrefix(clean, "blueprint/") {
		slug := strings.TrimPrefix(clean, "blueprint/")
		return renderBlueprintDetail(slug)
	}
	if strings.HasPrefix(clean, "receipt/") {
		idStr := strings.TrimPrefix(clean, "receipt/")
		id, err := strconv.Atoi(idStr)
		if err != nil {
			return "# Invalid Receipt ID\n\nExpected numeric receipt identifier."
		}
		return renderReceiptDetail(id)
	}
	return "# Route Not Found\n\nReturn to [Registry Home](/r/g1j46hhu72j644zqayhw4g7gz3g72afnm78ts8ku/registry)."
}

func renderHome() string {
	stats := ComputeStats()
	var sb strings.Builder

	sb.WriteString("# RealmWorkbench — On-Chain Blueprint & Verification Registry\n\n")
	sb.WriteString(blueprint.RenderStatsSVG(stats))
	sb.WriteString("\n\n")
	sb.WriteString("Curated Onyx-compatible (`onyx-1`) Gno blueprints and verified deployment receipts attested via **RealmWorkbench**.\n\n")
	sb.WriteString("Quick actions: ")
	sb.WriteString("[+ Register Blueprint](?help&__func=RegisterBlueprint) · ")
	sb.WriteString("[+ Record Deployment](?help&__func=RecordDeployment)\n\n")

	sb.WriteString("## Verified Blueprint Catalog (")
	sb.WriteString(strconv.Itoa(len(blueprintOrder)))
	sb.WriteString(")\n\n")
	sb.WriteString("| Blueprint | Category | Package Path | Uses | Detail |\n")
	sb.WriteString("| :--- | :--- | :--- | :---: | :--- |\n")

	for _, slug := range blueprintOrder {
		bp := blueprints[slug]
		sb.WriteString("| **")
		sb.WriteString(bp.Title)
		sb.WriteString("** (`")
		sb.WriteString(bp.Slug)
		sb.WriteString("`) | ")
		sb.WriteString(bp.Category)
		sb.WriteString(" | `")
		sb.WriteString(bp.PkgPath)
		sb.WriteString("` | ")
		sb.WriteString(strconv.Itoa(bp.UsageCount))
		sb.WriteString(" | [Inspect](:blueprint/")
		sb.WriteString(bp.Slug)
		sb.WriteString(") |\n")
	}

	sb.WriteString("\n## Recent Deployment Receipts (")
	sb.WriteString(strconv.Itoa(len(receipts)))
	sb.WriteString(")\n\n")

	if len(receipts) == 0 {
		sb.WriteString("_No deployments recorded yet. Deploy from RealmWorkbench Studio or call `RecordDeployment` to attest your realm._\n")
		return sb.String()
	}

	sb.WriteString("| ID | Realm Path | Blueprint | Verification | Height |\n")
	sb.WriteString("| :---: | :--- | :--- | :--- | :---: |\n")

	// Render newest receipts first, capped at 20 rows for crisp gnoweb rendering.
	limit := 0
	for i := len(receipts) - 1; i >= 0 && limit < 20; i-- {
		rc := receipts[i]
		limit++
		sb.WriteString("| [#")
		sb.WriteString(strconv.Itoa(rc.ID))
		sb.WriteString("](:receipt/")
		sb.WriteString(strconv.Itoa(rc.ID))
		sb.WriteString(") | `")
		sb.WriteString(rc.RealmPath)
		sb.WriteString("` | `")
		sb.WriteString(rc.Slug)
		sb.WriteString("` | ")
		sb.WriteString(blueprint.RenderStatusBadgeSVG(rc.Status, rc.TestsPassed, rc.TestsTotal))
		sb.WriteString(" | ")
		sb.WriteString(strconv.FormatInt(rc.BlockHeight, 10))
		sb.WriteString(" |\n")
	}

	return sb.String()
}

func renderBlueprintDetail(slug string) string {
	bp, ok := blueprints[slug]
	if !ok {
		return "# Blueprint Not Found\n\nNo blueprint found for slug `" + slug + "`."
	}

	var sb strings.Builder
	sb.WriteString("# Blueprint: ")
	sb.WriteString(bp.Title)
	sb.WriteString("\n\n")
	sb.WriteString("- **Slug:** `")
	sb.WriteString(bp.Slug)
	sb.WriteString("`\n")
	sb.WriteString("- **Category:** ")
	sb.WriteString(bp.Category)
	sb.WriteString("\n")
	sb.WriteString("- **Reference Package Path:** `")
	sb.WriteString(bp.PkgPath)
	sb.WriteString("`\n")
	sb.WriteString("- **Author:** `")
	sb.WriteString(bp.Author.String())
	sb.WriteString("`\n")
	sb.WriteString("- **Usage Count:** ")
	sb.WriteString(strconv.Itoa(bp.UsageCount))
	sb.WriteString("\n")
	sb.WriteString("- **Verification Ref:** `")
	sb.WriteString(bp.VerifiedRef)
	sb.WriteString("`\n\n")
	sb.WriteString("## Summary\n\n")
	sb.WriteString(bp.Summary)
	sb.WriteString("\n\n[Record Deployment Using This Blueprint](?help&__func=RecordDeployment) · [Back to Registry](/r/g1j46hhu72j644zqayhw4g7gz3g72afnm78ts8ku/registry)\n")
	return sb.String()
}

func renderReceiptDetail(id int) string {
	rc, ok := GetReceipt(id)
	if !ok {
		return "# Receipt Not Found\n\nReceipt #" + strconv.Itoa(id) + " does not exist."
	}

	var sb strings.Builder
	sb.WriteString("# Deployment Receipt #")
	sb.WriteString(strconv.Itoa(rc.ID))
	sb.WriteString("\n\n")
	sb.WriteString(blueprint.RenderStatusBadgeSVG(rc.Status, rc.TestsPassed, rc.TestsTotal))
	sb.WriteString("\n\n")
	sb.WriteString("- **Blueprint:** `")
	sb.WriteString(rc.Slug)
	sb.WriteString("`\n")
	sb.WriteString("- **Deployed Realm Path:** `")
	sb.WriteString(rc.RealmPath)
	sb.WriteString("`\n")
	sb.WriteString("- **Deployer:** `")
	sb.WriteString(rc.Deployer.String())
	sb.WriteString("`\n")
	sb.WriteString("- **Transaction Hash:** `")
	sb.WriteString(rc.TxHash)
	sb.WriteString("`\n")
	sb.WriteString("- **Block Height:** ")
	sb.WriteString(strconv.FormatInt(rc.BlockHeight, 10))
	sb.WriteString("\n\n")
	sb.WriteString("[Update Status](?help&__func=UpdateReceiptStatus) · [Back to Registry](/r/g1j46hhu72j644zqayhw4g7gz3g72afnm78ts8ku/registry)\n")
	return sb.String()
}
