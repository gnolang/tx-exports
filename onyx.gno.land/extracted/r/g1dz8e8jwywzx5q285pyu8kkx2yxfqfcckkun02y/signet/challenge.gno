package signet

import (
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"
)

// BuildChallenge constructs the exact domain-separated 32-byte SHA-256 challenge
// that a hardware Passkey must sign via W3C WebAuthn.
//
// Binding every single execution parameter (ChainID, PkgPath, AccountID, Nonce,
// ActionType, Target, Amount, PayloadHash, MaxRelayerFee, DeadlineHeight) ensures
// an untrusted gasless relayer cannot tamper with any field without invalidating
// the P-256 signature.
func BuildChallenge(
	chainID string,
	pkgPath string,
	accountID string,
	nonce uint64,
	actionType string,
	target string,
	amountUgnot int64,
	payloadHashHex string,
	maxRelayerFee int64,
	deadlineHeight int64,
) [32]byte {
	var sb strings.Builder
	sb.Grow(160)
	sb.WriteString("SIGNET_V1|")
	sb.WriteString(chainID)
	sb.WriteByte('|')
	sb.WriteString(pkgPath)
	sb.WriteByte('|')
	sb.WriteString(accountID)
	sb.WriteByte('|')
	sb.WriteString(strconv.FormatUint(nonce, 10))
	sb.WriteByte('|')
	sb.WriteString(actionType)
	sb.WriteByte('|')
	sb.WriteString(target)
	sb.WriteByte('|')
	sb.WriteString(strconv.FormatInt(amountUgnot, 10))
	sb.WriteByte('|')
	sb.WriteString(strings.ToLower(payloadHashHex))
	sb.WriteByte('|')
	sb.WriteString(strconv.FormatInt(maxRelayerFee, 10))
	sb.WriteByte('|')
	sb.WriteString(strconv.FormatInt(deadlineHeight, 10))
	return sha256.Sum256([]byte(sb.String()))
}

// ComputeChallengeHex is a pure read-only helper callable via vm/qeval so clients and
// relayers can deterministically derive the exact 64-char hex challenge expected on-chain.
func ComputeChallengeHex(
	chainID string,
	accountID string,
	nonce uint64,
	actionType string,
	target string,
	amountUgnot int64,
	payloadHashHex string,
	maxRelayerFee int64,
	deadlineHeight int64,
) string {
	h := BuildChallenge(
		chainID, PkgPath, accountID, nonce, actionType,
		target, amountUgnot, payloadHashHex, maxRelayerFee, deadlineHeight,
	)
	return hex.EncodeToString(h[:])
}

// PayloadHashHex returns the lowercase SHA-256 hex digest of an arbitrary payload string.
func PayloadHashHex(payload string) string {
	h := sha256.Sum256([]byte(payload))
	return hex.EncodeToString(h[:])
}

// ComputeGuardianHash computes the salted SHA-256 commitment stored on-chain for DKIM recovery:
// sha256(strings.ToLower(strings.TrimSpace(email)) + "|" + salt).
func ComputeGuardianHash(normalizedEmail, salt string) [32]byte {
	clean := strings.ToLower(strings.TrimSpace(normalizedEmail))
	return sha256.Sum256([]byte(clean + "|" + salt))
}

// ComputeGuardianHashHex returns the hex-encoded guardian commitment for client-side onboarding.
func ComputeGuardianHashHex(normalizedEmail, salt string) string {
	h := ComputeGuardianHash(normalizedEmail, salt)
	return hex.EncodeToString(h[:])
}
