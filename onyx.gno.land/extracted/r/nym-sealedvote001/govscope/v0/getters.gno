package govscope

import (
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
)

func clampPageBounds(offset, count int) (int, int, bool) {
	if offset < 0 || count <= 0 {
		return 0, 0, false
	}
	if count > MaxPageSize {
		count = MaxPageSize
	}
	return offset, count, true
}

// GetDAOInfo returns a read-only overview of realm configuration and O(1) counters.
func GetDAOInfo() DAOInfo {
	var ownerAddr address
	if owner != nil {
		ownerAddr = owner.Owner()
	}
	return DAOInfo{
		Domain:                realmPkgPath,
		Initialized:           initialized,
		Owner:                 ownerAddr,
		Config:                daoConfig,
		ProposalCount:         proposals.Size(),
		DelegateCount:         delegates.Size(),
		VerifiedDelegateCount: verifiedDelegateCount,
		CuratorCount:          curators.Size(),
		CurrentHeight:         runtime.ChainHeight(),
	}
}

// IsCurator reports whether addr is an owner-allowlisted verification curator.
func IsCurator(addr address) bool {
	if !addr.IsValid() {
		return false
	}
	return curators.Has(addr.String())
}

// ListCurators returns a bounded page of curator addresses.
func ListCurators(offset, count int) []address {
	off, lim, ok := clampPageBounds(offset, count)
	if !ok {
		return nil
	}
	out := make([]address, 0, lim)
	curators.IterateByOffset(off, lim, func(key string, _ any) bool {
		out = append(out, address(key))
		return false
	})
	return out
}

// GetProposal returns a defensive snapshot of proposalID if found.
func GetProposal(proposalID string) (ProposalSummary, bool) {
	raw := proposals.Get(proposalID)
	if raw == nil {
		return ProposalSummary{}, false
	}
	return raw.(*Proposal).snapshot(runtime.ChainHeight()), true
}

// GetProposalByCode returns a defensive snapshot of the proposal matching code (case-insensitive).
func GetProposalByCode(code string) (ProposalSummary, bool) {
	codeKey := strings.ToLower(strings.TrimSpace(code))
	if codeKey == "" {
		return ProposalSummary{}, false
	}
	rawID := proposalsByCode.Get(codeKey)
	if rawID == nil {
		return ProposalSummary{}, false
	}
	return GetProposal(rawID.(string))
}

// ListProposals returns a bounded page of proposals in creation order (oldest first).
func ListProposals(offset, count int) []ProposalSummary {
	off, lim, ok := clampPageBounds(offset, count)
	if !ok {
		return nil
	}
	height := runtime.ChainHeight()
	out := make([]ProposalSummary, 0, lim)
	proposals.IterateByOffset(off, lim, func(_ string, v any) bool {
		out = append(out, v.(*Proposal).snapshot(height))
		return false
	})
	return out
}

// ListProposalsReverse returns a bounded page of proposals in reverse creation order (newest first).
func ListProposalsReverse(offset, count int) []ProposalSummary {
	off, lim, ok := clampPageBounds(offset, count)
	if !ok {
		return nil
	}
	height := runtime.ChainHeight()
	out := make([]ProposalSummary, 0, lim)
	proposals.ReverseIterateByOffset(off, lim, func(_ string, v any) bool {
		out = append(out, v.(*Proposal).snapshot(height))
		return false
	})
	return out
}

// GetVote returns the immutable vote record for voter on proposalID if present.
func GetVote(proposalID string, voter address) (VoteRecord, bool) {
	if !voter.IsValid() {
		return VoteRecord{}, false
	}
	rawTree := votesByProposal.Get(proposalID)
	if rawTree == nil {
		return VoteRecord{}, false
	}
	rawVote := rawTree.(*avl.Tree).Get(voter.String())
	if rawVote == nil {
		return VoteRecord{}, false
	}
	return *(rawVote.(*VoteRecord)), true
}

// ListProposalVotes returns a bounded page of votes cast on proposalID.
func ListProposalVotes(proposalID string, offset, count int) []VoteRecord {
	off, lim, ok := clampPageBounds(offset, count)
	if !ok {
		return nil
	}
	rawTree := votesByProposal.Get(proposalID)
	if rawTree == nil {
		return nil
	}
	out := make([]VoteRecord, 0, lim)
	rawTree.(*avl.Tree).IterateByOffset(off, lim, func(_ string, v any) bool {
		out = append(out, *(v.(*VoteRecord)))
		return false
	})
	return out
}

