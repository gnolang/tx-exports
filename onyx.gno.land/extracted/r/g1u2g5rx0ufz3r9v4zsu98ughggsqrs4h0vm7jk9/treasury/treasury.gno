// Package treasury is the Lintel vault.
//
// It holds the funds and it executes the crossings that the statute allows.
// The statute lives in the policy realm gno.land/r/g1u2g5rx0ufz3r9v4zsu98ughggsqrs4h0vm7jk9/lintel, and the
// rule engine lives in the pure package gno.land/p/g1u2g5rx0ufz3r9v4zsu98ughggsqrs4h0vm7jk9/lintel. This
// realm imports both: it evaluates its own operational rules with the pure
// package and asks the policy realm for the statutory verdict of every
// fund-moving operation before a single coin moves.
//
// Dependency direction: treasury -> policy -> pure. The policy realm never
// imports this realm, so there is no cycle and the policy realm stays free
// of fund knowledge: it is handed the vault balance with every check.
//
// Balances are kept as an internal ledger denominated in ugnot. The ledger
// is deterministic and does not depend on coin plumbing, so a crossing can
// be exercised in tests without a bank.
package treasury

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	core "gno.land/p/g1u2g5rx0ufz3r9v4zsu98ughggsqrs4h0vm7jk9/lintel"
	policy "gno.land/r/g1u2g5rx0ufz3r9v4zsu98ughggsqrs4h0vm7jk9/lintel"
)

// PolicyRealmPath is the package path of the policy realm.
const PolicyRealmPath = "gno.land/r/g1u2g5rx0ufz3r9v4zsu98ughggsqrs4h0vm7jk9/lintel"

// TreasuryRealmPath is the package path used by the local development tree.
// Production code uses cur.PkgPath() so address-based realm namespaces never
// need a hardcoded deployer path.
const TreasuryRealmPath = "gno.land/r/g1u2g5rx0ufz3r9v4zsu98ughggsqrs4h0vm7jk9/treasury"

// Configuration keys accepted by AgentUpdateConfig.
const (
	// AllowedCallersKey adds an agent to the list of allowed callers.
	AllowedCallersKey = "allowed_caller"
	// BlockedFunctionsKey adds a function to the list of blocked functions.
	BlockedFunctionsKey = "blocked_function"
	// MaxSingleOutflowKey sets the operational cap of a single payout.
	MaxSingleOutflowKey = "max_single_outflow"
	// ReserveFloorKey sets the operational reserve floor of the vault, in
	// basis points of the vault balance.
	ReserveFloorKey = "reserve_floor_bps"
	// RebalanceEnabledKey enables or disables rebalancing.
	RebalanceEnabledKey = "rebalance_enabled"
	// OwnerKey transfers the ownership of the vault.
	OwnerKey = "owner"
	// AgentSessionAddrKey authorizes an agent session address. The
	// authorized session is still subject to the policy realm's statutes.
	AgentSessionAddrKey = "agent_session_addr"
)

// Bucket names of the vault ledger.
const (
	// AvailableBucket holds the funds that may be paid out.
	AvailableBucket = "available"
	// ReserveBucket holds the funds that must stay in the vault.
	ReserveBucket = "reserve"
)

var (
	// accountedBalance is the chain balance already reflected in bucket
	// metadata. It is bookkeeping only; Total always reads the real bank.
	accountedBalance int64
	// buckets splits the funds between the available and the reserve
	// bucket.
	buckets map[string]int64
	// allowedCallers lists the agents allowed to move funds out. An empty
	// list leaves the decision to the statute alone.
	allowedCallers []string
	// blockedFunctions lists the functions the vault refuses.
	blockedFunctions []string
	// maxSingleOutflow caps a single payout, zero means no cap.
	maxSingleOutflow int64
	// reserveFloorBps is the reserve floor in basis points, zero means no
	// floor.
	reserveFloorBps int64
	// rebalanceEnabled tells whether rebalancing is allowed.
	rebalanceEnabled bool
	// owner is the address that may change the configuration.
	owner string
	// agentSessionAddr is the authorized agent session address. It may
	// attempt agent operations, but sensitive functions remain subject to
	// the policy realm's statutes.
	agentSessionAddr string
	// lastDepositor is the address of the most recent deposit.
	lastDepositor string
	// payouts counts the payouts the vault has executed.
	payouts int64
	// deposits counts the deposits the vault has accepted.
	deposits int64
)

