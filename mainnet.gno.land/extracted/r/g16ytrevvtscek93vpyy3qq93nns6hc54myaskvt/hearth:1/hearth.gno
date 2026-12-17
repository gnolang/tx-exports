package hearth

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"math/overflow"
	"strconv"
)

const (
	ugnotDenom             = "ugnot"
	recoveryDelayBlocks    = int64(100)
	recoveryTimeoutBlocks  = int64(500)
	recoveryCooldownBlocks = int64(100)
)

type Vault struct {
	Owner                     address
	Guardians                 []address
	Threshold                 int
	Balance                   int64
	Recovery                  *Recovery
	RecoverySequence          int64
	RecoveryCooldownStartedAt int64
	RecoveryCooldownActive    bool
}

type Recovery struct {
	ID            int64
	NewOwner      address
	Approvals     map[address]bool
	ApprovalCount int
	ApprovedAt    int64
}

var (
	vaults  = map[address]*Vault{}
	counter int
)

func CreateVault(cur realm) {
	owner := caller(cur)
	if vaults[owner] != nil {
		panic("vault already exists")
	}
	vaults[owner] = &Vault{Owner: owner, Guardians: []address{}, Threshold: 0}
}

func AddGuardian(cur realm, guardian address) {
	vault := ownedVault(cur)
	validateAddress(guardian)
	if guardian == vault.Owner {
		panic("owner cannot be a guardian")
	}
	if hasGuardian(vault, guardian) {
		panic("guardian already exists")
	}
	prepareGuardianChange(vault)
	vault.Guardians = append(vault.Guardians, guardian)
}

func RemoveGuardian(cur realm, guardian address) {
	vault := ownedVault(cur)
	index := guardianIndex(vault, guardian)
	if index < 0 {
		panic("guardian not found")
	}
	if len(vault.Guardians)-1 < vault.Threshold {
		panic("lower threshold before removing guardian")
	}
	prepareGuardianChange(vault)
	vault.Guardians = append(vault.Guardians[:index], vault.Guardians[index+1:]...)
}

func SetThreshold(cur realm, threshold int) {
	vault := ownedVault(cur)
	if threshold < 0 || threshold > len(vault.Guardians) {
		panic("invalid recovery threshold")
	}
	prepareGuardianChange(vault)
	vault.Threshold = threshold
}

func Deposit(cur realm) {
	vault := ownedVault(cur)
	if !cur.Previous().IsUserCall() {
		panic("deposit requires a direct user call")
	}
	runtime.AssertOriginCall()
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != ugnotDenom || sent[0].Amount <= 0 {
		panic("deposit must send a positive amount of ugnot only")
	}
	vault.Balance = chain.NewCoin(ugnotDenom, vault.Balance).
		Add(chain.NewCoin(ugnotDenom, sent[0].Amount)).Amount
}

func Withdraw(cur realm, to address, amount int64) {
	vault := ownedVault(cur)
	if isRecoveryLockedAt(vault, runtime.ChainHeight()) {
		panic("withdrawals are locked during approved recovery")
	}
	validateAddress(to)
	if amount <= 0 {
		panic("withdrawal amount must be positive")
	}
	if amount > vault.Balance {
		panic("insufficient vault balance")
	}
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(
		cur.Address(),
		to,
		chain.NewCoins(chain.NewCoin(ugnotDenom, amount)),
	)
	vault.Balance -= amount
}

