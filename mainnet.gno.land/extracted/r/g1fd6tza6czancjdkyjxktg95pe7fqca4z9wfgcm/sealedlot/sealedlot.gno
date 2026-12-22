// Package sealedlot is an auction house for sealed-bid second-price auctions,
// paid in ugnot. The auction rules live in gno.land/p/.../sealedlot; this
// realm takes deposits, pays out credits and renders the pages.
//
// How a lot runs:
//
//  1. A seller calls Open with a title, a reserve and two windows in blocks.
//  2. During the commit window a bidder calls Bid with the commitment hash and
//     sends a deposit in ugnot. The deposit must cover the bid.
//  3. During the reveal window the bidder calls Reveal with the amount and the
//     salt behind the hash.
//  4. After the reveal window anyone calls Settle. The highest revealed bid at
//     or above the reserve wins and pays the second-highest revealed bid, or
//     the reserve if that is higher.
//  5. Everyone with credits calls Withdraw: the seller gets the price, the
//     winner the rest of the deposit, every other bidder the whole deposit.
package sealedlot

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"errors"
	"strings"

	"gno.land/p/g1fd6tza6czancjdkyjxktg95pe7fqca4z9wfgcm/sealedlot"
)

const (
	denom   = "ugnot"
	pkgPath = "gno.land/r/g1fd6tza6czancjdkyjxktg95pe7fqca4z9wfgcm/sealedlot"
)

// realmAddress is this realm's own address, which holds the deposits.
func realmAddress() address {
	return chain.PackageAddress(pkgPath)
}

var house = sealedlot.NewHouse()

func caller(cur realm) address {
	return cur.Previous().Address()
}

func check(err error) {
	if err != nil {
		panic(err.Error())
	}
}

// Open starts a lot. reserve is in ugnot; the windows are numbers of blocks.
// It returns the lot id.
func Open(cur realm, title string, reserve, commitBlocks, revealBlocks int64) int {
	runtime.AssertOriginCall()
	id, err := house.Open(caller(cur), strings.TrimSpace(title), reserve, runtime.ChainHeight(), commitBlocks, revealBlocks)
	check(err)
	return id
}

// Bid places a sealed bid. Send the deposit in ugnot with the call. The
// commitment is the hex SHA-256 of "<lot id>:<your address>:<amount>:<salt>".
func Bid(cur realm, id int, commitment string) {
	runtime.AssertOriginCall()
	deposit, err := depositOf(unsafe.OriginSend())
	check(err)
	check(house.Bid(id, caller(cur), strings.ToLower(strings.TrimSpace(commitment)), deposit, runtime.ChainHeight()))
}

var errDenom = errors.New("only ugnot is accepted as a deposit")

// depositOf returns the ugnot amount sent with a call, refusing any other coin.
func depositOf(sent chain.Coins) (int64, error) {
	for _, c := range sent {
		if c.Denom != denom {
			return 0, errDenom
		}
	}
	return sent.AmountOf(denom), nil
}

// Reveal discloses a sealed bid during the lot's reveal window.
func Reveal(cur realm, id int, amount int64, salt string) {
	runtime.AssertOriginCall()
	check(house.Reveal(id, caller(cur), amount, salt, runtime.ChainHeight()))
}

// Settle closes a lot after its reveal window. Anyone can call it.
func Settle(cur realm, id int) {
	check(house.Settle(id, runtime.ChainHeight()))
}

// Withdraw pays the caller's credits in ugnot and returns the amount.
func Withdraw(cur realm) int64 {
	runtime.AssertOriginCall()
	to := caller(cur)
	amount := house.Withdraw(to)
	if amount > 0 {
		banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(cur.Address(), to, chain.Coins{{denom, amount}})
	}
	return amount
}

// Commitment returns the hash to send with Bid. It runs as a free query, but
// the salt travels to the node that answers it; for a private salt compute the
// hash locally instead (see the home page).
func Commitment(id int, bidder address, amount int64, salt string) string {
	return sealedlot.Commitment(id, bidder, amount, salt)
}

// Owed returns what the realm owes: deposits held by open lots plus credits
// not yet withdrawn. The realm's ugnot balance must never be below it.
func Owed() int64 {
	return house.TotalHeld() + house.TotalCredits()
}
