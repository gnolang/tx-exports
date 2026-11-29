package ward

import (
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/g19qemss87e5mw20naq3734fk2uhh2vws9wkvxzt/svgui"
)

const defaultRealmRelPath = "/r/g19qemss87e5mw20naq3734fk2uhh2vws9wkvxzt/ward"

// Render serves Ward's zero-backend gnoweb v1.6+ Operations Console and
// machine-readable gnomcp policy manifests. Purely read-only (no cur realm).
//
// Routes:
//   - ""              : Protocol Overview + Active Vaults + CreateVault form
//   - "vault/<id>"    : Vault Dashboard (SVG Delegation Tree, Gauges, Forensic Strip, Grant & Freeze controls)
//   - "cap/<id>"      : Single Capability Inspector (Ancestry Attenuation Chain, SubDelegate form, Cascade Revoke)
//   - "agent/<addr>"  : Machine-readable gnomcp Policy Manifest (Markdown + escaped JSON block)
func Render(path string) string {
	clean := strings.Trim(strings.TrimSpace(path), "/")
	if clean == "" {
		return renderHome()
	}

	parts := strings.Split(clean, "/")
	if len(parts) == 2 {
		switch parts[0] {
		case "vault":
			id, err := strconv.ParseUint(parts[1], 10, 64)
			if err != nil {
				return renderNotFound("Invalid vault ID: " + safeInline(parts[1]))
			}
			return renderVault(id)
		case "cap":
			id, err := strconv.ParseUint(parts[1], 10, 64)
			if err != nil {
				return renderNotFound("Invalid capability ID: " + safeInline(parts[1]))
			}
			return renderCap(id)
		case "agent":
			return renderAgentManifest(parts[1])
		}
	}

	return renderNotFound("Unknown route: " + safeInline(clean))
}

func realmRelPath() string {
	pkg := unsafe.CurrentRealm().PkgPath()
	if strings.HasPrefix(pkg, "gno.land/") {
		return strings.TrimPrefix(pkg, "gno.land")
	}
	return defaultRealmRelPath
}

// safeInline sanitizes user-controlled strings for inline markdown and escapes
// literal '$' so gnoweb's math extension never misinterprets tickers or text.
func safeInline(s string) string {
	return strings.ReplaceAll(sanitize.InlineText(s), "$", `\$`)
}

// safeCell sanitizes user-controlled strings for markdown table cells and
// escapes literal '$'.
func safeCell(s string) string {
	return strings.ReplaceAll(sanitize.TableCell(s), "$", `\$`)
}

