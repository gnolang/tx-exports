// Tavern Quests — on-chain quest registry on Gno.land.
//
// A quest registry: complete a verifiable on-chain action, get paid a
// small amount of GNOT from a fixed, pre-funded pot. The product
// manufactures exactly what the Gnome Tavern retention prizes measure —
// unique addresses doing real things on mainnet — and its core loop
// needs no trading volume, no oracle, and no custody of user funds.
// Users only ever spend their own GNOT on gas and on whatever the quest
// requires (a swap, a liquidity position — assets they keep). The only
// money this realm holds is the reward pot, and it can only leave
// through passed checks.
//
// Built from quests/REGISTRY-SPEC.md (Phase 0) and proven by the Phase 0
// probe (quests/probe/). Spec deviations (Gno has no dynamic
// cross-realm calls, so two spec ideas are static instead of dynamic):
//
//	D1. TokenPath is an allow-list dispatch, not a dynamic path: a
//	    hold-token quest must name one of the imported GRC20 realms
//	    (gns / wugnot / gnft). Anything else is rejected at creation.
//	D2. The feed is fixed at deploy via a static import. The registry
//	    records FeedPath/FeedVersion for audit, but switching feeds
//	    needs a redeploy. Seals store the feed path + seq at seal time.
//	D3. ReclaimPot requires the quest closed AND no incomplete claims
//	    (completed or abandoned); an owner cannot rug in-flight claims.
//	D4. Seal quests pay per settled seal (not one claim per address):
//	    each seal is a separate prediction. The fixed pot caps farming.
//	D5. Beat-the-agent win = the agent's settlement score moved to the
//	    user's sealed direction AND the agent pointed elsewhere at seal
//	    time (the user called the flip before the agent published it).
//
// Written against Gno v1.8.0 (Onyx testnet). TESTNET ONLY — never deploy
// to mainnet from this code without the Phase 2 review (re-verify the
// read suite against mainnet getters first).
//
// v2 (2026-11-30): redeploy of tavernquests with the seal fix —
// CompleteSeal now calls evalSealReady instead of inlining the old
// off-by-one formula, so the first poll after a seal settles with
// MinPolls=1 (see BUILD-20261130.md § Phase 1.1). The v1 realm stays
// deployed as history; its 43-GNOT pot stays there.
package tavernquestsv2

import (
	"strconv"
	"time"

	"chain"
	"chain/banker"

	"gno.land/p/nt/markdown/sanitize/v0"
	feed "gno.land/r/g16c9aypj4qk9wynxx4fuwz42xk8a7gvgcnln7qk/taverntraderv3"
	"gno.land/r/gnoland/wugnot"
	"gno.land/r/gnoswap/gnft"
	"gno.land/r/gnoswap/gns"
	"gno.land/r/gnoswap/position"
	"gno.land/r/gnoswap/staker"
)

// ---------------------------------------------------------------------------
// Constants
// ---------------------------------------------------------------------------

const (
	// StakerRealmAddr is the GnoSwap staker realm. A staked LP
	// position's NFT owner is the staker, not the human; the registry
	// resolves the human via staker.GetDeposit(id).Owner(). Realm
	// addresses are deterministic from path, so this is the same on
	// Onyx testnet and Gno.land mainnet (proven by the Phase 0 probe).
	StakerRealmAddr = "g1q6d4ns7zkr492rgl0pcgf5ajaf2dlz0nnptky3"

	// FeedPath is the signal feed this registry settles Seal/Beat
	// quests against. Fixed at deploy (see D2 above).
	FeedPath = "gno.land/r/g16c9aypj4qk9wynxx4fuwz42xk8a7gvgcnln7qk/taverntraderv3"
	// FeedVersion is the feed API version the registry was built against.
	FeedVersion = 1

	// Allow-listed GRC20 token paths for hold-token quests (see D1).
	TokenGNS    = "gno.land/r/gnoswap/gns"
	TokenWugnot = "gno.land/r/gnoland/wugnot"
	TokenGNFT   = "gno.land/r/gnoswap/gnft"

	// PoolKeyWugnotGNS is the only real GnoSwap pair (wugnot/GNS, 0.3%).
	PoolKeyWugnotGNS = "gno.land/r/gnoland/wugnot.wugnot:gno.land/r/gnoswap/gns.GNS:3000"

	// Denom is the native coin the pot pays in (1 GNOT = 1e6 ugnot).
	Denom = "ugnot"
)

// ---------------------------------------------------------------------------
// Types
// ---------------------------------------------------------------------------

// QuestKind is the check a quest runs.
type QuestKind string

const (
	KindHoldToken   QuestKind = "hold-token"   // hold a GRC20 balance
	KindHoldNative  QuestKind = "hold-native"  // hold native GNOT
	KindProvideLP   QuestKind = "provide-lp"   // LP position held >= MinDays
	KindSealCall    QuestKind = "seal-call"    // commit/reveal a call
	KindBeatAgent   QuestKind = "beat-agent"   // beat the feed's score
	KindDeployRealm QuestKind = "deploy-realm" // attestation track
	KindPartner     QuestKind = "partner"      // attestation track
)