// GetVoterHistory returns a bounded page of votes cast by voter across proposals.
func GetVoterHistory(voter address, offset, count int) []VoteRecord {
	if !voter.IsValid() {
		return nil
	}
	off, lim, ok := clampPageBounds(offset, count)
	if !ok {
		return nil
	}
	rawTree := voterHistory.Get(voter.String())
	if rawTree == nil {
		return nil
	}
	out := make([]VoteRecord, 0, lim)
	rawTree.(*avl.Tree).IterateByOffset(off, lim, func(_ string, v any) bool {
		out = append(out, *(v.(*VoteRecord)))
		return false
	})
	return out
}

// GetDelegate returns the DelegateProfile for addr if registered.
func GetDelegate(addr address) (DelegateProfile, bool) {
	if !addr.IsValid() {
		return DelegateProfile{}, false
	}
	raw := delegates.Get(addr.String())
	if raw == nil {
		return DelegateProfile{}, false
	}
	return *(raw.(*DelegateProfile)), true
}

// ListDelegates returns a bounded page of registered delegate profiles.
func ListDelegates(offset, count int) []DelegateProfile {
	off, lim, ok := clampPageBounds(offset, count)
	if !ok {
		return nil
	}
	out := make([]DelegateProfile, 0, lim)
	delegates.IterateByOffset(off, lim, func(_ string, v any) bool {
		out = append(out, *(v.(*DelegateProfile)))
		return false
	})
	return out
}

// Deterministic JSON query endpoints for vm/qeval consumers.
// Gno v1.8.1 stdlib does not provide encoding/json, so fields are serialized explicitly.

// GetDAOInfoJSON returns deterministic JSON for GetDAOInfo().
func GetDAOInfoJSON() string {
	info := GetDAOInfo()
	var b strings.Builder
	b.WriteByte('{')
	writeJSONFieldStr(&b, "domain", info.Domain, true)
	writeJSONFieldBool(&b, "initialized", info.Initialized, false)
	writeJSONFieldStr(&b, "owner", info.Owner.String(), false)
	writeJSONFieldStr(&b, "name", info.Config.Name, false)
	writeJSONFieldStr(&b, "dataMode", info.Config.DataMode, false)
	writeJSONFieldStr(&b, "votingPowerMode", info.Config.VotingPowerMode, false)
	writeJSONFieldUint(&b, "defaultQuorumVotes", info.Config.DefaultQuorumVotes, false)
	writeJSONFieldInt(&b, "minVotingBlocks", info.Config.MinVotingBlocks, false)
	writeJSONFieldInt(&b, "maxVotingBlocks", info.Config.MaxVotingBlocks, false)
	writeJSONFieldBool(&b, "allowOpenProposals", info.Config.AllowOpenProposals, false)
	writeJSONFieldInt(&b, "proposalCount", int64(info.ProposalCount), false)
	writeJSONFieldInt(&b, "delegateCount", int64(info.DelegateCount), false)
	writeJSONFieldInt(&b, "verifiedDelegateCount", int64(info.VerifiedDelegateCount), false)
	writeJSONFieldInt(&b, "curatorCount", int64(info.CuratorCount), false)
	writeJSONFieldInt(&b, "currentHeight", info.CurrentHeight, false)
	b.WriteByte('}')
	return b.String()
}

// GetProposalJSON returns deterministic JSON for proposalID, or "null" if missing.
func GetProposalJSON(proposalID string) string {
	p, ok := GetProposal(proposalID)
	if !ok {
		return "null"
	}
	var b strings.Builder
	writeProposalJSON(&b, p)
	return b.String()
}

// GetProposalByCodeJSON returns deterministic JSON for code (case-insensitive), or "null" if missing.
func GetProposalByCodeJSON(code string) string {
	p, ok := GetProposalByCode(code)
	if !ok {
		return "null"
	}
	var b strings.Builder
	writeProposalJSON(&b, p)
	return b.String()
}

// ListProposalsJSON returns a bounded deterministic JSON array of ProposalSummary items (oldest first).
func ListProposalsJSON(offset, count int) string {
	items := ListProposals(offset, count)
	var b strings.Builder
	b.WriteByte('[')
	for i, p := range items {
		if i > 0 {
			b.WriteByte(',')
		}
		writeProposalJSON(&b, p)
	}
	b.WriteByte(']')
	return b.String()
}

// ListProposalsReverseJSON returns a bounded deterministic JSON array of ProposalSummary items (newest first).
func ListProposalsReverseJSON(offset, count int) string {
	items := ListProposalsReverse(offset, count)
	var b strings.Builder
	b.WriteByte('[')
	for i, p := range items {
		if i > 0 {
			b.WriteByte(',')
		}
		writeProposalJSON(&b, p)
	}
	b.WriteByte(']')
	return b.String()
}