func renderHome() string {
	base := realmRelPath()
	nowUnix := time.Now().Unix()

	var b strings.Builder
	b.Grow(4096)

	b.WriteString("# Ward — Hierarchical OCap Firewall & Rate-Limited Vaults\n\n")
	b.WriteString("On-chain **Object-Capability (OCap) delegation trees**, deterministic **integer Token-Bucket rate limiters**, **1-click cascading DFS subtree revocation**, and a composable **`cross(cur)` firewall** for AI agents and DAO treasuries.\n\n")

	b.WriteString("> [!NOTE] Beyond Single-Hop Session Keys\n")
	b.WriteString("> Flat EOA session keys cap lifetime spend in one hop. Ward adds **multi-hop monotonic sub-delegation** (`DAO -> Coordinator -> Worker`), **burst-throttled token buckets** (blocking 1-block prompt-injection drains), **instant subtree kill-switches**, and **cross-realm scope verification**.\n\n")

	// Live KPI Cards
	b.WriteString("<gno-columns>\n")
	b.WriteString("<gno-frame>\n")
	b.WriteString("### Active Vaults\n\n")
	b.WriteString("**" + strconv.Itoa(vaults.Size()) + "** vaults | **" + strconv.Itoa(caps.Size()) + "** capabilities\n")
	b.WriteString("</gno-frame>\n")
	b.WriteString("<gno-columns-sep />\n")
	b.WriteString("<gno-frame>\n")
	b.WriteString("### Firewall Decisions\n\n")
	b.WriteString("**" + strconv.FormatUint(totalAllowedCount, 10) + "** allowed | **" + strconv.FormatUint(totalBlockedCount, 10) + "** blocked\n")
	b.WriteString("</gno-frame>\n")
	b.WriteString("<gno-columns-sep />\n")
	b.WriteString("<gno-frame>\n")
	b.WriteString("### Protected Volume\n\n")
	b.WriteString("**" + svgui.FormatUGNOT(totalVolumeUGNOT) + "** settled\n")
	b.WriteString("</gno-frame>\n")
	b.WriteString("</gno-columns>\n\n")

	// Active Vaults table (bounded <= 25 via AVL ReverseIterate)
	b.WriteString("## Vault Registry\n\n")
	if vaults.Size() == 0 {
		b.WriteString("_No vaults deployed yet. Create the first Ward vault below._\n\n")
	} else {
		b.WriteString("| ID | Vault | Owner | Balance | Caps | Status | Console |\n")
		b.WriteString("| --- | --- | --- | --- | --- | --- | --- |\n")
		shown := 0
		vaults.ReverseIterate("", "", func(_ string, val any) bool {
			if shown >= maxPageSize {
				return true
			}
			v, ok := val.(*Vault)
			if !ok {
				return false
			}
			st := StatusActive
			if v.frozen {
				st = StatusFrozen
			}
			idStr := strconv.FormatUint(v.id, 10)
			b.WriteString("| #" + idStr +
				" | " + safeCell(v.label) +
				" | `" + svgui.ShortAddr(v.owner.String()) + "`" +
				" | " + svgui.FormatUGNOT(v.balance) +
				" | " + strconv.Itoa(v.capCount) +
				" | **" + st + "**" +
				" | [Inspect](" + base + ":vault/" + idStr + ") |\n")
			shown++
			return false
		})
		if vaults.Size() > maxPageSize {
			b.WriteString("\n_Showing latest " + strconv.Itoa(maxPageSize) + " of " + strconv.Itoa(vaults.Size()) + " vaults._\n")
		}
		b.WriteString("\n")
	}

	// Recent Global Forensic Strip (bounded <= 24)
	recentBars := collectRecentAudits(0, 24)
	if len(recentBars) > 0 {
		b.WriteString("## Global Firewall Telemetry\n\n")
		b.WriteString(svgui.MarkdownImage("Ward Global Forensic Strip", svgui.RenderAuditStrip(recentBars)))
		b.WriteString("\n\n")
	}

	// Create Vault interactive gnoweb form
	b.WriteString("## Create a Ward Vault\n\n")
	b.WriteString("<gno-frame>\n")
	b.WriteString("<gno-form exec=\"CreateVault\">\n")
	b.WriteString("<gno-input name=\"label\" type=\"text\" placeholder=\"Vault Label (e.g. AI Research Treasury)\" required=\"true\" />\n")
	b.WriteString("</gno-form>\n")
	b.WriteString("</gno-frame>\n\n")

	b.WriteString("---\n")
	b.WriteString("_Timestamp: unix " + strconv.FormatInt(nowUnix, 10) + " | AI agents: query `agent/<bech32>` or `GetAgentPolicy` via `vm/qeval_json`._\n")
	return b.String()
}

