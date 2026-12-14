package vigil

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"

	"gno.land/p/g17jy52z95k4d7y4c25n9els05nfw40layx8ymjr/vigil/pulse"
)

// Render serves a complete, zero-server gnoweb interface:
//
//	""             Overview, live stats, vault directory, and CreateVault form
//	"v/<id>"       Vault detail with on-chain SVG heartbeat ring and action forms
//	"owner/<addr>" Vaults owned by addr
//	"heir/<addr>"  Vaults where addr is a beneficiary
func Render(path string) string {
	now := time.Now().Unix()
	switch {
	case path == "":
		return renderHome(now)
	case strings.HasPrefix(path, "v/"):
		idStr := strings.TrimPrefix(path, "v/")
		id, err := strconv.ParseUint(idStr, 10, 64)
		if err != nil {
			return "# Vault not found\n\nInvalid vault ID.\n"
		}
		return renderVault(id, now)
	case strings.HasPrefix(path, "owner/"):
		addr := strings.TrimPrefix(path, "owner/")
		return renderFiltered("Vaults Owned by "+shortAddr(addr), byOwner, addr+":", now)
	case strings.HasPrefix(path, "heir/"):
		addr := strings.TrimPrefix(path, "heir/")
		return renderFiltered("Vaults Benefiting "+shortAddr(addr), byHeir, addr+":", now)
	default:
		return "# Not Found\n\nUnknown path. Return to [Vigil Home](:).\n"
	}
}

func renderHome(now int64) string {
	var b strings.Builder
	b.WriteString("# Vigil — Keep the Lantern Lit\n\n")
	b.WriteString("**Non-custodial dead-man's switch, GF(256) Shamir threshold recovery shards, multi-asset GNOT + GRC20 vaults, and cross-realm succession on Gno.land.**\n\n")
	if appURL != "" {
		b.WriteString(ufmt.Sprintf("Web App & 60-Second Simulator: [%s](%s)\n\n", appURL, appURL))
	}

	b.WriteString("## Protocol Metrics\n\n")
	b.WriteString("| Metric | Value |\n|---|---|\n")
	b.WriteString(ufmt.Sprintf("| Total Value Locked | **%s** |\n", formatGNOT(totalValueLocked)))
	b.WriteString(ufmt.Sprintf("| Total Distributed | %s |\n", formatGNOT(totalDistributed)))
	b.WriteString(ufmt.Sprintf("| Keeper Bounties Paid | %s |\n", formatGNOT(totalKeeperPaid)))
	b.WriteString(ufmt.Sprintf("| Vaults Created / Settled / Closed | %d / %d / %d |\n", totalVaultsCreated, totalVaultsSettled, totalVaultsClosed))
	b.WriteString(ufmt.Sprintf("| Owner Check-Ins (Grace Vetoes) | %d (%d) |\n\n", totalCheckIns, totalVetoes))
	b.WriteString(ufmt.Sprintf("Quick Owner Action: [Check-In All My Vaults (1 Tx)](%s)\n\n", txlink.Call("CheckInAll")))

	b.WriteString("## Live Vaults\n\n")
	if vaults.Size() == 0 {
		b.WriteString("_No vaults deployed yet. Create the first vault below._\n\n")
	} else {
		b.WriteString("| ID | Title | Status | Locked | Heartbeat / Grace | Keeper | Link |\n")
		b.WriteString("|---|---|---|---|---|---|---|\n")
		count := 0
		vaults.ReverseIterate("", "", func(_ string, v any) bool {
			rec := v.(*VaultRecord)
			st := rec.Switch.StatusAt(now)
			b.WriteString(ufmt.Sprintf("| #%d | %s | `%s` | %s | %s / %s | %s | [Inspect](:v/%d) |\n",
				rec.ID,
				escapeMD(rec.Title),
				st.String(),
				formatGNOT(rec.Balance),
				pulse.FormatDuration(rec.Switch.HeartbeatSec),
				pulse.FormatDuration(rec.Switch.EffectiveGraceSec()),
				formatBps(rec.Switch.KeeperBps),
				rec.ID,
			))
			count++
			return count >= 25
		})
		b.WriteString("\n")
	}

	b.WriteString("## Create a Vault (Native gnoweb Form)\n\n")
	b.WriteString("Attach `-send <amount>ugnot` when signing. Heirs format: `g1addr1:6000,g1addr2:4000` (must sum to `10000`).\n\n")
	b.WriteString("<gno-form exec=\"CreateVault\">\n")
	b.WriteString("  <gno-input name=\"heirsSpec\" placeholder=\"g1heir...:10000\" />\n")
	b.WriteString("  <gno-input name=\"guardian\" placeholder=\"optional g1guardian... (leave empty to disable)\" />\n")
	b.WriteString("  <gno-input name=\"heartbeatSec\" placeholder=\"heartbeat seconds (e.g. 2592000 for 30d)\" />\n")
	b.WriteString("  <gno-input name=\"graceSec\" placeholder=\"grace seconds (e.g. 604800 for 7d)\" />\n")
	b.WriteString("  <gno-input name=\"keeperBps\" placeholder=\"keeper bounty bps 0..500 (e.g. 100 = 1%)\" />\n")
	b.WriteString("  <gno-input name=\"title\" placeholder=\"Vault title (e.g. Family Emergency Vault)\" />\n")
	b.WriteString("  <gno-input name=\"capsule\" placeholder=\"Optional AES-256-GCM encrypted recovery note\" />\n")
	b.WriteString("</gno-form>\n")
	return b.String()
}

