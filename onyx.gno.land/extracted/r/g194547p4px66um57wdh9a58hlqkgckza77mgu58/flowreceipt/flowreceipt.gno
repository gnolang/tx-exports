// Package flowreceipt wraps transferable Flowrail payment streams into canonical
// GRC721 Stream Receipt NFTs (gno.land/p/nt/grc721/v0), turning irrevocable
// future vesting cashflows into composable, tradable, and collateralizable
// DeFi primitives on Gno.land.
//
// Security design:
//   - Atomic Operator Pull-Wrap: caller authorizes VaultAddress() via
//     `flowrail.ApproveOperator(streamID, flowreceipt.VaultAddress())`, then calls
//     `flowreceipt.Wrap(streamID)` which atomically executes `TransferStreamFrom`
//     and mints the NFT strictly to `caller` — eliminating stale-intent hijacks
//     and front-running by construction.
//   - Zero Zombie NFTs: UnwrapStream settles any remaining withdrawable balance
//     to the NFT owner, burns the NFT (CEI), and transfers stream custody back
//     when active/paused (or cleanly closes/burns when already depleted/canceled).
package flowreceipt

import (
	"chain"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g194547p4px66um57wdh9a58hlqkgckza77mgu58/flowcurve/v2"
	"gno.land/p/moul/mdtable/v0"
	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/grc721/v0"
	"gno.land/p/nt/seqid/v0"
	"gno.land/p/nt/ufmt/v0"
	"gno.land/r/g194547p4px66um57wdh9a58hlqkgckza77mgu58/flowrail/v3"
)

var (
	vaultAddr    address
	vaultPkgPath string
	token        *grc721.Token
	ledger       *grc721.PrivateLedger
	callerTeller grc721.Teller
	wrappedIDs   = avl.NewTree() // paddedStreamID -> uint64
)

func init(cur realm) {
	vaultAddr = cur.Address()
	vaultPkgPath = cur.PkgPath()
	token, ledger = grc721.NewToken("Flowrail Stream Receipt", "FLOWREC", seqid.ID(1), cur)
	callerTeller = ledger.CallerTeller()
}

func padID(id uint64) string {
	raw := strconv.FormatUint(id, 10)
	if len(raw) >= 20 {
		return raw
	}
	return strings.Repeat("0", 20-len(raw)) + raw
}

func tokenIDFor(streamID uint64) grc721.TokenID {
	return grc721.TokenID(strconv.FormatUint(streamID, 10))
}

// VaultAddress returns the receipt realm custody address authorized via flowrail.ApproveOperator.
func VaultAddress() address {
	return vaultAddr
}

// Token returns the canonical read-only GRC721 token handle for marketplace/DeFi integrations.
func Token() *grc721.Token {
	return token
}

// Wrap atomically pulls recipient custody of `streamID` from `caller` into VaultAddress()
// using `flowrail.TransferStreamFrom` (requires prior `flowrail.ApproveOperator(streamID, VaultAddress())`)
// and mints canonical GRC721 Receipt NFT `#streamID` strictly to `caller`.
func Wrap(cur realm, streamID uint64) grc721.TokenID {
	caller := cur.Previous().Address()
	if !caller.IsValid() {
		panic("flowreceipt: invalid caller")
	}

	// Atomically pull stream custody from caller -> vaultAddr (front-run impossible).
	flowrail.TransferStreamFrom(cross(cur), streamID, caller, vaultAddr)

	tid := tokenIDFor(streamID)
	if err := ledger.Mint(caller, tid); err != nil {
		panic("flowreceipt: mint failed: " + err.Error())
	}
	wrappedIDs.Set(padID(streamID), streamID)

	chain.Emit(
		"StreamWrapped",
		"stream_id", strconv.FormatUint(streamID, 10),
		"token_id", tid.String(),
		"owner", caller.String(),
		"collateral_grade", strconv.FormatBool(IsCollateralGrade(streamID)),
	)
	return tid
}

// ClaimToOwner pulls all currently withdrawable funds from the wrapped Flowrail
// stream and routes them directly to the current GRC721 Receipt NFT owner.
// Permissionless: either the NFT owner or any keeper/lending vault can trigger it.
func ClaimToOwner(cur realm, streamID uint64) int64 {
	tid := tokenIDFor(streamID)
	owner, err := token.OwnerOf(tid)
	if err != nil {
		panic("flowreceipt: stream is not wrapped")
	}
	withdrawn := flowrail.WithdrawTo(cross(cur), streamID, 0, owner)
	chain.Emit(
		"ReceiptClaimed",
		"stream_id", strconv.FormatUint(streamID, 10),
		"owner", owner.String(),
		"amount", strconv.FormatInt(withdrawn, 10),
	)
	return withdrawn
}

