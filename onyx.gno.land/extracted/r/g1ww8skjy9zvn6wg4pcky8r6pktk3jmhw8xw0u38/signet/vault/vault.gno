// Package vault implements Signet: Native WebAuthn / Passkey Smart Accounts on Gno.land.
//
// Accounts are controlled directly by hardware authenticators (Apple TouchID/FaceID,
// Windows Hello, Android Keystore, YubiKey) using pure-Gno NIST P-256 (ES256) or
// native Ed25519 (EdDSA) verification. Any relayer can broadcast a user's signed
// WebAuthn assertion; authorization is enforced 100% cryptographically on-chain.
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

	"gno.land/p/g1ww8skjy9zvn6wg4pcky8r6pktk3jmhw8xw0u38/signet/p256"
	"gno.land/p/g1ww8skjy9zvn6wg4pcky8r6pktk3jmhw8xw0u38/signet/webauthn"
)

const (
	DefaultDenom = "ugnot"
	MaxGuardians = 5
	MaxAuditLogs = 40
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
	GuardianVotes map[string]map[string]bool // newPubKeyHex -> guardianAddr -> true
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
// For alg = -7 (ES256), pubKeyHex is a 65-byte (130 hex) or 64-byte (128 hex) uncompressed NIST P-256 key.
// For alg = -8 (EdDSA), pubKeyHex is a 32-byte (64 hex) Ed25519 public key.
func CreateAccount(
	cur realm,
	accountID string,
	rpID string,
	origin string,
	alg int,
	pubKeyHex string,
	requireUV bool,
) {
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

	// Accept optional initial ugnot deposit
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

// --- Deterministic Challenge Builders (Replay-Protected by Account Nonce) ---

func ComputeTransferChallengeHex(accountID, toAddrStr string, amountUgnot int64, memo string) string {
	acct, ok := accounts[validateAccountID(accountID)]
	if !ok {
		panic("account not found")
	}
	ch := transferChallenge(acct.ID, acct.Nonce, toAddrStr, amountUgnot, memo)
	return hex.EncodeToString(ch[:])
}

func ComputeSessionAddChallengeHex(accountID, keyID, edPubHex string, maxPerTx, allowance, expiryHeight int64) string {
	acct, ok := accounts[validateAccountID(accountID)]
	if !ok {
		panic("account not found")
	}
	ch := sessionAddChallenge(acct.ID, acct.Nonce, keyID, edPubHex, maxPerTx, allowance, expiryHeight)
	return hex.EncodeToString(ch[:])
}

func transferChallenge(accountID string, nonce uint64, toAddr string, amount int64, memo string) [32]byte {
	msg := "signet:v1:transfer:" + accountID + ":" +
		strconv.FormatUint(nonce, 10) + ":" +
		toAddr + ":" +
		strconv.FormatInt(amount, 10) + ":" +
		memo
	return sha256.Sum256([]byte(msg))
}

func sessionAddChallenge(accountID string, nonce uint64, keyID, edPubHex string, maxPerTx, allowance, expiry int64) [32]byte {
	msg := "signet:v1:add_session:" + accountID + ":" +
		strconv.FormatUint(nonce, 10) + ":" +
		keyID + ":" +
		strings.ToLower(strings.TrimPrefix(edPubHex, "0x")) + ":" +
		strconv.FormatInt(maxPerTx, 10) + ":" +
		strconv.FormatInt(allowance, 10) + ":" +
		strconv.FormatInt(expiry, 10)
	return sha256.Sum256([]byte(msg))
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

	// Hardware clone detection when authenticator maintains a non-zero signCount
	if parsed.SignCount > 0 {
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
	if sk.Spent+amountUgnot > sk.Allowance {
		panic("amount exceeds remaining session allowance")
	}
	if acct.BalanceUgnot < amountUgnot {
		panic("insufficient vault balance")
	}

	sigBytes, err := hex.DecodeString(strings.TrimPrefix(strings.TrimSpace(edSigHex), "0x"))
	if err != nil || len(sigBytes) != 64 {
		panic("invalid Ed25519 signature")
	}
	msg := "signet:v1:session_transfer:" + acct.ID + ":" + sk.KeyID + ":" +
		strconv.FormatUint(sk.Nonce, 10) + ":" +
		toAddr.String() + ":" +
		strconv.FormatInt(amountUgnot, 10) + ":" +
		memo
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

// ConfigureGuardians sets guardian addresses for 2-of-N social key recovery (Passkey-authorized).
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
	parts := strings.Split(guardiansCSV, ",")
	var list []address
	seen := make(map[string]bool)
	for _, p := range parts {
		a := address(strings.TrimSpace(p))
		if !a.IsValid() || seen[a.String()] {
			continue
		}
		seen[a.String()] = true
		list = append(list, a)
		if len(list) >= MaxGuardians {
			break
		}
	}
	if len(list) < 2 {
		panic("at least 2 distinct valid guardians required")
	}

	msg := "signet:v1:guardians:" + acct.ID + ":" + strconv.FormatUint(acct.Nonce, 10) + ":" + guardiansCSV
	ch := sha256.Sum256([]byte(msg))
	signerTag := verifyAccountPasskey(acct, ch[:], authDataHex, clientDataJSON, sigHex)

	acct.Nonce++
	acct.Guardians = list
	acct.GuardianVotes = make(map[string]map[string]bool)
	appendAudit(acct, "GuardiansConfigured", strconv.Itoa(len(list))+" guardians", signerTag)
}

// ApproveRecovery lets a configured guardian vote to rotate a lost account's Passkey.
// Once 2 distinct guardians approve the same (newAlg, newPubKeyHex), rotation executes atomically.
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
	switch newAlg {
	case webauthn.AlgES256:
		pk, ok := p256.ParseUncompressedPubKey(rawPub)
		if !ok {
			panic("invalid new P-256 public key")
		}
		comb, ok := p256.BuildCombTable(pk.X, pk.Y)
		if !ok {
			panic("failed to build comb table")
		}
		acct.Alg = webauthn.AlgES256
		acct.PubKeyX = pk.X
		acct.PubKeyY = pk.Y
		acct.PubKeyEd = nil
		acct.Comb = comb
	case webauthn.AlgEdDSA:
		if len(rawPub) != 32 {
			panic("invalid new Ed25519 public key")
		}
		acct.Alg = webauthn.AlgEdDSA
		acct.PubKeyEd = rawPub
		acct.PubKeyX = nil
		acct.PubKeyY = nil
		acct.Comb = nil
	default:
		panic("unsupported COSE algorithm")
	}

	acct.PubKeyHex = cleanHex
	acct.LastSignCount = 0
	acct.Nonce++
	acct.GuardianVotes = make(map[string]map[string]bool)
	appendAudit(acct, "KeyRotated", "2-of-N guardian quorum reached", "guardian")

	chain.Emit(
		"PasskeyRecovered",
		"accountId", id,
		"newAlg", strconv.Itoa(newAlg),
	)
	return true
}
