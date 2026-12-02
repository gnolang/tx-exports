package aegisledger

import (
	"strconv"

	"gno.land/p/g1zyxq3dwrjyq3f97wgm0att0wpmz5my5x97z0je/evidence"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/seqid/v0"
)

const (
	realmBasePath = "/r/g1zyxq3dwrjyq3f97wgm0att0wpmz5my5x97z0je/aegisledger"
)

var (
	genesisDeployer = address("g1zyxq3dwrjyq3f97wgm0att0wpmz5my5x97z0je")
	genesisPeer     = address("g1wejhy6tsw4k8xe2lwpjk2ujlta047h6llsg2wa")

	adminAddr        address
	pendingAdminAddr address // Two-step pull-over-push admin handover

	// Primary stores (L5: all sequential trees keyed by fixed 8-byte seqid.Binary()).
	protocols        *avl.Tree // slug -> *ProtocolRecord
	protocolsByFDV   *avl.Tree // invFDVKey(fdv, slug) -> *ProtocolRecord (M4: O(pageSize) leaderboard)
	verifiers        *avl.Tree // addr.String() -> *VerifierProfile
	verifiersByRep   *avl.Tree // invRepKey(rep, addr) -> *VerifierProfile (M4: O(pageSize) leaderboard)
	evidencesBySeq   *avl.Tree // seqid.Binary() -> *EvidenceRecord
	evidenceByID     *avl.Tree // displayID ("ev-000001") -> *EvidenceRecord
	sealToEvidenceID *avl.Tree // sealHex -> displayID
	valuationHistory *avl.Tree // seqid.Binary() -> *ValuationEvent
	pendingByAuthor  *avl.Tree // addr.String() -> int (H2: per-author pending cap)

	evidenceSeq  seqid.ID
	resolvedSeq  seqid.ID
	valuationSeq seqid.ID

	// H3 + M5: O(log N) RFC 6962 §2.1 incremental Merkle frontier.
	merkleFrontier *evidence.MerkleFrontier

	// M3: Strictly separated live vs. genesis counters (including valuation events).
	genesisProtocolCount       int
	genesisEvidenceCount       int
	genesisVerifiedCount       int
	genesisVerifierCount       int
	genesisValuationEventCount int

	liveProtocolCount       int
	liveEvidenceCount       int
	liveVerifiedCount       int
	liveRejectedCount       int
	liveDisputedCount       int
	liveExpiredCount        int
	liveVerifierCount       int
	liveValuationEventCount int
	reviewerCount           int
)

func init() {
	initState()
}

func initState() {
	adminAddr = genesisDeployer
	pendingAdminAddr = ""

	protocols = avl.NewTree()
	protocolsByFDV = avl.NewTree()
	verifiers = avl.NewTree()
	verifiersByRep = avl.NewTree()
	evidencesBySeq = avl.NewTree()
	evidenceByID = avl.NewTree()
	sealToEvidenceID = avl.NewTree()
	valuationHistory = avl.NewTree()
	pendingByAuthor = avl.NewTree()

	evidenceSeq = 0
	resolvedSeq = 0
	valuationSeq = 0
	merkleFrontier = evidence.NewMerkleFrontier()

	genesisProtocolCount = 0
	genesisEvidenceCount = 0
	genesisVerifiedCount = 0
	genesisVerifierCount = 0
	genesisValuationEventCount = 0

	liveProtocolCount = 0
	liveEvidenceCount = 0
	liveVerifiedCount = 0
	liveRejectedCount = 0
	liveDisputedCount = 0
	liveExpiredCount = 0
	liveVerifierCount = 0
	liveValuationEventCount = 0
	reviewerCount = 0

	seedGenesisData()
}

func formatPaddedID(prefix string, n uint64) string {
	s := strconv.FormatUint(n, 10)
	for len(s) < 6 {
		s = "0" + s
	}
	return prefix + "-" + s
}

