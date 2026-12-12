package codec_v3

import (
	"crypto/merkle"
	"crypto/sha256"
	"encoding/base64"
	"encoding/binary"
	"errors"
)

const (
	DomainV3            = "ASTRO_ORACLE_V3"
	CodecVersion1 uint8 = 1

	SchemeEd25519Bitmask uint8 = 1
	SchemeBLSBN254Agg    uint8 = 2

	// FeedLeafSize is the fixed 18-byte layout:
	// [2B FeedID uint16 BE][8B Price uint64 BE][1B Decimals][1B Flags][6B reserved zeros].
	FeedLeafSize = 18

	// ReportHeaderSize is the fixed 52-byte header layout:
	// [1B Version][1B Scheme][8B CommitteeEpoch BE][8B Timestamp BE][2B FeedCount BE][32B MerkleRoot].
	ReportHeaderSize = 52

	// Ed25519SigEntrySize is [2B SignerID uint16 BE][64B raw Ed25519 signature].
	Ed25519SigEntrySize = 66

	MaxFeedsPerReport = 256
	MaxSignersV3      = 256
	MaxMerkleAunts    = 16
)

var (
	ErrInvalidVersion         = errors.New("astrooracle/codec_v3: unsupported codec version")
	ErrInvalidScheme          = errors.New("astrooracle/codec_v3: unsupported signature scheme")
	ErrInvalidEnvelope        = errors.New("astrooracle/codec_v3: malformed binary envelope")
	ErrInvalidFeedLeaf        = errors.New("astrooracle/codec_v3: malformed feed leaf")
	ErrDuplicateOrUnsortedFeed = errors.New("astrooracle/codec_v3: feed IDs must be strictly ascending")
	ErrInvalidMerkleRoot      = errors.New("astrooracle/codec_v3: merkle root mismatch")
	ErrInvalidMerkleProof     = errors.New("astrooracle/codec_v3: invalid merkle inclusion proof")
	ErrInvalidProofBytes      = errors.New("astrooracle/codec_v3: malformed signature proof payload")
	ErrInvalidBase64          = errors.New("astrooracle/codec_v3: invalid base64 payload")
)

// FeedLeaf holds one canonical fixed-point asset observation inside a consensus batch.
type FeedLeaf struct {
	FeedID   uint16
	Price    uint64
	Decimals uint8
	Flags    uint8
}

// BatchReport is a verified or encodable consensus report covering sorted feed leaves.
type BatchReport struct {
	Version        uint8
	Scheme         uint8
	CommitteeEpoch uint64
	Timestamp      int64
	MerkleRoot     [32]byte
	Feeds          []FeedLeaf
}

// SingleFeedProof proves inclusion of one FeedLeaf against a signed BatchReport MerkleRoot.
type SingleFeedProof struct {
	Version        uint8
	Scheme         uint8
	CommitteeEpoch uint64
	Timestamp      int64
	TotalLeaves    uint16
	MerkleRoot     [32]byte
	Leaf           FeedLeaf
	LeafIndex      uint16
	Aunts          []byte
}

// Ed25519SigEntry stores one indexed Ed25519 signature inside SchemeEd25519Bitmask proofs.
type Ed25519SigEntry struct {
	SignerID  uint16
	Signature []byte
}

func isValidScheme(scheme uint8) bool {
	return scheme == SchemeEd25519Bitmask || scheme == SchemeBLSBN254Agg
}

func appendLenPrefixed(dst []byte, s string) []byte {
	if len(s) > 0xffff {
		panic("astrooracle/codec_v3: string exceeds uint16 length prefix")
	}
	var lenBuf [2]byte
	binary.BigEndian.PutUint16(lenBuf[:], uint16(len(s)))
	dst = append(dst, lenBuf[:]...)
	return append(dst, s...)
}

