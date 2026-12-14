package dkim

import (
	"bytes"
	"crypto/ed25519"
	"crypto/sha256"
	"errors"
	"strings"

	"gno.land/p/g1dz8e8jwywzx5q285pyu8kkx2yxfqfcckkun02y/rsa"
)

// PublicKey represents a DKIM selector public key (either rsa-sha256 or ed25519-sha256).
type PublicKey struct {
	Algorithm  string // "rsa-sha256" or "ed25519-sha256"
	Modulus    []byte // big-endian RSA modulus N
	Exponent   []byte // big-endian RSA exponent E
	Ed25519Pub []byte // 32-byte Ed25519 public key
}

// VerifiedEmail holds authenticated metadata extracted from a cryptographically verified DKIM email.
type VerifiedEmail struct {
	Domain         string
	Selector       string
	Algorithm      string
	From           string
	FromAddr       string // normalized lowercase local@domain
	To             string
	Subject        string
	Date           string
	MessageID      string
	BodyHash       []byte
	EmailNullifier [32]byte // sha256(signature bytes) for replay protection
}

// InspectSignature extracts the first DKIM-Signature header's domain, selector, and algorithm
// without verifying cryptographic signatures (useful for looking up an on-chain DKIM key anchor).
func InspectSignature(rawEML string) (Signature, error) {
	headers, _, err := SplitEmail(rawEML)
	if err != nil {
		return Signature{}, err
	}
	for _, h := range headers {
		if h.Lower == "dkim-signature" {
			return ParseDKIMSignature(h.RawValue)
		}
	}
	return Signature{}, errors.New("dkim: no DKIM-Signature header found")
}

// VerifyEmail verifies a raw RFC 5322 .eml message against a trusted DKIM PublicKey
// for the expected domain and selector.
//
// Security properties enforced:
//   - Exact body hash match (bh == sha256(canonicalBody))
//   - Rejects l= body-length truncation abuse
//   - Rejects duplicate From headers unless all occurrences are covered by h=
//   - RFC 6376 §5.4.2 bottom-up duplicate header matching
//   - Bleichenbacher-proof RSA-SHA256 via p/rsa (crypto/modexp) or native Ed25519
func VerifyEmail(rawEML string, expectedDomain, expectedSelector string, pubKey PublicKey) (VerifiedEmail, error) {
	headers, body, err := SplitEmail(rawEML)
	if err != nil {
		return VerifiedEmail{}, err
	}

	// Find matching DKIM-Signature header
	dkimIdx := -1
	var sig Signature
	for i, h := range headers {
		if h.Lower != "dkim-signature" {
			continue
		}
		parsed, perr := ParseDKIMSignature(h.RawValue)
		if perr != nil {
			if expectedDomain == "" {
				return VerifiedEmail{}, perr
			}
			continue
		}
		if (expectedDomain == "" || parsed.Domain == strings.ToLower(expectedDomain)) &&
			(expectedSelector == "" || parsed.Selector == expectedSelector) {
			dkimIdx = i
			sig = parsed
			break
		}
	}
	if dkimIdx < 0 {
		return VerifiedEmail{}, errors.New("dkim: no matching DKIM-Signature header found")
	}
	if pubKey.Algorithm != "" && pubKey.Algorithm != sig.Algorithm {
		return VerifiedEmail{}, errors.New("dkim: public key algorithm mismatch")
	}

	// Anti-spoofing check: count From headers vs how many times "from" is signed in h=.
	// Rejects unsigned injected From headers (classic RFC 6376 header-oversigning attack).
	fromCount := 0
	for _, h := range headers {
		if h.Lower == "from" {
			fromCount++
		}
	}
	signedFromCount := 0
	for _, name := range sig.Headers {
		if name == "from" {
			signedFromCount++
		}
	}
	if fromCount == 0 || fromCount > signedFromCount {
		return VerifiedEmail{}, errors.New("dkim: unsigned duplicate or missing From header")
	}

	// 1. Canonicalize body and verify bh=
	canonBody := CanonicalizeBody(body, sig.BodyCanon)
	computedBH := sha256.Sum256([]byte(canonBody))
	if !bytes.Equal(computedBH[:], sig.BodyHash) {
		return VerifiedEmail{}, errors.New("dkim: body hash (bh=) mismatch")
	}

	// 2. Reconstruct signed header data bottom-up per RFC 6376 §5.4.2
	used := make([]bool, len(headers))
	var signingData strings.Builder
	var signedFrom, signedTo, signedSubject, signedDate, signedMsgID string

	for _, targetName := range sig.Headers {
		for j := len(headers) - 1; j >= 0; j-- {
			if !used[j] && headers[j].Lower == targetName {
				used[j] = true
				signingData.WriteString(CanonicalizeHeader(headers[j], sig.HeaderCanon))
				signingData.WriteString("\r\n")

				unfolded := strings.TrimSpace(strings.ReplaceAll(headers[j].RawValue, "\r\n", " "))
				switch targetName {
				case "from":
					if signedFrom == "" {
						signedFrom = unfolded
					}
				case "to":
					if signedTo == "" {
						signedTo = unfolded
					}
				case "subject":
					if signedSubject == "" {
						signedSubject = unfolded
					}
				case "date":
					if signedDate == "" {
						signedDate = unfolded
					}
				case "message-id":
					if signedMsgID == "" {
						signedMsgID = unfolded
					}
				}
				break
			}
		}
	}

	// 3. Append canonicalized DKIM-Signature header with b= value stripped (no trailing CRLF)
	strippedLine, err := StripBTagValue(headers[dkimIdx].RawLine)
	if err != nil {
		return VerifiedEmail{}, err
	}
	colon := strings.IndexByte(strippedLine, ':')
	dkimHeaderStripped := Header{
		Name:     strippedLine[:colon],
		Lower:    "dkim-signature",
		RawValue: strippedLine[colon+1:],
		RawLine:  strippedLine,
	}
	signingData.WriteString(CanonicalizeHeader(dkimHeaderStripped, sig.HeaderCanon))

	// 4. Verify cryptographic signature over SHA-256(signingData)
	headerHash := sha256.Sum256([]byte(signingData.String()))
	switch sig.Algorithm {
	case "rsa-sha256":
		if err := rsa.VerifyPKCS1v15SHA256(pubKey.Modulus, pubKey.Exponent, headerHash[:], sig.SigBytes); err != nil {
			return VerifiedEmail{}, errors.New("dkim: RSA-SHA256 verification failed: " + err.Error())
		}
	case "ed25519-sha256":
		if len(pubKey.Ed25519Pub) != 32 {
			return VerifiedEmail{}, errors.New("dkim: invalid Ed25519 public key length")
		}
		if !ed25519.Verify(pubKey.Ed25519Pub, headerHash[:], sig.SigBytes) {
			return VerifiedEmail{}, errors.New("dkim: Ed25519-SHA256 verification failed")
		}
	default:
		return VerifiedEmail{}, errors.New("dkim: unsupported signature algorithm")
	}

	nullifier := sha256.Sum256(sig.SigBytes)
	return VerifiedEmail{
		Domain:         sig.Domain,
		Selector:       sig.Selector,
		Algorithm:      sig.Algorithm,
		From:           signedFrom,
		FromAddr:       ExtractEmailAddress(signedFrom),
		To:             signedTo,
		Subject:        signedSubject,
		Date:           signedDate,
		MessageID:      signedMsgID,
		BodyHash:       sig.BodyHash,
		EmailNullifier: nullifier,
	}, nil
}
