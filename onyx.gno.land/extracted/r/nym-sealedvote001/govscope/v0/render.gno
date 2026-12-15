package govscope

import (
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/nt/markdown/sanitize/v0"
)

// Render renders bounded, sanitized markdown views for GovScope v0:
//   - ""               -> DAO overview & latest proposals (up to DefaultPageSize)
//   - "delegates"      -> registered vs verified delegates (up to DefaultPageSize)
//   - "proposal/<id>"  -> proposal detail, source verification status, and votes
func Render(path string) string {
	switch {
	case path == "":
		return renderHome()
	case path == "delegates":
		return renderDelegates()
	case strings.HasPrefix(path, "proposal/"):
		return renderProposal(strings.TrimPrefix(path, "proposal/"))
	default:
		return "# Not Found\n\nUnknown GovScope route.\n"
	}
}

func renderBasePath() string {
	idx := strings.Index(realmPkgPath, "/")
	if idx == -1 {
		return ""
	}
	return realmPkgPath[idx:]
}

func renderHome() string {
	info := GetDAOInfo()
	ownerStr := "(uninitialized)"
	if info.Owner.IsValid() {
		ownerStr = info.Owner.String()
	}

	var b strings.Builder
	b.WriteString("# ")
	if info.Initialized {
		b.WriteString(sanitize.InlineText(info.Config.Name))
	} else {
		b.WriteString("GovScope")
	}
	b.WriteString("\n\n- Domain: ")
	b.WriteString(sanitize.InlineCode(info.Domain))
	b.WriteString("\n- Status: ")
	if info.Initialized {
		b.WriteString("`initialized`")
	} else {
		b.WriteString("`(uninitialized)`")
	}
	b.WriteString("\n- Owner: ")
	b.WriteString(sanitize.InlineCode(ownerStr))
	b.WriteString("\n- Data Mode: ")
	if info.Initialized {
		b.WriteString(sanitize.InlineCode(info.Config.DataMode))
	} else {
		b.WriteString("`(uninitialized)`")
	}
	b.WriteString("\n- Voting Model: ")
	b.WriteString(sanitize.InlineCode(VotingPowerModeOneAddressOneVote))
	b.WriteString("\n- Current Height: ")
	b.WriteString(strconv.FormatInt(info.CurrentHeight, 10))
	b.WriteString("\n- Delegates: ")
	b.WriteString(strconv.Itoa(info.DelegateCount))
	b.WriteString(" registered / ")
	b.WriteString(strconv.Itoa(info.VerifiedDelegateCount))
	b.WriteString(" verified ([view](")
	b.WriteString(renderBasePath())
	b.WriteString(":delegates))")
	b.WriteString("\n- Total Proposals: ")
	b.WriteString(strconv.Itoa(info.ProposalCount))
	b.WriteString("\n\n## Proposals\n\n")

	if info.ProposalCount == 0 {
		b.WriteString("No proposals created yet.\n")
		return b.String()
	}

	offset := 0
	if info.ProposalCount > DefaultPageSize {
		offset = info.ProposalCount - DefaultPageSize
	}
	items := ListProposals(offset, DefaultPageSize)
	base := renderBasePath()

	for i := len(items) - 1; i >= 0; i-- {
		p := items[i]
		b.WriteString("- **[")
		b.WriteString(sanitize.InlineText(p.Code))
		b.WriteString(": ")
		b.WriteString(sanitize.InlineText(p.Title))
		b.WriteString("](")
		b.WriteString(base)
		b.WriteString(":proposal/")
		b.WriteString(p.ID)
		b.WriteString(")** — ")
		b.WriteString(sanitize.InlineCode(p.Status))
		b.WriteString(" | origin: ")
		b.WriteString(sanitize.InlineCode(p.Source.OriginKind))
		b.WriteString(" (")
		b.WriteString(sanitize.InlineCode(p.Source.VerificationStatus))
		b.WriteString(") | tally F/A/Ab: ")
		b.WriteString(strconv.FormatUint(p.ForWeight, 10))
		b.WriteByte('/')
		b.WriteString(strconv.FormatUint(p.AgainstWeight, 10))
		b.WriteByte('/')
		b.WriteString(strconv.FormatUint(p.AbstainWeight, 10))
		b.WriteByte('\n')
	}

	if info.ProposalCount > DefaultPageSize {
		b.WriteString("\nShowing latest ")
		b.WriteString(strconv.Itoa(DefaultPageSize))
		b.WriteString(" of ")
		b.WriteString(strconv.Itoa(info.ProposalCount))
		b.WriteString(" proposals.\n")
	}
	return b.String()
}