// ReportSigningDigest computes SHA256(DomainV3 || len16(chainID) || chainID || len16(realmPath) || realmPath || epoch || timestamp || merkleRoot).
func ReportSigningDigest(chainID, realmPath string, committeeEpoch uint64, timestamp int64, merkleRoot [32]byte) [32]byte {
	total := len(DomainV3) + 2 + len(chainID) + 2 + len(realmPath) + 8 + 8 + 32
	buf := make([]byte, 0, total)
	buf = append(buf, DomainV3...)
	buf = appendLenPrefixed(buf, chainID)
	buf = appendLenPrefixed(buf, realmPath)
	var num [8]byte
	binary.BigEndian.PutUint64(num[:], committeeEpoch)
	buf = append(buf, num[:]...)
	binary.BigEndian.PutUint64(num[:], uint64(timestamp))
	buf = append(buf, num[:]...)
	buf = append(buf, merkleRoot[:]...)
	return sha256.Sum256(buf)
}

// EncodeFeedLeaf serializes a single FeedLeaf into dst (len >= FeedLeafSize).
func EncodeFeedLeaf(dst []byte, leaf FeedLeaf) error {
	if len(dst) < FeedLeafSize || leaf.Price == 0 {
		return ErrInvalidFeedLeaf
	}
	binary.BigEndian.PutUint16(dst[0:2], leaf.FeedID)
	binary.BigEndian.PutUint64(dst[2:10], leaf.Price)
	dst[10] = leaf.Decimals
	dst[11] = leaf.Flags
	for i := 12; i < FeedLeafSize; i++ {
		dst[i] = 0
	}
	return nil
}

// DecodeFeedLeaf decodes one fixed 18-byte FeedLeaf while enforcing Price > 0 and zeroed reserved bytes.
func DecodeFeedLeaf(b []byte) (FeedLeaf, error) {
	if len(b) != FeedLeafSize {
		return FeedLeaf{}, ErrInvalidFeedLeaf
	}
	price := binary.BigEndian.Uint64(b[2:10])
	if price == 0 {
		return FeedLeaf{}, ErrInvalidFeedLeaf
	}
	for i := 12; i < FeedLeafSize; i++ {
		if b[i] != 0 {
			return FeedLeaf{}, ErrInvalidFeedLeaf
		}
	}
	return FeedLeaf{
		FeedID:   binary.BigEndian.Uint16(b[0:2]),
		Price:    price,
		Decimals: b[10],
		Flags:    b[11],
	}, nil
}

// ComputeFeedsMerkleRoot hashes feeds using native crypto/merkle.HashFromByteSlices.
func ComputeFeedsMerkleRoot(feeds []FeedLeaf) ([32]byte, error) {
	var zero [32]byte
	n := len(feeds)
	if n == 0 || n > MaxFeedsPerReport {
		return zero, ErrInvalidEnvelope
	}
	stride := 4 + FeedLeafSize
	encoded := make([]byte, 4+n*stride)
	binary.BigEndian.PutUint32(encoded[0:4], uint32(n))
	for i := 0; i < n; i++ {
		off := 4 + i*stride
		binary.BigEndian.PutUint32(encoded[off:off+4], uint32(FeedLeafSize))
		if err := EncodeFeedLeaf(encoded[off+4:off+stride], feeds[i]); err != nil {
			return zero, err
		}
	}
	root := merkle.HashFromByteSlices(encoded)
	if len(root) != 32 {
		return zero, ErrInvalidMerkleRoot
	}
	var out [32]byte
	copy(out[:], root)
	return out, nil
}

// VerifyFeedInclusion validates a single leaf against root using native crypto/merkle.VerifySimpleProof.
func VerifyFeedInclusion(root [32]byte, leaf FeedLeaf, index, total int, aunts []byte) bool {
	if index < 0 || total <= 0 || total > MaxFeedsPerReport || index >= total {
		return false
	}
	if len(aunts)%32 != 0 || len(aunts)/32 > MaxMerkleAunts {
		return false
	}
	var leafBuf [FeedLeafSize]byte
	if err := EncodeFeedLeaf(leafBuf[:], leaf); err != nil {
		return false
	}
	return merkle.VerifySimpleProof(root[:], leafBuf[:], index, total, aunts)
}

func encodeHeader(dst []byte, version, scheme uint8, epoch uint64, ts int64, feedCount uint16, root [32]byte) {
	dst[0] = version
	dst[1] = scheme
	binary.BigEndian.PutUint64(dst[2:10], epoch)
	binary.BigEndian.PutUint64(dst[10:18], uint64(ts))
	binary.BigEndian.PutUint16(dst[18:20], feedCount)
	copy(dst[20:52], root[:])
}

