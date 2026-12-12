// Package strongbox is a Who Goes There sample realm: a box of coins with a
// keeper and a motto.
package strongbox

import (
	"chain/runtime/unsafe"
	"strconv"
)

var (
	keeper = address("g1uc47a3gfylqc5kphys0tpha9njqpf9936a5u94")
	box    int64
	motto  = "nothing gets out"
)

func init() { box = 100 }

// SetKeeper names a new keeper.
func SetKeeper(cur realm, a address) {
	if cur.Previous().Address() != keeper {
		panic("not the keeper")
	}
	keeper = a
}

// Withdraw takes n coins out of the box.
func Withdraw(cur realm, n int64) {
	if cur.Previous().Address() != keeper {
		panic("not the keeper")
	}
	if n <= 0 || n > box {
		panic("the box is short")
	}
	box -= n
}

// SetMotto changes the motto.
func SetMotto(cur realm, s string) {
	p := cur.Previous()
	if !p.IsUserCall() || unsafe.OriginCaller() != keeper {
		panic("keeper only, signing directly")
	}
	motto = s
}

func Keeper() address { return keeper }

func Render(_ string) string {
	return "# Strongbox\n\nkeeper: " + string(keeper) + "\n\nbox: " + strconv.FormatInt(box, 10) + "\n\nmotto: " + motto + "\n"
}
