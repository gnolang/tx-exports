package seasonresults

import (
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	seasoncodec "gno.land/p/g1q7t8nj2uerseu8vv6l9sygr8rerm4xkwz23jve/seasoncodec/v1"
)

const (
	// maxRenderedEpochs bounds the history list so the page stays short on
	// mobile. Older rounds remain reachable through :epoch/<number>.
	maxRenderedEpochs = 8
	readmeURL         = "https://github.com/ZiramBayam/season-ledger/blob/main/README.md"
	receiptDocsURL    = readmeURL + "#saving-a-receipt-and-claiming"
)

// Render is a read-only GnoWeb view. It never mutates state and only prints
// validated on-chain values as Markdown text.
func Render(path string) string {
	if path == "" {
		return renderHome()
	}
	if strings.HasPrefix(path, "epoch/") {
		epoch, ok := canonicalPositiveInt64(strings.TrimPrefix(path, "epoch/"))
		if ok {
			return renderEpoch(epoch)
		}
	}
	return renderInvalidEpoch()
}

// realmBase is the GnoWeb path of this realm, without the chain domain, so
// links keep working when the same code is deployed under another namespace.
func realmBase() string {
	return strings.TrimPrefix(unsafe.CurrentRealm().PkgPath(), runtime.ChainDomain())
}

// qualificationBase is the qualification realm in this deployment's namespace.
// Both realms use fixed package names under the same namespace.
func qualificationBase() string {
	return strings.TrimSuffix(realmBase(), "/seasonresults/v1") + "/seasonqualification/v1"
}

func epochLink(epoch int64) string {
	return realmBase() + ":epoch/" + strconv.FormatInt(epoch, 10)
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Season Ledger\n\n")
	b.WriteString("Read-only match results. The operator opens, seals, exports, and prunes rounds; players keep receipts and claim passes in the qualification realm.\n\n")

	b.WriteString("## Current round\n\n")
	if len(epochs) == 0 {
		b.WriteString("No round has been opened yet.\n\n")
	} else {
		number := len(epochs)
		meta := epochs[number-1]
		b.WriteString("**Round " + strconv.Itoa(number) + " · " + meta.status + "**")
		if meta.count > 0 {
			b.WriteString(" · " + plural(meta.count, "result"))
		}
		b.WriteString("\n\n")
		switch meta.status {
		case StatusOpen:
			b.WriteString("Results are still being added.\n\n")
		case StatusSealed:
			b.WriteString("The round is sealed. Save a receipt before it is pruned.\n\n")
		case StatusPruned:
			b.WriteString("The round is pruned. The operator can open the next round.\n\n")
		}
		b.WriteString("[Open round " + strconv.Itoa(number) + " details](" + epochLink(int64(number)) + ")\n\n")
	}

	if len(epochs) > 0 {
		b.WriteString("## Rounds\n\n")
		first := len(epochs) - maxRenderedEpochs
		if first < 0 {
			first = 0
		}
		for i := len(epochs) - 1; i >= first; i-- {
			meta := epochs[i]
			number := i + 1
			b.WriteString("- [Round " + strconv.Itoa(number) + " · " + meta.status + "](" +
				epochLink(int64(number)) + ")")
			if meta.count > 0 {
				b.WriteString(" · " + plural(meta.count, "result"))
			}
			b.WriteString("\n")
		}
		if first > 0 {
			b.WriteString("\nShowing the latest " + strconv.Itoa(maxRenderedEpochs) +
				" of " + strconv.Itoa(len(epochs)) +
				" rounds. Open an older round with `:epoch/<number>` in the URL.\n")
		}
		b.WriteString("\n")
	}

	b.WriteString("## Receipts and claims\n\n")
	b.WriteString("A sealed round keeps its matches until it is pruned. Before pruning:\n\n")
	b.WriteString("1. Export the sealed round with `seasonarchive.py export` and keep the manifest offline.\n")
	b.WriteString("2. Build a receipt from the saved manifest with `seasonarchive.py receipt`.\n")
	b.WriteString("3. Check it with `seasonarchive.py verify`, then print the `Claim` arguments with `seasonarchive.py claim-args`.\n")
	b.WriteString("4. Send `Claim` to the qualification realm with gnokey.\n\n")
	b.WriteString("See [saving a receipt and claiming](" + receiptDocsURL + ") for the tested commands.\n\n")
	b.WriteString("[Qualification realm](" + qualificationBase() + ") · [Source of this realm](" + realmBase() + "$source) · [Help](" + realmBase() + "$help)\n")
	return b.String()
}

