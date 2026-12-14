package signet

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"encoding/hex"
	"strconv"

	"gno.land/p/g1dz8e8jwywzx5q285pyu8kkx2yxfqfcckkun02y/p256"
)

func init() {
	accounts = make(map[string]*Account)
	targets = make(map[string]*RegisteredTarget)
	dkimAnchors = make(map[string]*DKIMKeyAnchor)
	usedEmailNullifiers = make(map[[32]byte]bool)
	seedDefaultDKIMAnchors()
}

// --- Admin & Safety Controls (Mainnet Immutability Safeguards) ---

func assertAdmin(cur realm) {
	if cur.Previous().Address() != admin {
		panic("signet: caller is not admin")
	}
}

func assertNotPaused() {
	if paused {
		msg := "signet: protocol is paused"
		if successorPath != "" {
			msg += "; successor: " + successorPath
		}
		panic(msg)
	}
}

func SetAdmin(cur realm, newAdmin address) {
	assertAdmin(cur)
	if !newAdmin.IsValid() {
		panic("signet: invalid admin address")
	}
	admin = newAdmin
}

func SetPaused(cur realm, p bool) {
	assertAdmin(cur)
	paused = p
}

func SetSuccessorPath(cur realm, path string) {
	assertAdmin(cur)
	successorPath = path
}

func SetSponsorGrant(cur realm, grantUgnot int64) {
	assertAdmin(cur)
	if grantUgnot < 0 || grantUgnot > MaxSponsorGrant {
		panic("signet: sponsor grant out of bounds [0, 1000000]")
	}
	sponsorGrantUgnot = grantUgnot
}

// RegisterActionTarget registers a composable Gno.land realm (such as r/signetboard)
// so Signet Passkey Smart Accounts can invoke it via ExecuteAction with cross(cur.Sub(id)).
func RegisterActionTarget(cur realm, name, description string, target ActionTarget) {
	assertNotPaused()
	if name == "" || len(name) > 32 {
		panic("signet: invalid target name")
	}
	if target == nil {
		panic("signet: nil action target")
	}
	prev := cur.Previous()
	// Either the target realm itself registers on init/setup, or protocol admin registers it.
	if !prev.IsCode() && prev.Address() != admin {
		panic("signet: only a code realm or admin can register an action target")
	}
	if _, exists := targets[name]; exists && prev.Address() != admin {
		panic("signet: target name already registered")
	}
	pkgPath := prev.PkgPath()
	addr := prev.Address()
	if !existsTarget(name) {
		targetOrder = append(targetOrder, name)
	}
	targets[name] = &RegisteredTarget{
		Name:        name,
		PkgPath:     pkgPath,
		Address:     addr,
		Target:      target,
		Description: description,
		AddedHeight: runtime.ChainHeight(),
	}
}

func existsTarget(name string) bool {
	_, ok := targets[name]
	return ok
}

// --- Sponsor Pool (Held strictly in Signet's primary realm address, isolated from user sub-addresses) ---

// FundSponsorPool accepts attached ugnot to fund capped onboarding grants for new Passkey accounts.
func FundSponsorPool(cur realm) int64 {
	ob := banker.NewBanker(banker.BankerTypeOriginSend, cur)
	rb := banker.NewReadonlyBanker()
	_ = ob
	return rb.GetCoin(cur.Address(), "ugnot")
}

func SponsorPoolBalance() int64 {
	rb := banker.NewReadonlyBanker()
	return rb.GetCoin(chain.PackageAddress(PkgPath), "ugnot")
}

// --- Account Creation & Inspection ---