// invFDVKey constructs a fixed-width inverted key so ascending AVL order == ImpliedFDVUSD DESC, slug ASC.
func invFDVKey(fdv int64, slug string) string {
	inv := MaxInvertedFDV - fdv
	if inv < 0 {
		inv = 0
	}
	s := strconv.FormatInt(inv, 10)
	for len(s) < 15 {
		s = "0" + s
	}
	return s + ":" + slug
}

// invRepKey constructs a fixed-width inverted key so ascending AVL order == Reputation DESC, addr ASC.
func invRepKey(rep int64, addr string) string {
	inv := MaxReputation - rep
	if inv < 0 {
		inv = 0
	}
	s := strconv.FormatInt(inv, 10)
	for len(s) < 4 {
		s = "0" + s
	}
	return s + ":" + addr
}

func reindexProtocolFDV(pr *ProtocolRecord) {
	if pr.fdvIndexKey != "" {
		protocolsByFDV.Remove(pr.fdvIndexKey)
	}
	pr.fdvIndexKey = invFDVKey(pr.Current.ImpliedFDVUSD, pr.Slug)
	protocolsByFDV.Set(pr.fdvIndexKey, pr)
}

func reindexVerifierRep(vp *VerifierProfile) {
	if vp.repIndexKey != "" {
		verifiersByRep.Remove(vp.repIndexKey)
	}
	vp.repIndexKey = invRepKey(vp.Reputation, vp.Addr.String())
	verifiersByRep.Set(vp.repIndexKey, vp)
}

func getAuthorPending(addr address) int {
	if v, ok := pendingByAuthor.Get(addr.String()).(int); ok {
		return v
	}
	return 0
}

func deltaAuthorPending(addr address, delta int) {
	cur := getAuthorPending(addr) + delta
	if cur <= 0 {
		pendingByAuthor.Remove(addr.String())
		return
	}
	pendingByAuthor.Set(addr.String(), cur)
}

func ensureVerifierInternal(addr address, handle, bio string, height int64, isGenesis, isReviewer bool) *VerifierProfile {
	if existing, ok := verifiers.Get(addr.String()).(*VerifierProfile); ok {
		if isReviewer && !existing.IsReviewer {
			existing.IsReviewer = true
			reviewerCount++
		}
		return existing
	}
	if handle == "" {
		raw := addr.String()
		if len(raw) > 12 {
			handle = raw[:12]
		} else {
			handle = raw
		}
	}
	vp := &VerifierProfile{
		Addr:             addr,
		Handle:           handle,
		Bio:              bio,
		IsGenesis:        isGenesis,
		IsReviewer:       isReviewer,
		Reputation:       InitialReputation,
		RegisteredHeight: height,
	}
	verifiers.Set(addr.String(), vp)
	reindexVerifierRep(vp)
	if isGenesis {
		genesisVerifierCount++
	} else {
		liveVerifierCount++
	}
	if isReviewer {
		reviewerCount++
	}
	return vp
}

func adjustReputation(addr address, delta int64) {
	vp, ok := verifiers.Get(addr.String()).(*VerifierProfile)
	if !ok {
		return
	}
	next := vp.Reputation + delta
	if next < MinReputation {
		next = MinReputation
	}
	if next > MaxReputation {
		next = MaxReputation
	}
	if next != vp.Reputation {
		vp.Reputation = next
		reindexVerifierRep(vp)
	}
}

