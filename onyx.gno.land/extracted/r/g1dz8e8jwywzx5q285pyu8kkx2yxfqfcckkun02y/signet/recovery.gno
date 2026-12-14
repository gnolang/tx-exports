package signet

import (
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/g1dz8e8jwywzx5q285pyu8kkx2yxfqfcckkun02y/dkim"
	"gno.land/p/g1dz8e8jwywzx5q285pyu8kkx2yxfqfcckkun02y/p256"
	"gno.land/p/g1dz8e8jwywzx5q285pyu8kkx2yxfqfcckkun02y/rsa"
)

func anchorKey(domain, selector string) string {
	return strings.ToLower(strings.TrimSpace(domain)) + "/" + strings.TrimSpace(selector)
}

func seedDefaultDKIMAnchors() {
	// Live production DNS TXT RSA-2048 keys fetched & verified on 2026-12-14.
	// Additional selectors (including Gmail/iCloud/custom domains) can be anchored via RegisterDKIMAnchor.
	seedRSASPKI(
		"proton.me", "protonmail",
		"MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEAn46zCm3zHBmS1zePKxA+RIXw41Nu6l91NpLLBnWnrcZ35H/843XNWPZEQ0OgGwx/yqTXETMLXIDjGEWlK1E1mpdguqu+3s7SuIHoo5+i6mgyxJguljkwc3dk8ojnJ6VVUPnDh5GJArkAhXxEb1aOK1BVGM0yDlmYdmaOfd48qcx5iODP/MFc8pivfxEXTIL+aUz7+X69lMiwUSHpWYL3/a5X3nLD0zEntxv08xs8J/rpuRg4v+OXEOhcNvhkeiRZqJBdpJTkoEZfGvdTct+U0YYC69NW0ClUcKio2uDPmxU1xvfvHbSTW2gHYk8RpYZaxLACULdMo+Vt4Na/oIR+swIDAQAB",
		"TXT protonmail._domainkey.proton.me (2026-12-14)",
	)
	seedRSASPKI(
		"fastmail.com", "fm1",
		"MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEAjDi6ZCUROAPWZIjqLEzH/MWqMKSP//ncsMZE8SnmSJjn8ip4yqWzVMgcmbhY87QkT2XcbXeUcwMWlTEkPsid+MA8mGAH3kTLdF8uwiB6egrAULJ67MHFxuiDougtkaP4okdWRhInkyhBV5XvRIXsuF3Eg1dAn26T9aL5V57EGSM6WSrel9208LkFW+wm4iwip3mc+ZymAeOss8lDW3cV+IKOJEH21snVk04bKLLuMPFPy63ICWMtSqvVrBe2wINMijVY1RAN2XfMZam7bJCMNyx6rNOroSG2f1iTU91Nmx0VficXGjb1/8heAsG8zlVRnw3BQWf0TA1efmyPLkEEEwIDAQAB",
		"TXT fm1._domainkey.fastmail.com (2026-12-14)",
	)
	seedRSASPKI(
		"outlook.com", "selector1",
		"MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEAvWyktrIL8DO/+UGvMbv7cPd/Xogpbs7pgVw8y9ldO6AAMmg8+ijENl/c7Fb1MfKM7uG3LMwAr0dVVKyM+mbkoX2k5L7lsROQr0Z9gGSpu7xrnZOa58+/pIhd2Xk/DFPpa5+TKbWodbsSZPRN8z0RY5x59jdzSclXlEyN9mEZdmOiKTsOP6A7vQxfSya9jg5N81dfNNvP7HnWejMMsKyIMrXptxOhIBuEYH67JDe98QgX14oHvGM2Uz53if/SW8MF09rYh9sp4ZsaWLIg6T343JzlbtrsGRGCDJ9JPpxRWZimtz+Up/BlKzT6sCCrBihb/Bi3pZiEBB4Ui/vruL5RCQIDAQAB",
		"TXT selector1._domainkey.outlook.com (2026-12-14)",
	)
	seedRSASPKI(
		"outlook.com", "selector2",
		"MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEAv4FtIHuwq9952OTOwVZEofzUo9nZJZV7Hn3zOXBHaEOP71nMs+uCheSeYRH34PLvo9MngvAFxXG4X8dpL35onCZq2uivZrSBid1ZPDiDqTsK8y26vCV/RpVSWeJEO0SWejooFY7RJ1sbSIxj3Yj4n95oysVoNk3OIJcLryIgjPwzoxFyFQKfpfzAuBf0xvAs29JW9whxe1A7J9Z+wJVhVs37o2ua+sMb7ypEhVjoGHJnGpHh3qq8ukHMw6XAiSD1bG5jndbWNXEf93E1UAAmIYZvxGqwFU0cpCu9YwmwEXYQtAXORinEYAIQKpIlCtH0hW6XKnsbxnbmUmRs/a1bJQIDAQAB",
		"TXT selector2._domainkey.outlook.com (2026-12-14)",
	)
}

