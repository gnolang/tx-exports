// Package flowgraph implements an Unruggable Open-Source Dependency DAG Royalty
// Waterfall natively on top of Flowrail (`SplitStream` + `TransferStream`).
//
// How it works (Proof-of-Contribution Cashflow Routing):
//   1. Package authors register dependency charters referencing upstream charters
//      (strictly lower IDs -> provably cycle-free DAG by topological construction)
//      and permanently lock them via `LockCharter` / `RegisterLockedCharter`.
//   2. Any DAO or sponsor streams GNOT/GRC20 into `RouterAddress()`.
//   3. Anyone calls `CascadeStream(charterID, streamID)` -> `flowgraph` resolves
//      transitive multi-hop shares across the entire DAG and atomically splits the
//      single live Flowrail stream via `SplitStream` + `TransferStream` into
//      independent per-second royalty streams for every upstream library author
//      (zero funds remain trapped in `flowgraph`; every child stream preserves
//      `ParentID` lineage and can be wrapped into an AAA `$FLOWREC` NFT).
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
	BpsScale      int64 = 10_000
	MaxDirectDeps int   = 6
	MaxSplitLeaves int  = 4 // Matches flowrail.MaxSplitDepth (3 splits -> 4 live child streams)
)

type DepEdge struct {
	CharterID uint64
	PkgPath   string
	ShareBps  int64 // 1..9999 allocated to this dependency
}

type Charter struct {
	ID              uint64
	PkgPath         string
	Title           string
	Maintainer      address
	Creator         address
	Deps            []DepEdge
	Locked          bool
	CreatedAt       int64
	CascadeCount    int
	TotalRoutedRaw  int64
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
	routerAddr    address
	routerPkgPath string
	charters      = avl.NewTree() // paddedID -> *Charter
	pkgToCharter  = avl.NewTree() // pkgPath -> uint64
	cascades      = avl.NewTree() // paddedID -> *CascadeRecord
	streamUsed    = avl.NewTree() // paddedStreamID -> bool
	nextCharterID uint64
	nextCascadeID uint64
)

func init(cur realm) {
	routerAddr = cur.Address()
	routerPkgPath = cur.PkgPath()
}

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
	whole := bps / 100
	frac := bps % 100
	if frac < 10 {
		return ufmt.Sprintf("%d.0%d%%", whole, frac)
	}
	return ufmt.Sprintf("%d.%d%%", whole, frac)
}

func padRight(s string, width int) string {
	if len(s) >= width {
		return s
	}
	return s + strings.Repeat(" ", width-len(s))
}

func RouterAddress() address {
	return routerAddr
}

func CharterCount() uint64 {
	return nextCharterID
}

func CascadeCount() uint64 {
	return nextCascadeID
}

func mustCharter(id uint64) *Charter {
	v := charters.Get(padID(id))
	if v == nil {
		panic("flowgraph: charter not found")
	}
	return v.(*Charter)
}

// RegisterLockedCharter registers an open-source package dependency charter and
// optionally locks it immediately so upstream dependency shares are immutable and
// unruggable before sponsors begin streaming funds.
//
// Topological DAG guarantee: every dependency in `depIDsCSV` MUST already exist
// (strictly smaller ID), making dependency cycles mathematically impossible.
func RegisterCharter(
	cur realm,
	pkgPath string,
	title string,
	maintainer address,
	depIDsCSV string,
	depBpsCSV string,
	lockNow bool,
) uint64 {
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
		panic("flowgraph: invalid maintainer address")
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
		if len(rawIDs) != len(rawBps) {
			panic("flowgraph: depIDs and depBps length mismatch")
		}
		if len(rawIDs) > MaxDirectDeps {
			panic("flowgraph: too many direct dependencies")
		}
		seen := make(map[uint64]bool)
		var sumBps int64
		for i := range rawIDs {
			idVal, err := strconv.ParseUint(strings.TrimSpace(rawIDs[i]), 10, 64)
			if err != nil || idVal == 0 {
				panic("flowgraph: invalid dependency charter ID")
			}
			if seen[idVal] {
				panic("flowgraph: duplicate dependency charter ID")
			}
			seen[idVal] = true
			depCharter := mustCharter(idVal) // guarantees topological DAG (existing ID < new ID)

			bpsVal, err := strconv.ParseInt(strings.TrimSpace(rawBps[i]), 10, 64)
			if err != nil || bpsVal <= 0 || bpsVal >= BpsScale {
				panic("flowgraph: dependency share bps must be in (0, 10000)")
			}
			sumBps += bpsVal
			deps = append(deps, DepEdge{
				CharterID: depCharter.ID,
				PkgPath:   depCharter.PkgPath,
				ShareBps:  bpsVal,
			})
		}
		if sumBps >= BpsScale {
			panic("flowgraph: total dependency share must be < 10000 bps")
		}
	}

	nextCharterID++
	c := &Charter{
		ID:         nextCharterID,
		PkgPath:    pkgPath,
		Title:      title,
		Maintainer: maintainer,
		Creator:    creator,
		Deps:       deps,
		Locked:     lockNow,
		CreatedAt:  time.Now().Unix(),
	}
	charters.Set(padID(c.ID), c)
	pkgToCharter.Set(pkgPath, c.ID)

	chain.Emit(
		"CharterRegistered",
		"id", strconv.FormatUint(c.ID, 10),
		"pkg_path", pkgPath,
		"maintainer", maintainer.String(),
		"deps", strconv.Itoa(len(deps)),
		"locked", strconv.FormatBool(lockNow),
	)
	return c.ID
}