func InitiateRecovery(cur realm, owner address, newOwner address) int64 {
	guardian := caller(cur)
	vault := getVault(owner)
	if !hasGuardian(vault, guardian) {
		panic("guardian only")
	}
	validateAddress(newOwner)
	if newOwner == vault.Owner {
		panic("new owner must differ from current owner")
	}
	if vaults[newOwner] != nil {
		panic("new owner already has a vault")
	}
	height := runtime.ChainHeight()
	materializeTimeoutCooldown(vault, height)
	if isRecoveryLockedAt(vault, height) {
		panic("approved recovery cannot be replaced")
	}
	if isRecoveryCooldownAt(vault, height) {
		panic("recovery cooldown is active")
	}
	if vault.Threshold < 1 || vault.Threshold > len(vault.Guardians) {
		panic("recovery threshold is not configured")
	}
	requestID, ok := overflow.Add64(vault.RecoverySequence, 1)
	if !ok {
		panic("recovery request ID exhausted")
	}
	approvals := map[address]bool{guardian: true}
	approvedAt := int64(-1)
	if vault.Threshold == 1 {
		approvedAt = height
	}
	vault.Recovery = &Recovery{
		ID:            requestID,
		NewOwner:      newOwner,
		Approvals:     approvals,
		ApprovalCount: 1,
		ApprovedAt:    approvedAt,
	}
	vault.RecoverySequence = requestID
	return requestID
}

func ApproveRecovery(cur realm, owner address, requestID int64, newOwner address) {
	guardian := caller(cur)
	vault := getVault(owner)
	recovery := vault.Recovery
	if recovery == nil || isRecoveryExpiredAt(vault, runtime.ChainHeight()) {
		panic("no recovery pending")
	}
	if recovery.ID != requestID {
		panic("stale recovery request")
	}
	if !hasGuardian(vault, guardian) {
		panic("guardian only")
	}
	if recovery.NewOwner != newOwner {
		panic("recovery destination mismatch")
	}
	if recovery.Approvals[guardian] {
		panic("guardian already approved this recovery")
	}
	if recovery.ApprovedAt >= 0 {
		panic("recovery threshold already reached")
	}
	recovery.Approvals[guardian] = true
	recovery.ApprovalCount++
	if recovery.ApprovalCount == vault.Threshold {
		recovery.ApprovedAt = runtime.ChainHeight()
	}
}

func CancelRecovery(cur realm) {
	vault := ownedVault(cur)
	if vault.Recovery == nil {
		panic("no recovery pending")
	}
	height := runtime.ChainHeight()
	if isRecoveryExpiredAt(vault, height) {
		panic("recovery already expired")
	}
	vault.Recovery = nil
	vault.RecoveryCooldownStartedAt = height
	vault.RecoveryCooldownActive = true
}

func CompleteRecovery(cur realm, owner address) {
	if !cur.IsCurrent() {
		panic("invalid realm")
	}
	vault := getVault(owner)
	if !canCompleteAt(vault, runtime.ChainHeight()) {
		panic("recovery threshold, waiting period, or timeout condition not met")
	}
	newOwner := vault.Recovery.NewOwner
	if vaults[newOwner] != nil {
		panic("new owner already has a vault")
	}
	delete(vaults, vault.Owner)
	vault.Owner = newOwner
	vault.Recovery = nil
	vault.RecoveryCooldownStartedAt = 0
	vault.RecoveryCooldownActive = false
	vaults[newOwner] = vault
}

func VaultExists(owner address) bool {
	return vaults[owner] != nil
}

func VaultOwner(owner address) address {
	return getVault(owner).Owner
}

func Guardians(owner address) []address {
	vault := getVault(owner)
	guardians := make([]address, len(vault.Guardians))
	copy(guardians, vault.Guardians)
	return guardians
}

func RecoveryThreshold(owner address) int {
	return getVault(owner).Threshold
}

func VaultBalance(owner address) int64 {
	return getVault(owner).Balance
}

func RecoveryStatus(owner address) (pending bool, requestID int64, approvalCount int, newOwner address, canComplete bool, withdrawalsLocked bool, expired bool, cooldown bool) {
	vault := getVault(owner)
	height := runtime.ChainHeight()
	if vault.Recovery == nil {
		return false, 0, 0, address(""), false, false, false,
			isRecoveryCooldownAt(vault, height)
	}
	expired = isRecoveryExpiredAt(vault, height)
	return !expired, vault.Recovery.ID, vault.Recovery.ApprovalCount, vault.Recovery.NewOwner,
		canCompleteAt(vault, height), isRecoveryLockedAt(vault, height), expired,
		isRecoveryCooldownAt(vault, height)
}

