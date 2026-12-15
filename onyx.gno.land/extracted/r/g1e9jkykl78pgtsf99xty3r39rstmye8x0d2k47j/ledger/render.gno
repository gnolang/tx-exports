package ledger

import (
	"chain/runtime"
	"net/url"
	"strings"

	"gno.land/p/g1e9jkykl78pgtsf99xty3r39rstmye8x0d2k47j/ringstat"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/mdalert/v0"
	"gno.land/p/nt/mux/v0"
	"gno.land/p/nt/ufmt/v0"
)

const (
	homeDeviceLimit   = 25
	detailSparkPoints = 48
	homeSparkPoints   = 24
	detailTableLimit  = 20
)

var router *mux.Router

func initRouter() {
	router = mux.NewRouter()
	router.HandleFunc("", renderHome)
	router.HandleFunc("device/{id}", renderDevice)
	router.HandleFunc("owner/{addr}", renderOwner)
	router.HandleFunc("how", renderHow)
	router.NotFoundHandler = renderNotFound
}

// Render serves human-friendly gnoweb Markdown dashboards for:
//   - ""              landing page & recently active devices
//   - "device/<id>"   device detail page with stats, sparkline, readings & anomalies
//   - "owner/<addr>"  portfolio of devices owned by an address
//   - "how"           step-by-step guide to connecting an ESP32/gateway device
func Render(path string) string {
	if router == nil {
		initRouter()
	}
	cleanPath, rawQuery, hasQuery := strings.Cut(path, "?")
	cleanPath = strings.Trim(cleanPath, "/")
	if hasQuery {
		cleanPath = cleanPath + "?" + rawQuery
	}
	return router.Render(cleanPath)
}

func realmBasePath() string {
	if realmPkgPath != "" {
		if p := strings.TrimPrefix(realmPkgPath, runtime.ChainDomain()); strings.HasPrefix(p, "/") {
			return p
		}
	}
	return "/r/g1e9jkykl78pgtsf99xty3r39rstmye8x0d2k47j/ledger"
}

func subPathURL(sub string) string {
	if sub == "" {
		return realmBasePath()
	}
	return realmBasePath() + ":" + sub
}

func txHelpURL(fn string, kv ...string) string {
	base := realmBasePath() + "$help&func=" + url.QueryEscape(fn)
	if len(kv) == 0 {
		return base
	}
	vals := url.Values{}
	for i := 0; i+1 < len(kv); i += 2 {
		vals.Add(kv[i], kv[i+1])
	}
	return base + "&" + vals.Encode()
}

func formatCellValue(milli int64, unit string) string {
	return ringstat.FormatMilli(milli) + " " + sanitize.TableCell(unit)
}

func formatInlineValue(milli int64, unit string) string {
	return ringstat.FormatMilli(milli) + " " + sanitize.InlineText(unit)
}

func statusBadge(status string) string {
	switch status {
	case StatusOK:
		return "OK"
	case StatusAlert:
		return "**ALERT**"
	case StatusInactive:
		return "INACTIVE"
	default:
		return "IDLE"
	}
}

