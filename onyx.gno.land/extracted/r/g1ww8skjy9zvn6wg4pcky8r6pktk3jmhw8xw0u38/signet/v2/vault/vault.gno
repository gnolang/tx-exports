// Package vault implements Signet v2: Native WebAuthn / Passkey Smart Accounts on Gno.land.
//
// Accounts are controlled directly by hardware authenticators (Apple TouchID/FaceID,
// Windows Hello, Android Keystore, YubiKey) using pure-Gno NIST P-256 (ES256) or
// native Ed25519 (EdDSA) verification. Any relayer can broadcast a user's signed
// WebAuthn assertion; authorization is enforced 100% cryptographically on-chain
// with chain-ID + realm-path domain separation, monotonic signCount anti-cloning,
// atomic batch transfers, scoped revocable session keys, and 2-of-N guardian recovery.
package vault

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"crypto/ed25519"
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"

	"gno.land/p/g1ww8skjy9zvn6wg4pcky8r6pktk3jmhw8xw0u38/signet/v2/p256"
	"gno.land/p/g1ww8skjy9zvn6wg4pcky8r6pktk3jmhw8xw0u38/signet/v2/webauthn"
)

const (
	DefaultDenom       = "ugnot"
	MaxGuardians       = 5
	MaxBatchRecipients = 10
	MaxAuditLogs       = 40
	VaultPkgPath       = "gno.land/r/g1ww8skjy9zvn6wg4pcky8r6pktk3jmhw8xw0u38/signet/v2/vault"
)

type SessionKey struct {
	KeyID        string
	PubKey       []byte // 32-byte Ed25519 public key
	MaxPerTx     int64
	Allowance    int64
	Spent        int64
	ExpiryHeight int64
	Nonce        uint64
	Revoked      bool
}

type AuditEntry struct {
	Action string
	Detail string
	Height int64
	Signer string // "passkey:ES256", "passkey:EdDSA", "session:<id>", "guardian"
}

type Account struct {
	ID            string
	RPID          string
	Origin        string
	Alg           int // -7 (ES256 P-256) or -8 (EdDSA Ed25519)
	PubKeyHex     string
	PubKeyX       []byte
	PubKeyY       []byte
	PubKeyEd      []byte
	Comb          *p256.CombTable
	RequireUV     bool
	Nonce         uint64
	LastSignCount uint32
	BalanceUgnot  int64
	CreatedHeight int64
	TxCount       uint64
	Sessions      map[string]*SessionKey
	SessionOrder  []string
	Guardians     []address
	GuardianVotes map[string]map[string]bool // "alg:newPubKeyHex" -> guardianAddr -> true
	Audit         []AuditEntry
}

var (
	accounts      map[string]*Account
	accountOrder  []string
	totalTxCount  uint64
	totalVolUgnot int64
)

func init() {
	resetVault()
}

func resetVault() {
	accounts = make(map[string]*Account)
	accountOrder = nil
	totalTxCount = 0
	totalVolUgnot = 0
}

func domainPrefix() string {
	return "signet:v2:" + runtime.ChainID() + ":" + VaultPkgPath + ":"
}

// GetDomainPrefix returns the active chain-ID + realm-path domain separation prefix.
func GetDomainPrefix() string {
	return domainPrefix()
}

