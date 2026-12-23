package dao_station_v2

import (
	"chain"
	"chain/runtime"
	"strconv"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/seqid/v0"
)

type AuthorityMode uint8

const (
	AuthorityAdminOnly AuthorityMode = iota
	AuthorityDelegatedIssuers
	AuthorityDAOGoverned
	AuthorityHybridGovDAO
)

type FundingSourceKind uint8

const (
	SourceGnolandCommunityPool FundingSourceKind = iota // Gno.land community pool
	SourceIdoxProtocolTreasury                        // IDOX protocol treasury
	SourceCovIdoxGenesis                              // COV / IDOX genesis treasury
	SourceAtoneTBD                                    // Reserved / TBD (disabled until wired)
)

type GovernanceConfig struct {
	AuthorityMode             AuthorityMode
	GovernanceRealm           address // e.g. GovDAO executor or station governance realm
	IdoxProtocolGovRealm      address // Required authority for IDOX / COV pool approvals & clawbacks
	GnolandGovRealm           address // Required authority for Gno.land community pool approvals & clawbacks
	RequireGovSignOff         bool
	TimelockBlocks            int64
	PausedUntilBlock          int64
	AllowUpstreamClawback     bool // Must remain true for upstream-funded DAOs
	AllowNameChangeByProposal bool
}

const MaxDAOPauseBlocks int64 = 302400 // ~7 days at ~2s/block

func (g GovernanceConfig) IsPaused() bool {
	return runtime.ChainHeight() < g.PausedUntilBlock
}


type TreasuryFundingSource struct {
	ID              uint64
	Kind            FundingSourceKind
	SourceRealm     address // Funding source / pool realm
	PoolID          string  // Upstream funding pool or milestone identifier
	PublicBoardRef  string  // Mandatory public board attached to this pool
	AllocatedUgnot  int64
	DisbursedUgnot  int64
	ClawedBackUgnot int64
	ApprovedByGov   bool
	ApprovedByAddr  address
	ApprovedBlock   int64
	ApprovalRef     string // Proposal ID / governance tx ref
	Active          bool
}

type SpendLedgerEntry struct {
	Seq           uint64
	DAOSlug       string
	PoolID        string
	Recipient     address
	AmountUgnot   int64
	ActionType    string // e.g. "TREASURY_SPEND", "FUND_VAULT", "CLAWBACK"
	Reason        string // Required human-readable justification
	EvidenceCID   string // IPFS / attestation hash
	BoardRef      string // Public board thread/post reference
	RecordedBlock int64
}

type DAOLaunchSpec struct {
	DAOID               uint64
	Slug                string // Canonical immutable identifier (lowercase/hyphenated)
	DisplayName         string // User-chosen DAO name at launch
	Tagline             string
	ManifestoCID        string
	Founder             address
	TreasuryAddr        address
	PublicBoardRef      string // Mandatory public board attached to the DAO
	PrivateVaultRoomRef string // Optional E2EE room ref (never replaces public board)
	Gov                 GovernanceConfig
	FundingSources      []*TreasuryFundingSource
	SpendLedger         []*SpendLedgerEntry
	ClawedBack          bool
	ClawbackReason      string
	CreatedBlock        int64
}

var (
	daoSeq        seqid.ID
	sourceSeq     seqid.ID
	daosBySlug    *avl.Tree // slug -> *DAOLaunchSpec
	defaultGovCfg GovernanceConfig
)

func initLaunchRegistry(
	idoxGov address,
	gnolandGov address,
	stationGov address,
	requireSignOff bool,
	timelockBlocks int64,
) {
	if daosBySlug == nil {
		daosBySlug = avl.NewTree()
	}
	defaultGovCfg = GovernanceConfig{
		AuthorityMode:             AuthorityHybridGovDAO,
		GovernanceRealm:           stationGov,
		IdoxProtocolGovRealm:      idoxGov,
		GnolandGovRealm:           gnolandGov,
		RequireGovSignOff:         requireSignOff,
		TimelockBlocks:            timelockBlocks,
		AllowUpstreamClawback:     true,
		AllowNameChangeByProposal: true,
	}
}

func requireValidBoardRef(boardRef, label string) {
	if boardRef == "" {
		panic(label + " must have a public board attached")
	}
}

func getDAOBySlug(slug string) *DAOLaunchSpec {
	raw := daosBySlug.Get(slug)
	if raw == nil {
		panic("dao not found")
	}
	return raw.(*DAOLaunchSpec)
}

