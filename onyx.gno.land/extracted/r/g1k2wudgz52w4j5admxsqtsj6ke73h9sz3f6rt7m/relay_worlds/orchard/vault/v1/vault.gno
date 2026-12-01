// Package vault is a world's door.
// Bank is a two-step agreement between floors. The partner's confirmation
// seals the run in the Signal Room, so the next floor cannot start.
// OpenVault writes one result to the record, after that seal or after the
// last floor. The first member call on a failed run writes the failure and
// returns, so the record commits.
package vault

import (
	"strconv"
	"strings"

	chainpkg "chain"
	"chain/runtime"

	"gno.land/p/nt/avl/v0"

	"gno.land/p/g1k2wudgz52w4j5admxsqtsj6ke73h9sz3f6rt7m/relay_worlds/page/v1"
	"gno.land/p/g1k2wudgz52w4j5admxsqtsj6ke73h9sz3f6rt7m/relay_worlds/tier/v1"
	"gno.land/r/g1k2wudgz52w4j5admxsqtsj6ke73h9sz3f6rt7m/relay_worlds/orchard/lobby/v1"
	"gno.land/r/g1k2wudgz52w4j5admxsqtsj6ke73h9sz3f6rt7m/relay_worlds/orchard/record/v1"
	floorRoom "gno.land/r/g1k2wudgz52w4j5admxsqtsj6ke73h9sz3f6rt7m/relay_worlds/orchard/hillside/v1" // world:floor
	"gno.land/r/g1k2wudgz52w4j5admxsqtsj6ke73h9sz3f6rt7m/relay_worlds/names/v1"
)

const (
	packagePath = "gno.land/r/g1k2wudgz52w4j5admxsqtsj6ke73h9sz3f6rt7m/relay_worlds/orchard/vault/v1"
	worldName   = "Orchard" // world:name
)

// lobbyPath is the Lobby beside this Vault. The record stores this Vault's results under it.
var lobbyPath = strings.TrimSuffix(packagePath, "vault/v1") + "lobby/v1"

type proposal struct {
	by      address
	atFloor int
}

type keeping struct {
	floors int
	at     int64
}

type closedRun struct {
	outcome string
}

var (
	proposals avl.Tree
	keepingOf avl.Tree
	closed    avl.Tree
)

// Bank proposes a bank, or confirms the partner's proposal.
// outcome is "proposed", "banked", or "ended".
func Bank(cur realm, runID int64) (outcome, reason string) {
	defer func() {
		chainpkg.Emit("RunMove", "runID", strconv.FormatInt(runID, 10), "action", "Bank", "outcome", outcome, "reason", reason)
	}()
	caller := requireUser(cur)
	playerA, playerB, _ := ready(runID)
	if caller != playerA && caller != playerB {
		panic("Only a member of this run can bank.")
	}
	if _, _, yes := floorRoom.Ended(runID); yes {
		return recordEnd(cur, runID)
	}
	if _, yes := loadKept(runID); yes {
		panic("The floors are clear.")
	}
	if _, room := floorRoom.Stage(runID); room == "finale" {
		panic("The floors are clear.")
	}
	cleared, open := between(runID)
	if !open {
		panic("Banking is only possible between floors.")
	}
	if floorRoom.SettleBankDeadline(cross(cur), runID) {
		return recordEnd(cur, runID)
	}
	offer, live := liveProposal(runID, cleared)
	if live && offer.by == caller {
		panic("Your partner must confirm the bank.")
	}
	if !live {
		proposals.Set(key(runID), proposal{by: caller, atFloor: cleared})
		return "proposed", ""
	}
	floorRoom.Seal(cross(cur), runID, offer.atFloor)
	if proposals.Has(key(runID)) {
		proposals.Remove(key(runID))
	}
	keepingOf.Set(key(runID), keeping{floors: offer.atFloor, at: runtime.ChainHeight()})
	return "banked", ""
}

// OpenVault writes the run's one result. Either member may call it
// once the pair has banked or cleared the last floor.
// outcome is "opened" or "ended". A second open of a win returns without writing again.
func OpenVault(cur realm, runID int64) (outcome, reason string) {
	defer func() {
		chainpkg.Emit("RunMove", "runID", strconv.FormatInt(runID, 10), "action", "OpenVault", "outcome", outcome, "reason", reason)
	}()
	caller := requireUser(cur)
	playerA, playerB, tierID := ready(runID)
	if caller != playerA && caller != playerB {
		panic("Only a member of this run can open the Vault.")
	}
	if _, _, yes := floorRoom.Ended(runID); yes {
		return recordEnd(cur, runID)
	}
	if end, yes := loadClosed(runID); yes {
		if end.outcome == "failed" {
			panic("This run has ended.")
		}
		return "opened", ""
	}
	if held, yes := loadKept(runID); yes {
		save(cur, runID, draft(runID, held.floors, held.floors, "banked", "", held.at))
		return "opened", ""
	}
	floors := floorRoom.Floors(tierID)
	if _, room := floorRoom.Stage(runID); room != "finale" || floorRoom.Cleared(runID) != floors {
		panic("Play the floors in order.")
	}
	save(cur, runID, draft(runID, floors, floors, "finished", "", runtime.ChainHeight()))
	return "opened", ""
}