// UnwrapStream settles any currently withdrawable balance directly to the NFT owner,
// burns GRC721 Receipt NFT `#streamID`, and returns direct Flowrail stream custody
// to `owner` (if still active/paused and `owner != s.Sender`).
// If the underlying stream is already depleted or canceled (after settling Pull-Safe
// vested balance), the NFT burns cleanly with zero zombie NFTs left behind.
// If the stream's original Sender purchased the NFT while still active/paused,
// `UnwrapStream` requires either transferring the NFT to a non-sender address or
// waiting until depletion/cancellation so `flowrail` recipient != sender invariant holds.
func UnwrapStream(cur realm, streamID uint64) {
	caller := cur.Previous().Address()
	tid := tokenIDFor(streamID)
	owner, err := token.OwnerOf(tid)
	if err != nil {
		panic("flowreceipt: stream is not wrapped")
	}
	if caller != owner {
		panic("flowreceipt: only current receipt NFT owner can unwrap")
	}

	s := flowrail.GetStream(streamID)
	now := time.Now().Unix()

	// Settle any pending withdrawable funds (including Pull-Safe Canceled vested funds!) directly to owner.
	if s.WithdrawableAt(now) > 0 {
		flowrail.WithdrawTo(cross(cur), streamID, 0, owner)
		s = flowrail.GetStream(streamID)
	}

	isOpen := s.Status == flowrail.StatusActive || s.Status == flowrail.StatusPaused
	if isOpen && owner == s.Sender {
		panic("flowreceipt: original sender cannot hold active stream as recipient; transfer NFT or cancel/deplete first")
	}

	// Burn NFT BEFORE external TransferStream interaction (CEI).
	if err := ledger.Burn(tid); err != nil {
		panic("flowreceipt: burn failed: " + err.Error())
	}
	wrappedIDs.Remove(padID(streamID))

	if isOpen {
		flowrail.TransferStream(cross(cur), streamID, owner)
	}

	chain.Emit(
		"StreamUnwrapped",
		"stream_id", strconv.FormatUint(streamID, 10),
		"owner", owner.String(),
		"returned_active", strconv.FormatBool(isOpen),
	)
}

// IsCollateralGrade returns true ONLY if the stream is genuinely wrapped in this
// receipt vault and meets strict AAA DeFi collateral invariants:
//   1. Wrapped in this vault (valid NFT owner & stream Recipient == vaultAddr)
//   2. Active with positive remaining locked custody
//   3. Irrevocable (!Cancelable or CancelDeadline has already passed)
//   4. Unfreezable (!Pausable — sender cannot indefinitely halt vesting)
//   5. Deterministic unlocks (for CurveTranche, every approval-gated tranche is already approved)
func IsCollateralGrade(streamID uint64) bool {
	owner, err := token.OwnerOf(tokenIDFor(streamID))
	if err != nil || !owner.IsValid() {
		return false
	}
	s := flowrail.GetStream(streamID)
	if s.Recipient != vaultAddr || s.Status != flowrail.StatusActive || s.RemainingLocked() <= 0 {
		return false
	}
	if s.Pausable {
		return false
	}
	if s.Cancelable && !(s.CancelDeadline > 0 && time.Now().Unix() > s.CancelDeadline) {
		return false
	}
	if s.Spec.Kind == flowcurve.CurveTranche {
		for _, tr := range s.Spec.Tranches {
			if tr.RequireApproval && !tr.Approved {
				return false
			}
		}
	}
	return true
}

// EstimateCollateralNPV computes the deterministic on-chain Net Present Value of
// a wrapped AAA Receipt NFT at annual discount rate `discountBps` (e.g. 1000 = 10% APR)
// using pure integer fixed-point math (`flowcurve.DiscountedNPV`, zero floats).
// Returns a zero quote if the stream does not pass all 5 `IsCollateralGrade` invariants.
func EstimateCollateralNPV(streamID uint64, discountBps int64) flowcurve.NPVQuote {
	if !IsCollateralGrade(streamID) {
		return flowcurve.NPVQuote{}
	}
	s := flowrail.GetStream(streamID)
	return flowcurve.DiscountedNPV(s.Spec, time.Now().Unix(), s.Withdrawn, discountBps)
}

// EstimateCollateralNPVJSON returns the on-chain NPV bond valuation as deterministic JSON.
func EstimateCollateralNPVJSON(streamID uint64, discountBps int64) string {
	q := EstimateCollateralNPV(streamID, discountBps)
	return ufmt.Sprintf(
		`{"streamId":%d,"collateralGrade":%t,"discountBps":%d,"remainingLocked":"%d","claimableNow":"%d","futureCashflow":"%d","futureNpv":"%d","totalNpv":"%d","haircutBps":%d}`,
		streamID, IsCollateralGrade(streamID), discountBps,
		q.RemainingLocked, q.ClaimableNow, q.FutureCashflow, q.FutureNPV, q.TotalNPV, q.HaircutBps,
	)
}