func validateAccountID(raw string) string {
	id := strings.ToLower(strings.TrimSpace(raw))
	if len(id) < 3 || len(id) > 32 {
		panic("accountID must be 3 to 32 characters")
	}
	for i := 0; i < len(id); i++ {
		c := id[i]
		ok := (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '_' || c == '-'
		if !ok {
			panic("accountID must be lowercase alphanumeric, underscore, or hyphen")
		}
	}
	return id
}

func appendAudit(a *Account, action, detail, signer string) {
	a.Audit = append(a.Audit, AuditEntry{
		Action: action,
		Detail: detail,
		Height: runtime.ChainHeight(),
		Signer: signer,
	})
	if len(a.Audit) > MaxAuditLogs {
		a.Audit = a.Audit[len(a.Audit)-MaxAuditLogs:]
	}
}

// CreateAccount registers a new Passkey-controlled Smart Account and optionally funds it.
// Enforces direct user call so no intermediary realm can spoof unsafe.OriginSend().
func CreateAccount(
	cur realm,
	accountID string,
	rpID string,
	origin string,
	alg int,
	pubKeyHex string,
	requireUV bool,
) {
	if !cur.Previous().IsUserCall() {
		panic("direct user call required")
	}
	id := validateAccountID(accountID)
	if _, exists := accounts[id]; exists {
		panic("account ID already registered")
	}
	rpID = strings.TrimSpace(rpID)
	origin = strings.TrimSpace(origin)
	if rpID == "" || origin == "" {
		panic("rpID and origin are required")
	}

	rawPub, err := hex.DecodeString(strings.TrimPrefix(strings.TrimSpace(pubKeyHex), "0x"))
	if err != nil {
		panic("invalid hex public key")
	}

	acct := &Account{
		ID:            id,
		RPID:          rpID,
		Origin:        origin,
		Alg:           alg,
		PubKeyHex:     hex.EncodeToString(rawPub),
		RequireUV:     requireUV,
		CreatedHeight: runtime.ChainHeight(),
		Sessions:      make(map[string]*SessionKey),
		GuardianVotes: make(map[string]map[string]bool),
	}

	switch alg {
	case webauthn.AlgES256:
		pk, ok := p256.ParseUncompressedPubKey(rawPub)
		if !ok {
			panic("invalid NIST P-256 uncompressed public key (not on curve)")
		}
		comb, ok := p256.BuildCombTable(pk.X, pk.Y)
		if !ok {
			panic("failed to precompute P-256 comb table")
		}
		acct.PubKeyX = pk.X
		acct.PubKeyY = pk.Y
		acct.Comb = comb
	case webauthn.AlgEdDSA:
		if len(rawPub) != 32 {
			panic("Ed25519 public key must be 32 bytes")
		}
		acct.PubKeyEd = rawPub
	default:
		panic("unsupported COSE algorithm (use -7 for ES256/P-256 or -8 for EdDSA/Ed25519)")
	}

	// Accept optional initial ugnot deposit safely (direct user call enforced above)
	sent := unsafe.OriginSend().AmountOf(DefaultDenom)
	if sent > 0 {
		b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		if b.GetCoin(cur.Address(), DefaultDenom) < sent {
			panic("insufficient ugnot received")
		}
		acct.BalanceUgnot = sent
	}

	accounts[id] = acct
	accountOrder = append(accountOrder, id)
	appendAudit(acct, "AccountCreated", "alg="+strconv.Itoa(alg)+" deposit="+strconv.FormatInt(sent, 10), "init")

	chain.Emit(
		"PasskeyAccountCreated",
		"accountId", id,
		"alg", strconv.Itoa(alg),
		"rpId", rpID,
		"depositUgnot", strconv.FormatInt(sent, 10),
	)
}

// Deposit adds ugnot to an existing Passkey Smart Account's balance.
func Deposit(cur realm, accountID string) {
	if !cur.Previous().IsUserCall() {
		panic("direct user call required")
	}
	id := validateAccountID(accountID)
	acct, ok := accounts[id]
	if !ok {
		panic("account not found")
	}
	amt := unsafe.OriginSend().AmountOf(DefaultDenom)
	if amt <= 0 {
		panic("must attach positive ugnot to deposit")
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	if b.GetCoin(cur.Address(), DefaultDenom) < amt {
		panic("insufficient ugnot received")
	}
	acct.BalanceUgnot += amt
	appendAudit(acct, "Deposited", strconv.FormatInt(amt, 10)+" ugnot", "deposit")

	chain.Emit(
		"VaultDeposited",
		"accountId", id,
		"amountUgnot", strconv.FormatInt(amt, 10),
		"newBalanceUgnot", strconv.FormatInt(acct.BalanceUgnot, 10),
	)
}

// --- Deterministic Domain-Separated Challenge Builders ---

func ComputeTransferChallengeHex(accountID, toAddrStr string, amountUgnot int64, memo string) string {
	acct, ok := accounts[validateAccountID(accountID)]
	if !ok {
		panic("account not found")
	}
	ch := transferChallenge(acct.ID, acct.Nonce, strings.TrimSpace(toAddrStr), amountUgnot, memo)
	return hex.EncodeToString(ch[:])
}

func ComputeBatchTransferChallengeHex(accountID, recipientsCSV, amountsCSV, memo string) string {
	acct, ok := accounts[validateAccountID(accountID)]
	if !ok {
		panic("account not found")
	}
	ch := batchTransferChallenge(acct.ID, acct.Nonce, recipientsCSV, amountsCSV, memo)
	return hex.EncodeToString(ch[:])
}

func ComputeSessionAddChallengeHex(accountID, keyID, edPubHex string, maxPerTx, allowance, expiryHeight int64) string {
	acct, ok := accounts[validateAccountID(accountID)]
	if !ok {
		panic("account not found")
	}
	ch := sessionAddChallenge(acct.ID, acct.Nonce, validateAccountID(keyID), edPubHex, maxPerTx, allowance, expiryHeight)
	return hex.EncodeToString(ch[:])
}

func ComputeSessionRevokeChallengeHex(accountID, keyID string) string {
	acct, ok := accounts[validateAccountID(accountID)]
	if !ok {
		panic("account not found")
	}
	ch := sessionRevokeChallenge(acct.ID, acct.Nonce, validateAccountID(keyID))
	return hex.EncodeToString(ch[:])
}

func ComputeGuardiansChallengeHex(accountID, guardiansCSV string) string {
	acct, ok := accounts[validateAccountID(accountID)]
	if !ok {
		panic("account not found")
	}
	_, canonical := parseStrictGuardians(guardiansCSV)
	ch := guardiansChallenge(acct.ID, acct.Nonce, canonical)
	return hex.EncodeToString(ch[:])
}

func ComputeCancelRecoveryChallengeHex(accountID string) string {
	acct, ok := accounts[validateAccountID(accountID)]
	if !ok {
		panic("account not found")
	}
	ch := cancelRecoveryChallenge(acct.ID, acct.Nonce)
	return hex.EncodeToString(ch[:])
}

func transferChallenge(accountID string, nonce uint64, toAddr string, amount int64, memo string) [32]byte {
	msg := domainPrefix() + "transfer:" + accountID + ":" +
		strconv.FormatUint(nonce, 10) + ":" +
		toAddr + ":" +
		strconv.FormatInt(amount, 10) + ":" +
		memo
	return sha256.Sum256([]byte(msg))
}

func batchTransferChallenge(accountID string, nonce uint64, recipientsCSV, amountsCSV, memo string) [32]byte {
	msg := domainPrefix() + "batch_transfer:" + accountID + ":" +
		strconv.FormatUint(nonce, 10) + ":" +
		recipientsCSV + ":" +
		amountsCSV + ":" +
		memo
	return sha256.Sum256([]byte(msg))
}

func sessionAddChallenge(accountID string, nonce uint64, keyID, edPubHex string, maxPerTx, allowance, expiry int64) [32]byte {
	msg := domainPrefix() + "add_session:" + accountID + ":" +
		strconv.FormatUint(nonce, 10) + ":" +
		keyID + ":" +
		strings.ToLower(strings.TrimPrefix(strings.TrimSpace(edPubHex), "0x")) + ":" +
		strconv.FormatInt(maxPerTx, 10) + ":" +
		strconv.FormatInt(allowance, 10) + ":" +
		strconv.FormatInt(expiry, 10)
	return sha256.Sum256([]byte(msg))
}

func sessionRevokeChallenge(accountID string, nonce uint64, keyID string) [32]byte {
	msg := domainPrefix() + "revoke_session:" + accountID + ":" +
		strconv.FormatUint(nonce, 10) + ":" +
		keyID
	return sha256.Sum256([]byte(msg))
}

func guardiansChallenge(accountID string, nonce uint64, canonicalCSV string) [32]byte {
	msg := domainPrefix() + "guardians:" + accountID + ":" +
		strconv.FormatUint(nonce, 10) + ":" +
		canonicalCSV
	return sha256.Sum256([]byte(msg))
}

func cancelRecoveryChallenge(accountID string, nonce uint64) [32]byte {
	msg := domainPrefix() + "cancel_recovery:" + accountID + ":" +
		strconv.FormatUint(nonce, 10)
	return sha256.Sum256([]byte(msg))
}

func sessionTransferMessage(accountID, keyID string, skNonce uint64, toAddr string, amount int64, memo string) string {
	return domainPrefix() + "session_transfer:" + accountID + ":" + keyID + ":" +
		strconv.FormatUint(skNonce, 10) + ":" +
		toAddr + ":" +
		strconv.FormatInt(amount, 10) + ":" +
		memo
}

func verifyAccountPasskey(acct *Account, challenge []byte, authDataHex, clientDataJSON, sigHex string) string {
	authBytes, err := hex.DecodeString(strings.TrimPrefix(strings.TrimSpace(authDataHex), "0x"))
	if err != nil {
		panic("invalid authenticatorData hex")
	}
	sigBytes, err := hex.DecodeString(strings.TrimPrefix(strings.TrimSpace(sigHex), "0x"))
	if err != nil {
		panic("invalid signature hex")
	}

	opts := webauthn.VerifyOptions{
		ExpectedRPID:      acct.RPID,
		ExpectedOrigin:    acct.Origin,
		ExpectedChallenge: challenge,
		RequireUV:         acct.RequireUV,
	}
	assertion := webauthn.Assertion{
		AuthenticatorData: authBytes,
		ClientDataJSON:    []byte(clientDataJSON),
		Signature:         sigBytes,
	}

	var parsed *webauthn.ParsedAuthData
	var signerTag string
	if acct.Alg == webauthn.AlgES256 {
		parsed, err = webauthn.VerifyP256Assertion(acct.PubKeyX, acct.PubKeyY, acct.Comb, assertion, opts)
		signerTag = "passkey:ES256"
	} else {
		parsed, err = webauthn.VerifyEd25519Assertion(acct.PubKeyEd, assertion, opts)
		signerTag = "passkey:EdDSA"
	}
	if err != nil {
		panic("passkey verification failed: " + err.Error())
	}

	// Hardware clone detection: once a non-zero signCount is observed, strictly enforce monotonic growth
	// even if a cloned/spoofed assertion sends signCount == 0.
	if parsed.SignCount > 0 || acct.LastSignCount > 0 {
		if parsed.SignCount <= acct.LastSignCount {
			panic("authenticator signCount rollback detected (possible cloned key)")
		}
		acct.LastSignCount = parsed.SignCount
	}
	return signerTag
}

// ExecuteTransfer executes a GNOT transfer authorized purely by the account's WebAuthn Passkey.
// Any relayer can submit this transaction on behalf of the user (gasless UX).
func ExecuteTransfer(
	cur realm,
	accountID string,
	toAddrStr string,
	amountUgnot int64,
	memo string,
	authDataHex string,
	clientDataJSON string,
	sigHex string,
) {
	id := validateAccountID(accountID)
	acct, ok := accounts[id]
	if !ok {
		panic("account not found")
	}
	toAddr := address(strings.TrimSpace(toAddrStr))
	if !toAddr.IsValid() {
		panic("invalid recipient address")
	}
	if amountUgnot <= 0 {
		panic("amount must be positive")
	}
	if acct.BalanceUgnot < amountUgnot {
		panic("insufficient vault balance")
	}

	ch := transferChallenge(acct.ID, acct.Nonce, toAddr.String(), amountUgnot, memo)
	signerTag := verifyAccountPasskey(acct, ch[:], authDataHex, clientDataJSON, sigHex)

	// State transition after cryptographic verification (CEI pattern)
	acct.Nonce++
	acct.BalanceUgnot -= amountUgnot
	acct.TxCount++
	totalTxCount++
	totalVolUgnot += amountUgnot

	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), toAddr, chain.NewCoins(chain.NewCoin(DefaultDenom, amountUgnot)))

	appendAudit(acct, "Transfer", strconv.FormatInt(amountUgnot, 10)+" ugnot -> "+toAddr.String(), signerTag)

	chain.Emit(
		"PasskeyTransferExecuted",
		"accountId", id,
		"to", toAddr.String(),
		"amountUgnot", strconv.FormatInt(amountUgnot, 10),
		"nonce", strconv.FormatUint(acct.Nonce-1, 10),
		"signer", signerTag,
	)
}

