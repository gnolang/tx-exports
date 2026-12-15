package govscope

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ownable/v0"
	"gno.land/p/nt/seqid/v0"
)

var (
	initialized           bool
	owner                 *ownable.Ownable
	daoConfig             DAOConfig
	realmPkgPath          string
	nextProposalSeq       seqid.ID
	proposals             avl.Tree // seqid.ID.String() -> *Proposal
	proposalsByCode       avl.Tree // lowercase canonical code -> seqid.ID.String()
	votesByProposal       avl.Tree // proposalID -> *avl.Tree (voterAddr -> *VoteRecord)
	voterHistory          avl.Tree // voterAddr -> *avl.Tree (proposalID -> *VoteRecord)
	delegates             avl.Tree // addr.String() -> *DelegateProfile
	curators              avl.Tree // addr.String() -> struct{}{}
	verifiedDelegateCount int
)

func init(cur realm) {
	if !cur.IsCurrent() {
		panic(ErrNotLiveRealm)
	}
	realmPkgPath = cur.PkgPath()

	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic(ErrNonUserDeployer)
	}
	deployer := prev.Address()
	if deployer != "" {
		if !deployer.IsValid() {
			panic(ErrInvalidAddress)
		}
		owner = ownable.NewWithAddress(deployer)
		daoConfig = defaultDAOConfig()
		initialized = true
	}
	// When OriginCaller is empty during gno test (*_test.gno) or imported
	// filetest initialization, initialized remains false and all mutating
	// entrypoints fail closed with ErrUninitialized.
}

func assertUserCaller(cur realm) address {
	if !cur.IsCurrent() {
		panic(ErrNotLiveRealm)
	}
	if !initialized || owner == nil {
		panic(ErrUninitialized)
	}
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic(ErrNonUserCaller)
	}
	caller := prev.Address()
	if !caller.IsValid() {
		panic(ErrInvalidAddress)
	}
	return caller
}

func assertOwner(cur realm) address {
	caller := assertUserCaller(cur)
	if !owner.OwnedBy(caller) {
		panic(ErrUnauthorized)
	}
	return caller
}

func isOwnerOrCurator(addr address) bool {
	if owner != nil && owner.OwnedBy(addr) {
		return true
	}
	return curators.Has(addr.String())
}

func assertOwnerOrCurator(cur realm) address {
	caller := assertUserCaller(cur)
	if !isOwnerOrCurator(caller) {
		panic(ErrUnauthorized)
	}
	return caller
}

// resolveVoteWeight implements the v0 One-Address-One-Vote rule.
// Keeping weight resolution behind an internal seam preserves schema compatibility
// with any future versioned realm (e.g., govscope/v1) without implying token
// or delegated voting power in v0.
func resolveVoteWeight(_ address, _ *Proposal) uint64 {
	return 1
}

// SetDAOConfig updates realm metadata and proposal creation policy (owner only).
// Existing proposals retain their snapshotted QuorumThreshold and VotingPowerMode.
func SetDAOConfig(
	cur realm,
	name string,
	dataMode string,
	defaultQuorumVotes uint64,
	minVotingBlocks int64,
	maxVotingBlocks int64,
	allowOpenProposals bool,
) {
	caller := assertOwner(cur)

	cleanName, ok := validateSingleLineText(name, MaxNameLen, true)
	if !ok {
		panic(ErrInvalidConfig)
	}
	if !isValidDataMode(dataMode) {
		panic(ErrInvalidConfig)
	}
	if defaultQuorumVotes == 0 || defaultQuorumVotes > MaxVotesPerProposal {
		panic(ErrInvalidConfig)
	}
	if minVotingBlocks < MinVotingBlocks || maxVotingBlocks < minVotingBlocks || maxVotingBlocks > MaxVotingBlocks {
		panic(ErrInvalidConfig)
	}

	daoConfig = DAOConfig{
		Name:               cleanName,
		DataMode:           dataMode,
		VotingPowerMode:    VotingPowerModeOneAddressOneVote,
		DefaultQuorumVotes: defaultQuorumVotes,
		MinVotingBlocks:    minVotingBlocks,
		MaxVotingBlocks:    maxVotingBlocks,
		AllowOpenProposals: allowOpenProposals,
	}

	chain.Emit(
		EventDAOConfigUpdated,
		"owner", caller.String(),
		"data_mode", dataMode,
		"default_quorum", strconv.FormatUint(defaultQuorumVotes, 10),
	)
}