func renderVault(id uint64, now int64) string {
	rec := get(id)
	if rec == nil {
		return ufmt.Sprintf("# Vault #%d Not Found\n\nReturn to [Vigil Home](:).\n", id)
	}
	sw := rec.Switch
	st := sw.StatusAt(now)
	pct := sw.ProgressPct(now)

	sub := "Waiting for action"
	switch st {
	case pulse.StatusActive:
		sub = pulse.FormatDuration(sw.RemainingSec(now)) + " until silent"
	case pulse.StatusSilent:
		sub = "Silent — grace ready"
	case pulse.StatusGrace:
		sub = pulse.FormatDuration(sw.RemainingSec(now)) + " grace left"
	case pulse.StatusExecutable:
		sub = "Ready to execute"
	case pulse.StatusSettled:
		sub = "Distributed to heirs"
	case pulse.StatusCanceled:
		sub = "Closed by owner"
	}

	ringURI := pulse.RenderRingDataURI(st, pct, sub)

	var b strings.Builder
	b.WriteString(ufmt.Sprintf("# Vault #%d â€” %s\n\n", rec.ID, escapeMD(rec.Title)))
	b.WriteString(ufmt.Sprintf("![Vault Status Ring](%s)\n\n", ringURI))
	b.WriteString("[â† Back to Vigil Home](:)\n\n")

	b.WriteString("## Vault Parameters\n\n")
	b.WriteString("| Field | Value |\n|---|---|\n")
	b.WriteString(ufmt.Sprintf("| Status | **`%s`** (%s) |\n", st.String(), sub))
	b.WriteString(ufmt.Sprintf("| Owner | [%s](:owner/%s) |\n", sw.Owner.String(), sw.Owner.String()))
	if sw.Guardian != "" {
		used := "available"
		if sw.GuardianUsed {
			used = "used (grace doubled)"
		}
		b.WriteString(ufmt.Sprintf("| Guardian | `%s` (%s) |\n", sw.Guardian.String(), used))
	} else {
		b.WriteString("| Guardian | _Disabled_ |\n")
	}
	b.WriteString(ufmt.Sprintf("| Locked Balance | **%s** (total deposited: %s) |\n", formatGNOT(rec.Balance), formatGNOT(rec.TotalDeposited)))
	b.WriteString(ufmt.Sprintf("| Heartbeat Window | %s |\n", pulse.FormatDuration(sw.HeartbeatSec)))
	b.WriteString(ufmt.Sprintf("| Grace Window | %s |\n", pulse.FormatDuration(sw.EffectiveGraceSec())))
	b.WriteString(ufmt.Sprintf("| Keeper Bounty | %s |\n", formatBps(sw.KeeperBps)))
	if rec.SettledAt > 0 {
		b.WriteString(ufmt.Sprintf("| Settled By | `%s` (bounty paid: %s) |\n", rec.SettledBy.String(), formatGNOT(rec.KeeperBountyPaid)))
	}
	b.WriteString("\n")

	b.WriteString("## Beneficiaries\n\n")
	b.WriteString("| Heir | Share | Shamir Shard |\n|---|---|---|\n")
	for _, h := range sw.Heirs {
		shStatus := "—"
		if s := GetHeirShard(rec.ID, h.Addr); s != "" {
			shStatus = ufmt.Sprintf("Stored (%d B)", len(s))
		}
		b.WriteString(ufmt.Sprintf("| [%s](:heir/%s) | **%s** | %s |\n", h.Addr.String(), h.Addr.String(), formatBps(h.Bps), shStatus))
	}
	b.WriteString("\n")

	if len(rec.Tokens) > 0 {
		b.WriteString("## Multi-Asset GRC20 Holdings\n\n")
		b.WriteString("| Token Symbol | Decimals | Locked Balance |\n|---|---|---|\n")
		for _, t := range rec.Tokens {
			b.WriteString(ufmt.Sprintf("| **%s** | %d | `%d` |\n", escapeMD(t.Symbol), t.Decimals, t.Balance))
		}
		b.WriteString("\n")
	}

	if rec.ShardThreshold >= 2 {
		b.WriteString(ufmt.Sprintf("## GF(256) Threshold Recovery Shards (%d-of-%d Quorum)\n\n", rec.ShardThreshold, len(sw.Heirs)))
		b.WriteString(ufmt.Sprintf("- Stored shards: **%d** | Purged shards (storage refunded): **%d**\n\n", rec.ShardsStored, rec.ShardsPurged))
	}

	b.WriteString("## Encrypted Recovery Capsule\n\n")
	if rec.HasCapsule {
		capVal := GetCapsule(rec.ID)
		b.WriteString(ufmt.Sprintf("Stored on-chain (%d bytes; deleting after settlement refunds storage deposit to the heir):\n\n```text\n%s\n```\n\n", rec.CapsuleBytes, capVal))
	} else if rec.CapsulePurged {
		b.WriteString("_Capsule purged — storage deposit reclaimed._\n\n")
	} else {
		b.WriteString("_No single-key recovery capsule attached._\n\n")
	}

	idArg := strconv.FormatUint(rec.ID, 10)
	b.WriteString("## Actions\n\n")
	switch st {
	case pulse.StatusActive:
		b.WriteString(ufmt.Sprintf("- [Owner Check-In](%s) — reset heartbeat timer\n", txlink.Call("CheckIn", "id", idArg)))
		b.WriteString(ufmt.Sprintf("- [Withdraw & Close](%s) — owner cancels vault and reclaims 100%% GNOT + GRC20\n", txlink.Call("WithdrawAndClose", "id", idArg)))
	case pulse.StatusSilent:
		b.WriteString(ufmt.Sprintf("- [Trigger Grace Period](%s) — permissionless; starts mandatory challenge window\n", txlink.Call("TriggerGrace", "id", idArg)))
		b.WriteString(ufmt.Sprintf("- [Owner Check-In](%s) — prove life and return to ACTIVE\n", txlink.Call("CheckIn", "id", idArg)))
	case pulse.StatusGrace:
		b.WriteString(ufmt.Sprintf("- [Owner Check-In (VETO GRACE)](%s) — immediately cancels grace and returns to ACTIVE\n", txlink.Call("CheckIn", "id", idArg)))
		if sw.Guardian != "" && !sw.GuardianUsed {
			b.WriteString(ufmt.Sprintf("- [Guardian Extend Grace](%s) — doubles grace window once\n", txlink.Call("GuardianExtend", "id", idArg)))
		}
	case pulse.StatusExecutable:
		b.WriteString(ufmt.Sprintf("- [Execute Settlement](%s) — permissionless; distributes GNOT + GRC20 and pays keeper bounty (%s)\n", txlink.Call("Execute", "id", idArg), formatBps(sw.KeeperBps)))
		b.WriteString(ufmt.Sprintf("- [Owner Emergency Check-In](%s) — owner can still reclaim before Execute is called\n", txlink.Call("CheckIn", "id", idArg)))
	case pulse.StatusSettled:
		if rec.HasCapsule {
			b.WriteString(ufmt.Sprintf("- [Heir Purge Capsule](%s) — delete ciphertext and collect storage deposit refund\n", txlink.Call("PurgeCapsule", "id", idArg)))
		}
		if rec.ShardsStored > 0 {
			b.WriteString(ufmt.Sprintf("- [Heir Purge My Shamir Shard](%s) — delete your shard and collect your storage deposit refund\n", txlink.Call("PurgeShard", "id", idArg)))
		}
		if !rec.HasCapsule && rec.ShardsStored == 0 {
			b.WriteString("_Vault fully settled and all recovery storage reclaimed._\n")
		}
	case pulse.StatusCanceled:
		b.WriteString("_Vault was closed by its owner._\n")
	}

	return b.String()
}

