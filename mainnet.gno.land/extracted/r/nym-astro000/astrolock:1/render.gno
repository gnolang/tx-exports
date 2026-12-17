package astrolock

import (
	"strconv"
	"strings"
	"time"

	types "gno.land/p/nym-astro000/astrolock_types"
	"gno.land/p/moul/md/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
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
		return md.H1("404 — AstroLock") + "\nRequested route not found."
	}
}

func baseLinkPath() string {
	if realmPkgPath == "" {
		return "/r/nym-astro000/astrolock"
	}
	return "/" + strings.TrimPrefix(realmPkgPath, "gno.land/")
}

func renderHome() string {
	now := time.Now().Unix()
	baseLink := baseLinkPath()
	var b strings.Builder

	b.WriteString("# AstroLock — Gno.land Liquidity & Token Locker\n\n")
	b.WriteString(ufmt.Sprintf("- **Vault Realm Address (GRC-20 Spender):** %s\n", md.InlineCode(realmAddr.String())))
	b.WriteString(ufmt.Sprintf("- **Protocol Fee:** %s • **Total Locks:** %s • **Active:** %s • **DEX Adapters:** %s\n",
		md.InlineCode(ufmt.Sprintf("%d ugnot", lockFeeUgnot)),
		md.InlineCode(strconv.FormatUint(totalLocksCreated, 10)),
		md.InlineCode(strconv.FormatUint(totalActiveLocks, 10)),
		md.InlineCode(strconv.Itoa(adapters.Size())),
	))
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
			"| [#%d](%s:lock/%d) | %s | %s | %s | [%s](%s:owner/%s) | **%s** | %s |\n",
			l.ID, baseLink, l.ID,
			md.InlineCode(string(l.Kind)),
			sanitize.TableCell(l.Title),
			md.InlineCode(ufmt.Sprintf("%d %s", l.Amount, l.TokenSymbol)),
			shortAddr(l.Owner.String()), baseLink, l.Owner.String(),
			strings.ToUpper(string(l.StatusAt(now))),
			formatUnlock(l, now),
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
	baseLink := baseLinkPath()
	var b strings.Builder
	b.WriteString(ufmt.Sprintf("# AstroLock Certificate #%d\n\n", l.ID))
	b.WriteString(ufmt.Sprintf("**%s** — Status: **%s**\n\n", sanitize.InlineText(l.Title), strings.ToUpper(string(l.StatusAt(now)))))
	if l.Description != "" {
		b.WriteString(md.Blockquote(l.Description) + "\n")
	}
	b.WriteString(ufmt.Sprintf("- **Asset Type:** %s\n", md.InlineCode(string(l.Kind))))
	b.WriteString(ufmt.Sprintf("- **Asset Path:** %s\n", md.InlineCode(l.AssetPath)))
	if l.TokenID != "" {
		b.WriteString(ufmt.Sprintf("- **DEX Adapter:** %s • **LP Position NFT:** %s\n", md.InlineCode(l.AdapterID), md.InlineCode("#"+l.TokenID)))
	}
	b.WriteString(ufmt.Sprintf("- **Principal:** %s (Withdrawn: %s)\n",
		md.InlineCode(ufmt.Sprintf("%d %s", l.Amount, l.TokenSymbol)),
		md.InlineCode(strconv.FormatInt(l.WithdrawnAmount, 10)),
	))
	b.WriteString(ufmt.Sprintf("- **Owner:** %s\n", md.InlineCode(l.Owner.String())))
	b.WriteString(ufmt.Sprintf("- **Fee Recipient:** %s\n", md.InlineCode(l.FeeRecipient.String())))
	b.WriteString(ufmt.Sprintf("- **Created At:** %s\n", md.InlineCode(time.Unix(l.CreatedAt, 0).UTC().Format(time.RFC3339))))
	b.WriteString(ufmt.Sprintf("- **Unlock Schedule:** %s\n", formatUnlock(l, now)))
	if l.IsVesting {
		b.WriteString(ufmt.Sprintf("- **Linear Vesting:** Cliff %s • Vested Now: %s\n",
			md.InlineCode(time.Unix(l.CliffTime, 0).UTC().Format(time.RFC3339)),
			md.InlineCode(strconv.FormatInt(l.VestedAmountAt(now), 10)),
		))
	}
	if l.Kind == types.AssetLPPosition {
		b.WriteString(ufmt.Sprintf("- **LP Fees Claimed:** %s times", md.InlineCode(strconv.FormatUint(l.FeeClaimCount, 10))))
		if l.LastFeeSummary != "" {
			b.WriteString(" (" + md.InlineCode(l.LastFeeSummary) + ")")
		}
		b.WriteString("\n")
	}
	b.WriteString(ufmt.Sprintf("\n[← Back to Explorer](%s)\n", baseLink))
	return b.String()
}

func renderOwnerLocks(ownerStr string) string {
	if !address(ownerStr).IsValid() {
		return md.H1("Invalid Address") + "\nExpected a valid Gno.land bech32 address."
	}
	now := time.Now().Unix()
	baseLink := baseLinkPath()
	var b strings.Builder
	b.WriteString("# Locks Owned by " + md.InlineCode(ownerStr) + "\n\n")
	prefix := ownerStr + ":"
	count := 0
	ownerLocks.ReverseIterate(prefix, prefix+"\xff", func(_ string, val any) bool {
		id := val.(uint64)
		if lv := locks.Get(padID(id)); lv != nil {
			l := lv.(*Lock)
			b.WriteString(ufmt.Sprintf("- [Lock #%d](%s:lock/%d) — **%s** (%s) • **%s**\n",
				l.ID, baseLink, l.ID,
				sanitize.InlineText(l.Title),
				md.InlineCode(string(l.Kind)),
				strings.ToUpper(string(l.StatusAt(now))),
			))
			count++
		}
		return count >= 50
	})
	if count == 0 {
		b.WriteString("_No locks found._\n")
	}
	b.WriteString(ufmt.Sprintf("\n[← Back to Explorer](%s)\n", baseLink))
	return b.String()
}

func renderAdapters() string {
	baseLink := baseLinkPath()
	var b strings.Builder
	b.WriteString("# Registered DEX Position Adapters\n\n")
	b.WriteString("> **Warning:** Never send LP Position NFTs or GRC-20 tokens directly to an escrow vault address. Always lock via `LockLPPosition` or `LockGRC20`.\n\n")
	if adapters.Size() == 0 {
		return b.String() + "_No adapters registered yet._\n"
	}
	b.WriteString("| Adapter ID | DEX Name | Collection | Vault Address |\n|---|---|---|---|\n")
	adapters.Iterate("", "", func(key string, val any) bool {
		a := val.(types.PositionAdapter)
		b.WriteString(ufmt.Sprintf("| %s | %s | %s | %s |\n",
			md.InlineCode(key),
			sanitize.TableCell(a.DEXName()),
			md.InlineCode(a.CollectionPath()),
			md.InlineCode(a.VaultAddress().String()),
		))
		return false
	})
	b.WriteString(ufmt.Sprintf("\n[← Back to Explorer](%s)\n", baseLink))
	return b.String()
}

func formatUnlock(l *Lock, now int64) string {
	if l.Withdrawn {
		return "Withdrawn"
	}
	if l.InfiniteLock && l.CooldownTriggeredAt == 0 {
		days := l.CooldownSeconds / 86400
		if days > 0 {
			return ufmt.Sprintf("Perpetual (%dd cooldown)", days)
		}
		return ufmt.Sprintf("Perpetual (%ds cooldown)", l.CooldownSeconds)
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