// LaunchDAO registers a named DAO with a mandatory public board and upstream clawback invariant.
func LaunchDAO(
	cur realm,
	slug string,
	displayName string,
	tagline string,
	manifestoCID string,
	treasuryAddr address,
	publicBoardRef string,
	privateVaultRoomRef string,
) uint64 {
	ensureLaunchRegistry()
	if slug == "" || displayName == "" {
		panic("slug and displayName are required")
	}
	if treasuryAddr == "" {
		panic("treasuryAddr is required")
	}
	requireValidBoardRef(publicBoardRef, "dao")
	if daosBySlug.Has(slug) {
		panic("dao slug already exists")
	}

	caller := cur.Previous().Address()
	cfg := defaultGovCfg
	cfg.AllowUpstreamClawback = true // Hard invariant: cannot launch without clawback capability

	id := daoSeq.Next()
	spec := &DAOLaunchSpec{
		DAOID:               uint64(id),
		Slug:                slug,
		DisplayName:         displayName,
		Tagline:             tagline,
		ManifestoCID:        manifestoCID,
		Founder:             caller,
		TreasuryAddr:        treasuryAddr,
		PublicBoardRef:      publicBoardRef,
		PrivateVaultRoomRef: privateVaultRoomRef,
		Gov:                 cfg,
		FundingSources:      nil,
		SpendLedger:         nil,
		CreatedBlock:        runtime.ChainHeight(),
	}
	daosBySlug.Set(slug, spec)

	chain.Emit(
		"dao_launched",
		"dao_id", strconv.FormatUint(spec.DAOID, 10),
		"slug", slug,
		"display_name", displayName,
		"public_board_ref", publicBoardRef,
	)
	return spec.DAOID
}

// AttachApprovedFundingSource binds a pool allocation to a DAO only after matching governance approval.
func AttachApprovedFundingSource(
	cur realm,
	slug string,
	kind FundingSourceKind,
	sourceRealm address,
	poolID string,
	publicBoardRef string,
	allocatedUgnot int64,
	approvalRef string,
) uint64 {
	spec := getDAOBySlug(slug)
	if spec.ClawedBack {
		panic("dao is clawed back")
	}
	if allocatedUgnot <= 0 || poolID == "" || approvalRef == "" {
		panic("invalid allocation, poolID, or approvalRef")
	}
	requireValidBoardRef(publicBoardRef, "pool")

	caller := cur.Previous().Address()
	switch kind {
	case SourceGnolandCommunityPool:
		if spec.Gov.GnolandGovRealm == "" || caller != spec.Gov.GnolandGovRealm {
			panic("unauthorized: gnoland governance approval required")
		}
	case SourceIdoxProtocolTreasury, SourceCovIdoxGenesis:
		if spec.Gov.IdoxProtocolGovRealm == "" || caller != spec.Gov.IdoxProtocolGovRealm {
			panic("unauthorized: idox protocol governance approval required")
		}
	case SourceAtoneTBD:
		panic("atone funding source is TBD and not yet enabled")
	default:
		panic("unknown funding source kind")
	}

	sid := sourceSeq.Next()
	src := &TreasuryFundingSource{
		ID:             uint64(sid),
		Kind:           kind,
		SourceRealm:    sourceRealm,
		PoolID:         poolID,
		PublicBoardRef: publicBoardRef,
		AllocatedUgnot: allocatedUgnot,
		ApprovedByGov:  true,
		ApprovedByAddr: caller,
		ApprovedBlock:  runtime.ChainHeight(),
		ApprovalRef:    approvalRef,
		Active:         true,
	}
	spec.FundingSources = append(spec.FundingSources, src)

	chain.Emit(
		"dao_pool_allocated",
		"slug", slug,
		"pool_id", poolID,
		"public_board_ref", publicBoardRef,
		"approval_ref", approvalRef,
	)
	return src.ID
}

// RecordDAOSpend appends an accountable spend entry (with reason & board ref) to the DAO ledger.
func RecordDAOSpend(
	cur realm,
	slug string,
	sourceID uint64,
	recipient address,
	amountUgnot int64,
	actionType string,
	reason string,
	evidenceCID string,
) uint64 {
	spec := getDAOBySlug(slug)
	if spec.Gov.IsPaused() || spec.ClawedBack {
		panic("dao treasury paused or clawed back")
	}
	if amountUgnot <= 0 || reason == "" {
		panic("amount and reason are required")
	}

	var src *TreasuryFundingSource
	for _, s := range spec.FundingSources {
		if s.ID == sourceID {
			src = s
			break
		}
	}
	if src == nil || !src.Active || !src.ApprovedByGov {
		panic("funding source missing or unapproved")
	}
	if src.DisbursedUgnot+amountUgnot > src.AllocatedUgnot {
		panic("exceeds approved pool allocation")
	}

	src.DisbursedUgnot += amountUgnot
	seq := uint64(len(spec.SpendLedger) + 1)
	entry := &SpendLedgerEntry{
		Seq:           seq,
		DAOSlug:       slug,
		PoolID:        src.PoolID,
		Recipient:     recipient,
		AmountUgnot:   amountUgnot,
		ActionType:    actionType,
		Reason:        reason,
		EvidenceCID:   evidenceCID,
		BoardRef:      src.PublicBoardRef,
		RecordedBlock: runtime.ChainHeight(),
	}
	spec.SpendLedger = append(spec.SpendLedger, entry)
	return seq
}