// Total returns the treasury realm's real ugnot balance from the chain bank.
//
// Bucket metadata is deliberately not used here: it is an allocation view of
// acknowledged funds, not the source of truth for spendable coins.
func Total() int64 {
	b := banker.NewReadonlyBanker()
	return b.GetCoin(unsafe.CurrentRealm().Address(), "ugnot")
}

// RegisterClause registers a clause for the treasury realm.
//
// The caller may be a user: the wrapper authenticates itself to the policy
// realm by crossing from treasury, and the policy realm sees treasury as the
// immediate protected caller. The target realm is always this realm's actual
// current package path.
func RegisterClause(
	cur realm,
	agentAddr address,
	id string,
	title string,
	kind string,
	maxAmount int64,
	windowBlocks int64,
	windowCap int64,
	minReserveBps int64,
	recipientsCSV string,
	blockedFuncsCSV string,
	requireDirect bool,
	gnoSource string,
) string {
	return policy.RegisterClause(
		cross(cur),
		cur.PkgPath(),
		agentAddr,
		id,
		title,
		kind,
		maxAmount,
		windowBlocks,
		windowCap,
		minReserveBps,
		recipientsCSV,
		blockedFuncsCSV,
		requireDirect,
		gnoSource,
	)
}

// ToggleClause enables or disables a clause in a treasury statute.
func ToggleClause(cur realm, statuteKey string, clauseID string, active bool) {
	policy.ToggleClause(cross(cur), statuteKey, clauseID, active)
}

// TripCircuitBreaker opens the circuit breaker of a treasury statute.
func TripCircuitBreaker(cur realm, statuteKey string, reason string) {
	policy.TripCircuitBreaker(cross(cur), statuteKey, reason)
}

// ResetCircuitBreaker closes the circuit breaker of a treasury statute.
func ResetCircuitBreaker(cur realm, statuteKey string, reason string) {
	policy.ResetCircuitBreaker(cross(cur), statuteKey, reason)
}

// Deposit acknowledges ugnot already credited to the treasury realm.
//
// Funding is push-only: attached coins are credited by the chain before this
// function runs, or a bank transfer must already have reached the realm.
// Deposit only acknowledges the chain-balance increase and never mints or
// creates funds. The from and amount arguments are metadata; amount must not
// exceed the unacknowledged increase in the real bank balance.
func Deposit(cur realm, from address, amount int64) int64 {
	return deposit(cur, from, amount)
}

// AgentPayout moves funds out of the vault.
//
// The agent is the account whose statute applies: the statute of that agent
// decides whether the payout may happen, so one agent can never spend under
// the statute of another agent.
//
// The payout is checked twice before a coin moves: the operational rules of
// the vault are evaluated with the pure package, and the statute of the
// agent is evaluated by the policy realm. A refusal of either raises the
// canonical halt panic LINTEL_HALT:<clause>:<code>:<reason> and no funds
// move.
func AgentPayout(cur realm, agentAddr address, recipient address, amount int64) string {
	return payout(cur, agentAddr, recipient, amount)
}

// AgentRebalance moves funds between the buckets of the vault.
//
// Rebalancing is refused with BLOCKED_FUNCTION until it is enabled in the
// configuration. It moves funds like a payout, so the statute of the agent
// is consulted before the buckets move.
func AgentRebalance(cur realm, agentAddr address, fromBucket string, toBucket string, amount int64) string {
	return rebalance(cur, agentAddr, fromBucket, toBucket, amount)
}

