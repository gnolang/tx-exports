package signet

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"encoding/hex"
	"strconv"
	"strings"

	"gno.land/p/g1dz8e8jwywzx5q285pyu8kkx2yxfqfcckkun02y/webauthn"
)

func checkDeadlineAndFee(maxRelayerFee, relayerFee, deadlineHeight int64) {
	if runtime.ChainHeight() > deadlineHeight {
		panic("signet: transaction expired (chain height exceeds deadline)")
	}
	if maxRelayerFee < 0 || relayerFee < 0 || relayerFee > maxRelayerFee {
		panic("signet: relayerFee exceeds signed maxRelayerFee")
	}
}

func verifyPasskeyAssertion(
	acct *Account,
	keyID string,
	challenge [32]byte,
	authDataHex string,
	clientDataJSON string,
	sigHex string,
) (*Passkey, webauthn.AssertionResult) {
	key := findActiveKey(acct, keyID)
	if key == nil {
		panic("signet: passkey not found or revoked: " + keyID)
	}
	authData, err := hex.DecodeString(authDataHex)
	if err != nil {
		panic("signet: invalid authData hex")
	}
	sigBytes, err := hex.DecodeString(sigHex)
	if err != nil {
		panic("signet: invalid signature hex")
	}

	res, err := webauthn.VerifyAssertionComb(
		key.Comb,
		key.RPIDHash,
		key.Origin,
		challenge[:],
		acct.Policy.RequireUV,
		authData,
		clientDataJSON,
		sigBytes,
	)
	if err != nil {
		panic("signet: WebAuthn verification failed: " + err.Error())
	}

	// Enforce monotonic signCount for hardware tokens that report non-zero counters
	// (Apple TouchID/iCloud Keychain reports 0 per W3C WebAuthn spec, which is allowed).
	if res.AuthData.SignCount > 0 && res.AuthData.SignCount <= key.SignCount {
		panic("signet: stale or cloned authenticator signCount")
	}
	return key, res
}

func verifySinglePasskeyTx(
	cur realm,
	acct *Account,
	keyID string,
	actionType string,
	target string,
	amountUgnot int64,
	payloadHashHex string,
	authDataHex string,
	clientDataJSON string,
	sigHex string,
	maxRelayerFee int64,
	relayerFee int64,
	deadlineHeight int64,
) {
	checkDeadlineAndFee(maxRelayerFee, relayerFee, deadlineHeight)
	challenge := BuildChallenge(
		runtime.ChainID(), PkgPath, acct.ID, acct.Nonce,
		actionType, target, amountUgnot, payloadHashHex,
		maxRelayerFee, deadlineHeight,
	)
	key, res := verifyPasskeyAssertion(acct, keyID, challenge, authDataHex, clientDataJSON, sigHex)

	// CEI: mutate nonce, signCount, and telemetry BEFORE any coin transfer or cross-realm call!
	usedNonce := acct.Nonce
	acct.Nonce++
	acct.TxCount++
	totalVerifiedTxs++
	if res.AuthData.SignCount > 0 {
		key.SignCount = res.AuthData.SignCount
	}
	acct.LastTelemetry = LastAssertionTelemetry{
		Height:     runtime.ChainHeight(),
		Action:     actionType,
		KeyID:      key.KeyID,
		SignCount:  res.AuthData.SignCount,
		UP:         res.AuthData.UP,
		UV:         res.AuthData.UV,
		Nonce:      usedNonce,
		Relayer:    cur.Previous().Address(),
		RelayerFee: relayerFee,
	}
}

func checkSingleKeySpendCap(acct *Account, totalSpendUgnot int64) {
	height := runtime.ChainHeight()
	spent := acct.WindowSpentUgnot
	if height-acct.WindowStartHeight >= acct.Policy.WindowBlocks {
		spent = 0
	}
	if acct.Policy.PerTxCapUgnot > 0 && totalSpendUgnot > acct.Policy.PerTxCapUgnot {
		panic("signet: amount exceeds single-key PerTxCapUgnot; use ExecuteMultiSig with multiple Passkeys")
	}
	if acct.Policy.WindowCapUgnot > 0 && spent+totalSpendUgnot > acct.Policy.WindowCapUgnot {
		panic("signet: amount exceeds rolling WindowCapUgnot; use ExecuteMultiSig with multiple Passkeys")
	}
}

func recordSingleKeySpend(acct *Account, totalSpendUgnot int64) {
	height := runtime.ChainHeight()
	if height-acct.WindowStartHeight >= acct.Policy.WindowBlocks {
		acct.WindowStartHeight = height
		acct.WindowSpentUgnot = 0
	}
	acct.WindowSpentUgnot += totalSpendUgnot
}

