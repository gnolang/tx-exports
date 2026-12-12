package demo_vault_v2

import (
	"strconv"
	"strings"

	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrooracle/types_v2"
	"gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrooracle/oracle_v2"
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

// EvaluatePositionWithPull demonstrates an atomic DeFi Pull-Oracle v2 integration:
// when packedObs is provided, it uses VerifyAndUpdateIfNewer so parallel same-block pulls never fail with ErrReplayTimestamp.
func EvaluatePositionWithPull(
	cur realm,
	feedID string,
	collateralAmt uint64,
	collateralDecimals uint8,
	debtUSD uint64,
	maxAgeSec int64,
	packedObs string,
) (collateralValueUSD uint64, ltvBps uint64, healthy bool) {
	if collateralDecimals > 18 {
		panic("demo_vault_v2: collateral decimals exceed 18")
	}

	var pd types_v2.PriceData
	var err error
	if packedObs != "" {
		pd, err = oracle_v2.VerifyAndUpdateIfNewer(cross(cur), feedID, packedObs, 0, maxAgeSec)
	} else {
		pd, err = oracle_v2.GetPriceStrict(feedID, maxAgeSec)
	}
	if err != nil {
		panic(err)
	}

	scale := pow10(collateralDecimals)
	valUSD, ok := types_v2.MulDiv64(collateralAmt, pd.Price, scale)
	if !ok {
		panic("demo_vault_v2: collateral value overflow")
	}

	if valUSD == 0 {
		if debtUSD == 0 {
			ltvBps = 0
			healthy = true
		} else {
			ltvBps = types_v2.MaxBps
			healthy = false
		}
	} else {
		ltv, ok := types_v2.MulDiv64(debtUSD, types_v2.MaxBps, valUSD)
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
	if exp > 18 {
		panic("demo_vault_v2: collateral decimals exceed 18")
	}
	res := uint64(1)
	for i := uint8(0); i < exp; i++ {
		res *= 10
	}
	return res
}

// Render displays the demo vault v2 configuration and the most recent position evaluation.
func Render(_ string) string {
	var b strings.Builder
	b.WriteString("# AstroOracle Demo Lending Vault v2\n\n")
	b.WriteString("- **Max LTV:** 75.00% (7500 bps)\n")
	if lastEval.FeedID == "" {
		b.WriteString("\n_No position evaluated yet._\n")
		return b.String()
	}
	b.WriteString("- **Last Feed:** `")
	b.WriteString(lastEval.FeedID)
	b.WriteString("`\n- **Collateral Value (USD):** $")
	b.WriteString(types_v2.FormatFixed(lastEval.CollateralValueUSD, types_v2.DefaultDecimals))
	b.WriteString("\n- **Debt (USD):** $")
	b.WriteString(types_v2.FormatFixed(lastEval.DebtUSD, types_v2.DefaultDecimals))
	b.WriteString("\n- **LTV:** ")
	b.WriteString(strconv.FormatUint(lastEval.LTVBps, 10))
	b.WriteString(" bps\n- **Healthy:** ")
	b.WriteString(strconv.FormatBool(lastEval.Healthy))
	b.WriteString("\n")
	return b.String()
}

// ExportVaultJSON serializes demo_vault_v2 configuration and last evaluation for vm/qeval UIs.
func ExportVaultJSON() string {
	var b strings.Builder
	b.WriteString(`{"max_ltv_bps":`)
	b.WriteString(strconv.FormatUint(MaxLTVBps, 10))
	hasEval := lastEval.FeedID != ""
	b.WriteString(`,"has_eval":`)
	b.WriteString(strconv.FormatBool(hasEval))
	b.WriteString(`,"feed_id":"`)
	b.WriteString(types_v2.EscapeJSON(lastEval.FeedID))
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