func seedRSASPKI(domain, selector, spkiB64, note string) {
	pk, err := rsa.ParseSPKIPublicKeyBase64(spkiB64)
	if err != nil {
		panic("signet: failed to seed DKIM SPKI for " + domain + "/" + selector + ": " + err.Error())
	}
	k := anchorKey(domain, selector)
	if _, exists := dkimAnchors[k]; !exists {
		dkimOrder = append(dkimOrder, k)
	}
	dkimAnchors[k] = &DKIMKeyAnchor{
		Domain:        strings.ToLower(domain),
		Selector:      selector,
		Algorithm:     "rsa-sha256",
		Modulus:       pk.N,
		Exponent:      pk.E,
		Active:        true,
		DNSNote:       note,
		UpdatedHeight: 0,
	}
}

// RegisterDKIMAnchor registers or updates an auditable DKIM selector public key on-chain.
// For rsa-sha256, pass the standard base64 SPKI string directly from DNS `p=...`.
// For ed25519-sha256, pass the 64-char hex 32-byte public key.
func RegisterDKIMAnchor(cur realm, domain, selector, algorithm, keyData, dnsNote string, active bool) {
	assertAdmin(cur)
	dom := strings.ToLower(strings.TrimSpace(domain))
	sel := strings.TrimSpace(selector)
	alg := strings.ToLower(strings.TrimSpace(algorithm))
	if dom == "" || sel == "" {
		panic("signet: empty DKIM domain or selector")
	}

	anchor := &DKIMKeyAnchor{
		Domain:        dom,
		Selector:      sel,
		Algorithm:     alg,
		Active:        active,
		DNSNote:       dnsNote,
		UpdatedHeight: runtime.ChainHeight(),
	}

	switch alg {
	case "rsa-sha256":
		pk, err := rsa.ParseSPKIPublicKeyBase64(strings.TrimSpace(keyData))
		if err != nil {
			panic("signet: invalid RSA SPKI base64: " + err.Error())
		}
		anchor.Modulus = pk.N
		anchor.Exponent = pk.E
	case "ed25519-sha256":
		anchor.Ed25519Pub = decodeHexExact(strings.TrimSpace(keyData), 32, "ed25519Pub")
	default:
		panic("signet: unsupported DKIM algorithm (must be rsa-sha256 or ed25519-sha256)")
	}

	k := anchorKey(dom, sel)
	if _, exists := dkimAnchors[k]; !exists {
		dkimOrder = append(dkimOrder, k)
	}
	dkimAnchors[k] = anchor
}

// SetGuardianHash registers a privacy-preserving salted email commitment
// sha256(lowercaseEmail + "|" + salt) for DKIM recovery, authorized by an active Passkey.
// Raw email addresses are NEVER stored on-chain during registration.
func SetGuardianHash(
	cur realm,
	accountID string,
	authKeyID string,
	authDataHex string,
	clientDataJSON string,
	sigHex string,
	guardianHashHex string,
	guardianSalt string,
	timelockBlocks int64,
	maxRelayerFee int64,
	relayerFee int64,
	deadlineHeight int64,
) {
	assertNotPaused()
	acct := mustGetAccount(accountID)
	if timelockBlocks < MinTimelockBlocks {
		panic("signet: timelockBlocks must be at least " + strconv.FormatInt(MinTimelockBlocks, 10))
	}
	if len(guardianSalt) < 4 || len(guardianSalt) > 64 {
		panic("signet: guardian salt must be 4-64 chars")
	}
	gHash := decodeHash32(guardianHashHex, "guardianHash")

	payload := guardianHashHex + "|" + guardianSalt + "|" + strconv.FormatInt(timelockBlocks, 10)
	verifySinglePasskeyTx(
		cur, acct, authKeyID, "SET_GUARDIAN", accountID, 0,
		PayloadHashHex(payload), authDataHex, clientDataJSON, sigHex,
		maxRelayerFee, relayerFee, deadlineHeight,
	)

	acct.Recovery.GuardianHash = gHash
	acct.Recovery.GuardianSalt = guardianSalt
	acct.Recovery.TimelockBlocks = timelockBlocks
	settleRelayerFee(cur, acct, relayerFee)
}

