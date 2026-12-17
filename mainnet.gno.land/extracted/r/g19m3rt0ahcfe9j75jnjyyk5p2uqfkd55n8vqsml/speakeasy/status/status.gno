// Package status is Speakeasy's public page on gnoweb, built with Bob. It
// reads only what the vault already makes public (totals, the latest
// transactions, the verifying key digests), so it holds no state and
// needs no wallet.
//
// It has no sign buttons: every deposit, private send and withdrawal needs
// a proof made in the browser from the user's secret, which gnoweb cannot
// do. Those actions stay in the web app and the command-line client.
//
// `speakeasy deploy -src realm/r/speakeasy/status -vault <vault path>` points
// it at a deployed vault and sets the notice, node and chain lines below.
package status

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/nym-bobkit001/chart/v0"
	"gno.land/p/nym-bobkit001/diagram/v0"
	"gno.land/p/nym-bobkit001/ui/v1"
	vault "gno.land/r/g19m3rt0ahcfe9j75jnjyyk5p2uqfkd55n8vqsml/speakeasy/v0"
)

const (
	appURL    = "https://usespeakeasy.app"
	repoURL   = "https://github.com/speakeasy-gno/speakeasy"
	shown     = 10 // transactions listed
)

// VaultPath is the vault this page reads; it must match the import above.
const VaultPath = "gno.land/r/g19m3rt0ahcfe9j75jnjyyk5p2uqfkd55n8vqsml/speakeasy/v0"

// SelfPath is this page's own realm path, for its source link.
const SelfPath = "gno.land/r/g19m3rt0ahcfe9j75jnjyyk5p2uqfkd55n8vqsml/speakeasy/status"

// NoticeTitle and Notice are the warning shown under the title.
const NoticeTitle = "An unaudited hackathon deployment"

const Notice = "This mainnet vault was deployed for the Gnome Tavern hackathon. It has had internal reviews only, no outside audit, and uses testnet proving keys and the BN254 curve. Deposits are capped at 10 GNOT per address and 1,000 GNOT in total. Use it at your own risk."

// RPC and ChainID are the node and chain the command-line example uses.
const RPC = "https://rpc.gno.land"

const ChainID = "gnoland-1"

// tx is one entry of the vault's recent list.
type tx struct {
	kind   string // "d" deposit, "t" private transfer, "w" withdrawal
	height int64
	at     int64 // unix seconds
	amount int64 // base units; 0 for a private transfer (hidden)
}

// recent parses vault.Recent: "kind,height,unix,amount" entries joined by
// semicolons, newest first.
func recent() []tx {
	raw := vault.Recent()
	if raw == "" {
		return nil
	}
	var out []tx
	for _, e := range strings.Split(raw, ";") {
		f := strings.Split(e, ",")
		if len(f) != 4 {
			continue
		}
		h, err1 := strconv.ParseInt(f[1], 10, 64)
		at, err2 := strconv.ParseInt(f[2], 10, 64)
		amt, err3 := strconv.ParseInt(f[3], 10, 64)
		if err1 != nil || err2 != nil || err3 != nil {
			continue
		}
		out = append(out, tx{kind: f[0], height: h, at: at, amount: amt})
	}
	return out
}

func Render(_ string) string {
	txs := recent()
	return ui.Page(
		ui.Hero("Speakeasy", "Private payments on Gno.land. Deposit any amount, pay a speakeasy1 address with the sender, recipient and amount hidden, and withdraw to a fresh address with nothing on chain pointing back to you.",
			ui.Button("Open the app", appURL),
			ui.Button("Read the code", repoURL, ui.Outline),
		),
		ui.Alert(ui.Warning, NoticeTitle, Notice),
		totals(),
		activity(txs),
		howItWorks(),
		verify(),
		ui.Footer(ui.Link("Open the app", appURL)+" · "+ui.Link("Code", repoURL)+" · "+ui.Link("The vault realm", ui.RealmURL(VaultPath))+" · "+ui.Link("This page's code", ui.RealmURL(SelfPath)+"$source")),
	)
}

func totals() string {
	fee := ui.Percent(float64(vault.ProtocolFee())/10000, 2)
	return ui.Stats(
		ui.Stat{Label: "Held for notes", Icon: "coins", Value: ui.Amount(vault.Balance(), vault.AssetDecimals()), Note: vault.AssetSymbol()},
		ui.Stat{Label: "Notes in the tree", Icon: "document", Value: ui.Number(int64(vault.NextIndex()))},
		ui.Stat{Label: "Deposits", Icon: "users", Value: ui.Number(int64(vault.DepositCount()))},
		ui.Stat{Label: "Protocol fee", Value: fee, Note: "on withdrawals"},
	)
}

