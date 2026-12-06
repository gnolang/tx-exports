package intent

import (
	"chain"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"time"

	"gno.land/r/gnoland/wugnot"
	"gno.land/r/gnoswap/gns"
	"gno.land/r/gnoswap/router"
)

const (
	wrappedKey = "gno.land/r/gnoland/wugnot.wugnot"
	outputKey  = "gno.land/r/gnoswap/gns.GNS"
	routerPath = "gno.land/r/gnoswap/router"
	poolFee    = 3000
	maxTTL     = 600
	bpsScale   = 10000
)

type settlement struct {
	recipient address
	expiresAt int64
	input     int64
	minimum   int64
	bps       int64
	output    int64
	sent      int64
	kept      int64
}

var receipts = make(map[string]settlement)
var executing bool

// Execute requires a direct wallet call. The earlier messages in the same
// transaction wrap GNOT and grant this realm the exact input allowance.
func Execute(cur realm, chainID string, signer address, inputKey, tokenKey string, amountIn, minOut, bps int64, recipient address, fee uint32, expiresAt int64, nonce string) {
	runtime.AssertOriginCall()
	if chainID != runtime.ChainID() || (chainID != "onyx-1" && chainID != "bartender-local") {
		panic("wrong chain")
	}
	if signer != cur.Previous().Address() || signer != unsafe.OriginCaller() || !signer.IsValid() {
		panic("signer does not match transaction caller")
	}
	if !recipient.IsValid() || recipient == signer || recipient == cur.Address() {
		panic("invalid split recipient")
	}
	if inputKey != wrappedKey || tokenKey != outputKey || fee != poolFee {
		panic("unsupported pool or token")
	}
	if amountIn < 1000 || minOut <= 0 || bps <= 0 || bps >= bpsScale || portion(minOut, bps) == 0 {
		panic("invalid input, minimum or split")
	}
	now := time.Now().Unix()
	if expiresAt <= now || expiresAt-now > maxTTL {
		panic("expired or invalid expiry")
	}
	if !validNonce(nonce) {
		panic("invalid nonce")
	}
	key := signer.String() + "/" + nonce
	if _, exists := receipts[key]; exists {
		panic("duplicate execution")
	}
	if executing || len(unsafe.OriginSend()) != 0 {
		panic("execution already active or native funds attached to Execute")
	}
	executing = true

	self := cur.Address()
	routerAddress := chain.PackageAddress(routerPath)
	if wugnot.Allowance(signer, self) != amountIn {
		panic("expected the exact input allowance")
	}
	startInput := wugnot.BalanceOf(self)
	wugnot.TransferFrom(cross(cur), signer, self, amountIn)
	if wugnot.Allowance(signer, self) != 0 || wugnot.BalanceOf(self)-startInput != amountIn {
		panic("input debit or allowance did not settle")
	}
	wugnot.Approve(cross(cur), routerAddress, amountIn)
	before := gns.BalanceOf(self)
	used, reported := router.ExactInSingleSwapRoute(
		cross(cur), inputKey, tokenKey, strconv.FormatInt(amountIn, 10), inputKey+":"+tokenKey+":3000",
		strconv.FormatInt(minOut, 10), "0", expiresAt, "",
	)
	actual := gns.BalanceOf(self) - before
	if used != strconv.FormatInt(amountIn, 10) || wugnot.BalanceOf(self) != startInput || wugnot.Allowance(self, routerAddress) != 0 {
		panic("router did not consume exact input")
	}
	if actual < minOut || reported != strconv.FormatInt(actual, 10) {
		panic("minimum output or router settlement mismatch")
	}
	sent, kept := portion(actual, bps), actual-portion(actual, bps)
	originalSigner, originalRecipient := gns.BalanceOf(signer), gns.BalanceOf(recipient)
	gns.Transfer(cross(cur), recipient, sent)
	gns.Transfer(cross(cur), signer, kept)
	if gns.BalanceOf(self) != before || gns.BalanceOf(recipient)-originalRecipient != sent || gns.BalanceOf(signer)-originalSigner != kept {
		panic("split did not settle")
	}

	receipts[key] = settlement{recipient, expiresAt, amountIn, minOut, bps, actual, sent, kept}
	executing = false
	chain.Emit("BartenderSettled", "signer", signer.String(), "nonce", nonce, "output", reported)
}

// Receipt returns the immutable settlement for a signer and nonce.
func Receipt(signer address, nonce string) string {
	r, ok := receipts[signer.String()+"/"+nonce]
	if !ok {
		return ""
	}
	return r.recipient.String() + "|" + strconv.FormatInt(r.expiresAt, 10) + "|" +
		strconv.FormatInt(r.input, 10) + "|" + strconv.FormatInt(r.minimum, 10) + "|" +
		strconv.FormatInt(r.bps, 10) + "|" + strconv.FormatInt(r.output, 10) + "|" +
		strconv.FormatInt(r.sent, 10) + "|" + strconv.FormatInt(r.kept, 10)
}

func Render(_ string) string {
	return "# Bartender\n\nAtomic exact-input GnoSwap settlement and split. Query Receipt with the signer and intent ID."
}

func portion(amount, bps int64) int64 {
	return amount/bpsScale*bps + amount%bpsScale*bps/bpsScale
}

func validNonce(nonce string) bool {
	if len(nonce) != 32 {
		return false
	}
	for i := 0; i < len(nonce); i++ {
		c := nonce[i]
		if !(c >= '0' && c <= '9' || c >= 'a' && c <= 'f') {
			return false
		}
	}
	return true
}
