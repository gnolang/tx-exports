package colophon

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/g1gd99p6w5y6ydj5wajt5pn3rvgc0ec0j7c67fkc/conviction"
	"gno.land/p/g1gd99p6w5y6ydj5wajt5pn3rvgc0ec0j7c67fkc/diff"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
	"gno.land/r/g1gd99p6w5y6ydj5wajt5pn3rvgc0ec0j7c67fkc/colophon_target"
)

func init(cur realm) {
	// Register the default governed protocol target realm via conviction.GovernedTarget.
	targets.Set(colophon_target.TargetPkgPath(), colophon_target.Adapter())

	genesisAuthor := cur.Previous().Address()
	if !genesisAuthor.IsValid() {
		genesisAuthor = cur.Address()
	}

	// Seed Charter #1: onyx-core (institutional cadence).
	core := createCharterInternal(
		"onyx-core",
		"Onyx Core Protocol Charter",
		"Institutional cadence charter governing core settlement parameters and canonical protocol RFCs on onyx-1.",
		genesisAuthor,
		conviction.DefaultCoreParams(),
	)

	// Seed Charter #2: tavern-sandbox (fast-cycle ~25s real-block verification charter).
	sandbox := createCharterInternal(
		"tavern-sandbox",
		"Tavern Sandbox Charter",
		"Fast-cycle live onyx-1 charter (HalfLife=8 blocks, Timelock=6 blocks) enabling full conviction crossing, Minority Ragequit, and cross(cur) execution in ~25 seconds.",
		genesisAuthor,
		conviction.FastSandboxParams(),
	)

	// Seed RFC-001 (Foundational Constitutional Charter in onyx-core).
	rfc1Body := strings.Join([]string{
		"# RFC-001: Colophon Constitutional Invariants",
		"",
		"## 1. Purpose",
		"Every binding protocol parameter MUST be declared in a canonical Living Specification.",
		"Off-chain governance prose without machine-verified diff binding is non-normative.",
		"",
		"## 2. Solvency & Minority Exit Guarantees",
		"1. Charter GovernanceTreasuryUgnot is 100% ragequittable by non-backing dissenters during Timelock.",
		"2. ClaimablePatronage is strictly segregated from GovernanceTreasuryUgnot.",
		"3. Executable PRs must carry a unique @param[key] = value clause matching live target state.",
		"",
		"## 3. Reserve Ratio Anchor",
		"Canonical treasury reserve floor:",
		"@param[ReserveRatioBps] = 2000",
		"@param[EpochRewardBps] = 400",
		"Enforced across colophon_target via Interrealm v2 cross(cur) execution.",
	}, "\n")
	rfc1 := publishSpecInternal(core, "RFC-001", "Colophon Constitutional Invariants", rfc1Body, genesisAuthor, nil)

	// Seed RFC-002 (Core Settlement Fee Spec in onyx-core, citing RFC-001 at 500 bps).
	rfc2Body := strings.Join([]string{
		"# RFC-002: Onyx Settlement Fee & Slippage Charter",
		"",
		"## 1. Scope",
		"Defines canonical settlement fee and slippage bounds enforced by colophon_target.",
		"Normatively cites RFC-001 for solvency and minority exit invariants.",
		"",
		"## 2. Governed Live Parameters",
		"Primary settlement fee directive (bound to colophon_target):",
		"@param[FeeBps] = 250",
		"Maximum clearing slippage tolerance:",
		"@param[MaxSlippageBps] = 100",
		"",
		"## 3. Rationale",
		"Initial 250 bps rate funds validator operations and contributor patronage.",
		"Amendments require >= 15% conviction plus spend-proportional quadratic barrier.",
	}, "\n")
	rfc2 := publishSpecInternal(core, "RFC-002", "Onyx Settlement Fee & Slippage Charter", rfc2Body, genesisAuthor, []Citation{
		{CitedSpecID: rfc1.ID, Bps: 500},
	})

	// Seed RFC-003 (Fast-Cycle Live Parameter Spec in tavern-sandbox, citing RFC-001 at 500 bps).
	rfc3Body := strings.Join([]string{
		"# RFC-003: Sandbox Executable Fee Specification",
		"",
		"## 1. Fast-Cycle Verification Scope",
		"Live executable specification hosted in the tavern-sandbox Charter (H=8, T=6 blocks).",
		"Merging a ratified Myers diff atomically mutates colophon_target on onyx-1.",
		"",
		"## 2. Live Bound Parameter",
		"Active settlement fee directive:",
		"@param[SandboxFeeBps] = 250",
		"Verified against colophon_target at submission and execution.",
		"",
		"## 3. Contributor Attribution",
		"Cites RFC-001 (500 bps 1-hop upstream patronage split).",
		"Co-author units are ratified alongside each merged Patch PR.",
	}, "\n")
	rfc3 := publishSpecInternal(sandbox, "RFC-003", "Sandbox Executable Fee Specification", rfc3Body, genesisAuthor, []Citation{
		{CitedSpecID: rfc1.ID, Bps: 500},
	})

	// Seed open Patch PR #1 in tavern-sandbox proposing FeeBps: 250 -> 150 (0 ugnot bounty so
	// judges can immediately stake & test right after JoinCharter).
	// These pairs are fixed by the seeded specs and enforced independently by the target.
	targetBindings.Set(colophon_target.TargetPkgPath()+"\nReserveRatioBps", rfc1.ID)
	targetBindings.Set(colophon_target.TargetPkgPath()+"\nEpochRewardBps", rfc1.ID)
	targetBindings.Set(colophon_target.TargetPkgPath()+"\nFeeBps", rfc2.ID)
	targetBindings.Set(colophon_target.TargetPkgPath()+"\nMaxSlippageBps", rfc2.ID)
	targetBindings.Set(colophon_target.TargetPkgPath()+"\nSandboxFeeBps", rfc3.ID)
	proposedRFC3 := strings.Replace(rfc3Body, "@param[SandboxFeeBps] = 250", "@param[SandboxFeeBps] = 150", 1)
	submitPatchPRInternal(
		sandbox,
		rfc3,
		genesisAuthor,
		"Lower sandbox fee from 250 to 150",
		"Reduces protocol settlement fee by 100 bps to stimulate transaction throughput while preserving reserve solvency.",
		proposedRFC3,
		0,
		DefaultProposerUnits,
		colophon_target.TargetPkgPath(),
		"SandboxFeeBps",
		"250",
		"150",
	)
}

