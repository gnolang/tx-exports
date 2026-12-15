package attest

import (
    "crypto/sha256"
    "strconv"
)

// MaxWitnesses bounds the initial in-memory median helper. The realm must also
// enforce a corresponding registration/read limit and validate unique witnesses.
const MaxWitnesses = 31

// Slot identifies exactly one reporter's claim for one sensor at one block height.
type Slot struct {
    SensorID string
    Witness  string
    Height   int64
}

// Reading is one witness's integer-scaled measurement. Keep physical quantities
// in a documented fixed-point unit (for example milli-degrees Celsius).
type Reading struct {
    SensorID   string
    Witness    string
    Height     int64
    ValueMilli int64
    Nonce      int64
}

// encodeField is an unambiguous length-prefixed encoding. It avoids delimiter
// collisions when identifiers contain punctuation.
func encodeField(value string) string {
    return strconv.Itoa(len(value)) + ":" + value
}

// Key returns the canonical storage key for (sensor, witness, height).
// A realm can use this as its direct lookup key for O(1) expected equivocation checks.
func (s Slot) Key() string {
    return encodeField(s.SensorID) + encodeField(s.Witness) + strconv.FormatInt(s.Height, 10)
}

// Slot returns the unique witness slot occupied by this reading.
func (r Reading) Slot() Slot {
    return Slot{SensorID: r.SensorID, Witness: r.Witness, Height: r.Height}
}

// Valid reports whether the identity fields and height are usable.
func (r Reading) Valid() bool {
    return r.SensorID != "" && r.Witness != "" && r.Height > 0
}

// Digest returns a deterministic SHA-256 digest of all reading fields.
// The realm should persist this digest alongside the reading on first submission.
func (r Reading) Digest() [32]byte {
    payload := encodeField(r.SensorID) +
        encodeField(r.Witness) +
        encodeField(strconv.FormatInt(r.Height, 10)) +
        encodeField(strconv.FormatInt(r.ValueMilli, 10)) +
        encodeField(strconv.FormatInt(r.Nonce, 10))
    return sha256.Sum256([]byte(payload))
}

// SameSlot reports whether two readings compete for the same witness slot.
func SameSlot(a Reading, b Reading) bool {
    return a.SensorID == b.SensorID &&
        a.Witness == b.Witness &&
        a.Height == b.Height
}

// IsEquivocation is intended for use only after the realm has found a prior
// reading at the same slot. An identical replay is not equivocation; any changed
// reading field (including value or nonce) is a conflicting second commitment.
func IsEquivocation(previous Reading, next Reading) bool {
    return SameSlot(previous, next) && previous.Digest() != next.Digest()
}

// MedianInt64 returns the integer median of at most MaxWitnesses values.
// For an even count it returns the lower middle value, avoiding overflow and
// avoiding any floating-point arithmetic. The caller must ensure each value
// comes from a distinct registered witness for the same sensor and height.
func MedianInt64(values []int64) (int64, bool) {
    n := len(values)
    if n == 0 || n > MaxWitnesses {
        return 0, false
    }

    sorted := make([]int64, n)
    copy(sorted, values)
    for i := 1; i < n; i++ {
        value := sorted[i]
        j := i
        for j > 0 && sorted[j-1] > value {
            sorted[j] = sorted[j-1]
            j--
        }
        sorted[j] = value
    }
	return sorted[(n-1)/2], true
}

// MaxBatchSize bounds Merkle batch root computation to cap per-tx gas/storage.
const MaxBatchSize = 32

// BatchRoot computes a deterministic SHA-256 Merkle root over at most
// MaxBatchSize digests, padding odd levels by duplicating the last node.
func BatchRoot(digests [][32]byte) ([32]byte, bool) {
	n := len(digests)
	if n == 0 || n > MaxBatchSize {
		return [32]byte{}, false
	}

	level := make([][32]byte, n)
	copy(level, digests)

	for len(level) > 1 {
		if len(level)%2 == 1 {
			level = append(level, level[len(level)-1])
		}
		next := make([][32]byte, len(level)/2)
		for i := 0; i < len(level); i += 2 {
			var pair [64]byte
			copy(pair[:32], level[i][:])
			copy(pair[32:], level[i+1][:])
			next[i/2] = sha256.Sum256(pair[:])
		}
		level = next
	}
	return level[0], true
}

// ValidHeight reports whether height is positive, not in the future relative
// to nowHeight, and within maxDrift blocks of nowHeight.
func ValidHeight(height int64, nowHeight int64, maxDrift int64) bool {
	if height <= 0 || nowHeight <= 0 || height > nowHeight {
		return false
	}
	if maxDrift > 0 && nowHeight > maxDrift && height < nowHeight-maxDrift {
		return false
	}
	return true
}

// CountExcursions returns the number of readings strictly outside [minMilli, maxMilli].
func CountExcursions(values []int64, minMilli int64, maxMilli int64) int64 {
	var count int64
	for _, v := range values {
		if v < minMilli || v > maxMilli {
			count++
		}
	}
	return count
}