// Quest is one quest definition. Pots are fixed at creation and never
// topped up by minting; a quest that runs dry is closed, not refilled.
type Quest struct {
	ID          uint64
	Kind        QuestKind
	Title       string
	Description string
	RewardUGnot int64  // reward per completion, micro-GNOT
	PotUGnot    int64  // fixed pot allocated at creation
	PaidUGnot   int64  // paid out so far; invariant PaidUGnot <= PotUGnot
	MaxClaims   uint64 // 0 = unlimited while the pot lasts
	Claims      uint64
	MinBalance  int64  // hold-token / hold-native: minimum balance, base units
	TokenPath   string // hold-token: allow-listed GRC20 realm path
	PoolKey     string // provide-lp: required pool key ("" = any pool)
	MinDays     int64  // provide-lp / hold-native: minimum hold, days
	MinPolls    int64  // seal-call / beat-agent: polls to wait before settle
	Active      bool
	CreatedAt   int64 // Unix seconds
}

// Claim is one user's progress on one quest. FirstSeen is recorded at
// Register and never refreshed (idempotent); duration quests measure
// from it because GnoSwap stores no position creation time.
type Claim struct {
	QuestID     uint64
	Claimer     address
	FirstSeen   int64  // Unix seconds at Register; 0 = never registered
	PositionID  uint64 // provide-lp: the bound position (0 = none)
	Completed   bool
	CompletedAt int64
	PaidUGnot   int64
	Evidence    string // attestation track: evidence URL
	Attested    bool   // attestation track: owner approved
	Abandoned   bool   // user gave up; allows ReclaimPot to proceed
}

// Seal is one sealed prediction. The seal binds the feed sequence at
// seal time so the outcome settles against scores published AFTER the
// seal (no look-ahead).
type Seal struct {
	ID          uint64
	Claimer     address
	Symbol      string
	Direction   string // "long" or "short"
	SealSeq     int    // feed.GetSeq() at seal time
	SealedAt    int64
	SettledSeal bool // settled under a seal-call quest (pays once)
	SettledBeat bool // settled under a beat-agent quest (pays on win)
	Matched     bool // settlement direction matched the sealed call
	SettledAt   int64
}

// ---------------------------------------------------------------------------
// State
// ---------------------------------------------------------------------------

var (
	owner          address
	nextQuestID    uint64
	quests         []Quest
	claims         []Claim
	seals          []Seal
	nextSealID     uint64
	blocked        []address
	totalAllocated int64 // sum of all open quest pots (realm liability)
)

func init() {
	nextQuestID = 1
	nextSealID = 1
	quests = []Quest{}
	claims = []Claim{}
	seals = []Seal{}
	blocked = []address{}
}

// ---------------------------------------------------------------------------
// Internal helpers
// ---------------------------------------------------------------------------

func assertOwner(cur realm) {
	if owner == "" {
		panic("tavernquestsv2: owner not claimed yet — deployer must call ClaimOwner first")
	}
	if cur.Previous().Address() != owner {
		panic("tavernquestsv2: caller is not the owner")
	}
}

func findQuest(id uint64) int {
	for i, q := range quests {
		if q.ID == id {
			return i
		}
	}
	return -1
}

func findClaim(questID uint64, claimer address) int {
	for i, c := range claims {
		if c.QuestID == questID && c.Claimer == claimer {
			return i
		}
	}
	return -1
}

func findSeal(id uint64) int {
	for i, s := range seals {
		if s.ID == id {
			return i
		}
	}
	return -1
}

func isBlocked(addr address) bool {
	for _, b := range blocked {
		if b == addr {
			return true
		}
	}
	return false
}

func isAttestationKind(kind QuestKind) bool {
	return kind == KindDeployRealm || kind == KindPartner
}

func isValidKind(kind QuestKind) bool {
	switch kind {
	case KindHoldToken, KindHoldNative, KindProvideLP, KindSealCall,
		KindBeatAgent, KindDeployRealm, KindPartner:
		return true
	}
	return false
}

func isAllowlistedToken(path string) bool {
	return path == TokenGNS || path == TokenWugnot || path == TokenGNFT
}

func realmBalance(cur realm) int64 {
	return banker.NewReadonlyBanker().GetCoin(cur.Address(), Denom)
}

// payReward sends amount ugnot from the realm to the claimer. SendCoins
// panics on failure, which reverts the whole call — a failed send can
// never leave a claim marked completed without payment.
func payReward(cur realm, to address, amount int64) {
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.Coins{chain.NewCoin(Denom, amount)})
}

// positionUsedByOther reports whether a completed claim already used
// this position for this quest (first completer wins).
func positionUsedByOther(questID, positionID uint64, claimer address) bool {
	for _, c := range claims {
		if c.QuestID == questID && c.PositionID == positionID &&
			c.PositionID != 0 && c.Completed && c.Claimer != claimer {
			return true
		}
	}
	return false
}

// hasIncompleteClaims reports whether any claim on the quest is still
// in flight (registered, not completed, not abandoned).
func hasIncompleteClaims(questID uint64) bool {
	for _, c := range claims {
		if c.QuestID == questID && !c.Completed && !c.Abandoned {
			return true
		}
	}
	return false
}

