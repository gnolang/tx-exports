package cdp_engine

import (
	"chain"
	"strconv"
	"time"

	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/ausd_v2/fp"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/ausd_v2/math"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/ausd_v2/types"
	"gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/ausd_v2/ausd"
	"gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/ausd_v2/oracle_adapter"
	"gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/ausd_v2/por_guard"
	"gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/ausd_v2/stability_pool"
)

// LiquidateBatch is permissionless and CLI/keeper-compatible (accepting comma-separated
// vault IDs such as "1,2,3" so gnokey/Adena MsgCall can invoke it directly).
func LiquidateBatch(cur realm, branchID, vaultIDsCSV, packedObs string) uint64 {
	ids := parseVaultIDsCSV(vaultIDsCSV)
	return LiquidateBatchIDs(cur, branchID, ids, packedObs)
}

func parseVaultIDsCSV(csv string) []uint64 {
	var out []uint64
	start := 0
	for i := 0; i <= len(csv); i++ {
		if i == len(csv) || csv[i] == ',' {
			part := csv[start:i]
			start = i + 1
			// trim spaces
			for len(part) > 0 && (part[0] == ' ' || part[0] == '\t') {
				part = part[1:]
			}
			for len(part) > 0 && (part[len(part)-1] == ' ' || part[len(part)-1] == '\t') {
				part = part[:len(part)-1]
			}
			if part == "" {
				continue
			}
			id, err := strconv.ParseUint(part, 10, 64)
			if err != nil || id == 0 {
				panic(types.ErrInvalidAmount)
			}
			out = append(out, id)
		}
	}
	return out
}

