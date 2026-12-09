package parcel_v3

import (
	"chain"
	"chain/banker"
	"errors"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g13zyef4knrrde502s97ef58nu2vutun4d4pm3dm/schedule"
)

const (
	StatusActive    = "ACTIVE"
	StatusCompleted = "COMPLETED"
	StatusClosed    = "CLOSED"
)

var (
	ErrVaultNotFound  = errors.New("vault not found")
	ErrUnauthorized   = errors.New("caller is not authorized for this vault")
	ErrVaultClosed    = errors.New("vault is already closed")
	ErrVaultInactive  = errors.New("vault is not active")
	ErrEmptyName      = errors.New("vault name cannot be empty")
	ErrNameTooLong    = errors.New("vault name exceeds 48 characters")
	ErrSliceNotDue    = errors.New("scheduled interval has not elapsed for third-party trigger")
	ErrInvalidDeposit = errors.New("deposit must be greater than 0 ugnot")
)

type Vault struct {
	ID           uint64
	Owner        address
	Name         string
	Plan         *schedule.Plan
	AutoCompound bool
	Status       string
	CreatedAt    int64
	ClosedAt     int64
}

type LedgerEvent struct {
	ID          uint64
	VaultID     uint64
	Actor       address
	Action      string
	AmountUgnot int64
	SettledOut  int64
	Timestamp   int64
}

var (
	vaults           []*Vault
	ownerIndex       map[address][]uint64
	events           []*LedgerEvent
	oraclePriceMicro int64 = 1_840_000
)

func init() {
	ownerIndex = make(map[address][]uint64)
}

func CreateVault(cur realm, name string, totalSlices uint64, intervalSec int64, autoCompound bool) uint64 {
	trimmed := strings.TrimSpace(name)
	if trimmed == "" {
		panic(ErrEmptyName)
	}
	if len(trimmed) > 48 {
		panic(ErrNameTooLong)
	}

	caller := cur.Previous().Address()
	sent := banker.OriginSend()
	depositUgnot := sent.AmountOf("ugnot")
	if depositUgnot <= 0 {
		panic(ErrInvalidDeposit)
	}

	now := time.Now().Unix()
	plan, err := schedule.NewPlan(depositUgnot, totalSlices, intervalSec, now)
	if err != nil {
		panic(err)
	}

	vaultID := uint64(len(vaults) + 1)

	v := &Vault{
		ID:           vaultID,
		Owner:        caller,
		Name:         trimmed,
		Plan:         plan,
		AutoCompound: autoCompound,
		Status:       StatusActive,
		CreatedAt:    now,
	}

	vaults = append(vaults, v)
	ownerIndex[caller] = append(ownerIndex[caller], vaultID)

	appendEvent(vaultID, caller, "VAULT_CREATED", depositUgnot, 0, now)
	return vaultID
}

func ExecuteSlice(cur realm, vaultID uint64) int64 {
	v := mustGetVault(vaultID)
	if v.Status != StatusActive {
		panic(ErrVaultInactive)
	}

	caller := cur.Previous().Address()
	now := time.Now().Unix()

	if caller != v.Owner && now < v.Plan.NextDueAt() {
		panic(ErrSliceNotDue)
	}

	sliceUgnot, settledOut, err := v.Plan.RecordExecution(oraclePriceMicro, now)
	if err != nil {
		panic(err)
	}

	if v.Plan.IsComplete() {
		v.Status = StatusCompleted
	}

	appendEvent(vaultID, caller, "SLICE_EXECUTED", sliceUgnot, settledOut, now)
	return sliceUgnot
}

func WithdrawVault(cur realm, vaultID uint64) int64 {
	v := mustGetVault(vaultID)
	if v.Status == StatusClosed {
		panic(ErrVaultClosed)
	}

	caller := cur.Previous().Address()
	if caller != v.Owner {
		panic(ErrUnauthorized)
	}

	refundUgnot := v.Plan.TotalAmount
	now := time.Now().Unix()

	v.Status = StatusClosed
	v.ClosedAt = now

	if refundUgnot > 0 {
		realmBanker := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		realmAddr := cur.Address()
		coins := chain.NewCoins(chain.NewCoin("ugnot", refundUgnot))
		realmBanker.SendCoins(realmAddr, caller, coins)
	}

	appendEvent(vaultID, caller, "VAULT_CLOSED", refundUgnot, v.Plan.TotalSettledOut, now)
	return refundUgnot
}

func SetReferencePrice(cur realm, newPriceMicro int64) {
	if newPriceMicro <= 0 {
		panic(schedule.ErrInvalidPrice)
	}
	oraclePriceMicro = newPriceMicro
}