// ---------------------------------------------------------------------------
// Pure decision functions — the check logic, testable without live data.
// The live wrappers below fetch chain state and call these.
// ---------------------------------------------------------------------------

// evalHoldToken decides a hold-token claim from a live balance.
func evalHoldToken(balance, minBalance int64) (bool, string) {
	if balance < minBalance {
		return false, "balance below minimum"
	}
	return true, ""
}

// evalHoldNative decides a hold-native claim from a live balance and the
// claim's first-seen time.
func evalHoldNative(balance, firstSeen, now, minBalance, minDays int64) (bool, string) {
	if balance < minBalance {
		return false, "native balance below minimum"
	}
	if minDays > 0 && now-firstSeen < minDays*86400 {
		return false, "hold duration not reached"
	}
	return true, ""
}

// evalLP decides a provide-LP claim from live position data. liq is the
// stored liquidity string ("0" = empty). Ownership is checked last so a
// wrong-owner failure is reported distinctly from a dead position.
func evalLP(ownerAddr address, liq, poolKey string, burned bool, questPoolKey string, claimer address) (bool, string) {
	if burned {
		return false, "position burned"
	}
	if liq == "0" || liq == "" {
		return false, "position has no liquidity"
	}
	if questPoolKey != "" && poolKey != questPoolKey {
		return false, "position is not in the required pool"
	}
	if ownerAddr != claimer {
		return false, "caller does not own the position"
	}
	return true, ""
}

// directionOf maps a feed score to a direction (spec §4.5 convention).
func directionOf(score int) string {
	if score >= 60 {
		return "long"
	}
	if score <= 40 {
		return "short"
	}
	return "flat"
}

// evalBeatAgent decides a beat-the-agent settlement. Win = the agent's
// settlement score moved to the user's sealed direction AND the agent
// pointed elsewhere at seal time (the user called the flip before the
// agent published it). priorDir "none" means no score existed at seal
// time, which counts as "pointed elsewhere".
func evalBeatAgent(priorDir, settleDir, sealDir string) (bool, string) {
	if settleDir != sealDir {
		return false, "agent direction does not match the sealed call"
	}
	if priorDir == sealDir {
		return false, "agent already pointed this way at seal time"
	}
	return true, ""
}

// evalSealReady decides whether a seal may settle yet: the feed must
// have published at least minPolls scores past the seal sequence.
func evalSealReady(latestSeq, sealSeq int, minPolls int64) (bool, string) {
	// Ready once at least one new poll exists past the seal AND at least
	// minPolls new seqs have passed. (Was: latestSeq <= sealSeq+minPolls,
	// an off-by-one that demanded minPolls+1 new polls.)
	if latestSeq <= sealSeq {
		return false, "settlement window not reached"
	}
	if int64(latestSeq-sealSeq) < minPolls {
		return false, "settlement window not reached"
	}
	return true, ""
}

// validateQuestParams checks quest creation parameters without touching
// state. Returns "" when valid, else the reason. Kept pure so the
// creation rules are unit-testable without a funded realm.
func validateQuestParams(kind QuestKind, title string, rewardUGnot, potUGnot int64, maxClaims uint64, minBalance int64, tokenPath string, minDays, minPolls int64) string {
	if !isValidKind(kind) {
		return "unknown quest kind " + string(kind)
	}
	if title == "" {
		return "title required"
	}
	if rewardUGnot <= 0 {
		return "reward must be positive"
	}
	if potUGnot < rewardUGnot {
		return "pot must cover at least one reward"
	}
	if maxClaims > 0 && rewardUGnot*int64(maxClaims) > potUGnot {
		return "pot too small for maxClaims rewards"
	}
	if kind == KindHoldToken && !isAllowlistedToken(tokenPath) {
		return "token path not allow-listed " + tokenPath
	}
	if (kind == KindSealCall || kind == KindBeatAgent) && minPolls < 1 {
		return "seal/beat quests need minPolls >= 1"
	}
	if minDays < 0 {
		return "minDays must be >= 0"
	}
	if minBalance < 0 {
		return "minBalance must be >= 0"
	}
	return ""
}

// checkPotCoverage reports whether the realm balance covers the total
// allocated pots plus a new pot.
func checkPotCoverage(balance, totalAllocated, pot int64) bool {
	return balance >= totalAllocated+pot
}

// checkPayable reports whether a quest can pay one more reward:
// under the claims cap and inside the pot. Returns "" when payable.
func checkPayable(q Quest) string {
	if q.MaxClaims > 0 && q.Claims >= q.MaxClaims {
		return "quest fully claimed"
	}
	if q.PaidUGnot+q.RewardUGnot > q.PotUGnot {
		return "quest pot exhausted"
	}
	return ""
}

// ---------------------------------------------------------------------------
// Live check wrappers — fetch chain state, then call the pure decisions.
// ---------------------------------------------------------------------------