// LiquidateBatchIDs liquidates one or more undercollateralized vaults (ICR < MCR) in branchID.
// Liquidation uses the isolated branch Stability Pool first, falls back to O(1) Debt
// Redistribution (L_Coll/L_Debt) across surviving vaults in the same branch, and finally
// draws from Protocol Reserve if no surviving vaults remain. Returns vaults liquidated.
func LiquidateBatchIDs(cur realm, branchID string, vaultIDs []uint64, packedObs string) uint64 {
	if len(vaultIDs) == 0 {
		panic(types.ErrNothingToLiquidate)
	}
	rec := mustGetBranch(branchID)
	if rec.Config.Shutdown {
		panic(types.ErrBranchShutdown)
	}
	pd := oracle_adapter.VerifyLatestOrNewer(cross(cur), rec.Config.OracleFeedID, packedObs, 0)
	now := time.Now().Unix()
	keeper := cur.Previous().Address()

	var liquidated uint64
	for _, vid := range vaultIDs {
		raw := vaults.Get(vaultKey(vid))
		if raw == nil {
			continue
		}
		v := raw.(*types.Vault)
		if v.BranchID != branchID {
			continue
		}

		settleVault(cur, rec, v, now)
		totalDebt := effectiveVaultDebt(v)
		icr := math.ICRBps(v.Collateral, pd.Price, rec.Config.CollateralDecimals, totalDebt)
		if icr >= rec.Config.MCRBps {
			continue
		}

		// Vault is liquidatable: remove from active indexes before transfers (CEI).
		vaultColl := v.Collateral
		vaultPrincipal := v.PrincipalDebt
		gasReserve := v.LiqGasReserveAusd
		owner := v.Owner

		removeVaultRecords(rec, v)
		rec.State.TotalPrincipalDebt = fp.SatSubU64(rec.State.TotalPrincipalDebt, vaultPrincipal)
		if gasReserve > 0 {
			totalGasReserveAusd = fp.SatSubU64(totalGasReserveAusd, gasReserve)
		}

		// Keeper collateral tip (floored) + remaining collateral for SP / redistribution.
		keeperTip, _ := math.ApplyBpsFloor(vaultColl, rec.Config.LiqKeeperTipBps)
		if keeperTip > vaultColl {
			keeperTip = vaultColl
		}
		remColl := vaultColl - keeperTip
		debtLeft := totalDebt

		// Layer 1: Isolated Branch Stability Pool offset.
		spAvail := stability_pool.GetTotalDeposits(branchID)
		var spOffset uint64
		var spColl uint64
		var ownerSurplus uint64

		if spAvail > 0 && debtLeft > 0 {
			debtForSP := fp.MinU64(debtLeft, spAvail)
			if debtForSP == debtLeft {
				// SP absorbs 100% of vault debt: cap SP collateral at debt*(1+spBonus) and refund any surplus to owner.
				bonusDebt, okB := fp.MulDiv64Floor(debtForSP, fp.BpsScale+rec.Config.LiqSPBonusBps, fp.BpsScale)
				if !okB {
					spColl = remColl
				} else if targetColl, okC := math.AusdToCollateral(bonusDebt, pd.Price, rec.Config.CollateralDecimals, false); okC && targetColl < remColl {
					spColl = targetColl
					ownerSurplus = remColl - spColl
				} else {
					spColl = remColl
				}
			} else {
				// Partial SP absorption: allocate collateral pro-rata to SP so redistribution receives proportional collateral.
				var okP bool
				spColl, okP = fp.MulDiv64Floor(remColl, debtForSP, debtLeft)
				if !okP || spColl > remColl {
					spColl = remColl
				}
			}

			// Move spColl physically to stability_pool BEFORE calling OffsetDebt.
			rec.State.TotalCollateral = fp.SatSubU64(rec.State.TotalCollateral, spColl)
			sendCollateral(cur, rec.Config, spAddr, spColl)
			spOffset = stability_pool.OffsetDebt(cross(cur), branchID, debtForSP, spColl)
			remColl -= spColl
			debtLeft = fp.SatSubU64(debtLeft, spOffset)
		}

		// Return surplus collateral to owner when SP covered 100% of debt with leftover equity.
		if ownerSurplus > 0 {
			remColl = fp.SatSubU64(remColl, ownerSurplus)
			rec.State.TotalCollateral = fp.SatSubU64(rec.State.TotalCollateral, ownerSurplus)
			sendCollateral(cur, rec.Config, owner, ownerSurplus)
		}

		// Layer 2: Debt Redistribution (L_Coll / L_Debt) across surviving vaults in the same branch.
		var redistDebt uint64
		if debtLeft > 0 {
			if rec.TotalStake > 0 {
				newRedist, err := math.Redistribute(rec.Redist, remColl, debtLeft, rec.TotalStake)
				if err != nil {
					panic(err)
				}
				rec.Redist = newRedist
				syncRedistStrings(rec)

				var ok bool
				rec.UnappliedRedistColl, ok = fp.AddU64(rec.UnappliedRedistColl, remColl)
				if !ok {
					panic(types.ErrOverflow)
				}
				rec.UnappliedRedistDebt, ok = fp.AddU64(rec.UnappliedRedistDebt, debtLeft)
				if !ok {
					panic(types.ErrOverflow)
				}
				rec.State.TotalPrincipalDebt, ok = fp.AddU64(rec.State.TotalPrincipalDebt, debtLeft)
				if !ok {
					panic(types.ErrOverflow)
				}
				redistDebt = debtLeft
				remColl = 0
				debtLeft = 0
			} else {
				// Layer 3: No surviving vaults — absorb via Protocol Reserve backstop, else record bad debt.
				if remColl > 0 {
					rec.State.TotalCollateral = fp.SatSubU64(rec.State.TotalCollateral, remColl)
					sendCollateral(cur, rec.Config, protocolReserveAddr, remColl)
					remColl = 0
				}
				cover := fp.MinU64(debtLeft, protocolReserveAusd)
				if cover > 0 {
					protocolReserveAusd -= cover
					ausd.Burn(cross(cur), mustInt64(cover))
					debtLeft -= cover
				}
				if debtLeft > 0 {
					var ok bool
					rec.BadDebtAusd, ok = fp.AddU64(rec.BadDebtAusd, debtLeft)
					if !ok {
						panic(types.ErrOverflow)
					}
					debtLeft = 0
				}
			}
		}

		// Deduct keeperTip from branch collateral and pay keeper (tip + LiqGasReserve).
		if keeperTip > 0 {
			rec.State.TotalCollateral = fp.SatSubU64(rec.State.TotalCollateral, keeperTip)
			sendCollateral(cur, rec.Config, keeper, keeperTip)
		}
		if gasReserve > 0 {
			ausd.Transfer(cross(cur), keeper, mustInt64(gasReserve))
		}

		liquidated++
		chain.Emit(
			"VaultLiquidated",
			"vault_id", strconv.FormatUint(vid, 10),
			"branch_id", branchID,
			"keeper", keeper.String(),
			"total_debt", strconv.FormatUint(totalDebt, 10),
			"sp_offset", strconv.FormatUint(spOffset, 10),
			"redist_debt", strconv.FormatUint(redistDebt, 10),
			"keeper_tip", strconv.FormatUint(keeperTip, 10),
			"gas_reserve", strconv.FormatUint(gasReserve, 10),
		)
	}

	if liquidated == 0 {
		panic(types.ErrNothingToLiquidate)
	}
	return liquidated
}

