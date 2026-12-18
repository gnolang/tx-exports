package markets

import (
	"strconv"
	"strings"

	"gno.land/r/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/pamm"
	"gno.land/r/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/router"
)

func vaultMarket(m pamm.MarketView, raw string) string {
	var b strings.Builder
	b.WriteString(link("Back to market", marketsPath(m.Id)) + "\n\n# Vault: " + plainText(m.Description, 160) + "\n\n")
	if !router.IsBootstrapped(m.Id) {
		return b.String() + "No Gaze router vault is registered for this market.\n"
	}
	open := pamm.TradingOpen(m.Id)
	yes, no, _ := router.VaultState(m.Id)
	b.WriteString("- Market status: " + status(m) + "\n")
	b.WriteString("- Total vault inventory (raw shares): YES " + yes.String() + " / NO " + no.String() + "\n\n")
	b.WriteString("Vault inventory can be sold by the router. A deposit may return fewer shares plus separate accrued proceeds. It is not a guaranteed yield or a trade quote.\n\n")
	if raw == "" {
		return b.String() + accountPrompt("vault/"+m.Id)
	}
	if !validAccount(raw) {
		return b.String() + "Invalid public address.\n\n" + accountPrompt("vault/"+m.Id)
	}
	account := address(raw)
	b.WriteString(accountContext(account) + "\n")
	b.WriteString(link("Back to portfolio", marketsPath("portfolio/"+raw)) + "\n\n")
	p := router.GetUserFullPosition(m.Id, account)
	a := router.VaultAccountingOf(m.Id, account)
	cooldown := router.WithdrawCooldownRemaining(m.Id, account)
	reward := router.HasUnrealizedReward(m.Id, account)
	hasYes := router.HasYesDeposit(m.Id, account)
	hasNo := router.HasNoDeposit(m.Id, account)
	b.WriteString("## Position\n\n")
	b.WriteString("- Wallet shares (raw): YES " + p.YesBalance.String() + " / NO " + p.NoBalance.String() + "\n")
	b.WriteString("- Current vault shares (raw): YES " + p.YesVaultUnits.String() + " / NO " + p.NoVaultUnits.String() + "\n")
	b.WriteString("- Combined vault receivable: " + a.Claimable.String() + " ugnot, before transaction costs and subject to cooldown.\n")
	if a.Complete {
		b.WriteString("- Of that receivable: " + a.SaleProceeds.String() + " ugnot in proceeds and " + a.Rewards.String() + " ugnot in rewards.\n")
	} else {
		b.WriteString("- Proceeds and rewards cannot be separated for some legacy pending collateral. The combined amount is still available.\n")
	}
	if cooldown > 0 {
		b.WriteString("- Withdrawal and claim cooldown: " + strconv.FormatInt(cooldown, 10) + " seconds remain.\n")
	} else {
		b.WriteString("- No withdrawal or claim cooldown is active.\n")
	}
	if reward {
		b.WriteString("- The position has unsettled incentive accounting. Settling it may pay zero.\n")
	}
	b.WriteString("\n## Vault actions\n\n" + formNotice + "\n")
	b.WriteString("Vault actions attach no collateral. For deposit and withdrawal, enter a positive raw amount (1 display share = 1,000,000 raw shares) and a short deadline in Unix seconds.\n\n")
	if open {
		b.WriteString("A deposit uses shares held by the signing account. Use your own address as receiver. It starts or resets the position cooldown.\n\n")
		for _, isYes := range []bool{true, false} {
			balance := p.NoBalance
			if isYes {
				balance = p.YesBalance
			}
			if balance.IsZero() {
				b.WriteString("- Deposit " + sideName(isYes) + ": no wallet shares on this side.\n")
			} else {
				b.WriteString("- " + actionForm("Deposit "+sideName(isYes)+" shares", "router", "DepositToVaultWithDeadline", m.Id, sideParam(isYes)) + "\n")
			}
		}
	} else {
		b.WriteString("Deposits are closed because the market is no longer trading.\n")
	}
	if cooldown > 0 {
		b.WriteString("\nWithdrawals and the vault claim are not available until the cooldown ends.\n")
		return b.String()
	}
	if hasYes || hasNo {
		b.WriteString("\nWithdrawal returns available shares up to the entered cap. Accrued vault collateral remains available through the separate claim.\n\n")
		for _, isYes := range []bool{true, false} {
			hasDeposit, units := hasNo, p.NoVaultUnits
			if isYes {
				hasDeposit, units = hasYes, p.YesVaultUnits
			}
			if hasDeposit {
				b.WriteString("- " + actionForm("Withdraw "+sideName(isYes)+" deposit", "router", "WithdrawFromVaultWithDeadline", m.Id, sideParam(isYes)))
				if units.IsZero() {
					b.WriteString(" — a deposit is recorded, but this side has no whole raw shares left; withdrawal may only settle the depleted stake.")
				}
				b.WriteString("\n")
			}
		}
	} else {
		b.WriteString("\nNo recorded deposit to withdraw.\n")
	}
	if !a.Claimable.IsZero() || reward {
		b.WriteString("\n" + actionForm("Claim vault proceeds and rewards", "router", "ClaimProceeds", m.Id, "") + " collects both sides' eligible collateral. It does not withdraw the deposit or claim wallet winnings.\n")
	} else {
		b.WriteString("\nNo vault claim is indicated for this address.\n")
	}
	return b.String()
}
