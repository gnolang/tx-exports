package splitpot

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

const (
	RealmPath     = "gno.land/r/nym-questhall001/splitpot"
	Denom         = "ugnot"
	TotalBPS      = int64(10000)
	MinDeposit    = int64(100000) // 0.1 GNOT
	MinRecipients = 1
	MaxRecipients = 10
	MaxNameLen    = 80
	MaxDescLen    = 360
)

// RecipientShare tracks one recipient's basis-point share and cumulative
// allocation inside a specific pot.
type RecipientShare struct {
	Address        address
	BPS            int64
	TotalAllocated int64
}

// Pot represents a named prize pool, revenue share, or expense splitter.
type Pot struct {
	ID           uint64
	Name         string
	Description  string
	Creator      address
	Shares       []*RecipientShare
	TotalFunded  int64
	DepositCount uint64
	Closed       bool
	CreatedAt    int64
	ClosedAt     int64
}

var (
	pots            = avl.NewTree() // potKey(id) -> *Pot
	balances        = avl.NewTree() // string(addr) -> int64 (claimable ugnot)
	withdrawnTotals = avl.NewTree() // string(addr) -> int64 (lifetime claimed ugnot)
	nextPotID       = uint64(1)
	totalVolume     int64
	totalWithdrawn  int64
	totalDeposits   uint64
)

// CreatePot creates a new named split pot with 1-10 unique recipients whose
// basis-point shares sum to exactly 10000 (100.00%).
// Optional initial ugnot funding attached to the transaction (>= 100000 ugnot)
// is immediately split across recipients' pull-withdrawal ledgers.
func CreatePot(cur realm, name, description string, recipients []string, bps []int64) uint64 {
	return createPotInternal(cur, name, description, recipients, bps)
}

// CreatePotCSV is a MsgCall / Adena / gnokey-friendly wrapper around CreatePot
// accepting comma-separated recipient addresses and basis points (e.g. "5000,5000").
func CreatePotCSV(cur realm, name, description, recipientsCSV, bpsCSV string) uint64 {
	rawRecs := strings.Split(recipientsCSV, ",")
	rawBPS := strings.Split(bpsCSV, ",")

	recipients := make([]string, 0, len(rawRecs))
	for _, r := range rawRecs {
		t := strings.TrimSpace(r)
		if t != "" {
			recipients = append(recipients, t)
		}
	}

	bps := make([]int64, 0, len(rawBPS))
	for _, b := range rawBPS {
		t := strings.TrimSpace(b)
		if t == "" {
			continue
		}
		v, err := strconv.ParseInt(t, 10, 64)
		if err != nil {
			panic("invalid bps integer: " + t)
		}
		bps = append(bps, v)
	}

	return createPotInternal(cur, name, description, recipients, bps)
}

func createPotInternal(cur realm, name, description string, recipients []string, bps []int64) uint64 {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("direct user call required")
	}
	caller := prev.Address()

	name = strings.TrimSpace(name)
	description = strings.TrimSpace(description)
	if name == "" {
		panic("pot name is required")
	}
	if len(name) > MaxNameLen {
		panic("pot name exceeds 80 characters")
	}
	if len(description) > MaxDescLen {
		panic("pot description exceeds 360 characters")
	}

	if len(recipients) < MinRecipients || len(recipients) > MaxRecipients {
		panic("recipients count must be between 1 and 10")
	}
	if len(recipients) != len(bps) {
		panic("recipients and bps length mismatch")
	}

	shares := make([]*RecipientShare, 0, len(recipients))
	var bpsSum int64
	for i := 0; i < len(recipients); i++ {
		raw := strings.TrimSpace(recipients[i])
		if raw == "" {
			panic("recipient address cannot be empty")
		}
		addr := address(raw)
		if !addr.IsValid() {
			panic("invalid recipient address: " + raw)
		}
		for j := 0; j < len(shares); j++ {
			if shares[j].Address == addr {
				panic("duplicate recipient address: " + raw)
			}
		}
		if bps[i] <= 0 {
			panic("bps must be positive")
		}
		bpsSum += bps[i]
		shares = append(shares, &RecipientShare{
			Address: addr,
			BPS:     bps[i],
		})
	}
	if bpsSum != TotalBPS {
		panic("bps must sum to 10000")
	}

	sent := unsafe.OriginSend()
	ugnotSent := validateSingleDenom(sent)
	if ugnotSent > 0 && ugnotSent < MinDeposit {
		panic("minimum deposit is 100000 ugnot")
	}

	id := nextPotID
	nextPotID++

	pot := &Pot{
		ID:          id,
		Name:        name,
		Description: description,
		Creator:     caller,
		Shares:      shares,
		CreatedAt:   time.Now().Unix(),
	}
	pots.Set(potKey(id), pot)

	chain.Emit(
		"PotCreated",
		"pot_id", strconv.FormatUint(id, 10),
		"creator", string(caller),
		"name", name,
		"recipients", strconv.Itoa(len(shares)),
	)

	if ugnotSent > 0 {
		allocateSplit(pot, ugnotSent, caller)
	}

	return id
}

