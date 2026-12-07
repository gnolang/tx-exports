package coo

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"math"
	"strconv"

	"gno.land/p/nym-pigeon999/rc1/coo/campaign/v0"
	"gno.land/p/nym-pigeon999/rc1/coo/fault/v0"
	"gno.land/r/nt/grc20reg/v0"
)

// giftAsset is what a campaign gives away:
// native ugnot or a GRC20 token registered in gno.land/r/nt/grc20reg ("<token realm path>.<SYMBOL>").
// Its methods only read: funds are moved by the crossing functions themselves
// (see payout and checkDeposit).
type giftAsset interface {
	// IsNative reports whether gifts are the native coin,
	// which arrives attached to the call instead of being pulled.
	IsNative() bool
	// BalanceOf is owner's balance.
	BalanceOf(owner address) int64
}

// assetOf resolves an asset key; nil for malformed keys and unknown tokens.
func assetOf(key string) giftAsset {
	if key == Denom {
		return nativeAsset{}
	}

	if campaign.ValidateAssetKey(key) != nil {
		return nil
	}

	if grc20reg.Get(key) == nil {
		return nil
	}

	return tokenAsset{key: key}
}

// nativeAsset is the native coin.
type nativeAsset struct{}

func (nativeAsset) IsNative() bool {
	return true
}

func (nativeAsset) BalanceOf(owner address) int64 {
	return banker.NewReadonlyBanker().GetCoin(owner, Denom)
}

// tokenAsset is a GRC20 token registered in grc20reg.
// It keeps only the key: holding the *grc20.Token would make every transaction of this realm
// load the grc20 types, native claims included.
type tokenAsset struct {
	key string
}

func (tokenAsset) IsNative() bool {
	return false
}

func (asset tokenAsset) BalanceOf(owner address) int64 {
	return grc20reg.MustGet(asset.key).BalanceOf(owner)
}

// tokenKeyOf is the grc20reg key of a token gift ("" for the native coin).
// Only this realm's own asset types are accepted,
// so funds only ever move through code this realm declares.
func tokenKeyOf(gift giftAsset) string {
	switch asset := gift.(type) {
	case nativeAsset:
		return ""
	case tokenAsset:
		return asset.key
	default:
		fault.Fail(fault.CodeInvariant, "unknown gift asset type")
	}

	return ""
}

// payout is a payment from this realm: amount of an asset to `to`.
// It is worked out and checked here, without this realm's cur;
// the crossing function that received cur sends it:
//
//	if pay, ok := payoutOf(gift, to, amount); ok {
//		if pay.token == "" {
//			banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(Address(), pay.to, pay.coins())
//		} else {
//			grc20reg.Transfer(0, cur, pay.token, pay.to, pay.amount)
//		}
//	}
type payout struct {
	to     address
	amount int64
	token  string // grc20reg key; "" for the native coin
}

// coins is a native payout as coins.
func (pay payout) coins() chain.Coins {
	return chain.Coins{chain.NewCoin(Denom, pay.amount)}
}

// payoutOf checks a payment of amount of gift to `to`.
// ok is false when there is nothing to pay (a non-positive amount).
func payoutOf(gift giftAsset, to address, amount int64) (payout, bool) {
	if amount <= 0 {
		return payout{}, false
	}

	must(campaign.ValidateAddress(to, "payee"))

	return payout{to: to, amount: amount, token: tokenKeyOf(gift)}, true
}

// addFees adds the service fee and the claim fee deposit of a call.
// Both are bounded far below the int64 range, but the sum is checked anyway.
func addFees(serviceFee, claimFees int64) int64 {
	fault.Invariant(serviceFee >= 0 && claimFees >= 0, "negative fee")

	if claimFees > math.MaxInt64-serviceFee {
		fault.Fail(fault.CodeInvalidArgument, "fees overflow")
	}

	return serviceFee + claimFees
}

// checkDeposit checks the ugnot attached to a deposit-taking call
// and returns the gift tokens still to pull from the caller.
// The deposit is fee ugnot (service fee and claim fees) plus pot gifts:
// native gifts arrive attached with the fee (nothing to pull),
// tokens are pulled by the crossing function with
// grc20reg.TransferFrom(0, cur, tokenKeyOf(gift), caller, Address(), pulled),
// which needs an allowance granted to this realm.
// The attachment must match exactly.
//
// userCall is cur.Previous().IsUserCall() of the crossing function.
// Coins attached to a transaction go to the realm it calls directly,
// so the attachment reached this realm only in a direct MsgCall;
// any other caller is refused.
func checkDeposit(userCall bool, gift giftAsset, fee, pot int64) int64 {
	fault.Invariant(fee >= 0 && pot >= 0, "negative deposit")

	if !userCall {
		fault.Fail(fault.CodePayment, "deposits must be made by a direct MsgCall")
	}

	attached, pulled := fee, pot
	if gift.IsNative() {
		if pot > math.MaxInt64-fee {
			fault.Fail(fault.CodeInvalidArgument, "deposit overflows")
		}

		attached, pulled = fee+pot, 0
	}

	sent := unsafe.OriginSend()
	if attached == 0 {
		if !sent.IsZero() {
			fault.Fail(fault.CodePayment, "attach no coins, got "+strconv.Quote(sent.String()))
		}
	} else if len(sent) != 1 || sent[0].Denom != Denom || sent[0].Amount != attached {
		fault.Fail(fault.CodePayment, "attach exactly "+strconv.FormatInt(attached, 10)+Denom+
			", got "+strconv.Quote(sent.String()))
	}

	return pulled
}