// TransferOwnership transfers realm ownership to newOwner (owner only).
func TransferOwnership(cur realm, newOwner address) {
	_ = assertOwner(cur)
	if err := owner.TransferOwnership(0, cur, newOwner); err != nil {
		panic(err)
	}
}

// AddCurator grants source- and delegate-verification authority to curator (owner only).
func AddCurator(cur realm, curator address) {
	_ = assertOwner(cur)
	if !curator.IsValid() {
		panic(ErrInvalidAddress)
	}
	key := curator.String()
	if curators.Has(key) {
		panic(ErrCuratorExists)
	}
	if curators.Size() >= MaxCurators {
		panic(ErrMaxCuratorsReached)
	}
	curators.Set(key, struct{}{})
	chain.Emit(EventCuratorAdded, "curator", key)
}

// RemoveCurator revokes verification authority from curator (owner only).
func RemoveCurator(cur realm, curator address) {
	_ = assertOwner(cur)
	if !curator.IsValid() {
		panic(ErrInvalidAddress)
	}
	if _, removed := curators.Remove(curator.String()); !removed {
		panic(ErrCuratorNotFound)
	}
	chain.Emit(EventCuratorRemoved, "curator", curator.String())
}

// CreateProposal creates a new governance proposal bounded in content, window, and storage.
// All proposals begin unverified; external references are never marked verified at creation.
func CreateProposal(
	cur realm,
	code string,
	title string,
	category string,
	summary string,
	body string,
	requestedAmountLabel string,
	startHeight int64,
	endHeight int64,
	quorumThreshold uint64,
	originKind string,
	originChain string,
	originContract string,
	externalProposalID string,
	referenceURL string,
) string {
	caller := assertUserCaller(cur)
	if !daoConfig.AllowOpenProposals && !isOwnerOrCurator(caller) {
		panic(ErrUnauthorized)
	}
	if proposals.Size() >= MaxProposals {
		panic(ErrMaxProposalsReached)
	}

	cleanCode, ok := validateProposalCode(code)
	if !ok {
		panic(ErrInvalidProposal)
	}
	codeKey := strings.ToLower(cleanCode)
	if proposalsByCode.Has(codeKey) {
		panic(ErrDuplicateProposalCode)
	}
	cleanTitle, ok := validateSingleLineText(title, MaxTitleLen, true)
	if !ok {
		panic(ErrInvalidProposal)
	}
	if !isValidCategory(category) {
		panic(ErrInvalidProposal)
	}
	cleanSummary, ok := validateBoundedText(summary, MaxSummaryLen, true)
	if !ok {
		panic(ErrInvalidProposal)
	}
	cleanBody, ok := validateBoundedText(body, MaxBodyLen, true)
	if !ok {
		panic(ErrInvalidProposal)
	}
	cleanAmount, ok := validateSingleLineText(requestedAmountLabel, MaxRequestedLabelLen, false)
	if !ok {
		panic(ErrInvalidProposal)
	}
	if !isValidOriginKind(originKind) {
		panic(ErrInvalidProposal)
	}
	if daoConfig.DataMode == DataModeLiveGovernance && originKind == OriginDemoSeed {
		panic(ErrInvalidProposal)
	}
	cleanChain, ok := validateSingleLineText(originChain, MaxOriginChainLen, false)
	if !ok {
		panic(ErrInvalidProposal)
	}
	cleanContract, ok := validateSingleLineText(originContract, MaxOriginContractLen, false)
	if !ok {
		panic(ErrInvalidProposal)
	}
	cleanExternalID, ok := validateSingleLineText(externalProposalID, MaxExternalIDLen, false)
	if !ok {
		panic(ErrInvalidProposal)
	}
	cleanURL, ok := validateHTTPURL(referenceURL, MaxReferenceURLLen)
	if !ok {
		panic(ErrInvalidProposal)
	}

	if originKind == OriginExternalReference && cleanExternalID == "" {
		panic(ErrInvalidProposal)
	}
	if originKind == OriginRealmNative {
		cleanChain = "gno:" + runtime.ChainID()
	}

	nowHeight := runtime.ChainHeight()
	if startHeight < nowHeight || startHeight-nowHeight > MaxStartDelay {
		panic(ErrInvalidProposal)
	}
	if endHeight <= startHeight {
		panic(ErrInvalidProposal)
	}
	duration := endHeight - startHeight
	if duration < daoConfig.MinVotingBlocks || duration > daoConfig.MaxVotingBlocks {
		panic(ErrInvalidProposal)
	}

	effectiveQuorum := quorumThreshold
	if effectiveQuorum == 0 {
		effectiveQuorum = daoConfig.DefaultQuorumVotes
	}
	if effectiveQuorum == 0 || effectiveQuorum > MaxVotesPerProposal {
		panic(ErrInvalidProposal)
	}

	id := nextProposalSeq.Next()
	idStr := id.String()

	prop := &Proposal{
		id:                   id,
		Seq:                  uint64(id),
		ID:                   idStr,
		Code:                 cleanCode,
		Title:                cleanTitle,
		Category:             category,
		Summary:              cleanSummary,
		Body:                 cleanBody,
		RequestedAmountLabel: cleanAmount,
		Proposer:             caller,
		CreatedAtHeight:      nowHeight,
		StartHeight:          startHeight,
		EndHeight:            endHeight,
		QuorumThreshold:      effectiveQuorum,
		VotingPowerMode:      VotingPowerModeOneAddressOneVote,
		Source: SourceSpec{
			OriginKind:         originKind,
			OriginChain:        cleanChain,
			OriginContract:     cleanContract,
			ExternalProposalID: cleanExternalID,
			ReferenceURL:       cleanURL,
			VerificationStatus: VerifyStatusUnverified,
		},
	}

	proposals.Set(idStr, prop)
	proposalsByCode.Set(codeKey, idStr)
	votesByProposal.Set(idStr, avl.NewTree())

	chain.Emit(
		EventProposalCreated,
		"proposal_id", idStr,
		"code", cleanCode,
		"proposer", caller.String(),
		"origin_kind", originKind,
	)
	return idStr
}