// Deposit accepts >= 100000 ugnot from any direct caller into an open pot and
// deterministically credits each recipient's pull-withdrawal balance.
// Integer division dust (if any) is credited to the first recipient so every
// single ugnot is accounted for.
func Deposit(cur realm, potID uint64) int64 {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("direct user call required")
	}
	caller := prev.Address()

	pot := getPot(potID)
	if pot == nil {
		panic("pot not found")
	}
	if pot.Closed {
		panic("pot is closed")
	}

	sent := unsafe.OriginSend()
	amount := validateSingleDenom(sent)
	if amount < MinDeposit {
		panic("minimum deposit is 100000 ugnot")
	}

	allocateSplit(pot, amount, caller)
	return amount
}

// Withdraw transfers the caller's entire accumulated ugnot balance across all
// pots in one atomic Checks-Effects-Interactions transaction.
func Withdraw(cur realm) int64 {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("direct user call required")
	}
	caller := prev.Address()

	bal := getBalance(caller)
	if bal <= 0 {
		panic("nothing to withdraw")
	}

	// Checks-Effects-Interactions: clear ledger state BEFORE sending coins.
	balances.Remove(string(caller))
	totalWithdrawn += bal
	addWithdrawnTotal(caller, bal)

	realmBanker := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	realmBanker.SendCoins(cur.Address(), caller, chain.Coins{chain.NewCoin(Denom, bal)})

	chain.Emit(
		"Withdrawn",
		"recipient", string(caller),
		"amount", strconv.FormatInt(bal, 10),
		"denom", Denom,
	)

	return bal
}

// ClosePot prevents future deposits into a pot. Only the pot's creator may
// close it. Existing withdrawable recipient balances remain claimable forever.
func ClosePot(cur realm, potID uint64) {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("direct user call required")
	}
	caller := prev.Address()

	pot := getPot(potID)
	if pot == nil {
		panic("pot not found")
	}
	if pot.Creator != caller {
		panic("only pot creator can close")
	}
	if pot.Closed {
		panic("pot is already closed")
	}

	pot.Closed = true
	pot.ClosedAt = time.Now().Unix()

	chain.Emit(
		"PotClosed",
		"pot_id", strconv.FormatUint(potID, 10),
		"creator", string(caller),
	)
}

// GetBalance returns the current claimable ugnot balance for addr across all pots.
func GetBalance(addr string) int64 {
	trimmed := strings.TrimSpace(addr)
	if trimmed == "" {
		return 0
	}
	return getBalance(address(trimmed))
}

// GetWithdrawnTotal returns the lifetime claimed ugnot total for addr.
func GetWithdrawnTotal(addr string) int64 {
	trimmed := strings.TrimSpace(addr)
	if trimmed == "" {
		return 0
	}
	val := withdrawnTotals.Get(trimmed)
	if val == nil {
		return 0
	}
	return val.(int64)
}

// GetPotJSON returns a JSON representation of a single pot.
func GetPotJSON(potID uint64) string {
	pot := getPot(potID)
	if pot == nil {
		return `{"error":"pot not found"}`
	}
	var sb strings.Builder
	writePotJSON(&sb, pot)
	return sb.String()
}