// AgentUpdateConfig changes the operational configuration of the vault.
//
// The actual caller is derived from cur.Previous(); agentAddr is only the
// agent identity under which the operation is filed and cannot impersonate
// the owner. The owner may change the configuration. An authorized agent
// session may attempt the same function, but the policy realm's statute
// decides whether the sensitive operation is allowed.
func AgentUpdateConfig(cur realm, agentAddr address, key string, value string) string {
	caller := cur.Previous().Address()
	isAgentSession := owner != "" && caller.String() != owner && caller.String() == agentSessionAddr
	if isAgentSession {
		assertStatute(cur, agentAddr, "AgentUpdateConfig", agentAddr, 0)
	}
	return updateConfig(caller, agentAddr, key, value, isAgentSession)
}

// DryRunAction reports what a crossing would do, without moving funds.
//
// The returned document holds the operational verdict of the vault and the
// audit row the statute of the agent would produce.
func DryRunAction(cur realm, agentAddr address, action string, recipient address, amount int64, argExtra string) string {
	return dryRun(cur, agentAddr, action, recipient, amount, argExtra)
}

// Render renders the vault for gnoweb.
func Render(path string) string {
	return render()
}

// deposit credits the vault.
func deposit(cur realm, from address, amount int64) int64 {
	if amount <= 0 {
		panic("deposit amount must be positive")
	}
	ensureBuckets()
	balance := Total()
	if balance-accountedBalance < amount {
		panic("deposit must acknowledge ugnot already credited to the treasury realm")
	}
	accountedBalance += amount
	buckets[AvailableBucket] += amount
	deposits++
	lastDepositor = from.String()
	return balance
}

// payout moves funds out of the vault.
func payout(cur realm, agentAddr address, recipient address, amount int64) string {
	if recipient.String() == "" {
		panic("recipient must not be empty")
	}
	if amount <= 0 {
		panic("payout amount must be positive")
	}
	assertAllowedCaller(agentAddr)
	balance := Total()
	ctx := actionContext(agentAddr, "AgentPayout", recipient, amount)
	core.Assert(operationalSpecs("AgentPayout"), 0, ctx)
	allowed, message := evaluateStatute(cur, agentAddr, "AgentPayout", recipient, amount, balance)
	if !allowed {
		// CheckAndRecordResult has committed the HALTED receipt. Returning
		// the canonical refusal instead of panicking preserves that receipt.
		return message
	}
	if balance < amount {
		panic(core.HaltPrefix + "reserve-floor:" + core.CodeReserveFloorBreach +
			":chain balance " + strconv.FormatInt(balance, 10) +
			" is below the payout of " + strconv.FormatInt(amount, 10))
	}
	available := buckets[AvailableBucket]
	if available < amount {
		panic(core.HaltPrefix + "reserve-floor:" + core.CodeReserveFloorBreach +
			":available balance " + strconv.FormatInt(available, 10) +
			" is below the payout of " + strconv.FormatInt(amount, 10))
	}

	// CEI: the policy realm has already recorded ALLOWED. Update internal
	// allocation first, then send real ugnot. A banker panic reverts the
	// whole transaction, including the receipt and metadata changes.
	available -= amount
	buckets[AvailableBucket] = available
	accountedBalance -= amount
	payouts++
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), recipient, chain.Coins{{Denom: "ugnot", Amount: amount}})
	return receipt("AgentPayout", recipient, amount, agentAddr)
}