func registerProtocolInternal(
	creator address,
	slug, name, category string,
	baseFDVUSD int64,
	factors evidence.ValuationFactors,
	initTGEBps int64,
	height int64,
	isGenesis bool,
) *ProtocolRecord {
	res, err := evidence.ScoreProtocol(baseFDVUSD, factors, initTGEBps)
	if err != nil {
		panic(err.Error())
	}
	pr := &ProtocolRecord{
		Slug:             slug,
		Name:             name,
		Category:         category,
		IsGenesis:        isGenesis,
		Creator:          creator,
		CreatedHeight:    height,
		BaseFDVUSD:       baseFDVUSD,
		Factors:          factors,
		InitialTGEBps:    initTGEBps,
		FinalizedTGEBps:  initTGEBps,
		InitialFDVUSD:    res.ImpliedFDVUSD,
		Current:          res,
		UpdatedHeight:    height,
		AllHistory:       avl.NewTree(),
		PendingQueue:     avl.NewTree(),
		ActiveSignals:    avl.NewTree(),
		ValuationHistory: avl.NewTree(),
	}
	protocols.Set(slug, pr)
	reindexProtocolFDV(pr)
	if isGenesis {
		genesisProtocolCount++
	} else {
		liveProtocolCount++
	}
	return pr
}

// archiveFinalizedSignalsInternal folds finalized VERIFIED signals (past DisputeWindowBlocks)
// from ActiveSignals into pr.FinalizedTGEBps so ActiveSignals never hits a lifetime ceiling (H2).
func archiveFinalizedSignalsInternal(pr *ProtocolRecord, currentHeight int64, maxArchive int) int {
	archived := 0
	var toRemove []string
	pr.ActiveSignals.Iterate("", "", func(key string, value any) bool {
		if maxArchive > 0 && archived >= maxArchive {
			return true
		}
		eid := value.(string)
		rec, ok := evidenceByID.Get(eid).(*EvidenceRecord)
		if !ok || rec.Status != StatusVerified {
			toRemove = append(toRemove, key)
			return false
		}
		// Only archive once the dispute window is strictly closed (or genesis fixture).
		if !rec.IsGenesis && currentHeight <= rec.ResolvedHeight+DisputeWindowBlocks {
			// ActiveSignals are ordered by ResolvedSeq (monotonic height); stop at first open window.
			return true
		}
		pr.FinalizedTGEBps = evidence.ClampTGEProb(pr.FinalizedTGEBps + rec.FrozenShiftBps)
		pr.ArchivedSignalCount++
		rec.Archived = true
		toRemove = append(toRemove, key)
		archived++
		return false
	})
	for _, k := range toRemove {
		pr.ActiveSignals.Remove(k)
	}
	return archived
}

// recomputeProtocolValuation replays only frozen verified signals in ResolvedSeq order starting
// from pr.FinalizedTGEBps (M1: immune to future reputation drift; H2: O(<=100) bounded gas).
func recomputeProtocolValuation(
	pr *ProtocolRecord,
	triggerRec *EvidenceRecord,
	reason string,
	height int64,
	isGenesis bool,
) *ValuationEvent {
	beforeTGE := pr.Current.TGEProbBps
	beforeFDV := pr.Current.ImpliedFDVUSD

	signals := make([]evidence.EvidenceSignal, 0, pr.ActiveSignals.Size())
	pr.ActiveSignals.Iterate("", "", func(key string, value any) bool {
		eid := value.(string)
		rec, ok := evidenceByID.Get(eid).(*EvidenceRecord)
		if !ok || rec.Status != StatusVerified {
			return false
		}
		signals = append(signals, evidence.EvidenceSignal{
			Verdict:         rec.Envelope.Verdict,
			ConfidenceBps:   rec.Envelope.ConfidenceBps,
			SignalWeightBps: rec.FrozenWeightBps,
		})
		return false
	})

	nextRes, err := evidence.ReplayValuation(
		pr.BaseFDVUSD,
		pr.Factors,
		pr.InitialTGEBps,
		pr.FinalizedTGEBps,
		signals,
	)
	if err != nil {
		panic(err.Error())
	}
	pr.Current = nextRes
	pr.UpdatedHeight = height
	reindexProtocolFDV(pr)

	vseq := valuationSeq.Next()
	vid := formatPaddedID("vh", uint64(vseq))
	ev := &ValuationEvent{
		Seq:             vseq,
		ID:              vid,
		IsGenesis:       isGenesis,
		ProtocolSlug:    pr.Slug,
		EvidenceID:      triggerRec.ID,
		Seal:            triggerRec.Seal,
		Reason:          reason,
		FrozenWeightBps: triggerRec.FrozenWeightBps,
		FrozenShiftBps:  triggerRec.FrozenShiftBps,
		BeforeTGEBps:    beforeTGE,
		AfterTGEBps:     nextRes.TGEProbBps,
		BeforeFDVUSD:    beforeFDV,
		AfterFDVUSD:     nextRes.ImpliedFDVUSD,
		Height:          height,
	}
	valuationHistory.Set(vseq.Binary(), ev)
	pr.ValuationHistory.Set(vseq.Binary(), ev)
	if isGenesis {
		genesisValuationEventCount++
	} else {
		liveValuationEventCount++
	}
	return ev
}

