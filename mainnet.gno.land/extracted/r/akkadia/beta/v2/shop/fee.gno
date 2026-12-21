package shop

import (
	"chain"
	"strconv"
)

var purchaseFee int64
var paused = true

func GetPurchaseFee() int64 { return purchaseFee }

func SetPurchaseFee(cur realm, amount int64) {
	caller := assertAdmin(0, cur)
	if amount < 0 {
		panic("negative purchase fee")
	}
	if amount == purchaseFee {
		return
	}
	previous := purchaseFee
	purchaseFee = amount
	chain.Emit("PurchaseFeeChanged", "executor", caller.String(), "previousFee", strconv.FormatInt(previous, 10), "newFee", strconv.FormatInt(amount, 10))
}

func IsPaused() bool { return paused }

func SetPaused(cur realm, value bool) {
	caller := assertAdmin(0, cur)
	if paused == value {
		return
	}
	previous := paused
	paused = value
	chain.Emit("PausedChanged", "executor", caller.String(), "previous", strconv.FormatBool(previous), "current", strconv.FormatBool(value))
}
