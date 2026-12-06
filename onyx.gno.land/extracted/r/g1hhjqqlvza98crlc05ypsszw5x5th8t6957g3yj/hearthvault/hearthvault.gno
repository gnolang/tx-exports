// Package hearthvault is a multisig treasury vault realm for Gno.land.
//
// A vault is a shared treasury owned by a fixed set of addresses. Real
// ugnot coins are custodied by this realm's address; the realm keeps an
// internal per-vault ledger so several independent vaults can share one
// deployment without mixing funds. Money only leaves a vault when a
// transfer proposal collects at least `threshold` distinct owner
// approvals, at which point it executes immediately.
//
// Lifecycle:
//   CreateVault -> Deposit (anyone) -> Propose (owner) -> Approve (owners)
//   -> auto-execute at threshold. A proposer can CancelProposal any time
//   before execution.
package hearthvault

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
)

// Vault is one shared treasury.
type Vault struct {
	ID        uint64
	Name      string
	Owners    []address
	Threshold int64
	Balance   int64 // ugnot, internal ledger; coins sit at the realm address
	CreatedBy address
}

// Proposal is a requested transfer out of a vault.
type Proposal struct {
	ID        uint64
	VaultID   uint64
	Proposer  address
	To        address
	Amount    int64 // ugnot
	Memo      string
	Approvals []address
	Executed  bool
	Cancelled bool
}

var (
	vaults    []*Vault
	proposals []*Proposal
)

const (
	denom        = "ugnot"
	maxNameLen   = 64
	maxMemoLen   = 140
	maxOwners    = 32
	zeroAddress  = address("")
)

// ---------- helpers ----------

func getVault(id uint64) *Vault {
	if id == 0 || id > uint64(len(vaults)) {
		panic("vault not found")
	}
	return vaults[id-1]
}

func getProposal(id uint64) *Proposal {
	if id == 0 || id > uint64(len(proposals)) {
		panic("proposal not found")
	}
	return proposals[id-1]
}

func isOwner(v *Vault, a address) bool {
	for _, o := range v.Owners {
		if o == a {
			return true
		}
	}
	return false
}

func hasApproved(p *Proposal, a address) bool {
	for _, o := range p.Approvals {
		if o == a {
			return true
		}
	}
	return false
}

// parseOwners parses a comma-separated list of bech32 addresses.
// The caller is always added (first) if not already present.
func parseOwners(cur realm, ownersStr string) []address {
	caller := cur.Previous().Address()
	owners := []address{caller}
	seen := map[address]bool{caller: true}

	if strings.TrimSpace(ownersStr) != "" {
		for _, part := range strings.Split(ownersStr, ",") {
			part = strings.TrimSpace(part)
			if part == "" {
				continue
			}
			if !strings.HasPrefix(part, "g1") || len(part) < 38 || len(part) > 64 {
				panic("invalid owner address: " + part)
			}
			a := address(part)
			if !seen[a] {
				seen[a] = true
				owners = append(owners, a)
			}
		}
	}
	if len(owners) > maxOwners {
		panic("too many owners")
	}
	return owners
}

// tryExecute executes p if it has reached the vault's threshold.
// It panics if the threshold is reached but the vault balance no longer
// covers the amount (e.g. an earlier proposal spent the funds), so the
// final approver gets a loud failure instead of a silently stuck proposal;
// the approval can be retried after a new deposit.
func tryExecute(cur realm, v *Vault, p *Proposal) {
	if p.Executed || p.Cancelled {
		return
	}
	if int64(len(p.Approvals)) < v.Threshold {
		return
	}
	if v.Balance < p.Amount {
		panic("vault balance no longer covers this proposal; deposit more funds and retry the approval")
	}
	v.Balance -= p.Amount
	p.Executed = true
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), p.To, chain.NewCoins(chain.NewCoin(denom, p.Amount)))
}

// ---------- public functions ----------

// CreateVault creates a new vault. ownersStr is a comma-separated list of
// additional owner addresses (the caller is always an owner). threshold is
// the number of distinct owner approvals a proposal needs to execute.
// Returns the new vault ID.
func CreateVault(cur realm, name string, ownersStr string, threshold int64) uint64 {
	name = strings.TrimSpace(name)
	if len(name) == 0 || len(name) > maxNameLen {
		panic("name must be 1-64 characters")
	}
	owners := parseOwners(cur, ownersStr)
	if threshold < 1 || threshold > int64(len(owners)) {
		panic("threshold must be between 1 and the number of owners")
	}
	v := &Vault{
		ID:        uint64(len(vaults)) + 1,
		Name:      name,
		Owners:    owners,
		Threshold: threshold,
		CreatedBy: cur.Previous().Address(),
	}
	vaults = append(vaults, v)
	return v.ID
}

