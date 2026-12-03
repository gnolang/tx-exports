// Package gnomeguard is the Gnome Guard vault realm for the Gnome Tavern
// Hackathon (DoraHacks, Gno.land).
//
// Gnome Guard is a port of the Circuit Guard idea (OKX X Layer TapeOut) to
// Gno.land: a user sets their own security limits, and the vault enforces
// them on every withdrawal. Deposit GNOT into the vault, and money can only
// leave when ALL of the owner's rules pass:
//
//   - max per transaction
//   - max per day (rolling 24h window, measured in blocks)
//   - cooldown between withdrawals (measured in blocks)
//   - allowlist of destination addresses (optional, off by default)
//   - pause / kill-switch (owner only)
//
// Honest design note: a Gno realm cannot intercept arbitrary transfers the
// way an EVM guardian contract can. GNOT sitting in a normal wallet can
// always be sent with a plain bank message, no realm involved. So Gnome
// Guard is a VAULT: funds are only protected once the owner moves them
// INTO this realm. Anything left in the wallet is unguarded. The README
// says this plainly; do not claim otherwise.
//
// Money movement uses the verified BankerTypeRealmSend pattern (see the
// cutpurse realm on Onyx and the Gno Security Guide): the realm can only
// ever send its OWN coins, and every send happens AFTER the state change
// is final (checks-effects-interactions).
//
// All amounts are in ugnot (1 GNOT = 1,000,000 ugnot). All time windows
// are in blocks (~3.5s per block on Onyx, so 24h ~= 24,600 blocks).
// Block height comes from runtime.ChainHeight(), the deterministic clock
// recommended for realms.
//
// Test status (2026-12-03, verified in the build VM with GNOROOT set to
// the gnolang/gno source tree, gno v1.8.1): `bash scripts/run-tests.sh`
// passes — gno fmt + gno lint clean, 17/17 unit tests pass. The
// 6-case attack simulator also passes 19/19 checks against a live
// local gnodev chain (see docs/TESTS.md). The realm has NOT been
// deployed to the Onyx testnet yet — that still needs a human faucet
// step. See docs/TESTS.md and docs/SUBMISSION.md.
package gnomeguard

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
)

// Denom is the only coin this vault accepts.
const Denom = "ugnot"

// UgnotPerGNOT is the number of ugnot in 1 GNOT.
const UgnotPerGNOT int64 = 1000000

// DayBlocks is ~24h at ~3.5s per block (same 24,600-block day used by
// other Onyx realms, e.g. BugTavern's MinDeadlineBlocks).
const DayBlocks int64 = 24600

// MaxHistory caps the on-chain withdrawal log.
const MaxHistory = 20

// Defaults for a fresh vault. The owner can change all of them.
const (
	DefaultMaxPerTx       int64 = 1000000   // 1 GNOT per withdrawal
	DefaultDailyLimit     int64 = 5000000   // 5 GNOT per day
	DefaultCooldownBlocks int64 = 100       // ~6 minutes between withdrawals
)

// WithdrawEvent is one entry in the public withdrawal log.
type WithdrawEvent struct {
	Caller address
	To     address
	Amount int64
	Height int64
	Result string // "ok" or the rejection reason (rejections are not logged)
}

var (
	// pkgPath is this realm's on-chain path, captured at deploy time.
	pkgPath string

	// owner is the vault owner. Claimed once via ClaimOwner right after
	// deploy; see the README for the claim-race note (MVP trade-off).
	owner    address
	ownerSet bool

	// paused is the kill-switch. While true, every withdrawal is rejected.
	paused bool

	// vaultBalance is the ugnot actually held by this realm. It is tracked
	// in state (rather than read from the bank) so the books are auditable
	// from the realm itself.
	vaultBalance int64

	// Rules set by the owner.
	maxPerTx       int64
	dailyLimit     int64
	cooldownBlocks int64

	// Allowlist. Off by default (any destination allowed). When enabled,
	// withdrawals only go to listed addresses.
	allowlistEnabled bool
	allowlist        map[address]bool
	allowlistList    []address

	// Daily spend window.
	spentToday     int64
	dayStartHeight int64
	dayStarted     bool

	// Withdrawal bookkeeping.
	lastWithdrawHeight int64
	withdrawCount      int64
	totalDeposited     int64
	totalWithdrawn     int64
	history            []WithdrawEvent
)

