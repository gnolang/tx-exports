package sentinelaudit_v2

import (
"strconv"
"strings"
)

func Render(path string) string {
var b strings.Builder
b.WriteString("# SentinelAudit\n\n")
b.WriteString("Commit-reveal vulnerability commitments, escrowed bounties, and resolved security attestations for Gno realms.\n\n")

total := len(findings)
resolved := 0
for _, f := range findings {
if f.Status == StatusResolved {
resolved++
}
}

b.WriteString("- Total commitments: " + strconv.Itoa(total) + "\n")
b.WriteString("- Resolved attestations: " + strconv.Itoa(resolved) + "\n")
b.WriteString("- Active escrowed bounty: `" + strconv.FormatInt(totalEscrow, 10) + "ugnot`\n")
b.WriteString("- Total paid out: `" + strconv.FormatInt(totalPaidOut, 10) + "ugnot`\n\n")

if strings.HasPrefix(path, "finding/") {
idStr := strings.TrimPrefix(path, "finding/")
idNum, err := strconv.ParseUint(idStr, 10, 64)
if err != nil {
b.WriteString("Invalid finding ID.\n")
return b.String()
}
found := findByID(idNum)
if found == nil {
b.WriteString("Finding not found.\n")
return b.String()
}
b.WriteString("## Finding #" + strconv.FormatUint(found.ID, 10) + "\n\n")
b.WriteString("- Target: `" + found.TargetPkg + "`\n")
b.WriteString("- Severity: `" + found.Severity + "`\n")
b.WriteString("- Status: `" + found.Status + "`\n")
b.WriteString("- Escrowed Bounty: `" + strconv.FormatInt(found.Escrow, 10) + "ugnot`\n")
b.WriteString("- Reporter: `" + found.Reporter.String() + "`\n")
b.WriteString("- Commitment: `" + found.CommitHex + "`\n")
b.WriteString("- Summary: " + found.Summary + "\n")
if found.Status == StatusResolved {
b.WriteString("- Verified Disclosure: " + found.Disclosure + "\n")
}
return b.String()
}

b.WriteString("## Recent Commitments\n\n")
if total == 0 {
b.WriteString("No commitments recorded yet.\n")
return b.String()
}

for _, f := range findings {
b.WriteString("- **#" + strconv.FormatUint(f.ID, 10) + "** [`" + f.Severity + "` / `" + f.Status + "` / `" + strconv.FormatInt(f.Escrow, 10) + "ugnot`] `" + f.TargetPkg + "` — " + f.Summary + "\n")
}
return b.String()
}
