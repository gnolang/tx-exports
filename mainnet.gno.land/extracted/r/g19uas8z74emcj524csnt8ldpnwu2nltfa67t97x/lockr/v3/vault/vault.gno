// Package vault implements Lockr v3: Native WebAuthn / Passkey Smart Accounts on Gno.land.
//
// Accounts are controlled directly by hardware authenticators (Apple TouchID/FaceID,
// Windows Hello, Android Keystore, YubiKey) using pure-Gno NIST P-256 (ES256) or
// native Ed25519 (EdDSA) verification. Any relayer can broadcast a user's signed
// WebAuthn assertion; authorization is enforced 100% cryptographically on-chain
// with dynamic ChainID + CurrentRealm domain separation, monotonic signCount anti-cloning,
// atomic batch transfers, scoped revocable session keys, and timelocked 2-of-N guardian recovery.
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

	"gno.land/p/g19uas8z74emcj524csnt8ldpnwu2nltfa67t97x/lockr/v2/p256"
	"gno.land/p/g19uas8z74emcj524csnt8ldpnwu2nltfa67t97x/lockr/v2/webauthn"
	"gno.land/p/g19uas8z74emcj524csnt8ldpnwu2nltfa67t97x/lockr/v3/avl"
)

const (
	DefaultDenom          = "ugnot"
	MaxGuardians          = 5
	MaxBatchRecipients    = 10
	MaxSessionsPerAccount = 32
	MaxAuditLogs          = 40
	RecoveryDelayBlocks   = 20 // Testnet-tuned timelock (~40-100s on onyx-1; mainnet recommended: 17280 blocks / ~24h)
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

type RecoveryProposal struct {
	NewAlg           int
	NewPubKeyHex     string
	NewPKX           []byte
	NewPKY           []byte
	NewPKEd          []byte
	QueuedHeight     int64
	ExecutableHeight int64
}

type AuditEntry struct {
	Action string
	Detail string
	Height int64
	Signer string // "passkey:ES256", "passkey:EdDSA", "session:<id>", "guardian"
}

type Account struct {
	ID              string
	RPID            string
	Origin          string
	Alg             int // -7 (ES256 P-256) or -8 (EdDSA Ed25519)
	PubKeyHex       string
	PubKeyX         []byte
	PubKeyY         []byte
	PubKeyEd        []byte
	Comb            *p256.CombTable
	RequireUV       bool
	Nonce           uint64
	LastSignCount   uint32
	BalanceUgnot    int64
	CreatedHeight   int64
	TxCount         uint64
	Sessions        map[string]*SessionKey
	SessionOrder    []string
	UsedSessionIDs  map[string]bool // Prevents keyID reuse / nonce-reset replay after pruning
	Guardians       []address
	GuardianChoice  map[string]string // guardianAddr -> "alg:canonicalPubHex" (1 active vote per guardian, zero bloat)
	PendingRecovery *RecoveryProposal
	Audit           []AuditEntry
}

var (
	realmPkgPath   string
	chainID        string
	accountsTree   *avl.Tree // id -> *Account
	accountSeqTree *avl.Tree // PadUint64(seq) -> id
	nextAccountSeq uint64
	totalTxCount   uint64
	totalVolUgnot  int64
)

func init(cur realm) {
	realmPkgPath = cur.PkgPath()
	chainID = runtime.ChainID()
	resetVault()
}

func resetVault() {
	accountsTree = avl.NewTree()
	accountSeqTree = avl.NewTree()
	nextAccountSeq = 1
	totalTxCount = 0
	totalVolUgnot = 0
	resetPolicyState()
}

func getAccount(id string) (*Account, bool) {
	if accountsTree == nil {
		return nil, false
	}
	v, ok := accountsTree.Get(id)
	if !ok || v == nil {
		return nil, false
	}
	return v.(*Account), true
}

func mustGetAccount(id string) *Account {
	a, ok := getAccount(id)
	if !ok {
		panic("account not found: " + id)
	}
	return a
}

func setAccount(acct *Account) {
	if accountsTree == nil {
		accountsTree = avl.NewTree()
	}
	if accountSeqTree == nil {
		accountSeqTree = avl.NewTree()
	}
	if !accountsTree.Has(acct.ID) {
		accountSeqTree.Set(avl.PadUint64(nextAccountSeq), acct.ID)
		nextAccountSeq++
	}
	accountsTree.Set(acct.ID, acct)
}

func domainPrefix() string {
	cid := runtime.ChainID()
	if cid == "" {
		cid = chainID
	}
	return "lockr:v3:" + cid + ":" + realmPkgPath + ":"
}

// GetDomainPrefix returns the active dynamic chain-ID + realm-path domain separation prefix.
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

func validateSafeMeta(field, raw string) string {
	s := strings.TrimSpace(raw)
	if len(s) == 0 || len(s) > 128 {
		panic(field + " must be 1 to 128 characters")
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if c < 0x21 || c > 0x7e || c == '`' || c == '<' || c == '>' || c == '[' || c == ']' || c == '"' || c == '\\' {
			panic(field + " contains forbidden characters")
		}
	}
	return s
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

func parseAndCanonicalizePubKey(alg int, pubKeyHex string) (canonicalHex string, pkX, pkY, pkEd []byte) {
	rawPub, err := hex.DecodeString(strings.TrimPrefix(strings.TrimSpace(pubKeyHex), "0x"))
	if err != nil {
		panic("invalid hex public key")
	}
	switch alg {
	case webauthn.AlgES256:
		pk, ok := p256.ParseUncompressedPubKey(rawPub)
		if !ok {
			panic("invalid NIST P-256 uncompressed public key (not on curve)")
		}
		return "04" + hex.EncodeToString(pk.X) + hex.EncodeToString(pk.Y), pk.X, pk.Y, nil
	case webauthn.AlgEdDSA:
		if len(rawPub) != 32 {
			panic("Ed25519 public key must be 32 bytes")
		}
		return hex.EncodeToString(rawPub), nil, nil, rawPub
	default:
		panic("unsupported COSE algorithm (use -7 for ES256/P-256 or -8 for EdDSA/Ed25519)")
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
	if _, exists := getAccount(id); exists {
		panic("account ID already registered")
	}
	rpID = validateSafeMeta("rpID", rpID)
	origin = validateSafeMeta("origin", origin)

	canonHex, pkX, pkY, pkEd := parseAndCanonicalizePubKey(alg, pubKeyHex)

	acct := &Account{
		ID:             id,
		RPID:           rpID,
		Origin:         origin,
		Alg:            alg,
		PubKeyHex:      canonHex,
		PubKeyX:        pkX,
		PubKeyY:        pkY,
		PubKeyEd:       pkEd,
		RequireUV:      requireUV,
		CreatedHeight:  runtime.ChainHeight(),
		Sessions:       make(map[string]*SessionKey),
		UsedSessionIDs: make(map[string]bool),
		GuardianChoice: make(map[string]string),
	}

	if alg == webauthn.AlgES256 {
		comb, ok := p256.BuildCombTable(pkX, pkY)
		if !ok {
			panic("failed to precompute P-256 comb table")
		}
		acct.Comb = comb
	}

	sent := unsafe.OriginSend().AmountOf(DefaultDenom)
	if sent > 0 {
		b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		if b.GetCoin(cur.Address(), DefaultDenom) < sent {
			panic("insufficient ugnot received")
		}
		acct.BalanceUgnot = sent
	}

	setAccount(acct)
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
	acct, ok := getAccount(id)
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

// --- Shared Strict Parsers & Domain-Separated Challenge Builders ---

func parseStrictBatch(recipientsCSV, amountsCSV string) ([]address, []int64, string, string) {
	rawRecips := strings.Split(recipientsCSV, ",")
	rawAmts := strings.Split(amountsCSV, ",")
	if len(rawRecips) == 0 || len(rawRecips) > MaxBatchRecipients || len(rawRecips) != len(rawAmts) {
		panic("invalid batch recipients or amounts length")
	}
	recips := make([]address, len(rawRecips))
	amts := make([]int64, len(rawAmts))
	normRecips := make([]string, len(rawRecips))
	normAmts := make([]string, len(rawAmts))
	for i := 0; i < len(rawRecips); i++ {
		a := address(strings.TrimSpace(rawRecips[i]))
		if !a.IsValid() {
			panic("invalid recipient address in batch")
		}
		v, err := strconv.ParseInt(strings.TrimSpace(rawAmts[i]), 10, 64)
		if err != nil || v <= 0 {
			panic("invalid amount in batch")
		}
		recips[i] = a
		amts[i] = v
		normRecips[i] = a.String()
		normAmts[i] = strconv.FormatInt(v, 10)
	}
	return recips, amts, strings.Join(normRecips, ","), strings.Join(normAmts, ",")
}

func ComputeTransferChallengeHex(accountID, toAddrStr string, amountUgnot int64, memo string) string {
	acct, ok := getAccount(validateAccountID(accountID))
	if !ok {
		panic("account not found")
	}
	ch := transferChallenge(acct.ID, acct.Nonce, strings.TrimSpace(toAddrStr), amountUgnot, memo)
	return hex.EncodeToString(ch[:])
}

func ComputeBatchTransferChallengeHex(accountID, recipientsCSV, amountsCSV, memo string) string {
	acct, ok := getAccount(validateAccountID(accountID))
	if !ok {
		panic("account not found")
	}
	_, _, normRecips, normAmts := parseStrictBatch(recipientsCSV, amountsCSV)
	ch := batchTransferChallenge(acct.ID, acct.Nonce, normRecips, normAmts, memo)
	return hex.EncodeToString(ch[:])
}

func ComputeSessionAddChallengeHex(accountID, keyID, edPubHex string, maxPerTx, allowance, expiryHeight int64) string {
	acct, ok := getAccount(validateAccountID(accountID))
	if !ok {
		panic("account not found")
	}
	ch := sessionAddChallenge(acct.ID, acct.Nonce, validateAccountID(keyID), edPubHex, maxPerTx, allowance, expiryHeight)
	return hex.EncodeToString(ch[:])
}

func ComputeSessionRevokeChallengeHex(accountID, keyID string) string {
	acct, ok := getAccount(validateAccountID(accountID))
	if !ok {
		panic("account not found")
	}
	ch := sessionRevokeChallenge(acct.ID, acct.Nonce, validateAccountID(keyID))
	return hex.EncodeToString(ch[:])
}

func ComputeGuardiansChallengeHex(accountID, guardiansCSV string) string {
	acct, ok := getAccount(validateAccountID(accountID))
	if !ok {
		panic("account not found")
	}
	_, canonical := parseStrictGuardians(guardiansCSV)
	ch := guardiansChallenge(acct.ID, acct.Nonce, canonical)
	return hex.EncodeToString(ch[:])
}

func ComputeCancelRecoveryChallengeHex(accountID string) string {
	acct, ok := getAccount(validateAccountID(accountID))
	if !ok {
		panic("account not found")
	}
	ch := cancelRecoveryChallenge(acct.ID, acct.Nonce)
	return hex.EncodeToString(ch[:])
}

// ComputeSessionTransferMessage returns the exact canonical message string an Ed25519 session key signs.
func ComputeSessionTransferMessage(accountID, keyID, toAddrStr string, amountUgnot int64, memo string) string {
	acct, ok := getAccount(validateAccountID(accountID))
	if !ok {
		panic("account not found")
	}
	sk, ok := acct.Sessions[validateAccountID(keyID)]
	if !ok || sk.Revoked {
		panic("session key not found or revoked")
	}
	toAddr := address(strings.TrimSpace(toAddrStr))
	if !toAddr.IsValid() {
		panic("invalid recipient address")
	}
	return sessionTransferMessage(acct.ID, sk.KeyID, sk.Nonce, toAddr.String(), amountUgnot, memo)
}

func transferChallenge(accountID string, nonce uint64, toAddr string, amount int64, memo string) [32]byte {
	msg := domainPrefix() + "transfer:" + accountID + ":" +
		strconv.FormatUint(nonce, 10) + ":" +
		toAddr + ":" +
		strconv.FormatInt(amount, 10) + ":" +
		memo
	return sha256.Sum256([]byte(msg))
}

func batchTransferChallenge(accountID string, nonce uint64, normRecipsCSV, normAmtsCSV, memo string) [32]byte {
	msg := domainPrefix() + "batch_transfer:" + accountID + ":" +
		strconv.FormatUint(nonce, 10) + ":" +
		normRecipsCSV + ":" +
		normAmtsCSV + ":" +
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

	if parsed.SignCount > 0 || acct.LastSignCount > 0 {
		if parsed.SignCount <= acct.LastSignCount {
			panic("authenticator signCount rollback detected (possible cloned key)")
		}
		acct.LastSignCount = parsed.SignCount
	}
	return signerTag
}

// ExecuteTransfer executes a GNOT transfer authorized purely by the account's WebAuthn Passkey.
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
	acct, ok := getAccount(id)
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
	enforceAccountPolicy(acct.ID, toAddr, amountUgnot)
	if acct.BalanceUgnot < amountUgnot {
		panic("insufficient vault balance")
	}

	ch := transferChallenge(acct.ID, acct.Nonce, toAddr.String(), amountUgnot, memo)
	signerTag := verifyAccountPasskey(acct, ch[:], authDataHex, clientDataJSON, sigHex)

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
	acct, ok := getAccount(id)
	if !ok {
		panic("account not found")
	}

	recips, amts, normRecips, normAmts := parseStrictBatch(recipientsCSV, amountsCSV)
	var total int64
	for i := 0; i < len(amts); i++ {
		enforceAccountPolicy(acct.ID, recips[i], amts[i])
		if amts[i] > acct.BalanceUgnot-total {
			panic("insufficient vault balance for batch")
		}
		total += amts[i]
	}
	if len(recips) > 0 {
		enforceAccountPolicy(acct.ID, recips[0], total)
	}

	ch := batchTransferChallenge(acct.ID, acct.Nonce, normRecips, normAmts, memo)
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

func pruneInactiveSessions(acct *Account) {
	now := runtime.ChainHeight()
	active := make([]string, 0, len(acct.SessionOrder))
	for _, id := range acct.SessionOrder {
		sk := acct.Sessions[id]
		if sk == nil || sk.Revoked || now > sk.ExpiryHeight {
			delete(acct.Sessions, id)
			continue
		}
		active = append(active, id)
	}
	acct.SessionOrder = active
}

// AddSessionKey authorizes a scoped Ed25519 session key (for dApps or AI agents).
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
	acct, ok := getAccount(id)
	if !ok {
		panic("account not found")
	}
	pruneInactiveSessions(acct)
	keyID = validateAccountID(keyID)
	if len(acct.SessionOrder) >= MaxSessionsPerAccount {
		panic("maximum active session keys per account reached")
	}
	if acct.UsedSessionIDs[keyID] {
		panic("session key ID already used")
	}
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
	acct.UsedSessionIDs[keyID] = true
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
	acct, ok := getAccount(id)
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
	pruneInactiveSessions(acct)
	appendAudit(acct, "SessionKeyRevoked", keyID, signerTag)

	chain.Emit(
		"SessionKeyRevoked",
		"accountId", id,
		"keyId", keyID,
	)
}

// ExecuteSessionTransfer executes a fast Ed25519-signed transfer bounded by session caps & expiry.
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
	acct, ok := getAccount(id)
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
	enforceAccountPolicy(acct.ID, toAddr, amountUgnot)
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

// ConfigureGuardians sets guardian addresses for timelocked 2-of-N social key recovery.
func ConfigureGuardians(
	cur realm,
	accountID string,
	guardiansCSV string,
	authDataHex string,
	clientDataJSON string,
	sigHex string,
) {
	id := validateAccountID(accountID)
	acct, ok := getAccount(id)
	if !ok {
		panic("account not found")
	}
	list, canonical := parseStrictGuardians(guardiansCSV)

	ch := guardiansChallenge(acct.ID, acct.Nonce, canonical)
	signerTag := verifyAccountPasskey(acct, ch[:], authDataHex, clientDataJSON, sigHex)

	acct.Nonce++
	acct.Guardians = list
	acct.GuardianChoice = make(map[string]string)
	acct.PendingRecovery = nil
	appendAudit(acct, "GuardiansConfigured", strconv.Itoa(len(list))+" guardians", signerTag)

	chain.Emit(
		"GuardiansConfigured",
		"accountId", id,
		"count", strconv.Itoa(len(list)),
	)
}

// CancelRecovery lets the Passkey owner wipe all pending guardian votes AND any timelocked recovery.
func CancelRecovery(
	cur realm,
	accountID string,
	authDataHex string,
	clientDataJSON string,
	sigHex string,
) {
	id := validateAccountID(accountID)
	acct, ok := getAccount(id)
	if !ok {
		panic("account not found")
	}

	ch := cancelRecoveryChallenge(acct.ID, acct.Nonce)
	signerTag := verifyAccountPasskey(acct, ch[:], authDataHex, clientDataJSON, sigHex)

	acct.Nonce++
	acct.GuardianChoice = make(map[string]string)
	acct.PendingRecovery = nil
	appendAudit(acct, "RecoveryCancelled", "guardian votes and pending recovery cleared", signerTag)

	chain.Emit("RecoveryCancelled", "accountId", id)
}

// ApproveRecovery lets a configured guardian vote to rotate a lost account's Passkey.
// Each guardian holds at most 1 active vote (preventing map bloat), and ES256 keys are
// canonicalized to 65-byte SEC1 (preventing 64 vs 65-byte vote splitting).
// Reaching 2-of-N quorum queues a PendingRecovery with a mandatory RecoveryDelayBlocks timelock
// so the legitimate Passkey owner can cancel unauthorized recovery attempts.
func ApproveRecovery(cur realm, accountID string, newAlg int, newPubKeyHex string) bool {
	caller := cur.Previous().Address()
	id := validateAccountID(accountID)
	acct, ok := getAccount(id)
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

	canonHex, pkX, pkY, pkEd := parseAndCanonicalizePubKey(newAlg, newPubKeyHex)
	proposalKey := strconv.Itoa(newAlg) + ":" + canonHex
	acct.GuardianChoice[caller.String()] = proposalKey

	// If an existing PendingRecovery lost quorum due to this guardian retracting/changing their vote,
	// immediately invalidate PendingRecovery so it cannot be finalized without active quorum.
	if acct.PendingRecovery != nil {
		pendingKey := strconv.Itoa(acct.PendingRecovery.NewAlg) + ":" + acct.PendingRecovery.NewPubKeyHex
		pendingVotes := 0
		for _, choice := range acct.GuardianChoice {
			if choice == pendingKey {
				pendingVotes++
			}
		}
		if pendingVotes < 2 {
			acct.PendingRecovery = nil
			appendAudit(acct, "RecoveryInvalidated", "quorum lost after guardian vote change", "guardian")
		}
	}

	// Count distinct guardians backing this exact canonical proposal
	votes := 0
	for _, choice := range acct.GuardianChoice {
		if choice == proposalKey {
			votes++
		}
	}
	if votes < 2 {
		appendAudit(acct, "RecoveryVote", "1/2 votes for key rotation", "guardian")
		return false
	}

	// Prevent timelock-reset griefing (including N >= 4 competing-quorum ping-pong):
	// if any PendingRecovery still holds active quorum, preserve it and its ExecutableHeight
	// until it is executed, cancelled by the owner, or loses quorum.
	if acct.PendingRecovery != nil {
		return true
	}

	now := runtime.ChainHeight()
	execAt := now + effectiveRecoveryDelay(id)
	acct.PendingRecovery = &RecoveryProposal{
		NewAlg:           newAlg,
		NewPubKeyHex:     canonHex,
		NewPKX:           pkX,
		NewPKY:           pkY,
		NewPKEd:          pkEd,
		QueuedHeight:     now,
		ExecutableHeight: execAt,
	}
	appendAudit(acct, "RecoveryQueued", "2-of-N quorum; executable at block #"+strconv.FormatInt(execAt, 10), "guardian")

	chain.Emit(
		"PasskeyRecoveryQueued",
		"accountId", id,
		"newAlg", strconv.Itoa(newAlg),
		"executableHeight", strconv.FormatInt(execAt, 10),
	)
	return true
}

// ExecuteRecovery finalizes a queued 2-of-N guardian recovery once RecoveryDelayBlocks have elapsed,
// rotating the account's Passkey and automatically revoking all active session keys.
func ExecuteRecovery(cur realm, accountID string) {
	id := validateAccountID(accountID)
	acct, ok := getAccount(id)
	if !ok {
		panic("account not found")
	}
	pr := acct.PendingRecovery
	if pr == nil {
		panic("no pending recovery queued")
	}
	if runtime.ChainHeight() < pr.ExecutableHeight {
		panic("recovery timelock has not elapsed")
	}
	// Defense-in-depth: re-verify 2-of-N guardian quorum still holds at execution time
	pendingKey := strconv.Itoa(pr.NewAlg) + ":" + pr.NewPubKeyHex
	quorumVotes := 0
	for _, choice := range acct.GuardianChoice {
		if choice == pendingKey {
			quorumVotes++
		}
	}
	if quorumVotes < 2 {
		acct.PendingRecovery = nil
		panic("recovery quorum no longer holds")
	}

	if pr.NewAlg == webauthn.AlgES256 {
		comb, ok := p256.BuildCombTable(pr.NewPKX, pr.NewPKY)
		if !ok {
			panic("failed to build comb table")
		}
		acct.Alg = webauthn.AlgES256
		acct.PubKeyX = pr.NewPKX
		acct.PubKeyY = pr.NewPKY
		acct.PubKeyEd = nil
		acct.Comb = comb
	} else {
		acct.Alg = webauthn.AlgEdDSA
		acct.PubKeyEd = pr.NewPKEd
		acct.PubKeyX = nil
		acct.PubKeyY = nil
		acct.Comb = nil
	}

	revokedCount := 0
	for _, skID := range acct.SessionOrder {
		sk := acct.Sessions[skID]
		if sk != nil && !sk.Revoked {
			sk.Revoked = true
			revokedCount++
		}
	}
	pruneInactiveSessions(acct)

	acct.PubKeyHex = pr.NewPubKeyHex
	acct.LastSignCount = 0
	acct.Nonce++
	acct.GuardianChoice = make(map[string]string)
	acct.PendingRecovery = nil
	appendAudit(acct, "KeyRotated", "timelock elapsed; revoked "+strconv.Itoa(revokedCount)+" sessions", "guardian")

	chain.Emit(
		"PasskeyRecovered",
		"accountId", id,
		"newAlg", strconv.Itoa(pr.NewAlg),
		"revokedSessions", strconv.Itoa(revokedCount),
	)
}