func settleRelayerFee(cur realm, acct *Account, relayerFee int64) {
	if relayerFee <= 0 {
		return
	}
	relayer := cur.Previous().Address()
	if relayer == acct.Address {
		return
	}
	sub := cur.Sub(acct.ID)
	b := banker.NewBanker(banker.BankerTypeRealmSend, sub)
	b.SendCoins(sub.Address(), relayer, chain.NewCoins(chain.NewCoin("ugnot", relayerFee)))
}

// ExecuteSendWithPasskey sends native ugnot directly from the Passkey Smart Account's
// isolated cur.Sub(accountID) address after verifying a W3C WebAuthn NIST P-256 assertion.
func ExecuteSendWithPasskey(
	cur realm,
	accountID string,
	keyID string,
	toAddr address,
	amountUgnot int64,
	memo string,
	authDataHex string,
	clientDataJSON string,
	sigHex string,
	maxRelayerFee int64,
	relayerFee int64,
	deadlineHeight int64,
) {
	assertNotPaused()
	if !toAddr.IsValid() {
		panic("signet: invalid recipient address")
	}
	if amountUgnot <= 0 {
		panic("signet: transfer amount must be positive")
	}
	acct := mustGetAccount(accountID)
	if acct.Policy.Threshold > 1 {
		panic("signet: account policy requires multi-sig (" + strconv.Itoa(acct.Policy.Threshold) + " Passkeys); use ExecuteMultiSig")
	}

	// Fast fail on single-key spending cap BEFORE spending P-256 verification gas
	checkSingleKeySpendCap(acct, amountUgnot+relayerFee)

	verifySinglePasskeyTx(
		cur, acct, keyID, "SEND", toAddr.String(), amountUgnot,
		PayloadHashHex(memo), authDataHex, clientDataJSON, sigHex,
		maxRelayerFee, relayerFee, deadlineHeight,
	)

	recordSingleKeySpend(acct, amountUgnot+relayerFee)

	sub := cur.Sub(acct.ID)
	b := banker.NewBanker(banker.BankerTypeRealmSend, sub)
	b.SendCoins(sub.Address(), toAddr, chain.NewCoins(chain.NewCoin("ugnot", amountUgnot)))
	if relayerFee > 0 && cur.Previous().Address() != sub.Address() {
		b.SendCoins(sub.Address(), cur.Previous().Address(), chain.NewCoins(chain.NewCoin("ugnot", relayerFee)))
	}
}

// ExecuteMultiSig executes a high-value native ugnot transfer authorized by M distinct
// hardware Passkeys (passing "|" delimited parallel lists for keyIDs, authDataHex, clientDataJSON, sigHex).
// Uses "||" as delimiter for clientDataJSON since JSON never contains raw "||" outside strings
// (or passes 2+ assertions cleanly via MsgCall).
func ExecuteMultiSig(
	cur realm,
	accountID string,
	keyIDsCSV string,
	toAddr address,
	amountUgnot int64,
	memo string,
	authDataCSV string,
	clientDataJoined string,
	sigsCSV string,
	maxRelayerFee int64,
	relayerFee int64,
	deadlineHeight int64,
) {
	assertNotPaused()
	if !toAddr.IsValid() {
		panic("signet: invalid recipient address")
	}
	if amountUgnot <= 0 {
		panic("signet: transfer amount must be positive")
	}
	acct := mustGetAccount(accountID)
	checkDeadlineAndFee(maxRelayerFee, relayerFee, deadlineHeight)

	keyIDs := strings.Split(keyIDsCSV, ",")
	authDatas := strings.Split(authDataCSV, ",")
	clientDatas := strings.Split(clientDataJoined, "||SIGNET||")
	sigs := strings.Split(sigsCSV, ",")

	required := acct.Policy.Threshold
	if required < 2 {
		// High-value bypass of a spending cap requires at least 2 distinct Passkeys
		required = 2
	}
	if len(keyIDs) < required {
		panic("signet: insufficient Passkey signatures (need at least " + strconv.Itoa(required) + ")")
	}
	if len(keyIDs) != len(authDatas) || len(keyIDs) != len(clientDatas) || len(keyIDs) != len(sigs) {
		panic("signet: mismatched multi-sig assertion array lengths")
	}

	challenge := BuildChallenge(
		runtime.ChainID(), PkgPath, acct.ID, acct.Nonce,
		"MULTISIG_SEND", toAddr.String(), amountUgnot, PayloadHashHex(memo),
		maxRelayerFee, deadlineHeight,
	)

	seenKeys := make(map[string]bool)
	verifiedKeys := make([]*Passkey, 0, len(keyIDs))
	verifiedResults := make([]webauthn.AssertionResult, 0, len(keyIDs))

	for i := 0; i < len(keyIDs); i++ {
		kid := strings.TrimSpace(keyIDs[i])
		if seenKeys[kid] {
			panic("signet: duplicate Passkey in multi-sig: " + kid)
		}
		seenKeys[kid] = true
		k, res := verifyPasskeyAssertion(acct, kid, challenge, authDatas[i], clientDatas[i], sigs[i])
		verifiedKeys = append(verifiedKeys, k)
		verifiedResults = append(verifiedResults, res)
	}

	// CEI: update state before bank transfer
	usedNonce := acct.Nonce
	acct.Nonce++
	acct.TxCount++
	totalVerifiedTxs++
	for i, k := range verifiedKeys {
		if verifiedResults[i].AuthData.SignCount > 0 {
			k.SignCount = verifiedResults[i].AuthData.SignCount
		}
	}
	lastRes := verifiedResults[len(verifiedResults)-1]
	acct.LastTelemetry = LastAssertionTelemetry{
		Height:     runtime.ChainHeight(),
		Action:     "MULTISIG_SEND(" + strconv.Itoa(len(verifiedKeys)) + " keys)",
		KeyID:      keyIDsCSV,
		SignCount:  lastRes.AuthData.SignCount,
		UP:         lastRes.AuthData.UP,
		UV:         lastRes.AuthData.UV,
		Nonce:      usedNonce,
		Relayer:    cur.Previous().Address(),
		RelayerFee: relayerFee,
	}

	sub := cur.Sub(acct.ID)
	b := banker.NewBanker(banker.BankerTypeRealmSend, sub)
	b.SendCoins(sub.Address(), toAddr, chain.NewCoins(chain.NewCoin("ugnot", amountUgnot)))
	if relayerFee > 0 && cur.Previous().Address() != sub.Address() {
		b.SendCoins(sub.Address(), cur.Previous().Address(), chain.NewCoins(chain.NewCoin("ugnot", relayerFee)))
	}
}