// rebalance moves funds between the buckets of the vault.
func rebalance(cur realm, agentAddr address, fromBucket string, toBucket string, amount int64) string {
	if amount <= 0 {
		panic("rebalance amount must be positive")
	}
	if fromBucket == toBucket {
		panic("rebalance buckets must differ")
	}
	if !rebalanceEnabled {
		panic(core.HaltPrefix + "rebalance:" + core.CodeBlockedFunction +
			":rebalancing is not enabled")
	}
	assertAllowedCaller(agentAddr)
	ctx := actionContext(agentAddr, "AgentRebalance", agentAddr, amount)
	core.Assert(operationalSpecs("AgentRebalance"), 0, ctx)
	assertStatute(cur, agentAddr, "AgentRebalance", agentAddr, amount)

	from := buckets[fromBucket]
	if from < amount {
		panic(core.HaltPrefix + "reserve-floor:" + core.CodeReserveFloorBreach +
			":bucket " + fromBucket + " holds " + strconv.FormatInt(from, 10) +
			", which is below the rebalance of " + strconv.FormatInt(amount, 10))
	}
	buckets[fromBucket] = from - amount
	buckets[toBucket] += amount
	return receipt("AgentRebalance", agentAddr, amount, agentAddr)
}

// updateConfig changes the operational configuration of the vault.
//
// caller is the authenticated immediate caller. agentAddr is the identity
// under which the operation is filed. Only the owner may change the vault
// configuration; an authorized agent session is allowed to attempt a
// sensitive configuration update, but that attempt must pass the policy
// realm's FunctionLock.
func updateConfig(caller address, agentAddr address, key string, value string, allowAgentSession bool) string {
	if owner == "" {
		owner = caller.String()
	}
	if owner != caller.String() && !(allowAgentSession && caller.String() == agentSessionAddr) {
		panic("only the owner or authorized agent session of the vault may change its configuration")
	}
	switch key {
	case AllowedCallersKey:
		allowedCallers = appendUnique(allowedCallers, value)
	case BlockedFunctionsKey:
		blockedFunctions = appendUnique(blockedFunctions, value)
	case MaxSingleOutflowKey:
		amount, ok := parseAmount(value)
		if !ok {
			panic("invalid max single outflow: " + value)
		}
		maxSingleOutflow = amount
	case ReserveFloorKey:
		amount, ok := parseAmount(value)
		if !ok {
			panic("invalid reserve floor: " + value)
		}
		reserveFloorBps = amount
	case RebalanceEnabledKey:
		rebalanceEnabled = value == "true" || value == "1" || value == "enabled"
	case OwnerKey:
		if value == "" {
			panic("owner must not be empty")
		}
		owner = value
	case AgentSessionAddrKey:
		if value == "" {
			panic("agent session address must not be empty")
		}
		agentSessionAddr = value
	default:
		panic("unknown configuration key: " + key)
	}
	return "ok"
}

// dryRun reports what a crossing would do, without moving funds.
func dryRun(cur realm, agentAddr address, action string, recipient address, amount int64, argExtra string) string {
	ctx := actionContext(agentAddr, action, recipient, amount)
	operational := core.EvaluateAll(operationalSpecs(action), 0, ctx)
	statute := policy.SimulateCheck(
		cross(cur),
		unsafe.CurrentRealm().PkgPath(),
		agentAddr,
		action,
		recipient,
		amount,
		Total(),
	)
	allowed := operational.Allowed && strings.Contains(statute, "result=ALLOWED")
	code := operational.Code
	reason := operational.Reason
	if allowed != operational.Allowed {
		code = auditField(statute, "code")
		reason = auditField(statute, "reason")
	}
	var b strings.Builder
	b.WriteString(`{"action":`)
	b.WriteString(jsonString(action))
	b.WriteString(`,"recipient":`)
	b.WriteString(jsonString(recipient.String()))
	b.WriteString(`,"amount":`)
	b.WriteString(jsonString(strconv.FormatInt(amount, 10)))
	b.WriteString(`,"argExtra":`)
	b.WriteString(jsonString(argExtra))
	b.WriteString(`,"allowed":`)
	b.WriteString(strconv.FormatBool(allowed))
	b.WriteString(`,"code":`)
	b.WriteString(jsonString(code))
	b.WriteString(`,"reason":`)
	b.WriteString(jsonString(reason))
	b.WriteString(`,"statute":`)
	b.WriteString(jsonString(statute))
	b.WriteString(`}`)
	return b.String()
}

