// Package shamir implements k-of-n Shamir's Secret Sharing over GF(2^8) using
// the AES/Rijndael irreducible polynomial x^8 + x^4 + x^3 + x + 1 (0x11B).
//
// Designed for Vigil threshold recovery capsules on Gno.land:
//   - Zero floating point, zero external dependencies, 100% deterministic in GnoVM.
//   - Byte-identical GF(256) math to web/src/lib/shamir.ts so shards split in the
//     browser can be verified or reconstructed identically in Gno.
package shamir

import (
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"strconv"
	"strings"
)

const (
	// MinThreshold is the minimum k for meaningful threshold secret sharing.
	MinThreshold = 2
	// MaxShares caps total shards (Vigil supports up to 8 heirs; 16 allows backup shards).
	MaxShares = 16
	// MaxSecretBytes bounds secret size for safe GnoVM gas metering.
	MaxSecretBytes = 1024
)

// Share represents one evaluation point (Index, Data) of a GF(2^8) polynomial.
// Index is strictly in [1, 255] (never 0, since x=0 holds the secret).
type Share struct {
	Index byte
	Data  []byte
}

// gfAdd returns a + b in GF(2^8) (bitwise XOR).
func gfAdd(a, b byte) byte {
	return a ^ b
}

// gfMul returns a * b in GF(2^8) modulo x^8 + x^4 + x^3 + x + 1 (0x11B).
func gfMul(a, b byte) byte {
	var p byte
	for i := 0; i < 8; i++ {
		if (b & 1) != 0 {
			p ^= a
		}
		hiBit := (a & 0x80) != 0
		a <<= 1
		if hiBit {
			a ^= 0x1B
		}
		b >>= 1
	}
	return p
}

// gfInv returns the multiplicative inverse a^(-1) = a^254 in GF(2^8).
// Panics on a == 0.
func gfInv(a byte) byte {
	if a == 0 {
		panic("shamir: division by zero in GF(256)")
	}
	// Compute a^254 via square-and-multiply (254 = 0b11111110).
	var res byte = 1
	base := a
	exp := 254
	for exp > 0 {
		if (exp & 1) != 0 {
			res = gfMul(res, base)
		}
		base = gfMul(base, base)
		exp >>= 1
	}
	return res
}

// gfDiv returns a / b in GF(2^8).
func gfDiv(a, b byte) byte {
	if a == 0 {
		return 0
	}
	return gfMul(a, gfInv(b))
}

// evalPoly evaluates P(x) = coeffs[0] + coeffs[1]*x + ... + coeffs[d]*x^d in GF(2^8)
// using Horner's method.
func evalPoly(coeffs []byte, x byte) byte {
	var acc byte
	for i := len(coeffs) - 1; i >= 0; i-- {
		acc = gfAdd(gfMul(acc, x), coeffs[i])
	}
	return acc
}

// deriveCoeffs deterministically expands a 32-byte entropy seed using SHA-256
// counter mode into (threshold - 1) non-zero-leading polynomial coefficients for
// a given secret byte index.
func deriveCoeffs(seed []byte, bytePos int, count int) []byte {
	const prefix = "vigil-shamir-gf256-v1:"
	buf := make([]byte, len(prefix)+len(seed)+6)
	copy(buf, prefix)
	copy(buf[len(prefix):], seed)
	off := len(prefix) + len(seed)
	buf[off] = byte(bytePos >> 8)
	buf[off+1] = byte(bytePos)

	out := make([]byte, count)
	produced := 0
	counter := uint32(0)
	for produced < count {
		buf[off+2] = byte(counter >> 24)
		buf[off+3] = byte(counter >> 16)
		buf[off+4] = byte(counter >> 8)
		buf[off+5] = byte(counter)
		sum := sha256.Sum256(buf)
		for i := 0; i < 32; i++ {
			b := sum[i]
			if produced >= count {
				break
			}
			// Guarantee the highest-degree coefficient is non-zero so degree == k-1.
			if produced == count-1 && b == 0 {
				continue
			}
			out[produced] = b
			produced++
		}
		counter++
	}
	return out
}