// GetBoardJSON returns protocol stats, all pots, and current claimable balances as JSON.
func GetBoardJSON() string {
	var openCount uint64
	pots.Iterate("", "", func(_ string, v any) bool {
		p := v.(*Pot)
		if !p.Closed {
			openCount++
		}
		return false
	})

	var sb strings.Builder
	sb.WriteString(`{"protocol":"SplitPot","realm":"`)
	sb.WriteString(RealmPath)
	sb.WriteString(`","denom":"`)
	sb.WriteString(Denom)
	sb.WriteString(`","min_deposit":`)
	sb.WriteString(strconv.FormatInt(MinDeposit, 10))
	sb.WriteString(`,"pot_count":`)
	sb.WriteString(strconv.Itoa(pots.Size()))
	sb.WriteString(`,"open_pots":`)
	sb.WriteString(strconv.FormatUint(openCount, 10))
	sb.WriteString(`,"total_volume":`)
	sb.WriteString(strconv.FormatInt(totalVolume, 10))
	sb.WriteString(`,"total_withdrawn":`)
	sb.WriteString(strconv.FormatInt(totalWithdrawn, 10))
	sb.WriteString(`,"total_unclaimed":`)
	sb.WriteString(strconv.FormatInt(totalVolume-totalWithdrawn, 10))
	sb.WriteString(`,"total_deposits":`)
	sb.WriteString(strconv.FormatUint(totalDeposits, 10))

	sb.WriteString(`,"pots":[`)
	firstPot := true
	pots.Iterate("", "", func(_ string, v any) bool {
		if !firstPot {
			sb.WriteByte(',')
		}
		firstPot = false
		writePotJSON(&sb, v.(*Pot))
		return false
	})
	sb.WriteString(`],"balances":{`)
	firstBal := true
	balances.Iterate("", "", func(k string, v any) bool {
		amt := v.(int64)
		if amt <= 0 {
			return false
		}
		if !firstBal {
			sb.WriteByte(',')
		}
		firstBal = false
		sb.WriteByte('"')
		sb.WriteString(jsonEscape(k))
		sb.WriteString(`":`)
		sb.WriteString(strconv.FormatInt(amt, 10))
		return false
	})
	sb.WriteString(`}}`)
	return sb.String()
}

// Render serves human-readable Gno Markdown views for "", "pot/<id>", and "help".
func Render(path string) string {
	clean := strings.Trim(strings.TrimSpace(path), "/")
	if clean == "" {
		return renderHome()
	}
	if clean == "help" {
		return renderHelp()
	}
	if strings.HasPrefix(clean, "pot/") {
		idStr := strings.TrimPrefix(clean, "pot/")
		id, err := strconv.ParseUint(idStr, 10, 64)
		if err != nil || id == 0 {
			return renderNotFound(clean)
		}
		pot := getPot(id)
		if pot == nil {
			return renderNotFound(clean)
		}
		return renderPot(pot)
	}
	return renderNotFound(clean)
}

func renderHome() string {
	var openCount uint64
	pots.Iterate("", "", func(_ string, v any) bool {
		if !v.(*Pot).Closed {
			openCount++
		}
		return false
	})

	var sb strings.Builder
	sb.WriteString("# SplitPot — On-Chain Group Prize & Expense Splitter\n\n")
	sb.WriteString("Deterministic basis-point revenue, prize, and expense splitting on Gno.land using a zero-DoS pull-withdrawal vault.\n\n")
	sb.WriteString(ufmt.Sprintf(
		"**Protocol Summary:** %d Pots (%d Open) | **Total Volume:** %s (%d ugnot) | **Claimed:** %s | **Vault Unclaimed:** %s | [Help & CLI Guide](/r/nym-questhall001/splitpot:help)\n\n",
		pots.Size(),
		openCount,
		formatGNOT(totalVolume),
		totalVolume,
		formatGNOT(totalWithdrawn),
		formatGNOT(totalVolume-totalWithdrawn),
	))

	if pots.Size() == 0 {
		sb.WriteString("_No pots created yet. Call `CreatePot` to open the first group split pot._\n")
		return sb.String()
	}

	sb.WriteString("## Active & Closed Pots\n\n")
	sb.WriteString("| ID | Name | Status | Recipients | Deposits | Total Funded |\n")
	sb.WriteString("|---:|---|---|---:|---:|---:|\n")
	pots.Iterate("", "", func(_ string, v any) bool {
		p := v.(*Pot)
		status := "OPEN"
		if p.Closed {
			status = "CLOSED"
		}
		sb.WriteString(ufmt.Sprintf(
			"| #%d | [%s](/r/nym-questhall001/splitpot:pot/%d) | %s | %d | %d | %s |\n",
			p.ID,
			escapeMarkdownCell(p.Name),
			p.ID,
			status,
			len(p.Shares),
			p.DepositCount,
			formatGNOT(p.TotalFunded),
		))
		return false
	})

	sb.WriteString("\n---\n_Every single `ugnot` is accounted for: any integer division remainder is routed to recipient #1._\n")
	return sb.String()
}

