package grants

import (
	"chain/runtime/unsafe"
	"strings"

	"gno.land/p/g1ks9gpljncpz4v04567fj73lmghtu36vahc3wmw/covenant/host"
	"gno.land/p/g1ks9gpljncpz4v04567fj73lmghtu36vahc3wmw/covenant/types"
	"gno.land/r/g1ks9gpljncpz4v04567fj73lmghtu36vahc3wmw/covenant/registry"
)

var administrator = unsafe.PreviousRealm().Address()
var state host.State

func requireAdmin(cur realm) {
	caller := cur.Previous()
	if !cur.IsCurrent() || !caller.IsUserCall() || caller.Address() != administrator {
		panic("AUTH_ADMIN")
	}
}

func AddContributor(cur realm, who address, weight, points int64) {
	requireAdmin(cur)
	state.AddParticipant(types.Participant{Address: who, Weight: weight, MilestonePoints: points})
}

func UpdateContributor(cur realm, who address, weight, points int64) {
	requireAdmin(cur)
	state.UpdateParticipant(types.Participant{Address: who, Weight: weight, MilestonePoints: points})
}

func RemoveContributor(cur realm, who address) {
	requireAdmin(cur)
	state.RemoveParticipant(who)
}

func CreatePolicy(cur realm, absolute, shareBPS int64, requireFull bool) int {
	requireAdmin(cur)
	return state.CreatePolicy(types.Policy{MaxAllocation: absolute, MaxShareBPS: shareBPS, RequireFull: requireFull})
}

func UpdatePolicy(cur realm, id int, absolute, shareBPS int64, requireFull bool) {
	requireAdmin(cur)
	state.UpdatePolicy(id, types.Policy{MaxAllocation: absolute, MaxShareBPS: shareBPS, RequireFull: requireFull})
}

func CreateRound(cur realm, policyID int, budget int64) int {
	requireAdmin(cur)
	return state.CreateRound(policyID, budget)
}

func GetRoundSnapshot(id int) types.RoundSnapshot {
	return state.Snapshot(id)
}

func ApproveStrategy(cur realm, path string) {
	requireAdmin(cur)
	state.Approve(registry.Lookup(path))
}

func RevokeStrategy(cur realm, path string) {
	requireAdmin(cur)
	state.Revoke(path)
}

func SubmitProposal(cur realm, candidate types.Transition) int {
	caller := cur.Previous()
	if !cur.IsCurrent() || !caller.IsCode() {
		panic("AUTH_STRATEGY_REALM")
	}
	return state.Submit(caller.Address(), registry.Lookup(caller.PkgPath()), candidate)
}

func GetProposal(id int) types.Proposal {
	return state.GetProposal(id)
}

func ExecuteProposal(cur realm, roundID, proposalID int) string {
	requireAdmin(cur)
	p := state.GetProposal(proposalID)
	return state.Execute(cur.Previous().Address(), proposalID, roundID, registry.Lookup(p.Strategy.Path))
}

func CancelProposal(cur realm, id int) {
	requireAdmin(cur)
	state.CancelProposal(id)
}

func PruneProposal(cur realm, id int) {
	requireAdmin(cur)
	state.PruneProposal(id)
}

func CloseRound(cur realm, id int) {
	requireAdmin(cur)
	state.CloseRound(id)
}

func ArchiveRound(cur realm, id int) {
	requireAdmin(cur)
	state.ArchiveRound(id)
}

func GetBalance(who address) int64 {
	return state.GetBalance(who)
}

func GetReceipt(id int) types.ExecutionReceipt {
	return state.GetReceipt(id)
}

func Render(path string) string {
	if strategy, ok := strings.CutPrefix(path, "approval/"); ok {
		return state.RenderApproval(strategy, registry.Lookup(strategy))
	}
	return state.Render("Covenant grants", path)
}