// tokenBalance reads a GRC20 balance for an arbitrary address. The path
// must be allow-listed (validated at quest creation); anything else
// panics rather than calling an attacker's token.
func tokenBalance(tokenPath string, claimer address) (int64, error) {
	switch tokenPath {
	case TokenGNS:
		return gns.BalanceOf(claimer), nil
	case TokenWugnot:
		return wugnot.BalanceOf(claimer), nil
	case TokenGNFT:
		return gnft.BalanceOf(claimer)
	default:
		panic("tavernquestsv2: unknown token path " + tokenPath)
	}
}

// resolvePositionOwner returns the human owner of a position. For a
// staked position GetPositionOwner returns the staker realm itself, so
// the depositor is resolved via staker.GetDeposit(id).Owner().
func resolvePositionOwner(id uint64) (address, error) {
	ownerAddr, err := position.GetPositionOwner(id)
	if err != nil {
		return "", err
	}
	if ownerAddr == address(StakerRealmAddr) {
		dep, err := staker.GetDeposit(id)
		if err != nil {
			return "", err
		}
		return dep.Owner(), nil
	}
	return ownerAddr, nil
}

// checkLP runs the full provide-LP check: live position data + duration.
func checkLP(claimer address, q Quest, c Claim) (bool, string) {
	ownerAddr, err := resolvePositionOwner(c.PositionID)
	if err != nil {
		return false, "position not found"
	}
	liq, err := position.GetPositionLiquidity(c.PositionID)
	if err != nil {
		return false, "position liquidity unreadable"
	}
	key, err := position.GetPositionPoolKey(c.PositionID)
	if err != nil {
		return false, "position pool key unreadable"
	}
	burned, err := position.IsBurned(c.PositionID)
	if err != nil {
		return false, "position burned flag unreadable"
	}
	ok, reason := evalLP(ownerAddr, liq, key, burned, q.PoolKey, claimer)
	if !ok {
		return false, reason
	}
	if q.MinDays > 0 && time.Now().Unix()-c.FirstSeen < q.MinDays*86400 {
		return false, "position held less than required days"
	}
	return true, ""
}

// checkQuest runs the kind check for a claim and returns ok + reason.
// Attestation kinds never reach here (they use SubmitEvidence).
func checkQuest(claimer address, q Quest, c Claim) (bool, string) {
	switch q.Kind {
	case KindHoldToken:
		bal, err := tokenBalance(q.TokenPath, claimer)
		if err != nil {
			return false, "token balance unreadable"
		}
		return evalHoldToken(bal, q.MinBalance)
	case KindHoldNative:
		bal := banker.NewReadonlyBanker().GetCoin(claimer, Denom)
		return evalHoldNative(bal, c.FirstSeen, time.Now().Unix(), q.MinBalance, q.MinDays)
	case KindProvideLP:
		return checkLP(claimer, q, c)
	}
	return false, "quest kind has no live check"
}

// ---------------------------------------------------------------------------
// Writes — owner-only admin.
// ---------------------------------------------------------------------------

// ClaimOwner claims ownership for the caller. Callable exactly once,
// while owner is unset — the deployer calls it right after addpkg.
func ClaimOwner(cur realm) {
	if owner != "" {
		panic("tavernquestsv2: owner already claimed")
	}
	owner = cur.Previous().Address()
}

// FundPot is the entrypoint for funding the reward pot: the owner calls
// it with --send <amount>ugnot and the coins land in the realm. Returns
// the realm's native balance afterwards.
func FundPot(cur realm) int64 {
	assertOwner(cur)
	return realmBalance(cur)
}

// CreateQuest creates a quest with a fixed pot. The pot must be covered
// by the realm's balance (totalAllocated tracks the sum of open pots).
// Returns the quest id.
func CreateQuest(cur realm, kind, title, description string, rewardUGnot, potUGnot int64, maxClaims uint64, minBalance int64, tokenPath, poolKey string, minDays, minPolls int64) uint64 {
	assertOwner(cur)
	if reason := validateQuestParams(QuestKind(kind), title, rewardUGnot, potUGnot, maxClaims, minBalance, tokenPath, minDays, minPolls); reason != "" {
		panic("tavernquestsv2: " + reason)
	}
	if !checkPotCoverage(realmBalance(cur), totalAllocated, potUGnot) {
		panic("tavernquestsv2: realm balance cannot cover the pot — fund the realm first")
	}
	id := nextQuestID
	nextQuestID++
	quests = append(quests, Quest{
		ID: id, Kind: QuestKind(kind), Title: title, Description: description,
		RewardUGnot: rewardUGnot, PotUGnot: potUGnot, MaxClaims: maxClaims,
		MinBalance: minBalance, TokenPath: tokenPath, PoolKey: poolKey,
		MinDays: minDays, MinPolls: minPolls,
		Active: true, CreatedAt: time.Now().Unix(),
	})
	totalAllocated += potUGnot
	return id
}

// CloseQuest deactivates a quest: no new registrations. In-flight
// claims can still complete (no rug on pending claims).
func CloseQuest(cur realm, questID uint64) {
	assertOwner(cur)
	i := findQuest(questID)
	if i < 0 {
		panic("tavernquestsv2: unknown quest")
	}
	quests[i].Active = false
}