// ExecuteBatchTransfer atomically pays up to 10 recipients in a single Passkey signature.
func ExecuteBatchTransfer(
	cur realm,
	accountID string,
	recipientsCSV string,
	amountsCSV string,
	memo string,
	authDataHex string,
	clientDataJSON string,
	sigHex string,
) {
	id := validateAccountID(accountID)
	acct, ok := accounts[id]
	if !ok {
		panic("account not found")
	}

	rawRecips := strings.Split(recipientsCSV, ",")
	rawAmts := strings.Split(amountsCSV, ",")
	if len(rawRecips) == 0 || len(rawRecips) > MaxBatchRecipients || len(rawRecips) != len(rawAmts) {
		panic("invalid batch recipients or amounts length")
	}

	recips := make([]address, len(rawRecips))
	amts := make([]int64, len(rawAmts))
	normRecips := make([]string, len(rawRecips))
	normAmts := make([]string, len(rawAmts))
	var total int64

	for i := 0; i < len(rawRecips); i++ {
		a := address(strings.TrimSpace(rawRecips[i]))
		if !a.IsValid() {
			panic("invalid recipient address in batch")
		}
		v, err := strconv.ParseInt(strings.TrimSpace(rawAmts[i]), 10, 64)
		if err != nil || v <= 0 {
			panic("invalid amount in batch")
		}
		if v > acct.BalanceUgnot-total {
			panic("insufficient vault balance for batch")
		}
		recips[i] = a
		amts[i] = v
		normRecips[i] = a.String()
		normAmts[i] = strconv.FormatInt(v, 10)
		total += v
	}

	ch := batchTransferChallenge(acct.ID, acct.Nonce, strings.Join(normRecips, ","), strings.Join(normAmts, ","), memo)
	signerTag := verifyAccountPasskey(acct, ch[:], authDataHex, clientDataJSON, sigHex)

	acct.Nonce++
	acct.BalanceUgnot -= total
	acct.TxCount++
	totalTxCount++
	totalVolUgnot += total

	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	for i := 0; i < len(recips); i++ {
		b.SendCoins(cur.Address(), recips[i], chain.NewCoins(chain.NewCoin(DefaultDenom, amts[i])))
	}

	appendAudit(acct, "BatchTransfer", strconv.Itoa(len(recips))+" recipients, total="+strconv.FormatInt(total, 10)+" ugnot", signerTag)

	chain.Emit(
		"PasskeyBatchTransferExecuted",
		"accountId", id,
		"count", strconv.Itoa(len(recips)),
		"totalUgnot", strconv.FormatInt(total, 10),
		"signer", signerTag,
	)
}