func storeEvidenceInternal(submitter address, env evidence.Envelope, height int64, isGenesis bool) *EvidenceRecord {
	norm := evidence.NormalizeEnvelope(env)
	seal, err := evidence.SealEnvelope(norm)
	if err != nil {
		panic(err.Error())
	}
	if sealToEvidenceID.Has(seal) {
		panic("duplicate evidence seal already anchored on-chain")
	}
	pr, ok := protocols.Get(norm.ProtocolSlug).(*ProtocolRecord)
	if !ok {
		panic("unknown protocol slug: " + norm.ProtocolSlug)
	}
	if !isGenesis {
		if pr.PendingQueue.Size() >= MaxPendingPerProtocol {
			panic("protocol pending queue full: resolve or expire stale pending items first")
		}
		if getAuthorPending(submitter) >= MaxPendingPerAuthor {
			panic("author pending limit reached: wait for existing submissions to resolve or expire")
		}
	}

	seq := evidenceSeq.Next()
	eid := formatPaddedID("ev", uint64(seq))
	rec := &EvidenceRecord{
		Seq:           seq,
		ID:            eid,
		IsGenesis:     isGenesis,
		Envelope:      norm,
		Seal:          seal,
		Submitter:     submitter,
		Status:        StatusPending,
		CreatedHeight: height,
		SupportCount:  0, // H1: submitter carries 0 review votes; independent reviewers must verify
		RejectCount:   0,
		Votes:         avl.NewTree(),
		Disputers:     avl.NewTree(),
	}

	evidencesBySeq.Set(seq.Binary(), rec)
	evidenceByID.Set(eid, rec)
	sealToEvidenceID.Set(seal, eid)
	pr.AllHistory.Set(seq.Binary(), eid)
	if !isGenesis {
		pr.PendingQueue.Set(seq.Binary(), eid)
		deltaAuthorPending(submitter, 1)
		liveEvidenceCount++
	} else {
		genesisEvidenceCount++
	}

	// H3 + M5: O(log N) RFC 6962 incremental append.
	if _, err := merkleFrontier.Append(seal); err != nil {
		panic(err.Error())
	}

	vp := ensureVerifierInternal(submitter, "", "", height, isGenesis, false)
	vp.SubmittedCount++
	return rec
}