// HasWon reports whether this vault has recorded a finish or a bank.
// An unknown run is false.
func HasWon(runID int64) bool {
	return record.HasWon(lobbyPath, runID)
}

// IsMember reports whether the wallet is a seat on the accepted run.
// An unknown run is false.
func IsMember(runID int64, wallet address) bool {
	playerA, playerB, _, _, accepted, _, exists := lobby.GetRun(runID)
	return exists && accepted && (wallet == playerA || wallet == playerB)
}

// BankOf is the live proposal, or "" when there is none.
// A proposal dies once the next floor has a code miss or a solved code.
func BankOf(runID int64) string {
	_, _, _, _, accepted, isReady, exists := lobby.GetRun(runID)
	if !exists || !accepted || !isReady {
		return ""
	}
	if _, _, yes := floorRoom.Ended(runID); yes {
		return ""
	}
	cleared, open := between(runID)
	if !open {
		return ""
	}
	if floorRoom.BudgetExpired(runID, cleared+1) {
		return ""
	}
	offer, live := liveProposal(runID, cleared)
	if !live {
		return ""
	}
	return `{"floors":` + strconv.Itoa(offer.atFloor) + `,"by":"` + offer.by.String() + `"}`
}

// Kept reports a confirmed bank that is not yet the vault's written result.
func Kept(runID int64) (floors int, at int64, yes bool) {
	held, yes := loadKept(runID)
	if !yes {
		return 0, 0, false
	}
	return held.floors, held.at, true
}

// Render shows how the door works, or one run's door when path is its number.
func Render(path string) string {
	prefix := strings.TrimSuffix(packagePath, "vault/v1")
	hub := prefix + "hub/v1"
	if path == "" {
		return "# " + worldName + " Vault\n\n" +
			"The door at the end of every " + worldName + " run. Either player opens it once the run is over, " +
			"and it writes the run's one result to the " + page.Link("record", page.Web(prefix+"record/v1")) + ". " +
			"Where a world has floors, the two players can also agree here to bank the floors they have cleared and stop.\n\n" +
			"Open a run's door by adding a colon and its number to this page's address, or " + page.Link("follow a run", page.Web(hub)) + ".\n"
	}
	id, err := strconv.ParseInt(path, 10, 64)
	if err != nil || id < 1 || strconv.FormatInt(id, 10) != path {
		return missingRun(prefix)
	}
	_, _, _, _, _, ready, exists := lobby.GetRun(id)
	if !exists {
		return missingRun(prefix)
	}
	out := page.Trail(worldName+" runs", page.Web(hub), "Run "+path, page.At(hub, path), "Vault") +
		"# " + worldName + " Vault · run " + path + "\n\n"
	open := page.Button(page.Help(packagePath, "OpenVault", "runID", path), "Open the vault", "")
	result := page.Button(page.At(prefix+"record/v1", path), "See the result", "outline")
	if end, yes := loadClosed(id); yes {
		if end.outcome == "failed" {
			return out + page.Alert(page.Caution, "This run has ended", "Its failure is written in the record.\n\n"+result)
		}
		return out + page.Alert(page.Success, "Vault open", "The result is written in the record.\n\n"+result)
	}
	if !ready {
		return out + page.Alert(page.Note, "Not started", "This run has not started. "+page.Link("See the invitation", page.At(prefix+"lobby/v1", path))+".")
	}
	if held, yes := loadKept(id); yes {
		return out + page.Alert(page.Success, "Banked "+page.Count(held.floors, "floor"), "Both players agreed at "+page.Block(held.at)+
			". Either player can open the vault to write the result.\n\n"+open)
	}
	if reason, floor, yes := floorRoom.Ended(id); yes {
		return out + page.Alert(page.Caution, "This run ended on floor "+strconv.Itoa(floor),
			page.Failure(reason)+" Either player can open the vault to write the failure to the record.\n\n"+open)
	}
	if _, room := floorRoom.Stage(id); room == "finale" {
		return out + page.Alert(page.Success, "Ready to open", "The run is over. Either player can open the vault to write the result.\n\n"+open)
	}
	if cleared, between := between(id); between {
		bank := page.Help(packagePath, "Bank", "runID", path)
		if offer, live := liveProposal(id, cleared); live && BankOf(id) != "" {
			return out + page.Alert(page.Warning, "A bank of "+page.Count(offer.atFloor, "floor")+" is proposed",
				who(offer.by)+" proposed it. The other player confirms with the same call, or plays on to cancel it.\n\n"+
					page.Button(bank, "Confirm the bank", ""))
		}
		return out + page.Alert(page.Tip, "Between floors", page.Count(cleared, "floor")+" cleared. Either player can propose to bank them and stop here. "+
			"The other player has to confirm.\n\n"+page.Buttons(page.Button(bank, "Propose a bank", "outline"), page.Button(page.At(hub, path), "Play on", "outline")))
	}
	return out + page.Alert(page.Info, "In play", "The vault opens when the run is over. "+page.Link("See where the run is", page.At(hub, path))+".")
}

func missingRun(prefix string) string {
	return "# Run not found\n\n" + page.Alert(page.Caution, "Run does not exist.", "Use a run number from the "+page.Link("Lobby", page.Web(prefix+"lobby/v1"))+".")
}

func recordEnd(cur realm, runID int64) (string, string) {
	if end, yes := loadClosed(runID); yes {
		if end.outcome == "failed" {
			panic("This run has ended.")
		}
		panic("The floors are clear.")
	}
	why, floor, yes := floorRoom.Ended(runID)
	if !yes {
		panic("This run has not ended.")
	}
	save(cur, runID, draft(runID, 0, floor, "failed", why, runtime.ChainHeight()))
	return "ended", "This run has ended."
}

func save(cur realm, runID int64, draft record.ResultDraft) {
	record.WriteResult(cross(cur), runID, draft)
	closed.Set(key(runID), closedRun{outcome: draft.Outcome})
}

func draft(runID int64, banked, reached int, outcome, failed string, endedAt int64) record.ResultDraft {
	playerA, playerB, tierID, split, _, _, exists := lobby.GetRun(runID)
	if !exists {
		panic("Run does not exist.")
	}
	_, acceptedAt, ok := lobby.Heights(runID)
	if !ok || acceptedAt < 1 {
		panic("This run is not ready.")
	}
	misses, hints, hintSum := totals(runID, tierID)
	winner, how := floorRoom.Winner(runID)
	return record.MakeDraft(
		playerA, playerB, tierID, split, banked, reached, outcome, failed,
		acceptedAt, endedAt, misses, hints, hintSum,
		floorRoom.Floors(tierID), floorRoom.Points(runID), winner, how,
	)
}

func totals(runID int64, tierID string) (misses, hints, hintSum int) {
	for floor := 1; floor <= floorRoom.Floors(tierID); floor++ {
		missCode, missSequence, hintCode, hintSequence := floorRoom.Tally(runID, floor)
		misses += missCode + missSequence
		hints += hintCode + hintSequence
		hintSum += tier.HintSum(tierID, hintCode) + tier.HintSum(tierID, hintSequence)
	}
	return
}

func between(runID int64) (int, bool) {
	return floorRoom.BankOpen(runID)
}

func untouched(runID int64, floor int) bool {
	return floorRoom.Untouched(runID, floor)
}

func liveProposal(runID int64, cleared int) (proposal, bool) {
	offer, ok := loadProposal(runID)
	if !ok || offer.atFloor != cleared || !untouched(runID, offer.atFloor+1) {
		return proposal{}, false
	}
	return offer, true
}

func ready(runID int64) (playerA, playerB address, tierID string) {
	var split, accepted, isReady, exists bool
	playerA, playerB, tierID, split, accepted, isReady, exists = lobby.GetRun(runID)
	if !exists {
		panic("Run does not exist.")
	}
	if !isReady {
		panic("This run is not ready.")
	}
	_ = split
	_ = accepted
	return playerA, playerB, tierID
}

func requireUser(cur realm) address {
	if !cur.IsCurrent() || !cur.Previous().IsUserCall() {
		panic("Connect a wallet and call the Vault directly.")
	}
	return cur.Previous().Address()
}

func loadProposal(runID int64) (proposal, bool) {
	offer, ok := proposals.Get(key(runID)).(proposal)
	return offer, ok
}

func loadKept(runID int64) (keeping, bool) {
	held, ok := keepingOf.Get(key(runID)).(keeping)
	return held, ok
}

func loadClosed(runID int64) (closedRun, bool) {
	end, ok := closed.Get(key(runID)).(closedRun)
	return end, ok
}

func key(runID int64) string {
	return strconv.FormatInt(runID, 10)
}

// who is a player as gnoweb shows them: their name from the names realm, or the short address
// while the wallet has none yet.
func who(a address) string { return page.Player(names.NameOf(a), a) }