// GetVoteJSON returns deterministic JSON for voter on proposalID, or "null" if missing.
func GetVoteJSON(proposalID string, voter address) string {
	v, ok := GetVote(proposalID, voter)
	if !ok {
		return "null"
	}
	var b strings.Builder
	writeVoteJSON(&b, v)
	return b.String()
}

// ListProposalVotesJSON returns a bounded deterministic JSON array of VoteRecord items.
func ListProposalVotesJSON(proposalID string, offset, count int) string {
	items := ListProposalVotes(proposalID, offset, count)
	var b strings.Builder
	b.WriteByte('[')
	for i, v := range items {
		if i > 0 {
			b.WriteByte(',')
		}
		writeVoteJSON(&b, v)
	}
	b.WriteByte(']')
	return b.String()
}

// GetVoterHistoryJSON returns a bounded deterministic JSON array of VoteRecord items for voter.
func GetVoterHistoryJSON(voter address, offset, count int) string {
	items := GetVoterHistory(voter, offset, count)
	var b strings.Builder
	b.WriteByte('[')
	for i, v := range items {
		if i > 0 {
			b.WriteByte(',')
		}
		writeVoteJSON(&b, v)
	}
	b.WriteByte(']')
	return b.String()
}

// GetDelegateJSON returns deterministic JSON for delegate addr, or "null" if missing.
func GetDelegateJSON(addr address) string {
	d, ok := GetDelegate(addr)
	if !ok {
		return "null"
	}
	var b strings.Builder
	writeDelegateJSON(&b, d)
	return b.String()
}

// ListDelegatesJSON returns a bounded deterministic JSON array of DelegateProfile items.
func ListDelegatesJSON(offset, count int) string {
	items := ListDelegates(offset, count)
	var b strings.Builder
	b.WriteByte('[')
	for i, d := range items {
		if i > 0 {
			b.WriteByte(',')
		}
		writeDelegateJSON(&b, d)
	}
	b.WriteByte(']')
	return b.String()
}

// ListCuratorsJSON returns a bounded deterministic JSON array of curator addresses.
func ListCuratorsJSON(offset, count int) string {
	items := ListCurators(offset, count)
	var b strings.Builder
	b.WriteByte('[')
	for i, c := range items {
		if i > 0 {
			b.WriteByte(',')
		}
		writeJSONString(&b, c.String())
	}
	b.WriteByte(']')
	return b.String()
}

func writeProposalJSON(b *strings.Builder, p ProposalSummary) {
	b.WriteByte('{')
	writeJSONFieldUint(b, "seq", p.Seq, true)
	writeJSONFieldStr(b, "id", p.ID, false)
	writeJSONFieldStr(b, "code", p.Code, false)
	writeJSONFieldStr(b, "title", p.Title, false)
	writeJSONFieldStr(b, "category", p.Category, false)
	writeJSONFieldStr(b, "summary", p.Summary, false)
	writeJSONFieldStr(b, "body", p.Body, false)
	writeJSONFieldStr(b, "requestedAmountLabel", p.RequestedAmountLabel, false)
	writeJSONFieldStr(b, "proposer", p.Proposer.String(), false)
	writeJSONFieldInt(b, "createdAtHeight", p.CreatedAtHeight, false)
	writeJSONFieldInt(b, "startHeight", p.StartHeight, false)
	writeJSONFieldInt(b, "endHeight", p.EndHeight, false)
	writeJSONFieldUint(b, "quorumThreshold", p.QuorumThreshold, false)
	writeJSONFieldStr(b, "votingPowerMode", p.VotingPowerMode, false)
	writeJSONFieldUint(b, "forCount", p.ForCount, false)
	writeJSONFieldUint(b, "againstCount", p.AgainstCount, false)
	writeJSONFieldUint(b, "abstainCount", p.AbstainCount, false)
	writeJSONFieldUint(b, "forWeight", p.ForWeight, false)
	writeJSONFieldUint(b, "againstWeight", p.AgainstWeight, false)
	writeJSONFieldUint(b, "abstainWeight", p.AbstainWeight, false)
	writeJSONFieldUint(b, "totalVotes", p.TotalVotes, false)
	writeJSONFieldBool(b, "quorumMet", p.QuorumMet, false)
	writeJSONFieldBool(b, "finalized", p.Finalized, false)
	writeJSONFieldStr(b, "status", p.Status, false)
	writeJSONFieldInt(b, "finalizedAtHeight", p.FinalizedAtHeight, false)
	writeJSONFieldStr(b, "finalizedBy", p.FinalizedBy.String(), false)
	b.WriteString(",\"source\":{")
	writeJSONFieldStr(b, "originKind", p.Source.OriginKind, true)
	writeJSONFieldStr(b, "originChain", p.Source.OriginChain, false)
	writeJSONFieldStr(b, "originContract", p.Source.OriginContract, false)
	writeJSONFieldStr(b, "externalProposalId", p.Source.ExternalProposalID, false)
	writeJSONFieldStr(b, "referenceUrl", p.Source.ReferenceURL, false)
	writeJSONFieldStr(b, "verificationStatus", p.Source.VerificationStatus, false)
	writeJSONFieldStr(b, "verifiedBy", p.Source.VerifiedBy.String(), false)
	writeJSONFieldInt(b, "verifiedAtHeight", p.Source.VerifiedAtHeight, false)
	writeJSONFieldStr(b, "verificationNote", p.Source.VerificationNote, false)
	b.WriteByte('}')
	b.WriteByte('}')
}