// Redeem exchanges up to ausdAmount aUSD for collateral from branchID's lowest-rate
// vaults in strict ascending AnnualRateBps order (O(log N + k)). Returns net collateral sent.
func Redeem(cur realm, branchID string, ausdAmount, maxFeeBps uint64, maxIterations int, packedObs string) uint64 {
	if paused {
		panic(types.ErrPaused)
	}
	if ausdAmount == 0 || ausdAmount > maxInt64 {
		panic(types.ErrInvalidAmount)
	}
	rec := mustGetBranch(branchID)
	if rec.Config.Shutdown {
		panic(types.ErrBranchShutdown)
	}
	if rec.VaultCount == 0 || rec.State.TotalPrincipalDebt == 0 {
		panic(types.ErrNothingToRedeem)
	}
	if maxIterations <= 0 {
		maxIterations = defaultRedeemIters
	}
	if maxIterations > maxRedeemIterations {
		maxIterations = maxRedeemIterations
	}

	pd := oracle_adapter.VerifyLatestOrNewer(cross(cur), rec.Config.OracleFeedID, packedObs, 0)
	now := time.Now().Unix()
	caller := cur.Previous().Address()

	// Collect candidate vault IDs in strict ascending (annualRateBps, vaultID) order.
	candidates := make([]uint64, 0, maxIterations)
	rec.SortedVaultIndex.Iterate("", "", func(_ string, v any) bool {
		candidates = append(candidates, v.(uint64))
		return len(candidates) >= maxIterations
	})
	if len(candidates) == 0 {
		panic(types.ErrNothingToRedeem)
	}

	branchDebtSnapshot := rec.State.TotalPrincipalDebt
	// Pre-flight CEI check: compute how much debt is redeemable across candidates so we
	// validate maxFeeBps BEFORE mutating any vault or burning tokens (safe even under revive).
	var estRedeem uint64
	estRem := ausdAmount
	for _, vid := range candidates {
		if estRem == 0 {
			break
		}
		raw := vaults.Get(vaultKey(vid))
		if raw == nil {
			continue
		}
		v := raw.(*types.Vault)
		if v.Collateral == 0 {
			continue
		}
		snapC := fp.MustParseU128(v.RedistCollSnapshot)
		snapD := fp.MustParseU128(v.RedistDebtSnapshot)
		pColl, pDebt, err := math.PendingRedist(v.PrincipalDebt, rec.Redist, snapC, snapD)
		if err != nil {
			panic(err)
		}
		effColl, okC := fp.AddU64(v.Collateral, pColl)
		effDebt, okD := math.VaultTotalDebt(v.PrincipalDebt, pDebt, v.AnnualRateBps, v.LastInterestTime, now)
		if !okC || !okD {
			panic(types.ErrOverflow)
		}
		if effDebt == 0 || effColl == 0 {
			continue
		}
		take := fp.MinU64(estRem, effDebt)
		// Liquity MIN_NET_DEBT rule: partial redemptions must never leave dust (0 < debt < MinDebtAusd).
		if take < effDebt && effDebt-take < rec.Config.MinDebtAusd {
			take = fp.SatSubU64(effDebt, rec.Config.MinDebtAusd)
			if take == 0 {
				continue
			}
		}
		collForTake, ok := math.AusdToCollateral(take, pd.Price, rec.Config.CollateralDecimals, false)
		if !ok {
			panic(types.ErrOverflow)
		}
		if collForTake == 0 {
			if take == estRem {
				break
			}
			continue
		}
		if collForTake > effColl {
			collValUsd8 := math.CollValueUsd8(effColl, pd.Price, rec.Config.CollateralDecimals)
			capped, okCap := fp.MulDivU128x64ToU64Floor(collValUsd8, 1, fp.UsdToAusdFactor)
			if !okCap || capped == 0 {
				continue
			}
			if capped < take {
				take = capped
			}
		}
		estRedeem += take
		estRem -= take
	}
	if estRedeem == 0 {
		panic(types.ErrNothingToRedeem)
	}
	preBase := math.UpdateBaseRateOnRedeem(
		rec.State.RedeemBaseRateBps,
		now-rec.State.LastRedeemTime,
		rec.Config.RedeemBaseHalfLifeSec,
		estRedeem,
		branchDebtSnapshot,
	)
	preFeeBps := math.RedeemFeeBps(preBase, rec.Config.MinRedeemFeeBps, rec.Config.MaxRedeemFeeBps)
	if preFeeBps > maxFeeBps {
		panic(types.ErrMaxFeeExceeded)
	}

	remAusd := ausdAmount
	var totalRedeemed uint64
	var totalGrossColl uint64

	for _, vid := range candidates {
		if remAusd == 0 {
			break
		}
		raw := vaults.Get(vaultKey(vid))
		if raw == nil {
			continue
		}
		v := raw.(*types.Vault)
		settleVault(cur, rec, v, now)
		if v.PrincipalDebt == 0 || v.Collateral == 0 {
			continue
		}

		// Determine how much debt can be redeemed from this vault.
		// Enforce Liquity MIN_NET_DEBT rule so partial redemptions never create sub-MinDebt dust vaults.
		takeAusd := fp.MinU64(remAusd, v.PrincipalDebt)
		if takeAusd < v.PrincipalDebt && v.PrincipalDebt-takeAusd < rec.Config.MinDebtAusd {
			takeAusd = fp.SatSubU64(v.PrincipalDebt, rec.Config.MinDebtAusd)
			if takeAusd == 0 {
				continue
			}
		}
		collForTake, ok := math.AusdToCollateral(takeAusd, pd.Price, rec.Config.CollateralDecimals, false)
		if !ok {
			panic(types.ErrOverflow)
		}
		if collForTake == 0 {
			if takeAusd == remAusd {
				break
			}
			continue
		}
		if collForTake > v.Collateral {
			// Vault is undercollateralized below $1/aUSD: cap redemption to its remaining collateral.
			collForTake = v.Collateral
			collValUsd8 := math.CollValueUsd8(collForTake, pd.Price, rec.Config.CollateralDecimals)
			cappedAusd, okCap := fp.MulDivU128x64ToU64Floor(collValUsd8, 1, fp.UsdToAusdFactor)
			if !okCap || cappedAusd == 0 {
				continue
			}
			if cappedAusd < takeAusd {
				takeAusd = cappedAusd
			}
		}

		subWeightedRate(rec, v.PrincipalDebt, v.AnnualRateBps)
		v.PrincipalDebt -= takeAusd
		v.Collateral -= collForTake
		rec.TotalStake = fp.SatSubU64(rec.TotalStake, takeAusd)
		rec.State.TotalPrincipalDebt = fp.SatSubU64(rec.State.TotalPrincipalDebt, takeAusd)
		rec.State.TotalCollateral = fp.SatSubU64(rec.State.TotalCollateral, collForTake)

		if v.PrincipalDebt == 0 {
			// Vault fully redeemed: remove all AVL nodes, retire gas reserve, return remaining collateral to owner.
			owner := v.Owner
			ownerLeftover := v.Collateral
			gasReserve := v.LiqGasReserveAusd

			vaults.Remove(vaultKey(v.ID))
			ownerVaults.Remove(ownerVaultKey(owner, v.ID))
			rec.SortedVaultIndex.Remove(rateKey(v.AnnualRateBps, v.ID))
			if rec.VaultCount > 0 {
				rec.VaultCount--
			}
			if gasReserve > 0 {
				totalGasReserveAusd = fp.SatSubU64(totalGasReserveAusd, gasReserve)
				ausd.Burn(cross(cur), mustInt64(gasReserve))
			}
			if ownerLeftover > 0 {
				rec.State.TotalCollateral = fp.SatSubU64(rec.State.TotalCollateral, ownerLeftover)
				sendCollateral(cur, rec.Config, owner, ownerLeftover)
			}
		} else {
			addWeightedRate(rec, v.PrincipalDebt, v.AnnualRateBps)
		}

		remAusd -= takeAusd
		totalRedeemed += takeAusd
		totalGrossColl += collForTake
	}

	if totalRedeemed == 0 || totalGrossColl == 0 {
		panic(types.ErrNothingToRedeem)
	}

	// Update exponential base rate (pure integer decay + bump) and enforce maxFeeBps.
	dt := now - rec.State.LastRedeemTime
	newBase := math.UpdateBaseRateOnRedeem(
		rec.State.RedeemBaseRateBps,
		dt,
		rec.Config.RedeemBaseHalfLifeSec,
		totalRedeemed,
		branchDebtSnapshot,
	)
	feeBps := math.RedeemFeeBps(newBase, rec.Config.MinRedeemFeeBps, rec.Config.MaxRedeemFeeBps)
	if feeBps > maxFeeBps {
		panic(types.ErrMaxFeeExceeded)
	}
	rec.State.RedeemBaseRateBps = newBase
	rec.State.LastRedeemTime = now

	// Fee taken from gross collateral (ceil, 100% -> Protocol Reserve) so aUSD burn matches cancelled debt 1:1.
	collFee, ok := math.ApplyBpsCeil(totalGrossColl, feeBps)
	if !ok || collFee > totalGrossColl {
		collFee = totalGrossColl
	}
	netCollOut := totalGrossColl - collFee

	// Burn totalRedeemed aUSD from caller via allowance & send net collateral.
	ausd.BurnFrom(cross(cur), caller, mustInt64(totalRedeemed))
	if collFee > 0 {
		sendCollateral(cur, rec.Config, protocolReserveAddr, collFee)
	}
	if netCollOut > 0 {
		sendCollateral(cur, rec.Config, caller, netCollOut)
	}

	chain.Emit(
		"Redeemed",
		"branch_id", branchID,
		"redeemer", caller.String(),
		"redeemed_ausd", strconv.FormatUint(totalRedeemed, 10),
		"net_coll_out", strconv.FormatUint(netCollOut, 10),
		"coll_fee", strconv.FormatUint(collFee, 10),
		"fee_bps", strconv.FormatUint(feeBps, 10),
		"new_base_rate_bps", strconv.FormatUint(newBase, 10),
	)
	return netCollOut
}