// AddSessionKey authorizes a scoped Ed25519 session key (for dApps or AI agents)
// with per-tx cap, total allowance, and block expiry, signed by the owner's Passkey.
func AddSessionKey(
	cur realm,
	accountID string,
	keyID string,
	edPubHex string,
	maxPerTx int64,
	allowance int64,
	expiryHeight int64,
	authDataHex string,
	clientDataJSON string,
	sigHex string,
) {
	id := validateAccountID(accountID)
	acct, ok := accounts[id]
	if !ok {
		panic("account not found")
	}
	keyID = validateAccountID(keyID)
	if _, exists := acct.Sessions[keyID]; exists {
		panic("session key ID already exists")
	}
	cleanHex := strings.ToLower(strings.TrimPrefix(strings.TrimSpace(edPubHex), "0x"))
	pubBytes, err := hex.DecodeString(cleanHex)
	if err != nil || len(pubBytes) != 32 {
		panic("session key must be a 32-byte Ed25519 public key")
	}
	if maxPerTx <= 0 || allowance < maxPerTx {
		panic("invalid session key caps")
	}
	if expiryHeight <= runtime.ChainHeight() {
		panic("expiryHeight must be in the future")
	}

	ch := sessionAddChallenge(acct.ID, acct.Nonce, keyID, cleanHex, maxPerTx, allowance, expiryHeight)
	signerTag := verifyAccountPasskey(acct, ch[:], authDataHex, clientDataJSON, sigHex)

	acct.Nonce++
	acct.Sessions[keyID] = &SessionKey{
		KeyID:        keyID,
		PubKey:       pubBytes,
		MaxPerTx:     maxPerTx,
		Allowance:    allowance,
		ExpiryHeight: expiryHeight,
	}
	acct.SessionOrder = append(acct.SessionOrder, keyID)
	appendAudit(acct, "SessionKeyAdded", keyID+" cap="+strconv.FormatInt(allowance, 10), signerTag)

	chain.Emit(
		"SessionKeyAdded",
		"accountId", id,
		"keyId", keyID,
		"allowanceUgnot", strconv.FormatInt(allowance, 10),
		"expiryHeight", strconv.FormatInt(expiryHeight, 10),
	)
}

