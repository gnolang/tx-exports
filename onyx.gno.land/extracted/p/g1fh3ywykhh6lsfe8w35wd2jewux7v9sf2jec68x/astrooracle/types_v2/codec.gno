package types_v2

import (
	"crypto/sha256"
	"encoding/binary"
	"errors"
	"strconv"
	"strings"
)

const (
	MaxObservationsPerFeed = 64
	MaxFeedsPerBatch       = 32
)

var ErrInvalidPackedData = errors.New("astrooracle/types_v2: invalid packed observation data")

// EncodeSigningPayload produces the exact binary payload signed by off-chain signers.
func EncodeSigningPayload(chainID, realmPath, feedID string, price uint64, decimals uint8, timestamp int64) []byte {
	totalLen := len(DomainV1) + 2 + len(chainID) + 2 + len(realmPath) + 2 + len(feedID) + 8 + 1 + 8
	buf := make([]byte, 0, totalLen)
	buf = append(buf, DomainV1...)
	buf = appendLenPrefixed(buf, chainID)
	buf = appendLenPrefixed(buf, realmPath)
	buf = appendLenPrefixed(buf, feedID)

	var num [8]byte
	binary.BigEndian.PutUint64(num[:], price)
	buf = append(buf, num[:]...)
	buf = append(buf, decimals)
	binary.BigEndian.PutUint64(num[:], uint64(timestamp))
	buf = append(buf, num[:]...)
	return buf
}

func appendLenPrefixed(dst []byte, s string) []byte {
	if len(s) > 0xffff {
		panic("astrooracle/types_v2: string exceeds uint16 length prefix")
	}
	var lenBuf [2]byte
	binary.BigEndian.PutUint16(lenBuf[:], uint16(len(s)))
	dst = append(dst, lenBuf[:]...)
	return append(dst, s...)
}

// SigningDigest returns the SHA-256 digest over the canonical signing payload.
func SigningDigest(chainID, realmPath, feedID string, price uint64, decimals uint8, timestamp int64) [32]byte {
	payload := EncodeSigningPayload(chainID, realmPath, feedID, price, decimals, timestamp)
	return sha256.Sum256(payload)
}

// NormalizeHex lowercases hex input and removes any optional "0x" prefix.
func NormalizeHex(s string) string {
	s = strings.TrimSpace(strings.ToLower(s))
	return strings.TrimPrefix(s, "0x")
}

func isLowerHex(s string) bool {
	if len(s) == 0 {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		isDigit := c >= '0' && c <= '9'
		isHex := c >= 'a' && c <= 'f'
		if !isDigit && !isHex {
			return false
		}
	}
	return true
}

// ParsePackedObservations decodes semicolon-delimited "price,timestamp,pubKeyHex,sigHex" records.
func ParsePackedObservations(packed string) ([]SignedObservation, error) {
	packed = strings.TrimSpace(packed)
	if packed == "" {
		return nil, ErrInvalidPackedData
	}

	items := strings.Split(packed, ";")
	if len(items) > MaxObservationsPerFeed {
		return nil, ErrInvalidPackedData
	}
	out := make([]SignedObservation, 0, len(items))
	for _, item := range items {
		item = strings.TrimSpace(item)
		if item == "" {
			return nil, ErrInvalidPackedData
		}
		fields := strings.Split(item, ",")
		if len(fields) != 4 {
			return nil, ErrInvalidPackedData
		}
		price, err := strconv.ParseUint(strings.TrimSpace(fields[0]), 10, 64)
		if err != nil || price == 0 {
			return nil, ErrInvalidPackedData
		}
		ts, err := strconv.ParseInt(strings.TrimSpace(fields[1]), 10, 64)
		if err != nil || ts <= 0 {
			return nil, ErrInvalidPackedData
		}
		pub := NormalizeHex(fields[2])
		sig := NormalizeHex(fields[3])
		if len(pub) != 64 || len(sig) != 128 || !isLowerHex(pub) || !isLowerHex(sig) {
			return nil, ErrInvalidPackedData
		}
		out = append(out, SignedObservation{
			Price:        price,
			Timestamp:    ts,
			PubKeyHex:    pub,
			SignatureHex: sig,
		})
	}
	return out, nil
}

// ParsePackedBatch decodes newline-separated "feedID|packedObs" records.
func ParsePackedBatch(packed string) ([]BatchFeedUpdate, error) {
	packed = strings.TrimSpace(packed)
	if packed == "" {
		return nil, ErrInvalidPackedData
	}

	lines := strings.Split(packed, "\n")
	if len(lines) > MaxFeedsPerBatch {
		return nil, ErrInvalidPackedData
	}
	out := make([]BatchFeedUpdate, 0, len(lines))
	for _, line := range lines {
		line = strings.TrimSpace(line)
		if line == "" {
			continue
		}
		idx := strings.IndexByte(line, '|')
		if idx <= 0 || idx >= len(line)-1 {
			return nil, ErrInvalidPackedData
		}
		feedID := strings.TrimSpace(line[:idx])
		obs, err := ParsePackedObservations(line[idx+1:])
		if err != nil {
			return nil, err
		}
		out = append(out, BatchFeedUpdate{
			FeedID:       feedID,
			Observations: obs,
		})
	}
	if len(out) == 0 {
		return nil, ErrInvalidPackedData
	}
	return out, nil
}