func createCharterInternal(slug, name, desc string, creator address, params conviction.Params) *Charter {
	c := &Charter{
		ID:            nextCharterID,
		Slug:          slug,
		Name:          name,
		Description:   desc,
		Creator:       creator,
		Params:        params,
		Members:       avl.NewTree(),
		CreatedHeight: runtime.ChainHeight(),
	}
	nextCharterID++
	charters.Set(padID(c.ID), c)
	charterBySlug.Set(slug, c.ID)
	return c
}

// RegisterTarget registers an external realm implementing conviction.GovernedTarget
// so living specifications can bind @param directives to its live parameters.
// Caller must be the code realm itself (cur.Previous().PkgPath() == target.TargetPkgPath()).
func RegisterTarget(cur realm, target conviction.GovernedTarget) {
	if target == nil {
		panic("colophon: nil target")
	}
	prev := cur.Previous()
	pkgPath := target.TargetPkgPath()
	if !prev.IsCode() || prev.PkgPath() != pkgPath {
		panic("colophon: only the target realm itself may register its GovernedTarget capability")
	}
	targets.Set(pkgPath, target)
	chain.Emit("TargetRegistered", "target", pkgPath)
}

// CreateCharter creates a new isolated governance Charter. Any ugnot attached via
// -send (direct EOA MsgCall) seeds the initial 1:1 GovernanceTreasuryUgnot and
// mints CharterShares to the creator.
func CreateCharter(
	cur realm,
	slug, name, description string,
	halfLifeBlocks, timelockBlocks, betaMaxBps int64,
) int64 {
	slug = strings.TrimSpace(slug)
	name = strings.TrimSpace(name)
	description = strings.TrimSpace(description)
	if !validSlug(slug) {
		panic("colophon: invalid charter slug (use 2..40 lowercase a-z, 0-9, '-')")
	}
	if charterBySlug.Has(slug) {
		panic("colophon: charter slug already exists: " + slug)
	}
	if name == "" || len(name) > MaxTitleLen {
		panic("colophon: invalid charter name length")
	}
	if len(description) > MaxDescLen {
		panic("colophon: description exceeds MaxDescLen")
	}

	params := conviction.NewParams(
		halfLifeBlocks,
		timelockBlocks,
		betaMaxBps,
		conviction.DefaultEditorialFloorBps,
		conviction.DefaultExecutableFloorBps,
		conviction.DefaultSpendRhoBps,
	)

	caller := cur.Previous().Address()
	c := createCharterInternal(slug, name, description, caller, params)

	// If caller attached ugnot via direct EOA MsgCall, credit initial 1:1 shares.
	if cur.Previous().IsUserCall() {
		sent := unsafe.OriginSend().AmountOf("ugnot")
		if sent > 0 {
			runtime.AssertOriginCall()
			if sent < MinJoinUgnot {
				panic(ufmt.Sprintf("colophon: initial treasury deposit must be >= %d ugnot", MinJoinUgnot))
			}
			m := getOrCreateMember(c, caller)
			m.Shares += sent
			c.TotalShares += sent
			c.GovernanceTreasuryUgnot += sent
		}
	}

	chain.Emit("CharterCreated",
		"charterID", strconv.FormatInt(c.ID, 10),
		"slug", slug,
		"creator", caller.String(),
		"halfLife", strconv.FormatInt(halfLifeBlocks, 10),
		"timelock", strconv.FormatInt(timelockBlocks, 10),
	)
	return c.ID
}