func renderPot(pot *Pot) string {
	status := "OPEN"
	if pot.Closed {
		status = "CLOSED"
	}

	var sb strings.Builder
	sb.WriteString(ufmt.Sprintf("# Pot #%d: %s\n\n", pot.ID, pot.Name))
	sb.WriteString(ufmt.Sprintf("[← All Pots](/r/nym-questhall001/splitpot) | [Help & CLI](/r/nym-questhall001/splitpot:help)\n\n"))
	if pot.Description != "" {
		sb.WriteString(pot.Description + "\n\n")
	}

	sb.WriteString(ufmt.Sprintf(
		"- **Status:** %s\n- **Creator:** `%s`\n- **Total Funded:** %s (`%d ugnot`)\n- **Deposits:** %d\n\n",
		status,
		string(pot.Creator),
		formatGNOT(pot.TotalFunded),
		pot.TotalFunded,
		pot.DepositCount,
	))

	sb.WriteString("## Recipient Split Schedule\n\n")
	sb.WriteString("| # | Recipient | Share | BPS | Allocated (This Pot) | Total Claimable |\n")
	sb.WriteString("|---:|---|---:|---:|---:|---:|\n")
	for i, sh := range pot.Shares {
		claimable := getBalance(sh.Address)
		sb.WriteString(ufmt.Sprintf(
			"| %d | `%s` | %s | %d | %s (`%d`) | %s (`%d`) |\n",
			i+1,
			string(sh.Address),
			formatBPS(sh.BPS),
			sh.BPS,
			formatGNOT(sh.TotalAllocated),
			sh.TotalAllocated,
			formatGNOT(claimable),
			claimable,
		))
	}

	sb.WriteString("\n## CLI Quick Actions\n\n")
	if !pot.Closed {
		sb.WriteString("### Deposit 10 GNOT into this Pot\n```bash\n")
		sb.WriteString(ufmt.Sprintf(
			"gnokey maketx call -pkgpath %s -func Deposit -args %d -send 10000000ugnot -gas-fee 1000000ugnot -gas-wanted 5000000 -chainid onyx-1 -remote https://rpc.onyx.gno.land:443 <your-key>\n",
			RealmPath,
			pot.ID,
		))
		sb.WriteString("```\n\n")
	} else {
		sb.WriteString("_This pot is closed to new deposits. Existing balances remain claimable via `Withdraw`._\n\n")
	}

	sb.WriteString("### Withdraw Your Accumulated Balance\n```bash\n")
	sb.WriteString(ufmt.Sprintf(
		"gnokey maketx call -pkgpath %s -func Withdraw -gas-fee 1000000ugnot -gas-wanted 5000000 -chainid onyx-1 -remote https://rpc.onyx.gno.land:443 <your-key>\n",
		RealmPath,
	))
	sb.WriteString("```\n")
	return sb.String()
}