// ReclaimPot returns an unspent pot to the owner. Only after the quest
// is closed AND no claim is still in flight (completed or abandoned).
// Returns the reclaimed amount (0 when the pot is already spent).
func ReclaimPot(cur realm, questID uint64) int64 {
	assertOwner(cur)
	i := findQuest(questID)
	if i < 0 {
		panic("tavernquestsv2: unknown quest")
	}
	if quests[i].Active {
		panic("tavernquestsv2: close the quest before reclaiming its pot")
	}
	if hasIncompleteClaims(questID) {
		panic("tavernquestsv2: in-flight claims block reclaim — wait or have them abandon")
	}
	unspent := quests[i].PotUGnot - quests[i].PaidUGnot
	if unspent < 0 {
		panic("tavernquestsv2: pot accounting error — paid exceeds pot")
	}
	if unspent > 0 {
		payReward(cur, owner, unspent)
		totalAllocated -= unspent
		quests[i].PotUGnot = quests[i].PaidUGnot
	}
	return unspent
}

// BlockAddress excludes an address from claiming (owner + flagged
// addresses — the month-3 review explicitly excludes the team's own
// wallets). The owner is blocked from claiming by the claim checks
// themselves; this is for any other flagged address.
func BlockAddress(cur realm, addr address) {
	assertOwner(cur)
	if !isBlocked(addr) {
		blocked = append(blocked, addr)
	}
}

// UnblockAddress lifts a claim block.
func UnblockAddress(cur realm, addr address) {
	assertOwner(cur)
	for i, b := range blocked {
		if b == addr {
			blocked = append(blocked[:i], blocked[i+1:]...)
			return
		}
	}
}

// ---------------------------------------------------------------------------
// Writes — user claims.
// ---------------------------------------------------------------------------

// Register records first-seen for a quest and returns it. Idempotent: a
// repeat call returns the original FirstSeen, never refreshes it. LP
// quests must use RegisterPosition (a position must be bound).
func Register(cur realm, questID uint64) int64 {
	caller := cur.Previous().Address()
	if caller == owner || isBlocked(caller) {
		panic("tavernquestsv2: caller may not claim quests")
	}
	i := findQuest(questID)
	if i < 0 {
		panic("tavernquestsv2: unknown quest")
	}
	q := quests[i]
	if q.Kind == KindProvideLP {
		panic("tavernquestsv2: LP quests need RegisterPosition with a position id")
	}
	if isAttestationKind(q.Kind) {
		panic("tavernquestsv2: attestation quests use SubmitEvidence")
	}
	if q.Kind == KindSealCall || q.Kind == KindBeatAgent {
		panic("tavernquestsv2: seal/beat quests use SealCall")
	}
	if !q.Active {
		panic("tavernquestsv2: quest is closed")
	}
	j := findClaim(questID, caller)
	if j >= 0 {
		if claims[j].Abandoned {
			// Re-registration after abandonment starts a fresh clock.
			claims[j].FirstSeen = time.Now().Unix()
			claims[j].Abandoned = false
		}
		return claims[j].FirstSeen
	}
	now := time.Now().Unix()
	claims = append(claims, Claim{QuestID: questID, Claimer: caller, FirstSeen: now})
	return now
}

// RegisterPosition binds a position to an LP quest claim and records
// first-seen. Ownership is verified right now; the position cannot
// already have completed this quest for someone else. Idempotent like
// Register (same position re-registration returns the original time;
// a different position re-binds only before completion).
func RegisterPosition(cur realm, questID, positionID uint64) int64 {
	caller := cur.Previous().Address()
	if caller == owner || isBlocked(caller) {
		panic("tavernquestsv2: caller may not claim quests")
	}
	i := findQuest(questID)
	if i < 0 {
		panic("tavernquestsv2: unknown quest")
	}
	q := quests[i]
	if q.Kind != KindProvideLP {
		panic("tavernquestsv2: RegisterPosition is only for LP quests")
	}
	if !q.Active {
		panic("tavernquestsv2: quest is closed")
	}
	if positionUsedByOther(questID, positionID, caller) {
		panic("tavernquestsv2: position already completed this quest")
	}
	ownerAddr, err := resolvePositionOwner(positionID)
	if err != nil {
		panic("tavernquestsv2: position not found")
	}
	if ownerAddr != caller {
		panic("tavernquestsv2: caller does not own the position")
	}
	j := findClaim(questID, caller)
	if j >= 0 {
		if claims[j].Completed {
			panic("tavernquestsv2: quest already completed")
		}
		if claims[j].Abandoned {
			claims[j].FirstSeen = time.Now().Unix()
			claims[j].PositionID = positionID
			claims[j].Abandoned = false
			return claims[j].FirstSeen
		}
		// Re-binding the same position is a no-op; a different position
		// re-binds only while the claim is still incomplete.
		claims[j].PositionID = positionID
		return claims[j].FirstSeen
	}
	now := time.Now().Unix()
	claims = append(claims, Claim{QuestID: questID, Claimer: caller, FirstSeen: now, PositionID: positionID})
	return now
}