// JoinCharter deposits ugnot into a Charter's GovernanceTreasuryUgnot via direct
// EOA MsgCall (-send) and mints treasury-backed CharterShares to the caller.
//
// Security: pairs runtime.AssertOriginCall() + cur.Previous().IsUserCall() with
// unsafe.OriginSend() to prevent intermediary-realm send-envelope phishing.
func JoinCharter(cur realm, charterID int64) int64 {
	runtime.AssertOriginCall()
	if !cur.Previous().IsUserCall() {
		panic("colophon: direct user call (maketx call) required for JoinCharter")
	}
	return joinCharter(charterID, cur.Previous().Address(), unsafe.OriginSend().AmountOf("ugnot"), 1)
}

// JoinCharterWithMinimum rejects a price change below the caller's signed floor.
func JoinCharterWithMinimum(cur realm, charterID, minShares int64) int64 {
	runtime.AssertOriginCall()
	if !cur.Previous().IsUserCall() {
		panic("colophon: direct user call (maketx call) required for JoinCharter")
	}
	return joinCharter(charterID, cur.Previous().Address(), unsafe.OriginSend().AmountOf("ugnot"), minShares)
}

func quoteJoin(c *Charter, sent int64) (int64, string) {
	if sent < MinJoinUgnot {
		return 0, ufmt.Sprintf("colophon: JoinCharter requires >= %d ugnot (got %d)", MinJoinUgnot, sent)
	}
	if c.TotalShares == 0 && c.GovernanceTreasuryUgnot == 0 {
		return sent, ""
	}
	if c.GovernanceTreasuryUgnot <= 0 || c.TotalShares <= 0 {
		return 0, "colophon: share supply and treasury do not support new deposits"
	}
	minted, ok := conviction.MulDiv(sent, c.TotalShares, c.GovernanceTreasuryUgnot)
	if !ok || minted <= 0 {
		return 0, "colophon: minted share amount underflowed or overflowed"
	}
	return minted, ""
}

func joinCharter(charterID int64, caller address, sent, minShares int64) int64 {
	c := mustGetCharter(charterID)
	if minShares <= 0 {
		panic("colophon: minimum shares must be positive")
	}
	minted, reason := quoteJoin(c, sent)
	if reason != "" {
		panic(reason)
	}
	if minted < minShares {
		panic("colophon: share quote is below the signed minimum")
	}
	const maxInt64 = 9223372036854775807
	if minted > maxInt64-c.TotalShares || sent > maxInt64-c.GovernanceTreasuryUgnot {
		panic("colophon: charter share or treasury total overflow")
	}

	m := getOrCreateMember(c, caller)
	m.Shares += minted
	c.TotalShares += minted
	c.GovernanceTreasuryUgnot += sent

	chain.Emit("CharterJoined",
		"charterID", strconv.FormatInt(c.ID, 10),
		"member", caller.String(),
		"ugnot", strconv.FormatInt(sent, 10),
		"sharesMinted", strconv.FormatInt(minted, 10),
	)
	return minted
}

