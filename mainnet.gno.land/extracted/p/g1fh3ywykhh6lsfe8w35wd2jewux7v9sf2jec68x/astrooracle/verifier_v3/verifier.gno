package verifier_v3

import (
	"crypto/ed25519"
	"errors"
	"strings"

	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrooracle/codec_v3"
)

var (
	ErrInvalidPubKey             = errors.New("astrooracle/verifier_v3: invalid signer public key")
	ErrSignerExists              = errors.New("astrooracle/verifier_v3: signer already registered")
	ErrSignerNotFound            = errors.New("astrooracle/verifier_v3: signer not found or inactive")
	ErrCommitteeFull             = errors.New("astrooracle/verifier_v3: max signer capacity reached")
	ErrInvalidThreshold          = errors.New("astrooracle/verifier_v3: invalid quorum threshold")
	ErrThresholdBelowCount       = errors.New("astrooracle/verifier_v3: cannot lower active count below threshold")
	ErrUnknownEpoch              = errors.New("astrooracle/verifier_v3: unknown or expired committee epoch")
	ErrInsufficientQuorum        = errors.New("astrooracle/verifier_v3: insufficient valid signer quorum")
	ErrDuplicateOrUnsortedSigner = errors.New("astrooracle/verifier_v3: signer IDs must be strictly ascending")
	ErrUnauthorizedSigner        = errors.New("astrooracle/verifier_v3: unauthorized or inactive signer")
	ErrInvalidSignature          = errors.New("astrooracle/verifier_v3: invalid cryptographic signature")
	ErrStaleReport               = errors.New("astrooracle/verifier_v3: report timestamp exceeds max publish age")
	ErrFutureReport              = errors.New("astrooracle/verifier_v3: report timestamp exceeds max future skew")
	ErrSchemeMismatch            = errors.New("astrooracle/verifier_v3: unsupported signature scheme")
	ErrSchemeNotEnabled          = errors.New("astrooracle/verifier_v3: BLS BN254 scheme activates in Stage 3")
	ErrOrgCapExceeded            = errors.New("astrooracle/verifier_v3: organization concentration cap exceeded")
	ErrRegionCapExceeded         = errors.New("astrooracle/verifier_v3: region concentration cap exceeded")
)

// SignerRecord stores indexed public keys and anti-cartel metadata for one committee member.
type SignerRecord struct {
	ID           uint16
	PubKey       [32]byte
	BN254PubG1   [64]byte
	HasBN254     bool
	Label        string
	Organization string
	Region       string
	Active       bool
}

// CommitteeSnapshot is an immutable epoch view used for bounded-window verification.
type CommitteeSnapshot struct {
	Epoch        uint64
	Threshold    int
	ActiveCount  int
	ActiveScheme uint8
	Signers      []*SignerRecord
}

// VerifiedReportMeta summarizes a cryptographically verified v3 consensus report header.
type VerifiedReportMeta struct {
	CommitteeEpoch uint64
	Timestamp      int64
	MerkleRoot     [32]byte
	Scheme         uint8
	SignerCount    int
	SignerMask     [4]uint64
}

// VerifiedBatchReport holds a verified multi-feed consensus batch.
type VerifiedBatchReport struct {
	Meta  VerifiedReportMeta
	Feeds []codec_v3.FeedLeaf
}

// VerifiedPullFeed holds a verified single-feed Merkle inclusion pull update.
type VerifiedPullFeed struct {
	Meta        VerifiedReportMeta
	Leaf        codec_v3.FeedLeaf
	LeafIndex   uint16
	TotalLeaves uint16
}

// CommitteeManager manages indexed validator slots, a 2-epoch rotation buffer, and anti-cartel caps.
type CommitteeManager struct {
	current      *CommitteeSnapshot
	previous     *CommitteeSnapshot
	activePubs   map[string]uint16
	maxOrgBps    uint64
	maxRegionBps uint64
}

// NewCommitteeManager initializes epoch 1 with the requested quorum threshold.
func NewCommitteeManager(threshold int) *CommitteeManager {
	if threshold < 1 {
		threshold = 1
	}
	return &CommitteeManager{
		current: &CommitteeSnapshot{
			Epoch:        1,
			Threshold:    threshold,
			ActiveCount:  0,
			ActiveScheme: codec_v3.SchemeEd25519Bitmask,
			Signers:      nil,
		},
		previous:   nil,
		activePubs: make(map[string]uint16),
	}
}

