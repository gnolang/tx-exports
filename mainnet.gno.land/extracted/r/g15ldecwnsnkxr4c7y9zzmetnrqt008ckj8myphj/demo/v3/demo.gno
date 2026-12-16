// Package demo is a contract that uses the Tekel oracle the way a lending or
// trading contract would: it acts on a price only when the oracle says the
// sources are fresh and agree, and it records why it refused otherwise.
package demo

import (
	"chain"
	"strconv"
	"strings"
	"time"

	"gno.land/r/g15ldecwnsnkxr4c7y9zzmetnrqt008ckj8myphj/oracle/v2"
)

// MinConfidence is the lowest oracle confidence this contract accepts.
const MinConfidence = 80

const keep = 20 // decisions kept for the page

type decision struct {
	at         int64
	asset      string
	price      int64
	confidence int
	accepted   bool
	reason     string
}

var history []decision // newest last

// Use asks the oracle for asset and decides whether the price is safe to act
// on. It records the decision and emits PriceAccepted or PriceRefused.
func Use(cur realm, asset string) bool {
	if !cur.IsCurrent() {
		panic("demo: spoofed realm")
	}
	r := oracle.Check(asset)
	d := decision{at: time.Now().Unix(), asset: asset, price: r.Price, confidence: r.Confidence, accepted: true}
	switch {
	case !r.OK:
		d.accepted, d.reason = false, r.Reason
	case r.Confidence < MinConfidence:
		d.accepted, d.reason = false, "confidence "+strconv.Itoa(r.Confidence)+"% below "+strconv.Itoa(MinConfidence)+"%"
	}
	history = append(history, d)
	if len(history) > keep {
		history = history[len(history)-keep:]
	}
	event := "PriceAccepted"
	if !d.accepted {
		event = "PriceRefused"
	}
	chain.Emit(event, "asset", asset, "price", strconv.FormatInt(r.Price, 10),
		"confidence", strconv.Itoa(r.Confidence), "reason", d.reason)
	return d.accepted
}

// Render shows the latest decisions, newest first.
func Render(_ string) string {
	var b strings.Builder
	b.WriteString("# Tekel Oracle: demo consumer\n\n")
	b.WriteString("This contract acts on a price only when the [oracle](/r/g15ldecwnsnkxr4c7y9zzmetnrqt008ckj8myphj/oracle/v2) ")
	b.WriteString("says it is OK and its confidence is at least " + strconv.Itoa(MinConfidence) + "%. ")
	b.WriteString("Call `Use(\"BTC/USD\")` to try it.\n\n")
	if len(history) == 0 {
		b.WriteString("_No decisions yet._\n")
		return b.String()
	}
	b.WriteString("| Time (UTC) | Asset | Price | Confidence | Decision |\n|---|---|---:|---:|---|\n")
	for i := len(history) - 1; i >= 0; i-- {
		d := history[i]
		verdict := "✅ accepted"
		if !d.accepted {
			verdict = "⛔ refused: " + d.reason
		}
		b.WriteString("| " + time.Unix(d.at, 0).UTC().Format("2006-01-02 15:04:05") + " | " + d.asset + " | " +
			oracle.FormatPrice(d.price) + " | " + strconv.Itoa(d.confidence) + "% | " + verdict + " |\n")
	}
	return b.String()
}
