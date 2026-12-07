package ironhearth_v5

import (
	"strconv"
	"strings"

	"gno.land/p/nt/ufmt/v0"
)

var (
	totalDepositedUgnot int64
	totalWithdrawnUgnot int64
	totalClaimableUgnot int64
)

type VaultAuditSnapshot struct {
	TotalDepositedUgnot int64
	TotalWithdrawnUgnot int64
	NetVaultUgnot       int64
	ClaimableUgnot      int64
	ActiveBossPoolUgnot int64
	SavedNpcPoolUgnot   int64
	CursedEscrowUgnot   int64
	TotalAccountedUgnot int64
	DriftUgnot          int64
	Solvent             bool
	GenomeGeneration    int
	GenomeLineageHash   string
	LeaderboardCached   int
	TotalRaiders        int
	RegisteredPlugins   int
	TotalCursedRooms    int
}

func recordDeposit(amount int64) {
	if amount > 0 {
		totalDepositedUgnot += amount
	}
}

func recordWithdrawal(amount int64) {
	if amount > 0 {
		totalWithdrawnUgnot += amount
		totalClaimableUgnot -= amount
	}
}

func ensureRaiderProfile(addr address, defaultCallsign string) *RaiderProfile {
	key := addr.String()
	if rp, ok := raiders.Get(key).(*RaiderProfile); ok && rp != nil {
		return rp
	}
	rp := &RaiderProfile{
		Address:      addr,
		Callsign:     sanitizeCallsign(defaultCallsign),
		ClassID:      ClassVanguard,
		Level:        1,
		HighestTitle: "Tavern Initiate",
	}
	raiders.Set(key, rp)
	syncLeaderboardEntry(rp)
	return rp
}

func creditClaimable(addr address, defaultCallsign string, amount int64) *RaiderProfile {
	rp := ensureRaiderProfile(addr, defaultCallsign)
	if amount > 0 {
		rp.ClaimableUgnot += amount
		totalClaimableUgnot += amount
	}
	raiders.Set(addr.String(), rp)
	syncLeaderboardEntry(rp)
	return rp
}

func computeVaultAudit() VaultAuditSnapshot {
	net := totalDepositedUgnot - totalWithdrawnUgnot
	savedPool := int64(0)
	if hasSavedNpcBoss {
		savedPool = savedNpcBoss.BountyPoolUgnot
	}
	cursedPool := activeCursedPools()
	accounted := totalClaimableUgnot + boss.BountyPoolUgnot + savedPool + cursedPool
	drift := net - accounted
	solvent := drift == 0 && net >= 0 && totalClaimableUgnot >= 0

	cachedLen := 0
	if topBoard != nil {
		cachedLen = topBoard.Len()
	}

	return VaultAuditSnapshot{
		TotalDepositedUgnot: totalDepositedUgnot,
		TotalWithdrawnUgnot: totalWithdrawnUgnot,
		NetVaultUgnot:       net,
		ClaimableUgnot:      totalClaimableUgnot,
		ActiveBossPoolUgnot: boss.BountyPoolUgnot,
		SavedNpcPoolUgnot:   savedPool,
		CursedEscrowUgnot:   cursedPool,
		TotalAccountedUgnot: accounted,
		DriftUgnot:          drift,
		Solvent:             solvent,
		GenomeGeneration:    boss.Genome.Generation,
		GenomeLineageHash:   boss.Genome.LineageHash,
		LeaderboardCached:   cachedLen,
		TotalRaiders:        raiders.Size(),
		RegisteredPlugins:   len(pluginOrder),
		TotalCursedRooms:    len(cursedRoomIDs),
	}
}

func formatVaultAuditJSON() string {
	a := computeVaultAudit()
	var sb strings.Builder
	sb.WriteString("{")
	sb.WriteString(ufmt.Sprintf(`"totalDepositedUgnot":%d,`, a.TotalDepositedUgnot))
	sb.WriteString(ufmt.Sprintf(`"totalWithdrawnUgnot":%d,`, a.TotalWithdrawnUgnot))
	sb.WriteString(ufmt.Sprintf(`"netVaultUgnot":%d,`, a.NetVaultUgnot))
	sb.WriteString(ufmt.Sprintf(`"claimableUgnot":%d,`, a.ClaimableUgnot))
	sb.WriteString(ufmt.Sprintf(`"activeBossPoolUgnot":%d,`, a.ActiveBossPoolUgnot))
	sb.WriteString(ufmt.Sprintf(`"savedNpcPoolUgnot":%d,`, a.SavedNpcPoolUgnot))
	sb.WriteString(ufmt.Sprintf(`"cursedEscrowUgnot":%d,`, a.CursedEscrowUgnot))
	sb.WriteString(ufmt.Sprintf(`"totalAccountedUgnot":%d,`, a.TotalAccountedUgnot))
	sb.WriteString(ufmt.Sprintf(`"driftUgnot":%d,`, a.DriftUgnot))
	sb.WriteString(`"solvent":` + strconv.FormatBool(a.Solvent) + `,`)
	sb.WriteString(ufmt.Sprintf(`"genomeGeneration":%d,`, a.GenomeGeneration))
	sb.WriteString(`"genomeLineageHash":` + jsonEscape(a.GenomeLineageHash) + `,`)
	sb.WriteString(ufmt.Sprintf(`"leaderboardCached":%d,`, a.LeaderboardCached))
	sb.WriteString(ufmt.Sprintf(`"totalRaiders":%d,`, a.TotalRaiders))
	sb.WriteString(ufmt.Sprintf(`"registeredPlugins":%d,`, a.RegisteredPlugins))
	sb.WriteString(ufmt.Sprintf(`"totalCursedRooms":%d`, a.TotalCursedRooms))
	sb.WriteString("}")
	return sb.String()
}

// GetVaultAudit returns the real-time solvency & conservation accounting snapshot.
func GetVaultAudit() VaultAuditSnapshot {
	return computeVaultAudit()
}

// GetVaultAuditJSON returns a JSON snapshot of real-time VaultAudit conservation metrics.
func GetVaultAuditJSON() string {
	return formatVaultAuditJSON()
}
