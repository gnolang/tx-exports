package dao_station_v2

import (
	"strconv"
	"strings"

	"gno.land/p/g1stjpk272rj9nfsca8q7yzeesp7nfv0ysz08mne/dao"
	guard "gno.land/p/g1stjpk272rj9nfsca8q7yzeesp7nfv0ysz08mne/guard_v2"
	"gno.land/p/nt/ufmt/v0"
)

type SoulboundVoterGate struct {
	Allowlist     *dao.AllowlistVoterGate
	CredType      string
	Jurisdiction  string
	DefaultWeight uint64
	Checker       func(caller address, credType, jurisdiction string) bool
}

func (g *SoulboundVoterGate) VotingWeight(caller address, prop *dao.Proposal) uint64 {
	if g.CredType != "" {
		if g.Checker == nil || !g.Checker(caller, g.CredType, g.Jurisdiction) {
			return 0
		}
		if w := g.Allowlist.VotingWeight(caller, prop); w > 0 {
			return w
		}
		if g.DefaultWeight > 0 {
			return g.DefaultWeight
		}
		return 1
	}
	return g.Allowlist.VotingWeight(caller, prop)
}

type guardedExecutor struct{}

func (guardedExecutor) Execute(p *dao.Proposal) string {
	switch p.ActionType {
	case "TREASURY_SPEND", "FUND_VAULT":
		amt, err := strconv.ParseInt(strings.TrimSpace(p.ActionPayload), 10, 64)
		if err != nil {
			panic("invalid integer spend amount in action_payload")
		}
		firewall.CheckAndRecord(amt)
		return ufmt.Sprintf("approved_spend:%d", amt)
	default:
		return "signaled"
	}
}

var (
	admin    address
	gate     *SoulboundVoterGate
	firewall *guard.Firewall
	station  *dao.Station
)

func init(cur realm) {
	admin = cur.Previous().Address()
	allow := dao.NewAllowlistVoterGate()
	allow.SetMember(admin, 1)

	gate = &SoulboundVoterGate{
		Allowlist:     allow,
		DefaultWeight: 1,
	}

	firewall = guard.NewFirewall(guard.Limits{
		MaxSinglePayout:  5_000_000,
		WindowSpendLimit: 20_000_000,
		WindowBlocks:     17280,
		CooldownBlocks:   0,
	})

	station = dao.NewStation(dao.Config{
		Name:               "iDOX DAO Station",
		VotingPeriodBlocks: 100,
		TimelockBlocks:     10,
		Quorum:             1,
		PassThresholdBps:   5000,
	}, gate, guardedExecutor{})
}

func requireAdmin(cur realm) {
	if cur.Previous().Address() != admin {
		panic("unauthorized: admin only")
	}
}

func SetMember(cur realm, member address, weight uint64) {
	requireAdmin(cur)
	gate.Allowlist.SetMember(member, weight)
}

func SetSoulboundGate(cur realm, credType, jurisdiction string, defaultWeight uint64) {
	requireAdmin(cur)
	gate.CredType = credType
	gate.Jurisdiction = jurisdiction
	gate.DefaultWeight = defaultWeight
}

func SetPaused(cur realm, paused bool) {
	requireAdmin(cur)
	firewall.SetPaused(paused)
}

func SetGuardian(cur realm, guardian address) {
	requireAdmin(cur)
	firewall.SetGuardian(guardian)
}

var pendingAdmin address

func ProposeAdmin(cur realm, candidate address) {
	requireAdmin(cur)
	if candidate == "" {
		panic("candidate admin required")
	}
	pendingAdmin = candidate
}

func CancelAdminTransfer(cur realm) {
	requireAdmin(cur)
	pendingAdmin = ""
}

func AcceptAdmin(cur realm) {
	caller := cur.Previous().Address()
	if pendingAdmin == "" || caller != pendingAdmin {
		panic("unauthorized: caller is not pending admin")
	}
	admin = pendingAdmin
	pendingAdmin = ""
}

func Admin() address        { return admin }
func PendingAdmin() address { return pendingAdmin }

func TriggerEmergencyPause(cur realm, durationBlocks int64) int64 {
	caller := cur.Previous().Address()
	return firewall.TriggerEmergencyPause(caller, durationBlocks)
}

func UpdateGuardLimits(cur realm, maxSingle, windowLimit, windowBlocks, cooldownBlocks int64) {
	requireAdmin(cur)
	firewall.UpdateLimits(guard.Limits{
		MaxSinglePayout:  maxSingle,
		WindowSpendLimit: windowLimit,
		WindowBlocks:     windowBlocks,
		CooldownBlocks:   cooldownBlocks,
	})
}

func CreateProposal(cur realm, title, descriptionCID, actionType, actionPayload, roomRef string) uint64 {
	caller := cur.Previous().Address()
	return station.CreateProposal(caller, title, descriptionCID, actionType, actionPayload, roomRef)
}

func Vote(cur realm, propID uint64, choice uint8) {
	caller := cur.Previous().Address()
	station.Vote(caller, propID, dao.VoteChoice(choice))
}

func Finalize(cur realm, propID uint64) string {
	st := station.Finalize(propID)
	return dao.StatusLabel(st)
}

func Execute(cur realm, propID uint64) string {
	caller := cur.Previous().Address()
	return station.Execute(caller, propID)
}

func Render(path string) string {
	if path == "json/guard" {
		return firewall.RenderJSON()
	}
	if path == "json/admin" {
		return ufmt.Sprintf(`{"admin":%q,"pending_admin":%q,"guardian":%q}`, admin.String(), pendingAdmin.String(), firewall.GuardianAddr.String())
	}
	if path == "json/daos" {
		return RenderDAOsJSON()
	}
	if strings.HasPrefix(path, "json/dao/") {
		return RenderDAOJSON(strings.TrimPrefix(path, "json/dao/"))
	}
	if path == "json/gate" {
		return ufmt.Sprintf(
			`{"cred_type":%q,"jurisdiction":%q,"default_weight":%d}`,
			gate.CredType, gate.Jurisdiction, gate.DefaultWeight,
		)
	}
	if path == "" {
		gateInfo := "Allowlist"
		if gate.CredType != "" {
			gateInfo = ufmt.Sprintf("Soulbound (`%s` / `%s`)", gate.CredType, gate.Jurisdiction)
		}
		return station.Render("") +
			"\n## Voter Gate\n\n- Mode: " + gateInfo + "\n" +
			"\n## Treasury Firewall\n\n```json\n" + firewall.RenderJSON() + "\n```\n"
	}
	return station.Render(path)
}