func init() {
	// No `cur realm` exists in init(), so the own-path lookup uses
	// unsafe.CurrentRealm() — the documented way to read the current
	// realm-context at deploy time (see chain/runtime/unsafe). It is
	// NOT used for caller authentication anywhere in this realm.
	pkgPath = unsafe.CurrentRealm().PkgPath()
	maxPerTx = DefaultMaxPerTx
	dailyLimit = DefaultDailyLimit
	cooldownBlocks = DefaultCooldownBlocks
	allowlist = map[address]bool{}
}

// ---------------------------------------------------------------------------
// Internal rule logic.
//
// These functions take an explicit caller address and (for withdrawals) an
// explicit block height, and return "" on success or a human-readable
// reason on failure. They never panic and never move coins, so the unit
// tests can drive every rule — including every rejection — without a
// chain, a wallet, or a banker. The thin crossing wrappers below add the
// caller authentication (cur.Previous().IsUserCall()), the coin-envelope
// reading (unsafe.OriginSend()), and the actual banker send.
// ---------------------------------------------------------------------------

func isOwner(caller address) bool {
	return ownerSet && caller == owner
}

// resetForTest restores fresh-vault state. Test-only setup helper: it is
// unexported, so no transaction can ever call it on-chain.
func resetForTest() {
	owner = address("")
	ownerSet = false
	paused = false
	vaultBalance = 0
	maxPerTx = DefaultMaxPerTx
	dailyLimit = DefaultDailyLimit
	cooldownBlocks = DefaultCooldownBlocks
	allowlistEnabled = false
	allowlist = map[address]bool{}
	allowlistList = []address{}
	spentToday = 0
	dayStartHeight = 0
	dayStarted = false
	lastWithdrawHeight = 0
	withdrawCount = 0
	totalDeposited = 0
	totalWithdrawn = 0
	history = []WithdrawEvent{}
}

// claimOwner makes caller the owner. Only the first claim succeeds.
func claimOwner(caller address) string {
	if ownerSet {
		return "owner already set"
	}
	owner = caller
	ownerSet = true
	return ""
}

// transferOwner moves ownership. Owner only.
func transferOwner(caller, newOwner address) string {
	if !isOwner(caller) {
		return "only the owner can transfer ownership"
	}
	if newOwner == address("") {
		return "new owner must not be empty"
	}
	owner = newOwner
	return ""
}

// setMaxPerTxRule changes the per-transaction cap. Owner only.
func setMaxPerTxRule(caller address, v int64) string {
	if !isOwner(caller) {
		return "only the owner can change limits"
	}
	if v <= 0 {
		return "max per tx must be > 0"
	}
	if v > dailyLimit {
		return "max per tx must be <= daily limit"
	}
	maxPerTx = v
	return ""
}

// setDailyLimitRule changes the daily cap. Owner only.
func setDailyLimitRule(caller address, v int64) string {
	if !isOwner(caller) {
		return "only the owner can change limits"
	}
	if v <= 0 {
		return "daily limit must be > 0"
	}
	if v < maxPerTx {
		return "daily limit must be >= max per tx"
	}
	dailyLimit = v
	return ""
}

// setCooldownRule changes the cooldown in blocks. Owner only.
func setCooldownRule(caller address, v int64) string {
	if !isOwner(caller) {
		return "only the owner can change limits"
	}
	if v < 0 {
		return "cooldown must be >= 0"
	}
	cooldownBlocks = v
	return ""
}

// setPausedRule flips the kill-switch. Owner only.
func setPausedRule(caller address, p bool) string {
	if !isOwner(caller) {
		return "only the owner can pause"
	}
	paused = p
	return ""
}

// setAllowlistEnabledRule turns the destination allowlist on/off.
func setAllowlistEnabledRule(caller address, enabled bool) string {
	if !isOwner(caller) {
		return "only the owner can change the allowlist"
	}
	allowlistEnabled = enabled
	return ""
}