func renderVault(vaultID uint64) string {
	v := getVault(vaultID)
	if v == nil {
		return renderNotFound("Vault #" + strconv.FormatUint(vaultID, 10) + " not found.")
	}

	base := realmRelPath()
	idStr := strconv.FormatUint(v.id, 10)
	nowUnix := time.Now().Unix()

	var b strings.Builder
	b.Grow(6144)

	b.WriteString("# Vault #" + idStr + " — " + safeInline(v.label) + "\n\n")
	b.WriteString("<gno-button href=\"" + base + "\" label=\"Back to Overview\" variant=\"outline\" /> ")
	if v.frozen {
		b.WriteString("<gno-button href=\"" + base + "$help&func=Unfreeze&vaultID=" + idStr + "\" label=\"Unfreeze Vault\" variant=\"success\" />\n\n")
		b.WriteString("> [!CAUTION] Vault Frozen\n")
		b.WriteString("> All capability executions and sub-delegations are halted. Reason: " + safeInline(v.freezeReason) + "\n\n")
	} else {
		b.WriteString("<gno-button href=\"" + base + "$help&func=EmergencyFreeze&vaultID=" + idStr + "&reason=Compromised+Agent\" label=\"Emergency Freeze Vault\" variant=\"caution\" />\n\n")
	}

	// Summary cards
	b.WriteString("<gno-columns>\n")
	b.WriteString("<gno-frame>\n")
	b.WriteString("### Treasury Balance\n\n")
	b.WriteString("**" + svgui.FormatUGNOT(v.balance) + "** (`" + strconv.FormatInt(v.balance, 10) + "` ugnot)\n")
	b.WriteString("</gno-frame>\n")
	b.WriteString("<gno-columns-sep />\n")
	b.WriteString("<gno-frame>\n")
	b.WriteString("### Vault Owner\n\n")
	b.WriteString("`" + v.owner.String() + "`\n")
	b.WriteString("</gno-frame>\n")
	b.WriteString("<gno-columns-sep />\n")
	b.WriteString("<gno-frame>\n")
	b.WriteString("### Capabilities & Audits\n\n")
	b.WriteString("**" + strconv.Itoa(v.capCount) + "** caps | **" + strconv.Itoa(v.auditCount) + "** events\n")
	b.WriteString("</gno-frame>\n")
	b.WriteString("</gno-columns>\n\n")

	// Collect bounded capabilities for tree + table + top gauges
	capSnaps := make([]CapSnapshot, 0, maxPageSize)
	treeNodes := make([]svgui.TreeNode, 0, maxPageSize)
	vaultCaps.Iterate(pairStart(v.id), pairEnd(v.id), func(_ string, val any) bool {
		if len(capSnaps) >= maxPageSize {
			return true
		}
		cid, ok := val.(uint64)
		if !ok {
			return false
		}
		c := getCap(cid)
		if c == nil {
			return false
		}
		snap := c.snapshot(v, nowUnix)
		capSnaps = append(capSnaps, snap)
		treeNodes = append(treeNodes, svgui.TreeNode{
			ID:          snap.ID,
			ParentID:    snap.ParentID,
			Depth:       snap.Depth,
			Label:       snap.Label,
			Grantee:     snap.Grantee.String(),
			Status:      snap.Status,
			MaxPerTx:    snap.MaxPerTx,
			BucketRem:   snap.BucketRemaining,
			BucketCap:   snap.BucketCapacity,
			Spent:       snap.SpentTotal,
			Allowance:   snap.TotalAllowance,
			TargetRealm: snap.TargetRealm,
		})
		return false
	})

	// 1. Hierarchical SVG Delegation Tree
	b.WriteString("## Delegation Tree\n\n")
	b.WriteString(svgui.MarkdownImage("Delegation Tree for Vault "+idStr, svgui.RenderDelegationTree(v.label, v.balance, v.frozen, treeNodes)))
	b.WriteString("\n\n")

	// 2. Live Token-Bucket Burn-Rate Gauges (top 3 capabilities)
	if len(capSnaps) > 0 {
		b.WriteString("## Live Token-Bucket Gauges\n\n")
		limit := len(capSnaps)
		if limit > 3 {
			limit = 3
		}
		for i := 0; i < limit; i++ {
			s := capSnaps[i]
			gaugeLabel := "#" + strconv.FormatUint(s.ID, 10) + " " + s.Label
			b.WriteString(svgui.MarkdownImage("Bucket Gauge "+strconv.FormatUint(s.ID, 10), svgui.RenderBucketGauge(gaugeLabel, s.BucketRemaining, s.BucketCapacity, s.SpentTotal, s.TotalAllowance, s.Status)))
			b.WriteString("\n\n")
		}
	}

	// 3. Capability Table with 1-Click Inspect & Cascade Revoke
	b.WriteString("## Delegated Capabilities\n\n")
	if len(capSnaps) == 0 {
		b.WriteString("_No capabilities granted on this vault yet._\n\n")
	} else {
		b.WriteString("| Cap | Parent | Label | Grantee | Scope | Max/Tx | Bucket Ready | Spent / Total | Status | Actions |\n")
		b.WriteString("| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |\n")
		for _, s := range capSnaps {
			cidStr := strconv.FormatUint(s.ID, 10)
			parentCol := "Vault"
			if s.ParentID > 0 {
				parentCol = "[#" + strconv.FormatUint(s.ParentID, 10) + "](" + base + ":cap/" + strconv.FormatUint(s.ParentID, 10) + ")"
			}
			scopeCol := "native"
			if s.TargetRealm == "*" {
				scopeCol = "any-realm"
			} else if s.TargetRealm != "" {
				scopeCol = "`" + safeCell(s.TargetRealm) + "`"
			}
			actions := "[Inspect](" + base + ":cap/" + cidStr + ")"
			if s.Status != StatusRevoked {
				actions += " · <gno-button href=\"" + base + "$help&func=RevokeSubtree&capID=" + cidStr + "\" label=\"Revoke\" variant=\"warning\" />"
			}
			b.WriteString("| [#" + cidStr + "](" + base + ":cap/" + cidStr + ")" +
				" | " + parentCol +
				" | " + safeCell(s.Label) +
				" | [" + svgui.ShortAddr(s.Grantee.String()) + "](" + base + ":agent/" + s.Grantee.String() + ")" +
				" | " + scopeCol +
				" | " + svgui.FormatUGNOT(s.MaxPerTx) +
				" | " + svgui.FormatUGNOT(s.BucketRemaining) + " / " + svgui.FormatUGNOT(s.BucketCapacity) +
				" | " + svgui.FormatUGNOT(s.SpentTotal) + " / " + svgui.FormatUGNOT(s.TotalAllowance) +
				" | **" + s.Status + "**" +
				" | " + actions + " |\n")
		}
		b.WriteString("\n")
	}

	// 4. Forensic Audit Strip + Table (bounded <= 25 newest first)
	b.WriteString("## Firewall Forensic Log\n\n")
	bars := collectRecentAudits(v.id, 24)
	b.WriteString(svgui.MarkdownImage("Vault Forensic Audit Strip", svgui.RenderAuditStrip(bars)))
	b.WriteString("\n\n")

	if v.auditCount > 0 {
		b.WriteString("| # | Outcome | Action | Cap | Amount | Source / Detail | Height |\n")
		b.WriteString("| --- | --- | --- | --- | --- | --- | --- |\n")
		shown := 0
		vaultAudits.ReverseIterate(pairStart(v.id), pairEnd(v.id), func(_ string, val any) bool {
			if shown >= maxPageSize {
				return true
			}
			aid, ok := val.(uint64)
			if !ok {
				return false
			}
			ev := getAudit(aid)
			if ev == nil {
				return false
			}
			capCol := "-"
			if ev.capID > 0 {
				capCol = "#" + strconv.FormatUint(ev.capID, 10)
			}
			amtCol := "-"
			if ev.amount > 0 {
				amtCol = svgui.FormatUGNOT(ev.amount)
			}
			b.WriteString("| " + strconv.FormatUint(ev.id, 10) +
				" | **" + safeCell(ev.outcome) + "**" +
				" | `" + safeCell(ev.action) + "`" +
				" | " + capCol +
				" | " + amtCol +
				" | " + safeCell(ev.detail) +
				" | " + strconv.FormatInt(ev.blockHeight, 10) + " |\n")
			shown++
			return false
		})
		b.WriteString("\n")
	}

	// 5. Issue Root Grant Form (strictly visible readonly vaultID — zero hidden inputs!)
	b.WriteString("## Issue Root Capability Grant\n\n")
	b.WriteString("<gno-frame>\n")
	b.WriteString("<gno-form exec=\"Grant\">\n")
	b.WriteString("<gno-input name=\"vaultID\" type=\"number\" value=\"" + idStr + "\" readonly=\"true\" placeholder=\"Vault ID\" />\n")
	b.WriteString("<gno-input name=\"grantee\" type=\"text\" placeholder=\"Agent Address (g1...)\" required=\"true\" />\n")
	b.WriteString("<gno-input name=\"label\" type=\"text\" placeholder=\"Role Label (e.g. Coordinator Agent)\" required=\"true\" />\n")
	b.WriteString("<gno-input name=\"maxPerTx\" type=\"number\" placeholder=\"Max Per Tx (ugnot)\" required=\"true\" />\n")
	b.WriteString("<gno-input name=\"bucketCap\" type=\"number\" placeholder=\"Token Bucket Capacity (ugnot)\" required=\"true\" />\n")
	b.WriteString("<gno-input name=\"refillPerSec\" type=\"number\" placeholder=\"Refill Rate (ugnot/sec)\" required=\"true\" />\n")
	b.WriteString("<gno-input name=\"totalAllowance\" type=\"number\" placeholder=\"Total Lifetime Allowance (ugnot)\" required=\"true\" />\n")
	b.WriteString("<gno-input name=\"targetRealm\" type=\"text\" placeholder=\"Target Realm ('', '*', or gno.land/r/...)\" />\n")
	b.WriteString("<gno-input name=\"allowedFuncsCSV\" type=\"text\" placeholder=\"Allowed Funcs ('*' or ExecuteTransfer,PayTask)\" required=\"true\" />\n")
	b.WriteString("<gno-input name=\"expiresAtUnix\" type=\"number\" placeholder=\"Expiry Unix Timestamp (0 = never)\" required=\"true\" />\n")
	b.WriteString("<gno-input name=\"maxDepth\" type=\"number\" placeholder=\"Max Sub-Delegation Depth (0..8)\" required=\"true\" />\n")
	b.WriteString("</gno-form>\n")
	b.WriteString("</gno-frame>\n")

	return b.String()
}