// LockCharter permanently freezes a charter's dependency royalty tree.
func LockCharter(cur realm, charterID uint64) {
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

func walkCharterShares(
	id uint64,
	weightBps int64,
	order *[]address,
	pkgByAddr map[address]string,
	bpsByAddr map[address]int64,
) {
	if weightBps <= 0 {
		return
	}
	c := mustCharter(id)
	var depUsed int64
	for _, edge := range c.Deps {
		childWeight := flowcurve.MulDiv(weightBps, edge.ShareBps, BpsScale)
		depUsed += childWeight
		walkCharterShares(edge.CharterID, childWeight, order, pkgByAddr, bpsByAddr)
	}
	selfWeight := weightBps - depUsed
	if _, exists := bpsByAddr[c.Maintainer]; !exists {
		*order = append(*order, c.Maintainer)
		pkgByAddr[c.Maintainer] = c.PkgPath
	}
	bpsByAddr[c.Maintainer] += selfWeight
}

// ResolveEffectiveShares recursively flattens the multi-hop dependency DAG rooted
// at `charterID` into exact integer basis points totaling strictly 10,000 bps.
// Duplicate upstream recipients across diamond dependencies are merged cleanly,
// and any integer rounding dust accrues to the root maintainer (index 0).
func ResolveEffectiveShares(charterID uint64) []LeafShare {
	root := mustCharter(charterID)
	order := []address{root.Maintainer}
	pkgByAddr := map[address]string{root.Maintainer: root.PkgPath}
	bpsByAddr := map[address]int64{root.Maintainer: 0}

	walkCharterShares(charterID, BpsScale, &order, pkgByAddr, bpsByAddr)

	var out []LeafShare
	var total int64
	for _, addr := range order {
		b := bpsByAddr[addr]
		if b <= 0 {
			continue
		}
		total += b
		out = append(out, LeafShare{
			PkgPath:   pkgByAddr[addr],
			Recipient: addr,
			ShareBps:  b,
		})
	}
	// Guarantee exact sum == 10,000 bps
	if len(out) > 0 && total != BpsScale {
		out[0].ShareBps += (BpsScale - total)
	}
	return out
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
	tok := grc20reg.MustGet(assetKey)
	teller := tok.RealmTeller(0, rlm)
	for i := len(leaves) - 1; i >= 0; i-- {
		part := flowcurve.MulDiv(amount, leaves[i].ShareBps, BpsScale)
		if i == 0 {
			part = amount - sent
		}
		if part > 0 {
			if err := teller.Transfer(0, rlm, leaves[i].Recipient, part); err != nil {
				panic("flowgraph: grc20 accrued payout failed: " + err.Error())
			}
			sent += part
		}
	}
}

// CascadeStream is permissionless: once a transferable Flowrail Linear/Cliff stream
// is addressed to `RouterAddress()`, anyone can cascade it down a LOCKED open-source
// dependency charter. Uses native `flowrail.SplitStream` + `TransferStream` so every
// package author receives their own independent live per-second stream with zero funds
// left trapped in `flowgraph`.
func CascadeStream(cur realm, charterID uint64, streamID uint64) uint64 {
	c := mustCharter(charterID)
	if !c.Locked {
		panic("flowgraph: charter must be locked before cascading streams")
	}
	if streamUsed.Get(padID(streamID)) != nil {
		panic("flowgraph: stream already cascaded")
	}

	s := flowrail.GetStream(streamID)
	if s.Recipient != routerAddr {
		panic("flowgraph: stream recipient must be FlowGraph RouterAddress")
	}
	if s.Status != flowrail.StatusActive {
		panic("flowgraph: stream must be active")
	}
	if !s.Transferable {
		panic("flowgraph: stream must be transferable")
	}
	if s.SplitDepth != 0 {
		panic("flowgraph: root stream must have SplitDepth == 0")
	}

	leaves := ResolveEffectiveShares(charterID)
	if len(leaves) == 0 || len(leaves) > MaxSplitLeaves {
		panic("flowgraph: resolved leaf count must be in [1, 4] for native SplitStream cascade")
	}
	for _, lf := range leaves {
		if lf.Recipient == s.Sender || lf.Recipient == routerAddr {
			panic("flowgraph: leaf recipient cannot equal stream sender or router")
		}
	}

	// Capture any already-vested funds settled into routerAddr during the first split
	// so 100% of accrued ugnot/GRC20 is immediately forwarded to authors (zero trapped dust).
	now := time.Now().Unix()
	preAccrued := s.WithdrawableAt(now)
	totalValue := s.RemainingLocked()

	streamUsed.Set(padID(streamID), true)

	currentID := streamID
	remainingBps := BpsScale
	resultLeaves := make([]LeafStream, len(leaves))

	// Split off upstream dependency leaves (indices len-1 down to 1), keeping index 0 for final transfer.
	for i := len(leaves) - 1; i >= 1; i-- {
		lf := leaves[i]
		// Round-half-up relative basis points to minimize sequential split drift (< 0.005%).
		relBps := (lf.ShareBps*BpsScale + remainingBps/2) / remainingBps
		if relBps <= 0 {
			relBps = 1
		}
		if relBps >= BpsScale {
			relBps = BpsScale - 1
		}
		keepID, childID := flowrail.SplitStream(cross(cur), currentID, lf.Recipient, relBps)
		childStream := flowrail.GetStream(childID)
		resultLeaves[i] = LeafStream{
			PkgPath:   lf.PkgPath,
			Recipient: lf.Recipient,
			ShareBps:  lf.ShareBps,
			StreamID:  childID,
			Amount:    childStream.RemainingLocked(),
		}
		currentID = keepID
		remainingBps -= lf.ShareBps
	}

	// Hand final remainder stream directly to the root package maintainer (0 extra split depth).
	rootLeaf := leaves[0]
	flowrail.TransferStream(cross(cur), currentID, rootLeaf.Recipient)
	rootStream := flowrail.GetStream(currentID)
	resultLeaves[0] = LeafStream{
		PkgPath:   rootLeaf.PkgPath,
		Recipient: rootLeaf.Recipient,
		ShareBps:  rootLeaf.ShareBps,
		StreamID:  currentID,
		Amount:    rootStream.RemainingLocked(),
	}

	// Forward any pre-split accrued balance proportionally (0 trapped balance in routerAddr).
	if preAccrued > 0 {
		distributeAccrued(s.AssetKey, preAccrued, leaves, cur)
	}

	nextCascadeID++
	rec := &CascadeRecord{
		ID:           nextCascadeID,
		CharterID:    charterID,
		RootPkgPath:  c.PkgPath,
		RootStreamID: streamID,
		AssetKey:     s.AssetKey,
		Symbol:       s.Symbol,
		TotalAmount:  totalValue,
		Leaves:       resultLeaves,
		ExecutedAt:   now,
	}
	cascades.Set(padID(rec.ID), rec)
	c.CascadeCount++
	c.TotalRoutedRaw += totalValue

	chain.Emit(
		"DependencyStreamCascaded",
		"cascade_id", strconv.FormatUint(rec.ID, 10),
		"charter_id", strconv.FormatUint(charterID, 10),
		"root_stream", strconv.FormatUint(streamID, 10),
		"leaves", strconv.Itoa(len(resultLeaves)),
		"total_amount", strconv.FormatInt(totalValue, 10),
	)
	return rec.ID
}

// GetGraphStateJSON returns complete dependency charters, transitive DAG splits,
// and live mainnet cascade history for Web dApp & CI audit consumption.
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
			lb.WriteString(ufmt.Sprintf(
				`{"pkgPath":"%s","recipient":"%s","shareBps":%d}`,
				escapeJSON(lf.PkgPath), lf.Recipient.String(), lf.ShareBps,
			))
		}
		lb.WriteByte(']')
		cb.WriteString(ufmt.Sprintf(
			`{"id":%d,"pkgPath":"%s","title":"%s","maintainer":"%s","locked":%t,"depsCount":%d,"cascadeCount":%d,"totalRoutedRaw":"%d","effectiveLeaves":%s}`,
			c.ID, escapeJSON(c.PkgPath), escapeJSON(c.Title), c.Maintainer.String(),
			c.Locked, len(c.Deps), c.CascadeCount, c.TotalRoutedRaw, lb.String(),
		))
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
			lb.WriteString(ufmt.Sprintf(
				`{"pkgPath":"%s","recipient":"%s","shareBps":%d,"streamId":%d,"amount":"%d"}`,
				escapeJSON(lf.PkgPath), lf.Recipient.String(), lf.ShareBps, lf.StreamID, lf.Amount,
			))
		}
		lb.WriteByte(']')
		rb.WriteString(ufmt.Sprintf(
			`{"id":%d,"charterId":%d,"rootPkgPath":"%s","rootStreamId":%d,"symbol":"%s","totalAmount":"%d","leaves":%s}`,
			rec.ID, rec.CharterID, escapeJSON(rec.RootPkgPath), rec.RootStreamID,
			escapeJSON(rec.Symbol), rec.TotalAmount, lb.String(),
		))
		return false
	})
	rb.WriteByte(']')

	return ufmt.Sprintf(
		`{"routerAddr":"%s","routerPkgPath":"%s","charterCount":%d,"cascadeCount":%d,"charters":%s,"cascades":%s}`,
		routerAddr.String(), escapeJSON(routerPkgPath), nextCharterID, nextCascadeID, cb.String(), rb.String(),
	)
}