func GetVaultCount() uint64 {
	return uint64(len(vaults))
}

func GetVaultSummary(vaultID uint64) string {
	v := mustGetVault(vaultID)
	return strconv.FormatUint(v.ID, 10) + "|" +
		v.Owner.String() + "|" +
		v.Name + "|" +
		v.Status + "|" +
		strconv.FormatInt(v.Plan.TotalAmount, 10) + "|" +
		strconv.FormatUint(v.Plan.ExecutedSlices, 10) + "/" +
		strconv.FormatUint(v.Plan.TotalSlices, 10)
}

func Render(path string) string {
	var totalEscrowed int64
	var activeCount int
	for _, v := range vaults {
		if v.Status != StatusClosed {
			totalEscrowed += v.Plan.TotalAmount
		}
		if v.Status == StatusActive {
			activeCount++
		}
	}

	out := "# Parcel · Automated Tranche Protocol\n\n"
	out += "Non-custodial GNOT savings and automated tranche execution on Gno.land.\n\n"
	out += "- **Total Vaults Created:** " + strconv.Itoa(len(vaults)) + "\n"
	out += "- **Active Vaults:** " + strconv.Itoa(activeCount) + "\n"
	out += "- **Total Escrowed:** " + formatGnot(totalEscrowed) + " GNOT\n"
	out += "- **Reference Rate:** $" + formatMicroUSD(oraclePriceMicro) + " / GNOT\n\n"

	out += "## Active & Recent Vaults\n\n"
	if len(vaults) == 0 {
		out += "_No vaults deployed yet. Call `CreateVault` via Adena Wallet to open the first vault._\n\n"
	} else {
		out += "| ID | Vault Name | Owner | Deposit | Progress | Status |\n"
		out += "| :--- | :--- | :--- | :--- | :--- | :--- |\n"
		for i := len(vaults) - 1; i >= 0; i-- {
			v := vaults[i]
			out += "| #" + strconv.FormatUint(v.ID, 10) +
				" | " + v.Name +
				" | `" + shortAddr(v.Owner.String()) + "`" +
				" | " + formatGnot(v.Plan.TotalAmount) + " GNOT" +
				" | " + v.Plan.Summary() +
				" | **" + v.Status + "** |\n"
		}
		out += "\n"
	}

	out += "## On-Chain Audit Ledger\n\n"
	if len(events) == 0 {
		out += "_No ledger events recorded._\n"
	} else {
		out += "| Event | Vault | Action | Amount | Actor |\n"
		out += "| :--- | :--- | :--- | :--- | :--- |\n"
		limit := 0
		for i := len(events) - 1; i >= 0 && limit < 15; i-- {
			e := events[i]
			out += "| #" + strconv.FormatUint(e.ID, 10) +
				" | #" + strconv.FormatUint(e.VaultID, 10) +
				" | `" + e.Action + "`" +
				" | " + formatGnot(e.AmountUgnot) + " GNOT" +
				" | `" + shortAddr(e.Actor.String()) + "` |\n"
			limit++
		}
	}

	return out
}

func mustGetVault(vaultID uint64) *Vault {
	if vaultID == 0 || vaultID > uint64(len(vaults)) {
		panic(ErrVaultNotFound)
	}
	return vaults[vaultID-1]
}

func appendEvent(vaultID uint64, actor address, action string, amount int64, settled int64, ts int64) {
	events = append(events, &LedgerEvent{
		ID:          uint64(len(events) + 1),
		VaultID:     vaultID,
		Actor:       actor,
		Action:      action,
		AmountUgnot: amount,
		SettledOut:  settled,
		Timestamp:   ts,
	})
}

func shortAddr(addr string) string {
	if len(addr) <= 12 {
		return addr
	}
	return addr[:6] + "..." + addr[len(addr)-4:]
}

func formatGnot(ugnot int64) string {
	whole := ugnot / 1_000_000
	frac := (ugnot % 1_000_000) / 10_000
	fracStr := strconv.FormatInt(frac, 10)
	if frac < 10 {
		fracStr = "0" + fracStr
	}
	return strconv.FormatInt(whole, 10) + "." + fracStr
}

func formatMicroUSD(micro int64) string {
	whole := micro / 1_000_000
	frac := (micro % 1_000_000) / 10_000
	fracStr := strconv.FormatInt(frac, 10)
	if frac < 10 {
		fracStr = "0" + fracStr
	}
	return strconv.FormatInt(whole, 10) + "." + fracStr
}