// SetConcentrationCaps sets organization and region caps in basis points (e.g. 2500 = 25%).
// Zero disables a cap. Enforced when resulting active signer count >= 4.
func (cm *CommitteeManager) SetConcentrationCaps(maxOrgBps, maxRegionBps uint64) {
	cm.maxOrgBps = maxOrgBps
	cm.maxRegionBps = maxRegionBps
}

func cloneSnapshot(src *CommitteeSnapshot) *CommitteeSnapshot {
	if src == nil {
		return nil
	}
	signersCopy := make([]*SignerRecord, len(src.Signers))
	for i, s := range src.Signers {
		rec := *s
		signersCopy[i] = &rec
	}
	return &CommitteeSnapshot{
		Epoch:        src.Epoch,
		Threshold:    src.Threshold,
		ActiveCount:  src.ActiveCount,
		ActiveScheme: src.ActiveScheme,
		Signers:      signersCopy,
	}
}

func (cm *CommitteeManager) checkConcentrationCaps(signers []*SignerRecord, activeCount int) error {
	if activeCount < 4 || (cm.maxOrgBps == 0 && cm.maxRegionBps == 0) {
		return nil
	}
	orgCounts := make(map[string]int)
	regionCounts := make(map[string]int)
	total := uint64(activeCount)

	for _, rec := range signers {
		if !rec.Active {
			continue
		}
		if cm.maxOrgBps > 0 {
			org := strings.ToLower(strings.TrimSpace(rec.Organization))
			if org != "" {
				orgCounts[org]++
				if uint64(orgCounts[org])*10000 > cm.maxOrgBps*total {
					return ErrOrgCapExceeded
				}
			}
		}
		if cm.maxRegionBps > 0 {
			region := strings.ToLower(strings.TrimSpace(rec.Region))
			if region != "" {
				regionCounts[region]++
				if uint64(regionCounts[region])*10000 > cm.maxRegionBps*total {
					return ErrRegionCapExceeded
				}
			}
		}
	}
	return nil
}

// AddSigner appends a validator slot with monotonic uint16 ID and advances the epoch.
func (cm *CommitteeManager) AddSigner(pubKey []byte, label, org, region string) (uint16, error) {
	if len(pubKey) != 32 {
		return 0, ErrInvalidPubKey
	}
	if len(cm.current.Signers) >= codec_v3.MaxSignersV3 {
		return 0, ErrCommitteeFull
	}
	keyStr := string(pubKey)
	if _, exists := cm.activePubs[keyStr]; exists {
		return 0, ErrSignerExists
	}

	var pubArr [32]byte
	copy(pubArr[:], pubKey)

	id := uint16(len(cm.current.Signers))
	nextSnap := cloneSnapshot(cm.current)
	nextSnap.Epoch = cm.current.Epoch + 1
	nextSnap.ActiveCount = cm.current.ActiveCount + 1
	nextSnap.Signers = append(nextSnap.Signers, &SignerRecord{
		ID:           id,
		PubKey:       pubArr,
		Label:        strings.TrimSpace(label),
		Organization: strings.TrimSpace(org),
		Region:       strings.TrimSpace(region),
		Active:       true,
	})

	if err := cm.checkConcentrationCaps(nextSnap.Signers, nextSnap.ActiveCount); err != nil {
		return 0, err
	}

	cm.previous = cm.current
	cm.current = nextSnap
	cm.activePubs[keyStr] = id
	return id, nil
}

// RemoveSigner deactivates signer slot id without reusing its uint16 slot and advances epoch.
func (cm *CommitteeManager) RemoveSigner(id uint16) error {
	if int(id) >= len(cm.current.Signers) {
		return ErrSignerNotFound
	}
	target := cm.current.Signers[id]
	if !target.Active {
		return ErrSignerNotFound
	}
	nextActive := cm.current.ActiveCount - 1
	if nextActive > 0 && nextActive < cm.current.Threshold {
		return ErrThresholdBelowCount
	}

	nextSnap := cloneSnapshot(cm.current)
	nextSnap.Epoch = cm.current.Epoch + 1
	nextSnap.ActiveCount = nextActive
	nextSnap.Signers[id].Active = false

	delete(cm.activePubs, string(target.PubKey[:]))
	cm.previous = cm.current
	cm.current = nextSnap
	return nil
}

