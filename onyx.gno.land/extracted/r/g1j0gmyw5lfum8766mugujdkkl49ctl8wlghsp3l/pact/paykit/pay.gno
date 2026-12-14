// SPDX-License-Identifier: GPL-3.0-or-later

package paykit

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"time"

	"gno.land/p/g1j0gmyw5lfum8766mugujdkkl49ctl8wlghsp3l/pact/policy"
)

// PayRegistry settles one registry payment.
// Coins must be attached with -send for the exact denom and amount.
// The caller must be a direct user call (gnokey maketx call).
func PayRegistry(cur realm, name, nonce string, expectedAmount int64, denom string, receiver address) {
	if !cur.Previous().IsUserCall() {
		panic("paykit: user call required")
	}
	requireExact(denom, expectedAmount)
	reg := mustReg(name)
	paymentKey, err := PaymentKey(nonce, expectedAmount, denom, receiver)
	if err != nil {
		panic(err.Error())
	}
	if _, exists := loadReceiptByKey(name, paymentKey); exists {
		panic("paykit: duplicate payment")
	}
	if reg.Paused {
		panic("paykit: registry paused")
	}
	payer := cur.Previous().Address()
	ctx := policy.Context{
		RegistryID: name,
		Payer:      payer,
		Receiver:   receiver,
		Amount:     expectedAmount,
		Denom:      denom,
		Nonce:      nonce,
		Now:        time.Now(),
		Height:     runtime.ChainHeight(),
		Paused:     reg.Paused,
	}
	if reg.SpecText != "" {
		pol := mustCompile(reg.SpecText)
		if err := pol.Evaluate(ctx, ledgerOf(name)); err != nil {
			panic("paykit: " + err.Error())
		}
		policy.Commit(pol, ctx, ledgerOf(name))
	}
	if reg.Custody {
		custodyAdd(name, denom, expectedAmount)
	} else {
		sendOut(cur, receiver, denom, expectedAmount)
	}
	storeReceipt(reg, paymentKey, payer, receiver, expectedAmount, denom)
	emitPaid(name, nonce, payer, receiver, expectedAmount, denom, reg.Custody)
}

// PayEphemeral forwards an exact payment and emits PaymentProcessed.
// It does not store a receipt and does not consult a registry policy.
func PayEphemeral(cur realm, nonce string, expectedAmount int64, denom string, receiver address) {
	if !cur.Previous().IsUserCall() {
		panic("paykit: user call required")
	}
	requireExact(denom, expectedAmount)
	if _, err := PaymentKey(nonce, expectedAmount, denom, receiver); err != nil {
		panic(err.Error())
	}
	payer := cur.Previous().Address()
	sendOut(cur, receiver, denom, expectedAmount)
	emitPaid("", nonce, payer, receiver, expectedAmount, denom, false)
}

// Withdraw sends custody coins to `to`. Only the registry admin can call it.
func Withdraw(cur realm, name, denom string, amount int64, to address) {
	reg := mustReg(name)
	requireAdmin(cur, reg)
	if !reg.Custody {
		panic("paykit: not a custody registry")
	}
	if amount <= 0 || !validDenom(denom) || !validAddr(to) {
		panic("paykit: bad args")
	}
	if CustodyOf(name, denom) < amount {
		panic("paykit: insufficient custody")
	}
	custodySub(name, denom, amount)
	sendOut(cur, to, denom, amount)
	chain.Emit(
		"CustodyWithdrawn",
		"registry", name,
		"admin", cur.Previous().Address().String(),
		"to", to.String(),
		"amount", strconv.FormatInt(amount, 10),
		"denom", denom,
	)
}

// Prune deletes up to maxN expired receipts for one registry.
// It does not move coins. Custody balances stay until Withdraw.
// The scan stops after maxPruneScan index entries.
func Prune(cur realm, name string, maxN int) int {
	reg := mustReg(name)
	_ = cur
	if maxN <= 0 || maxN > maxPruneN {
		panic("paykit: bad prune limit")
	}
	if reg.ExpiryBlocks == 0 {
		return 0
	}
	height := runtime.ChainHeight()
	removed := 0
	scanned := 0
	start := name + "/"
	end := name + "0"
	var drop []string
	receiptOrder.Iterate(start, end, func(key string, value any) bool {
		if removed >= maxN || scanned >= maxPruneScan {
			return true
		}
		scanned++
		pk, ok := value.(string)
		if !ok {
			return false
		}
		rc, found := loadReceiptByKey(name, pk)
		if !found {
			drop = append(drop, key)
			return false
		}
		if rc.Live(height) {
			return false
		}
		drop = append(drop, key)
		receipts.Remove(receiptStorageKey(name, pk))
		removed++
		return false
	})
	for _, key := range drop {
		receiptOrder.Remove(key)
	}
	return removed
}

