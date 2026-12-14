package veil

import (
	"encoding/base64"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/ufmt/v0"
)

// Render serves a complete zero-server gnoweb interface:
//
//	""         Protocol overview, live ZK proof metrics, proposals & registered verifiers
//	"p/<id>"   Proposal detail with on-chain SVG tally bar chart & CastAnonymousVote form
func Render(path string) string {
	now := time.Now().Unix()
	switch {
	case path == "":
		return renderHome(now)
	case strings.HasPrefix(path, "p/"):
		idStr := strings.TrimPrefix(path, "p/")
		id, err := strconv.ParseUint(idStr, 10, 64)
		if err != nil {
			return "# Proposal Not Found\n\nInvalid proposal ID.\n"
		}
		return renderProposal(id, now)
	default:
		return "# Not Found\n\nReturn to [Veil Home](:).\n"
	}
}

func renderHome(now int64) string {
	var b strings.Builder
	b.WriteString("# Veil — Native Groth16 ZK-SNARK Governance on Gno.land\n\n")
	b.WriteString("**Anonymous GovDAO voting & universal Groth16 verifier registry powered by Gno.land v1.8.1 native `crypto/bn254` pairings.**\n\n")
	if appURL != "" {
		b.WriteString(ufmt.Sprintf("Live Browser WASM ZK Prover & Codegen: [%s](%s)\n\n", appURL, appURL))
	}

	b.WriteString("## Protocol Metrics (Verified BN254 Pairings)\n\n")
	b.WriteString("| Metric | Value |\n|---|---|\n")
	b.WriteString(ufmt.Sprintf("| Anonymous Proposals | **%d** |\n", totalProposals))
	b.WriteString(ufmt.Sprintf("| Groth16 Votes Verified On-Chain | **%d** |\n", totalVotesVerified))
	b.WriteString(ufmt.Sprintf("| Registered Developer Verifiers | **%d** |\n", totalVerifiers))
	b.WriteString(ufmt.Sprintf("| Custom Developer Proofs Verified | **%d** |\n\n", totalCustomVerified))

	b.WriteString("## Active & Historical Proposals\n\n")
	if proposals.Size() == 0 {
		b.WriteString("_No anonymous proposals created yet._\n\n")
	} else {
		b.WriteString("| ID | Title | Status | Yes / No / Abstain | Eligible | Link |\n")
		b.WriteString("|---|---|---|---|---|---|\n")
		proposals.ReverseIterate("", "", func(_ string, v any) bool {
			p := v.(*Proposal)
			st := "OPEN"
			if now > p.DeadlineAt {
				st = "CLOSED"
			}
			b.WriteString(ufmt.Sprintf("| #%d | %s | `%s` | **%d** / %d / %d | %d | [Inspect](:p/%d) |\n",
				p.ID, p.Title, st, p.YesVotes, p.NoVotes, p.AbstainVotes, p.VoterCount, p.ID))
			return false
		})
		b.WriteString("\n")
	}

	b.WriteString("## Universal Groth16 Verifier Registry\n\n")
	if verifiers.Size() == 0 {
		b.WriteString("_Built-in `anonymous_vote` (4 public signals, depth-8 Poseidon Merkle tree) active. Developers can register custom Circom verifying keys via `RegisterVerifier`._\n\n")
	} else {
		b.WriteString("| Slug | Public Signals | Proofs Verified | Description |\n|---|---|---|---|\n")
		verifiers.Iterate("", "", func(_ string, v any) bool {
			rv := v.(*RegisteredVerifier)
			b.WriteString(ufmt.Sprintf("| `%s` | %d | %d | %s |\n", rv.Slug, rv.NumPublic, rv.VerifiedCount, rv.Description))
			return false
		})
		b.WriteString("\n")
	}

	b.WriteString("## Create Anonymous Proposal\n\n")
	b.WriteString("<gno-form exec=\"CreateProposal\">\n")
	b.WriteString("  <gno-input name=\"title\" placeholder=\"Proposal title\" />\n")
	b.WriteString("  <gno-input name=\"description\" placeholder=\"Proposal summary\" />\n")
	b.WriteString("  <gno-input name=\"merkleRoot\" placeholder=\"Poseidon Merkle Root (decimal BN254 scalar)\" />\n")
	b.WriteString("  <gno-input name=\"voterCount\" placeholder=\"Eligible voters (1..256)\" />\n")
	b.WriteString("  <gno-input name=\"durationSec\" placeholder=\"Duration in seconds (e.g. 604800)\" />\n")
	b.WriteString("</gno-form>\n")
	return b.String()
}

