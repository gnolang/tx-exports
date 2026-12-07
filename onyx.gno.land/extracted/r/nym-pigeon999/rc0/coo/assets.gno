package coo

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"math"
	"strconv"

	"gno.land/p/nym-pigeon999/rc0/coo/campaign/v0"
	"gno.land/p/nym-pigeon999/rc0/coo/fault/v0"
	"gno.land/r/nt/grc20reg/v0"
)

// giftAsset is what a campaign gives away:
// native ugnot or a GRC20 token registered in gno.land/r/nt/grc20reg ("<token realm path>.<SYMBOL>").
// Its methods only read: moving funds needs this realm's cur,
// which never goes through an interface (see pullGift and payGift).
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

// pullGift moves a gift deposit of amount from `from` to this realm.
// Native gifts are attached to the call (checked by collectDeposit), so there is nothing to pull;
// tokens need an allowance granted to this realm.
// Only this realm's own asset types are accepted:
// cur is never handed to an implementation chosen at run time.
func pullGift(cur realm, gift giftAsset, from address, amount int64) {
	switch asset := gift.(type) {
	case nativeAsset:
		return
	case tokenAsset:
		if amount <= 0 {
			return
		}

		grc20reg.TransferFrom(0, cur, asset.key, from, Address(), amount)
	default:
		fault.Fail(fault.CodeInvariant, "unknown gift asset type")
	}
}

// payGift sends amount of gift from this realm to `to`. Nothing happens for a non-positive amount.
// Only this realm's own asset types are accepted (see pullGift).
func payGift(cur realm, gift giftAsset, to address, amount int64) {
	switch asset := gift.(type) {
	case nativeAsset:
		if amount <= 0 {
			return
		}

		must(campaign.ValidateAddress(to, "payee"))
		banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(Address(), to, chain.Coins{chain.NewCoin(Denom, amount)})
	case tokenAsset:
		if amount <= 0 {
			return
		}

		must(campaign.ValidateAddress(to, "payee"))
		grc20reg.Transfer(0, cur, asset.key, to, amount)
	default:
		fault.Fail(fault.CodeInvariant, "unknown gift asset type")
	}
}

// collectDeposit takes a deposit of fee ugnot plus pot gifts from caller:
// ugnot attached to the call (the fee, plus the pot for native gifts)
// and gift tokens pulled from caller.
// The attachment must match exactly,
// and the call must be a direct MsgCall so the attachment is the caller's own.
func collectDeposit(cur realm, gift giftAsset, caller address, fee, pot int64) {
	fault.Invariant(fee >= 0 && pot >= 0, "negative deposit")

	if !cur.Previous().IsUserCall() {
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

	pullGift(cur, gift, caller, pulled)
}