// RevokeSessionKey immediately revokes an active Ed25519 session key (Passkey-authorized).
func RevokeSessionKey(
	cur realm,
	accountID string,
	keyID string,
	authDataHex string,
	clientDataJSON string,
	sigHex string,
) {
	id := validateAccountID(accountID)
	acct, ok := accounts[id]
	if !ok {
		panic("account not found")
	}
	keyID = validateAccountID(keyID)
	sk, exists := acct.Sessions[keyID]
	if !exists {
		panic("session key not found")
	}
	if sk.Revoked {
		panic("session key already revoked")
	}

	ch := sessionRevokeChallenge(acct.ID, acct.Nonce, keyID)
	signerTag := verifyAccountPasskey(acct, ch[:], authDataHex, clientDataJSON, sigHex)

	acct.Nonce++
	sk.Revoked = true
	appendAudit(acct, "SessionKeyRevoked", keyID, signerTag)

	chain.Emit(
		"SessionKeyRevoked",
		"accountId", id,
		"keyId", keyID,
	)
}

// ExecuteSessionTransfer executes a fast (~1M gas) Ed25519-signed transfer bounded by
// the session key's per-tx cap, remaining allowance, and expiry block height.
func ExecuteSessionTransfer(
	cur realm,
	accountID string,
	keyID string,
	toAddrStr string,
	amountUgnot int64,
	memo string,
	edSigHex string,
) {
	id := validateAccountID(accountID)
	acct, ok := accounts[id]
	if !ok {
		panic("account not found")
	}
	sk, ok := acct.Sessions[validateAccountID(keyID)]
	if !ok || sk.Revoked {
		panic("session key not found or revoked")
	}
	if runtime.ChainHeight() > sk.ExpiryHeight {
		panic("session key expired")
	}
	toAddr := address(strings.TrimSpace(toAddrStr))
	if !toAddr.IsValid() {
		panic("invalid recipient address")
	}
	if amountUgnot <= 0 || amountUgnot > sk.MaxPerTx {
		panic("amount exceeds session key per-tx limit")
	}
	if amountUgnot > sk.Allowance-sk.Spent {
		panic("amount exceeds remaining session allowance")
	}
	if acct.BalanceUgnot < amountUgnot {
		panic("insufficient vault balance")
	}

	sigBytes, err := hex.DecodeString(strings.TrimPrefix(strings.TrimSpace(edSigHex), "0x"))
	if err != nil || len(sigBytes) != 64 {
		panic("invalid Ed25519 signature")
	}
	msg := sessionTransferMessage(acct.ID, sk.KeyID, sk.Nonce, toAddr.String(), amountUgnot, memo)
	if !ed25519.Verify(sk.PubKey, []byte(msg), sigBytes) {
		panic("invalid session key Ed25519 signature")
	}

	sk.Nonce++
	sk.Spent += amountUgnot
	acct.BalanceUgnot -= amountUgnot
	acct.TxCount++
	totalTxCount++
	totalVolUgnot += amountUgnot

	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), toAddr, chain.NewCoins(chain.NewCoin(DefaultDenom, amountUgnot)))

	appendAudit(acct, "SessionTransfer", strconv.FormatInt(amountUgnot, 10)+" ugnot -> "+toAddr.String(), "session:"+sk.KeyID)

	chain.Emit(
		"SessionTransferExecuted",
		"accountId", id,
		"keyId", sk.KeyID,
		"to", toAddr.String(),
		"amountUgnot", strconv.FormatInt(amountUgnot, 10),
	)
}

