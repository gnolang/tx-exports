package demo_vault

import (
	"strconv"
	"strings"

	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrooracle/types"
	"gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrooracle/oracle"
)

const MaxLTVBps uint64 = 7500 // 75.00% max Loan-to-Value

type LastEvaluation struct {
	FeedID             string
	CollateralAmt      uint64
	CollateralDecimals uint8
	DebtUSD            uint64
	CollateralValueUSD uint64
	LTVBps             uint64
	Healthy            bool
}

var lastEval LastEvaluation

// EvaluatePositionWithPull demonstrates an atomic DeFi Pull-Oracle integration:
// if packedObs is provided, it updates the oracle in the same transaction before reading GetPriceStrict.
func EvaluatePositionWithPull(
	cur realm,
	feedID string,
	collateralAmt uint64,
	collateralDecimals uint8,
	debtUSD uint64,
	maxAgeSec int64,
	packedObs string,
) (collateralValueUSD uint64, ltvBps uint64, healthy bool) {
	if packedObs != "" {
		oracle.UpdatePricePacked(cross(cur), feedID, packedObs)
	}

	pd, err := oracle.GetPriceStrict(feedID, maxAgeSec)
	if err != nil {
		panic(err)
	}

	scale := pow10(collateralDecimals)
	valUSD, ok := types.MulDiv64(collateralAmt, pd.Price, scale)
	if !ok {
		panic("demo_vault: collateral value overflow")
	}

	if valUSD == 0 {
		if debtUSD == 0 {
			ltvBps = 0
			healthy = true
		} else {
			ltvBps = types.MaxBps
			healthy = false
		}
	} else {
		ltv, ok := types.MulDiv64(debtUSD, types.MaxBps, valUSD)
		if !ok {
			ltv = ^uint64(0)
		}
		ltvBps = ltv
		healthy = ltvBps <= MaxLTVBps
	}

	lastEval = LastEvaluation{
		FeedID:             feedID,
		CollateralAmt:      collateralAmt,
		CollateralDecimals: collateralDecimals,
		DebtUSD:            debtUSD,
		CollateralValueUSD: valUSD,
		LTVBps:             ltvBps,
		Healthy:            healthy,
	}
	return valUSD, ltvBps, healthy
}

func pow10(exp uint8) uint64 {
	res := uint64(1)
	for i := uint8(0); i < exp; i++ {
		res *= 10
	}
	return res
}

// Render displays the demo vault configuration and the most recent position evaluation.
func Render(_ string) string {
	var b strings.Builder
	b.WriteString("# AstroOracle Demo Lending Vault\n\n")
	b.WriteString("- **Max LTV:** 75.00% (7500 bps)\n")
	if lastEval.FeedID == "" {
		b.WriteString("\n_No position evaluated yet._\n")
		return b.String()
	}
	b.WriteString("- **Last Feed:** `")
	b.WriteString(lastEval.FeedID)
	b.WriteString("`\n- **Collateral Value (USD):** $")
	b.WriteString(types.FormatFixed(lastEval.CollateralValueUSD, types.DefaultDecimals))
	b.WriteString("\n- **Debt (USD):** $")
	b.WriteString(types.FormatFixed(lastEval.DebtUSD, types.DefaultDecimals))
	b.WriteString("\n- **LTV:** ")
	b.WriteString(strconv.FormatUint(lastEval.LTVBps, 10))
	b.WriteString(" bps\n- **Healthy:** ")
	b.WriteString(strconv.FormatBool(lastEval.Healthy))
	b.WriteString("\n")
	return b.String()
}

// ExportVaultJSON serializes demo_vault configuration and last evaluation for vm/qeval UIs.
func ExportVaultJSON() string {
	var b strings.Builder
	b.WriteString(`{"max_ltv_bps":`)
	b.WriteString(strconv.FormatUint(MaxLTVBps, 10))
	hasEval := lastEval.FeedID != ""
	b.WriteString(`,"has_eval":`)
	b.WriteString(strconv.FormatBool(hasEval))
	b.WriteString(`,"feed_id":"`)
	b.WriteString(lastEval.FeedID)
	b.WriteString(`","collateral_amt":`)
	b.WriteString(strconv.FormatUint(lastEval.CollateralAmt, 10))
	b.WriteString(`,"collateral_decimals":`)
	b.WriteString(strconv.Itoa(int(lastEval.CollateralDecimals)))
	b.WriteString(`,"debt_usd":`)
	b.WriteString(strconv.FormatUint(lastEval.DebtUSD, 10))
	b.WriteString(`,"collateral_value_usd":`)
	b.WriteString(strconv.FormatUint(lastEval.CollateralValueUSD, 10))
	b.WriteString(`,"ltv_bps":`)
	b.WriteString(strconv.FormatUint(lastEval.LTVBps, 10))
	b.WriteString(`,"healthy":`)
	b.WriteString(strconv.FormatBool(lastEval.Healthy))
	b.WriteByte('}')
	return b.String()
}