func renderHome(res *mux.ResponseWriter, _ *mux.Request) {
	var b strings.Builder

	b.WriteString("# DeviceLedger\n\n")
	b.WriteString("Tamper-evident on-chain notary and live telemetry dashboard for IoT sensor devices (ESP32 / STM32 class). ")
	b.WriteString("Every reading is a signed Gno transaction anchored with its hardware SHA-256 payload digest.\n\n")

	b.WriteString(ufmt.Sprintf(
		"[Dashboard](%s) · [How to Connect a Device](%s) · [Register Device](%s)\n\n",
		subPathURL(""),
		subPathURL("how"),
		txHelpURL("RegisterDevice"),
	))

	activeDevices := 0
	alertDevices := 0
	devicesByID.Iterate("", "", func(_ string, val any) bool {
		d := val.(*Device)
		if d.active {
			activeDevices++
		}
		if d.status() == StatusAlert {
			alertDevices++
		}
		return false
	})

	b.WriteString("## Network Telemetry\n\n")
	b.WriteString("| Registered Devices | Active Devices | Notarized Readings | Threshold Anomalies | Active Alerts |\n")
	b.WriteString("| ---: | ---: | ---: | ---: | ---: |\n")
	b.WriteString(ufmt.Sprintf(
		"| %d | %d | %d | %d | %d |\n\n",
		devicesByID.Size(),
		activeDevices,
		totalReadings,
		totalAnomalies,
		alertDevices,
	))

	if alertDevices > 0 {
		b.WriteString(mdalert.Warningf(
			"Active Threshold Alerts",
			"%d device(s) currently report a latest reading outside configured threshold bounds.",
			alertDevices,
		))
		b.WriteString("\n")
	}

	b.WriteString("## Recently Active Devices\n\n")
	if devicesByID.Size() == 0 {
		b.WriteString(mdalert.Info(
			"No Devices Registered Yet",
			"Register your first IoT sensor via [RegisterDevice]("+txHelpURL("RegisterDevice")+") or read the [How to Connect]("+subPathURL("how")+") guide.",
		))
		b.WriteString("\n")
		res.Write(b.String())
		return
	}

	b.WriteString("| Device | Location | Latest | Status | Trend (24) | Owner |\n")
	b.WriteString("| --- | --- | ---: | :---: | --- | --- |\n")

	shown := 0
	recentActivity.ReverseIterate("", "", func(_ string, val any) bool {
		if shown >= homeDeviceLimit {
			return true
		}
		id := val.(string)
		raw := devicesByID.Get(id)
		if raw == nil {
			return false
		}
		d := raw.(*Device)
		shown++

		loc := "—"
		if d.location != "" {
			loc = sanitize.TableCell(d.location)
		}

		latestStr := "—"
		sparkStr := "—"
		if latest, ok := d.readings.Latest(); ok {
			latestStr = formatCellValue(latest.Value, d.unit)
			sparkStr = sanitize.InlineCode(d.readings.Sparkline(homeSparkPoints))
		}

		deviceLink := ufmt.Sprintf("[%s](%s)", sanitize.TableCell(d.name), subPathURL("device/"+d.id))
		ownerLink := ufmt.Sprintf("[%s](%s)", shortAddr(d.owner), subPathURL("owner/"+d.owner.String()))

		b.WriteString(ufmt.Sprintf(
			"| %s (%s) | %s | %s | %s | %s | %s |\n",
			deviceLink,
			sanitize.InlineCode(d.id),
			loc,
			latestStr,
			statusBadge(d.status()),
			sparkStr,
			ownerLink,
		))
		return false
	})

	b.WriteString("\n---\n\n")
	b.WriteString(ufmt.Sprintf(
		"Need to wire up an ESP32 or test with simulated telemetry? See [How to Connect](%s).\n",
		subPathURL("how"),
	))

	res.Write(b.String())
}

