// Package flowgraph implements an Unruggable Open-Source Dependency DAG Royalty
// Waterfall on Flowrail (`SplitStream` + `TransferStream`).
//
// Security invariants:
//   - Cycle-free DAG by topological construction (every dependency ID < new ID).
//   - Immutable charters (`Locked == true`) prevent post-grant maintainer rug pulls.
//   - MaxSplitLeaves (<= 4) enforced at registration time to match flowrail.MaxSplitDepth.
//   - Actual balance-delta distribution guarantees 0 ugnot/GRC20 trapped in routerAddr
//     (handles len(leaves)==1 and len(leaves)>=2 cleanly).
package flowgraph

import (
	"chain"
	"chain/banker"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g194547p4px66um57wdh9a58hlqkgckza77mgu58/flowcurve/v2"
	"gno.land/p/moul/mdtable/v0"
	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
	"gno.land/r/g194547p4px66um57wdh9a58hlqkgckza77mgu58/flowrail/v3"
	"gno.land/r/nt/grc20reg/v0"
)

const (
	BpsScale       int64 = 10_000
	MaxDirectDeps  int   = 6
	MaxSplitLeaves int   = 4 // Matches flowrail.MaxSplitDepth=3 (3 splits + 1 transfer = 4 streams)
)

type DepEdge struct {
	CharterID uint64
	PkgPath   string
	ShareBps  int64
}

type Charter struct {
	ID           uint64
	PkgPath      string
	Title        string
	Maintainer   address
	Creator      address
	Deps         []DepEdge
	Locked       bool
	CreatedAt    int64
	CascadeCount int
}

type LeafShare struct {
	PkgPath   string
	Recipient address
	ShareBps  int64
}

type LeafStream struct {
	PkgPath   string
	Recipient address
	ShareBps  int64
	StreamID  uint64
	Amount    int64
}

type CascadeRecord struct {
	ID           uint64
	CharterID    uint64
	RootPkgPath  string
	RootStreamID uint64
	AssetKey     string
	Symbol       string
	TotalAmount  int64
	Leaves       []LeafStream
	ExecutedAt   int64
}

var (
	routerAddr     address
	routerPkgPath  string
	charters       = avl.NewTree() // paddedID -> *Charter
	pkgToCharter   = avl.NewTree() // pkgPath -> uint64
	cascades       = avl.NewTree() // paddedID -> *CascadeRecord
	streamUsed     = avl.NewTree() // paddedStreamID -> bool
	nextCharterID  uint64
	nextCascadeID  uint64
	reentrancyLock bool
)

func init(cur realm) {
	routerAddr = cur.Address()
	routerPkgPath = cur.PkgPath()
}

func enterGuard() {
	if reentrancyLock {
		panic("flowgraph: reentrant call")
	}
	reentrancyLock = true
}

func exitGuard() { reentrancyLock = false }

func padID(id uint64) string {
	raw := strconv.FormatUint(id, 10)
	if len(raw) >= 20 {
		return raw
	}
	return strings.Repeat("0", 20-len(raw)) + raw
}

