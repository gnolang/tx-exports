package registry

import (
	"strconv"
	"strings"
)

// Render: "" lists attestations; "scan/<pkgpath>" shows one.
func Render(path string) string {
	if strings.HasPrefix(path, "scan/") {
		return renderOne(strings.TrimPrefix(path, "scan/"))
	}
	var b strings.Builder
	b.WriteString("# Tapster Registry\n\n")
	b.WriteString("Scan attestations for Gno tokens. `IsVerified(pkgPath)` and `Score(pkgPath)` can be imported by any realm.\n\n")
	b.WriteString("Scanner: `" + scanner.String() + "` · rules: deterministic (`gno.land/p/g1dcvhx38d80v5zjhhtlx55exnevm4x7ltycgwzj/tapster/score`).\n\n")
	if attestations.Size() == 0 {
		b.WriteString("_No attestation yet._\n")
	} else {
		b.WriteString("| Package | Score | Label | Status |\n|---|---|---|---|\n")
		attestations.Iterate("", "", func(k string, v any) bool {
			a := v.(*Attestation)
			st := "active"
			if a.Revoked {
				st = "revoked"
			}
			b.WriteString("| [" + k + "](" + link("scan/"+k) + ") | " + strconv.Itoa(a.Score) + " | " + badge(a.Label) + " | " + st + " |\n")
			return false
		})
	}
	if queue.Size() > 0 {
		b.WriteString("\n## Waiting for scan\n\n")
		queue.Iterate("", "", func(k string, _ any) bool {
			b.WriteString("- `" + k + "`\n")
			return false
		})
	}
	b.WriteString("\n_A score is not investment advice._\n")
	return b.String()
}

func link(p string) string {
	return strings.TrimPrefix(realmPath, "gno.land") + ":" + p
}

func badge(label string) string {
	switch label {
	case "VERIFIED":
		return "✅ ✓ Tapster Verified"
	case "BASIC":
		return "🟡 Đạt cơ bản"
	case "HONEYPOT":
		return "⛔ HONEYPOT"
	}
	return "⚪ unrated"
}

func renderOne(pkg string) string {
	a, ok := Get(pkg)
	if !ok {
		return "# Not scanned\n\n`" + pkg + "` has no attestation. Submit it with `SubmitForScan`.\n"
	}
	st := "active"
	if a.Revoked {
		st = "revoked (code changed or re-scan needed)"
	}
	return "# " + pkg + "\n\n" + badge(a.Label) + " — **" + strconv.Itoa(a.Score) + "/100**\n\n" +
		"| | |\n|---|---|\n" +
		"| Code hash | `" + a.CodeHash + "` |\n" +
		"| Rules | " + a.RuleVersion + " |\n" +
		"| Findings | " + a.Findings + " |\n" +
		"| Height | " + strconv.FormatInt(a.Height, 10) + " |\n" +
		"| Status | " + st + " |\n"
}
