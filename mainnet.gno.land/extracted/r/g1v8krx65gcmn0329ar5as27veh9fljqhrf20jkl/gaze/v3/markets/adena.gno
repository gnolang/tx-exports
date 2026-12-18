package markets

import (
	"chain/runtime"
	"encoding/base64"
	"encoding/hex"
	"net/url"
	"strconv"
	"strings"
	"time"

	"gno.land/r/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/pamm"
	"gno.land/r/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/router"
)

// A gno-form POST only renders the review page. Adena reads .send and
// .max_deposit from an anchor, not from the native Execute form.
type walletDraft struct {
	market              pamm.MarketView
	method              string
	tags                []string
	values              url.Values
	fields              int
	problem             string
	form, args, summary strings.Builder
	account, payee      string
	send, storageLimit  int64
	signer, askAddress  bool
}

const maxInput = 9223372036854775807

func walletPage(rest string) string {
	const invalid = "This action is unavailable. Return to the market and refresh before trying again.\n"
	if len(rest) > 2048 {
		return invalid
	}
	path, query, submitted := strings.Cut(rest, "?")
	if path == "receipt" {
		return receiptLookup(runtime.ChainID(), query)
	}
	parts := strings.Split(path, "/")
	if len(parts) < 3 || !isMarketID(parts[2]) || !pamm.MarketById(parts[2]) {
		return invalid
	}
	d := walletDraft{market: pamm.MarketInfo(parts[2]), method: parts[1], tags: parts[3:]}
	if submitted {
		values, err := url.ParseQuery(query)
		if err != nil {
			return invalid
		}
		d.values = values
	}
	if !configureWallet(&d, parts[0]) {
		return invalid
	}
	storage := d.number("storage", "Maximum storage deposit in ugnot (1 to "+decimal(d.storageLimit)+")", 1, d.storageLimit)
	if submitted && (d.problem != "" || d.fields != len(d.values)) {
		if d.problem == "" {
			d.problem = "Unexpected fields."
		}
		return d.problem + " " + link("Start again", marketsPath("wallet/"+path)) + "\n"
	}
	pkg := webRoot + parts[0]
	header := link("Back to market", marketsPath(d.market.Id)) + "\n\n# " + plainText(d.market.Description, 160) + "\n\n" +
		"Chain: `" + runtime.ChainID() + "` · Action: `" + parts[0] + "." + d.method + "`\n\n" + d.summary.String() + "\n"
	if !submitted {
		intro := "The recipient is left empty on purpose: the contract pays the account that signs in Adena."
		if d.askAddress {
			intro = "Enter your own public wallet address where requested."
		}
		return header + intro + " Values appear in the page URL. Never enter a seed phrase or private key. Submitting here only prepares a review.\n\n" +
			"<gno-form path=\"wallet/" + path + "\">\n" + d.form.String() + "</gno-form>\n"
	}
	href := pkg + "$help&func=" + d.method + d.args.String()
	if d.send > 0 {
		href += "&.send=" + decimal(d.send) + "ugnot"
	}
	href += "&.max_deposit=" + decimal(storage) + "ugnot"
	var b strings.Builder
	b.WriteString(header + "## Review before signing\n\n")
	b.WriteString("- Contract: `gno.land" + pkg + "`\n- Send: **" + decimal(d.send) + " ugnot** (" + gnot(d.send) + " GNOT)\n- Storage cap: **" + decimal(storage) + " ugnot** (" + gnot(storage) + " GNOT; not a fee estimate)\n")
	b.WriteString("\nCheck the signing account, parameters, payment, storage cap and separate gas fee in the wallet. If anything differs, cancel and prepare again.\n\n")
	if d.payee != "" {
		b.WriteString("> [!WARNING] Payout recipient\n> The payout of this call goes to `" + d.payee + "`, which need not be the account that signs. Stop if this is not your own wallet.\n\n")
	}
	b.WriteString(link("Review in Adena", href) + " · " + link("Start again", marketsPath("wallet/"+path)) + "\n\n")
	b.WriteString("With a compatible Adena extension, the link opens wallet approval. Otherwise use the native form and verify the command manually: ")
	if d.send > 0 {
		b.WriteString("set `-send " + decimal(d.send) + "ugnot` and ")
	} else {
		b.WriteString("omit `-send` and ")
	}
	b.WriteString("set `-max-deposit " + decimal(storage) + "ugnot`.\n\n")
	b.WriteString("Opening a link is not confirmation. Check the exact transaction hash for a successful result on this chain before retrying.")
	if name, _ := receiptNetwork(runtime.ChainID()); name != "" {
		b.WriteString(" " + link("Check "+name+" transaction", marketsPath("wallet/receipt")))
	}
	if d.account != "" {
		b.WriteString(" " + link("Reload portfolio", marketsPath("portfolio/"+d.account)))
	} else {
		b.WriteString(" " + link("Open portfolio", marketsPath("portfolio")))
	}
	return b.String() + "\n"
}

