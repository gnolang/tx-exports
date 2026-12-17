package demo_vault_v2

import (
	"chain/runtime/unsafe"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
	kilnswitch "gno.land/r/g1sj0rglavvfqfrg5nd4h4lhdle5vtqqp44xap5e/kilnswitch_v1"
)

const projectID = "my_vault"

var balances = avl.NewTree() // key: address.String() -> value: int64

// Deposit credits simulated funds to the caller, guarded by KilnSwitch's "deposits" flag.
func Deposit(cur realm, amount int64) {
	kilnswitch.RequireActive(projectID, "deposits")
	if amount <= 0 {
		panic("vault: deposit amount must be positive")
	}

	caller := unsafe.PreviousRealm().Address().String()
	current := getBalance(caller)
	balances.Set(caller, current+amount)
}

// Withdraw deducts simulated funds, guarded by KilnSwitch's "withdrawals" circuit breaker.
func Withdraw(cur realm, amount int64) {
	kilnswitch.RequireActive(projectID, "withdrawals")
	if amount <= 0 {
		panic("vault: withdrawal amount must be positive")
	}

	caller := unsafe.PreviousRealm().Address().String()
	current := getBalance(caller)
	if current < amount {
		panic("vault: insufficient balance")
	}
	balances.Set(caller, current-amount)
}

func getBalance(addr string) int64 {
	val := balances.Get(addr)
	if val == nil {
		return 0
	}
	return val.(int64)
}

// Render displays the vault status and real-time KilnSwitch circuit-breaker state.
func Render(path string) string {
	var sb strings.Builder
	sb.WriteString("# Demo Vault (Protected by KilnSwitch)\n\n")
	sb.WriteString("This consumer realm imports `gno.land/r/g1sj0rglavvfqfrg5nd4h4lhdle5vtqqp44xap5e/kilnswitch_v1` and enforces `RequireActive` guards on deposits and withdrawals.\n\n")

	depStatus := "🟢 ACTIVE"
	if !kilnswitch.IsActive(projectID, "deposits") {
		depStatus = "🔴 PAUSED"
	}
	withStatus := "🟢 ACTIVE"
	if !kilnswitch.IsActive(projectID, "withdrawals") {
		withStatus = "🔴 PAUSED"
	}

	sb.WriteString("## Live Circuit-Breaker Status\n\n")
	sb.WriteString(ufmt.Sprintf("- **Deposits (`deposits`):** %s\n", depStatus))
	sb.WriteString(ufmt.Sprintf("- **Withdrawals (`withdrawals`):** %s\n\n", withStatus))
	sb.WriteString("[Open KilnSwitch Control Plane →](/r/g1sj0rglavvfqfrg5nd4h4lhdle5vtqqp44xap5e/kilnswitch_v1:my_vault)\n")
	return sb.String()
}
