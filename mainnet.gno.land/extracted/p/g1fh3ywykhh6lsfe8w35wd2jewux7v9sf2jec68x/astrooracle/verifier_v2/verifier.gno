package verifier_v2

import (
	"crypto/ed25519"
	"encoding/hex"
	"errors"
	"sort"

	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrooracle/types_v2"
)

var (
	ErrInvalidSigner       = errors.New("astrooracle/verifier_v2: invalid ed25519 signer public key")
	ErrSignerExists        = errors.New("astrooracle/verifier_v2: signer already registered")
	ErrSignerNotFound      = errors.New("astrooracle/verifier_v2: signer not found")
	ErrInvalidThreshold    = errors.New("astrooracle/verifier_v2: invalid threshold")
	ErrThresholdBelowCount = errors.New("astrooracle/verifier_v2: cannot remove signer below threshold")
	ErrInsufficientQuorum  = errors.New("astrooracle/verifier_v2: insufficient valid signer quorum")
	ErrDuplicateSigner     = errors.New("astrooracle/verifier_v2: duplicate signer in batch")
	ErrUnauthorizedSigner  = errors.New("astrooracle/verifier_v2: unauthorized signer")
	ErrInvalidSignature    = errors.New("astrooracle/verifier_v2: invalid ed25519 signature")
	ErrInvalidPrice        = errors.New("astrooracle/verifier_v2: price must be positive")
	ErrStaleObservation    = errors.New("astrooracle/verifier_v2: observation exceeds max publish age")
	ErrFutureObservation   = errors.New("astrooracle/verifier_v2: observation exceeds max future skew")
	ErrTimestampSpread     = errors.New("astrooracle/verifier_v2: observation timestamps spread too wide")
	ErrInvalidMaxSpread    = errors.New("astrooracle/verifier_v2: maxSpread must be positive")
)

// SignerInfo stores metadata and decoded Ed25519 key bytes for an authorized signer.
type SignerInfo struct {
	PubKeyHex string
	PubKey    []byte
	Label     string
	Active    bool
}

// SignerSet manages the M-of-N authorized Ed25519 signer quorum.
type SignerSet struct {
	signers   map[string]*SignerInfo
	count     int
	threshold int
}

// VerifiedBatch holds the deterministic median result across M-of-N valid signers.
type VerifiedBatch struct {
	MedianPrice     uint64
	MedianTimestamp int64
	MinTimestamp    int64
	MaxTimestamp    int64
	SignerCount     int
	Observations    []types_v2.SignedObservation
}

// NewSignerSet initializes a SignerSet with a minimum required quorum threshold.
func NewSignerSet(threshold int) *SignerSet {
	if threshold < 1 {
		threshold = 1
	}
	return &SignerSet{
		signers:   make(map[string]*SignerInfo),
		count:     0,
		threshold: threshold,
	}
}

// AddSigner registers a 32-byte Ed25519 public key (hex encoded).
func (s *SignerSet) AddSigner(pubKeyHex, label string) error {
	norm := types_v2.NormalizeHex(pubKeyHex)
	pubBytes, err := hex.DecodeString(norm)
	if err != nil || len(pubBytes) != 32 {
		return ErrInvalidSigner
	}
	if _, exists := s.signers[norm]; exists {
		return ErrSignerExists
	}
	s.signers[norm] = &SignerInfo{
		PubKeyHex: norm,
		PubKey:    pubBytes,
		Label:     label,
		Active:    true,
	}
	s.count++
	return nil
}

// RemoveSigner removes an existing signer while preventing active count from falling below threshold (unless emptying to 0).
func (s *SignerSet) RemoveSigner(pubKeyHex string) error {
	norm := types_v2.NormalizeHex(pubKeyHex)
	if _, exists := s.signers[norm]; !exists {
		return ErrSignerNotFound
	}
	if s.count-1 > 0 && s.count-1 < s.threshold {
		return ErrThresholdBelowCount
	}
	delete(s.signers, norm)
	s.count--
	return nil
}

// SetThreshold updates the minimum required signer quorum (must be >= 1 and <= active signers when signers exist).
func (s *SignerSet) SetThreshold(threshold int) error {
	if threshold < 1 {
		return ErrInvalidThreshold
	}
	if s.count > 0 && threshold > s.count {
		return ErrInvalidThreshold
	}
	s.threshold = threshold
	return nil
}

// HasSigner returns whether pubKeyHex is an active registered signer.
func (s *SignerSet) HasSigner(pubKeyHex string) bool {
	norm := types_v2.NormalizeHex(pubKeyHex)
	info, ok := s.signers[norm]
	if !ok {
		return false
	}
	return info.Active
}

// Count returns the total number of registered signers.
func (s *SignerSet) Count() int {
	return s.count
}

// Threshold returns the required M-of-N quorum size.
func (s *SignerSet) Threshold() int {
	return s.threshold
}