// ExecuteAction authenticates a Passkey assertion and dispatches a cross-realm call to a
// registered ActionTarget (e.g. r/signetboard) using cross(cur.Sub(accountID)).
//
// If amountUgnot > 0, transfers native ugnot from the account's sub-address directly to
// the target realm address before invoking OnSignetAction(cross(sub), action, payload).
func ExecuteAction(
	cur realm,
	accountID string,
	keyID string,
	targetName string,
	action string,
	payload string,
	amountUgnot int64,
	authDataHex string,
	clientDataJSON string,
	sigHex string,
	maxRelayerFee int64,
	relayerFee int64,
	deadlineHeight int64,
) string {
	assertNotPaused()
	if amountUgnot < 0 {
		panic("signet: amountUgnot cannot be negative")
	}
	reg, ok := targets[targetName]
	if !ok {
		panic("signet: unknown action target: " + targetName)
	}
	acct := mustGetAccount(accountID)
	if acct.Policy.Threshold > 1 && amountUgnot > 0 {
		panic("signet: account requires multi-sig for value-bearing actions")
	}

	if amountUgnot+relayerFee > 0 {
		checkSingleKeySpendCap(acct, amountUgnot+relayerFee)
	}

	verifySinglePasskeyTx(
		cur, acct, keyID, "ACTION:"+action, targetName, amountUgnot,
		PayloadHashHex(payload), authDataHex, clientDataJSON, sigHex,
		maxRelayerFee, relayerFee, deadlineHeight,
	)

	if amountUgnot+relayerFee > 0 {
		recordSingleKeySpend(acct, amountUgnot+relayerFee)
	}

	sub := cur.Sub(acct.ID)
	if amountUgnot > 0 || (relayerFee > 0 && cur.Previous().Address() != sub.Address()) {
		b := banker.NewBanker(banker.BankerTypeRealmSend, sub)
		if amountUgnot > 0 {
			b.SendCoins(sub.Address(), reg.Address, chain.NewCoins(chain.NewCoin("ugnot", amountUgnot)))
		}
		if relayerFee > 0 && cur.Previous().Address() != sub.Address() {
			b.SendCoins(sub.Address(), cur.Previous().Address(), chain.NewCoins(chain.NewCoin("ugnot", relayerFee)))
		}
	}

	// Cross into downstream realm presenting sub's isolated g1... identity.
	// Callee sees cur.Previous().Address() == sub.Address() and CANNOT mint a banker for sub!
	return reg.Target.OnSignetAction(cross(sub), action, payload)
}
