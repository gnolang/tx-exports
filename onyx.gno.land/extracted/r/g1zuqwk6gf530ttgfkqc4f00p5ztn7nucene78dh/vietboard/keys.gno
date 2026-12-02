package vietboard

// Well-known series keys used by the dashboard insights. The full list
// lives on-chain (see Keys); these are just the ones Render reasons about.
const (
	KeySJCBarBuy    = "gold.sjc.bar.buy"
	KeySJCBarSell   = "gold.sjc.bar.sell"
	KeySJCRingSell  = "gold.sjc.ring.sell"
	KeyWorldGoldUsd = "gold.world.usd"
	KeyWorldGoldVnd = "gold.world.vnd"
	KeyVcbUsdSell   = "fx.vcb.usd.sell"
	KeyBidvUsdSell  = "fx.bidv.usd.sell"
	KeyTcbUsdSell   = "fx.tcb.usd.sell"
	KeyRon95        = "fuel.ron95v"
	KeyVcb12m       = "rates.vcb.vnd.12m"
	KeyBidv12m      = "rates.bidv.vnd.12m"
)

const realmPath = "/r/g1zuqwk6gf530ttgfkqc4f00p5ztn7nucene78dh/vietboard"
const callsPath = "/r/g1zuqwk6gf530ttgfkqc4f00p5ztn7nucene78dh/vbcalls"

var categoryTitle = map[string]string{
	"gold":  "Gold · Vàng",
	"fx":    "Exchange rates · Tỷ giá",
	"fuel":  "Fuel · Xăng dầu",
	"rates": "Deposit rates · Lãi suất tiết kiệm",
}

var categoryIcon = map[string]string{
	"gold":  "🪙",
	"fx":    "💱",
	"fuel":  "⛽",
	"rates": "🏦",
}

var unitNote = map[string]string{
	"gold":  "_Domestic prices in ₫ per lượng (37.5 g); world spot in USD per troy ounce._\n\n",
	"fx":    "_₫ per one unit of foreign currency._\n\n",
	"fuel":  "_Retail price, zone 1, VAT included, ₫ per liter._\n\n",
	"rates": "_Savings rates for individuals, VND, % per year. Changes in percentage points (pp)._\n\n",
}