func renderASCIITree(c *Charter) string {
	leaves := ResolveEffectiveShares(c.ID)
	var b strings.Builder
	b.WriteString("```text\n")
	lockTag := "UNLOCKED"
	if c.Locked {
		lockTag = "IMMUTABLE LOCKED"
	}
	b.WriteString(ufmt.Sprintf("CHARTER #%d: %s [%s]\n", c.ID, c.PkgPath, lockTag))
	for i, lf := range leaves {
		branch := "├─"
		if i == len(leaves)-1 {
			branch = "└─"
		}
		bars := int(lf.ShareBps / 500)
		if bars < 1 {
			bars = 1
		}
		pct := padRight(formatBpsPct(lf.ShareBps), 7)
		barStr := strings.Repeat("#", bars) + strings.Repeat(".", 20-bars)
		b.WriteString(ufmt.Sprintf(
			" %s %s [%s] %s (%s...)\n",
			branch, pct, barStr,
			lf.PkgPath, lf.Recipient.String()[:12],
		))
	}
	b.WriteString("```\n")
	return b.String()
}

func Render(_ string) string {
	var b strings.Builder
	b.WriteString("# FlowGraph — Unruggable Open-Source Dependency Royalty Waterfall\n\n")
	b.WriteString("Turns **1 sponsor Flowrail stream** into a live, per-second **Proof-of-Contribution** royalty waterfall across an immutable Gno package dependency DAG using native `flowrail.SplitStream` (zero funds trapped in router; every upstream `p/` author receives an independent transferable stream).\n\n")

	cascadeURL := txlink.NewLink("CascadeStream").AddArgs("charterID", strconv.FormatUint(nextCharterID, 10)).AddArgs("streamID", "7").URL()
	b.WriteString(ufmt.Sprintf(
		"**Router Address:** `%s` | **Registered Charters:** `%d` | **Live Cascades:** `%d` | [Cascade Stream](%s)\n\n",
		routerAddr.String(), nextCharterID, nextCascadeID, cascadeURL,
	))

	if nextCharterID > 0 {
		latest := mustCharter(nextCharterID)
		b.WriteString("## Active Dependency Royalty Tree\n\n")
		b.WriteString(renderASCIITree(latest))
		b.WriteString("\n")
	}

	flowrailWebPath := "/" + strings.TrimPrefix(flowrail.RealmPkgPath(), "gno.land/")
	b.WriteString("## Live Mainnet Cascaded Streams\n\n")
	if nextCascadeID == 0 {
		b.WriteString("_No dependency streams cascaded yet._\n")
		return b.String()
	}

	tbl := mdtable.Table{
		Headers: []string{"Cascade", "Root Stream", "Package", "Share", "Child Stream", "Allocated"},
	}
	cascades.ReverseIterate("", "", func(_ string, val any) bool {
		rec := val.(*CascadeRecord)
		for _, lf := range rec.Leaves {
			tbl.Append([]string{
				ufmt.Sprintf("#%d (Charter #%d)", rec.ID, rec.CharterID),
				ufmt.Sprintf("[#%d](%s:stream/%d)", rec.RootStreamID, flowrailWebPath, rec.RootStreamID),
				lf.PkgPath,
				formatBpsPct(lf.ShareBps),
				ufmt.Sprintf("[#%d](%s:stream/%d)", lf.StreamID, flowrailWebPath, lf.StreamID),
				ufmt.Sprintf("%d %s", lf.Amount, rec.Symbol),
			})
		}
		return false
	})
	b.WriteString(tbl.String())
	b.WriteString("\n")
	return b.String()
}