// HasReceipt reports a stored, unexpired payment for this exact key.
func HasReceipt(name, nonce string, amount int64, denom string, receiver address) bool {
	rc, ok := GetReceipt(name, nonce, amount, denom, receiver)
	if !ok {
		return false
	}
	return rc.Live(runtime.ChainHeight())
}

// GetReceipt returns a copy of the stored receipt, including expired ones.
func GetReceipt(name, nonce string, amount int64, denom string, receiver address) (Receipt, bool) {
	paymentKey, err := PaymentKey(nonce, amount, denom, receiver)
	if err != nil {
		return Receipt{}, false
	}
	return loadReceiptByKey(name, paymentKey)
}

// Receipts returns a page of receipt copies in sequence order.
func Receipts(name string, offset, limit int) []Receipt {
	if _, ok := loadReg(name); !ok {
		return nil
	}
	if offset < 0 {
		offset = 0
	}
	if limit <= 0 || limit > maxPage {
		limit = maxPage
	}
	out := make([]Receipt, 0, limit)
	seen := 0
	receiptOrder.Iterate(name+"/", name+"0", func(_ string, value any) bool {
		if len(out) >= limit {
			return true
		}
		if seen < offset {
			seen++
			return false
		}
		seen++
		pk, ok := value.(string)
		if !ok {
			return false
		}
		rc, found := loadReceiptByKey(name, pk)
		if found {
			out = append(out, rc)
		}
		return false
	})
	return out
}

func requireExact(denom string, amount int64) {
	if amount <= 0 || !validDenom(denom) {
		panic("paykit: exact amount required")
	}
	sent := unsafe.OriginSend()
	if sent.AmountOf(denom) != amount {
		panic("paykit: exact amount required")
	}
	for _, c := range sent {
		if c.Amount > 0 && c.Denom != denom {
			panic("paykit: exact amount required")
		}
	}
}

func mustCompile(specText string) policy.Policy {
	spec, err := policy.Parse(specText)
	if err != nil {
		panic("paykit: " + err.Error())
	}
	pol, err := spec.Compile()
	if err != nil {
		panic("paykit: " + err.Error())
	}
	return pol
}

func sendOut(cur realm, to address, denom string, amount int64) {
	bnk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	bnk.SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin(denom, amount)))
}

func storeReceipt(reg Registry, paymentKey string, payer, receiver address, amount int64, denom string) {
	height := runtime.ChainHeight()
	expires := int64(0)
	if reg.ExpiryBlocks > 0 {
		if height > maxInt64-reg.ExpiryBlocks {
			panic("paykit: expiry overflow")
		}
		expires = height + reg.ExpiryBlocks
	}
	rc := Receipt{
		Seq:           reg.NextSeq,
		Registry:      reg.Name,
		Nonce:         nonceOf(paymentKey),
		Payer:         payer,
		Receiver:      receiver,
		Amount:        amount,
		Denom:         denom,
		Height:        height,
		TimeUnix:      time.Now().Unix(),
		Custody:       reg.Custody,
		ExpiresHeight: expires,
		PaymentKey:    paymentKey,
	}
	receipts.Set(receiptStorageKey(reg.Name, paymentKey), rc)
	receiptOrder.Set(orderKey(reg.Name, rc.Seq), paymentKey)
	reg.NextSeq++
	saveReg(reg)
}

func nonceOf(paymentKey string) string {
	for i := 0; i < len(paymentKey); i++ {
		if paymentKey[i] == '|' {
			return paymentKey[:i]
		}
	}
	return ""
}

func emitPaid(name, nonce string, payer, receiver address, amount int64, denom string, custody bool) {
	registry := name
	if registry == "" {
		registry = "ephemeral"
	}
	held := "false"
	if custody {
		held = "true"
	}
	chain.Emit(
		"PaymentProcessed",
		"registry", registry,
		"nonce", nonce,
		"payer", payer.String(),
		"receiver", receiver.String(),
		"amount", strconv.FormatInt(amount, 10),
		"denom", denom,
		"custody", held,
	)
}
