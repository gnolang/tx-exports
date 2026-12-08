package schedule

import (
	"errors"
	"strconv"
)

const (
	MinDepositUgnot int64  = 100_000 // 0.1 GNOT
	MinSlices       uint64 = 2
	MaxSlices       uint64 = 52
	PriceScale      int64  = 1_000_000 // 6-decimal micro-USD scaling
)

var (
	ErrDepositTooSmall = errors.New("deposit must be at least 100000 ugnot (0.1 GNOT)")
	ErrInvalidSlices   = errors.New("total slices must be between 2 and 52")
	ErrNegativeTime    = errors.New("interval and timestamps cannot be negative")
	ErrPlanCompleted   = errors.New("all tranches have already been executed")
	ErrInvalidPrice    = errors.New("execution price must be greater than zero")
)

type Plan struct {
	TotalAmount     int64
	AllocatedAmount int64
	TotalSlices     uint64
	ExecutedSlices  uint64
	IntervalSec     int64
	CreatedAt       int64
	LastExecAt      int64
	TotalSettledOut int64
}

func NewPlan(totalAmount int64, totalSlices uint64, intervalSec int64, now int64) (*Plan, error) {
	if totalAmount < MinDepositUgnot {
		return nil, ErrDepositTooSmall
	}
	if totalSlices < MinSlices || totalSlices > MaxSlices {
		return nil, ErrInvalidSlices
	}
	if intervalSec < 0 || now < 0 {
		return nil, ErrNegativeTime
	}

	return &Plan{
		TotalAmount:     totalAmount,
		AllocatedAmount: 0,
		TotalSlices:     totalSlices,
		ExecutedSlices:  0,
		IntervalSec:     intervalSec,
		CreatedAt:       now,
		LastExecAt:      now,
		TotalSettledOut: 0,
	}, nil
}

func (p *Plan) RemainingAmount() int64 {
	return p.TotalAmount - p.AllocatedAmount
}

func (p *Plan) IsComplete() bool {
	return p.ExecutedSlices >= p.TotalSlices
}

func (p *Plan) NextDueAt() int64 {
	if p.IsComplete() {
		return 0
	}
	return p.LastExecAt + p.IntervalSec
}

func (p *Plan) NextSliceAmount() int64 {
	if p.IsComplete() {
		return 0
	}
	if p.ExecutedSlices+1 == p.TotalSlices {
		return p.RemainingAmount()
	}
	return p.TotalAmount / int64(p.TotalSlices)
}

func (p *Plan) RecordExecution(priceMicroUSD int64, now int64) (sliceUgnot int64, settledOut int64, err error) {
	if p.IsComplete() {
		return 0, 0, ErrPlanCompleted
	}
	if priceMicroUSD <= 0 {
		return 0, 0, ErrInvalidPrice
	}
	if now < 0 {
		return 0, 0, ErrNegativeTime
	}

	sliceUgnot = p.NextSliceAmount()
	settledOut = (sliceUgnot * PriceScale) / priceMicroUSD

	p.AllocatedAmount += sliceUgnot
	p.TotalSettledOut += settledOut
	p.ExecutedSlices++
	p.LastExecAt = now

	return sliceUgnot, settledOut, nil
}

func (p *Plan) AverageCostBasisMicro() int64 {
	if p.TotalSettledOut <= 0 {
		return 0
	}
	return (p.AllocatedAmount * PriceScale) / p.TotalSettledOut
}

func (p *Plan) ProgressBps() uint64 {
	if p.TotalSlices == 0 {
		return 0
	}
	return (p.ExecutedSlices * 10000) / p.TotalSlices
}

func (p *Plan) Summary() string {
	return strconv.FormatUint(p.ExecutedSlices, 10) + "/" + strconv.FormatUint(p.TotalSlices, 10) + " slices"
}