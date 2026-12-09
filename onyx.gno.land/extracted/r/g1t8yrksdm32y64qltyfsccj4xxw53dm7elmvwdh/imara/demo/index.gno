package demo

import (
	"strconv"
	"strings"

	"gno.land/p/g1t8yrksdm32y64qltyfsccj4xxw53dm7elmvwdh/imara/mathx/v1"
	"gno.land/p/nt/avl/v0"
)

var troves avl.Tree
var troveIndex avl.Tree
var totalCollateral uint64
var totalDebt uint64

type Trove struct {
	Collateral uint64
	Debt       uint64
}

func indexKey(coll, debt uint64, owner address) string {
	n, ok := mathx.NICR(coll, debt)
	if !ok {
		panic(ErrMath)
	}
	digits := strconv.FormatUint(n, 10)
	return strings.Repeat("0", 20-len(digits)) + digits + ":" + string(owner)
}

func indexOwner(key string) address {
	if len(key) <= 21 || key[20:21] != ":" {
		panic(ErrMath)
	}
	return address(key[21:])
}

func GetTrove(who address) Trove {
	v := troves.Get(string(who))
	if v == nil {
		return Trove{}
	}
	return v.(Trove)
}

func ownedTrove(who address) Trove {
	t := GetTrove(who)
	if t.Debt == 0 {
		panic(ErrNoTrove)
	}
	return t
}

func putTrove(who address, next Trove) {
	old := GetTrove(who)
	key := ""
	if next.Debt > 0 {
		key = indexKey(next.Collateral, next.Debt, who)
	}
	nextColl := add(totalCollateral-old.Collateral, next.Collateral)
	nextDebt := add(totalDebt-old.Debt, next.Debt)
	if old.Debt > 0 {
		troveIndex.Remove(indexKey(old.Collateral, old.Debt, who))
	}
	if next.Debt == 0 {
		troves.Remove(string(who))
	} else {
		troves.Set(string(who), next)
		troveIndex.Set(key, who)
	}
	totalCollateral, totalDebt = nextColl, nextDebt
}

func Totals() (collateral, debt uint64, count int) { return totalCollateral, totalDebt, troves.Size() }