func activity(txs []tx) string {
	if len(txs) == 0 {
		return ui.Section("Recent activity",
			ui.Empty("document", "No transactions yet", "Deposits, private sends and withdrawals appear here as they happen.", ui.Button("Open the app", appURL)),
		)
	}
	now := time.Now().Unix()
	var deposits, transfers, withdrawals float64
	var events []ui.Event
	for i, t := range txs {
		switch t.kind {
		case "d":
			deposits++
		case "t":
			transfers++
		case "w":
			withdrawals++
		}
		if i >= shown {
			continue
		}
		events = append(events, event(t, now))
	}
	return ui.Section("Recent activity",
		ui.Paragraph("The vault's latest "+ui.Plural(int64(len(txs)), "transaction", "transactions")+", newest first. A private send never shows its amount, sender or recipient, not even here."),
		ui.Columns(
			chart.Donut("By kind", []chart.Point{
				{Label: "Deposits", Value: deposits},
				{Label: "Private sends", Value: transfers},
				{Label: "Withdrawals", Value: withdrawals},
			}, chart.Options{Height: 220, Format: chart.Integer}),
			ui.Timeline(events...),
		),
	)
}

func event(t tx, now int64) ui.Event {
	when := "block " + ui.Number(t.height) + " · " + ui.Ago(now-t.at)
	switch t.kind {
	case "d":
		return ui.Event{Title: "Deposit of " + ui.Amount(t.amount, vault.AssetDecimals()) + " " + vault.AssetSymbol(), When: when, Kind: ui.Success}
	case "w":
		return ui.Event{Title: "Withdrawal of " + ui.Amount(t.amount, vault.AssetDecimals()) + " " + vault.AssetSymbol(), When: when, Kind: ui.Info}
	}
	return ui.Event{Title: "Private send", When: when, Text: "Sender, recipient and amount are hidden.", Kind: ui.Tip}
}

func howItWorks() string {
	nodes := []diagram.Node{
		{ID: "you", Label: "Your wallet", Shape: diagram.Round},
		{ID: "dep", Label: "Deposit"},
		{ID: "pool", Label: "The vault", Color: "#8B5CF6"},
		{ID: "send", Label: "Private send"},
		{ID: "wd", Label: "Withdraw"},
		{ID: "new", Label: "A fresh address", Shape: diagram.Round},
	}
	edges := []diagram.Edge{
		{From: "you", To: "dep", Label: "GNOT in"},
		{From: "dep", To: "pool", Label: "a hidden note"},
		{From: "pool", To: "send", Label: "proof, no names"},
		{From: "pool", To: "wd", Label: "proof, via a relayer"},
		{From: "wd", To: "new", Label: "GNOT out"},
	}
	return ui.Section("How it works",
		ui.Paragraph("Your browser makes a zero knowledge proof from your secret, and the vault checks it in plain Gno. Anyone can see that a proof was valid. Nobody can see which deposit it came from."),
		diagram.Flow("", nodes, edges, diagram.Options{Direction: diagram.Right}),
		ui.Alert(ui.Note, "How to use this vault", "Every deposit, private send and withdrawal needs a Groth16 proof generated on your own device from your secret key, which a gnoweb page cannot do, so you use a Speakeasy client. In the web app at usespeakeasy.app, choose the "+ChainID+" network where it is offered. With the speakeasy command-line client from the repository, pass -remote "+RPC+" -chainid "+ChainID+" -pool "+VaultPath+". Withdrawals to a fresh address go through a relayer, which pays the gas and takes its fee from the withdrawal."),
	)
}

func verify() string {
	return ui.Section("Check the vault yourself",
		ui.Paragraph("These come straight from the vault realm. The app checks its proving keys against the two digests before it makes a proof."),
		ui.KeyValue(
			"Current root", ui.Code(vault.Root()),
			"Insert key digest", ui.Code(vault.VKDigest("insert")),
			"Transact key digest", ui.Code(vault.VKDigest("transact")),
			"Notes waiting to join the tree", ui.Number(int64(len(strings.Split(vault.Pending(), ","))-btoi(vault.Pending() == ""))),
			"Fee goes to", treasury(),
		),
	)
}

func treasury() string {
	if t := vault.TreasuryAddress(); t != "" {
		return ui.Address(t)
	}
	return "nobody (no fee)"
}

func btoi(b bool) int {
	if b {
		return 1
	}
	return 0
}