// TriggerBranchShutdown freezes a single compromised branch (TCR < SCR OR por_v2 bridge
// attested undercollateralized; admin may also shut down any unhealthy bridged branch)
// and fixes a par-capped ShutdownCollPerAusd ratio, reserving remaining equity for borrowers.
func TriggerBranchShutdown(cur realm, branchID string, packedObs string) {
	rec := mustGetBranch(branchID)
	if rec.Config.Shutdown {
		panic(types.ErrBranchShutdown)
	}

	bridgeShutdownAllowed := false
	if rec.Config.PoRReserveID != "" {
		undercoll, _ := por_guard.IsBridgeUndercollateralized(rec.Config.PoRReserveID)
		if undercoll {
			bridgeShutdownAllowed = true
		} else if cur.Previous().Address() == admin {
			healthy, _ := por_guard.IsBridgeHealthy(rec.Config.PoRReserveID)
			bridgeShutdownAllowed = !healthy
		}
	}

	var price uint64
	if bridgeShutdownAllowed {
		// Bridge circuit breaker tripped: allow shutdown even if oracle is stale/paused.
		if pd, ok := oracle_adapter.LastGoodPrice(rec.Config.OracleFeedID); ok {
			price = pd.Price
		}
	} else {
		pd := oracle_adapter.VerifyLatestOrNewer(cross(cur), rec.Config.OracleFeedID, packedObs, 0)
		price = pd.Price
		if rec.State.TotalPrincipalDebt == 0 {
			panic(types.ErrInvalidConfig)
		}
		tcr := math.TCRBps(rec.State.TotalCollateral, price, rec.Config.CollateralDecimals, rec.State.TotalPrincipalDebt)
		if tcr >= rec.Config.SCRBps {
			panic(types.ErrBelowMCR) // branch is still solvent above SCR
		}
	}

	rec.Config.Shutdown = true
	rec.Config.MintPaused = true
	rec.State.ShutdownPriceUsd8 = price

	var ratio = fp.U128Zero()
	var redeemableColl uint64
	if rec.State.TotalPrincipalDebt > 0 && rec.State.TotalCollateral > 0 {
		redeemableColl = rec.State.TotalCollateral
		if price > 0 {
			if parColl, okPar := math.AusdToCollateral(rec.State.TotalPrincipalDebt, price, rec.Config.CollateralDecimals, false); okPar && parColl < redeemableColl {
				redeemableColl = parColl
			}
		}
		var ok bool
		ratio, ok = fp.MulDivU128x64Floor(fp.U128From64(redeemableColl), fp.AccScale, rec.State.TotalPrincipalDebt)
		if !ok {
			panic(types.ErrOverflow)
		}
	}
	rec.State.ShutdownRedeemableColl = redeemableColl
	rec.State.ShutdownCollPerAusd = fp.U128String(ratio)

	chain.Emit(
		"BranchShutdownTriggered",
		"branch_id", branchID,
		"bridge_unhealthy", strconv.FormatBool(bridgeShutdownAllowed),
		"shutdown_price_usd8", strconv.FormatUint(price, 10),
		"redeemable_coll", strconv.FormatUint(redeemableColl, 10),
		"coll_per_ausd_e18", rec.State.ShutdownCollPerAusd,
	)
}

