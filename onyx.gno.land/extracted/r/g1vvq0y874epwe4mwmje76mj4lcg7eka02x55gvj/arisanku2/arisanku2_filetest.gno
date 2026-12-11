// PKGPATH: gno.land/r/g1vvq0y874epwe4mwmje76mj4lcg7eka02x55gvj/arisanku2_test/main
package main

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"testing"
	"gno.land/r/g1vvq0y874epwe4mwmje76mj4lcg7eka02x55gvj/arisanku2"
)

func main(cur realm) {
	creator := unsafe.OriginCaller()
	member2Addr := address("g1qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqq")
	realmAddr := chain.PackageAddress("gno.land/r/g1vvq0y874epwe4mwmje76mj4lcg7eka02x55gvj/arisanku2")

	println("=== 1. Create Arisan ===")
	arisanku2.NewArisan(cross(cur), 1000, 2)
	println(arisanku2.Render(""))

	println("=== 2. Insufficient Deposit Test ===")
	testing.IssueCoins(creator, chain.Coins{{Denom: "ugnot", Amount: 500}})
	testing.SetOriginCaller(creator)
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 500}})
	if r := revive(func() {
		arisanku2.JoinArisan(cross(cur))
	}); r != nil {
		println("Caught expected panic:", r)
	}

	println("=== 3. Join Arisan (Member 1) ===")
	testing.IssueCoins(creator, chain.Coins{{Denom: "ugnot", Amount: 2000}})
	testing.SetOriginCaller(creator)
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 2000}})
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(creator, realmAddr, chain.Coins{{Denom: "ugnot", Amount: 2000}})
	arisanku2.JoinArisan(cross(cur))

	println("=== 3b. Join Arisan (Member 2) ===")
	testing.IssueCoins(member2Addr, chain.Coins{{Denom: "ugnot", Amount: 2000}})
	testing.SetOriginCaller(member2Addr)
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 2000}})
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(member2Addr, realmAddr, chain.Coins{{Denom: "ugnot", Amount: 2000}})
	arisanku2.JoinArisan(cross(cur))

	println("=== 4. Start Arisan ===")
	testing.SetOriginCaller(creator)
	arisanku2.StartArisan(cross(cur))
	println(arisanku2.Render(""))

	println("=== 5. Claim Round 1 ===")
	testing.SetOriginCaller(creator)
	arisanku2.ClaimRound(cross(cur))
	println(arisanku2.Render(""))

	println("=== 6. Claim Round 2 ===")
	testing.SetOriginCaller(member2Addr)
	arisanku2.ClaimRound(cross(cur))
	println(arisanku2.Render(""))
}

// Output:
// === 1. Create Arisan ===
// # ArisanKu — Decentralized Prepaid Rotating Savings Circle
//
// Status: **Registration Phase**
//
// - **Creator**: g1wymu47drhr0kuq2098m792lytgtj2nyx77yrsm
// - **Amount Per Round**: 1000 ugnot
// - **Total Rounds**: 2
// - **Members Joined**: 0 / 2
//
// ## Members
// No members yet.
//
// ## Rotation Schedule
// Rotation schedule will be locked when Arisan starts.
//
// === 2. Insufficient Deposit Test ===
// Caught expected panic: incorrect deposit amount: required 2000 ugnot
// === 3. Join Arisan (Member 1) ===
// === 3b. Join Arisan (Member 2) ===
// === 4. Start Arisan ===
// # ArisanKu — Decentralized Prepaid Rotating Savings Circle
//
// Status: **Active (Round 1 of 2)**
//
// - **Creator**: g1wymu47drhr0kuq2098m792lytgtj2nyx77yrsm
// - **Amount Per Round**: 1000 ugnot
// - **Total Rounds**: 2
// - **Members Joined**: 2 / 2
//
// ## Members
// 1. g1wymu47drhr0kuq2098m792lytgtj2nyx77yrsm
// 2. g1qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqq
//
// ## Rotation Schedule
// - Round 1: g1wymu47drhr0kuq2098m792lytgtj2nyx77yrsm
// - Round 2: g1qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqq
//
// === 5. Claim Round 1 ===
// # ArisanKu — Decentralized Prepaid Rotating Savings Circle
//
// Status: **Active (Round 2 of 2)**
//
// - **Creator**: g1wymu47drhr0kuq2098m792lytgtj2nyx77yrsm
// - **Amount Per Round**: 1000 ugnot
// - **Total Rounds**: 2
// - **Members Joined**: 2 / 2
//
// ## Members
// 1. g1wymu47drhr0kuq2098m792lytgtj2nyx77yrsm
// 2. g1qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqq
//
// ## Rotation Schedule
// - Round 1: g1wymu47drhr0kuq2098m792lytgtj2nyx77yrsm
// - Round 2: g1qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqq
//
// === 6. Claim Round 2 ===
// # ArisanKu — Decentralized Prepaid Rotating Savings Circle
//
// Status: **Completed**
//
// - **Creator**: g1wymu47drhr0kuq2098m792lytgtj2nyx77yrsm
// - **Amount Per Round**: 1000 ugnot
// - **Total Rounds**: 2
// - **Members Joined**: 2 / 2
//
// ## Members
// 1. g1wymu47drhr0kuq2098m792lytgtj2nyx77yrsm
// 2. g1qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqq
//
// ## Rotation Schedule
// - Round 1: g1wymu47drhr0kuq2098m792lytgtj2nyx77yrsm
// - Round 2: g1qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqq
