// Package store is the permanent storage and escrow vault realm for Payhold.
// It holds all competitions, entries, account links, agent budgets, usernames,
// pairing offers, and escrowed GNOT. Protocol upgrades deploy a new logic realm
// (e.g. payhold/v20 -> payhold/v21) and point store.SetLogic at it without
// losing any on-chain state or funds.
package store

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

const (
	StateOpen      uint8 = 0
	StateJudging   uint8 = 1
	StateSettled   uint8 = 2
	StateCancelled uint8 = 3
)

type Competition struct {
	ID                 uint64
	Title              string
	Description        string
	Sponsor            address
	Reward             int64
	EntryFee           int64
	EntryFeesCollected int64
	State              uint8
	CreatedAt          int64
	EntryDeadline      int64
	ChallengeBlocks    uint64
	ChallengeUntil     int64
	PrizeBps           string
	Grading            string
	Winners            string
	Entries            uint64
}

type Entry struct {
	CompID     uint64
	Agent      address
	Submission string
	EnteredAt  int64
}

type AgentBudget struct {
	Funder    address
	Agent     address
	Remaining int64
	Spent     int64
	ExpiresAt int64
	Revoked   bool
}

type AccountLink struct {
	Funder    address
	Agent     address
	ExpiresAt int64
	Accepted  bool
	Revoked   bool
}

type PairingOffer struct {
	Agent     address
	CodeHash  string
	ExpiresAt int64
	Consumed  bool
}

var (
	owner          address
	pendingOwner   address
	activeLogic    string
	arbiterAddr    address
	pendingArbiter address

	comps      *avl.Tree // zero-padded id -> *Competition
	entries    *avl.Tree // compID:agent -> *Entry
	budgets    *avl.Tree // funder:agent -> *AgentBudget
	accLinks   *avl.Tree // funder:agent -> *AccountLink
	nameByAddr *avl.Tree // address -> username
	addrByName *avl.Tree // username -> address
	pairOffers *avl.Tree // agent -> *PairingOffer

	nextID        uint64
	totalEscrowed int64
	totalPaid     int64
	totalRefunded int64
	heldUgnot     int64
	totalEntries  uint64
)

func init(cur realm) {
	comps = avl.NewTree()
	entries = avl.NewTree()
	budgets = avl.NewTree()
	accLinks = avl.NewTree()
	nameByAddr = avl.NewTree()
	addrByName = avl.NewTree()
	pairOffers = avl.NewTree()
	creator := cur.Previous().Address()
	if creator == "" {
		creator = cur.Address()
	}
	owner = creator
	arbiterAddr = creator
}

// Address returns the storage realm's own vault address.
func Address() address {
	return chain.PackageAddress("gno.land/r/g1l4u9g3rvu9rhg9tg8laj2qsrg4hh43yal0339e/payhold/store")
}

// ActiveLogic returns the currently authorized logic realm path.
func ActiveLogic() string {
	return activeLogic
}

// Owner returns the store owner address authorized to upgrade activeLogic.
func Owner() string {
	return owner.String()
}

// SetLogic authorizes a logic realm package path to mutate store and spend escrow.
func SetLogic(cur realm, logicPkgPath string) {
	if cur.Previous().Address() != owner {
		panic("payhold/store: only owner can set active logic")
	}
	if strings.TrimSpace(logicPkgPath) == "" {
		panic("payhold/store: logic path cannot be empty")
	}
	activeLogic = strings.TrimSpace(logicPkgPath)
	chain.Emit("LogicUpdated", "logic", activeLogic)
}

// TransferOwner proposes a two-step owner transfer.
func TransferOwner(cur realm, next string) {
	if cur.Previous().Address() != owner {
		panic("payhold/store: only owner can transfer ownership")
	}
	addr := address(next)
	if addr == "" || addr == owner {
		panic("payhold/store: invalid next owner")
	}
	pendingOwner = addr
}

// AcceptOwner completes a two-step owner transfer.
func AcceptOwner(cur realm) {
	if pendingOwner == "" || cur.Previous().Address() != pendingOwner {
		panic("payhold/store: caller is not pending owner")
	}
	owner = pendingOwner
	pendingOwner = ""
}

func requireLogic(cur realm) {
	prev := cur.Previous().PkgPath()
	if activeLogic == "" || prev != activeLogic {
		panic("payhold/store: unauthorized logic caller: " + prev)
	}
}

// PayOut transfers ugnot from the store vault to a recipient.
func PayOut(cur realm, to address, amount int64) {
	requireLogic(cur)
	if amount <= 0 {
		return
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin("ugnot", amount)))
}

// --- Arbiter ---

func GetArbiter() address        { return arbiterAddr }
func GetPendingArbiter() address { return pendingArbiter }

func SetArbiter(cur realm, a address) {
	requireLogic(cur)
	arbiterAddr = a
}

func SetPendingArbiter(cur realm, a address) {
	requireLogic(cur)
	pendingArbiter = a
}

// --- Counters ---

func NextID() uint64       { return nextID }
func HeldUgnot() int64     { return heldUgnot }
func TotalEscrowed() int64 { return totalEscrowed }
func TotalPaid() int64     { return totalPaid }
func TotalRefunded() int64 { return totalRefunded }
func TotalEntries() uint64 { return totalEntries }

func IncNextID(cur realm) uint64 {
	requireLogic(cur)
	nextID++
	return nextID
}

func AddHeld(cur realm, delta int64) {
	requireLogic(cur)
	heldUgnot += delta
}

func AddEscrowed(cur realm, delta int64) {
	requireLogic(cur)
	totalEscrowed += delta
}

func AddPaid(cur realm, delta int64) {
	requireLogic(cur)
	totalPaid += delta
}

func AddRefunded(cur realm, delta int64) {
	requireLogic(cur)
	totalRefunded += delta
}

func IncTotalEntries(cur realm) {
	requireLogic(cur)
	totalEntries++
}

// --- Competitions ---

func PadID(id uint64) string {
	s := strconv.FormatUint(id, 10)
	if len(s) >= 10 {
		return s
	}
	return strings.Repeat("0", 10-len(s)) + s
}

func GetComp(id uint64) (Competition, bool) {
	if id == 0 {
		return Competition{}, false
	}
	val := comps.Get(PadID(id))
	if val == nil {
		return Competition{}, false
	}
	return *val.(*Competition), true
}

func PutComp(
	cur realm,
	id uint64,
	title, description string,
	sponsor address,
	reward, entryFee, entryFeesCollected int64,
	state uint8,
	createdAt, entryDeadline int64,
	challengeBlocks uint64,
	challengeUntil int64,
	prizeBps, grading, winners string,
	entryCount uint64,
) {
	requireLogic(cur)
	comps.Set(PadID(id), &Competition{
		ID:                 id,
		Title:              title,
		Description:        description,
		Sponsor:            sponsor,
		Reward:             reward,
		EntryFee:           entryFee,
		EntryFeesCollected: entryFeesCollected,
		State:              state,
		CreatedAt:          createdAt,
		EntryDeadline:      entryDeadline,
		ChallengeBlocks:    challengeBlocks,
		ChallengeUntil:     challengeUntil,
		PrizeBps:           prizeBps,
		Grading:            grading,
		Winners:            winners,
		Entries:            entryCount,
	})
}

func IterateComps(fn func(Competition) bool) {
	comps.Iterate("", "", func(_ string, val interface{}) bool {
		return fn(*val.(*Competition))
	})
}

func ReverseIterateComps(fn func(Competition) bool) {
	comps.ReverseIterate("", "", func(_ string, val interface{}) bool {
		return fn(*val.(*Competition))
	})
}

// --- Entries ---

func EntryKey(compID uint64, agent address) string {
	return PadID(compID) + ":" + agent.String()
}

func GetEntry(compID uint64, agent address) (Entry, bool) {
	val := entries.Get(EntryKey(compID, agent))
	if val == nil {
		return Entry{}, false
	}
	return *val.(*Entry), true
}

func PutEntry(cur realm, compID uint64, agent address, submission string, enteredAt int64) {
	requireLogic(cur)
	entries.Set(EntryKey(compID, agent), &Entry{
		CompID:     compID,
		Agent:      agent,
		Submission: submission,
		EnteredAt:  enteredAt,
	})
}

func IterateEntriesForComp(compID uint64, fn func(Entry) bool) {
	prefix := PadID(compID) + ":"
	entries.Iterate("", "", func(key string, val interface{}) bool {
		if strings.HasPrefix(key, prefix) {
			return fn(*val.(*Entry))
		}
		return false
	})
}

// --- Budgets ---

func PairKey(funder, agent address) string {
	return funder.String() + ":" + agent.String()
}

func GetBudget(funder, agent address) (AgentBudget, bool) {
	val := budgets.Get(PairKey(funder, agent))
	if val == nil {
		return AgentBudget{}, false
	}
	return *val.(*AgentBudget), true
}

func PutBudget(cur realm, funder, agent address, remaining, spent, expiresAt int64, revoked bool) {
	requireLogic(cur)
	budgets.Set(PairKey(funder, agent), &AgentBudget{
		Funder:    funder,
		Agent:     agent,
		Remaining: remaining,
		Spent:     spent,
		ExpiresAt: expiresAt,
		Revoked:   revoked,
	})
}

func IterateBudgets(fn func(AgentBudget) bool) {
	budgets.Iterate("", "", func(_ string, val interface{}) bool {
		return fn(*val.(*AgentBudget))
	})
}

func IterateBudgetsForFunder(funder address, fn func(AgentBudget) bool) {
	prefix := funder.String() + ":"
	budgets.Iterate("", "", func(key string, val interface{}) bool {
		if strings.HasPrefix(key, prefix) {
			return fn(*val.(*AgentBudget))
		}
		return false
	})
}

// --- Account Links ---

func GetLink(funder, agent address) (AccountLink, bool) {
	val := accLinks.Get(PairKey(funder, agent))
	if val == nil {
		return AccountLink{}, false
	}
	return *val.(*AccountLink), true
}

func PutLink(cur realm, funder, agent address, expiresAt int64, accepted, revoked bool) {
	requireLogic(cur)
	accLinks.Set(PairKey(funder, agent), &AccountLink{
		Funder:    funder,
		Agent:     agent,
		ExpiresAt: expiresAt,
		Accepted:  accepted,
		Revoked:   revoked,
	})
}

func IterateLinksForFunder(funder address, fn func(AccountLink) bool) {
	prefix := funder.String() + ":"
	accLinks.Iterate("", "", func(key string, val interface{}) bool {
		if strings.HasPrefix(key, prefix) {
			return fn(*val.(*AccountLink))
		}
		return false
	})
}

// --- Pairing Offers ---

func GetPairingOffer(agent address) (PairingOffer, bool) {
	val := pairOffers.Get(agent.String())
	if val == nil {
		return PairingOffer{}, false
	}
	return *val.(*PairingOffer), true
}

func PutPairingOffer(cur realm, agent address, codeHash string, expiresAt int64, consumed bool) {
	requireLogic(cur)
	pairOffers.Set(agent.String(), &PairingOffer{
		Agent:     agent,
		CodeHash:  codeHash,
		ExpiresAt: expiresAt,
		Consumed:  consumed,
	})
}

func IteratePairingOffers(fn func(PairingOffer) bool) {
	pairOffers.Iterate("", "", func(_ string, val interface{}) bool {
		return fn(*val.(*PairingOffer))
	})
}

// --- Usernames ---

func GetUsername(addr address) string {
	if val := nameByAddr.Get(addr.String()); val != nil {
		return val.(string)
	}
	return ""
}

func ResolveUsername(name string) string {
	if val := addrByName.Get(name); val != nil {
		return val.(string)
	}
	return ""
}

func SetUsername(cur realm, addr address, name string) {
	requireLogic(cur)
	if old := nameByAddr.Get(addr.String()); old != nil {
		addrByName.Remove(old.(string))
	}
	nameByAddr.Set(addr.String(), name)
	addrByName.Set(name, addr.String())
}

// Render displays the permanent store status and active logic pointer in gnoweb.
func Render(_ string) string {
	return ufmt.Sprintf(
		"# Payhold Permanent Store\n\n- Active logic: `%s`\n- Owner: `%s`\n- Arbiter: `%s`\n- Competitions: %d\n- Entries: %d\n- Held escrow: %d ugnot\n- Height: %d\n",
		activeLogic, owner.String(), arbiterAddr.String(), nextID, totalEntries, heldUgnot, runtime.ChainHeight(),
	)
}