// ClawbackMaliciousDAO allows Gno.land gov (for Gno.land pools) or IDOX gov (for IDOX/COV pools)
// to freeze and claw back funds from a malicious DAO, logging the reason on the ledger.
func ClawbackMaliciousDAO(
	cur realm,
	slug string,
	sourceID uint64,
	amountUgnot int64,
	reason string,
	evidenceCID string,
) uint64 {
	spec := getDAOBySlug(slug)
	if reason == "" || amountUgnot <= 0 {
		panic("clawback requires amount and reason")
	}

	var src *TreasuryFundingSource
	for _, s := range spec.FundingSources {
		if s.ID == sourceID {
			src = s
			break
		}
	}
	if src == nil {
		panic("funding source not found")
	}

	caller := cur.Previous().Address()
	switch src.Kind {
	case SourceGnolandCommunityPool:
		if spec.Gov.GnolandGovRealm == "" || caller != spec.Gov.GnolandGovRealm {
			panic("unauthorized: only gnoland governance can claw back this pool")
		}
	case SourceIdoxProtocolTreasury, SourceCovIdoxGenesis:
		if spec.Gov.IdoxProtocolGovRealm == "" || caller != spec.Gov.IdoxProtocolGovRealm {
			panic("unauthorized: only idox protocol governance can claw back this pool")
		}
	default:
		panic("clawback not permitted on unconfigured source")
	}

	src.Active = false
	src.ClawedBackUgnot += amountUgnot
	spec.Gov.PausedUntilBlock = runtime.ChainHeight() + MaxDAOPauseBlocks
	spec.ClawedBack = true
	spec.ClawbackReason = reason

	seq := uint64(len(spec.SpendLedger) + 1)
	spec.SpendLedger = append(spec.SpendLedger, &SpendLedgerEntry{
		Seq:           seq,
		DAOSlug:       slug,
		PoolID:        src.PoolID,
		Recipient:     caller,
		AmountUgnot:   amountUgnot,
		ActionType:    "CLAWBACK",
		Reason:        reason,
		EvidenceCID:   evidenceCID,
		BoardRef:      spec.PublicBoardRef,
		RecordedBlock: runtime.ChainHeight(),
	})

	chain.Emit(
		"dao_clawback_executed",
		"slug", slug,
		"pool_id", src.PoolID,
		"reason", reason,
	)
	return seq
}

func ensureLaunchRegistry() {
	if daosBySlug == nil {
		daosBySlug = avl.NewTree()
	}
	if defaultGovCfg.GovernanceRealm == "" {
		defaultGovCfg = GovernanceConfig{
			AuthorityMode:             AuthorityHybridGovDAO,
			GovernanceRealm:           admin,
			IdoxProtocolGovRealm:      admin,
			GnolandGovRealm:           admin,
			RequireGovSignOff:         false,
			TimelockBlocks:            10,
			AllowUpstreamClawback:     true,
			AllowNameChangeByProposal: true,
		}
	}
}

// ConfigureLaunchGovernance lets admin set the upstream IDOX and Gno.land governance realms.
func ConfigureLaunchGovernance(
	cur realm,
	idoxGov address,
	gnolandGov address,
	stationGov address,
	requireSignOff bool,
	timelockBlocks int64,
) {
	if cur.Previous().Address() != admin {
		panic("unauthorized: admin only")
	}
	initLaunchRegistry(idoxGov, gnolandGov, stationGov, requireSignOff, timelockBlocks)
}


// TriggerDAOPause lets the DAO's station governance or upstream governance pause
// treasury spends for up to MaxDAOPauseBlocks without permanently clawing back the DAO.
func TriggerDAOPause(cur realm, slug string, durationBlocks int64) int64 {
	spec := getDAOBySlug(slug)
	caller := cur.Previous().Address()
	if caller != spec.Gov.GovernanceRealm &&
		(spec.Gov.IdoxProtocolGovRealm == "" || caller != spec.Gov.IdoxProtocolGovRealm) &&
		(spec.Gov.GnolandGovRealm == "" || caller != spec.Gov.GnolandGovRealm) {
		panic("unauthorized: governance realm only")
	}
	if durationBlocks <= 0 || durationBlocks > MaxDAOPauseBlocks {
		panic("pause duration must be between 1 and MaxDAOPauseBlocks")
	}
	until := runtime.ChainHeight() + durationBlocks
	if until > spec.Gov.PausedUntilBlock {
		spec.Gov.PausedUntilBlock = until
	}
	chain.Emit(
		"dao_paused",
		"slug", slug,
		"paused_until_block", strconv.FormatInt(spec.Gov.PausedUntilBlock, 10),
	)
	return spec.Gov.PausedUntilBlock
}

// ClearDAOPause lifts a temporary pause early; clawed-back DAOs remain frozen.
func ClearDAOPause(cur realm, slug string) {
	spec := getDAOBySlug(slug)
	if spec.ClawedBack {
		panic("cannot clear pause on clawed-back dao")
	}
	if cur.Previous().Address() != spec.Gov.GovernanceRealm {
		panic("unauthorized: station governance realm only")
	}
	spec.Gov.PausedUntilBlock = 0
	chain.Emit("dao_resumed", "slug", slug)
}