func renderFiltered(heading string, index *avl.Tree, prefix string, now int64) string {
	var b strings.Builder
	b.WriteString("# " + heading + "\n\n[â† Back to Vigil Home](:)\n\n")
	b.WriteString("| ID | Title | Status | Locked | Link |\n|---|---|---|---|---|\n")
	found := 0
	index.Iterate(prefix, prefix+"~", func(k string, _ any) bool {
		if !strings.HasPrefix(k, prefix) {
			return true
		}
		idKey := strings.TrimPrefix(k, prefix)
		v := vaults.Get(idKey)
		if v == nil {
			return false
		}
		rec := v.(*VaultRecord)
		b.WriteString(ufmt.Sprintf("| #%d | %s | `%s` | %s | [Inspect](:v/%d) |\n",
			rec.ID, escapeMD(rec.Title), rec.Switch.StatusAt(now).String(), formatGNOT(rec.Balance), rec.ID))
		found++
		return found >= 50
	})
	if found == 0 {
		b.WriteString("\n_No matching vaults._\n")
	}
	return b.String()
}

func formatGNOT(ugnot int64) string {
	whole := ugnot / 1_000_000
	frac := ugnot % 1_000_000
	if frac < 0 {
		frac = -frac
	}
	if frac == 0 {
		return strconv.FormatInt(whole, 10) + " GNOT"
	}
	fracStr := strconv.FormatInt(frac, 10)
	for len(fracStr) < 6 {
		fracStr = "0" + fracStr
	}
	fracStr = strings.TrimRight(fracStr, "0")
	return strconv.FormatInt(whole, 10) + "." + fracStr + " GNOT"
}

func formatBps(bps int64) string {
	whole := bps / 100
	rem := bps % 100
	if rem == 0 {
		return strconv.FormatInt(whole, 10) + "%"
	}
	remStr := strconv.FormatInt(rem, 10)
	if len(remStr) < 2 {
		remStr = "0" + remStr
	}
	return strconv.FormatInt(whole, 10) + "." + remStr + "%"
}

func shortAddr(a string) string {
	if len(a) <= 14 {
		return a
	}
	return a[:8] + "…" + a[len(a)-6:]
}

func escapeMD(s string) string {
	s = strings.ReplaceAll(s, "|", "\\|")
	s = strings.ReplaceAll(s, "\n", " ")
	return s
}
