package astrolock

import (
	"strconv"
	"strings"
	"time"

	types "gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrolock_types"
	"gno.land/p/moul/md/v0"
	"gno.land/p/nt/ufmt/v0"
)

func Render(path string) string {
	path = strings.TrimPrefix(path, "/")
	switch {
	case path == "":
		return renderHome()
	case path == "adapters":
		return renderAdapters()
	case path == "api/overview":
		return GetOverviewJSON()
	case path == "api/locks":
		return GetLocksJSON(0, 50, "", "")
	case strings.HasPrefix(path, "lock/"):
		idStr := strings.TrimPrefix(path, "lock/")
		id, err := strconv.ParseUint(idStr, 10, 64)
		if err != nil {
			return md.H1("Invalid Lock ID")
		}
		return renderLockDetail(id)
	case strings.HasPrefix(path, "owner/"):
		return renderOwnerLocks(strings.TrimPrefix(path, "owner/"))
	default:
		return md.H1("404 — AstroLock")
	}
}

func renderHome() string {
	now := time.Now().Unix()
	baseLink := "/" + strings.TrimPrefix(realmPkgPath, "gno.land/")
	var b strings.Builder

	b.WriteString("# AstroLock — Gno.land Liquidity & Token Locker (Onyx Testnet)\n\n")
	b.WriteString(ufmt.Sprintf("- **Vault Realm Address (GRC-20 Spender):** `%s`\n", realmAddr.String()))
	b.WriteString(ufmt.Sprintf("- **Protocol Fee:** `%d ugnot` • **Total Locks:** `%d` • **Active:** `%d` • **DEX Adapters:** `%d`\n",
		lockFeeUgnot, totalLocksCreated, totalActiveLocks, adapters.Size()))
	b.WriteString(ufmt.Sprintf("- **Views:** [DEX Adapters](%s:adapters) | [JSON Overview](%s:api/overview) | [JSON Locks](%s:api/locks)\n\n",
		baseLink, baseLink, baseLink))

	b.WriteString("## Verifiable Liquidity & Token Locks\n\n")
	if locks.Size() == 0 {
		b.WriteString("_No locks created yet._\n")
		return b.String()
	}

	b.WriteString("| ID | Type | Title | Amount | Owner | Status | Unlock |\n")
	b.WriteString("|---:|---|---|---:|---|---|---|\n")
	count := 0
	locks.ReverseIterate("", "", func(_ string, val any) bool {
		l := val.(*Lock)
		b.WriteString(ufmt.Sprintf(
			"| [#%d](%s:lock/%d) | `%s` | %s | `%d %s` | [%s](%s:owner/%s) | **%s** | %s |\n",
			l.ID, baseLink, l.ID, string(l.Kind), md.EscapeText(l.Title), l.Amount, md.EscapeText(l.TokenSymbol),
			shortAddr(l.Owner.String()), baseLink, l.Owner.String(), strings.ToUpper(string(l.StatusAt(now))), formatUnlock(l, now),
		))
		count++
		return count >= 25
	})
	return b.String()
}

func renderLockDetail(id uint64) string {
	val := locks.Get(padID(id))
	if val == nil {
		return md.H1("Lock Not Found")
	}
	l := val.(*Lock)
	now := time.Now().Unix()
	var b strings.Builder
	b.WriteString(ufmt.Sprintf("# AstroLock Certificate #%d\n\n", l.ID))
	b.WriteString(ufmt.Sprintf("**%s** — Status: **%s**\n\n", md.EscapeText(l.Title), strings.ToUpper(string(l.StatusAt(now)))))
	if l.Description != "" {
		b.WriteString("> " + md.EscapeText(l.Description) + "\n\n")
	}
	b.WriteString(ufmt.Sprintf("- **Asset Type:** `%s`\n", string(l.Kind)))
	b.WriteString(ufmt.Sprintf("- **Asset Path:** `%s`\n", l.AssetPath))
	if l.TokenID != "" {
		b.WriteString(ufmt.Sprintf("- **DEX Adapter:** `%s` • **LP Position NFT:** `#%s`\n", l.AdapterID, l.TokenID))
	}
	b.WriteString(ufmt.Sprintf("- **Principal:** `%d %s` (Withdrawn: `%d`)\n", l.Amount, l.TokenSymbol, l.WithdrawnAmount))
	b.WriteString(ufmt.Sprintf("- **Owner:** `%s`\n", l.Owner.String()))
	b.WriteString(ufmt.Sprintf("- **Fee Recipient:** `%s`\n", l.FeeRecipient.String()))
	b.WriteString(ufmt.Sprintf("- **Unlock Schedule:** %s\n", formatUnlock(l, now)))
	if l.Kind == types.AssetLPPosition {
		b.WriteString(ufmt.Sprintf("- **LP Fees Claimed:** `%d` times (`%s`)\n", l.FeeClaimCount, l.LastFeeSummary))
	}
	return b.String()
}

func renderOwnerLocks(ownerStr string) string {
	now := time.Now().Unix()
	baseLink := "/" + strings.TrimPrefix(realmPkgPath, "gno.land/")
	var b strings.Builder
	b.WriteString("# Locks Owned by `" + ownerStr + "`\n\n")
	prefix := ownerStr + ":"
	count := 0
	ownerLocks.ReverseIterate(prefix, prefix+"\xff", func(_ string, val any) bool {
		id := val.(uint64)
		if lv := locks.Get(padID(id)); lv != nil {
			l := lv.(*Lock)
			b.WriteString(ufmt.Sprintf("- [Lock #%d](%s:lock/%d) — **%s** (`%s`) • **%s**\n",
				l.ID, baseLink, l.ID, md.EscapeText(l.Title), string(l.Kind), strings.ToUpper(string(l.StatusAt(now)))))
			count++
		}
		return false
	})
	if count == 0 {
		b.WriteString("_No locks found._\n")
	}
	return b.String()
}

func renderAdapters() string {
	var b strings.Builder
	b.WriteString("# Registered DEX Position Adapters\n\n")
	if adapters.Size() == 0 {
		return b.String() + "_No adapters registered yet._\n"
	}
	b.WriteString("| Adapter ID | DEX Name | Collection | Vault Address |\n|---|---|---|---|\n")
	adapters.Iterate("", "", func(key string, val any) bool {
		a := val.(types.PositionAdapter)
		b.WriteString(ufmt.Sprintf("| `%s` | %s | `%s` | `%s` |\n",
			key, md.EscapeText(a.DEXName()), a.CollectionPath(), a.VaultAddress().String()))
		return false
	})
	return b.String()
}

func formatUnlock(l *Lock, now int64) string {
	if l.Withdrawn {
		return "Withdrawn"
	}
	if l.InfiniteLock && l.CooldownTriggeredAt == 0 {
		return ufmt.Sprintf("Infinite (%ds cooldown)", l.CooldownSeconds)
	}
	if l.UnlockAt <= now {
		return "Unlockable Now"
	}
	return time.Unix(l.UnlockAt, 0).UTC().Format("2006-01-02 15:04 UTC")
}

func shortAddr(a string) string {
	if len(a) <= 14 {
		return a
	}
	return a[:8] + "..." + a[len(a)-5:]
}