// Deposit credits the ugnot sent with this call to a vault's ledger.
// Anyone may deposit. Only ugnot is accepted.
func Deposit(cur realm, vaultID uint64) {
	if !cur.Previous().IsUserCall() {
		panic("only user-call (maketx call) accepted")
	}
	v := getVault(vaultID)
	sent := unsafe.OriginSend()
	var amt int64
	for _, c := range sent {
		if c.Denom != denom {
			panic("only ugnot deposits are accepted")
		}
		amt += c.Amount
	}
	if amt <= 0 {
		panic("no ugnot sent with this call")
	}
	v.Balance += amt
}

// Propose creates a transfer proposal. The proposer must be a vault owner,
// and proposing counts as the proposer's approval, so a threshold-1 vault
// executes immediately. Returns the new proposal ID.
func Propose(cur realm, vaultID uint64, to address, amount int64, memo string) uint64 {
	v := getVault(vaultID)
	caller := cur.Previous().Address()
	if !isOwner(v, caller) {
		panic("only vault owners can propose")
	}
	if to == zeroAddress {
		panic("recipient address is empty")
	}
	if amount <= 0 {
		panic("amount must be positive")
	}
	if amount > v.Balance {
		panic("amount exceeds vault balance")
	}
	if len(memo) > maxMemoLen {
		panic("memo too long (max 140 characters)")
	}
	p := &Proposal{
		ID:        uint64(len(proposals)) + 1,
		VaultID:   vaultID,
		Proposer:  caller,
		To:        to,
		Amount:    amount,
		Memo:      memo,
		Approvals: []address{caller},
	}
	proposals = append(proposals, p)
	tryExecute(cur, v, p)
	return p.ID
}

// Approve records the caller's approval of a proposal. The caller must be
// an owner of the proposal's vault and may approve only once. When the
// approval count reaches the vault threshold, the transfer executes in
// the same transaction.
func Approve(cur realm, proposalID uint64) {
	p := getProposal(proposalID)
	if p.Executed {
		panic("proposal already executed")
	}
	if p.Cancelled {
		panic("proposal already cancelled")
	}
	v := getVault(p.VaultID)
	caller := cur.Previous().Address()
	if !isOwner(v, caller) {
		panic("only vault owners can approve")
	}
	if hasApproved(p, caller) {
		panic("caller has already approved this proposal")
	}
	// If this approval would reach the threshold, verify the funds are
	// still there BEFORE recording the approval, so a failed execution
	// attempt never consumes an approval.
	if int64(len(p.Approvals))+1 >= v.Threshold && v.Balance < p.Amount {
		panic("vault balance no longer covers this proposal; deposit more funds and retry the approval")
	}
	p.Approvals = append(p.Approvals, caller)
	tryExecute(cur, v, p)
}

// CancelProposal cancels a proposal. Only its proposer can cancel, and
// only before execution.
func CancelProposal(cur realm, proposalID uint64) {
	p := getProposal(proposalID)
	if p.Executed {
		panic("proposal already executed")
	}
	if p.Cancelled {
		panic("proposal already cancelled")
	}
	if cur.Previous().Address() != p.Proposer {
		panic("only the proposer can cancel this proposal")
	}
	p.Cancelled = true
}

// ---------- getters ----------

func VaultCount() int64 {
	return int64(len(vaults))
}

func ProposalCount() int64 {
	return int64(len(proposals))
}

// VaultBalance returns the vault's internal ugnot ledger balance.
func VaultBalance(vaultID uint64) int64 {
	return getVault(vaultID).Balance
}

// ProposalStatus returns "open", "executed" or "cancelled".
func ProposalStatus(proposalID uint64) string {
	p := getProposal(proposalID)
	switch {
	case p.Executed:
		return "executed"
	case p.Cancelled:
		return "cancelled"
	default:
		return "open"
	}
}

// FormatGNOT renders a ugnot amount as a GNOT string, e.g. 1500000 -> "1.5 GNOT".
func FormatGNOT(ugnot int64) string {
	whole := ugnot / 1_000_000
	frac := ugnot % 1_000_000
	if frac == 0 {
		return strconv.FormatInt(whole, 10) + " GNOT"
	}
	fracStr := strconv.FormatInt(frac+1_000_000, 10)[1:]
	fracStr = strings.TrimRight(fracStr, "0")
	return strconv.FormatInt(whole, 10) + "." + fracStr + " GNOT"
}