// VerifyProposalSource marks an unfinalized external-reference proposal as curator-verified.
// Requires OriginExternalReference, non-empty OriginChain, non-empty ExternalProposalID,
// and either ReferenceURL or OriginContract.
func VerifyProposalSource(cur realm, proposalID string, note string) {
	verifier := assertOwnerOrCurator(cur)
	prop := mustGetProposal(proposalID)
	if prop.Finalized {
		panic(ErrProposalFinalized)
	}
	if prop.Source.OriginKind != OriginExternalReference ||
		prop.Source.OriginChain == "" ||
		prop.Source.ExternalProposalID == "" ||
		(prop.Source.ReferenceURL == "" && prop.Source.OriginContract == "") {
		panic(ErrSourceNotVerifiable)
	}
	cleanNote, ok := validateSingleLineText(note, MaxVerificationNoteLen, true)
	if !ok {
		panic(ErrInvalidVerificationMsg)
	}

	prop.Source.VerificationStatus = VerifyStatusVerified
	prop.Source.VerifiedBy = verifier
	prop.Source.VerifiedAtHeight = runtime.ChainHeight()
	prop.Source.VerificationNote = cleanNote

	chain.Emit(
		EventProposalSourceVerified,
		"proposal_id", prop.ID,
		"verifier", verifier.String(),
		"external_id", prop.Source.ExternalProposalID,
	)
}

// RevokeProposalSourceVerification revokes verification on an unfinalized external-reference proposal source.
func RevokeProposalSourceVerification(cur realm, proposalID string, note string) {
	verifier := assertOwnerOrCurator(cur)
	prop := mustGetProposal(proposalID)
	if prop.Finalized {
		panic(ErrProposalFinalized)
	}
	if prop.Source.OriginKind != OriginExternalReference {
		panic(ErrSourceNotVerifiable)
	}
	cleanNote, ok := validateSingleLineText(note, MaxVerificationNoteLen, true)
	if !ok {
		panic(ErrInvalidVerificationMsg)
	}

	prop.Source.VerificationStatus = VerifyStatusRevoked
	prop.Source.VerifiedBy = verifier
	prop.Source.VerifiedAtHeight = runtime.ChainHeight()
	prop.Source.VerificationNote = cleanNote

	chain.Emit(
		EventProposalSourceRevoked,
		"proposal_id", prop.ID,
		"verifier", verifier.String(),
	)
}