// addAllowlistRule adds one destination. Owner only.
func addAllowlistRule(caller, a address) string {
	if !isOwner(caller) {
		return "only the owner can change the allowlist"
	}
	if a == address("") {
		return "address must not be empty"
	}
	if allowlist[a] {
		return "address already allowlisted"
	}
	allowlist[a] = true
	allowlistList = append(allowlistList, a)
	return ""
}

// removeAllowlistRule removes one destination. Owner only.
func removeAllowlistRule(caller, a address) string {
	if !isOwner(caller) {
		return "only the owner can change the allowlist"
	}
	if !allowlist[a] {
		return "address is not allowlisted"
	}
	delete(allowlist, a)
	kept := []address{}
	for _, x := range allowlistList {
		if x != a {
			kept = append(kept, x)
		}
	}
	allowlistList = kept
	return ""
}

// depositFor credits a deposit. Owner only, amount must be > 0.
// The wrapper reads the amount from the attached coins; this function
// only updates the books.
func depositFor(caller address, amount int64) string {
	if !isOwner(caller) {
		return "only the owner can deposit"
	}
	if amount <= 0 {
		return "deposit must be > 0 ugnot"
	}
	vaultBalance += amount
	totalDeposited += amount
	return ""
}

// rolloverDay starts a fresh daily window when the old one expired.
// Called by applyWithdraw; checkWithdraw computes the same thing
// read-only so views never mutate state.
func rolloverDay(height int64) {
	if !dayStarted || height >= dayStartHeight+DayBlocks {
		dayStarted = true
		dayStartHeight = height
		spentToday = 0
	}
}

// effectiveSpentToday is today's spend after a (hypothetical) rollover.
func effectiveSpentToday(height int64) int64 {
	if !dayStarted || height >= dayStartHeight+DayBlocks {
		return 0
	}
	return spentToday
}

// checkWithdraw runs every rule and returns "" if the withdrawal would
// pass, or the first failing rule's reason. Pure: it changes no state.
// The owner check comes first: only the vault owner may ever take funds
// out. Without it, anyone could drain the vault (the allowlist only
// restricts WHERE money goes, not WHO may move it).
func checkWithdraw(caller, to address, amount, height int64) string {
	if !isOwner(caller) {
		return "only the owner can withdraw"
	}
	if paused {
		return "vault is paused"
	}
	if amount <= 0 {
		return "amount must be > 0 ugnot"
	}
	if amount > vaultBalance {
		return "insufficient vault balance"
	}
	if amount > maxPerTx {
		return "amount exceeds max per transaction"
	}
	if effectiveSpentToday(height)+amount > dailyLimit {
		return "amount exceeds daily limit"
	}
	if withdrawCount > 0 && height < lastWithdrawHeight+cooldownBlocks {
		return "cooldown active, try again later"
	}
	if allowlistEnabled && !allowlist[to] {
		return "destination is not allowlisted"
	}
	return ""
}

// applyWithdraw updates the books after checkWithdraw passed. It must
// only be called after checkWithdraw returned "".
func applyWithdraw(caller, to address, amount, height int64) {
	rolloverDay(height)
	vaultBalance -= amount
	spentToday += amount
	lastWithdrawHeight = height
	withdrawCount++
	totalWithdrawn += amount
	history = append(history, WithdrawEvent{
		Caller: caller,
		To:     to,
		Amount: amount,
		Height: height,
		Result: "ok",
	})
	if len(history) > MaxHistory {
		history = history[len(history)-MaxHistory:]
	}
}

// itoa64 formats an int64 without importing anything beyond strconv.
// (strconv.Itoa takes int, so this helper keeps the conversions in one
// place, covered by tests.)
func itoa64(v int64) string {
	return strconv.Itoa(int(v))
}

