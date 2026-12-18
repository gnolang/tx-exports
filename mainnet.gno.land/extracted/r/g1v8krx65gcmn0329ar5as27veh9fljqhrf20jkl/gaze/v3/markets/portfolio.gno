package markets

import (
	"chain/banker"
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/r/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/pamm"
	"gno.land/r/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/router"
)

const addressNotice = "This reads public chain state only. The address goes in the URL; no wallet is connected and ownership is not verified.\n"
const formNotice = "Choose Adena to prepare a transaction, or Native form for gnoweb Actions. Check the owner, recipient, simulation, gas and storage deposit before signing.\n"

func validAccount(raw string) bool {
	return len(raw) == 40 && strings.HasPrefix(raw, "g1") && strings.ToLower(raw) == raw && address(raw).IsValid()
}

func accountPrompt(path string) string {
	return "Append your public address to this page URL: `markets:" + path + "/<g1-address>`. Use a lowercase Gno address with a valid checksum.\n\n" + addressNotice
}

func accountContext(account address) string {
	return "Public address: `" + account.String() + "` · Chain: `" + runtime.ChainID() + "` · Observed height: " + strconv.FormatInt(runtime.ChainHeight(), 10) + ".\n\n" + addressNotice
}

func portfolio(path string) string {
	var b strings.Builder
	b.WriteString(link("Back to Gaze markets", webRoot+"markets") + "\n\n# Portfolio\n\n")
	if path == "" {
		b.WriteString(accountPrompt("portfolio"))
		return b.String()
	}
	raw, suffix, paged := strings.Cut(path, "/")
	if !validAccount(raw) {
		return b.String() + "Invalid public address.\n\n" + accountPrompt("portfolio")
	}
	offset := 0
	if paged {
		n, ok := pageOffset(suffix, pamm.MarketCount())
		if !ok {
			return b.String() + "Invalid portfolio page. " + link("First portfolio page", marketsPath("portfolio/"+raw)) + "\n"
		}
		offset = n
	}
	account := address(raw)
	b.WriteString(accountContext(account) + "\n")
	balance := banker.NewReadonlyBanker().GetCoin(account, "ugnot")
	b.WriteString("- Bank balance: **" + strconv.FormatInt(balance, 10) + " ugnot** (1 GNOT = 1,000,000 ugnot). This excludes escrowed collateral.\n")
	b.WriteString("- " + link("View pooled bids and asks", marketsPath("orders/"+raw)) + " (separate from wallet and vault balances).\n\n")
	b.WriteString(individualLink(raw))
	b.WriteString("## Wallet and vault by market\n\n")
	b.WriteString("Scans up to ten PAMM markets per page, oldest first. Only markets with a balance, vault deposit, or vault receivable on this page are listed. This is not a cross-venue portfolio, history, cost basis, or profit and loss report. Pages are current reads, not a pinned snapshot.\n\n")
	total := pamm.MarketCount()
	shown := 0
	for i := offset; i < total && i-offset < pageSize; i++ {
		id, ok := pamm.MarketAt(i)
		if !ok {
			continue
		}
		p := router.GetUserFullPosition(id, account)
		vault := router.IsBootstrapped(id)
		hasVault := vault && (!p.Claimable.IsZero() || router.HasYesDeposit(id, account) || router.HasNoDeposit(id, account) || router.HasUnrealizedReward(id, account))
		if p.YesBalance.IsZero() && p.NoBalance.IsZero() && !hasVault {
			continue
		}
		shown++
		m := pamm.MarketInfo(id)
		b.WriteString("### " + link(plainText(m.Description, 160), marketsPath(id)) + "\n\n")
		b.WriteString("- " + status(m) + " · Wallet shares (raw): YES " + p.YesBalance.String() + " / NO " + p.NoBalance.String() + "\n")
		if m.Resolved {
			gross := p.NoBalance
			if m.Outcome {
				gross = p.YesBalance
			}
			net, _ := pamm.ApplyFeeBps(gross, pamm.ResolverFeeBps(m.Resolver))
			b.WriteString("- Wallet winnings after resolver fee, before transaction costs: " + net.String() + " raw " + plainText(m.Collateral, 128) + "\n")
		}
		if hasVault {
			b.WriteString("- Vault shares (raw): YES " + p.YesVaultUnits.String() + " / NO " + p.NoVaultUnits.String() + " · Accrued vault collateral: " + p.Claimable.String() + " ugnot (subject to cooldown). " + link("Inspect this vault position", marketsPath("vault/"+id+"/"+raw)) + "\n")
		}
		b.WriteString("\n")
	}
	if shown == 0 {
		b.WriteString("No wallet or vault balances found in this page of markets. Other pages or maker positions can still have balances.\n\n")
	}
	base := marketsPath("portfolio/" + raw)
	if offset > 0 {
		prev := base
		if offset > pageSize {
			prev += "/" + strconv.Itoa(offset-pageSize)
		}
		b.WriteString(link("Previous markets", prev) + "\n\n")
	}
	if total-offset > pageSize {
		b.WriteString(link("Next markets", base+"/"+strconv.Itoa(offset+pageSize)) + "\n")
	}
	return b.String()
}