func renderDevice(res *mux.ResponseWriter, req *mux.Request) {
	id := strings.TrimSpace(req.GetVar("id"))
	raw := devicesByID.Get(id)
	if raw == nil {
		var b strings.Builder
		b.WriteString("# Device Not Found\n\n")
		b.WriteString("No device registered with ID " + sanitize.InlineCode(id) + ".\n\n")
		b.WriteString(ufmt.Sprintf("[← Back to Dashboard](%s)\n", subPathURL("")))
		res.Write(b.String())
		return
	}

	d := raw.(*Device)
	status := d.status()
	var b strings.Builder

	b.WriteString(ufmt.Sprintf(
		"[← Dashboard](%s) · [Owner Devices](%s) · [How to Connect](%s)\n\n",
		subPathURL(""),
		subPathURL("owner/"+d.owner.String()),
		subPathURL("how"),
	))

	b.WriteString("# " + sanitize.InlineText(d.name) + "\n\n")
	b.WriteString(ufmt.Sprintf(
		"**ID:** %s · **Status:** %s · **Unit:** %s",
		sanitize.InlineCode(d.id),
		statusBadge(status),
		sanitize.InlineCode(d.unit),
	))
	if d.location != "" {
		b.WriteString(" · **Location:** " + sanitize.InlineText(d.location))
	}
	b.WriteString("\n\n")

	if status == StatusAlert {
		latest, _ := d.readings.Latest()
		b.WriteString(mdalert.Warningf(
			"Threshold Breach",
			"Latest reading %s is outside normal range [%s, %s].",
			formatInlineValue(latest.Value, d.unit),
			formatInlineValue(d.minMilli, d.unit),
			formatInlineValue(d.maxMilli, d.unit),
		))
		b.WriteString("\n")
	} else if status == StatusInactive {
		b.WriteString(mdalert.Caution(
			"Device Deactivated",
			"Submissions are closed for this sensor. Historical notarized readings remain immutable on-chain.",
		))
		b.WriteString("\n")
	}

	reporterStr := "_Not set (owner submits directly)_"
	if d.reporter != "" {
		reporterStr = sanitize.InlineCode(d.reporter.String())
	}

	b.WriteString("## Device Metadata\n\n")
	b.WriteString("| Field | Value |\n")
	b.WriteString("| --- | --- |\n")
	b.WriteString(ufmt.Sprintf("| Owner | [%s](%s) |\n", sanitize.InlineCode(d.owner.String()), subPathURL("owner/"+d.owner.String())))
	b.WriteString(ufmt.Sprintf("| Reporter | %s |\n", reporterStr))
	b.WriteString(ufmt.Sprintf(
		"| Thresholds | %s .. %s (%d .. %d milli) |\n",
		formatCellValue(d.minMilli, d.unit),
		formatCellValue(d.maxMilli, d.unit),
		d.minMilli,
		d.maxMilli,
	))
	b.WriteString(ufmt.Sprintf("| Ring Buffer | %d / %d samples (total notarized: %d) |\n", d.readings.Count(), d.readings.Cap(), d.readings.TotalCount()))
	b.WriteString(ufmt.Sprintf("| Registered | %s (block #%d) |\n", formatUTC(d.createdAt), d.createdHeight))
	b.WriteString(ufmt.Sprintf("| Anomalies Logged | %d (total: %d) |\n\n", len(d.anomalies), d.totalAnomalies))

	b.WriteString(ufmt.Sprintf(
		"**Actions:** [Submit Reading](%s) · [Set Reporter](%s) · [Set Thresholds](%s) · [Rename](%s)\n\n",
		txHelpURL("Submit", "id", d.id),
		txHelpURL("SetReporter", "id", d.id),
		txHelpURL("SetThresholds", "id", d.id),
		txHelpURL("RenameDevice", "id", d.id),
	))

	b.WriteString("## Statistics & Trend (Last 48)\n\n")
	if latest, ok := d.readings.Latest(); ok {
		minV, _ := d.readings.Min()
		maxV, _ := d.readings.Max()
		meanV, _ := d.readings.Mean()
		ewmaV, _ := d.readings.EWMA()

		b.WriteString("Sparkline: " + sanitize.InlineCode(d.readings.Sparkline(detailSparkPoints)) + "\n\n")
		b.WriteString("| Latest | Min | Max | Mean | EWMA (α=0.25) |\n")
		b.WriteString("| ---: | ---: | ---: | ---: | ---: |\n")
		b.WriteString(ufmt.Sprintf(
			"| %s | %s | %s | %s | %s |\n\n",
			formatCellValue(latest.Value, d.unit),
			formatCellValue(minV, d.unit),
			formatCellValue(maxV, d.unit),
			formatCellValue(meanV, d.unit),
			formatCellValue(ewmaV, d.unit),
		))
	} else {
		b.WriteString("_No readings submitted yet._\n\n")
	}

	b.WriteString("## Recent Readings (Last 20)\n\n")
	if len(d.recent) == 0 {
		b.WriteString("_No readings recorded yet._\n\n")
	} else {
		b.WriteString("| Timestamp (UTC) | Block | Value | Status | Payload SHA-256 | Reporter |\n")
		b.WriteString("| --- | ---: | ---: | :---: | --- | --- |\n")
		shown := 0
		for i := len(d.recent) - 1; i >= 0 && shown < detailTableLimit; i-- {
			rec := d.recent[i]
			shown++
			rowStatus := StatusOK
			if rec.AnomalyKind != "" {
				rowStatus = "**" + rec.AnomalyKind + "**"
			}
			b.WriteString(ufmt.Sprintf(
				"| %s | #%d | %s | %s | %s | %s |\n",
				formatUTC(rec.Timestamp),
				rec.BlockHeight,
				formatCellValue(rec.ValueMilli, d.unit),
				rowStatus,
				sanitize.InlineCode(shortHash(rec.PayloadHash)),
				sanitize.InlineCode(shortAddr(rec.Reporter)),
			))
		}
		b.WriteString("\n")
	}

	b.WriteString("## Anomaly Log\n\n")
	if len(d.anomalies) == 0 {
		b.WriteString("_No anomalies detected._\n")
	} else {
		b.WriteString("| Timestamp (UTC) | Block | Value | Breach | Bounds | Payload SHA-256 |\n")
		b.WriteString("| --- | ---: | ---: | :---: | --- | --- |\n")
		shown := 0
		for i := len(d.anomalies) - 1; i >= 0 && shown < detailTableLimit; i-- {
			a := d.anomalies[i]
			shown++
			bounds := ringstat.FormatMilli(a.MinMilli) + " .. " + ringstat.FormatMilli(a.MaxMilli)
			b.WriteString(ufmt.Sprintf(
				"| %s | #%d | %s | **%s** | %s | %s |\n",
				formatUTC(a.Timestamp),
				a.BlockHeight,
				formatCellValue(a.ValueMilli, d.unit),
				a.Kind,
				bounds,
				sanitize.InlineCode(shortHash(a.PayloadHash)),
			))
		}
	}

	res.Write(b.String())
}