func renderHelp() string {
	var sb strings.Builder
	sb.WriteString("# SplitPot — Help & Protocol Specification\n\n")
	sb.WriteString("[← Back to All Pots](/r/nym-questhall001/splitpot)\n\n")
	sb.WriteString("## How SplitPot Works\n\n")
	sb.WriteString("1. **Create a Pot (`CreatePot`)**: Define 1 to 10 unique recipient addresses and positive basis-point shares (`bps`) summing to exactly `10000` (100.00%). Optional initial `ugnot` (`>= 100000 ugnot`) is split immediately.\n")
	sb.WriteString("2. **Fund Anytime (`Deposit`)**: Anyone can deposit `>= 100000 ugnot` into any open pot. Each deposit deterministically credits recipients' on-chain pull balances.\n")
	sb.WriteString("3. **Pull-Over-Push Withdrawals (`Withdraw`)**: Recipients withdraw their cumulative `ugnot` across all pots in one Checks-Effects-Interactions transaction, eliminating push-loop DoS risk.\n")
	sb.WriteString("4. **Exact Dust Accounting**: Any integer division remainder (`amount - sum(floor_shares)`) is automatically awarded to Recipient #1 so zero `ugnot` is ever stranded in the vault.\n")
	sb.WriteString("5. **Safe Closure (`ClosePot`)**: Only the pot creator can close a pot to future deposits. Unclaimed balances remain permanently withdrawable.\n\n")
	sb.WriteString("## Exported Functions\n\n")
	sb.WriteString("- `CreatePot(cur realm, name, description string, recipients []string, bps []int64) uint64`\n")
	sb.WriteString("- `CreatePotCSV(cur realm, name, description, recipientsCSV, bpsCSV string) uint64`\n")
	sb.WriteString("- `Deposit(cur realm, potID uint64) int64`\n")
	sb.WriteString("- `Withdraw(cur realm) int64`\n")
	sb.WriteString("- `ClosePot(cur realm, potID uint64)`\n")
	sb.WriteString("- `GetPotJSON(potID uint64) string`\n")
	sb.WriteString("- `GetBoardJSON() string`\n")
	sb.WriteString("- `GetBalance(addr string) int64`\n")
	sb.WriteString("- `Render(path string) string`\n")
	return sb.String()
}

func renderNotFound(path string) string {
	return ufmt.Sprintf(
		"# SplitPot — Page Not Found\n\nUnknown route: `%s`\n\n- [View All Pots](/r/nym-questhall001/splitpot)\n- [Protocol Help](/r/nym-questhall001/splitpot:help)\n",
		path,
	)
}

func allocateSplit(pot *Pot, amount int64, depositor address) {
	n := len(pot.Shares)
	allocations := make([]int64, n)
	var distributed int64

	for i, sh := range pot.Shares {
		// Overflow-safe exact floor division: floor(amount * bps / 10000)
		part := (amount/TotalBPS)*sh.BPS + ((amount%TotalBPS)*sh.BPS)/TotalBPS
		allocations[i] = part
		distributed += part
	}

	dust := amount - distributed
	if dust > 0 {
		allocations[0] += dust
	}

	for i, sh := range pot.Shares {
		if allocations[i] > 0 {
			sh.TotalAllocated += allocations[i]
			creditBalance(sh.Address, allocations[i])
		}
	}

	pot.TotalFunded += amount
	pot.DepositCount++
	totalVolume += amount
	totalDeposits++

	chain.Emit(
		"PotDeposited",
		"pot_id", strconv.FormatUint(pot.ID, 10),
		"depositor", string(depositor),
		"amount", strconv.FormatInt(amount, 10),
		"dust", strconv.FormatInt(dust, 10),
	)
}

func validateSingleDenom(sent chain.Coins) int64 {
	var ugnot int64
	for _, c := range sent {
		if c.Amount < 0 {
			panic("invalid negative coin amount")
		}
		if c.Amount == 0 {
			continue
		}
		if c.Denom != Denom {
			panic("only ugnot is accepted")
		}
		ugnot += c.Amount
	}
	return ugnot
}

func getPot(potID uint64) *Pot {
	if potID == 0 {
		return nil
	}
	val := pots.Get(potKey(potID))
	if val == nil {
		return nil
	}
	return val.(*Pot)
}

func getBalance(addr address) int64 {
	val := balances.Get(string(addr))
	if val == nil {
		return 0
	}
	return val.(int64)
}

func creditBalance(addr address, delta int64) {
	if delta <= 0 {
		return
	}
	cur := getBalance(addr)
	balances.Set(string(addr), cur+delta)
}