func seedGenesisData() {
	// H1: Only the real deployer address begins as admin & initial reviewer (reviewerCount = 1).
	// The synthetic genesisPeer is strictly a non-voting genesis showcase fixture (IsReviewer = false)
	// so demo fixtures never hold active binding review authority. Operational consensus requires
	// the admin to onboard real independent reviewers via AddReviewer (target >= 4 active reviewers).
	ensureVerifierInternal(genesisDeployer, "aegis-genesis", "Genesis deployer & initial governance admin", 0, true, true)
	ensureVerifierInternal(genesisPeer, "veripulse-showcase", "Historical genesis showcase fixture (non-voting)", 0, true, false)

	// 4 Genesis-Benchmark protocols (explicitly tagged IsGenesis=true per M3/N2).
	registerProtocolInternal(
		genesisDeployer,
		"veda", "Veda", "Yield Vaults",
		276317883,
		evidence.ValuationFactors{
			TVLBps: 9200, RevenueBps: 8600, GrowthBps: 8800, UsersBps: 8000,
			RetentionBps: 8400, AuditSecurityBps: 9000, TokenomicsBps: 7800, EcosystemBps: 8500,
		},
		8500, 0, true,
	)
	registerProtocolInternal(
		genesisDeployer,
		"etherfi-cash", "ether.fi Cash", "DeFi Neobank",
		410000000,
		evidence.ValuationFactors{
			TVLBps: 8900, RevenueBps: 8500, GrowthBps: 8700, UsersBps: 8300,
			RetentionBps: 8100, AuditSecurityBps: 8600, TokenomicsBps: 7600, EcosystemBps: 8400,
		},
		7800, 0, true,
	)
	registerProtocolInternal(
		genesisDeployer,
		"pendle-boros", "Pendle Boros", "Yield Trading",
		345000000,
		evidence.ValuationFactors{
			TVLBps: 8400, RevenueBps: 8300, GrowthBps: 8600, UsersBps: 7900,
			RetentionBps: 8200, AuditSecurityBps: 8800, TokenomicsBps: 7900, EcosystemBps: 8100,
		},
		7200, 0, true,
	)
	registerProtocolInternal(
		genesisDeployer,
		"hyperevm-core", "HyperEVM Core", "L1 / Perps",
		520000000,
		evidence.ValuationFactors{
			TVLBps: 9400, RevenueBps: 9200, GrowthBps: 9100, UsersBps: 8800,
			RetentionBps: 8500, AuditSecurityBps: 8200, TokenomicsBps: 8400, EcosystemBps: 8900,
		},
		6500, 0, true,
	)

	// Single clearly-labeled Genesis Demo Evidence (Veda $277,428,680 -> $293,748,014 benchmark).
	// Live on-chain metrics start cleanly at 0 (M3).
	env1 := evidence.Envelope{
		Version:       evidence.EnvelopeVersion,
		CaseSlug:      "veda-vault-tvl-milestone",
		ProtocolSlug:  "veda",
		Claim:         "Veda boring-vault infrastructure crossed $2.4B cumulative institutional deposits with audited multi-chain accounting and active governance prep.",
		Verdict:       evidence.VerdictConfirmed,
		ConfidenceBps: 8500,
		Sources: []evidence.Source{
			{Title: "Veda Protocol Documentation", URL: "https://veda.tech/"},
			{Title: "AegisWeb Evidence Snapshot", URL: "https://leefanqing.github.io/aegisweb/"},
		},
		IssuedAt: "2026-11-30T04:00:00Z",
	}
	rec1 := storeEvidenceInternal(genesisDeployer, env1, 0, true)
	rec1.Status = StatusVerified
	rec1.ResolvedHeight = 0
	rec1.ResolvedSeq = resolvedSeq.Next()
	rec1.FrozenWeightBps = evidence.BpsScale
	shift, _ := evidence.EvidenceShiftBps(rec1.Envelope.Verdict, rec1.Envelope.ConfidenceBps, rec1.FrozenWeightBps)
	rec1.FrozenShiftBps = shift
	rec1.Votes.Set(genesisPeer.String(), &VoteRecord{
		Voter:     genesisPeer,
		Support:   true,
		Rationale: "Genesis showcase fixture matching AegisWeb Veda benchmark.",
		Height:    0,
	})
	rec1.SupportCount = 1
	genesisVerifiedCount++

	if pr, ok := protocols.Get("veda").(*ProtocolRecord); ok {
		pr.ActiveSignals.Set(rec1.ResolvedSeq.Binary(), rec1.ID)
		recomputeProtocolValuation(pr, rec1, "VERIFIED", 0, true)
	}
}
