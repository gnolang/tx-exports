package bpsplit

import "errors"

type Split struct {
	Address string
	Bps     int64
}

type Payout struct {
	Address string
	Amount  int64
}

func ValidateSplits(splits []Split) error {
	if len(splits) == 0 {
		return errors.New("empty splits")
	}
	seen := make(map[string]bool)
	var total int64
	for _, s := range splits {
		if s.Address == "" {
			return errors.New("empty address")
		}
		if s.Bps <= 0 {
			return errors.New("bps must be positive")
		}
		if seen[s.Address] {
			return errors.New("duplicate address")
		}
		seen[s.Address] = true
		total += s.Bps
	}
	if total != 10000 {
		return errors.New("bps must equal 10000")
	}
	return nil
}

func ComputePayouts(amount int64, splits []Split) ([]Payout, int64, error) {
	if err := ValidateSplits(splits); err != nil {
		return nil, 0, err
	}
	out := make([]Payout, len(splits))
	var distributed int64
	for i, s := range splits {
		share := (amount * s.Bps) / 10000
		out[i] = Payout{Address: s.Address, Amount: share}
		distributed += share
	}
	remainder := amount - distributed
	return out, remainder, nil
}
