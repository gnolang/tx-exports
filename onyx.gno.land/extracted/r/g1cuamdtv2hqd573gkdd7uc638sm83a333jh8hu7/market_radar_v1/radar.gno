package market_radar_v1

import (
 "strconv"
 "strings"
 "time"
)

type Rule struct {
 Owner address
 Reporter address
 Market string
 Version int64
 PriceMinutes int64
 VolumeMinutes int64
 PriceBPS int64
 VolumeMilli int64
 MinimumVolume int64
 Mode string
 Enabled bool
}

var rules []Rule
var receipts []string
var lastWindow = make(map[int64]int64)

func validate(r Rule) {
 if len(r.Market) < 3 || len(r.Market) > 180 || strings.Contains(r.Market, "|") || strings.Contains(r.Market, "\n") { panic("invalid market") }
 if r.Reporter == address("") { panic("reporter required") }
 if r.PriceMinutes < 1 || r.PriceMinutes > 60 || r.VolumeMinutes < 1 || r.VolumeMinutes > 60 { panic("invalid timeframe") }
 if r.PriceBPS < 10 || r.PriceBPS > 100000 || r.VolumeMilli < 1100 || r.VolumeMilli > 100000 { panic("invalid threshold") }
 if r.MinimumVolume < 0 || r.MinimumVolume > 10000000000 { panic("invalid volume floor") }
 if r.Mode != "both" && r.Mode != "either" && r.Mode != "price" && r.Mode != "volume" { panic("invalid mode") }
}

func CreateRule(cur realm, market string, reporter address, priceMinutes, volumeMinutes, priceBPS, volumeMilli, minimumVolume int64, mode string) int64 {
 r := Rule{cur.Previous().Address(), reporter, market, 1, priceMinutes, volumeMinutes, priceBPS, volumeMilli, minimumVolume, mode, true}
 validate(r)
 if len(rules) >= 10000 { panic("rule capacity reached") }
 rules = append(rules, r)
 return int64(len(rules)-1)
}

func UpdateRule(cur realm, id int64, reporter address, priceMinutes, volumeMinutes, priceBPS, volumeMilli, minimumVolume int64, mode string, enabled bool) {
 r := getRule(id)
 if cur.Previous().Address() != r.Owner { panic("owner required") }
 r.Reporter = reporter
 r.PriceMinutes = priceMinutes
 r.VolumeMinutes = volumeMinutes
 r.PriceBPS = priceBPS
 r.VolumeMilli = volumeMilli
 r.MinimumVolume = minimumVolume
 r.Mode = mode
 r.Enabled = enabled
 r.Version++
 validate(r)
 rules[id] = r
}

func getRule(id int64) Rule {
 if id < 0 || id >= int64(len(rules)) { panic("unknown rule") }
 return rules[id]
}

func medianCSV(csv string) int64 {
 parts := strings.Split(csv, ",")
 if len(parts) != 20 { panic("20 baseline windows required") }
 values := make([]int64, 20)
 for i, part := range parts {
  v, err := strconv.ParseInt(part, 10, 64)
  if err != nil || v < 0 || v > 10000000000 { panic("invalid baseline") }
  values[i] = v
 }
 for i := 1; i < 20; i++ {
  for j := i; j > 0 && values[j] < values[j-1]; j-- { values[j], values[j-1] = values[j-1], values[j] }
 }
 return values[9] + values[10]
}

func evaluate(r Rule, before, after, volume int64, baseline string) bool {
 if before <= 0 || after <= 0 || before > 10000000000 || after > 10000000000 || volume < 0 || volume > 10000000000 { panic("metric out of range") }
 medianTwice := medianCSV(baseline)
 priceOK := (after-before)*10000 >= before*r.PriceBPS
 volumeOK := medianTwice > 0 && volume*2000 >= medianTwice*r.VolumeMilli
 if volume < r.MinimumVolume { return false }
 if r.Mode == "price" { return priceOK }
 if r.Mode == "volume" { return volumeOK }
 if r.Mode == "either" { return priceOK || volumeOK }
 return priceOK && volumeOK
}

// Reports are trusted observations. The realm verifies attribution and arithmetic,
// not the truth or completeness of the external market data.
func SubmitReport(cur realm, id, version, observedAt, priceStart, volumeStart, before, after, volume int64, baseline, evidence string) int64 {
 r := getRule(id)
 if cur.Previous().Address() != r.Reporter { panic("reporter required") }
 if !r.Enabled || r.Version != version { panic("inactive rule version") }
 now := time.Now().Unix()
 if observedAt > now+5 || observedAt < now-120 { panic("stale or future report") }
 if priceStart != observedAt-r.PriceMinutes*60 || volumeStart != observedAt-r.VolumeMinutes*60 { panic("timeframe mismatch") }
 if observedAt <= lastWindow[id] { panic("duplicate or old window") }
 if len(evidence) < 8 || len(evidence) > 300 || strings.Contains(evidence,"|") || strings.Contains(evidence,"\n") { panic("invalid evidence reference") }
 if !evaluate(r,before,after,volume,baseline) { panic("conditions not met") }
 if len(receipts) >= 100000 { panic("receipt capacity reached") }
 record := strconv.FormatInt(id,10)+"|"+strconv.FormatInt(version,10)+"|"+r.Owner.String()+"|"+r.Reporter.String()+"|"+r.Market+"|"+r.Mode+"|"+strconv.FormatInt(r.PriceBPS,10)+"|"+strconv.FormatInt(r.VolumeMilli,10)+"|"+strconv.FormatInt(r.MinimumVolume,10)+"|"+strconv.FormatInt(observedAt,10)+"|"+strconv.FormatInt(priceStart,10)+"|"+strconv.FormatInt(volumeStart,10)+"|"+strconv.FormatInt(before,10)+"|"+strconv.FormatInt(after,10)+"|"+strconv.FormatInt(volume,10)+"|"+baseline+"|"+evidence+"|"+strconv.FormatInt(now,10)
 receipts = append(receipts,record)
 lastWindow[id] = observedAt
 return int64(len(receipts)-1)
}

func RuleInfo(id int64) string {
 r := getRule(id)
 return r.Owner.String()+"|"+r.Reporter.String()+"|"+r.Market+"|"+strconv.FormatInt(r.Version,10)+"|"+strconv.FormatBool(r.Enabled)
}
func Receipt(id int64) string {
 if id < 0 || id >= int64(len(receipts)) { panic("unknown receipt") }
 return receipts[id]
}
func ReceiptCount() int { return len(receipts) }
func RuleCount() int { return len(rules) }
func Render(path string) string {
 offset := 0
 if path != "" { n, err := strconv.Atoi(path); if err != nil || n < 0 { return "Invalid page offset" }; offset = n }
 out := "# Market Radar\n\nPublic rules: "+strconv.Itoa(len(rules))+" · Accepted reports: "+strconv.Itoa(len(receipts))+"\n\nReporter observations are trusted. On-chain records verify attribution and rule arithmetic, not market truth.\n\n"
 for i := offset; i < len(receipts) && i < offset+20; i++ { out += "### Receipt "+strconv.Itoa(i)+"\n\n```text\n"+receipts[i]+"\n```\n\n" }
 return out
}