// RedeemFromShutdownBranch lets any aUSD holder exchange aUSD at par (up to
// ShutdownRedeemableColl) from a branch that has entered Shutdown mode, without
// draining overcollateralized borrower equity.
func RedeemFromShutdownBranch(cur realm, branchID string, ausdAmount uint64) uint64 {
	if ausdAmount == 0 || ausdAmount > maxInt64 {
		panic(types.ErrInvalidAmount)
	}
	rec := mustGetBranch(branchID)
	if !rec.Config.Shutdown {
		panic(types.ErrInvalidConfig)
	}
	ratio := fp.MustParseU128(rec.State.ShutdownCollPerAusd)
	if ratio.IsZero() || rec.State.ShutdownRedeemableColl == 0 || rec.State.TotalCollateral == 0 || rec.State.TotalPrincipalDebt == 0 {
		panic(types.ErrNothingToRedeem)
	}

	collOut, ok := fp.MulDivU128x64ToU64Floor(ratio, ausdAmount, fp.AccScale)
	if !ok || collOut == 0 {
		panic(types.ErrInvalidAmount)
	}
	ausdToBurn := ausdAmount
	if collOut > rec.State.ShutdownRedeemableColl {
		collOut = rec.State.ShutdownRedeemableColl
		// Cap burned aUSD proportionally so caller never burns more aUSD than remaining redeemable collateral received.
		if ratio.Hi == 0 && ratio.Lo > 0 {
			needed, okBurn := fp.MulDivU128x64ToU64Ceil(fp.U128From64(collOut), fp.AccScale, ratio.Lo)
			if okBurn && needed < ausdToBurn {
				ausdToBurn = needed
			}
		}
		if rec.State.TotalPrincipalDebt > 0 && rec.State.TotalPrincipalDebt < ausdToBurn {
			ausdToBurn = rec.State.TotalPrincipalDebt
		}
		if ausdToBurn == 0 {
			panic(types.ErrInvalidAmount)
		}
	}

	caller := cur.Previous().Address()
	rec.State.ShutdownRedeemableColl -= collOut
	rec.State.TotalCollateral -= collOut
	rec.State.TotalPrincipalDebt = fp.SatSubU64(rec.State.TotalPrincipalDebt, ausdToBurn)
	ausd.BurnFrom(cross(cur), caller, mustInt64(ausdToBurn))
	sendCollateral(cur, rec.Config, caller, collOut)

	chain.Emit(
		"ShutdownRedeemed",
		"branch_id", branchID,
		"redeemer", caller.String(),
		"ausd_burned", strconv.FormatUint(ausdToBurn, 10),
		"coll_out", strconv.FormatUint(collOut, 10),
	)
	return collOut
}

