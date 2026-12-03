// Package bastion_vault is a reference Treasury Vault realm demonstrating
// composable integration with gno.land/p/g16xt45hz2m7dwzx2w6dz90q7asn9c7lf00eq82l/bastion:
//   - Velocity-capped fast withdrawals with automatic circuit-breaker tripping
//   - Timelocked M-of-N multisig large withdrawals
//   - PolicyUserOnly enforcement on sensitive vault operations
//   - Emergency Guardian pause without relinquishing admin custody
package bastion_vault

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/g16xt45hz2m7dwzx2w6dz90q7asn9c7lf00eq82l/bastion"
	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/ufmt/v0"
)

const (
	ScopeDeposit  = "deposit"
	ScopeWithdraw = "withdraw"
	DefaultDenom  = "ugnot"
)

var (
	guard          *bastion.Guard
	vaultAddr      address
	totalDeposited int64
	totalWithdrawn int64
)

// Bootstrap initializes the Treasury Vault and embeds a Bastion Guard with:
//   - PolicyUserOnly on ADMIN and EXECUTOR (blocks cross-realm confused-deputy exploits)
//   - Fast-withdraw velocity cap: 1,000,000 ugnot per hour with AutoPause=true
//   - Timelock: 30s min delay (demo-friendly), 7-day grace, threshold 1 (configurable)
func Bootstrap(cur realm) {
	if guard != nil {
		panic("bastionvault: already bootstrapped")
	}
	caller := cur.Previous().Address()
	vaultAddr = cur.Address()
	guard = bastion.NewGuard("Bastion Treasury Vault", caller)

	if err := guard.SetRolePolicy(0, cur, bastion.RoleAdmin, bastion.PolicyUserOnly); err != nil {
		panic(err)
	}
	if err := guard.SetRolePolicy(0, cur, bastion.RoleExecutor, bastion.PolicyUserOnly); err != nil {
		panic(err)
	}
	if err := guard.SetRateLimit(0, cur, ScopeWithdraw, 1_000_000, 3600, true); err != nil {
		panic(err)
	}
	if err := guard.SetTimelockConfig(0, cur, 30, 7*86400, 1); err != nil {
		panic(err)
	}
}

func mustGuard() *bastion.Guard {
	if guard == nil {
		panic("bastionvault: call Bootstrap first")
	}
	return guard
}

// Deposit accepts ugnot into the protected treasury vault.
func Deposit(cur realm) int64 {
	g := mustGuard()
	g.AssertNotPaused(ScopeDeposit)

	sent := unsafe.OriginSend()
	amt := sent.AmountOf(DefaultDenom)
	if amt <= 0 {
		panic("bastionvault: must send positive ugnot")
	}
	totalDeposited += amt
	chain.Emit(
		"BastionVaultDeposit",
		"from", cur.Previous().Address().String(),
		"amount", strconv.FormatInt(amt, 10),
	)
	return amt
}

// WithdrawFast sends ugnot immediately if the caller has RoleExecutor (USER_ONLY)
// AND the amount fits inside the hourly velocity rate limit. Exceeding the limit
// automatically trips the "withdraw" circuit breaker.
func WithdrawFast(cur realm, recipient address, amount int64) {
	g := mustGuard()
	g.AssertRole(0, cur, bastion.RoleExecutor)
	if !recipient.IsValid() {
		panic("bastionvault: invalid recipient address")
	}
	if err := g.CheckAndConsume(ScopeWithdraw, amount); err != nil {
		panic(err)
	}

	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), recipient, chain.Coins{{Denom: DefaultDenom, Amount: amount}})
	totalWithdrawn += amount

	chain.Emit(
		"BastionVaultWithdrawFast",
		"to", recipient.String(),
		"amount", strconv.FormatInt(amount, 10),
		"by", cur.Previous().Address().String(),
	)
}

// ProposeLargeWithdraw queues a large withdrawal into the Bastion Timelock + M-of-N queue.
func ProposeLargeWithdraw(cur realm, recipient address, amount int64, delaySec int64) uint64 {
	g := mustGuard()
	if !recipient.IsValid() {
		panic("bastionvault: invalid recipient address")
	}
	if amount <= 0 {
		panic("bastionvault: amount must be positive")
	}
	payload := recipient.String() + ":" + strconv.FormatInt(amount, 10)
	id, err := g.Propose(0, cur, "vault", "large_withdraw", payload, delaySec)
	if err != nil {
		panic(err)
	}
	return id
}