func isValidAccountID(id string) bool {
	if len(id) == 0 || len(id) > MaxAccountIDLen {
		return false
	}
	for i := 0; i < len(id); i++ {
		c := id[i]
		alnum := (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9')
		if i == 0 || i == len(id)-1 {
			if !alnum {
				return false
			}
			continue
		}
		if !alnum && c != '-' && c != '_' {
			return false
		}
	}
	return true
}

func decodeHexExact(s string, wantLen int, label string) []byte {
	b, err := hex.DecodeString(s)
	if err != nil || len(b) != wantLen {
		panic("signet: invalid " + label + " hex (expected " + strconv.Itoa(wantLen) + " bytes)")
	}
	return b
}

func decodeHash32(s string, label string) [32]byte {
	b := decodeHexExact(s, 32, label)
	var out [32]byte
	copy(out[:], b)
	return out
}

// AccountAddress deterministically computes the native isolated g1... address
// of any Signet Smart Account using Gno v1.8.1's chain.DerivePkgSubAddr.
func AccountAddress(accountID string) address {
	if !isValidAccountID(accountID) {
		panic("signet: invalid accountID")
	}
	return chain.DerivePkgSubAddr(PkgPath, accountID)
}

// AccountBalance returns the live native ugnot balance held directly at the account's cur.Sub address.
func AccountBalance(accountID string) int64 {
	rb := banker.NewReadonlyBanker()
	return rb.GetCoin(AccountAddress(accountID), "ugnot")
}

// CreateAccount registers a new Seedless Passkey Smart Account with a validated NIST P-256
// hardware credential, precomputes its 4-Slice Joint Comb table, derives its isolated
// cur.Sub(accountID) g1... address, and optionally disburses a capped starter grant.
func CreateAccount(
	cur realm,
	accountID string,
	credIDHex string,
	pubXHex string,
	pubYHex string,
	rpIdHashHex string,
	origin string,
	label string,
	requireUV bool,
	perTxCapUgnot int64,
	windowCapUgnot int64,
	claimGrant bool,
) string {
	assertNotPaused()
	if !isValidAccountID(accountID) {
		panic("signet: accountID must be 1-32 chars of [a-z0-9] with internal '-' or '_'")
	}
	if _, exists := accounts[accountID]; exists {
		panic("signet: accountID already exists")
	}
	if origin == "" || len(origin) > 128 {
		panic("signet: invalid WebAuthn origin")
	}
	if label == "" {
		label = "Primary Passkey"
	}
	if len(label) > 48 {
		panic("signet: key label too long (max 48)")
	}
	if perTxCapUgnot < 0 || windowCapUgnot < 0 {
		panic("signet: spending caps cannot be negative")
	}

	pubX := decodeHexExact(pubXHex, 32, "pubX")
	pubY := decodeHexExact(pubYHex, 32, "pubY")
	rpIdHash := decodeHash32(rpIdHashHex, "rpIdHash")

	comb, err := p256.PrecomputeComb(pubX, pubY)
	if err != nil {
		panic("signet: invalid P-256 public key: " + err.Error())
	}

	subAddr := chain.DerivePkgSubAddr(PkgPath, accountID)
	height := runtime.ChainHeight()

	firstKey := &Passkey{
		KeyID:       "k1",
		CredIDHex:   credIDHex,
		PubX:        pubX,
		PubY:        pubY,
		Comb:        comb,
		RPIDHash:    rpIdHash,
		Origin:      origin,
		Label:       label,
		SignCount:   0,
		AddedHeight: height,
		Revoked:     false,
	}

	acct := &Account{
		ID:            accountID,
		Address:       subAddr,
		CreatedHeight: height,
		Nonce:         0,
		NextKeySeq:    2,
		Keys:          []*Passkey{firstKey},
		Policy: Policy{
			Threshold:      1,
			PerTxCapUgnot:  perTxCapUgnot,
			WindowBlocks:   DefaultWindowBlocks,
			WindowCapUgnot: windowCapUgnot,
			RequireUV:      requireUV,
		},
		WindowStartHeight: height,
		Recovery: RecoveryState{
			TimelockBlocks: DefaultTimelockBlocks,
		},
	}

	accounts[accountID] = acct
	accountOrder = append(accountOrder, accountID)

	// Optional capped starter grant from Sponsor Pool (isolated from all user vaults)
	if claimGrant && sponsorGrantUgnot > 0 {
		rb := banker.NewReadonlyBanker()
		if rb.GetCoin(cur.Address(), "ugnot") >= sponsorGrantUgnot {
			b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
			b.SendCoins(cur.Address(), subAddr, chain.NewCoins(chain.NewCoin("ugnot", sponsorGrantUgnot)))
			acct.GrantClaimed = true
		}
	}

	return subAddr.String()
}

// ClaimOnboardingGrant allows an existing account that did not receive a grant at creation
// to claim its one-time capped starter grant once the Sponsor Pool is funded.
func ClaimOnboardingGrant(cur realm, accountID string) int64 {
	assertNotPaused()
	acct := mustGetAccount(accountID)
	if acct.GrantClaimed {
		panic("signet: onboarding grant already claimed for this account")
	}
	if sponsorGrantUgnot <= 0 {
		panic("signet: sponsor grants currently disabled")
	}
	rb := banker.NewReadonlyBanker()
	if rb.GetCoin(cur.Address(), "ugnot") < sponsorGrantUgnot {
		panic("signet: sponsor pool balance insufficient")
	}
	acct.GrantClaimed = true
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), acct.Address, chain.NewCoins(chain.NewCoin("ugnot", sponsorGrantUgnot)))
	return sponsorGrantUgnot
}