// SetThreshold updates the required M-of-N quorum threshold and advances epoch.
func (cm *CommitteeManager) SetThreshold(threshold int) error {
	if threshold < 1 || (cm.current.ActiveCount > 0 && threshold > cm.current.ActiveCount) {
		return ErrInvalidThreshold
	}
	nextSnap := cloneSnapshot(cm.current)
	nextSnap.Epoch = cm.current.Epoch + 1
	nextSnap.Threshold = threshold
	cm.previous = cm.current
	cm.current = nextSnap
	return nil
}

// CurrentEpoch returns the active committee epoch.
func (cm *CommitteeManager) CurrentEpoch() uint64 {
	return cm.current.Epoch
}

// PreviousEpoch returns the buffered prior committee epoch, or 0 if none exists.
func (cm *CommitteeManager) PreviousEpoch() uint64 {
	if cm.previous == nil {
		return 0
	}
	return cm.previous.Epoch
}

// Threshold returns the active committee quorum threshold.
func (cm *CommitteeManager) Threshold() int {
	return cm.current.Threshold
}

// ActiveCount returns the active signer count in the current epoch.
func (cm *CommitteeManager) ActiveCount() int {
	return cm.current.ActiveCount
}

// List returns deep copies of all SignerRecords from the current committee snapshot.
func (cm *CommitteeManager) List() []SignerRecord {
	out := make([]SignerRecord, len(cm.current.Signers))
	for i, s := range cm.current.Signers {
		out[i] = *s
	}
	return out
}

func (cm *CommitteeManager) lookupSnapshot(epoch uint64) (*CommitteeSnapshot, error) {
	if epoch == cm.current.Epoch {
		return cm.current, nil
	}
	if cm.previous != nil && epoch == cm.previous.Epoch {
		return cm.previous, nil
	}
	return nil, ErrUnknownEpoch
}

// SnapshotForEpoch returns a deep copy of the active or previous CommitteeSnapshot.
func (cm *CommitteeManager) SnapshotForEpoch(epoch uint64) (*CommitteeSnapshot, error) {
	snap, err := cm.lookupSnapshot(epoch)
	if err != nil {
		return nil, err
	}
	return cloneSnapshot(snap), nil
}

// VerifyReportBytes verifies freshness, committee epoch, quorum bitmask, and signatures for a MerkleRoot.
func (cm *CommitteeManager) VerifyReportBytes(
	chainID, realmPath string,
	reportEpoch uint64,
	reportTs int64,
	merkleRoot [32]byte,
	scheme uint8,
	proofBytes []byte,
	now, maxPublishAge, maxFutureSkew int64,
) (VerifiedReportMeta, error) {
	if reportTs <= 0 || (maxPublishAge > 0 && now-reportTs > maxPublishAge) {
		return VerifiedReportMeta{}, ErrStaleReport
	}
	if reportTs > now+maxFutureSkew {
		return VerifiedReportMeta{}, ErrFutureReport
	}

	snap, err := cm.lookupSnapshot(reportEpoch)
	if err != nil {
		return VerifiedReportMeta{}, err
	}
	if snap.Threshold < 1 || snap.ActiveCount < snap.Threshold {
		return VerifiedReportMeta{}, ErrInsufficientQuorum
	}

	switch scheme {
	case codec_v3.SchemeEd25519Bitmask:
		entries, err := codec_v3.DecodeEd25519Proof(proofBytes)
		if err != nil {
			return VerifiedReportMeta{}, ErrInvalidSignature
		}
		if len(entries) < snap.Threshold {
			return VerifiedReportMeta{}, ErrInsufficientQuorum
		}

		// Validate strictly ascending IDs, active membership, and canonical signature bounds before crypto checks.
		var prevID uint16
		for i := 0; i < len(entries); i++ {
			entry := entries[i]
			if i > 0 && entry.SignerID <= prevID {
				return VerifiedReportMeta{}, ErrDuplicateOrUnsortedSigner
			}
			prevID = entry.SignerID

			if int(entry.SignerID) >= len(snap.Signers) {
				return VerifiedReportMeta{}, ErrUnauthorizedSigner
			}
			rec := snap.Signers[entry.SignerID]
			if !rec.Active {
				return VerifiedReportMeta{}, ErrUnauthorizedSigner
			}
			if len(entry.Signature) != 64 || entry.Signature[63]&0xe0 != 0 {
				return VerifiedReportMeta{}, ErrInvalidSignature
			}
		}

		digest := codec_v3.ReportSigningDigest(chainID, realmPath, reportEpoch, reportTs, merkleRoot)
		var mask [4]uint64
		for i := 0; i < len(entries); i++ {
			entry := entries[i]
			rec := snap.Signers[entry.SignerID]
			if !ed25519.Verify(rec.PubKey[:], digest[:], entry.Signature) {
				return VerifiedReportMeta{}, ErrInvalidSignature
			}
			mask[entry.SignerID/64] |= uint64(1) << (entry.SignerID % 64)
		}

		return VerifiedReportMeta{
			CommitteeEpoch: reportEpoch,
			Timestamp:      reportTs,
			MerkleRoot:     merkleRoot,
			Scheme:         scheme,
			SignerCount:    len(entries),
			SignerMask:     mask,
		}, nil

	case codec_v3.SchemeBLSBN254Agg:
		return VerifiedReportMeta{}, ErrSchemeNotEnabled

	default:
		return VerifiedReportMeta{}, ErrSchemeMismatch
	}
}