func parseStrictGuardians(guardiansCSV string) ([]address, string) {
	parts := strings.Split(guardiansCSV, ",")
	if len(parts) < 2 || len(parts) > MaxGuardians {
		panic("guardians count must be between 2 and 5")
	}
	list := make([]address, 0, len(parts))
	norm := make([]string, 0, len(parts))
	seen := make(map[string]bool)
	for _, p := range parts {
		a := address(strings.TrimSpace(p))
		if !a.IsValid() {
			panic("invalid guardian address")
		}
		if seen[a.String()] {
			panic("duplicate guardian address")
		}
		seen[a.String()] = true
		list = append(list, a)
		norm = append(norm, a.String())
	}
	return list, strings.Join(norm, ",")
}

// ConfigureGuardians sets guardian addresses for 2-of-N social key recovery (Passkey-authorized).
// Strictly validates every entry with zero silent truncation.
func ConfigureGuardians(
	cur realm,
	accountID string,
	guardiansCSV string,
	authDataHex string,
	clientDataJSON string,
	sigHex string,
) {
	id := validateAccountID(accountID)
	acct, ok := accounts[id]
	if !ok {
		panic("account not found")
	}
	list, canonical := parseStrictGuardians(guardiansCSV)

	ch := guardiansChallenge(acct.ID, acct.Nonce, canonical)
	signerTag := verifyAccountPasskey(acct, ch[:], authDataHex, clientDataJSON, sigHex)

	acct.Nonce++
	acct.Guardians = list
	acct.GuardianVotes = make(map[string]map[string]bool)
	appendAudit(acct, "GuardiansConfigured", strconv.Itoa(len(list))+" guardians", signerTag)

	chain.Emit(
		"GuardiansConfigured",
		"accountId", id,
		"count", strconv.Itoa(len(list)),
	)
}