// --- Key Ring & Policy Management (Authorized by Passkey Assertion) ---

// AddPasskey adds a secondary hardware Passkey (e.g. phone + laptop + YubiKey) to an account.
// Authorized by an existing active Passkey signing actionType "ADD_KEY".
func AddPasskey(
	cur realm,
	accountID string,
	authKeyID string,
	authDataHex string,
	clientDataJSON string,
	sigHex string,
	newCredIDHex string,
	newPubXHex string,
	newPubYHex string,
	newRPIDHashHex string,
	newOrigin string,
	newLabel string,
	maxRelayerFee int64,
	relayerFee int64,
	deadlineHeight int64,
) string {
	assertNotPaused()
	acct := mustGetAccount(accountID)
	if len(acct.Keys) >= MaxKeysPerAccount {
		panic("signet: maximum passkeys reached")
	}
	if newOrigin == "" || len(newOrigin) > 128 {
		panic("signet: invalid new WebAuthn origin")
	}
	if newLabel == "" {
		newLabel = "Backup Passkey"
	}
	if len(newLabel) > 48 {
		panic("signet: key label too long")
	}

	payload := newCredIDHex + "|" + newPubXHex + "|" + newPubYHex + "|" + newRPIDHashHex + "|" + newOrigin + "|" + newLabel
	verifySinglePasskeyTx(cur, acct, authKeyID, "ADD_KEY", accountID, 0, PayloadHashHex(payload), authDataHex, clientDataJSON, sigHex, maxRelayerFee, relayerFee, deadlineHeight)

	pubX := decodeHexExact(newPubXHex, 32, "newPubX")
	pubY := decodeHexExact(newPubYHex, 32, "newPubY")
	rpIdHash := decodeHash32(newRPIDHashHex, "newRPIDHash")

	comb, err := p256.PrecomputeComb(pubX, pubY)
	if err != nil {
		panic("signet: invalid new P-256 public key: " + err.Error())
	}

	keyID := "k" + strconv.Itoa(acct.NextKeySeq)
	acct.NextKeySeq++
	acct.Keys = append(acct.Keys, &Passkey{
		KeyID:       keyID,
		CredIDHex:   newCredIDHex,
		PubX:        pubX,
		PubY:        pubY,
		Comb:        comb,
		RPIDHash:    rpIdHash,
		Origin:      newOrigin,
		Label:       newLabel,
		AddedHeight: runtime.ChainHeight(),
	})

	settleRelayerFee(cur, acct, relayerFee)
	return keyID
}