func addWithdrawnTotal(addr address, delta int64) {
	if delta <= 0 {
		return
	}
	key := string(addr)
	var cur int64
	if val := withdrawnTotals.Get(key); val != nil {
		cur = val.(int64)
	}
	withdrawnTotals.Set(key, cur+delta)
}

func potKey(id uint64) string {
	s := strconv.FormatUint(id, 10)
	if len(s) >= 20 {
		return s
	}
	return strings.Repeat("0", 20-len(s)) + s
}

func writePotJSON(sb *strings.Builder, p *Pot) {
	sb.WriteString(`{"id":`)
	sb.WriteString(strconv.FormatUint(p.ID, 10))
	sb.WriteString(`,"name":"`)
	sb.WriteString(jsonEscape(p.Name))
	sb.WriteString(`","description":"`)
	sb.WriteString(jsonEscape(p.Description))
	sb.WriteString(`","creator":"`)
	sb.WriteString(jsonEscape(string(p.Creator)))
	sb.WriteString(`","total_funded":`)
	sb.WriteString(strconv.FormatInt(p.TotalFunded, 10))
	sb.WriteString(`,"deposit_count":`)
	sb.WriteString(strconv.FormatUint(p.DepositCount, 10))
	sb.WriteString(`,"closed":`)
	if p.Closed {
		sb.WriteString("true")
	} else {
		sb.WriteString("false")
	}
	sb.WriteString(`,"created_at":`)
	sb.WriteString(strconv.FormatInt(p.CreatedAt, 10))
	sb.WriteString(`,"closed_at":`)
	sb.WriteString(strconv.FormatInt(p.ClosedAt, 10))
	sb.WriteString(`,"recipients":[`)
	for i, sh := range p.Shares {
		if i > 0 {
			sb.WriteByte(',')
		}
		sb.WriteString(`{"address":"`)
		sb.WriteString(jsonEscape(string(sh.Address)))
		sb.WriteString(`","bps":`)
		sb.WriteString(strconv.FormatInt(sh.BPS, 10))
		sb.WriteString(`,"total_allocated":`)
		sb.WriteString(strconv.FormatInt(sh.TotalAllocated, 10))
		sb.WriteString(`,"withdrawable_balance":`)
		sb.WriteString(strconv.FormatInt(getBalance(sh.Address), 10))
		sb.WriteByte('}')
	}
	sb.WriteString(`]}`)
}

func jsonEscape(s string) string {
	var sb strings.Builder
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch c {
		case '"':
			sb.WriteString(`\"`)
		case '\\':
			sb.WriteString(`\\`)
		case '\n':
			sb.WriteString(`\n`)
		case '\r':
			sb.WriteString(`\r`)
		case '\t':
			sb.WriteString(`\t`)
		default:
			if c < 0x20 {
				sb.WriteString(`\u00`)
				const hex = "0123456789abcdef"
				sb.WriteByte(hex[c>>4])
				sb.WriteByte(hex[c&0x0f])
			} else {
				sb.WriteByte(c)
			}
		}
	}
	return sb.String()
}

func escapeMarkdownCell(s string) string {
	s = strings.ReplaceAll(s, "|", `\|`)
	s = strings.ReplaceAll(s, "\n", " ")
	return s
}

func formatBPS(bps int64) string {
	whole := bps / 100
	frac := bps % 100
	if frac < 10 {
		return ufmt.Sprintf("%d.0%d%%", whole, frac)
	}
	return ufmt.Sprintf("%d.%d%%", whole, frac)
}

func formatGNOT(ugnot int64) string {
	neg := ""
	if ugnot < 0 {
		neg = "-"
		ugnot = -ugnot
	}
	whole := ugnot / 1000000
	frac := ugnot % 1000000
	if frac == 0 {
		return ufmt.Sprintf("%s%d GNOT", neg, whole)
	}
	fracStr := strconv.FormatInt(frac, 10)
	if len(fracStr) < 6 {
		fracStr = strings.Repeat("0", 6-len(fracStr)) + fracStr
	}
	fracStr = strings.TrimRight(fracStr, "0")
	return ufmt.Sprintf("%s%d.%s GNOT", neg, whole, fracStr)
}