// InitiateDKIMRecovery verifies a real RFC 6376 DKIM-signed email on-chain (using native
// crypto/modexp RSA-2048 or Ed25519), checks that:
//  1. The signing domain & selector match an active DKIMKeyAnchor,
//  2. The email's authenticated From address matches the account's salted GuardianHash,
//  3. The email's signed Subject binds exact accountID and the first 16 hex chars of newPubX
//     (format: "SIGNET-RECOVER <accountID> <newPubXHex[:16]>"),
//  4. The email signature nullifier has never been used before (anti-replay),
//  5. (newPubX, newPubY) is a valid point on NIST P-256.
//
// Starts a timelocked recovery window during which any existing Passkey can instantly veto.
func InitiateDKIMRecovery(
	cur realm,
	accountID string,
	rawEML string,
	newCredIDHex string,
	newPubXHex string,
	newPubYHex string,
	newRPIDHashHex string,
	newOrigin string,
	newLabel string,
) int64 {
	assertNotPaused()
	acct := mustGetAccount(accountID)
	var zeroHash [32]byte
	if acct.Recovery.GuardianHash == zeroHash {
		panic("signet: account has no DKIM guardian configured")
	}
	if acct.Recovery.Pending {
		panic("signet: a recovery is already pending for this account")
	}
	if newOrigin == "" || len(newOrigin) > 128 {
		panic("signet: invalid new WebAuthn origin")
	}
	if newLabel == "" {
		newLabel = "Recovered Passkey"
	}

	newPubX := decodeHexExact(newPubXHex, 32, "newPubX")
	newPubY := decodeHexExact(newPubYHex, 32, "newPubY")
	if !p256.IsOnCurve(newPubX, newPubY) {
		panic("signet: recovery public key is not on NIST P-256 curve")
	}
	newRPIDHash := decodeHash32(newRPIDHashHex, "newRPIDHash")

	// 1. Inspect DKIM-Signature to find anchored selector key
	sigMeta, err := dkim.InspectSignature(rawEML)
	if err != nil {
		panic("signet: invalid DKIM header: " + err.Error())
	}
	anchor, ok := dkimAnchors[anchorKey(sigMeta.Domain, sigMeta.Selector)]
	if !ok || !anchor.Active {
		panic("signet: no active DKIM anchor for " + sigMeta.Domain + "/" + sigMeta.Selector)
	}

	// 2. Cryptographically verify full RFC 6376 DKIM email on-chain (crypto/modexp RSA-2048!)
	pubKey := dkim.PublicKey{
		Algorithm:  anchor.Algorithm,
		Modulus:    anchor.Modulus,
		Exponent:   anchor.Exponent,
		Ed25519Pub: anchor.Ed25519Pub,
	}
	verified, err := dkim.VerifyEmail(rawEML, anchor.Domain, anchor.Selector, pubKey)
	if err != nil {
		panic("signet: DKIM cryptographic verification failed: " + err.Error())
	}

	// 3. Anti-replay: reject already-used DKIM email signatures forever
	if usedEmailNullifiers[verified.EmailNullifier] {
		panic("signet: DKIM recovery email already consumed (replay rejected)")
	}

	// 4. Privacy-preserving guardian commitment check
	gotGuardian := ComputeGuardianHash(verified.FromAddr, acct.Recovery.GuardianSalt)
	if gotGuardian != acct.Recovery.GuardianHash {
		panic("signet: verified From address does not match account guardian hash")
	}

	// 5. Verify signed Subject binds exact accountID + new Passkey pubX prefix
	expectedToken := "SIGNET-RECOVER " + accountID + " " + strings.ToLower(newPubXHex[:16])
	if !strings.Contains(strings.ToLower(verified.Subject), strings.ToLower(expectedToken)) {
		panic("signet: signed Subject must contain '" + expectedToken + "'")
	}

	// Record nullifier and start timelock
	usedEmailNullifiers[verified.EmailNullifier] = true
	height := runtime.ChainHeight()
	unlockHeight := height + acct.Recovery.TimelockBlocks

	acct.Recovery.Pending = true
	acct.Recovery.PendingCredIDHex = newCredIDHex
	acct.Recovery.PendingPubX = newPubX
	acct.Recovery.PendingPubY = newPubY
	acct.Recovery.PendingRPIDHash = newRPIDHash
	acct.Recovery.PendingOrigin = newOrigin
	acct.Recovery.PendingLabel = newLabel
	acct.Recovery.InitiatedHeight = height
	acct.Recovery.UnlockHeight = unlockHeight
	acct.Recovery.InitiatedByDomain = verified.Domain
	acct.Recovery.InitiatedBySelector = verified.Selector
	totalDKIMRecoveries++

	return unlockHeight
}