func writeVoteJSON(b *strings.Builder, v VoteRecord) {
	b.WriteByte('{')
	writeJSONFieldStr(b, "proposalId", v.ProposalID, true)
	writeJSONFieldStr(b, "voter", v.Voter.String(), false)
	writeJSONFieldStr(b, "choice", v.Choice, false)
	writeJSONFieldUint(b, "weight", v.Weight, false)
	writeJSONFieldStr(b, "rationale", v.Rationale, false)
	writeJSONFieldInt(b, "castAtHeight", v.CastAtHeight, false)
	writeJSONFieldBool(b, "isVerifiedDelegateAtVote", v.IsVerifiedDelegateAtVote, false)
	b.WriteByte('}')
}

func writeDelegateJSON(b *strings.Builder, d DelegateProfile) {
	b.WriteByte('{')
	writeJSONFieldStr(b, "address", d.Address.String(), true)
	writeJSONFieldStr(b, "handle", d.Handle, false)
	writeJSONFieldStr(b, "roleTag", d.RoleTag, false)
	writeJSONFieldStr(b, "statement", d.Statement, false)
	writeJSONFieldStr(b, "evidenceRef", d.EvidenceRef, false)
	writeJSONFieldStr(b, "registrationStatus", d.RegistrationStatus, false)
	writeJSONFieldStr(b, "verificationStatus", d.VerificationStatus, false)
	writeJSONFieldInt(b, "registeredAtHeight", d.RegisteredAtHeight, false)
	writeJSONFieldInt(b, "updatedAtHeight", d.UpdatedAtHeight, false)
	writeJSONFieldStr(b, "verifiedBy", d.VerifiedBy.String(), false)
	writeJSONFieldInt(b, "verifiedAtHeight", d.VerifiedAtHeight, false)
	writeJSONFieldStr(b, "verificationNote", d.VerificationNote, false)
	b.WriteByte('}')
}

func writeJSONKey(b *strings.Builder, key string, first bool) {
	if !first {
		b.WriteByte(',')
	}
	writeJSONString(b, key)
	b.WriteByte(':')
}

func writeJSONFieldStr(b *strings.Builder, key, val string, first bool) {
	writeJSONKey(b, key, first)
	writeJSONString(b, val)
}

func writeJSONFieldUint(b *strings.Builder, key string, val uint64, first bool) {
	writeJSONKey(b, key, first)
	b.WriteString(strconv.FormatUint(val, 10))
}

func writeJSONFieldInt(b *strings.Builder, key string, val int64, first bool) {
	writeJSONKey(b, key, first)
	b.WriteString(strconv.FormatInt(val, 10))
}

func writeJSONFieldBool(b *strings.Builder, key string, val bool, first bool) {
	writeJSONKey(b, key, first)
	b.WriteString(strconv.FormatBool(val))
}

func writeJSONString(b *strings.Builder, s string) {
	const hexDigits = "0123456789abcdef"
	b.WriteByte('"')
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch c {
		case '"':
			b.WriteString(`\"`)
		case '\\':
			b.WriteString(`\\`)
		case '\b':
			b.WriteString(`\b`)
		case '\f':
			b.WriteString(`\f`)
		case '\n':
			b.WriteString(`\n`)
		case '\r':
			b.WriteString(`\r`)
		case '\t':
			b.WriteString(`\t`)
		case '<':
			b.WriteString(`\u003c`)
		case '>':
			b.WriteString(`\u003e`)
		case '&':
			b.WriteString(`\u0026`)
		default:
			if c < 0x20 || c == 0x7f {
				b.WriteString(`\u00`)
				b.WriteByte(hexDigits[c>>4])
				b.WriteByte(hexDigits[c&0x0f])
			} else {
				b.WriteByte(c)
			}
		}
	}
	b.WriteByte('"')
}
