package feed

import (
	"strconv"
	"strings"
)

const feedRealmPath = "gno.land/r/g15m4r7j2udel0ayxnvg77e5gesqjvqs4rna8plc/feed"

func Render(path string) string {
	route := strings.TrimPrefix(path, "/")
	switch {
	case route == "":
		return renderFeed()
	case isValidSymbol(route) && prices.Has(route):
		return renderSymbol(route)
	default:
		return renderNotFound()
	}
}

func renderFeed() string {
	var b strings.Builder
	b.WriteString("# Feed\n\nRelayer broadcast price observations and match results, readable by any realm.\n\n")
	b.WriteString("## Prices\n\n")
	b.WriteString("| Symbol | Median | Decimals | Height | Sources |\n")
	b.WriteString("|---|---:|---:|---:|---:|\n")
	symbols := 0
	prices.Iterate("", "", func(key string, value any) bool {
		book, ok := value.(PriceData)
		if !ok || len(book.Observations) == 0 {
			return false
		}
		symbols++
		median, decimals, height, _ := GetPrice(key)
		b.WriteString("| ")
		b.WriteString(key)
		b.WriteString(" | ")
		b.WriteString(strconv.FormatInt(median, 10))
		b.WriteString(" | ")
		b.WriteString(strconv.FormatUint(uint64(decimals), 10))
		b.WriteString(" | ")
		b.WriteString(strconv.FormatInt(height, 10))
		b.WriteString(" | ")
		b.WriteString(strconv.Itoa(len(book.Observations)))
		b.WriteString(" |\n")
		return false
	})
	if symbols == 0 {
		b.WriteString("| No symbols yet | | | | |\n")
	}
	b.WriteString("\n## Results\n\n")
	b.WriteString("| Match | Outcome | Height |\n")
	b.WriteString("|---|---|---:|\n")
	count := 0
	results.Iterate("", "", func(key string, value any) bool {
		result, ok := value.(MatchResult)
		if !ok {
			return false
		}
		count++
		b.WriteString("| ")
		b.WriteString(key)
		b.WriteString(" | ")
		b.WriteString(result.Outcome)
		b.WriteString(" | ")
		b.WriteString(strconv.FormatInt(result.Height, 10))
		b.WriteString(" |\n")
		return false
	})
	if count == 0 {
		b.WriteString("| No results yet | | |\n")
	}
	return b.String()
}

func renderSymbol(symbol string) string {
	book, ok := prices.Get(symbol).(PriceData)
	if !ok || len(book.Observations) == 0 {
		return renderNotFound()
	}
	median, decimals, height, _ := GetPrice(symbol)
	var b strings.Builder
	b.WriteString("# ")
	b.WriteString(symbol)
	b.WriteString("\n\nMedian ")
	b.WriteString(strconv.FormatInt(median, 10))
	b.WriteString(" at ")
	b.WriteString(strconv.FormatUint(uint64(decimals), 10))
	b.WriteString(" decimals from height ")
	b.WriteString(strconv.FormatInt(height, 10))
	b.WriteString(" with ")
	b.WriteString(strconv.Itoa(len(book.Observations)))
	b.WriteString(" sources.\n\n")
	b.WriteString("| Submitter | Value | Height |\n")
	b.WriteString("|---|---|---:|\n")
	for _, observation := range book.Observations {
		b.WriteString("| ")
		b.WriteString(observation.Submitter.String())
		b.WriteString(" | ")
		b.WriteString(strconv.FormatInt(observation.Value, 10))
		b.WriteString(" | ")
		b.WriteString(strconv.FormatInt(observation.Height, 10))
		b.WriteString(" |\n")
	}
	return b.String()
}

func renderNotFound() string {
	return "# Feed\n\nThat page was not found. [Back to the feed](" + realmLink() + ").\n"
}

func realmLink() string {
	return "/r/" + strings.TrimPrefix(feedRealmPath, "gno.land/r/")
}