func renderCap(capID uint64) string {
	c := getCap(capID)
	if c == nil {
		return renderNotFound("Capability #" + strconv.FormatUint(capID, 10) + " not found.")
	}
	v := getVault(c.vaultID)
	base := realmRelPath()
	nowUnix := time.Now().Unix()
	snap := c.snapshot(v, nowUnix)
	idStr := strconv.FormatUint(snap.ID, 10)
	vStr := strconv.FormatUint(snap.VaultID, 10)

	var b strings.Builder
	b.Grow(4096)

	b.WriteString("# Capability #" + idStr + " — " + safeInline(snap.Label) + "\n\n")
	b.WriteString("<gno-button href=\"" + base + ":vault/" + vStr + "\" label=\"Back to Vault #" + vStr + "\" variant=\"outline\" /> ")
	b.WriteString("<gno-button href=\"" + base + ":agent/" + snap.Grantee.String() + "\" label=\"Agent Manifest\" variant=\"outline\" /> ")
	if snap.Status != StatusRevoked {
		b.WriteString("<gno-button href=\"" + base + "$help&func=RevokeSubtree&capID=" + idStr + "\" label=\"Cascade Revoke Subtree\" variant=\"caution\" />")
	}
	b.WriteString("\n\n")

	// Live Bucket Gauge SVG
	b.WriteString(svgui.MarkdownImage("Capability Bucket Gauge", svgui.RenderBucketGauge("#"+idStr+" "+snap.Label, snap.BucketRemaining, snap.BucketCapacity, snap.SpentTotal, snap.TotalAllowance, snap.Status)))
	b.WriteString("\n\n")

	// Exact Caveat Specification Table
	scopeText := "Native Vault Transfers Only (`\"\"`)"
	if snap.TargetRealm == "*" {
		scopeText = "Wildcard (`*` — Native & Any Realm)"
	} else if snap.TargetRealm != "" {
		scopeText = "`" + safeCell(snap.TargetRealm) + "`"
	}
	expText := "No Expiry (`0`)"
	if snap.ExpiresAtUnix > 0 {
		expText = "Unix `" + strconv.FormatInt(snap.ExpiresAtUnix, 10) + "`"
	}

	b.WriteString("## Capability Envelope\n\n")
	b.WriteString("| Field | Enforced Bound |\n")
	b.WriteString("| --- | --- |\n")
	b.WriteString("| Status | **" + snap.Status + "** |\n")
	b.WriteString("| Depth / Remaining Hops | Depth `" + strconv.Itoa(snap.Depth) + "` / MaxDepth `" + strconv.Itoa(snap.MaxDepth) + "` |\n")
	b.WriteString("| Grantor | `" + snap.Grantor.String() + "` |\n")
	b.WriteString("| Grantee | `" + snap.Grantee.String() + "` |\n")
	b.WriteString("| Max Per Tx | " + svgui.FormatUGNOT(snap.MaxPerTx) + " (`" + strconv.FormatInt(snap.MaxPerTx, 10) + "` ugnot) |\n")
	b.WriteString("| Token Bucket | " + svgui.FormatUGNOT(snap.BucketRemaining) + " / " + svgui.FormatUGNOT(snap.BucketCapacity) + " (refill `" + strconv.FormatInt(snap.RefillPerSec, 10) + "` ugnot/s) |\n")
	b.WriteString("| Lifetime Allowance | " + svgui.FormatUGNOT(snap.SpentTotal) + " spent / " + svgui.FormatUGNOT(snap.TotalAllowance) + " cap (" + strconv.FormatUint(snap.TxCount, 10) + " txs) |\n")
	b.WriteString("| Target Realm Scope | " + scopeText + " |\n")
	b.WriteString("| Allowed Functions | `" + safeCell(snap.AllowedFuncs) + "` |\n")
	b.WriteString("| Expiry | " + expText + " |\n\n")

	// Monotonic Attenuation Ancestry Chain (root -> ... -> leaf)
	chainNodes := collectChain(c)
	b.WriteString("## Monotonic Attenuation Chain (Root -> Leaf)\n\n")
	b.WriteString("| Hop | Cap | Label | Max/Tx | Bucket Cap | Refill/s | Allowance | MaxDepth | Status |\n")
	b.WriteString("| --- | --- | --- | --- | --- | --- | --- | --- | --- |\n")
	for i := len(chainNodes) - 1; i >= 0; i-- {
		n := chainNodes[i]
		ns := n.snapshot(v, nowUnix)
		nid := strconv.FormatUint(ns.ID, 10)
		b.WriteString("| L" + strconv.Itoa(ns.Depth) +
			" | [#" + nid + "](" + base + ":cap/" + nid + ")" +
			" | " + safeCell(ns.Label) +
			" | " + svgui.FormatUGNOT(ns.MaxPerTx) +
			" | " + svgui.FormatUGNOT(ns.BucketCapacity) +
			" | `" + strconv.FormatInt(ns.RefillPerSec, 10) + "`" +
			" | " + svgui.FormatUGNOT(ns.TotalAllowance) +
			" | `" + strconv.Itoa(ns.MaxDepth) + "`" +
			" | **" + ns.Status + "** |\n")
	}
	b.WriteString("\n")

	// Sub-Delegate form (only if cap allows further hops and is not revoked)
	if snap.MaxDepth > 0 && snap.Status != StatusRevoked {
		b.WriteString("## Sub-Delegate Attenuated Child Capability\n\n")
		b.WriteString("> [!TIP] Strict Monotonic Attenuation\n")
		b.WriteString("> Every child bound must satisfy `child <= parent`, `child.maxDepth < " + strconv.Itoa(snap.MaxDepth) + "`, and `child.allowedFuncs` must be a subset of `" + safeInline(snap.AllowedFuncs) + "`.\n\n")
		b.WriteString("<gno-frame>\n")
		b.WriteString("<gno-form exec=\"SubDelegate\">\n")
		b.WriteString("<gno-input name=\"parentCapID\" type=\"number\" value=\"" + idStr + "\" readonly=\"true\" placeholder=\"Parent Capability ID\" />\n")
		b.WriteString("<gno-input name=\"grantee\" type=\"text\" placeholder=\"Sub-Agent Address (g1...)\" required=\"true\" />\n")
		b.WriteString("<gno-input name=\"label\" type=\"text\" placeholder=\"Worker Role Label\" required=\"true\" />\n")
		b.WriteString("<gno-input name=\"maxPerTx\" type=\"number\" placeholder=\"Child Max Per Tx (<= " + strconv.FormatInt(snap.MaxPerTx, 10) + ")\" required=\"true\" />\n")
		b.WriteString("<gno-input name=\"bucketCap\" type=\"number\" placeholder=\"Child Bucket Cap (<= " + strconv.FormatInt(snap.BucketCapacity, 10) + ")\" required=\"true\" />\n")
		b.WriteString("<gno-input name=\"refillPerSec\" type=\"number\" placeholder=\"Child Refill/s (<= " + strconv.FormatInt(snap.RefillPerSec, 10) + ")\" required=\"true\" />\n")
		b.WriteString("<gno-input name=\"totalAllowance\" type=\"number\" placeholder=\"Child Allowance (<= " + strconv.FormatInt(snap.AllowanceLeft, 10) + ")\" required=\"true\" />\n")
		b.WriteString("<gno-input name=\"targetRealm\" type=\"text\" placeholder=\"Target Realm (narrow or match parent)\" />\n")
		b.WriteString("<gno-input name=\"allowedFuncsCSV\" type=\"text\" placeholder=\"Allowed Funcs Subset\" required=\"true\" />\n")
		b.WriteString("<gno-input name=\"expiresAtUnix\" type=\"number\" placeholder=\"Expiry Unix (<= parent expiry)\" required=\"true\" />\n")
		b.WriteString("<gno-input name=\"maxDepth\" type=\"number\" placeholder=\"Child MaxDepth (0.." + strconv.Itoa(snap.MaxDepth-1) + ")\" required=\"true\" />\n")
		b.WriteString("</gno-form>\n")
		b.WriteString("</gno-frame>\n")
	}

	return b.String()
}