func decodeHeader(b []byte) (version, scheme uint8, epoch uint64, ts int64, feedCount uint16, root [32]byte, err error) {
	if len(b) < ReportHeaderSize {
		err = ErrInvalidEnvelope
		return
	}
	version = b[0]
	if version != CodecVersion1 {
		err = ErrInvalidVersion
		return
	}
	scheme = b[1]
	if !isValidScheme(scheme) {
		err = ErrInvalidScheme
		return
	}
	epoch = binary.BigEndian.Uint64(b[2:10])
	ts = int64(binary.BigEndian.Uint64(b[10:18]))
	if ts <= 0 {
		err = ErrInvalidEnvelope
		return
	}
	feedCount = binary.BigEndian.Uint16(b[18:20])
	if feedCount == 0 || int(feedCount) > MaxFeedsPerReport {
		err = ErrInvalidEnvelope
		return
	}
	copy(root[:], b[20:52])
	return
}

// EncodeEd25519Proof packs indexed Ed25519 signature entries as [1B count][count * 66B].
func EncodeEd25519Proof(entries []Ed25519SigEntry) ([]byte, error) {
	n := len(entries)
	if n == 0 || n > MaxSignersV3 {
		return nil, ErrInvalidProofBytes
	}
	out := make([]byte, 1+n*Ed25519SigEntrySize)
	out[0] = uint8(n)
	for i := 0; i < n; i++ {
		if len(entries[i].Signature) != 64 || int(entries[i].SignerID) >= MaxSignersV3 {
			return nil, ErrInvalidProofBytes
		}
		off := 1 + i*Ed25519SigEntrySize
		binary.BigEndian.PutUint16(out[off:off+2], entries[i].SignerID)
		copy(out[off+2:off+Ed25519SigEntrySize], entries[i].Signature)
	}
	return out, nil
}

// DecodeEd25519Proof parses [1B count][count * 66B] with zero-copy 64-byte signature views.
func DecodeEd25519Proof(raw []byte) ([]Ed25519SigEntry, error) {
	if len(raw) < 1+Ed25519SigEntrySize {
		return nil, ErrInvalidProofBytes
	}
	count := int(raw[0])
	if count == 0 || len(raw) != 1+count*Ed25519SigEntrySize {
		return nil, ErrInvalidProofBytes
	}
	entries := make([]Ed25519SigEntry, count)
	for i := 0; i < count; i++ {
		off := 1 + i*Ed25519SigEntrySize
		entries[i] = Ed25519SigEntry{
			SignerID:  binary.BigEndian.Uint16(raw[off : off+2]),
			Signature: raw[off+2 : off+Ed25519SigEntrySize],
		}
	}
	return entries, nil
}

// EncodeBatchEnvelope serializes a sorted BatchReport and opaque verifier proof payload.
func EncodeBatchEnvelope(report BatchReport, proofBytes []byte) ([]byte, error) {
	if report.Version == 0 {
		report.Version = CodecVersion1
	}
	if report.Version != CodecVersion1 {
		return nil, ErrInvalidVersion
	}
	if !isValidScheme(report.Scheme) {
		return nil, ErrInvalidScheme
	}
	n := len(report.Feeds)
	if report.Timestamp <= 0 || n == 0 || n > MaxFeedsPerReport || len(proofBytes) > 0xffff {
		return nil, ErrInvalidEnvelope
	}
	for i := 1; i < n; i++ {
		if report.Feeds[i].FeedID <= report.Feeds[i-1].FeedID {
			return nil, ErrDuplicateOrUnsortedFeed
		}
	}
	computedRoot, err := ComputeFeedsMerkleRoot(report.Feeds)
	if err != nil {
		return nil, err
	}
	if report.MerkleRoot != computedRoot {
		return nil, ErrInvalidMerkleRoot
	}

	totalLen := ReportHeaderSize + n*FeedLeafSize + 2 + len(proofBytes)
	out := make([]byte, totalLen)
	encodeHeader(out[:ReportHeaderSize], report.Version, report.Scheme, report.CommitteeEpoch, report.Timestamp, uint16(n), report.MerkleRoot)
	for i := 0; i < n; i++ {
		off := ReportHeaderSize + i*FeedLeafSize
		if err := EncodeFeedLeaf(out[off:off+FeedLeafSize], report.Feeds[i]); err != nil {
			return nil, err
		}
	}
	proofLenOff := ReportHeaderSize + n*FeedLeafSize
	binary.BigEndian.PutUint16(out[proofLenOff:proofLenOff+2], uint16(len(proofBytes)))
	copy(out[proofLenOff+2:], proofBytes)
	return out, nil
}