func renderProposal(id uint64, now int64) string {
	p := getProposal(id)
	if p == nil {
		return ufmt.Sprintf("# Proposal #%d Not Found\n\n[← Back to Veil Home](:)\n", id)
	}
	st := "OPEN"
	if now > p.DeadlineAt {
		st = "CLOSED"
	}

	var b strings.Builder
	b.WriteString(ufmt.Sprintf("# Proposal #%d — %s\n\n", p.ID, p.Title))
	b.WriteString("[← Back to Veil Home](:)\n\n")
	b.WriteString(p.Description + "\n\n")
	b.WriteString(ufmt.Sprintf("![Live Anonymous Tally](%s)\n\n", renderTallySVGDataURI(p.YesVotes, p.NoVotes, p.AbstainVotes)))

	b.WriteString("## Cryptographic Parameters\n\n")
	b.WriteString("| Field | Value |\n|---|---|\n")
	b.WriteString(ufmt.Sprintf("| Status | **`%s`** |\n", st))
	b.WriteString(ufmt.Sprintf("| Poseidon Merkle Root | `%s` |\n", p.MerkleRoot))
	b.WriteString(ufmt.Sprintf("| Eligible Voters | %d (Depth-8 Tree) |\n", p.VoterCount))
	b.WriteString(ufmt.Sprintf("| Tally (Yes / No / Abstain) | **%d** / **%d** / **%d** |\n\n", p.YesVotes, p.NoVotes, p.AbstainVotes))

	if len(p.Receipts) > 0 {
		b.WriteString("## Verified Anonymous Ballots (Zero Identity Leak)\n\n")
		b.WriteString("| # | Spent Nullifier Hash | Choice | Verified At |\n|---|---|---|---|\n")
		for i, r := range p.Receipts {
			b.WriteString(ufmt.Sprintf("| %d | `%s` | **%s** | %d |\n", i+1, r.NullifierPrefix, choiceName(r.Choice), r.VerifiedAt))
		}
		b.WriteString("\n")
	}

	if st == "OPEN" {
		b.WriteString("## Submit Real Groth16 ZK Ballot\n\n")
		b.WriteString("<gno-form exec=\"CastAnonymousVote\">\n")
		b.WriteString(ufmt.Sprintf("  <gno-input name=\"proposalID\" value=\"%d\" />\n", p.ID))
		b.WriteString("  <gno-input name=\"proofHex\" placeholder=\"512-char EIP-196/197 Groth16 proof hex\" />\n")
		b.WriteString("  <gno-input name=\"nullifier\" placeholder=\"Poseidon nullifier scalar\" />\n")
		b.WriteString("  <gno-input name=\"voteChoice\" placeholder=\"0=No, 1=Yes, 2=Abstain\" />\n")
		b.WriteString("</gno-form>\n")
	}
	return b.String()
}

func renderTallySVGDataURI(yes, no, abstain uint64) string {
	total := yes + no + abstain
	var yW, nW, aW uint64
	if total > 0 {
		yW = (yes * 420) / total
		nW = (no * 420) / total
		aW = (abstain * 420) / total
	}
	svg := `<svg xmlns="http://www.w3.org/2000/svg" width="520" height="120" viewBox="0 0 520 120">` +
		`<rect width="520" height="120" rx="14" fill="#0b1120" stroke="#1e293b"/>` +
		`<text x="20" y="30" fill="#f8fafc" font-family="monospace" font-size="13" font-weight="700">GROTH16 BN254 VERIFIED TALLY (` + strconv.FormatUint(total, 10) + ` votes)</text>` +
		`<rect x="20" y="48" width="420" height="22" rx="6" fill="#1e293b"/>` +
		`<rect x="20" y="48" width="` + strconv.FormatUint(yW, 10) + `" height="22" rx="6" fill="#10b981"/>` +
		`<rect x="` + strconv.FormatUint(20+yW, 10) + `" y="48" width="` + strconv.FormatUint(nW, 10) + `" height="22" fill="#ef4444"/>` +
		`<rect x="` + strconv.FormatUint(20+yW+nW, 10) + `" y="48" width="` + strconv.FormatUint(aW, 10) + `" height="22" fill="#94a3b8"/>` +
		`<text x="20" y="96" fill="#34d399" font-family="monospace" font-size="12">YES: ` + strconv.FormatUint(yes, 10) + `</text>` +
		`<text x="150" y="96" fill="#f87171" font-family="monospace" font-size="12">NO: ` + strconv.FormatUint(no, 10) + `</text>` +
		`<text x="270" y="96" fill="#cbd5e1" font-family="monospace" font-size="12">ABSTAIN: ` + strconv.FormatUint(abstain, 10) + `</text>` +
		`</svg>`
	return "data:image/svg+xml;base64," + base64.StdEncoding.EncodeToString([]byte(svg))
}
