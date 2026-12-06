package lastcall

import "gno.land/p/nt/ufmt/v0"

const bucketBits = 7

type book struct {
	ticker    string
	isLong    bool
	low, high int64
	size      int64
	cost      int64
}

var (
	books    = map[string]*book{}
	sellSize = map[string]int64{}
)

func bucketOf(entry int64) (int64, int64) {
	shift := uint(0)
	for entry>>shift >= 1<<bucketBits {
		shift++
	}
	low := entry >> shift << shift
	return low, low + int64(1)<<shift
}

func bookOf(p *perp) *book {
	low, high := bucketOf(p.entry)
	k := ufmt.Sprintf("%s/%s/%d", p.ticker, sideOf(p.isLong), low)
	b, ok := books[k]
	if !ok {
		b = &book{ticker: p.ticker, isLong: p.isLong, low: low, high: high}
		books[k] = b
	}
	return b
}

func bookAdd(p *perp, size, cost int64) {
	b := bookOf(p)
	b.size += size
	b.cost += cost
}

func bookSub(p *perp, size, cost int64) {
	b := bookOf(p)
	b.size -= size
	b.cost -= cost
	if b.size <= 0 {
		low, _ := bucketOf(p.entry)
		delete(books, ufmt.Sprintf("%s/%s/%d", p.ticker, sideOf(p.isLong), low))
	}
}

func owedOnBook(b *book, mark int64) int64 {
	if b.isLong {
		switch {
		case mark >= b.high:
			return floorZero(notionalMicroUSD(mark, b.size) - b.cost)
		case mark > b.low:
			return notionalMicroUSD(mark-b.low, b.size)
		}
		return 0
	}
	switch {
	case mark <= b.low:
		return floorZero(b.cost - notionalMicroUSD(mark, b.size))
	case mark < b.high:
		return notionalMicroUSD(b.high-mark, b.size)
	}
	return 0
}

func owedToTraders() int64 {
	owed := int64(0)
	for _, t := range tickers {
		if p, ok := prices[t]; ok {
			owed += notionalMicroUSD(p.Value, StockSupply(t)+sellSize[t])
		}
	}
	for _, b := range books {
		owed += owedOnBook(b, prices[b.ticker].Value)
	}
	return owed
}