// formatGNOT renders ugnot as GNOT with 6 decimals, e.g. 1500000 -> "1.500000".
func formatGNOT(amt int64) string {
	if amt < 0 {
		return "-" + formatGNOT(-amt)
	}
	whole := amt / UgnotPerGNOT
	frac := amt % UgnotPerGNOT
	fracStr := strconv.Itoa(int(frac))
	for len(fracStr) < 6 {
		fracStr = "0" + fracStr
	}
	return itoa64(whole) + "." + fracStr
}

// ---------------------------------------------------------------------------
// Crossing wrappers (the on-chain entry points).
//
// Guard order on every mutator, per the Gno Security Guide:
//  1. cur.Previous().IsUserCall() — direct wallet calls only. A realm in
//     the middle of a call chain must not be able to spend this vault.
//  2. Caller identity is ALWAYS cur.Previous().Address(), never a
//     transaction parameter.
//  3. Payment functions read the amount from unsafe.OriginSend(); every
//     non-payment function rejects attached coins so funds can't get stuck.
//  4. State is final BEFORE the banker sends coins (checks-effects-
//     interactions), so a re-entrant call sees the updated books.
// ---------------------------------------------------------------------------

// ClaimOwner makes the caller the vault owner. Only the first claim
// succeeds — call it immediately after deploy, from the deployer key.
func ClaimOwner(cur realm) {
	if !cur.Previous().IsUserCall() {
		panic("gnomeguard: only direct wallet calls may claim ownership")
	}
	if reason := claimOwner(cur.Previous().Address()); reason != "" {
		panic("gnomeguard: claim owner rejected: " + reason)
	}
}

// TransferOwner moves ownership to a new address. Owner only.
func TransferOwner(cur realm, newOwner address) {
	if !cur.Previous().IsUserCall() {
		panic("gnomeguard: only direct wallet calls may transfer ownership")
	}
	if reason := transferOwner(cur.Previous().Address(), newOwner); reason != "" {
		panic("gnomeguard: transfer owner rejected: " + reason)
	}
}

// Deposit moves attached ugnot into the vault. Owner only; attach the
// deposit with -send, e.g. -send 5000000ugnot for 5 GNOT.
func Deposit(cur realm) {
	if !cur.Previous().IsUserCall() {
		panic("gnomeguard: only direct wallet calls may deposit")
	}
	sent := unsafe.OriginSend().AmountOf(Denom)
	if reason := depositFor(cur.Previous().Address(), sent); reason != "" {
		panic("gnomeguard: deposit rejected: " + reason)
	}
}

// Withdraw sends amount ugnot from the vault to `to`, if every rule
// passes. Rejections panic with the rule's reason, so a failed
// transaction moves no funds at all. Attach no coins to this call.
func Withdraw(cur realm, to address, amount int64) {
	if !cur.Previous().IsUserCall() {
		panic("gnomeguard: only direct wallet calls may withdraw")
	}
	if unsafe.OriginSend().AmountOf(Denom) != 0 {
		panic("gnomeguard: do not attach coins to Withdraw")
	}
	caller := cur.Previous().Address()
	height := runtime.ChainHeight()
	if reason := checkWithdraw(caller, to, amount, height); reason != "" {
		panic("gnomeguard: withdraw rejected: " + reason)
	}
	// State first, coins second (checks-effects-interactions).
	applyWithdraw(caller, to, amount, height)
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(
		cur.Address(), to, chain.NewCoins(chain.NewCoin(Denom, amount)))
}

// SetMaxPerTx sets the per-transaction cap in ugnot. Owner only.
func SetMaxPerTx(cur realm, v int64) {
	if !cur.Previous().IsUserCall() {
		panic("gnomeguard: only direct wallet calls may change limits")
	}
	if reason := setMaxPerTxRule(cur.Previous().Address(), v); reason != "" {
		panic("gnomeguard: set max per tx rejected: " + reason)
	}
}

// SetDailyLimit sets the daily cap in ugnot. Owner only.
func SetDailyLimit(cur realm, v int64) {
	if !cur.Previous().IsUserCall() {
		panic("gnomeguard: only direct wallet calls may change limits")
	}
	if reason := setDailyLimitRule(cur.Previous().Address(), v); reason != "" {
		panic("gnomeguard: set daily limit rejected: " + reason)
	}
}

