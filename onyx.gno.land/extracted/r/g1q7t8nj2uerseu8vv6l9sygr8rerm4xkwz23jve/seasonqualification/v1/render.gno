package seasonqualification

import (
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
)

const (
	readmeURL      = "https://github.com/ZiramBayam/season-ledger/blob/main/README.md"
	receiptDocsURL = readmeURL + "#saving-a-receipt-and-claiming"
	// maxRoundPathBytes bounds "round/<int64>/<g1address>" (6+19+1+40).
	maxRoundPathBytes = 66
)

// Render is a read-only GnoWeb view of one qualification pass. It only prints
// validated on-chain values and never reflects the raw requested path.
func Render(path string) string {
	if path == "" {
		return renderHome()
	}
	if len(path) > maxRoundPathBytes {
		return renderInvalid()
	}
	if strings.HasPrefix(path, "round/") {
		rest := strings.TrimPrefix(path, "round/")
		separator := strings.Index(rest, "/")
		if separator > 0 {
			destination, okRound := canonicalPositiveInt64(rest[:separator])
			player, okPlayer := canonicalAddress(rest[separator+1:])
			if okRound && okPlayer {
				return renderRound(destination, player)
			}
		}
	}
	return renderInvalid()
}

func realmPath() string {
	return unsafe.CurrentRealm().PkgPath()
}

// realmBase is this realm's GnoWeb path without the chain domain. The same
// code can therefore be deployed under any namespace.
func realmBase() string {
	return strings.TrimPrefix(realmPath(), runtime.ChainDomain())
}

func resultsBase() string {
	return strings.TrimPrefix(ResultsPackage, runtime.ChainDomain())
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Qualification\n\n")
	b.WriteString("Read-only qualification passes for Season Ledger. A pass is recorded for the round after a verified winning result; each player can hold one pass per destination round.\n\n")

	b.WriteString("Open a pass with `:round/<destination>/<address>`:\n\n")
	b.WriteString("- `<destination>`: positive round number, for example `2`\n")
	b.WriteString("- `<address>`: lowercase player address starting with `g1`\n\n")
	b.WriteString("[Results realm](" + resultsBase() + ") · [Source of this realm](" + realmBase() + "$source)\n\n")

	b.WriteString("## Claiming a pass\n\n")
	b.WriteString("Build a receipt from an offline manifest, then print the `Claim` arguments:\n\n")
	b.WriteString("```\n")
	b.WriteString("seasonarchive.py receipt --manifest manifest.json --ordinal 0 --out receipt-0.json\n")
	b.WriteString("seasonarchive.py claim-args --receipt receipt-0.json --chain-id <id> --producer <results-path>\n")
	b.WriteString("```\n\n")
	b.WriteString("Send the four `args_json` values with gnokey:\n\n")
	b.WriteString("```\n")
	b.WriteString("gnokey maketx call -pkgpath " + realmPath() + " -func Claim \\\n")
	b.WriteString("  -args <epoch> -args <ordinal> -args <record> -args <proof> ...\n")
	b.WriteString("```\n\n")
	b.WriteString("See [saving a receipt and claiming](" + receiptDocsURL + ") for the tested commands.\n")
	return b.String()
}

func renderRound(destination int64, player address) string {
	var b strings.Builder
	b.WriteString("# Round " + strconv.FormatInt(destination, 10) + "\n\n")
	if Qualified(destination, player) {
		b.WriteString("**Qualified**\n\n")
		b.WriteString("A qualification pass is recorded for this player and round.\n\n")
	} else {
		b.WriteString("**Not qualified**\n\n")
		b.WriteString("No qualification pass is recorded for this player and round.\n\n")
	}

	b.WriteString("- Player: `" + string(player) + "`\n")
	b.WriteString("- Destination round: `" + strconv.FormatInt(destination, 10) + "`\n\n")

	if destination > 1 {
		source := destination - 1
		b.WriteString("[Results for round " + strconv.FormatInt(source, 10) + "](" +
			resultsBase() + ":epoch/" + strconv.FormatInt(source, 10) + ") · ")
	} else {
		b.WriteString("[Results realm](" + resultsBase() + ") · ")
	}
	b.WriteString("[Claim guide](" + receiptDocsURL + ") · ")
	b.WriteString("[Results source](" + resultsBase() + "$source) · ")
	b.WriteString("[Qualification source](" + realmBase() + "$source)\n")
	return b.String()
}

func renderInvalid() string {
	return "# Qualification\n\nThat path is not valid.\n\n" +
		"Use `:round/<destination>/<address>` with a positive round number and a lowercase `g1...` player address, for example `:round/2/g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5`.\n\n" +
		"[Back to the qualification guide](" + realmBase() + ")\n"
}

// canonicalAddress accepts only the canonical lowercase Bech32 form of a
// valid Gno account address.
func canonicalAddress(value string) (address, bool) {
	if len(value) != 40 || value[0] != 'g' || value[1] != '1' {
		return "", false
	}
	for i := 0; i < len(value); i++ {
		c := value[i]
		if c >= 'a' && c <= 'z' {
			continue
		}
		if c >= '0' && c <= '9' {
			continue
		}
		return "", false
	}
	player := address(value)
	if !player.IsValid() {
		return "", false
	}
	return player, true
}

// canonicalPositiveInt64 accepts only the canonical decimal form of an
// int64 greater than zero: no sign, no leading zero, no surrounding text.
func canonicalPositiveInt64(value string) (int64, bool) {
	// int64 has at most 19 decimal digits.
	if value == "" || len(value) > 19 {
		return 0, false
	}
	for i := 0; i < len(value); i++ {
		if value[i] < '0' || value[i] > '9' {
			return 0, false
		}
	}
	number, err := strconv.ParseInt(value, 10, 64)
	if err != nil || number < 1 {
		return 0, false
	}
	if strconv.FormatInt(number, 10) != value {
		return 0, false
	}
	return number, true
}