// List returns deep-copied SignerInfo records in deterministic lexicographical order.
func (s *SignerSet) List() []SignerInfo {
	keys := make([]string, 0, len(s.signers))
	for k := range s.signers {
		keys = append(keys, k)
	}
	sort.Strings(keys)

	out := make([]SignerInfo, 0, len(keys))
	for _, k := range keys {
		src := s.signers[k]
		pkCopy := make([]byte, len(src.PubKey))
		copy(pkCopy, src.PubKey)
		out = append(out, SignerInfo{
			PubKeyHex: src.PubKeyHex,
			PubKey:    pkCopy,
			Label:     src.Label,
			Active:    src.Active,
		})
	}
	return out
}

// VerifyAndAggregate verifies M-of-N unique Ed25519 observations and returns their deterministic medians.
func (s *SignerSet) VerifyAndAggregate(
	chainID, realmPath, feedID string,
	decimals uint8,
	obs []types_v2.SignedObservation,
	now, maxPublishAge, maxFutureSkew, maxSpread int64,
) (VerifiedBatch, error) {
	if maxSpread <= 0 {
		return VerifiedBatch{}, ErrInvalidMaxSpread
	}
	if s.threshold < 1 || s.count < s.threshold || len(obs) < s.threshold {
		return VerifiedBatch{}, ErrInsufficientQuorum
	}

	seen := make(map[string]bool, len(obs))
	prices := make([]uint64, 0, len(obs))
	timestamps := make([]int64, 0, len(obs))
	normalized := make([]types_v2.SignedObservation, 0, len(obs))
	var minTs, maxTs int64

	for i, o := range obs {
		if o.Price == 0 {
			return VerifiedBatch{}, ErrInvalidPrice
		}
		if o.Timestamp <= 0 {
			return VerifiedBatch{}, ErrStaleObservation
		}
		if o.Timestamp > now+maxFutureSkew {
			return VerifiedBatch{}, ErrFutureObservation
		}
		if maxPublishAge > 0 && now-o.Timestamp > maxPublishAge {
			return VerifiedBatch{}, ErrStaleObservation
		}

		pubHex := types_v2.NormalizeHex(o.PubKeyHex)
		if seen[pubHex] {
			return VerifiedBatch{}, ErrDuplicateSigner
		}
		info, ok := s.signers[pubHex]
		if !ok || !info.Active {
			return VerifiedBatch{}, ErrUnauthorizedSigner
		}

		sigHex := types_v2.NormalizeHex(o.SignatureHex)
		sigBytes, err := hex.DecodeString(sigHex)
		if err != nil || len(sigBytes) != 64 {
			return VerifiedBatch{}, ErrInvalidSignature
		}

		digest := types_v2.SigningDigest(chainID, realmPath, feedID, o.Price, decimals, o.Timestamp)
		if !ed25519.Verify(info.PubKey, digest[:], sigBytes) {
			return VerifiedBatch{}, ErrInvalidSignature
		}

		seen[pubHex] = true
		prices = append(prices, o.Price)
		timestamps = append(timestamps, o.Timestamp)
		normalized = append(normalized, types_v2.SignedObservation{
			Price:        o.Price,
			Timestamp:    o.Timestamp,
			PubKeyHex:    pubHex,
			SignatureHex: sigHex,
		})

		if i == 0 || o.Timestamp < minTs {
			minTs = o.Timestamp
		}
		if i == 0 || o.Timestamp > maxTs {
			maxTs = o.Timestamp
		}
	}

	if maxTs-minTs > maxSpread {
		return VerifiedBatch{}, ErrTimestampSpread
	}

	return VerifiedBatch{
		MedianPrice:     medianUint64(prices),
		MedianTimestamp: medianInt64(timestamps),
		MinTimestamp:    minTs,
		MaxTimestamp:    maxTs,
		SignerCount:     len(prices),
		Observations:    normalized,
	}, nil
}

func medianUint64(vals []uint64) uint64 {
	for i := 1; i < len(vals); i++ {
		key := vals[i]
		j := i - 1
		for j >= 0 && vals[j] > key {
			vals[j+1] = vals[j]
			j--
		}
		vals[j+1] = key
	}
	n := len(vals)
	if n%2 == 1 {
		return vals[n/2]
	}
	a, b := vals[n/2-1], vals[n/2]
	return a + (b-a)/2
}

func medianInt64(vals []int64) int64 {
	for i := 1; i < len(vals); i++ {
		key := vals[i]
		j := i - 1
		for j >= 0 && vals[j] > key {
			vals[j+1] = vals[j]
			j--
		}
		vals[j+1] = key
	}
	n := len(vals)
	if n%2 == 1 {
		return vals[n/2]
	}
	a, b := vals[n/2-1], vals[n/2]
	return a + (b-a)/2
}