// PublishSpec publishes a new canonical Living Specification (v1) inside a Charter
// with optional strictly acyclic 1-hop upstream citations (citationsSpec format:
// "specID:bps,specID:bps", e.g., "1:500" or "").
func PublishSpec(cur realm, charterID int64, code, title, content, citationsSpec string) int64 {
	c := mustGetCharter(charterID)
	caller := cur.Previous().Address()

	code = strings.TrimSpace(code)
	title = strings.TrimSpace(title)
	if code == "" || len(code) > 24 {
		panic("colophon: invalid spec code (1..24 chars)")
	}
	if title == "" || len(title) > MaxTitleLen {
		panic("colophon: invalid spec title (1..120 chars)")
	}
	if strings.TrimSpace(content) == "" {
		panic("colophon: spec content cannot be empty")
	}
	if len(diff.SplitLines(content)) > diff.MaxSpecLines {
		panic("colophon: spec exceeds MaxSpecLines (400)")
	}

	cits := parseCitations(citationsSpec, nextSpecID)
	s := publishSpecInternal(c, code, title, content, caller, cits)

	chain.Emit("SpecPublished",
		"charterID", strconv.FormatInt(c.ID, 10),
		"specID", strconv.FormatInt(s.ID, 10),
		"code", s.Code,
		"author", caller.String(),
	)
	return s.ID
}

func publishSpecInternal(c *Charter, code, title, content string, author address, cits []Citation) *LivingSpec {
	nowH := runtime.ChainHeight()
	s := &LivingSpec{
		ID:        nextSpecID,
		CharterID: c.ID,
		Code:      code,
		Title:     title,
		Author:    author,
		Version:   1,
		Content:   content,
		Citations: cits,
		CoAuthors: []CoAuthorShare{
			{Author: author, Units: InitialAuthorUnits},
		},
		Revisions: []SpecRevision{
			{
				Version:     1,
				PRID:        0,
				Author:      author,
				BlockHeight: nowH,
				Content:     content,
			},
		},
		CreatedHeight: nowH,
		UpdatedHeight: nowH,
	}
	nextSpecID++
	specs.Set(padID(s.ID), s)
	c.SpecIDs = append(c.SpecIDs, s.ID)
	return s
}

// parseCitations parses "specID:bps,specID:bps" enforcing:
//   - <= MaxCitationsPerSpec (5)
//   - strictly acyclic: citedSpecID < newSpecID and cited spec exists
//   - unique citedSpecIDs
//   - sum(bps) <= MaxTotalCitationBps (2000 bps)
func parseCitations(raw string, newSpecID int64) []Citation {
	raw = strings.TrimSpace(raw)
	if raw == "" {
		return nil
	}
	parts := strings.Split(raw, ",")
	if len(parts) > MaxCitationsPerSpec {
		panic(ufmt.Sprintf("colophon: at most %d citations per spec", MaxCitationsPerSpec))
	}
	seen := make(map[int64]bool, len(parts))
	out := make([]Citation, 0, len(parts))
	var totalBps int64
	for _, p := range parts {
		kv := strings.Split(strings.TrimSpace(p), ":")
		if len(kv) != 2 {
			panic("colophon: invalid citation syntax (expected specID:bps)")
		}
		cid, err1 := strconv.ParseInt(strings.TrimSpace(kv[0]), 10, 64)
		bps, err2 := strconv.ParseInt(strings.TrimSpace(kv[1]), 10, 64)
		if err1 != nil || err2 != nil || cid <= 0 || bps <= 0 {
			panic("colophon: invalid citation specID or bps")
		}
		if cid >= newSpecID {
			panic("colophon: acyclic citation rule violated (citedSpecID must be < newSpecID)")
		}
		if seen[cid] {
			panic("colophon: duplicate citation specID")
		}
		if _, ok := getSpec(cid); !ok {
			panic("colophon: cited spec does not exist: " + strconv.FormatInt(cid, 10))
		}
		seen[cid] = true
		totalBps += bps
		if totalBps > MaxTotalCitationBps {
			panic(ufmt.Sprintf("colophon: total citation split %d bps exceeds max %d bps", totalBps, MaxTotalCitationBps))
		}
		out = append(out, Citation{CitedSpecID: cid, Bps: bps})
	}
	return out
}