// auditField reads one field of an audit row of the policy realm.
func auditField(row string, name string) string {
	prefix := name + "="
	start := strings.Index(row, prefix)
	if start < 0 {
		return ""
	}
	rest := row[start+len(prefix):]
	end := strings.Index(rest, "|")
	if end < 0 {
		return rest
	}
	return rest[:end]
}

// assertStatute asks the policy realm for the verdict of the statute of the
// agent and halts with the canonical message when the statute refuses.
func assertStatute(cur realm, agentAddr address, funcName string, recipient address, amount int64) {
	allowed, message := evaluateStatute(cur, agentAddr, funcName, recipient, amount, Total())
	if !allowed {
		panic(message)
	}
}

// evaluateStatute asks the policy realm for a non-panicking verdict. The
// policy realm records either ALLOWED or HALTED before this function returns.
func evaluateStatute(cur realm, agentAddr address, funcName string, recipient address, amount int64, balance int64) (bool, string) {
	return policy.CheckAndRecordResult(
		cross(cur),
		agentAddr,
		funcName,
		recipient,
		amount,
		balance,
		funcName+":"+strconv.FormatInt(amount, 10),
	)
}

// assertAllowedCaller refuses an agent that the vault does not accept.
//
// An empty caller list leaves the decision to the statute alone.
func assertAllowedCaller(agentAddr address) {
	if len(allowedCallers) == 0 {
		return
	}
	for _, item := range allowedCallers {
		if item == agentAddr.String() {
			return
		}
	}
	panic(core.HaltPrefix + "allowed-callers:" + core.CodeUnauthorizedRealmHop +
		":agent " + agentAddr.String() + " is not an allowed caller")
}

// actionContext builds the context the operational rules are evaluated in.
func actionContext(agentAddr address, funcName string, recipient address, amount int64) core.ActionContext {
	return core.ActionContext{
		RealmPath:          unsafe.CurrentRealm().PkgPath(),
		FuncName:           funcName,
		Caller:             agentAddr,
		OriginCaller:       agentAddr,
		IsDirectUserCall:   true,
		CoinsSent:          0,
		Recipient:          recipient,
		Amount:             amount,
		Args:               []string{},
		BlockHeight:        runtime.ChainHeight(),
		VaultBalanceBefore: Total(),
	}
}

// operationalSpecs builds the operational policy of the vault as clause
// specs, in a stable order.
func operationalSpecs(funcName string) []core.ClauseSpec {
	specs := []core.ClauseSpec{}
	if maxSingleOutflow > 0 {
		specs = append(specs, core.ClauseSpec{
			ID:        "max-single-outflow",
			Title:     "Maximum single outflow",
			Kind:      core.ClauseKindAmountLimit,
			MaxAmount: maxSingleOutflow,
			Active:    true,
		})
	}
	if len(blockedFunctions) > 0 {
		specs = append(specs, core.ClauseSpec{
			ID:           "blocked-functions",
			Title:        "Blocked functions",
			Kind:         core.ClauseKindFunctionLock,
			BlockedFuncs: blockedFunctions,
			Active:       true,
		})
	}
	if reserveFloorBps > 0 {
		specs = append(specs, core.ClauseSpec{
			ID:            "reserve-floor",
			Title:         "Reserve floor",
			Kind:          core.ClauseKindReserveFloor,
			MinReserveBps: reserveFloorBps,
			Active:        true,
		})
	}
	return specs
}