// RevokePasskey permanently revokes a lost/stolen hardware Passkey.
// Prevents revoking the last active key or dropping active keys below Policy.Threshold.
func RevokePasskey(
	cur realm,
	accountID string,
	authKeyID string,
	authDataHex string,
	clientDataJSON string,
	sigHex string,
	targetKeyID string,
	maxRelayerFee int64,
	relayerFee int64,
	deadlineHeight int64,
) {
	assertNotPaused()
	acct := mustGetAccount(accountID)
	target := findActiveKey(acct, targetKeyID)
	if target == nil {
		panic("signet: target key not found or already revoked")
	}
	activeCount := countActiveKeys(acct)
	if activeCount <= 1 || activeCount-1 < acct.Policy.Threshold {
		panic("signet: cannot revoke key; active keys would fall below threshold")
	}

	verifySinglePasskeyTx(cur, acct, authKeyID, "REVOKE_KEY", targetKeyID, 0, PayloadHashHex(targetKeyID), authDataHex, clientDataJSON, sigHex, maxRelayerFee, relayerFee, deadlineHeight)

	target.Revoked = true
	settleRelayerFee(cur, acct, relayerFee)
}

// UpdatePolicy updates an account's M-of-N threshold, per-tx cap, rolling-window cap, and UV policy.
func UpdatePolicy(
	cur realm,
	accountID string,
	authKeyID string,
	authDataHex string,
	clientDataJSON string,
	sigHex string,
	threshold int,
	perTxCapUgnot int64,
	windowBlocks int64,
	windowCapUgnot int64,
	requireUV bool,
	maxRelayerFee int64,
	relayerFee int64,
	deadlineHeight int64,
) {
	assertNotPaused()
	acct := mustGetAccount(accountID)
	if threshold < 1 || threshold > countActiveKeys(acct) {
		panic("signet: threshold must be between 1 and active key count")
	}
	if perTxCapUgnot < 0 || windowCapUgnot < 0 || windowBlocks < 1 {
		panic("signet: invalid spending cap or window parameters")
	}

	payload := strconv.Itoa(threshold) + "|" +
		strconv.FormatInt(perTxCapUgnot, 10) + "|" +
		strconv.FormatInt(windowBlocks, 10) + "|" +
		strconv.FormatInt(windowCapUgnot, 10) + "|" +
		strconv.FormatBool(requireUV)
	verifySinglePasskeyTx(cur, acct, authKeyID, "UPDATE_POLICY", accountID, 0, PayloadHashHex(payload), authDataHex, clientDataJSON, sigHex, maxRelayerFee, relayerFee, deadlineHeight)

	acct.Policy = Policy{
		Threshold:      threshold,
		PerTxCapUgnot:  perTxCapUgnot,
		WindowBlocks:   windowBlocks,
		WindowCapUgnot: windowCapUgnot,
		RequireUV:      requireUV,
	}
	settleRelayerFee(cur, acct, relayerFee)
}

// --- Read-Only State Queries (for Web Client & Relayer via vm/qeval) ---

func GetAccountNonce(accountID string) uint64 {
	return mustGetAccount(accountID).Nonce
}

func AccountExists(accountID string) bool {
	_, ok := accounts[accountID]
	return ok
}

func AccountCount() int {
	return len(accountOrder)
}

func mustGetAccount(accountID string) *Account {
	acct, ok := accounts[accountID]
	if !ok {
		panic("signet: account not found: " + accountID)
	}
	return acct
}

func findActiveKey(acct *Account, keyID string) *Passkey {
	for _, k := range acct.Keys {
		if k.KeyID == keyID && !k.Revoked {
			return k
		}
	}
	return nil
}

func countActiveKeys(acct *Account) int {
	n := 0
	for _, k := range acct.Keys {
		if !k.Revoked {
			n++
		}
	}
	return n
}