func receiptNetwork(chainID string) (string, string) {
	switch chainID {
	case "gnoland-1":
		return "mainnet", "https://rpc.gno.land"
	case "onyx-1":
		return "Onyx", "https://rpc.onyx.testnets.gno.land"
	}
	return "", ""
}

// A Render call cannot see a wallet result. Offer a read-only lookup on
// the matching public network without treating an arbitrary hash as success.
func receiptLookup(chainID, query string) string {
	name, rpc := receiptNetwork(chainID)
	if rpc == "" {
		return "Transaction lookup is unavailable on this network.\n"
	}
	heading := "# Check " + name + " transaction\n\n"
	if query == "" {
		return heading + "Copy the transaction hash from Adena activity. This lookup does not send a transaction.\n\n" +
			`<gno-form path="wallet/receipt">
<gno-input name="hash" type="text" placeholder="Transaction hash (hex or base64)" required="true" />
</gno-form>` + "\n"
	}
	values, err := url.ParseQuery(query)
	const invalid = "Enter a valid 32-byte transaction hash.\n"
	if err != nil || len(values) != 1 || len(values["hash"]) != 1 {
		return invalid
	}
	raw := values.Get("hash")
	var hash []byte
	if len(raw) == 44 {
		hash, err = base64.StdEncoding.DecodeString(raw)
	} else {
		hash, err = hex.DecodeString(strings.TrimPrefix(raw, "0x"))
	}
	if err != nil || len(hash) != 32 {
		return invalid
	}
	return heading + link("Look up result on the "+name+" RPC", rpc+"/tx?hash=0x"+hex.EncodeToString(hash)+"&prove=false") +
		"\n\nVerify `result.hash` matches `" + base64.StdEncoding.EncodeToString(hash) + "`, `result.height` is positive and `result.tx_result.ResponseBase.Error` is `null`. Check the expected contract and amounts in the events. A missing result is not confirmation.\n"
}

func decimal(n int64) string { return strconv.FormatInt(n, 10) }

// gnot formats a non-negative ugnot amount as GNOT with six decimals.
func gnot(ugnot int64) string {
	return decimal(ugnot/1000000) + "." + decimal(ugnot%1000000 + 1000000)[1:]
}

// Only contract constants, checked identifiers, addresses and canonical
// numeric/boolean values may enter the link or the Markdown review.
func (d *walletDraft) bind(name, value string) {
	d.args.WriteString("&" + name + "=" + value)
	d.summary.WriteString("- " + name + ": `" + value + "`\n")
}

func (d *walletDraft) input(name, label string) string {
	d.fields++
	if d.values == nil {
		d.form.WriteString(`<gno-input name="` + name + `" type="text" placeholder="` + label + `" required="true" />` + "\n")
		return ""
	}
	if len(d.values[name]) != 1 {
		d.problem = "Enter each required field exactly once."
	}
	return d.values.Get(name)
}