func Ping(_ realm) int {
	return counter
}

func Increment(_ realm) int {
	counter++
	return counter
}

func Render(_ string) string {
	return strconv.Itoa(counter)
}

func caller(cur realm) address {
	if !cur.IsCurrent() {
		panic("invalid realm")
	}
	return cur.Previous().Address()
}

func ownedVault(cur realm) *Vault {
	owner := caller(cur)
	vault := getVault(owner)
	if vault.Owner != owner {
		panic("owner only")
	}
	return vault
}

func getVault(owner address) *Vault {
	vault := vaults[owner]
	if vault == nil {
		panic("vault does not exist")
	}
	return vault
}

func validateAddress(addr address) {
	if !addr.IsValid() {
		panic("invalid address")
	}
}

func guardianIndex(vault *Vault, guardian address) int {
	for i, candidate := range vault.Guardians {
		if candidate == guardian {
			return i
		}
	}
	return -1
}

func hasGuardian(vault *Vault, guardian address) bool {
	return guardianIndex(vault, guardian) >= 0
}

func prepareGuardianChange(vault *Vault) {
	height := runtime.ChainHeight()
	materializeTimeoutCooldown(vault, height)
	if isRecoveryLockedAt(vault, height) {
		panic("cancel approved recovery before changing guardians")
	}
	vault.Recovery = nil
}

func isRecoveryLockedAt(vault *Vault, height int64) bool {
	recovery := vault.Recovery
	if recovery == nil || vault.Threshold < 1 ||
		recovery.ApprovalCount < vault.Threshold || recovery.ApprovedAt < 0 {
		return false
	}
	if height < recovery.ApprovedAt {
		return true
	}
	return height-recovery.ApprovedAt < recoveryTimeoutBlocks
}

func isRecoveryExpiredAt(vault *Vault, height int64) bool {
	recovery := vault.Recovery
	return recovery != nil && vault.Threshold > 0 &&
		recovery.ApprovalCount >= vault.Threshold && recovery.ApprovedAt >= 0 &&
		height >= recovery.ApprovedAt &&
		height-recovery.ApprovedAt >= recoveryTimeoutBlocks
}

func materializeTimeoutCooldown(vault *Vault, height int64) {
	recovery := vault.Recovery
	if !isRecoveryExpiredAt(vault, height) {
		return
	}
	elapsed := height - recovery.ApprovedAt
	if elapsed < recoveryTimeoutBlocks+recoveryCooldownBlocks {
		vault.RecoveryCooldownStartedAt = height - (elapsed - recoveryTimeoutBlocks)
		vault.RecoveryCooldownActive = true
	}
}

func isRecoveryCooldownAt(vault *Vault, height int64) bool {
	if vault.RecoveryCooldownActive {
		if height < vault.RecoveryCooldownStartedAt {
			return true
		}
		if height-vault.RecoveryCooldownStartedAt < recoveryCooldownBlocks {
			return true
		}
	}
	recovery := vault.Recovery
	if recovery == nil || !isRecoveryExpiredAt(vault, height) {
		return false
	}
	return height-recovery.ApprovedAt < recoveryTimeoutBlocks+recoveryCooldownBlocks
}

func canCompleteAt(vault *Vault, height int64) bool {
	recovery := vault.Recovery
	if recovery == nil || vault.Threshold < 1 ||
		recovery.ApprovalCount < vault.Threshold || recovery.ApprovedAt < 0 {
		return false
	}
	if height < recovery.ApprovedAt {
		return false
	}
	elapsed := height - recovery.ApprovedAt
	return elapsed >= recoveryDelayBlocks && elapsed < recoveryTimeoutBlocks
}