// DecodeBatchEnvelope parses raw, enforces strictly ascending FeedIDs, and verifies the MerkleRoot.
func DecodeBatchEnvelope(raw []byte) (BatchReport, []byte, error) {
	version, scheme, epoch, ts, feedCount, root, err := decodeHeader(raw)
	if err != nil {
		return BatchReport{}, nil, err
	}
	n := int(feedCount)
	minLen := ReportHeaderSize + n*FeedLeafSize + 2
	if len(raw) < minLen {
		return BatchReport{}, nil, ErrInvalidEnvelope
	}
	proofLenOff := ReportHeaderSize + n*FeedLeafSize
	proofLen := int(binary.BigEndian.Uint16(raw[proofLenOff : proofLenOff+2]))
	if len(raw) != proofLenOff+2+proofLen {
		return BatchReport{}, nil, ErrInvalidEnvelope
	}

	feeds := make([]FeedLeaf, n)
	for i := 0; i < n; i++ {
		off := ReportHeaderSize + i*FeedLeafSize
		leaf, err := DecodeFeedLeaf(raw[off : off+FeedLeafSize])
		if err != nil {
			return BatchReport{}, nil, err
		}
		if i > 0 && leaf.FeedID <= feeds[i-1].FeedID {
			return BatchReport{}, nil, ErrDuplicateOrUnsortedFeed
		}
		feeds[i] = leaf
	}
	computedRoot, err := ComputeFeedsMerkleRoot(feeds)
	if err != nil {
		return BatchReport{}, nil, err
	}
	if computedRoot != root {
		return BatchReport{}, nil, ErrInvalidMerkleRoot
	}

	report := BatchReport{
		Version:        version,
		Scheme:         scheme,
		CommitteeEpoch: epoch,
		Timestamp:      ts,
		MerkleRoot:     root,
		Feeds:          feeds,
	}
	return report, raw[proofLenOff+2:], nil
}

// EncodePullEnvelope serializes a single-feed Merkle inclusion claim and verifier proof payload.
func EncodePullEnvelope(p SingleFeedProof, proofBytes []byte) ([]byte, error) {
	if p.Version == 0 {
		p.Version = CodecVersion1
	}
	if p.Version != CodecVersion1 {
		return nil, ErrInvalidVersion
	}
	if !isValidScheme(p.Scheme) {
		return nil, ErrInvalidScheme
	}
	if p.Timestamp <= 0 || p.TotalLeaves == 0 || int(p.TotalLeaves) > MaxFeedsPerReport || p.LeafIndex >= p.TotalLeaves {
		return nil, ErrInvalidEnvelope
	}
	if len(p.Aunts)%32 != 0 || len(p.Aunts)/32 > MaxMerkleAunts || len(proofBytes) > 0xffff {
		return nil, ErrInvalidMerkleProof
	}
	if !VerifyFeedInclusion(p.MerkleRoot, p.Leaf, int(p.LeafIndex), int(p.TotalLeaves), p.Aunts) {
		return nil, ErrInvalidMerkleProof
	}

	auntCount := len(p.Aunts) / 32
	totalLen := ReportHeaderSize + FeedLeafSize + 5 + len(p.Aunts) + 2 + len(proofBytes)
	out := make([]byte, totalLen)
	encodeHeader(out[:ReportHeaderSize], p.Version, p.Scheme, p.CommitteeEpoch, p.Timestamp, p.TotalLeaves, p.MerkleRoot)
	if err := EncodeFeedLeaf(out[ReportHeaderSize:ReportHeaderSize+FeedLeafSize], p.Leaf); err != nil {
		return nil, err
	}
	metaOff := ReportHeaderSize + FeedLeafSize
	binary.BigEndian.PutUint16(out[metaOff:metaOff+2], p.LeafIndex)
	binary.BigEndian.PutUint16(out[metaOff+2:metaOff+4], p.TotalLeaves)
	out[metaOff+4] = uint8(auntCount)
	copy(out[metaOff+5:metaOff+5+len(p.Aunts)], p.Aunts)
	proofLenOff := metaOff + 5 + len(p.Aunts)
	binary.BigEndian.PutUint16(out[proofLenOff:proofLenOff+2], uint16(len(proofBytes)))
	copy(out[proofLenOff+2:], proofBytes)
	return out, nil
}