// Split divides secret into `total` shares such that any `threshold` shares
// reconstruct the exact secret via Combine, while fewer than `threshold` shares
// reveal zero information about the secret.
//
// `seed` MUST be at least 32 bytes of cryptographically random entropy supplied
// off-chain by the caller (e.g. WebCrypto CSPRNG).
func Split(secret []byte, threshold, total int, seed []byte) ([]Share, error) {
	if len(secret) == 0 {
		return nil, errors.New("shamir: secret cannot be empty")
	}
	if len(secret) > MaxSecretBytes {
		return nil, errors.New("shamir: secret exceeds maximum allowed bytes")
	}
	if threshold < MinThreshold {
		return nil, errors.New("shamir: threshold must be >= 2")
	}
	if total < threshold || total > MaxShares {
		return nil, errors.New("shamir: total shares must be in [threshold, 16]")
	}
	if len(seed) < 32 {
		return nil, errors.New("shamir: entropy seed must be at least 32 bytes")
	}

	shares := make([]Share, total)
	for j := 0; j < total; j++ {
		shares[j] = Share{
			Index: byte(j + 1),
			Data:  make([]byte, len(secret)),
		}
	}

	coeffs := make([]byte, threshold)
	for pos, sByte := range secret {
		coeffs[0] = sByte
		derived := deriveCoeffs(seed, pos, threshold-1)
		copy(coeffs[1:], derived)
		for j := 0; j < total; j++ {
			shares[j].Data[pos] = evalPoly(coeffs, shares[j].Index)
		}
	}

	return shares, nil
}

// Combine reconstructs the original secret from k >= 2 distinct shares using
// Lagrange interpolation at x = 0 in GF(2^8).
func Combine(shares []Share) ([]byte, error) {
	k := len(shares)
	if k < MinThreshold {
		return nil, errors.New("shamir: at least 2 shares required")
	}
	secretLen := len(shares[0].Data)
	if secretLen == 0 {
		return nil, errors.New("shamir: empty share payload")
	}

	seen := make([]bool, 256)
	for i := 0; i < k; i++ {
		idx := shares[i].Index
		if idx == 0 {
			return nil, errors.New("shamir: share index 0 is reserved")
		}
		if seen[idx] {
			return nil, errors.New("shamir: duplicate share index")
		}
		seen[idx] = true
		if len(shares[i].Data) != secretLen {
			return nil, errors.New("shamir: mismatched share lengths")
		}
	}

	// Precompute Lagrange basis weights L_i(0) = prod_{j != i} x_j / (x_j ^ x_i).
	weights := make([]byte, k)
	for i := 0; i < k; i++ {
		var num byte = 1
		var den byte = 1
		xi := shares[i].Index
		for j := 0; j < k; j++ {
			if i == j {
				continue
			}
			xj := shares[j].Index
			num = gfMul(num, xj)
			den = gfMul(den, gfAdd(xj, xi))
		}
		weights[i] = gfDiv(num, den)
	}

	out := make([]byte, secretLen)
	for pos := 0; pos < secretLen; pos++ {
		var acc byte
		for i := 0; i < k; i++ {
			acc = gfAdd(acc, gfMul(shares[i].Data[pos], weights[i]))
		}
		out[pos] = acc
	}
	return out, nil
}

// EncodeShare formats a Share as "sh1:<index>:<hex>".
func EncodeShare(s Share) string {
	return "sh1:" + strconv.Itoa(int(s.Index)) + ":" + hex.EncodeToString(s.Data)
}

// DecodeShare parses "sh1:<index>:<hex>" back into a Share.
func DecodeShare(raw string) (Share, error) {
	parts := strings.Split(strings.TrimSpace(raw), ":")
	if len(parts) != 3 || parts[0] != "sh1" {
		return Share{}, errors.New("shamir: invalid share encoding (expected sh1:<idx>:<hex>)")
	}
	idx, err := strconv.Atoi(parts[1])
	if err != nil || idx < 1 || idx > 255 {
		return Share{}, errors.New("shamir: invalid share index")
	}
	data, err := hex.DecodeString(parts[2])
	if err != nil || len(data) == 0 {
		return Share{}, errors.New("shamir: invalid share hex payload")
	}
	return Share{Index: byte(idx), Data: data}, nil
}
