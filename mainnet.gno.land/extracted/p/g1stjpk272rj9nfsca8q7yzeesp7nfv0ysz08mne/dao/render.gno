package dao

import (
	"strconv"
	"strings"

	"gno.land/p/nt/ufmt/v0"
)

func (s *Station) Render(path string) string {
	if path == "json/proposals" {
		return s.renderProposalsJSON()
	}
	if strings.HasPrefix(path, "json/proposal/") {
		raw := strings.TrimPrefix(path, "json/proposal/")
		id, err := strconv.ParseUint(raw, 10, 64)
		if err != nil {
			return `{"error":"invalid proposal id"}`
		}
		p := s.GetProposal(id)
		if p == nil {
			return `{"error":"proposal not found"}`
		}
		return formatProposalJSON(p)
	}
	if path == "" {
		return s.renderDashboard()
	}
	return "404: unknown render path"
}

func (s *Station) renderDashboard() string {
	var sb strings.Builder
	sb.WriteString(ufmt.Sprintf("# %s — DAO Tooling Station\n\n", s.Config.Name))
	sb.WriteString(ufmt.Sprintf("| Voting Window | Timelock | Quorum | Pass Threshold |\n"))
	sb.WriteString("| :--- | :--- | :--- | :--- |\n")
	sb.WriteString(ufmt.Sprintf("| %d blocks | %d blocks | %d | %d bps |\n\n",
		s.Config.VotingPeriodBlocks, s.Config.TimelockBlocks, s.Config.Quorum, s.Config.PassThresholdBps))

	sb.WriteString("## Proposals\n\n")
	count := 0
	s.Proposals.Iterate("", "", func(key string, value any) bool {
		p := value.(*Proposal)
		count++
		sb.WriteString(ufmt.Sprintf("- **#%d — %s** (`%s`) | Yes: %d / No: %d / Abstain: %d | Room: `%s`\n",
			p.ID, p.Title, StatusLabel(p.Status), p.YesVotes, p.NoVotes, p.AbstainVotes, p.RoomRef))
		return false
	})
	if count == 0 {
		sb.WriteString("_No proposals yet._\n")
	}
	return sb.String()
}

func (s *Station) renderProposalsJSON() string {
	var sb strings.Builder
	sb.WriteString("[")
	first := true
	s.Proposals.Iterate("", "", func(key string, value any) bool {
		if !first {
			sb.WriteString(",")
		}
		first = false
		sb.WriteString(formatProposalJSON(value.(*Proposal)))
		return false
	})
	sb.WriteString("]")
	return sb.String()
}

func formatProposalJSON(p *Proposal) string {
	return ufmt.Sprintf(
		`{"id":%d,"title":%q,"description_cid":%q,"action_type":%q,"action_payload":%q,"room_ref":%q,"proposer":%q,"status":%q,"start_block":%d,"end_block":%d,"executable_at":%d,"yes_votes":%d,"no_votes":%d,"abstain_votes":%d,"exec_result":%q}`,
		p.ID, p.Title, p.DescriptionCID, p.ActionType, p.ActionPayload, p.RoomRef,
		p.Proposer.String(), StatusLabel(p.Status), p.StartBlock, p.EndBlock, p.ExecutableAt,
		p.YesVotes, p.NoVotes, p.AbstainVotes, p.ExecResult,
	)
}