// Complete runs a quest's live check and pays the reward from the pot
// on a pass. On a fail the call panics — no state changes, no payment —
// and the claim stays registered for a later retry (first-seen is
// preserved). Returns the paid reward.
func Complete(cur realm, questID uint64) int64 {
	caller := cur.Previous().Address()
	if caller == owner || isBlocked(caller) {
		panic("tavernquestsv2: caller may not claim quests")
	}
	i := findQuest(questID)
	if i < 0 {
		panic("tavernquestsv2: unknown quest")
	}
	q := &quests[i]
	if isAttestationKind(q.Kind) {
		panic("tavernquestsv2: attestation quests use SubmitEvidence + owner approval")
	}
	if q.Kind == KindSealCall || q.Kind == KindBeatAgent {
		panic("tavernquestsv2: seal/beat quests use CompleteSeal")
	}
	j := findClaim(questID, caller)
	if j < 0 {
		panic("tavernquestsv2: not registered — call Register first")
	}
	c := &claims[j]
	if c.Completed {
		panic("tavernquestsv2: quest already completed")
	}
	if c.Abandoned {
		panic("tavernquestsv2: claim abandoned — re-register to start over")
	}
	if q.Kind == KindProvideLP && positionUsedByOther(questID, c.PositionID, caller) {
		panic("tavernquestsv2: position already completed this quest")
	}
	ok, reason := checkQuest(caller, *q, *c)
	if !ok {
		panic("tavernquestsv2: check failed: " + reason)
	}
	if reason := checkPayable(*q); reason != "" {
		panic("tavernquestsv2: " + reason)
	}
	if realmBalance(cur) < q.RewardUGnot {
		panic("tavernquestsv2: realm balance cannot cover the reward")
	}
	// Mark first, then pay: a failed send panics and reverts the whole
	// call, so no state can ever show a completion without payment.
	c.Completed = true
	c.CompletedAt = time.Now().Unix()
	c.PaidUGnot = q.RewardUGnot
	q.Claims++
	q.PaidUGnot += q.RewardUGnot
	payReward(cur, caller, q.RewardUGnot)
	return q.RewardUGnot
}

// AbandonClaim gives up an incomplete claim (lets ReclaimPot proceed).
func AbandonClaim(cur realm, questID uint64) {
	caller := cur.Previous().Address()
	j := findClaim(questID, caller)
	if j < 0 {
		panic("tavernquestsv2: no claim to abandon")
	}
	if claims[j].Completed {
		panic("tavernquestsv2: completed claims cannot be abandoned")
	}
	claims[j].Abandoned = true
}

// ---------------------------------------------------------------------------
// Writes — seals (seal-call / beat-agent).
// ---------------------------------------------------------------------------

// SealCall seals a prediction against the feed: the seal binds the
// feed sequence at seal time, so the outcome settles against scores
// published AFTER the seal (no look-ahead). Returns the seal id.
func SealCall(cur realm, symbol, direction string) uint64 {
	caller := cur.Previous().Address()
	if caller == owner || isBlocked(caller) {
		panic("tavernquestsv2: caller may not claim quests")
	}
	if symbol == "" {
		panic("tavernquestsv2: symbol required")
	}
	if direction != "long" && direction != "short" {
		panic("tavernquestsv2: direction must be long or short")
	}
	id := nextSealID
	nextSealID++
	seals = append(seals, Seal{
		ID: id, Claimer: caller, Symbol: symbol, Direction: direction,
		SealSeq: feed.GetSeq(), SealedAt: time.Now().Unix(),
	})
	return id
}

// CompleteSeal settles a seal under a seal-call or beat-agent quest.
//   - seal-call: pays the reward on any reveal after the wait window
//     (participation + honest sealing); records whether the call matched.
//   - beat-agent: pays only on a win (evalBeatAgent); a non-win panics
//     with no state change, so the seal stays open for a later retry.
//
// Returns the paid reward (the seal-call reward, or the beat reward on
// a win). A seal may settle once per kind.
func CompleteSeal(cur realm, sealID, questID uint64) int64 {
	caller := cur.Previous().Address()
	if caller == owner || isBlocked(caller) {
		panic("tavernquestsv2: caller may not claim quests")
	}
	si := findSeal(sealID)
	if si < 0 {
		panic("tavernquestsv2: unknown seal")
	}
	s := &seals[si]
	if s.Claimer != caller {
		panic("tavernquestsv2: seal belongs to another address")
	}
	qi := findQuest(questID)
	if qi < 0 {
		panic("tavernquestsv2: unknown quest")
	}
	q := &quests[qi]
	if q.Kind != KindSealCall && q.Kind != KindBeatAgent {
		panic("tavernquestsv2: quest is not a seal/beat quest")
	}
	if q.Kind == KindSealCall && s.SettledSeal {
		panic("tavernquestsv2: seal already settled under a seal-call quest")
	}
	if q.Kind == KindBeatAgent && s.SettledBeat {
		panic("tavernquestsv2: seal already settled under a beat-agent quest")
	}
	latestScore, latestSeq, err := feed.GetLatestScore(s.Symbol)
	if err != nil {
		panic("tavernquestsv2: feed has no scores for " + s.Symbol)
	}
	// Readiness goes through evalSealReady (v2 fix): the old inlined
	// formula (latestSeq <= sealSeq+MinPolls) demanded MinPolls+1 new
	// polls and left the helper dead code in production.
	if ok, reason := evalSealReady(latestSeq, s.SealSeq, q.MinPolls); !ok {
		panic("tavernquestsv2: " + reason + " — wait for more polls")
	}
	settleDir := directionOf(latestScore)
	priorDir := "none"
	if priorScore, err := feed.GetScoreAt(s.Symbol, s.SealSeq); err == nil {
		priorDir = directionOf(priorScore)
	}
	s.Matched = settleDir == s.Direction
	if q.Kind == KindBeatAgent {
		if ok, reason := evalBeatAgent(priorDir, settleDir, s.Direction); !ok {
			panic("tavernquestsv2: agent not beaten: " + reason)
		}
	}
	if reason := checkPayable(*q); reason != "" {
		panic("tavernquestsv2: " + reason)
	}
	if realmBalance(cur) < q.RewardUGnot {
		panic("tavernquestsv2: realm balance cannot cover the reward")
	}
	if q.Kind == KindSealCall {
		s.SettledSeal = true
	} else {
		s.SettledBeat = true
	}
	s.SettledAt = time.Now().Unix()
	q.Claims++
	q.PaidUGnot += q.RewardUGnot
	payReward(cur, caller, q.RewardUGnot)
	return q.RewardUGnot
}