// ClaimShutdownSurplus lets a vault owner reclaim their remaining collateral equity
// (above par-capped debt backing) after a branch enters Shutdown mode, deleting all
// AVL vault entries and retiring the vault's liquidation gas reserve.
func ClaimShutdownSurplus(cur realm, vaultID uint64) uint64 {
	v := mustGetVault(vaultID)
	caller := cur.Previous().Address()
	if caller != v.Owner {
		panic(types.ErrUnauthorized)
	}
	rec := mustGetBranch(v.BranchID)
	if !rec.Config.Shutdown {
		panic(types.ErrInvalidConfig)
	}

	snapC := fp.MustParseU128(v.RedistCollSnapshot)
	snapD := fp.MustParseU128(v.RedistDebtSnapshot)
	pColl, pDebt, err := math.PendingRedist(v.PrincipalDebt, rec.Redist, snapC, snapD)
	if err != nil {
		panic(err)
	}
	vColl, ok := fp.AddU64(v.Collateral, pColl)
	if !ok {
		panic(types.ErrOverflow)
	}
	vDebt, ok := fp.AddU64(v.PrincipalDebt, pDebt)
	if !ok {
		panic(types.ErrOverflow)
	}
	rec.UnappliedRedistColl = fp.SatSubU64(rec.UnappliedRedistColl, pColl)
	rec.UnappliedRedistDebt = fp.SatSubU64(rec.UnappliedRedistDebt, pDebt)

	var vaultSurplus uint64
	if rec.State.ShutdownPriceUsd8 > 0 {
		if debtCollNeeded, okC := math.AusdToCollateral(vDebt, rec.State.ShutdownPriceUsd8, rec.Config.CollateralDecimals, true); okC {
			vaultSurplus = fp.SatSubU64(vColl, debtCollNeeded)
		}
	}
	availSurplus := fp.SatSubU64(rec.State.TotalCollateral, rec.State.ShutdownRedeemableColl)
	payout := fp.MinU64(vaultSurplus, availSurplus)

	gasReserve := v.LiqGasReserveAusd
	removeVaultRecords(rec, v)
	if gasReserve > 0 {
		totalGasReserveAusd = fp.SatSubU64(totalGasReserveAusd, gasReserve)
		ausd.Burn(cross(cur), mustInt64(gasReserve))
	}
	if payout > 0 {
		rec.State.TotalCollateral -= payout
		sendCollateral(cur, rec.Config, caller, payout)
	}

	chain.Emit(
		"ShutdownSurplusClaimed",
		"vault_id", strconv.FormatUint(v.ID, 10),
		"branch_id", rec.Config.BranchID,
		"owner", caller.String(),
		"surplus_coll", strconv.FormatUint(payout, 10),
	)
	return payout
}