func (d *walletDraft) number(name, label string, lower, upper int64) int64 {
	value := d.input(name, label)
	if d.values == nil {
		return 0
	}
	n, err := strconv.ParseInt(value, 10, 64)
	if err != nil || n < lower || n > upper || decimal(n) != value {
		d.problem = "Check " + name + ": enter a whole number from " + decimal(lower) + " to " + decimal(upper) + "."
		return 0
	}
	if name != "storage" {
		d.bind(name, value)
	}
	return n
}

// recipient takes an explicit address from the query. Use it only where the
// contract refuses an empty address; the review then shows a payout warning,
// because a crafted URL can carry another account.
func (d *walletDraft) recipient(name string) {
	d.askAddress = true
	account := d.input(name, "Your public Gno address (g1…)")
	if d.values != nil {
		if !validAccount(account) {
			d.problem = "Enter a valid public Gno address."
			return
		}
		d.account, d.payee = account, account
		d.bind(name, account)
	}
}

// toSigner binds a recipient argument to empty and accepts none from the
// query. The router and order book resolve an empty address to the signer
// (errors.ReceiverOrCaller), so a crafted link cannot redirect shares or
// coins to another account. A recipient in the query is an unexpected field.
func (d *walletDraft) toSigner(name string) {
	d.signer = true
	d.args.WriteString("&" + name + "=")
	d.summary.WriteString("- " + name + ": empty, resolved to the signing account\n")
}

func (d *walletDraft) choice(name, question string) {
	d.fields++
	if d.values == nil {
		d.form.WriteString(`<gno-select name="` + name + `" value="true" description="` + question + `" required="true" />` + "\n" +
			`<gno-select name="` + name + `" value="false" required="true" />` + "\n")
		return
	}
	v := d.values.Get(name)
	if len(d.values[name]) != 1 || !isBool(v) {
		d.problem = "Choose true or false for " + name + "."
		return
	}
	d.bind(name, v)
}

func isBool(s string) bool { return s == "true" || s == "false" }

func (d *walletDraft) deadline(end int64) {
	now := time.Now().Unix()
	label := "Deadline in Unix seconds (now: " + decimal(now)
	if end != maxInput {
		label += ", latest: " + decimal(end)
	}
	d.number("deadline", label+")", now+1, end)
}

func (d *walletDraft) configure(pkg, buyMethod, sellMethod string, tradeStorageLimit int64) bool {
	m := d.market
	open := pamm.TradingOpen(m.Id)
	boot := router.IsBootstrapped(m.Id)
	d.bind("marketId", m.Id)
	if len(d.tags) > 0 && !isBool(d.tags[0]) {
		return false
	}
	d.storageLimit = 500000
	switch pkg + "/" + d.method {
	case "router/" + buyMethod, "router/" + sellMethod:
		buy := d.method == buyMethod
		if !open || !boot || (buy && len(d.tags) != 1) || (!buy && len(d.tags) != 0) {
			return false
		}
		d.storageLimit = tradeStorageLimit
		d.summary.WriteString("- Use a fresh quote. A book limit of 0 skips the book; your minimum protects the whole trade.\n")
		if buy {
			d.bind("buyYes", d.tags[0])
			d.send = d.number("collateralIn", "Buy amount in ugnot", 1, maxInput)
			d.number("minSharesOut", "Minimum raw shares to receive", 1, maxInput)
			d.number("maxPriceBps", "Book ceiling in bps (0–9999)", 0, 9999)
		} else {
			d.choice("sellYes", "Sell YES? Select false for NO.")
			d.number("sharesIn", "Raw shares to sell", 1, maxInput)
			d.number("minOut", "Minimum ugnot to receive", 1, maxInput)
			d.number("minPriceBps", "Book floor in bps (0–9999)", 0, 9999)
		}
		d.toSigner("to")
		if buy {
			d.bind("allowVaultMint", "false")
		}
		d.deadline(m.Close)
	case "router/MintAndVaultWithDeadline":
		if !open || !boot || len(d.tags) != 1 {
			return false
		}
		d.storageLimit = 10000000
		d.summary.WriteString("- Keep " + sideName(d.tags[0] == "true") + " in your wallet and vault " + sideName(d.tags[0] != "true") + ". This can reset your cooldown.\n")
		d.send = d.number("collateralIn", "Collateral to split in ugnot", 1, maxInput)
		d.bind("keepYes", d.tags[0])
		d.toSigner("to")
		d.deadline(m.Close)
	case "pamm/Claim", "pamm/ClaimAmount":
		if !m.Resolved || len(d.tags) != 0 {
			return false
		}
		if d.method == "ClaimAmount" {
			d.number("amount", "Raw winning shares to redeem", 1, maxInput)
		} else {
			d.summary.WriteString("- Redeem the entire wallet balance of winning shares.\n")
		}
		d.recipient("to")
	case "router/ClaimProceeds":
		if !boot || len(d.tags) != 0 {
			return false
		}
		d.toSigner("to")
	case "router/DepositToVaultWithDeadline", "router/WithdrawFromVaultWithDeadline":
		deposit := d.method == "DepositToVaultWithDeadline"
		if !boot || (deposit && !open) || len(d.tags) != 1 {
			return false
		}
		d.bind("isYes", d.tags[0])
		if deposit {
			d.storageLimit = 5000000
			d.number("shareAmount", "Raw shares to deposit (resets cooldown)", 1, maxInput)
			d.toSigner("receiver")
			d.deadline(m.Close)
		} else {
			d.number("vaultShares", "Maximum raw shares to withdraw", 1, maxInput)
			d.toSigner("to")
			d.deadline(maxInput)
		}
	default:
		return pkg == "orderbook" && m.Collateral == "ugnot" && d.pool(open)
	}
	return true
}