// GetVaultStateJSON returns the complete GRC721 Stream Receipt Vault state with live
// on-chain NPV quotes at `discountBps` (e.g. 1000 = 10% APR) for SDK/Web clients.
func GetVaultStateJSON(discountBps int64) string {
	now := time.Now().Unix()
	var rb strings.Builder
	rb.WriteByte('[')
	first := true
	wrappedIDs.ReverseIterate("", "", func(_ string, val any) bool {
		sid := val.(uint64)
		s := flowrail.GetStream(sid)
		owner, _ := token.OwnerOf(tokenIDFor(sid))
		aaa := IsCollateralGrade(sid)
		q := EstimateCollateralNPV(sid, discountBps)
		if !first {
			rb.WriteByte(',')
		}
		first = false
		rb.WriteString(ufmt.Sprintf(
			`{"streamId":%d,"tokenId":"%d","owner":"%s","symbol":"%s","decimals":%d,"collateralGrade":%t,"remainingLocked":"%d","claimableNow":"%d","totalNpv":"%d","haircutBps":%d,"statusName":"%s"}`,
			sid, sid, owner.String(), s.Symbol, s.Decimals, aaa,
			s.RemainingLocked(), s.WithdrawableAt(now), q.TotalNPV, q.HaircutBps, s.Status.String(),
		))
		return false
	})
	rb.WriteByte(']')

	return ufmt.Sprintf(
		`{"vaultAddr":"%s","vaultPkgPath":"%s","totalSupply":%d,"discountBps":%d,"receipts":%s}`,
		vaultAddr.String(), vaultPkgPath, token.TotalSupply(), discountBps, rb.String(),
	)
}

// ---- Standard GRC721 Entrypoints (Marketplace & DeFi Compatible) ----

func OwnerOf(tid grc721.TokenID) address {
	owner, err := token.OwnerOf(tid)
	if err != nil {
		panic(err.Error())
	}
	return owner
}

func BalanceOf(owner address) int64 {
	bal, err := token.BalanceOf(owner)
	if err != nil {
		panic(err.Error())
	}
	return bal
}

func TotalSupply() int64 {
	return token.TotalSupply()
}

func Approve(cur realm, to address, tid grc721.TokenID) {
	if err := callerTeller.Approve(0, cur, to, tid); err != nil {
		panic(err.Error())
	}
}

func SetApprovalForAll(cur realm, operator address, approved bool) {
	if err := callerTeller.SetApprovalForAll(0, cur, operator, approved); err != nil {
		panic(err.Error())
	}
}

func TransferFrom(cur realm, from, to address, tid grc721.TokenID) {
	if err := callerTeller.TransferFrom(0, cur, from, to, tid); err != nil {
		panic(err.Error())
	}
}

func Render(_ string) string {
	var b strings.Builder
	b.WriteString("# Flowrail Stream Receipt Vault (GRC721 — `$FLOWREC`)\n\n")
	b.WriteString("Wraps transferable **Flowrail** payment streams atomically via `ApproveOperator` + `Wrap` into canonical `p/nt/grc721/v0` Receipt NFTs so future vesting cashflows can be traded or pledged as DeFi lending collateral.\n\n")
	b.WriteString(ufmt.Sprintf(
		"**Vault Address:** `%s` | **Wrapped Receipt Supply:** `%d` | **NFT Standard:** `gno.land/p/nt/grc721/v0`\n\n",
		vaultAddr.String(), token.TotalSupply(),
	))

	if token.TotalSupply() == 0 {
		b.WriteString("_No wrapped stream receipts yet._\n")
		return b.String()
	}

	now := time.Now().Unix()
	flowrailWebPath := "/" + strings.TrimPrefix(flowrail.RealmPkgPath(), "gno.land/")
	tbl := mdtable.Table{
		Headers: []string{"Token / Stream", "Asset", "Collateral Grade", "Owner", "Remaining Locked", "NPV @ 10% APR", "Claimable Now", "Actions"},
	}
	wrappedIDs.ReverseIterate("", "", func(_ string, val any) bool {
		sid := val.(uint64)
		s := flowrail.GetStream(sid)
		owner, _ := token.OwnerOf(tokenIDFor(sid))
		grade := "REVOCABLE"
		npvLabel := "N/A (Non-AAA)"
		if IsCollateralGrade(sid) {
			grade = "AAA IRREVOCABLE"
			q := EstimateCollateralNPV(sid, 1000)
			npvLabel = ufmt.Sprintf("%d (-%d.%02d%%)", q.TotalNPV, q.HaircutBps/100, q.HaircutBps%100)
		}
		idStr := strconv.FormatUint(sid, 10)
		claimURL := txlink.NewLink("ClaimToOwner").AddArgs("streamID", idStr).URL()
		unwrapURL := txlink.NewLink("UnwrapStream").AddArgs("streamID", idStr).URL()
		tbl.Append([]string{
			ufmt.Sprintf("[FLOWREC #%s](%s:stream/%s)", idStr, flowrailWebPath, idStr),
			s.Symbol,
			grade,
			owner.String()[:12] + "...",
			strconv.FormatInt(s.RemainingLocked(), 10),
			npvLabel,
			strconv.FormatInt(s.WithdrawableAt(now), 10),
			ufmt.Sprintf("[Claim](%s) · [Unwrap](%s)", claimURL, unwrapURL),
		})
		return false
	})
	b.WriteString(tbl.String())
	b.WriteString("\n")
	return b.String()
}
