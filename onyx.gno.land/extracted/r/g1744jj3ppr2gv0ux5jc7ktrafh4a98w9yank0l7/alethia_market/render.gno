package alethia_market

import (
	"chain/runtime"
	"strconv"
	"strings"

	palethia "gno.land/p/g1744jj3ppr2gv0ux5jc7ktrafh4a98w9yank0l7/alethia"
	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/ufmt/v0"
)

// Render renders the gnoweb UI for Alethia Markets.
func Render(path string) string {
	trimmed := strings.Trim(path, "/")
	if strings.HasPrefix(trimmed, "market/") {
		idStr := strings.TrimPrefix(trimmed, "market/")
		id, err := strconv.ParseUint(idStr, 10, 64)
		if err != nil {
			return "# Alethia Markets\n\nInvalid market ID.\n\n[Back to Markets](/r/g1744jj3ppr2gv0ux5jc7ktrafh4a98w9yank0l7/alethia_market)"
		}
		return renderMarketDetail(id)
	}
	return renderMarketList()
}

func renderMarketList() string {
	var sb strings.Builder
	sb.WriteString("# Alethia Prediction Markets\n\n")
	sb.WriteString("Binary prediction markets settled trustlessly by [Alethia Optimistic Oracle](/r/g1744jj3ppr2gv0ux5jc7ktrafh4a98w9yank0l7/alethia).\n\n")

	createURL := txlink.NewLink("CreateMarket").
		AddArgs("question", "Will BTC close above $100k?", "oracleClaim", "BTC closed above $100k on Dec 15", "closeBlocks", "50").
		URL()
	sb.WriteString(ufmt.Sprintf("[Create New Market](%s)\n\n", createURL))

	if markets.Size() == 0 {
		sb.WriteString("*No markets created yet.*\n")
		return sb.String()
	}

	sb.WriteString("| ID | Status | Question | YES Pool | NO Pool | Details |\n")
	sb.WriteString("|---|---|---|---|---|---|\n")

	markets.ReverseIterate("", "", func(key string, value interface{}) bool {
		m := value.(Market)
		status := "OPEN"
		if m.Resolved {
			if m.Outcome {
				status = "RESOLVED: YES"
			} else {
				status = "RESOLVED: NO"
			}
		} else if runtime.ChainHeight() >= m.CloseHeight {
			status = "AWAITING ORACLE"
		}

		sb.WriteString(ufmt.Sprintf(
			"| #%d | **%s** | %s | %s | %s | [Trade / Settle](/r/g1744jj3ppr2gv0ux5jc7ktrafh4a98w9yank0l7/alethia_market:market/%d) |\n",
			m.ID,
			status,
			m.Question,
			palethia.FormatUgnot(m.YesPool),
			palethia.FormatUgnot(m.NoPool),
			m.ID,
		))
		return false
	})

	return sb.String()
}

func renderMarketDetail(id uint64) string {
	m, ok := getMarketMutable(id)
	if !ok {
		return ufmt.Sprintf("# Market #%d Not Found\n\n[Back to Markets](/r/g1744jj3ppr2gv0ux5jc7ktrafh4a98w9yank0l7/alethia_market)", id)
	}

	var sb strings.Builder
	height := runtime.ChainHeight()

	sb.WriteString(ufmt.Sprintf("# Market #%d: %s\n\n", m.ID, m.Question))
	sb.WriteString(ufmt.Sprintf("**Canonical Alethia Claim:** `%s`\n\n", m.OracleClaim))

	sb.WriteString("| Field | Value |\n")
	sb.WriteString("|---|---|\n")
	sb.WriteString(ufmt.Sprintf("| YES Pool | %s |\n", palethia.FormatUgnot(m.YesPool)))
	sb.WriteString(ufmt.Sprintf("| NO Pool | %s |\n", palethia.FormatUgnot(m.NoPool)))
	sb.WriteString(ufmt.Sprintf("| Close Height | %d (Current: %d) |\n", m.CloseHeight, height))

	if m.AssertionID > 0 {
		sb.WriteString(ufmt.Sprintf("| Linked Alethia Assertion | [#%d](/r/g1744jj3ppr2gv0ux5jc7ktrafh4a98w9yank0l7/alethia:assertion/%d) |\n", m.AssertionID, m.AssertionID))
	}
	if m.Resolved {
		outcome := "NO"
		if m.Outcome {
			outcome = "YES"
		}
		sb.WriteString(ufmt.Sprintf("| Final Outcome | **%s** |\n", outcome))
	}

	sb.WriteString("\n## Actions\n\n")
	idStr := strconv.FormatUint(m.ID, 10)
	if !m.Resolved && height < m.CloseHeight {
		betYesURL := txlink.NewLink("BetYes").AddArgs("marketID", idStr).SetSend("1000000ugnot").URL()
		betNoURL := txlink.NewLink("BetNo").AddArgs("marketID", idStr).SetSend("1000000ugnot").URL()
		sb.WriteString(ufmt.Sprintf("- [Bet 1 GNOT on YES](%s) | [Bet 1 GNOT on NO](%s)\n", betYesURL, betNoURL))
	} else if !m.Resolved {
		finalizeURL := txlink.NewLink("FinalizeMarket").AddArgs("marketID", idStr).URL()
		sb.WriteString(ufmt.Sprintf("- [Finalize Market from Alethia](%s)\n", finalizeURL))
	} else {
		claimURL := txlink.NewLink("ClaimPayout").AddArgs("marketID", idStr).URL()
		sb.WriteString(ufmt.Sprintf("- [Claim Winning Payout](%s)\n", claimURL))
	}

	sb.WriteString("\n[← Back to Markets](/r/g1744jj3ppr2gv0ux5jc7ktrafh4a98w9yank0l7/alethia_market)\n")
	return sb.String()
}