// CancelRecovery lets the Passkey owner wipe all pending guardian recovery votes.
func CancelRecovery(
	cur realm,
	accountID string,
	authDataHex string,
	clientDataJSON string,
	sigHex string,
) {
	id := validateAccountID(accountID)
	acct, ok := accounts[id]
	if !ok {
		panic("account not found")
	}

	ch := cancelRecoveryChallenge(acct.ID, acct.Nonce)
	signerTag := verifyAccountPasskey(acct, ch[:], authDataHex, clientDataJSON, sigHex)

	acct.Nonce++
	acct.GuardianVotes = make(map[string]map[string]bool)
	appendAudit(acct, "RecoveryCancelled", "pending guardian votes cleared", signerTag)

	chain.Emit("RecoveryCancelled", "accountId", id)
}

// ApproveRecovery lets a configured guardian vote to rotate a lost account's Passkey.
// Once 2 distinct guardians approve the same (newAlg, newPubKeyHex), rotation executes atomically
// and automatically revokes all existing session keys.
func ApproveRecovery(cur realm, accountID string, newAlg int, newPubKeyHex string) bool {
	caller := cur.Previous().Address()
	id := validateAccountID(accountID)
	acct, ok := accounts[id]
	if !ok {
		panic("account not found")
	}
	isGuardian := false
	for _, g := range acct.Guardians {
		if g == caller {
			isGuardian = true
			break
		}
	}
	if !isGuardian {
		panic("caller is not a guardian of this account")
	}

	cleanHex := strings.ToLower(strings.TrimPrefix(strings.TrimSpace(newPubKeyHex), "0x"))
	rawPub, err := hex.DecodeString(cleanHex)
	if err != nil {
		panic("invalid new public key hex")
	}
	// Validate target key upfront before recording vote
	var newPK *p256.PublicKey
	switch newAlg {
	case webauthn.AlgES256:
		var okPK bool
		newPK, okPK = p256.ParseUncompressedPubKey(rawPub)
		if !okPK {
			panic("invalid new P-256 public key")
		}
	case webauthn.AlgEdDSA:
		if len(rawPub) != 32 {
			panic("invalid new Ed25519 public key")
		}
	default:
		panic("unsupported COSE algorithm")
	}

	key := strconv.Itoa(newAlg) + ":" + cleanHex
	votes := acct.GuardianVotes[key]
	if votes == nil {
		votes = make(map[string]bool)
		acct.GuardianVotes[key] = votes
	}
	votes[caller.String()] = true

	if len(votes) < 2 {
		appendAudit(acct, "RecoveryVote", "1/2 votes for key rotation", "guardian")
		return false
	}

	// Execute key rotation upon reaching 2-of-N guardian quorum
	if newAlg == webauthn.AlgES256 {
		comb, ok := p256.BuildCombTable(newPK.X, newPK.Y)
		if !ok {
			panic("failed to build comb table")
		}
		acct.Alg = webauthn.AlgES256
		acct.PubKeyX = newPK.X
		acct.PubKeyY = newPK.Y
		acct.PubKeyEd = nil
		acct.Comb = comb
	} else {
		acct.Alg = webauthn.AlgEdDSA
		acct.PubKeyEd = rawPub
		acct.PubKeyX = nil
		acct.PubKeyY = nil
		acct.Comb = nil
	}

	// Security: immediately revoke all active session keys on key rotation
	revokedCount := 0
	for _, skID := range acct.SessionOrder {
		sk := acct.Sessions[skID]
		if sk != nil && !sk.Revoked {
			sk.Revoked = true
			revokedCount++
		}
	}

	acct.PubKeyHex = cleanHex
	acct.LastSignCount = 0
	acct.Nonce++
	acct.GuardianVotes = make(map[string]map[string]bool)
	appendAudit(acct, "KeyRotated", "2-of-N quorum; revoked "+strconv.Itoa(revokedCount)+" sessions", "guardian")

	chain.Emit(
		"PasskeyRecovered",
		"accountId", id,
		"newAlg", strconv.Itoa(newAlg),
		"revokedSessions", strconv.Itoa(revokedCount),
	)
	return true
}