func renderOwner(res *mux.ResponseWriter, req *mux.Request) {
	rawAddr := strings.TrimSpace(req.GetVar("addr"))
	owner := address(rawAddr)

	var b strings.Builder
	b.WriteString(ufmt.Sprintf("[← Dashboard](%s) · [How to Connect](%s)\n\n", subPathURL(""), subPathURL("how")))

	if !owner.IsValid() {
		b.WriteString("# Invalid Owner Address\n\n")
		b.WriteString("Address " + sanitize.InlineCode(rawAddr) + " is not a valid Gno bech32 address.\n")
		res.Write(b.String())
		return
	}

	ids := OwnerDeviceIDs(owner)
	b.WriteString("# Owner Portfolio\n\n")
	b.WriteString("**Owner:** " + sanitize.InlineCode(owner.String()) + "\n\n")
	b.WriteString(ufmt.Sprintf("**Devices Registered:** %d / %d\n\n", len(ids), MaxDevicesPerOwner))

	if len(ids) == 0 {
		b.WriteString("_This address does not own any registered devices yet._\n")
		res.Write(b.String())
		return
	}

	b.WriteString("| Device | Location | Latest | Status | Trend (24) | Reporter |\n")
	b.WriteString("| --- | --- | ---: | :---: | --- | --- |\n")
	for _, id := range ids {
		raw := devicesByID.Get(id)
		if raw == nil {
			continue
		}
		d := raw.(*Device)
		loc := "—"
		if d.location != "" {
			loc = sanitize.TableCell(d.location)
		}
		latestStr := "—"
		sparkStr := "—"
		if latest, ok := d.readings.Latest(); ok {
			latestStr = formatCellValue(latest.Value, d.unit)
			sparkStr = sanitize.InlineCode(d.readings.Sparkline(homeSparkPoints))
		}
		repStr := "owner"
		if d.reporter != "" {
			repStr = shortAddr(d.reporter)
		}
		b.WriteString(ufmt.Sprintf(
			"| [%s](%s) (%s) | %s | %s | %s | %s | %s |\n",
			sanitize.TableCell(d.name),
			subPathURL("device/"+d.id),
			sanitize.InlineCode(d.id),
			loc,
			latestStr,
			statusBadge(d.status()),
			sparkStr,
			sanitize.InlineCode(repStr),
		))
	}

	res.Write(b.String())
}