func (d *walletDraft) pool(open bool) bool {
	if len(d.tags) == 0 {
		return false
	}
	switch d.method {
	case "CreateBidPool", "DepositShares":
		if !open || len(d.tags) != 1 {
			return false
		}
		d.storageLimit = 10000000
		if d.method == "CreateBidPool" {
			d.send = d.number("collateralIn", "Bid collateral in ugnot", 1, maxInput)
			d.bind("buyYes", d.tags[0])
		} else {
			d.bind("isYes", d.tags[0])
			d.number("sharesIn", "Raw shares to offer", 1, maxInput)
		}
		d.number("priceBps", "Price in bps (1–9999)", 1, 9999)
	default:
		if len(d.tags) != 2 {
			return false
		}
		price, err := strconv.ParseInt(d.tags[1], 10, 64)
		if err != nil || price < 1 || price > 9999 || decimal(price) != d.tags[1] {
			return false
		}
		d.bind("isYes", d.tags[0])
		switch d.method {
		case "MigrateAskPosition", "MigrateBidPosition":
			if !open {
				return false
			}
			d.storageLimit = 10000000
			d.bind("oldPriceBps", d.tags[1])
			if d.number("newPriceBps", "New price in bps (1–9999)", 1, 9999) == price {
				d.problem = "Choose a different price level."
			}
			if d.method == "MigrateAskPosition" {
				d.number("sharesToMigrate", "Raw shares to reprice (0 for all)", 0, maxInput)
			} else {
				d.number("collateralToMigrate", "Ugnot to reprice (0 for all)", 0, maxInput)
			}
		case "WithdrawFromPool", "WithdrawFromBidPool", "ClaimProceeds", "ClaimBidShares", "ExitDepletedAskPool", "ExitDepletedBidPool":
			d.bind("priceBps", d.tags[1])
			if d.method == "WithdrawFromPool" {
				d.number("sharesToWithdraw", "Raw shares to withdraw (0 for all)", 0, maxInput)
			} else if d.method == "WithdrawFromBidPool" {
				d.number("collateralToWithdraw", "Ugnot to withdraw (0 for all)", 0, maxInput)
			}
		default:
			return false
		}
	}
	d.toSigner("to")
	return true
}