// CastVote records one ballot (weight = 1) and optional rationale from a direct EOA caller.
// Voting never promotes the caller to a registered or verified delegate.
func CastVote(cur realm, proposalID string, choice string, rationale string) {
	voter := assertUserCaller(cur)
	prop := mustGetProposal(proposalID)
	if prop.Finalized {
		panic(ErrProposalFinalized)
	}

	nowHeight := runtime.ChainHeight()
	if nowHeight < prop.StartHeight || nowHeight >= prop.EndHeight {
		panic(ErrVotingNotOpen)
	}
	if !isValidChoice(choice) {
		panic(ErrInvalidChoice)
	}
	cleanRationale, ok := validateBoundedText(rationale, MaxRationaleLen, false)
	if !ok {
		panic(ErrInvalidRationale)
	}

	voteTree := mustGetProposalVotesTree(prop.ID)
	voterKey := voter.String()
	if voteTree.Has(voterKey) {
		panic(ErrAlreadyVoted)
	}
	if voteTree.Size() >= MaxVotesPerProposal {
		panic(ErrMaxVotesReached)
	}

	weight := resolveVoteWeight(voter, prop)
	verifiedDelegate := isVerifiedDelegate(voter)

	rec := &VoteRecord{
		ProposalID:               prop.ID,
		Voter:                    voter,
		Choice:                   choice,
		Weight:                   weight,
		Rationale:                cleanRationale,
		CastAtHeight:             nowHeight,
		IsVerifiedDelegateAtVote: verifiedDelegate,
	}

	voteTree.Set(voterKey, rec)

	var historyTree *avl.Tree
	if raw := voterHistory.Get(voterKey); raw != nil {
		historyTree = raw.(*avl.Tree)
	} else {
		historyTree = avl.NewTree()
		voterHistory.Set(voterKey, historyTree)
	}
	historyTree.Set(prop.ID, rec)

	switch choice {
	case ChoiceFor:
		prop.ForCount++
		prop.ForWeight += weight
	case ChoiceAgainst:
		prop.AgainstCount++
		prop.AgainstWeight += weight
	case ChoiceAbstain:
		prop.AbstainCount++
		prop.AbstainWeight += weight
	}

	chain.Emit(
		EventVoteCast,
		"proposal_id", prop.ID,
		"voter", voterKey,
		"choice", choice,
		"weight", strconv.FormatUint(weight, 10),
	)
}

// FinalizeProposal locks the outcome of proposalID once runtime.ChainHeight() >= EndHeight.
func FinalizeProposal(cur realm, proposalID string) ProposalSummary {
	caller := assertUserCaller(cur)
	prop := mustGetProposal(proposalID)
	if prop.Finalized {
		panic(ErrProposalFinalized)
	}
	nowHeight := runtime.ChainHeight()
	if nowHeight < prop.EndHeight {
		panic(ErrVotingStillOpen)
	}

	prop.Finalized = true
	prop.OutcomeStatus = computeOutcome(prop)
	prop.FinalizedAtHeight = nowHeight
	prop.FinalizedBy = caller

	chain.Emit(
		EventProposalFinalized,
		"proposal_id", prop.ID,
		"status", prop.OutcomeStatus,
		"for_weight", strconv.FormatUint(prop.ForWeight, 10),
		"against_weight", strconv.FormatUint(prop.AgainstWeight, 10),
		"abstain_weight", strconv.FormatUint(prop.AbstainWeight, 10),
	)
	return prop.snapshot(nowHeight)
}