// TipSpec sends voluntary ugnot patronage to a Living Specification via direct
// EOA MsgCall (-send). Splits zero-dust across 1-hop directly cited specs and
// the spec's Co-Author Provenance Ledger into the segregated ClaimablePatronage
// pull-ledger (never mixed into GovernanceTreasuryUgnot).
func TipSpec(cur realm, specID int64) {
	runtime.AssertOriginCall()
	if !cur.Previous().IsUserCall() {
		panic("colophon: direct user call (maketx call) required for TipSpec")
	}
	s := mustGetSpec(specID)
	caller := cur.Previous().Address()

	sent := unsafe.OriginSend().AmountOf("ugnot")
	if sent < MinTipUgnot {
		panic(ufmt.Sprintf("colophon: TipSpec requires >= %d ugnot", MinTipUgnot))
	}

	s.TotalTipsUgnot += sent
	distributePatronage(s, "", sent)

	chain.Emit("SpecTipped",
		"specID", strconv.FormatInt(s.ID, 10),
		"tipper", caller.String(),
		"ugnot", strconv.FormatInt(sent, 10),
	)
}

// ClaimPatronage withdraws the caller's full accrued ClaimablePatronage balance
// using Checks-Effects-Interactions against the segregated pull-payment ledger.
func ClaimPatronage(cur realm) int64 {
	caller := cur.Previous().Address()
	bal := getClaimable(caller)
	if bal <= 0 {
		panic("colophon: no claimable patronage balance")
	}

	// Effects before external coin transfer.
	claimablePatronage.Set(caller.String(), int64(0))
	totalClaimablePatronage -= bal

	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), caller, chain.NewCoins(chain.NewCoin("ugnot", bal)))

	chain.Emit("PatronageClaimed",
		"recipient", caller.String(),
		"ugnot", strconv.FormatInt(bal, 10),
	)
	return bal
}

// distributePatronage credits exact zero-dust ugnot patronage into the
// segregated ClaimablePatronage pull-ledger:
//   - If proposer != "" (PR execution grant): ProposerGrantBps (50%) goes
//     directly to proposer, up to 20% to 1-hop direct citations, remainder to
//     spec CoAuthors; all rounding dust goes to proposer.
//   - If proposer == "" (direct TipSpec): up to 20% goes to 1-hop direct
//     citations, remainder to spec CoAuthors; all rounding dust goes to spec.Author.
//
// Conservation guarantee: sum(all credits) == amountUgnot with ZERO dust lost.
func distributePatronage(spec *LivingSpec, proposer address, amountUgnot int64) {
	if amountUgnot <= 0 {
		return
	}

	var credited int64

	// 1. 1-hop direct normative citation royalties (strictly non-recursive, <= 5 citations).
	for _, cit := range spec.Citations {
		citedSpec, ok := getSpec(cit.CitedSpecID)
		if !ok {
			continue
		}
		citAmt, okMul := conviction.MulDiv(amountUgnot, cit.Bps, conviction.BpsScale)
		if !okMul || citAmt <= 0 {
			continue
		}
		credited += creditCoAuthorPool(citedSpec, citAmt)
	}

	// 2. Direct PR proposer grant (50% of grant on ExecutePR).
	if proposer != "" && proposer.IsValid() {
		propAmt, okMul := conviction.MulDiv(amountUgnot, ProposerGrantBps, conviction.BpsScale)
		if okMul && propAmt > 0 {
			creditClaimable(proposer, propAmt)
			credited += propAmt
		}
	}

	// 3. Remaining pool goes to spec's Co-Author Provenance Ledger.
	remaining := amountUgnot - credited
	if remaining > 0 {
		credited += creditCoAuthorPool(spec, remaining)
	}

	// 4. Zero-dust guarantee: sweep any 1-2 ugnot remainder to primary recipient.
	dust := amountUgnot - credited
	if dust > 0 {
		if proposer != "" && proposer.IsValid() {
			creditClaimable(proposer, dust)
		} else {
			creditClaimable(spec.Author, dust)
		}
	}
}

