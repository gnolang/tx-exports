package cribb2

import (
	pcribb "gno.land/p/g1faxqz4h5ydulcswfjpykka8umdemmcgj006slm/cribb"
)

func (e *Engine) isReporter(a address) bool {
	_, ok := avlGet(e.reporters, string(a))
	return ok
}

func (e *Engine) reporterCount() uint64 { return uint64(e.reporters.Size()) }

func (e *Engine) addReporter(env Env, r address) error {
	if err := e.requireAdmin(env); err != nil {
		return err
	}
	if r == "" {
		return ErrBadAmount
	}
	if e.isReporter(r) {
		return ErrReporterExists
	}
	if e.reporterCount() >= MaxReporters {
		return ErrReporterLimit
	}
	e.reporters.Set(string(r), env.Height)
	e.record(env, "AddReporter", 0, r, "")
	return nil
}

func (e *Engine) removeReporter(env Env, r address) error {
	if err := e.requireAdmin(env); err != nil {
		return err
	}
	if !e.isReporter(r) {
		return ErrNotReporter
	}
	e.reporters.Remove(string(r))
	e.record(env, "RemoveReporter", 0, r, "")
	return nil
}

func (e *Engine) freshPrices(marketID, now, maxAge uint64) []uint64 {
	var out []uint64

	for i := 0; i < e.reporters.Size(); i++ {
		key, _ := e.reporters.GetByIndex(i)
		v, ok := avlGet(e.observations, posKey(marketID, address(key)))
		if !ok {
			continue
		}
		obs := v.(pcribb.PriceObservation)
		if obs.Price == 0 || obs.Height > now || now-obs.Height > maxAge {
			continue
		}
		out = append(out, obs.Price)
	}
	return out
}

func medianOf(vals []uint64) uint64 {
	n := len(vals)
	v := make([]uint64, n)
	copy(v, vals)
	for i := 1; i < n; i++ {
		x := v[i]
		j := i - 1
		for j >= 0 && v[j] > x {
			v[j+1] = v[j]
			j--
		}
		v[j+1] = x
	}
	if n%2 == 1 {
		return v[n/2]
	}
	a := v[n/2-1]
	b := v[n/2]
	return a + (b-a)/2
}

func (e *Engine) oraclePrice(ms MarketState, now uint64) (uint64, error) {
	if !ms.HasPrice || ms.Price.Price == 0 || ms.OracleTripped {
		return 0, ErrOracleUnavailable
	}
	if now < ms.Price.Height || now-ms.Price.Height > ms.M.Config.MaxPriceAgeBlocks {
		return 0, ErrOracleStale
	}
	n := uint64(len(e.freshPrices(ms.ID, now, ms.M.Config.MaxPriceAgeBlocks)))
	if n < ms.MinQuorum {
		return 0, ErrOracleQuorum
	}
	return ms.Price.Price, nil
}

func (e *Engine) submitPrice(env Env, marketID, price uint64) (bool, error) {
	if !e.isReporter(env.Caller) {
		return false, ErrNotReporter
	}
	ms, err := e.loadMarket(marketID)
	if err != nil {
		return false, err
	}
	if price == 0 {
		return false, pcribb.ErrZeroPrice
	}
	e.observations.Set(posKey(marketID, env.Caller), pcribb.PriceObservation{Price: price, Height: env.Height})

	cfg := ms.M.Config
	prices := e.freshPrices(marketID, env.Height, cfg.MaxPriceAgeBlocks)
	if uint64(len(prices)) < ms.MinQuorum {
		return false, nil
	}
	next := pcribb.PriceObservation{Price: medianOf(prices), Height: env.Height}
	verr := pcribb.ValidatePrice(cfg, ms.Price, ms.HasPrice, next, env.Height)
	if verr == pcribb.ErrPriceJump {
		if !ms.OracleTripped {
			ms.OracleTripped = true
			e.setMarket(ms)
			e.record(env, "OracleTripped", marketID, env.Caller, "")
		}
		return false, nil
	}
	if verr != nil {
		return false, verr
	}
	ms.Price = next
	ms.HasPrice = true
	ms.OracleTripped = false
	e.setMarket(ms)
	return true, nil
}

func (e *Engine) recoverOracle(env Env, marketID uint64) error {
	if err := e.requireAdmin(env); err != nil {
		return err
	}
	ms, err := e.loadMarket(marketID)
	if err != nil {
		return err
	}
	if !ms.OracleTripped {
		return ErrNotTripped
	}
	prices := e.freshPrices(marketID, env.Height, ms.M.Config.MaxPriceAgeBlocks)
	if uint64(len(prices)) < ms.MinQuorum {
		return ErrOracleQuorum
	}
	old := ms.Price.Price
	ms.Price = pcribb.PriceObservation{Price: medianOf(prices), Height: env.Height}
	ms.HasPrice = true
	ms.OracleTripped = false
	e.setMarket(ms)
	e.record(env, "RecoverOracle", marketID, "", "old="+u64s(old)+" new="+u64s(ms.Price.Price))
	return nil
}