// RegisterDelegate registers or updates self-declared delegate metadata for the caller.
// Any profile update resets VerificationStatus to "unverified" until re-verified.
func RegisterDelegate(
	cur realm,
	handle string,
	roleTag string,
	statement string,
	evidenceRef string,
) {
	caller := assertUserCaller(cur)

	cleanHandle, ok := validateSingleLineText(handle, MaxHandleLen, true)
	if !ok {
		panic(ErrInvalidDelegate)
	}
	cleanRole, ok := validateSingleLineText(roleTag, MaxRoleTagLen, false)
	if !ok {
		panic(ErrInvalidDelegate)
	}
	cleanStmt, ok := validateBoundedText(statement, MaxStatementLen, false)
	if !ok {
		panic(ErrInvalidDelegate)
	}
	cleanEvidence, ok := validateSingleLineText(evidenceRef, MaxEvidenceRefLen, false)
	if !ok {
		panic(ErrInvalidDelegate)
	}

	key := caller.String()
	nowHeight := runtime.ChainHeight()

	if raw := delegates.Get(key); raw != nil {
		existing := raw.(*DelegateProfile)
		if existing.VerificationStatus == VerifyStatusVerified {
			verifiedDelegateCount--
		}
		existing.Handle = cleanHandle
		existing.RoleTag = cleanRole
		existing.Statement = cleanStmt
		existing.EvidenceRef = cleanEvidence
		existing.RegistrationStatus = DelegateStatusRegistered
		existing.VerificationStatus = VerifyStatusUnverified
		existing.UpdatedAtHeight = nowHeight
		existing.VerifiedBy = ""
		existing.VerifiedAtHeight = 0
		existing.VerificationNote = ""
	} else {
		if delegates.Size() >= MaxDelegates {
			panic(ErrMaxDelegatesReached)
		}
		delegates.Set(key, &DelegateProfile{
			Address:            caller,
			Handle:             cleanHandle,
			RoleTag:            cleanRole,
			Statement:          cleanStmt,
			EvidenceRef:        cleanEvidence,
			RegistrationStatus: DelegateStatusRegistered,
			VerificationStatus: VerifyStatusUnverified,
			RegisteredAtHeight: nowHeight,
			UpdatedAtHeight:    nowHeight,
		})
	}

	chain.Emit(
		EventDelegateRegistered,
		"delegate", key,
		"handle", cleanHandle,
	)
}

// VerifyDelegate marks a registered delegate profile with non-empty EvidenceRef as verified (owner/curator only).
func VerifyDelegate(cur realm, delegateAddr address, note string) {
	verifier := assertOwnerOrCurator(cur)
	if !delegateAddr.IsValid() {
		panic(ErrInvalidAddress)
	}
	raw := delegates.Get(delegateAddr.String())
	if raw == nil {
		panic(ErrDelegateNotFound)
	}
	prof := raw.(*DelegateProfile)
	if prof.EvidenceRef == "" {
		panic(ErrMissingEvidence)
	}
	cleanNote, ok := validateSingleLineText(note, MaxVerificationNoteLen, true)
	if !ok {
		panic(ErrInvalidVerificationMsg)
	}

	if prof.VerificationStatus != VerifyStatusVerified {
		verifiedDelegateCount++
	}
	prof.VerificationStatus = VerifyStatusVerified
	prof.VerifiedBy = verifier
	prof.VerifiedAtHeight = runtime.ChainHeight()
	prof.VerificationNote = cleanNote

	chain.Emit(
		EventDelegateVerified,
		"delegate", delegateAddr.String(),
		"verifier", verifier.String(),
	)
}

// RevokeDelegateVerification revokes a delegate's verified status (owner/curator only).
func RevokeDelegateVerification(cur realm, delegateAddr address, note string) {
	verifier := assertOwnerOrCurator(cur)
	if !delegateAddr.IsValid() {
		panic(ErrInvalidAddress)
	}
	raw := delegates.Get(delegateAddr.String())
	if raw == nil {
		panic(ErrDelegateNotFound)
	}
	cleanNote, ok := validateSingleLineText(note, MaxVerificationNoteLen, true)
	if !ok {
		panic(ErrInvalidVerificationMsg)
	}

	prof := raw.(*DelegateProfile)
	if prof.VerificationStatus == VerifyStatusVerified {
		verifiedDelegateCount--
	}
	prof.VerificationStatus = VerifyStatusRevoked
	prof.VerifiedBy = verifier
	prof.VerifiedAtHeight = runtime.ChainHeight()
	prof.VerificationNote = cleanNote

	chain.Emit(
		EventDelegateVerificationRevok,
		"delegate", delegateAddr.String(),
		"verifier", verifier.String(),
	)
}

func mustGetProposal(proposalID string) *Proposal {
	raw := proposals.Get(proposalID)
	if raw == nil {
		panic(ErrProposalNotFound)
	}
	return raw.(*Proposal)
}

func mustGetProposalVotesTree(proposalID string) *avl.Tree {
	raw := votesByProposal.Get(proposalID)
	if raw == nil {
		panic(ErrProposalNotFound)
	}
	return raw.(*avl.Tree)
}

func isVerifiedDelegate(addr address) bool {
	if !addr.IsValid() {
		return false
	}
	raw := delegates.Get(addr.String())
	if raw == nil {
		return false
	}
	return raw.(*DelegateProfile).VerificationStatus == VerifyStatusVerified
}