// CancelRecovery allows ANY active hardware Passkey to instantly veto a pending DKIM recovery.
// Intentionally allowed even while the protocol is paused to protect user safety.
func CancelRecovery(
	cur realm,
	accountID string,
	authKeyID string,
	authDataHex string,
	clientDataJSON string,
	sigHex string,
	maxRelayerFee int64,
	relayerFee int64,
	deadlineHeight int64,
) {
	acct := mustGetAccount(accountID)
	if !acct.Recovery.Pending {
		panic("signet: no pending recovery to cancel")
	}

	verifySinglePasskeyTx(
		cur, acct, authKeyID, "CANCEL_RECOVERY", accountID, 0,
		PayloadHashHex("VETO:"+accountID), authDataHex, clientDataJSON, sigHex,
		maxRelayerFee, relayerFee, deadlineHeight,
	)

	clearPendingRecovery(&acct.Recovery)
	totalDKIMVetos++
	settleRelayerFee(cur, acct, relayerFee)
}

// FinalizeRecovery completes a timelocked DKIM recovery once UnlockHeight is reached:
// revokes previous compromised keys, precomputes the 4-Slice CombTable for the recovered
// Passkey, resets threshold to 1, and clears pending state.
func FinalizeRecovery(cur realm, accountID string) string {
	assertNotPaused()
	acct := mustGetAccount(accountID)
	if !acct.Recovery.Pending {
		panic("signet: no pending recovery to finalize")
	}
	if runtime.ChainHeight() < acct.Recovery.UnlockHeight {
		panic("signet: recovery timelock still active until block " + strconv.FormatInt(acct.Recovery.UnlockHeight, 10))
	}

	comb, err := p256.PrecomputeComb(acct.Recovery.PendingPubX, acct.Recovery.PendingPubY)
	if err != nil {
		panic("signet: failed to precompute recovered key comb table: " + err.Error())
	}

	// Revoke old keys so a stolen device can no longer access the account
	for _, k := range acct.Keys {
		k.Revoked = true
	}

	newKeyID := "k" + strconv.Itoa(acct.NextKeySeq)
	acct.NextKeySeq++
	acct.Keys = append(acct.Keys, &Passkey{
		KeyID:       newKeyID,
		CredIDHex:   acct.Recovery.PendingCredIDHex,
		PubX:        acct.Recovery.PendingPubX,
		PubY:        acct.Recovery.PendingPubY,
		Comb:        comb,
		RPIDHash:    acct.Recovery.PendingRPIDHash,
		Origin:      acct.Recovery.PendingOrigin,
		Label:       acct.Recovery.PendingLabel,
		AddedHeight: runtime.ChainHeight(),
	})
	acct.Policy.Threshold = 1
	clearPendingRecovery(&acct.Recovery)
	return newKeyID
}

func clearPendingRecovery(r *RecoveryState) {
	r.Pending = false
	r.PendingCredIDHex = ""
	r.PendingPubX = nil
	r.PendingPubY = nil
	r.PendingRPIDHash = [32]byte{}
	r.PendingOrigin = ""
	r.PendingLabel = ""
	r.InitiatedHeight = 0
	r.UnlockHeight = 0
	r.InitiatedByDomain = ""
	r.InitiatedBySelector = ""
}