func renderDelegates() string {
	info := GetDAOInfo()
	var b strings.Builder
	b.WriteString("# Delegate Registry\n\n")
	b.WriteString("- Registered Delegates: ")
	b.WriteString(strconv.Itoa(info.DelegateCount))
	b.WriteString("\n- Verified Delegates: ")
	b.WriteString(strconv.Itoa(info.VerifiedDelegateCount))
	b.WriteString("\n- Voting Model: ")
	b.WriteString(sanitize.InlineCode(VotingPowerModeOneAddressOneVote))
	b.WriteString(" (registration does not grant voting power)\n- [Back to GovScope](")
	b.WriteString(renderBasePath())
	b.WriteString(")\n\n")

	if info.DelegateCount == 0 {
		b.WriteString("No registered delegates.\n")
		return b.String()
	}

	items := ListDelegates(0, DefaultPageSize)
	b.WriteString("| Handle | Address | Registration | Verification | Role | Evidence |\n")
	b.WriteString("| --- | --- | --- | --- | --- | --- |\n")
	for _, d := range items {
		b.WriteString("| ")
		b.WriteString(sanitize.TableCell(d.Handle))
		b.WriteString(" | ")
		b.WriteString(sanitize.InlineCode(d.Address.String()))
		b.WriteString(" | ")
		b.WriteString(sanitize.InlineCode(d.RegistrationStatus))
		b.WriteString(" | ")
		b.WriteString(sanitize.InlineCode(d.VerificationStatus))
		b.WriteString(" | ")
		b.WriteString(sanitize.TableCell(d.RoleTag))
		b.WriteString(" | ")
		b.WriteString(sanitize.TableCell(d.EvidenceRef))
		b.WriteString(" |\n")
	}

	if info.DelegateCount > DefaultPageSize {
		b.WriteString("\nShowing first ")
		b.WriteString(strconv.Itoa(DefaultPageSize))
		b.WriteString(" of ")
		b.WriteString(strconv.Itoa(info.DelegateCount))
		b.WriteString(" registered delegates.\n")
	}
	return b.String()
}