// SetCooldownBlocks sets the cooldown between withdrawals, in blocks.
// Owner only. 0 disables the cooldown.
func SetCooldownBlocks(cur realm, v int64) {
	if !cur.Previous().IsUserCall() {
		panic("gnomeguard: only direct wallet calls may change limits")
	}
	if reason := setCooldownRule(cur.Previous().Address(), v); reason != "" {
		panic("gnomeguard: set cooldown rejected: " + reason)
	}
}

// SetPaused flips the kill-switch. Owner only.
func SetPaused(cur realm, p bool) {
	if !cur.Previous().IsUserCall() {
		panic("gnomeguard: only direct wallet calls may pause")
	}
	if reason := setPausedRule(cur.Previous().Address(), p); reason != "" {
		panic("gnomeguard: set paused rejected: " + reason)
	}
}

// SetAllowlistEnabled turns the destination allowlist on or off.
// Owner only.
func SetAllowlistEnabled(cur realm, enabled bool) {
	if !cur.Previous().IsUserCall() {
		panic("gnomeguard: only direct wallet calls may change the allowlist")
	}
	if reason := setAllowlistEnabledRule(cur.Previous().Address(), enabled); reason != "" {
		panic("gnomeguard: set allowlist rejected: " + reason)
	}
}

// AddAllowlist adds one destination address. Owner only.
func AddAllowlist(cur realm, a address) {
	if !cur.Previous().IsUserCall() {
		panic("gnomeguard: only direct wallet calls may change the allowlist")
	}
	if reason := addAllowlistRule(cur.Previous().Address(), a); reason != "" {
		panic("gnomeguard: add allowlist rejected: " + reason)
	}
}

// RemoveAllowlist removes one destination address. Owner only.
func RemoveAllowlist(cur realm, a address) {
	if !cur.Previous().IsUserCall() {
		panic("gnomeguard: only direct wallet calls may change the allowlist")
	}
	if reason := removeAllowlistRule(cur.Previous().Address(), a); reason != "" {
		panic("gnomeguard: remove allowlist rejected: " + reason)
	}
}

// ---------------------------------------------------------------------------
// Read-only views (callable via gnokey query vm/qeval, no transaction).
// ---------------------------------------------------------------------------

// Balance returns the vault balance in ugnot.
func Balance() int64 { return vaultBalance }

// Owner returns the vault owner (empty address before ClaimOwner).
func Owner() address { return owner }

// IsPaused reports the kill-switch state.
func IsPaused() bool { return paused }

// MaxPerTx returns the per-transaction cap in ugnot.
func MaxPerTx() int64 { return maxPerTx }

// DailyLimit returns the daily cap in ugnot.
func DailyLimit() int64 { return dailyLimit }

// CooldownBlocks returns the cooldown between withdrawals, in blocks.
func CooldownBlocks() int64 { return cooldownBlocks }

// SpentToday returns ugnot spent in the current daily window.
func SpentToday() int64 { return spentToday }

// WithdrawCount returns the number of successful withdrawals.
func WithdrawCount() int64 { return withdrawCount }

// TotalDeposited returns lifetime deposits in ugnot.
func TotalDeposited() int64 { return totalDeposited }

// TotalWithdrawn returns lifetime withdrawals in ugnot.
func TotalWithdrawn() int64 { return totalWithdrawn }

// AllowlistEnabled reports whether the destination allowlist is on.
func AllowlistEnabled() bool { return allowlistEnabled }

// Allowlist returns the allowlisted destination addresses.
func Allowlist() []address { return allowlistList }

// IsAllowlisted reports whether addr may receive withdrawals when the
// allowlist is enabled.
func IsAllowlisted(addr address) bool { return allowlist[addr] }

// CheckWithdraw previews a withdrawal: "" means it would pass, otherwise
// the rejection reason. Uses the current block height. It previews from
// the owner's perspective — on-chain, Withdraw additionally requires the
// caller to be the owner, which a read-only query cannot know.
func CheckWithdraw(to address, amount int64) string {
	return checkWithdraw(owner, to, amount, runtime.ChainHeight())
}