func renderAgentManifest(rawAddr string) string {
	addr := address(rawAddr)
	if !addr.IsValid() {
		return renderNotFound("Invalid agent bech32 address: " + safeInline(rawAddr))
	}

	base := realmRelPath()
	nowUnix := time.Now().Unix()
	policy := GetAgentPolicy(addr)

	var b strings.Builder
	b.Grow(3072)

	b.WriteString("# Agent Policy Manifest\n\n")
	b.WriteString("<gno-button href=\"" + base + "\" label=\"Back to Overview\" variant=\"outline\" />\n\n")
	b.WriteString("**Agent**: `" + addr.String() + "` | **Active Caps**: `" + strconv.Itoa(policy.ActiveCount) + "` / `" + strconv.Itoa(policy.TotalCount) + "` | **Checked At**: unix `" + strconv.FormatInt(nowUnix, 10) + "`\n\n")

	b.WriteString("> [!NOTE] gnomcp Discovery\n")
	b.WriteString("> AI agents can inspect their live permission envelope via `gno_render` on this route or via typed `vm/qeval_json` calling `GetAgentPolicy(address(\"" + addr.String() + "\"))`.\n\n")

	if len(policy.Capabilities) > 0 {
		b.WriteString("| Cap | Vault | Status | Target Realm | Allowed Funcs | Max/Tx | Bucket Ready | Allowance Left |\n")
		b.WriteString("| --- | --- | --- | --- | --- | --- | --- | --- |\n")
		for _, s := range policy.Capabilities {
			cidStr := strconv.FormatUint(s.ID, 10)
			vidStr := strconv.FormatUint(s.VaultID, 10)
			scope := s.TargetRealm
			if scope == "" {
				scope = "(native)"
			}
			b.WriteString("| [#" + cidStr + "](" + base + ":cap/" + cidStr + ")" +
				" | [Vault #" + vidStr + "](" + base + ":vault/" + vidStr + ")" +
				" | **" + s.Status + "**" +
				" | `" + safeCell(scope) + "`" +
				" | `" + safeCell(s.AllowedFuncs) + "`" +
				" | " + svgui.FormatUGNOT(s.MaxPerTx) +
				" | " + svgui.FormatUGNOT(s.BucketRemaining) +
				" | " + svgui.FormatUGNOT(s.AllowanceLeft) + " |\n")
		}
		b.WriteString("\n")
	}

	// Machine-readable JSON manifest block (every dynamic string escaped via strconv.Quote).
	b.WriteString("## Machine-Readable Manifest (`gnomcp`)\n\n")
	b.WriteString("```json\n{\n")
	b.WriteString("  \"agent\": " + strconv.Quote(addr.String()) + ",\n")
	b.WriteString("  \"checked_at_unix\": " + strconv.FormatInt(nowUnix, 10) + ",\n")
	b.WriteString("  \"active_count\": " + strconv.Itoa(policy.ActiveCount) + ",\n")
	b.WriteString("  \"capabilities\": [")
	for i, s := range policy.Capabilities {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString("\n    {")
		b.WriteString("\"cap_id\": " + strconv.FormatUint(s.ID, 10))
		b.WriteString(", \"vault_id\": " + strconv.FormatUint(s.VaultID, 10))
		b.WriteString(", \"status\": " + strconv.Quote(s.Status))
		b.WriteString(", \"target_realm\": " + strconv.Quote(s.TargetRealm))
		b.WriteString(", \"allowed_funcs\": " + strconv.Quote(s.AllowedFuncs))
		b.WriteString(", \"max_per_tx\": " + strconv.FormatInt(s.MaxPerTx, 10))
		b.WriteString(", \"bucket_remaining\": " + strconv.FormatInt(s.BucketRemaining, 10))
		b.WriteString(", \"bucket_capacity\": " + strconv.FormatInt(s.BucketCapacity, 10))
		b.WriteString(", \"refill_per_sec\": " + strconv.FormatInt(s.RefillPerSec, 10))
		b.WriteString(", \"allowance_left\": " + strconv.FormatInt(s.AllowanceLeft, 10))
		b.WriteString(", \"expires_at_unix\": " + strconv.FormatInt(s.ExpiresAtUnix, 10))
		b.WriteString(", \"max_depth\": " + strconv.Itoa(s.MaxDepth))
		b.WriteString("}")
	}
	if len(policy.Capabilities) > 0 {
		b.WriteString("\n  ")
	}
	b.WriteString("]\n}\n```\n")
	return b.String()
}