// DecodePullEnvelope parses raw and verifies the leaf's native Merkle inclusion proof against MerkleRoot.
func DecodePullEnvelope(raw []byte) (SingleFeedProof, []byte, error) {
	version, scheme, epoch, ts, feedCount, root, err := decodeHeader(raw)
	if err != nil {
		return SingleFeedProof{}, nil, err
	}
	metaOff := ReportHeaderSize + FeedLeafSize
	if len(raw) < metaOff+5+2 {
		return SingleFeedProof{}, nil, ErrInvalidEnvelope
	}
	leaf, err := DecodeFeedLeaf(raw[ReportHeaderSize:metaOff])
	if err != nil {
		return SingleFeedProof{}, nil, err
	}
	leafIndex := binary.BigEndian.Uint16(raw[metaOff : metaOff+2])
	totalLeaves := binary.BigEndian.Uint16(raw[metaOff+2 : metaOff+4])
	auntCount := int(raw[metaOff+4])
	if totalLeaves != feedCount || leafIndex >= totalLeaves || auntCount > MaxMerkleAunts {
		return SingleFeedProof{}, nil, ErrInvalidMerkleProof
	}
	auntsBytesLen := auntCount * 32
	proofLenOff := metaOff + 5 + auntsBytesLen
	if len(raw) < proofLenOff+2 {
		return SingleFeedProof{}, nil, ErrInvalidEnvelope
	}
	proofLen := int(binary.BigEndian.Uint16(raw[proofLenOff : proofLenOff+2]))
	if len(raw) != proofLenOff+2+proofLen {
		return SingleFeedProof{}, nil, ErrInvalidEnvelope
	}
	aunts := raw[metaOff+5 : proofLenOff]
	if !VerifyFeedInclusion(root, leaf, int(leafIndex), int(totalLeaves), aunts) {
		return SingleFeedProof{}, nil, ErrInvalidMerkleProof
	}

	p := SingleFeedProof{
		Version:        version,
		Scheme:         scheme,
		CommitteeEpoch: epoch,
		Timestamp:      ts,
		TotalLeaves:    totalLeaves,
		MerkleRoot:     root,
		Leaf:           leaf,
		LeafIndex:      leafIndex,
		Aunts:          aunts,
	}
	return p, raw[proofLenOff+2:], nil
}

// EncodeBase64 encodes binary envelope bytes using base64.RawStdEncoding.
func EncodeBase64(raw []byte) string {
	return base64.RawStdEncoding.EncodeToString(raw)
}

// DecodeBase64 decodes base64.RawStdEncoding text into raw envelope bytes.
func DecodeBase64(s string) ([]byte, error) {
	b, err := base64.RawStdEncoding.DecodeString(s)
	if err != nil {
		return nil, ErrInvalidBase64
	}
	return b, nil
}

// DecodeBatchEnvelopeBase64 decodes a base64.RawStdEncoding batch envelope.
func DecodeBatchEnvelopeBase64(encoded string) (BatchReport, []byte, error) {
	raw, err := DecodeBase64(encoded)
	if err != nil {
		return BatchReport{}, nil, err
	}
	return DecodeBatchEnvelope(raw)
}

// DecodePullEnvelopeBase64 decodes a base64.RawStdEncoding pull inclusion envelope.
func DecodePullEnvelopeBase64(encoded string) (SingleFeedProof, []byte, error) {
	raw, err := DecodeBase64(encoded)
	if err != nil {
		return SingleFeedProof{}, nil, err
	}
	return DecodePullEnvelope(raw)
}