func renderProposal(proposalID string) string {
	p, ok := GetProposal(proposalID)
	if !ok {
		return "# Proposal Not Found\n\nNo proposal found for " + sanitize.InlineCode(proposalID) + ".\n"
	}

	var b strings.Builder
	b.WriteString("# ")
	b.WriteString(sanitize.InlineText(p.Code))
	b.WriteString(": ")
	b.WriteString(sanitize.InlineText(p.Title))
	b.WriteString("\n\n- [Back to GovScope](")
	b.WriteString(renderBasePath())
	b.WriteString(")\n- Proposal ID: ")
	b.WriteString(sanitize.InlineCode(p.ID))
	b.WriteString("\n- Category: ")
	b.WriteString(sanitize.InlineCode(p.Category))
	b.WriteString("\n- Status: ")
	b.WriteString(sanitize.InlineCode(p.Status))
	b.WriteString(" (current height: ")
	b.WriteString(strconv.FormatInt(runtime.ChainHeight(), 10))
	b.WriteString(", window: [")
	b.WriteString(strconv.FormatInt(p.StartHeight, 10))
	b.WriteString(", ")
	b.WriteString(strconv.FormatInt(p.EndHeight, 10))
	b.WriteString("))\n- Proposer: ")
	b.WriteString(sanitize.InlineCode(p.Proposer.String()))
	b.WriteString("\n- Voting Model: ")
	b.WriteString(sanitize.InlineCode(p.VotingPowerMode))
	if p.RequestedAmountLabel != "" {
		b.WriteString("\n- Informational Requested Label: ")
		b.WriteString(sanitize.InlineText(p.RequestedAmountLabel))
	}

	b.WriteString("\n\n## Origin & Verification\n\n- Origin Kind: ")
	b.WriteString(sanitize.InlineCode(p.Source.OriginKind))
	b.WriteString("\n- Verification Status: ")
	b.WriteString(sanitize.InlineCode(p.Source.VerificationStatus))
	if p.Source.OriginChain != "" {
		b.WriteString("\n- Origin Chain: ")
		b.WriteString(sanitize.InlineCode(p.Source.OriginChain))
	}
	if p.Source.OriginContract != "" {
		b.WriteString("\n- Origin Contract: ")
		b.WriteString(sanitize.InlineCode(p.Source.OriginContract))
	}
	if p.Source.ExternalProposalID != "" {
		b.WriteString("\n- External Proposal ID: ")
		b.WriteString(sanitize.InlineCode(p.Source.ExternalProposalID))
	}
	if safeURL := sanitize.URL(p.Source.ReferenceURL); safeURL != "" {
		b.WriteString("\n- Reference URL: [external link](")
		b.WriteString(safeURL)
		b.WriteByte(')')
	}
	if p.Source.VerifiedBy.IsValid() {
		b.WriteString("\n- Attested By: ")
		b.WriteString(sanitize.InlineCode(p.Source.VerifiedBy.String()))
		b.WriteString(" at height ")
		b.WriteString(strconv.FormatInt(p.Source.VerifiedAtHeight, 10))
	}
	if p.Source.VerificationNote != "" {
		b.WriteString("\n- Verification Note: ")
		b.WriteString(sanitize.InlineText(p.Source.VerificationNote))
	}

	b.WriteString("\n\n## Summary\n\n")
	b.WriteString(sanitize.Block(p.Summary))
	b.WriteString("\n\n## Proposal Body\n\n")
	b.WriteString(sanitize.Block(p.Body))

	b.WriteString("\n\n## Tally & Quorum\n\n- For: ")
	b.WriteString(strconv.FormatUint(p.ForWeight, 10))
	b.WriteString("\n- Against: ")
	b.WriteString(strconv.FormatUint(p.AgainstWeight, 10))
	b.WriteString("\n- Abstain: ")
	b.WriteString(strconv.FormatUint(p.AbstainWeight, 10))
	b.WriteString("\n- Total Participation: ")
	b.WriteString(strconv.FormatUint(p.TotalVotes, 10))
	b.WriteString(" / ")
	b.WriteString(strconv.FormatUint(p.QuorumThreshold, 10))
	b.WriteString(" (quorum met: ")
	b.WriteString(strconv.FormatBool(p.QuorumMet))
	b.WriteString(")\n- Finalized: ")
	b.WriteString(strconv.FormatBool(p.Finalized))

	votes := ListProposalVotes(p.ID, 0, DefaultPageSize)
	b.WriteString("\n\n## Recorded Votes\n\n")
	if len(votes) == 0 {
		b.WriteString("No votes cast yet.\n")
		return b.String()
	}
	b.WriteString("| Voter | Choice | Weight | Verified Delegate at Vote | Rationale |\n")
	b.WriteString("| --- | --- | --- | --- | --- |\n")
	for _, v := range votes {
		b.WriteString("| ")
		b.WriteString(sanitize.InlineCode(v.Voter.String()))
		b.WriteString(" | ")
		b.WriteString(sanitize.InlineCode(v.Choice))
		b.WriteString(" | ")
		b.WriteString(strconv.FormatUint(v.Weight, 10))
		b.WriteString(" | ")
		b.WriteString(strconv.FormatBool(v.IsVerifiedDelegateAtVote))
		b.WriteString(" | ")
		b.WriteString(sanitize.TableCell(v.Rationale))
		b.WriteString(" |\n")
	}
	return b.String()
}