// ---------------------------------------------------------------------------
// Writes — attestation track (deploy-realm / partner).
// ---------------------------------------------------------------------------

// SubmitEvidence posts an evidence link for an attestation quest
// (repo / realm path / partner post). The claim is created on first
// submission. Evidence can be resubmitted until approval.
func SubmitEvidence(cur realm, questID uint64, evidenceURL string) {
	caller := cur.Previous().Address()
	if caller == owner || isBlocked(caller) {
		panic("tavernquestsv2: caller may not claim quests")
	}
	i := findQuest(questID)
	if i < 0 {
		panic("tavernquestsv2: unknown quest")
	}
	q := quests[i]
	if !isAttestationKind(q.Kind) {
		panic("tavernquestsv2: evidence is only for attestation quests")
	}
	if !q.Active {
		panic("tavernquestsv2: quest is closed")
	}
	if evidenceURL == "" {
		panic("tavernquestsv2: evidence URL required")
	}
	j := findClaim(questID, caller)
	if j >= 0 {
		if claims[j].Completed {
			panic("tavernquestsv2: quest already completed")
		}
		claims[j].Evidence = evidenceURL
		return
	}
	claims = append(claims, Claim{
		QuestID: questID, Claimer: caller, FirstSeen: time.Now().Unix(),
		Evidence: evidenceURL,
	})
}

// ApproveAttestation pays an attestation claim on owner approval. The
// approval itself is on-chain and auditable; the evidence link is
// public. Returns the paid reward.
func ApproveAttestation(cur realm, questID uint64, claimer address) int64 {
	assertOwner(cur)
	i := findQuest(questID)
	if i < 0 {
		panic("tavernquestsv2: unknown quest")
	}
	q := &quests[i]
	if !isAttestationKind(q.Kind) {
		panic("tavernquestsv2: quest is not an attestation quest")
	}
	j := findClaim(questID, claimer)
	if j < 0 || claims[j].Evidence == "" {
		panic("tavernquestsv2: no evidence submitted for this claim")
	}
	c := &claims[j]
	if c.Completed {
		panic("tavernquestsv2: quest already completed")
	}
	if reason := checkPayable(*q); reason != "" {
		panic("tavernquestsv2: " + reason)
	}
	if realmBalance(cur) < q.RewardUGnot {
		panic("tavernquestsv2: realm balance cannot cover the reward")
	}
	c.Completed = true
	c.CompletedAt = time.Now().Unix()
	c.PaidUGnot = q.RewardUGnot
	c.Attested = true
	q.Claims++
	q.PaidUGnot += q.RewardUGnot
	payReward(cur, claimer, q.RewardUGnot)
	return q.RewardUGnot
}

// RejectAttestation clears submitted evidence so the claimer can
// resubmit (e.g. with a better link). The claim itself stays.
func RejectAttestation(cur realm, questID uint64, claimer address) {
	assertOwner(cur)
	j := findClaim(questID, claimer)
	if j < 0 {
		panic("tavernquestsv2: no claim to reject")
	}
	if claims[j].Completed {
		panic("tavernquestsv2: completed claims cannot be rejected")
	}
	claims[j].Evidence = ""
}

// ---------------------------------------------------------------------------
// Reads — public.
// ---------------------------------------------------------------------------

// GetOwner returns the owner address ("" until ClaimOwner is called).
func GetOwner() address {
	return owner
}

// GetFeedInfo returns the feed this registry settles against.
func GetFeedInfo() string {
	return "feed=" + FeedPath + " version=" + strconv.Itoa(FeedVersion)
}