// VerifyBatchEnvelope decodes raw batch envelope bytes, enforces sorted feeds & MerkleRoot, and verifies quorum signatures.
func (cm *CommitteeManager) VerifyBatchEnvelope(
	chainID, realmPath string,
	raw []byte,
	now, maxPublishAge, maxFutureSkew int64,
) (VerifiedBatchReport, error) {
	report, proofBytes, err := codec_v3.DecodeBatchEnvelope(raw)
	if err != nil {
		return VerifiedBatchReport{}, err
	}
	meta, err := cm.VerifyReportBytes(
		chainID, realmPath,
		report.CommitteeEpoch, report.Timestamp, report.MerkleRoot, report.Scheme,
		proofBytes, now, maxPublishAge, maxFutureSkew,
	)
	if err != nil {
		return VerifiedBatchReport{}, err
	}
	return VerifiedBatchReport{Meta: meta, Feeds: report.Feeds}, nil
}

// VerifyBatchEnvelopeBase64 decodes base64.RawStdEncoding batch envelope and verifies it.
func (cm *CommitteeManager) VerifyBatchEnvelopeBase64(
	chainID, realmPath, encoded string,
	now, maxPublishAge, maxFutureSkew int64,
) (VerifiedBatchReport, error) {
	raw, err := codec_v3.DecodeBase64(encoded)
	if err != nil {
		return VerifiedBatchReport{}, err
	}
	return cm.VerifyBatchEnvelope(chainID, realmPath, raw, now, maxPublishAge, maxFutureSkew)
}

// VerifyPullEnvelope decodes raw pull envelope bytes, validates Merkle inclusion, and verifies quorum signatures.
func (cm *CommitteeManager) VerifyPullEnvelope(
	chainID, realmPath string,
	raw []byte,
	now, maxPublishAge, maxFutureSkew int64,
) (VerifiedPullFeed, error) {
	claim, proofBytes, err := codec_v3.DecodePullEnvelope(raw)
	if err != nil {
		return VerifiedPullFeed{}, err
	}
	meta, err := cm.VerifyReportBytes(
		chainID, realmPath,
		claim.CommitteeEpoch, claim.Timestamp, claim.MerkleRoot, claim.Scheme,
		proofBytes, now, maxPublishAge, maxFutureSkew,
	)
	if err != nil {
		return VerifiedPullFeed{}, err
	}
	return VerifiedPullFeed{
		Meta:        meta,
		Leaf:        claim.Leaf,
		LeafIndex:   claim.LeafIndex,
		TotalLeaves: claim.TotalLeaves,
	}, nil
}

// VerifyPullEnvelopeBase64 decodes base64.RawStdEncoding pull envelope and verifies it.
func (cm *CommitteeManager) VerifyPullEnvelopeBase64(
	chainID, realmPath, encoded string,
	now, maxPublishAge, maxFutureSkew int64,
) (VerifiedPullFeed, error) {
	raw, err := codec_v3.DecodeBase64(encoded)
	if err != nil {
		return VerifiedPullFeed{}, err
	}
	return cm.VerifyPullEnvelope(chainID, realmPath, raw, now, maxPublishAge, maxFutureSkew)
}