func renderHow(res *mux.ResponseWriter, _ *mux.Request) {
	pkgPath := realmPkgPath
	if pkgPath == "" {
		pkgPath = "gno.land/r/g1e9jkykl78pgtsf99xty3r39rstmye8x0d2k47j/ledger"
	}

	var b strings.Builder
	b.WriteString(ufmt.Sprintf("[← Dashboard](%s) · [Register Device](%s)\n\n", subPathURL(""), txHelpURL("RegisterDevice")))
	b.WriteString("# How to Connect a Device\n\n")
	b.WriteString("DeviceLedger separates **device ownership** (cold key) from **telemetry reporting** (hot gateway key), so compromised edge hardware cannot reconfigure thresholds or hijack ownership.\n\n")

	b.WriteString("## 1. Register Your Device\n\n")
	b.WriteString("Register a sensor with milli-unit threshold bounds (for example, `18000` to `28000` = `18.000 °C .. 28.000 °C`):\n\n")
	b.WriteString("```bash\n")
	b.WriteString("gnokey maketx call \\\n")
	b.WriteString("  -pkgpath " + pkgPath + " \\\n")
	b.WriteString("  -func RegisterDevice \\\n")
	b.WriteString("  -args \"Lab Bench Temp\" \\\n")
	b.WriteString("  -args \"°C\" \\\n")
	b.WriteString("  -args \"Rack A1\" \\\n")
	b.WriteString("  -args 18000 \\\n")
	b.WriteString("  -args 28000 \\\n")
	b.WriteString("  -gas-fee 1000000ugnot -gas-wanted 2000000 \\\n")
	b.WriteString("  -broadcast -chainid dev -remote 127.0.0.1:26657 \\\n")
	b.WriteString("  <owner-key>\n")
	b.WriteString("```\n\n")

	b.WriteString("## 2. Authorize a Gateway Reporter (Optional)\n\n")
	b.WriteString("Delegate submission rights to a dedicated gateway key:\n\n")
	b.WriteString("```bash\n")
	b.WriteString("gnokey maketx call \\\n")
	b.WriteString("  -pkgpath " + pkgPath + " \\\n")
	b.WriteString("  -func SetReporter \\\n")
	b.WriteString("  -args \"dev-0000001\" \\\n")
	b.WriteString("  -args \"g1...gateway_address...\" \\\n")
	b.WriteString("  -gas-fee 1000000ugnot -gas-wanted 2000000 \\\n")
	b.WriteString("  -broadcast -chainid dev -remote 127.0.0.1:26657 \\\n")
	b.WriteString("  <owner-key>\n")
	b.WriteString("```\n\n")

	b.WriteString("## 3. Flash ESP32 Firmware or Run Simulator\n\n")
	b.WriteString("Flash `firmware/esp32_deviceledger/esp32_deviceledger.ino` to emit newline-delimited JSON with hardware SHA-256 `payload_hash`, or test immediately with the built-in simulator:\n\n")
	b.WriteString("```bash\n")
	b.WriteString("# Dry-run preview\n")
	b.WriteString("python3 gateway/gateway.py --simulate --device-id dev-0000001 --count 5 --dry-run\n\n")
	b.WriteString("# Live serial bridge\n")
	b.WriteString("python3 gateway/gateway.py --serial /dev/ttyUSB0 --pkgpath " + pkgPath + " --key <reporter-key>\n")
	b.WriteString("```\n\n")

	b.WriteString("## 4. Query Machine-Readable JSON\n\n")
	b.WriteString("```bash\n")
	b.WriteString("gnokey query vm/qeval -data '" + pkgPath + ".LatestJSON(\"dev-0000001\")' -remote 127.0.0.1:26657\n")
	b.WriteString("```\n")

	res.Write(b.String())
}

func renderNotFound(res *mux.ResponseWriter, req *mux.Request) {
	var b strings.Builder
	b.WriteString("# Page Not Found\n\n")
	b.WriteString("Unknown DeviceLedger route: " + sanitize.InlineCode(req.Path) + "\n\n")
	b.WriteString(ufmt.Sprintf("[← Back to Dashboard](%s) · [How to Connect](%s)\n", subPathURL(""), subPathURL("how")))
	res.Write(b.String())
}