func ApproveWithdraw(cur realm, opID uint64) {
	if err := mustGuard().Approve(0, cur, opID); err != nil {
		panic(err)
	}
}

func CancelWithdraw(cur realm, opID uint64, reason string) {
	if err := mustGuard().Cancel(0, cur, opID, reason); err != nil {
		panic(err)
	}
}

// ExecuteWithdraw verifies timelock + approvals via Bastion and transfers funds.
func ExecuteWithdraw(cur realm, opID uint64) {
	g := mustGuard()
	g.AssertNotPaused(ScopeWithdraw)

	op, err := g.MarkExecuted(0, cur, opID)
	if err != nil {
		panic(err)
	}
	parts := strings.Split(op.Payload, ":")
	if len(parts) != 2 {
		panic("bastionvault: malformed withdraw payload")
	}
	recipient := address(parts[0])
	amount, err := strconv.ParseInt(parts[1], 10, 64)
	if err != nil || amount <= 0 || !recipient.IsValid() {
		panic("bastionvault: invalid withdraw payload")
	}

	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), recipient, chain.Coins{{Denom: DefaultDenom, Amount: amount}})
	totalWithdrawn += amount

	chain.Emit(
		"BastionVaultWithdrawTimelocked",
		"op_id", strconv.FormatUint(opID, 10),
		"to", recipient.String(),
		"amount", strconv.FormatInt(amount, 10),
	)
}

// Admin & Guardian forwarding controls
func GrantRole(cur realm, role string, account address, expiresAtUnix int64) {
	if err := mustGuard().GrantRoleWithExpiry(0, cur, role, account, expiresAtUnix); err != nil {
		panic(err)
	}
}

func EmergencyPause(cur realm, reason string) {
	if err := mustGuard().Pause(0, cur, reason); err != nil {
		panic(err)
	}
}

func Unpause(cur realm) {
	if err := mustGuard().Unpause(0, cur); err != nil {
		panic(err)
	}
}

func UnpauseWithdraw(cur realm) {
	if err := mustGuard().UnpauseScope(0, cur, ScopeWithdraw); err != nil {
		panic(err)
	}
}

func SetTimelockConfig(cur realm, minDelaySec, gracePeriodSec int64, threshold int) {
	if err := mustGuard().SetTimelockConfig(0, cur, minDelaySec, gracePeriodSec, threshold); err != nil {
		panic(err)
	}
}

// Balance returns the vault's current ugnot balance.
func Balance() int64 {
	if !vaultAddr.IsValid() {
		return 0
	}
	return banker.NewReadonlyBanker().GetCoin(vaultAddr, DefaultDenom)
}

func Render(path string) string {
	var sb strings.Builder
	sb.WriteString("# Bastion Protected Treasury Vault\n\n")
	sb.WriteString("_Reference integration importing `gno.land/p/g16xt45hz2m7dwzx2w6dz90q7asn9c7lf00eq82l/bastion`._\n\n")

	if guard == nil {
		sb.WriteString(ufmt.Sprintf("[Bootstrap Vault](%s)\n", txlink.Call("Bootstrap")))
		return sb.String()
	}

	sb.WriteString(ufmt.Sprintf("- **Vault Balance:** `%d ugnot`\n", Balance()))
	sb.WriteString(ufmt.Sprintf("- **Total Deposited:** `%d ugnot` | **Total Withdrawn:** `%d ugnot`\n\n", totalDeposited, totalWithdrawn))

	// Embed Bastion's built-in Markdown security summary in 1 line!
	sb.WriteString(guard.RenderSummary())

	sb.WriteString("### Actions\n\n")
	sb.WriteString(ufmt.Sprintf("- [Deposit 100,000 ugnot](%s)\n", txlink.NewLink("Deposit").SetSend("100000ugnot").URL()))
	if guard.IsPaused() {
		sb.WriteString(ufmt.Sprintf("- [Unpause Vault](%s)\n", txlink.Call("Unpause")))
	} else {
		sb.WriteString(ufmt.Sprintf("- [Emergency Pause](%s)\n", txlink.Call("EmergencyPause", "reason", "guardian_trigger")))
	}
	return sb.String()
}