// GetQuest returns one quest as a readable line, or "" if unknown.
func GetQuest(id uint64) string {
	i := findQuest(id)
	if i < 0 {
		return ""
	}
	return formatQuest(quests[i])
}

// GetQuests returns all quests, one per line.
func GetQuests() string {
	out := ""
	for _, q := range quests {
		out += formatQuest(q) + "\n"
	}
	return out
}

// GetClaim returns one claim as a readable line, or "" if none.
func GetClaim(questID uint64, claimer address) string {
	j := findClaim(questID, claimer)
	if j < 0 {
		return ""
	}
	return formatClaim(claims[j])
}

// GetSeal returns one seal as a readable line, or "" if unknown.
func GetSeal(id uint64) string {
	i := findSeal(id)
	if i < 0 {
		return ""
	}
	return formatSeal(seals[i])
}

// GetPot returns the sum of unspent quest pots (ugnot).
func GetPot() int64 {
	var pot int64
	for _, q := range quests {
		pot += q.PotUGnot - q.PaidUGnot
	}
	return pot
}

// GetPaid returns the sum paid across all quests (ugnot).
func GetPaid() int64 {
	var paid int64
	for _, q := range quests {
		paid += q.PaidUGnot
	}
	return paid
}

// GetStats returns a one-line summary.
func GetStats() string {
	completions := 0
	for _, c := range claims {
		if c.Completed {
			completions++
		}
	}
	return "quests=" + strconv.Itoa(len(quests)) +
		" claims=" + strconv.Itoa(len(claims)) +
		" completions=" + strconv.Itoa(completions) +
		" seals=" + strconv.Itoa(len(seals)) +
		" paidUGnot=" + strconv.FormatInt(GetPaid(), 10) +
		" potUGnot=" + strconv.FormatInt(GetPot(), 10)
}

func formatQuest(q Quest) string {
	s := "#" + strconv.FormatUint(q.ID, 10) + " [" + string(q.Kind) + "] " + sanitize.InlineText(q.Title) +
		" reward=" + strconv.FormatInt(q.RewardUGnot, 10) + "ugnot" +
		" pot=" + strconv.FormatInt(q.PotUGnot, 10) +
		" paid=" + strconv.FormatInt(q.PaidUGnot, 10) +
		" claims=" + strconv.FormatUint(q.Claims, 10)
	if q.MaxClaims > 0 {
		s += "/" + strconv.FormatUint(q.MaxClaims, 10)
	}
	if q.MinBalance > 0 {
		s += " minBalance=" + strconv.FormatInt(q.MinBalance, 10)
	}
	if q.TokenPath != "" {
		s += " token=" + q.TokenPath
	}
	if q.PoolKey != "" {
		s += " pool=" + q.PoolKey
	}
	if q.MinDays > 0 {
		s += " minDays=" + strconv.FormatInt(q.MinDays, 10)
	}
	if q.MinPolls > 0 {
		s += " minPolls=" + strconv.FormatInt(q.MinPolls, 10)
	}
	if !q.Active {
		s += " CLOSED"
	}
	return s
}

func formatClaim(c Claim) string {
	s := "quest#" + strconv.FormatUint(c.QuestID, 10) + " claimer=" + string(c.Claimer) +
		" firstSeen=" + strconv.FormatInt(c.FirstSeen, 10)
	if c.PositionID != 0 {
		s += " position=" + strconv.FormatUint(c.PositionID, 10)
	}
	if c.Completed {
		s += " COMPLETED at=" + strconv.FormatInt(c.CompletedAt, 10) +
			" paid=" + strconv.FormatInt(c.PaidUGnot, 10) + "ugnot"
	}
	if c.Evidence != "" {
		s += " evidence=" + sanitize.InlineText(c.Evidence)
	}
	if c.Attested {
		s += " ATTESTED"
	}
	if c.Abandoned {
		s += " ABANDONED"
	}
	return s
}

func formatSeal(s Seal) string {
	out := "seal#" + strconv.FormatUint(s.ID, 10) + " " + s.Symbol + " " + s.Direction +
		" claimer=" + string(s.Claimer) +
		" sealSeq=" + strconv.Itoa(s.SealSeq)
	if s.SettledSeal || s.SettledBeat {
		out += " settledAt=" + strconv.FormatInt(s.SettledAt, 10) +
			" matched=" + strconv.FormatBool(s.Matched)
	}
	return out
}

// Render renders the realm page: quests, pots, recent completions.
func Render(path string) string {
	out := "# Tavern Quests — on-chain quests on Gno.land\n\n"
	out += "Complete a verifiable on-chain action, get paid GNOT from a fixed pot. "
	out += "No trading, no vault, no custody of user funds — the realm only ever pays the reward pot, and only on a passed check.\n\n"
	out += "## Stats\n\n" + GetStats() + "\n\n"
	out += "## Feed\n\n" + GetFeedInfo() + "\n\n"
	out += "## Quests\n\n" + GetQuests() + "\n"
	out += "## Recent completions\n\n"
	n := 0
	for i := len(claims) - 1; i >= 0 && n < 20; i-- {
		if claims[i].Completed {
			out += formatClaim(claims[i]) + "\n"
			n++
		}
	}
	return out
}
