// SPDX-License-Identifier: GPL-3.0-or-later

package demo_store

import (
	"chain"
	"strings"
	"testing"
	"time"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/urequire/v0"
	"gno.land/r/g1j0gmyw5lfum8766mugujdkkl49ctl8wlghsp3l/pact/paykit"
)

func coins(n int64) chain.Coins {
	return chain.NewCoins(chain.NewCoin("ugnot", n))
}

func fund(n int64) {
	testing.IssueCoins(chain.PackageAddress(paykitPath), coins(n))
}

func asUser(user address, height int64, sent chain.Coins) {
	ctx := testing.GetContext()
	ctx.CurrentRealm = testing.NewUserRealm(user)
	ctx.OriginCaller = user
	ctx.OriginSend = sent
	ctx.Height = height
	ctx.Time = time.Unix(1_700_000_000, 0)
	testing.SetContext(ctx)
}

func setupOnce(cur realm, t *testing.T) {
	t.Helper()
	if Ready() {
		return
	}
	urequire.NotPanics(t, cur, func() {
		Setup(cross(cur), 0)
	})
}

func payItem(cur realm, t *testing.T, user address, nonce string, price int64) {
	t.Helper()
	fund(price)
	asUser(user, 50, coins(price))
	urequire.NotPanics(t, cur, func() {
		paykit.PayRegistry(cross(cur), registryName, nonce, price, "ugnot", chain.PackageAddress(pkgPath))
	})
}

func TestSetupPayClaimAndPolicy(cur realm, t *testing.T) {
	raw := Render("")
	if !Ready() {
		urequire.True(t, strings.Contains(raw, "Setup"), "unconfigured render")
	}
	setupOnce(cur, t)
	page := Render("")
	urequire.True(t, strings.Contains(page, "Tavern tea"), "catalog")
	urequire.True(t, strings.Contains(page, "1000000"), "price")
	urequire.True(t, strings.Contains(page, "gnokey maketx call"), "command")
	urequire.True(t, strings.Contains(page, "PayRegistry"), "pay link")
	urequire.True(t, strings.Contains(Render("nope"), "Unknown path"), "unknown path")

	alice := testutils.TestAddress("alice-shop")
	bob := testutils.TestAddress("bob-shop")
	store := chain.PackageAddress(pkgPath)
	before := paykit.CustodyOf(registryName, "ugnot")
	_ = before

	payItem(cur, t, alice, "tea-aaaaaaaa", 1000000)
	urequire.True(t, paykit.HasReceipt(registryName, "tea-aaaaaaaa", 1000000, "ugnot", store), "tea receipt")

	asUser(alice, 51, nil)
	urequire.NotPanics(t, cur, func() {
		Claim(cross(cur), "tea", "tea-aaaaaaaa")
	})
	urequire.True(t, Claimed("tea", alice), "alice claimed")
	got, ok := GetClaim("tea", alice)
	urequire.True(t, ok, "claim copy")
	urequire.Equal(t, "tea-aaaaaaaa", got.Nonce)
	got.Nonce = "mutated"
	got2, _ := GetClaim("tea", alice)
	urequire.Equal(t, "tea-aaaaaaaa", got2.Nonce)

	asUser(alice, 52, nil)
	urequire.AbortsContains(t, cur, "already claimed", func() {
		Claim(cross(cur), "tea", "tea-aaaaaaaa")
	})

	asUser(bob, 53, nil)
	urequire.AbortsContains(t, cur, "receipt payer mismatch", func() {
		Claim(cross(cur), "tea", "tea-aaaaaaaa")
	})

	payItem(cur, t, bob, "tea-bbbbbbbb", 1000000)
	asUser(bob, 54, nil)
	urequire.NotPanics(t, cur, func() {
		Claim(cross(cur), "tea", "tea-bbbbbbbb")
	})
	urequire.True(t, Claimed("tea", bob), "bob claimed")

	payItem(cur, t, alice, "bread-cccccccc", 2000000)
	asUser(alice, 55, nil)
	urequire.AbortsContains(t, cur, "rate limit exceeded", func() {
		Claim(cross(cur), "bread", "bread-cccccccc")
	})
	urequire.False(t, Claimed("bread", alice), "rate blocked the claim")

	asUser(bob, 56, nil)
	urequire.AbortsContains(t, cur, "receipt not found", func() {
		Claim(cross(cur), "stew", "stew-dddddddd")
	})
	urequire.AbortsContains(t, cur, "bad nonce", func() {
		Claim(cross(cur), "tea", "not-a-tea-nonce")
	})
	urequire.AbortsContains(t, cur, "unknown item", func() {
		Claim(cross(cur), "cake", "cake-eeeeeeee")
	})
}

func TestPayRejectedByStorePolicy(cur realm, t *testing.T) {
	setupOnce(cur, t)
	alice := testutils.TestAddress("alice-over")
	fund(6000000)
	asUser(alice, 80, coins(6000000))
	urequire.AbortsContains(t, cur, "amount above max", func() {
		paykit.PayRegistry(cross(cur), registryName, "stew-zzzzzzzz", 6000000, "ugnot", chain.PackageAddress(pkgPath))
	})
	other := testutils.TestAddress("other-recv")
	fund(1000000)
	asUser(alice, 81, coins(1000000))
	urequire.AbortsContains(t, cur, "allowlist miss", func() {
		paykit.PayRegistry(cross(cur), registryName, "tea-yyyyyyyy", 1000000, "ugnot", other)
	})
}
