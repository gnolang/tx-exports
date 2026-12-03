package streampay

import (
	"gno.land/p/nt/ufmt/v0"
)

// RenderBannerSVG generates a crisp dark-mode protocol telemetry banner SVG
// embedded directly in gnoweb Markdown pages.
func RenderBannerSVG(activeCount, completedCount, canceledCount int, totalLocked, totalStreamed int64) string {
	svg := ufmt.Sprintf(
		`<svg xmlns="http://www.w3.org/2000/svg" width="840" height="148" viewBox="0 0 840 148">`+
			`<defs>`+
			`<linearGradient id="bg" x1="0" y1="0" x2="1" y2="1"><stop offset="0%%" stop-color="#0b1220"/><stop offset="100%%" stop-color="#111c33"/></linearGradient>`+
			`<linearGradient id="accent" x1="0" y1="0" x2="1" y2="0"><stop offset="0%%" stop-color="#38bdf8"/><stop offset="100%%" stop-color="#34d399"/></linearGradient>`+
			`</defs>`+
			`<rect width="840" height="148" rx="14" fill="url(#bg)" stroke="#1e293b" stroke-width="1.5"/>`+
			`<rect x="0" y="0" width="840" height="4" rx="2" fill="url(#accent)"/>`+
			`<text x="28" y="42" font-family="ui-sans-serif,system-ui,sans-serif" font-size="22" font-weight="700" fill="#f8fafc">StreamPay Protocol</text>`+
			`<text x="28" y="64" font-family="ui-sans-serif,system-ui,sans-serif" font-size="13" fill="#94a3b8">Continuous Payroll, Cliff Vesting &amp; Multi-Party Split Streaming on Gno.land (onyx-1)</text>`+
			`<rect x="28" y="84" width="184" height="46" rx="8" fill="#0f172a" stroke="#1e293b"/>`+
			`<text x="42" y="102" font-family="ui-sans-serif,system-ui,sans-serif" font-size="11" fill="#64748b">TOTAL LOCKED</text>`+
			`<text x="42" y="121" font-family="ui-monospace,monospace" font-size="15" font-weight="700" fill="#38bdf8">%s</text>`+
			`<rect x="226" y="84" width="184" height="46" rx="8" fill="#0f172a" stroke="#1e293b"/>`+
			`<text x="240" y="102" font-family="ui-sans-serif,system-ui,sans-serif" font-size="11" fill="#64748b">TOTAL STREAMED</text>`+
			`<text x="240" y="121" font-family="ui-monospace,monospace" font-size="15" font-weight="700" fill="#34d399">%s</text>`+
			`<rect x="424" y="84" width="124" height="46" rx="8" fill="#0f172a" stroke="#1e293b"/>`+
			`<text x="438" y="102" font-family="ui-sans-serif,system-ui,sans-serif" font-size="11" fill="#64748b">ACTIVE</text>`+
			`<text x="438" y="121" font-family="ui-monospace,monospace" font-size="15" font-weight="700" fill="#f8fafc">%d</text>`+
			`<rect x="562" y="84" width="124" height="46" rx="8" fill="#0f172a" stroke="#1e293b"/>`+
			`<text x="576" y="102" font-family="ui-sans-serif,system-ui,sans-serif" font-size="11" fill="#64748b">COMPLETED</text>`+
			`<text x="576" y="121" font-family="ui-monospace,monospace" font-size="15" font-weight="700" fill="#a78bfa">%d</text>`+
			`<rect x="700" y="84" width="112" height="46" rx="8" fill="#0f172a" stroke="#1e293b"/>`+
			`<text x="714" y="102" font-family="ui-sans-serif,system-ui,sans-serif" font-size="11" fill="#64748b">CANCELED</text>`+
			`<text x="714" y="121" font-family="ui-monospace,monospace" font-size="15" font-weight="700" fill="#fb7185">%d</text>`+
			`</svg>`,
		FormatGNOT(totalLocked),
		FormatGNOT(totalStreamed),
		activeCount,
		completedCount,
		canceledCount,
	)
	return EncodeSVGDataURI("StreamPay Telemetry Banner", svg)
}

// RenderStreamTimelineSVG renders an individual stream's vested/withdrawn/cliff
// timeline bar as a clean inline SVG for gnoweb detail pages.
func RenderStreamTimelineSVG(vested, withdrawn, total, startUnix, cliffUnix, endUnix int64, status string) string {
	const barW int64 = 760
	vestedW := MulDivFloor(barW, vested, maxInt64(total, 1))
	withdrawnW := MulDivFloor(barW, withdrawn, maxInt64(total, 1))
	if vestedW > barW {
		vestedW = barW
	}
	if withdrawnW > vestedW {
		withdrawnW = vestedW
	}

	cliffMarker := ""
	if cliffUnix > startUnix && cliffUnix < endUnix {
		cliffX := 24 + MulDivFloor(barW, cliffUnix-startUnix, endUnix-startUnix)
		cliffMarker = ufmt.Sprintf(
			`<line x1="%d" y1="42" x2="%d" y2="74" stroke="#f59e0b" stroke-width="2" stroke-dasharray="4 2"/>`+
				`<text x="%d" y="36" font-family="ui-sans-serif,system-ui,sans-serif" font-size="10" fill="#f59e0b" text-anchor="middle">CLIFF</text>`,
			cliffX, cliffX, cliffX,
		)
	}

	pct := ProgressPercent(vested, total)
	svg := ufmt.Sprintf(
		`<svg xmlns="http://www.w3.org/2000/svg" width="808" height="106" viewBox="0 0 808 106">`+
			`<rect width="808" height="106" rx="12" fill="#0f172a" stroke="#1e293b" stroke-width="1.5"/>`+
			`<text x="24" y="28" font-family="ui-sans-serif,system-ui,sans-serif" font-size="12" font-weight="600" fill="#e2e8f0">Vesting Progress: %d%% (%s)  |  Vested: %s  |  Withdrawn: %s  |  Total: %s</text>`+
			`<rect x="24" y="48" width="%d" height="20" rx="10" fill="#1e293b"/>`+
			`<rect x="24" y="48" width="%d" height="20" rx="10" fill="#38bdf8" opacity="0.55"/>`+
			`<rect x="24" y="48" width="%d" height="20" rx="10" fill="#34d399"/>`+
			`%s`+
			`<text x="24" y="90" font-family="ui-sans-serif,system-ui,sans-serif" font-size="11" fill="#34d399">■ Withdrawn</text>`+
			`<text x="120" y="90" font-family="ui-sans-serif,system-ui,sans-serif" font-size="11" fill="#38bdf8">■ Claimable Now</text>`+
			`<text x="245" y="90" font-family="ui-sans-serif,system-ui,sans-serif" font-size="11" fill="#64748b">■ Streaming Remaining</text>`+
			`</svg>`,
		pct, status, FormatGNOT(vested), FormatGNOT(withdrawn), FormatGNOT(total),
		barW, vestedW, withdrawnW, cliffMarker,
	)
	return EncodeSVGDataURI("Stream Timeline", svg)
}

func maxInt64(a, b int64) int64 {
	if a > b {
		return a
	}
	return b
}