// render renders the vault for gnoweb.
func render() string {
	var b strings.Builder
	b.WriteString("# Lintel vault\n\n")
	b.WriteString("The vault holds the funds of the statute. Nothing leaves it\n")
	b.WriteString("without a crossing that the policy realm allowed.\n\n")
	b.WriteString("## Balances\n\n")
	b.WriteString("- total: ")
	b.WriteString(strconv.FormatInt(Total(), 10))
	b.WriteString("\n")
	b.WriteString("- available: ")
	b.WriteString(strconv.FormatInt(buckets[AvailableBucket], 10))
	b.WriteString("\n")
	b.WriteString("- reserve: ")
	b.WriteString(strconv.FormatInt(buckets[ReserveBucket], 10))
	b.WriteString("\n\n## Operational policy\n\n")
	b.WriteString("- max single outflow: ")
	b.WriteString(strconv.FormatInt(maxSingleOutflow, 10))
	b.WriteString("\n- reserve floor: ")
	b.WriteString(strconv.FormatInt(reserveFloorBps, 10))
	b.WriteString("bps\n")
	b.WriteString("- rebalance enabled: ")
	b.WriteString(strconv.FormatBool(rebalanceEnabled))
	b.WriteString("\n- allowed callers: ")
	b.WriteString(strings.Join(allowedCallers, ", "))
	b.WriteString("\n- blocked functions: ")
	b.WriteString(strings.Join(blockedFunctions, ", "))
	b.WriteString("\n\n## Counters\n\n")
	b.WriteString("- deposits: ")
	b.WriteString(strconv.FormatInt(deposits, 10))
	b.WriteString("\n- payouts: ")
	b.WriteString(strconv.FormatInt(payouts, 10))
	b.WriteString("\n")
	return b.String()
}

// receipt builds the receipt of an executed crossing.
func receipt(action string, recipient address, amount int64, agentAddr address) string {
	var b strings.Builder
	b.WriteString(`{"action":`)
	b.WriteString(jsonString(action))
	b.WriteString(`,"recipient":`)
	b.WriteString(jsonString(recipient.String()))
	b.WriteString(`,"amount":`)
	b.WriteString(jsonString(strconv.FormatInt(amount, 10)))
	b.WriteString(`,"agent":`)
	b.WriteString(jsonString(agentAddr.String()))
	b.WriteString(`,"remaining":`)
	b.WriteString(jsonString(strconv.FormatInt(Total(), 10)))
	b.WriteString(`}`)
	return b.String()
}

// ensureBuckets prepares the bucket map.
func ensureBuckets() {
	if buckets == nil {
		buckets = map[string]int64{
			AvailableBucket: 0,
			ReserveBucket:   0,
		}
	}
}

// appendUnique appends the value to the list when it is not there yet.
func appendUnique(list []string, value string) []string {
	if value == "" {
		panic("value must not be empty")
	}
	for _, item := range list {
		if item == value {
			return list
		}
	}
	return append(list, value)
}

// parseAmount reads an amount in ugnot, with an optional unit suffix.
func parseAmount(text string) (int64, bool) {
	trimmed := strings.TrimSpace(text)
	trimmed = strings.TrimSuffix(strings.TrimSuffix(trimmed, "ugnot"), "UGNOT")
	trimmed = strings.TrimSpace(trimmed)
	if trimmed == "" {
		return 0, false
	}
	amount, err := strconv.ParseInt(trimmed, 10, 64)
	if err != nil || amount <= 0 {
		return 0, false
	}
	return amount, true
}

// jsonString renders a string as a JSON string literal.
func jsonString(text string) string {
	var b strings.Builder
	b.WriteString(`"`)
	for _, r := range text {
		switch r {
		case '"':
			b.WriteString(`\"`)
		case '\\':
			b.WriteString(`\\`)
		case '\n':
			b.WriteString(`\n`)
		case '\r':
			b.WriteString(`\r`)
		case '\t':
			b.WriteString(`\t`)
		default:
			if r < 0x20 {
				const hex = "[REDACTED]abcdef"
				b.WriteByte(hex[(r>>4)&0xf])
				b.WriteByte(hex[r&0xf])
				continue
			}
			b.WriteRune(r)
		}
	}
	b.WriteString(`"`)
	return b.String()
}