func creditCoAuthorPool(spec *LivingSpec, poolUgnot int64) int64 {
	if poolUgnot <= 0 {
		return 0
	}
	var totalUnits int64
	for _, ca := range spec.CoAuthors {
		totalUnits += ca.Units
	}
	if totalUnits <= 0 || len(spec.CoAuthors) == 0 {
		creditClaimable(spec.Author, poolUgnot)
		return poolUgnot
	}
	var credited int64
	for _, ca := range spec.CoAuthors {
		share, ok := conviction.MulDiv(poolUgnot, ca.Units, totalUnits)
		if ok && share > 0 {
			creditClaimable(ca.Author, share)
			credited += share
		}
	}
	dust := poolUgnot - credited
	if dust > 0 {
		creditClaimable(spec.Author, dust)
		credited += dust
	}
	return credited
}

// SeedFreshDemoCycle creates a fresh executable Patch PR in tavern-sandbox
// targeting the live current FeeBps on colophon_target so judges can execute
// repeatable ~25-second end-to-end live verification cycles without redeploying.
func SeedFreshDemoCycle(cur realm) int64 {
	caller := cur.Previous().Address()
	sandboxIDVal := charterBySlug.Get("tavern-sandbox")
	if sandboxIDVal == nil {
		panic("colophon: tavern-sandbox charter missing")
	}
	sandbox := mustGetCharter(sandboxIDVal.(int64))

	// Reuse the canonical sandbox spec and isolated parameter for each cycle.
	spec := mustGetSpec(3)
	liveFee, ok := colophon_target.GetGovernedParam("SandboxFeeBps")
	if !ok {
		panic("colophon: SandboxFeeBps missing on colophon_target")
	}
	nextFee := "150"
	if liveFee == "150" {
		nextFee = "200"
	} else if liveFee == "200" {
		nextFee = "250"
	}

	proposed := strings.Replace(spec.Content, "@param[SandboxFeeBps] = "+liveFee, "@param[SandboxFeeBps] = "+nextFee, 1)
	var grant int64
	if sandbox.GovernanceTreasuryUgnot >= 20_000 {
		// Request 10% of treasury so both spend-proportional threshold and Ragequit are visible.
		grant = sandbox.GovernanceTreasuryUgnot / 10
	}

	pr := submitPatchPRInternal(
		sandbox,
		spec,
		caller,
		"Adjust sandbox fee from "+liveFee+" to "+nextFee,
		"Repeatable fast-cycle demonstration of Myers diff ParamBinding, conviction threshold, Minority Ragequit, and cross(cur) execution.",
		proposed,
		grant,
		DefaultProposerUnits,
		colophon_target.TargetPkgPath(),
		"SandboxFeeBps",
		liveFee,
		nextFee,
	)

	chain.Emit("DemoCycleSeeded",
		"specID", strconv.FormatInt(spec.ID, 10),
		"prID", strconv.FormatInt(pr.ID, 10),
		"oldVal", liveFee,
		"newVal", nextFee,
	)
	return pr.ID
}

// TotalGovernanceTreasuryUgnot returns the sum of all Charters' GovernanceTreasuryUgnot.
func TotalGovernanceTreasuryUgnot() int64 {
	var total int64
	charters.Iterate("", "", func(_ string, v any) bool {
		total += v.(*Charter).GovernanceTreasuryUgnot
		return false
	})
	return total
}

// TotalClaimablePatronageUgnot returns the segregated ClaimablePatronage ledger sum.
func TotalClaimablePatronageUgnot() int64 {
	return totalClaimablePatronage
}

// ClaimableOf returns the claimable ugnot patronage for addr.
func ClaimableOf(addr address) int64 {
	return getClaimable(addr)
}

func validSlug(s string) bool {
	if len(s) < 2 || len(s) > MaxSlugLen {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		isLower := c >= 'a' && c <= 'z'
		isDigit := c >= '0' && c <= '9'
		isDash := c == '-' && i > 0 && i < len(s)-1
		if !isLower && !isDigit && !isDash {
			return false
		}
	}
	return true
}
