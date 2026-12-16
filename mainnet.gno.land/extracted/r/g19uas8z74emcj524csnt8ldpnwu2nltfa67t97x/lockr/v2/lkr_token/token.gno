// Package lkr_token implements a standard GRC20-compatible token (LKR, 6 decimals)
// on Gno.land onyx-1 for live Passkey-signed GRC20 transfers via Lockr v2 Smart Accounts.
package lkr_token

import (
	"chain/runtime"
	"errors"
	"strconv"
)

const (
	tokenName     = "Lockr Test Token"
	tokenSymbol   = "LKR"
	tokenDecimals = 6
	maxFaucetMint = 1_000_000_000 // 1,000 LKR per faucet call
)

var (
	totalSupply int64
	balances    map[string]int64
	allowances  map[string]int64 // owner + ":" + spender -> amount
)

func init() {
	balances = make(map[string]int64)
	allowances = make(map[string]int64)
}

func allowKey(owner, spender address) string {
	return owner.String() + ":" + spender.String()
}

func Name() string      { return tokenName }
func Symbol() string    { return tokenSymbol }
func Decimals() int     { return tokenDecimals }
func TotalSupply() int64 { return totalSupply }

func BalanceOf(owner address) int64 {
	return balances[owner.String()]
}

func Allowance(owner, spender address) int64 {
	return allowances[allowKey(owner, spender)]
}

// Faucet mints up to 1,000 LKR to any address on testnet for live GRC20 Passkey demos.
func Faucet(cur realm, to address, amount int64) {
	if !to.IsValid() {
		panic("invalid recipient address")
	}
	if amount <= 0 || amount > maxFaucetMint {
		panic("faucet amount must be between 1 and 1000000000")
	}
	balances[to.String()] += amount
	totalSupply += amount
}

// Transfer moves LKR from the immediate caller (user or realm) to recipient.
func Transfer(cur realm, to address, amount int64) error {
	from := cur.Previous().Address()
	if !to.IsValid() {
		return errors.New("invalid recipient address")
	}
	if amount <= 0 {
		return errors.New("amount must be positive")
	}
	if balances[from.String()] < amount {
		return errors.New("insufficient LKR balance")
	}
	balances[from.String()] -= amount
	balances[to.String()] += amount
	return nil
}

// Approve sets an allowance for spender to pull LKR from the caller.
func Approve(cur realm, spender address, amount int64) error {
	owner := cur.Previous().Address()
	if !spender.IsValid() {
		return errors.New("invalid spender address")
	}
	if amount < 0 {
		return errors.New("allowance cannot be negative")
	}
	allowances[allowKey(owner, spender)] = amount
	return nil
}

// TransferFrom moves LKR using a prior allowance.
func TransferFrom(cur realm, from, to address, amount int64) error {
	spender := cur.Previous().Address()
	if !from.IsValid() || !to.IsValid() {
		return errors.New("invalid address")
	}
	if amount <= 0 {
		return errors.New("amount must be positive")
	}
	k := allowKey(from, spender)
	if allowances[k] < amount {
		return errors.New("insufficient LKR allowance")
	}
	if balances[from.String()] < amount {
		return errors.New("insufficient LKR balance")
	}
	allowances[k] -= amount
	balances[from.String()] -= amount
	balances[to.String()] += amount
	return nil
}

func Render(_ string) string {
	return "# Lockr Test Token (LKR)\n\n" +
		"- **Symbol:** `" + tokenSymbol + "`\n" +
		"- **Decimals:** `6`\n" +
		"- **Total Supply:** `" + strconv.FormatInt(totalSupply, 10) + "` micro-LKR\n" +
		"- **Chain:** `" + runtime.ChainID() + "`\n"
}