func renderEpoch(epoch int64) string {
	meta, ok := epochAt(epoch)
	if !ok {
		return "# Round " + strconv.FormatInt(epoch, 10) + "\n\nRound not found.\n\n" +
			"[Back to rounds](" + realmBase() + ")\n"
	}

	var b strings.Builder
	b.WriteString("# Round " + strconv.FormatInt(epoch, 10) + "\n\n")
	b.WriteString("**Status: " + meta.status + "**")
	if meta.count > 0 {
		b.WriteString(" · " + plural(meta.count, "result"))
	}
	b.WriteString("\n\n")
	b.WriteString("[Back to rounds](" + realmBase() + ")\n\n")

	switch meta.status {
	case StatusOpen:
		b.WriteString("This round is open. More results may be added. See [saving a receipt and claiming](" + receiptDocsURL + ") before the round is sealed.\n\n")
	case StatusSealed:
		b.WriteString("> **Save a receipt before this round is pruned.** Pruning removes the match list; the root, count, and digest stay on chain.\n>\n")
		b.WriteString("> Export with `seasonarchive.py export`, build a receipt with `seasonarchive.py receipt`, and prepare a claim with `seasonarchive.py claim-args`. See [saving a receipt and claiming](" + receiptDocsURL + ").\n\n")
	case StatusPruned:
		b.WriteString("This round is pruned. The match list is no longer stored on chain; keep your offline manifest or receipt to verify a result.\n\n")
		b.WriteString("See [saving a receipt and claiming](" + receiptDocsURL + ") to verify the receipt and prepare the claim.\n\n")
	}

	if meta.status != StatusPruned {
		b.WriteString("## Results\n\n")
		if payloadEpoch != epoch {
			b.WriteString("No results are available in the active payload.\n\n")
		} else if len(payload) == 0 {
			b.WriteString("No results have been added yet.\n\n")
		} else {
			for i := 0; i < len(payload); i++ {
				record, err := seasoncodec.DecodeRecord(payload[i])
				if err != nil {
					b.WriteString("- Result " + strconv.Itoa(i) + ": unreadable.\n")
					continue
				}
				b.WriteString("- **`" + record.MatchID + "`**\n")
				b.WriteString("  A `" + string(record.PlayerA) + "` vs B `" + string(record.PlayerB) + "`\n")
				b.WriteString("  Outcome: " + outcomeLabel(record.Outcome) + "\n")
			}
			b.WriteString("\n")
		}
	}

	b.WriteString("## Round data\n\n")
	b.WriteString("- Status: `" + meta.status + "`\n")
	b.WriteString("- Results: `" + strconv.Itoa(meta.count) + "`\n")
	if meta.sealedHeight > 0 {
		b.WriteString("- Sealed at height: `" + strconv.FormatInt(meta.sealedHeight, 10) + "`\n")
	}
	if meta.pruneAfter > 0 {
		b.WriteString("- Prune after height: `" + strconv.FormatInt(meta.pruneAfter, 10) + "`\n")
	}
	if meta.prunedHeight > 0 {
		b.WriteString("- Pruned at height: `" + strconv.FormatInt(meta.prunedHeight, 10) + "`\n")
	}
	b.WriteString("\n")

	if meta.rootHex != "" {
		b.WriteString("**Root**\n\n```\n" + meta.rootHex + "\n```\n\n")
	}
	if meta.manifestDigestHex != "" {
		b.WriteString("**Manifest digest**\n\n```\n" + meta.manifestDigestHex + "\n```\n\n")
	}
	b.WriteString("[Qualification realm](" + qualificationBase() + ") · [Source of this realm](" + realmBase() + "$source)\n")
	return b.String()
}

func renderInvalidEpoch() string {
	return "# Round\n\nThat epoch path is not valid.\n\n" +
		"Use `:epoch/<number>` with a positive whole number, for example `:epoch/1`.\n\n" +
		"[Back to rounds](" + realmBase() + ")\n"
}

func outcomeLabel(outcome uint8) string {
	switch outcome {
	case seasoncodec.OutcomePlayerAWin:
		return "Player A wins"
	case seasoncodec.OutcomePlayerBWin:
		return "Player B wins"
	case seasoncodec.OutcomeDraw:
		return "draw"
	}
	return "unknown"
}

func plural(n int, word string) string {
	if n == 1 {
		return strconv.Itoa(n) + " " + word
	}
	return strconv.Itoa(n) + " " + word + "s"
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