func renderNotFound(msg string) string {
	base := realmRelPath()
	return "# Ward — Not Found\n\n> [!WARNING]\n> " + msg + "\n\n<gno-button href=\"" + base + "\" label=\"Return to Ward Overview\" variant=\"outline\" />\n"
}

// collectRecentAudits returns up to limit audit bars ordered oldest -> newest
// for left-to-right forensic timeline rendering.
func collectRecentAudits(vaultID uint64, limit int) []svgui.AuditBar {
	rev := make([]svgui.AuditBar, 0, limit)
	if vaultID == 0 {
		audits.ReverseIterate("", "", func(_ string, val any) bool {
			if len(rev) >= limit {
				return true
			}
			ev, ok := val.(*AuditEvent)
			if !ok {
				return false
			}
			rev = append(rev, svgui.AuditBar{
				ID:        ev.id,
				Outcome:   ev.outcome,
				Action:    ev.action,
				Amount:    ev.amount,
				Timestamp: ev.timestamp,
			})
			return false
		})
	} else {
		vaultAudits.ReverseIterate(pairStart(vaultID), pairEnd(vaultID), func(_ string, val any) bool {
			if len(rev) >= limit {
				return true
			}
			aid, ok := val.(uint64)
			if !ok {
				return false
			}
			ev := getAudit(aid)
			if ev == nil {
				return false
			}
			rev = append(rev, svgui.AuditBar{
				ID:        ev.id,
				Outcome:   ev.outcome,
				Action:    ev.action,
				Amount:    ev.amount,
				Timestamp: ev.timestamp,
			})
			return false
		})
	}

	// Reverse slice so chart reads oldest -> newest left-to-right.
	for i, j := 0, len(rev)-1; i < j; i, j = i+1, j-1 {
		rev[i], rev[j] = rev[j], rev[i]
	}
	return rev
}