func escapeJSON(s string) string {
	s = strings.ReplaceAll(s, `\`, `\\`)
	s = strings.ReplaceAll(s, `"`, `\"`)
	s = strings.ReplaceAll(s, "\n", `\n`)
	s = strings.ReplaceAll(s, "\r", "")
	return s
}

func formatBpsPct(bps int64) string {
	w, f := bps/100, bps%100
	if f < 10 {
		return ufmt.Sprintf("%d.0%d%%", w, f)
	}
	return ufmt.Sprintf("%d.%d%%", w, f)
}

func padRight(s string, width int) string {
	if len(s) >= width {
		return s
	}
	return s + strings.Repeat(" ", width-len(s))
}

func RouterAddress() address { return routerAddr }
func CharterCount() uint64   { return nextCharterID }
func CascadeCount() uint64   { return nextCascadeID }

func mustCharter(id uint64) *Charter {
	v := charters.Get(padID(id))
	if v == nil {
		panic("flowgraph: charter not found")
	}
	return v.(*Charter)
}

func RegisterCharter(
	cur realm,
	pkgPath, title string,
	maintainer address,
	depIDsCSV, depBpsCSV string,
	lockNow bool,
) uint64 {
	enterGuard()
	defer exitGuard()

	creator := cur.Previous().Address()
	if !creator.IsValid() {
		panic("flowgraph: invalid creator")
	}
	pkgPath = strings.TrimSpace(pkgPath)
	title = strings.TrimSpace(title)
	if pkgPath == "" || len(pkgPath) > 120 {
		panic("flowgraph: invalid pkgPath")
	}
	if title == "" || len(title) > 100 {
		panic("flowgraph: invalid title")
	}
	if !maintainer.IsValid() || maintainer == routerAddr {
		panic("flowgraph: invalid maintainer")
	}
	if pkgToCharter.Get(pkgPath) != nil {
		panic("flowgraph: package charter already registered")
	}

	var deps []DepEdge
	depIDsCSV = strings.TrimSpace(depIDsCSV)
	depBpsCSV = strings.TrimSpace(depBpsCSV)
	if depIDsCSV != "" || depBpsCSV != "" {
		rawIDs := strings.Split(depIDsCSV, ",")
		rawBps := strings.Split(depBpsCSV, ",")
		if len(rawIDs) != len(rawBps) || len(rawIDs) > MaxDirectDeps {
			panic("flowgraph: invalid dependency list")
		}
		seen := make(map[uint64]bool)
		var sumBps int64
		for i := range rawIDs {
			idVal, err := strconv.ParseUint(strings.TrimSpace(rawIDs[i]), 10, 64)
			if err != nil || idVal == 0 || seen[idVal] {
				panic("flowgraph: invalid or duplicate dependency ID")
			}
			seen[idVal] = true
			depCharter := mustCharter(idVal) // topological DAG guarantee (existing ID < new ID)
			if !depCharter.Locked {
				panic("flowgraph: upstream dependency charter must be locked first")
			}
			bpsVal, err := strconv.ParseInt(strings.TrimSpace(rawBps[i]), 10, 64)
			if err != nil || bpsVal <= 0 || bpsVal >= BpsScale {
				panic("flowgraph: dependency bps must be in (0, 10000)")
			}
			sumBps += bpsVal
			deps = append(deps, DepEdge{CharterID: depCharter.ID, PkgPath: depCharter.PkgPath, ShareBps: bpsVal})
		}
		if sumBps >= BpsScale {
			panic("flowgraph: total dependency bps must be < 10000")
		}
	}

	nextCharterID++
	c := &Charter{
		ID: nextCharterID, PkgPath: pkgPath, Title: title,
		Maintainer: maintainer, Creator: creator, Deps: deps,
		Locked: lockNow, CreatedAt: time.Now().Unix(),
	}
	charters.Set(padID(c.ID), c)
	// Audit Fix 4B: Enforce MaxSplitLeaves at registration time so un-cascadable charters cannot be locked.
	leaves := ResolveEffectiveShares(c.ID)
	if len(leaves) == 0 || len(leaves) > MaxSplitLeaves {
		charters.Remove(padID(c.ID))
		nextCharterID--
		panic("flowgraph: resolved DAG exceeds MaxSplitLeaves (4)")
	}
	pkgToCharter.Set(pkgPath, c.ID)

	chain.Emit("CharterRegistered", "id", strconv.FormatUint(c.ID, 10), "pkg_path", pkgPath, "locked", strconv.FormatBool(lockNow))
	return c.ID
}

func LockCharter(cur realm, charterID uint64) {
	enterGuard()
	defer exitGuard()
	c := mustCharter(charterID)
	if cur.Previous().Address() != c.Creator {
		panic("flowgraph: only creator can lock charter")
	}
	if c.Locked {
		panic("flowgraph: charter already locked")
	}
	c.Locked = true
	chain.Emit("CharterLocked", "id", strconv.FormatUint(c.ID, 10), "pkg_path", c.PkgPath)
}

func walkCharterShares(id uint64, weightBps int64, order *[]address, pkgByAddr map[address]string, bpsByAddr map[address]int64) {
	if weightBps <= 0 {
		return
	}
	c := mustCharter(id)
	var depUsed int64
	for _, edge := range c.Deps {
		cw := flowcurve.MulDiv(weightBps, edge.ShareBps, BpsScale)
		depUsed += cw
		walkCharterShares(edge.CharterID, cw, order, pkgByAddr, bpsByAddr)
	}
	selfW := weightBps - depUsed
	if _, exists := bpsByAddr[c.Maintainer]; !exists {
		*order = append(*order, c.Maintainer)
		pkgByAddr[c.Maintainer] = c.PkgPath
	}
	bpsByAddr[c.Maintainer] += selfW
}

// ResolveEffectiveShares flattens the multi-hop DAG into exact integer basis points summing to 10,000.
func ResolveEffectiveShares(charterID uint64) []LeafShare {
	root := mustCharter(charterID)
	order := []address{root.Maintainer}
	pkgByAddr := map[address]string{root.Maintainer: root.PkgPath}
	bpsByAddr := map[address]int64{root.Maintainer: 0}
	walkCharterShares(charterID, BpsScale, &order, pkgByAddr, bpsByAddr)

	var out []LeafShare
	var total int64
	for _, addr := range order {
		if b := bpsByAddr[addr]; b > 0 {
			total += b
			out = append(out, LeafShare{PkgPath: pkgByAddr[addr], Recipient: addr, ShareBps: b})
		}
	}
	if len(out) > 0 && total != BpsScale {
		out[0].ShareBps += (BpsScale - total)
	}
	return out
}

func routerBalance(assetKey string) int64 {
	if assetKey == flowrail.NativeDenom {
		return banker.NewReadonlyBanker().GetCoin(routerAddr, flowrail.NativeDenom)
	}
	return grc20reg.MustGet(assetKey).BalanceOf(routerAddr)
}

func distributeAccrued(assetKey string, amount int64, leaves []LeafShare, rlm realm) {
	if amount <= 0 || len(leaves) == 0 {
		return
	}
	var sent int64
	if assetKey == flowrail.NativeDenom {
		bk := banker.NewBanker(banker.BankerTypeRealmSend, rlm)
		for i := len(leaves) - 1; i >= 0; i-- {
			part := flowcurve.MulDiv(amount, leaves[i].ShareBps, BpsScale)
			if i == 0 {
				part = amount - sent
			}
			if part > 0 {
				bk.SendCoins(routerAddr, leaves[i].Recipient, chain.Coins{chain.NewCoin(flowrail.NativeDenom, part)})
				sent += part
			}
		}
		return
	}
	teller := grc20reg.MustGet(assetKey).RealmTeller(0, rlm)
	for i := len(leaves) - 1; i >= 0; i-- {
		part := flowcurve.MulDiv(amount, leaves[i].ShareBps, BpsScale)
		if i == 0 {
			part = amount - sent
		}
		if part > 0 {
			if err := teller.Transfer(0, rlm, leaves[i].Recipient, part); err != nil {
				panic("flowgraph: grc20 payout failed: " + err.Error())
			}
			sent += part
		}
	}
}

// CascadeStream permissionlessly splits a Flowrail stream addressed to RouterAddress()
// down a LOCKED open-source dependency charter via native SplitStream + TransferStream.
func CascadeStream(cur realm, charterID, streamID uint64) uint64 {
	enterGuard()
	defer exitGuard()

	c := mustCharter(charterID)
	if !c.Locked {
		panic("flowgraph: charter must be locked before cascading")
	}
	if streamUsed.Get(padID(streamID)) != nil {
		panic("flowgraph: stream already cascaded")
	}

	s := flowrail.GetStream(streamID)
	if s.Recipient != routerAddr || s.Status != flowrail.StatusActive || !s.Transferable || s.SplitDepth != 0 {
		panic("flowgraph: stream must be active, transferable, depth=0, addressed to RouterAddress")
	}
	if s.Spec.Kind == flowcurve.CurveTranche || s.Spec.Kind == flowcurve.CurveExponential {
		panic("flowgraph: only Linear and CliffLinear streams can be SplitStream-cascaded")
	}

	leaves := ResolveEffectiveShares(charterID)
	if len(leaves) == 0 || len(leaves) > MaxSplitLeaves {
		panic("flowgraph: invalid leaf count")
	}
	for _, lf := range leaves {
		if lf.Recipient == s.Sender || lf.Recipient == routerAddr {
			panic("flowgraph: leaf recipient cannot equal stream sender or router")
		}
	}

	totalValue := s.RemainingLocked()
	balBefore := routerBalance(s.AssetKey)
	now := time.Now().Unix()
	effEnd := flowcurve.EffectiveEnd(s.Spec, now)

	// Audit Fix #R2-4: If the stream already finished vesting before CascadeStream was called,
	// pull 100% matured funds via WithdrawMax and distribute proportionally (zero trapped funds!).
	if now >= effEnd {
		streamUsed.Set(padID(streamID), true)
		flowrail.WithdrawMax(cross(cur), streamID)
		arrived := routerBalance(s.AssetKey) - balBefore
		distributeAccrued(s.AssetKey, arrived, leaves, cur)
		resultLeaves := make([]LeafStream, len(leaves))
		var allocated int64
		for i := len(leaves) - 1; i >= 0; i-- {
			part := flowcurve.MulDiv(arrived, leaves[i].ShareBps, BpsScale)
			if i == 0 {
				part = arrived - allocated
			}
			allocated += part
			resultLeaves[i] = LeafStream{
				PkgPath: leaves[i].PkgPath, Recipient: leaves[i].Recipient,
				ShareBps: leaves[i].ShareBps, StreamID: streamID, Amount: part,
			}
		}
		nextCascadeID++
		rec := &CascadeRecord{
			ID: nextCascadeID, CharterID: charterID, RootPkgPath: c.PkgPath,
			RootStreamID: streamID, AssetKey: s.AssetKey, Symbol: s.Symbol,
			TotalAmount: arrived, Leaves: resultLeaves, ExecutedAt: now,
		}
		cascades.Set(padID(rec.ID), rec)
		c.CascadeCount++
		chain.Emit("DependencyStreamCascaded", "cascade_id", strconv.FormatUint(rec.ID, 10), "charter_id", strconv.FormatUint(charterID, 10), "root_stream", strconv.FormatUint(streamID, 10))
		return rec.ID
	}

	streamUsed.Set(padID(streamID), true)

	currentID := streamID
	remainingBps := BpsScale
	resultLeaves := make([]LeafStream, len(leaves))

	for i := len(leaves) - 1; i >= 1; i-- {
		lf := leaves[i]
		relBps := (lf.ShareBps*BpsScale + remainingBps/2) / remainingBps
		if relBps <= 0 {
			relBps = 1
		}
		if relBps >= BpsScale {
			relBps = BpsScale - 1
		}
		keepID, childID := flowrail.SplitStream(cross(cur), currentID, lf.Recipient, relBps)
		resultLeaves[i] = LeafStream{
			PkgPath: lf.PkgPath, Recipient: lf.Recipient, ShareBps: lf.ShareBps,
			StreamID: childID, Amount: flowrail.GetStream(childID).RemainingLocked(),
		}
		currentID = keepID
		remainingBps -= lf.ShareBps
	}

	rootLeaf := leaves[0]
	flowrail.TransferStream(cross(cur), currentID, rootLeaf.Recipient)
	resultLeaves[0] = LeafStream{
		PkgPath: rootLeaf.PkgPath, Recipient: rootLeaf.Recipient, ShareBps: rootLeaf.ShareBps,
		StreamID: currentID, Amount: flowrail.GetStream(currentID).RemainingLocked(),
	}

	// Audit Fix 4A: Measure exact balance delta on routerAddr so both len(leaves)==1 and >=2
	// forward strictly the exact settled accrued funds with 0 trapped dust and 0 panic.
	if actualArrived := routerBalance(s.AssetKey) - balBefore; actualArrived > 0 {
		distributeAccrued(s.AssetKey, actualArrived, leaves, cur)
	}

	nextCascadeID++
	rec := &CascadeRecord{
		ID: nextCascadeID, CharterID: charterID, RootPkgPath: c.PkgPath,
		RootStreamID: streamID, AssetKey: s.AssetKey, Symbol: s.Symbol,
		TotalAmount: totalValue, Leaves: resultLeaves, ExecutedAt: time.Now().Unix(),
	}
	cascades.Set(padID(rec.ID), rec)
	c.CascadeCount++

	chain.Emit("DependencyStreamCascaded", "cascade_id", strconv.FormatUint(rec.ID, 10), "charter_id", strconv.FormatUint(charterID, 10), "root_stream", strconv.FormatUint(streamID, 10))
	return rec.ID
}

func GetGraphStateJSON() string {
	var cb strings.Builder
	cb.WriteByte('[')
	firstC := true
	charters.Iterate("", "", func(_ string, val any) bool {
		c := val.(*Charter)
		if !firstC {
			cb.WriteByte(',')
		}
		firstC = false
		leaves := ResolveEffectiveShares(c.ID)
		var lb strings.Builder
		lb.WriteByte('[')
		for i, lf := range leaves {
			if i > 0 {
				lb.WriteByte(',')
			}
			lb.WriteString(ufmt.Sprintf(`{"pkgPath":"%s","recipient":"%s","shareBps":%d}`, escapeJSON(lf.PkgPath), lf.Recipient.String(), lf.ShareBps))
		}
		lb.WriteByte(']')
		cb.WriteString(ufmt.Sprintf(`{"id":%d,"pkgPath":"%s","title":"%s","maintainer":"%s","locked":%t,"depsCount":%d,"cascadeCount":%d,"effectiveLeaves":%s}`,
			c.ID, escapeJSON(c.PkgPath), escapeJSON(c.Title), c.Maintainer.String(), c.Locked, len(c.Deps), c.CascadeCount, lb.String()))
		return false
	})
	cb.WriteByte(']')

	var rb strings.Builder
	rb.WriteByte('[')
	firstR := true
	cascades.ReverseIterate("", "", func(_ string, val any) bool {
		rec := val.(*CascadeRecord)
		if !firstR {
			rb.WriteByte(',')
		}
		firstR = false
		var lb strings.Builder
		lb.WriteByte('[')
		for i, lf := range rec.Leaves {
			if i > 0 {
				lb.WriteByte(',')
			}
			lb.WriteString(ufmt.Sprintf(`{"pkgPath":"%s","recipient":"%s","shareBps":%d,"streamId":%d,"amount":"%d"}`,
				escapeJSON(lf.PkgPath), lf.Recipient.String(), lf.ShareBps, lf.StreamID, lf.Amount))
		}
		lb.WriteByte(']')
		rb.WriteString(ufmt.Sprintf(`{"id":%d,"charterId":%d,"rootPkgPath":"%s","rootStreamId":%d,"symbol":"%s","totalAmount":"%d","leaves":%s}`,
			rec.ID, rec.CharterID, escapeJSON(rec.RootPkgPath), rec.RootStreamID, escapeJSON(rec.Symbol), rec.TotalAmount, lb.String()))
		return false
	})
	rb.WriteByte(']')

	return ufmt.Sprintf(`{"routerAddr":"%s","routerPkgPath":"%s","charterCount":%d,"cascadeCount":%d,"charters":%s,"cascades":%s}`,
		routerAddr.String(), escapeJSON(routerPkgPath), nextCharterID, nextCascadeID, cb.String(), rb.String())
}

func renderASCIITree(c *Charter) string {
	leaves := ResolveEffectiveShares(c.ID)
	var b strings.Builder
	b.WriteString("```text\n")
	tag := "UNLOCKED"
	if c.Locked {
		tag = "IMMUTABLE LOCKED"
	}
	b.WriteString(ufmt.Sprintf("CHARTER #%d: %s [%s]\n", c.ID, c.PkgPath, tag))
	for i, lf := range leaves {
		br := "├─"
		if i == len(leaves)-1 {
			br = "└─"
		}
		bars := int(lf.ShareBps / 500)
		if bars < 1 {
			bars = 1
		}
		b.WriteString(ufmt.Sprintf(" %s %s [%s%s] %s (%s...)\n",
			br, padRight(formatBpsPct(lf.ShareBps), 7),
			strings.Repeat("#", bars), strings.Repeat(".", 20-bars),
			lf.PkgPath, lf.Recipient.String()[:12]))
	}
	b.WriteString("```\n")
	return b.String()
}

func Render(_ string) string {
	var b strings.Builder
	b.WriteString("# FlowGraph — Unruggable Open-Source Dependency Royalty Waterfall\n\n")
	b.WriteString("Splits **1 Flowrail grant stream** down an immutable Gno package dependency DAG via native `SplitStream`, streaming real-time royalties to every upstream `p/` library author (0 trapped funds).\n\n")

	cascadeURL := txlink.NewLink("CascadeStream").AddArgs("charterID", strconv.FormatUint(nextCharterID, 10)).AddArgs("streamID", "7").URL()
	b.WriteString(ufmt.Sprintf("**Router:** `%s` | **Charters:** `%d` | **Cascades:** `%d` | [Cascade Stream](%s)\n\n",
		routerAddr.String(), nextCharterID, nextCascadeID, cascadeURL))

	if nextCharterID > 0 {
		b.WriteString("## Active Dependency Royalty Tree\n\n")
		b.WriteString(renderASCIITree(mustCharter(nextCharterID)))
		b.WriteString("\n")
	}

	flowrailWebPath := "/" + strings.TrimPrefix(flowrail.RealmPkgPath(), "gno.land/")
	b.WriteString("## Live Cascaded Streams\n\n")
	if nextCascadeID == 0 {
		b.WriteString("_No dependency streams cascaded yet._\n")
		return b.String()
	}
	tbl := mdtable.Table{Headers: []string{"Cascade", "Root", "Package", "Share", "Child Stream", "Allocated"}}
	cascades.ReverseIterate("", "", func(_ string, val any) bool {
		rec := val.(*CascadeRecord)
		for _, lf := range rec.Leaves {
			tbl.Append([]string{
				ufmt.Sprintf("#%d (C#%d)", rec.ID, rec.CharterID),
				ufmt.Sprintf("[#%d](%s:stream/%d)", rec.RootStreamID, flowrailWebPath, rec.RootStreamID),
				lf.PkgPath, formatBpsPct(lf.ShareBps),
				ufmt.Sprintf("[#%d](%s:stream/%d)", lf.StreamID, flowrailWebPath, lf.StreamID),
				ufmt.Sprintf("%d %s", lf.Amount, rec.Symbol),
			})
		}
		return false
	})
	b.WriteString(tbl.String() + "\n")
	return b.String()
}
