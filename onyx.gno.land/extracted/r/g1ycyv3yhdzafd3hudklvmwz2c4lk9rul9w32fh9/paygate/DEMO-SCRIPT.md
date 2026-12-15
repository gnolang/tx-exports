# DEMO-SCRIPT.md — video demo Paygate (±2 menit)

Prasyarat: realm sudah live di Onyx (lihat DEPLOY.md), katalog masih
kosong atau baru berisi layanan demo. Rekam layar terminal + browser.
Semua perintah persis ada di DEPLOY.md langkah 6 — script ini urutan
cerita + narasinya. Bahasa narasi: Inggris sederhana (juri lomba).

## 0:00–0:20 — Masalah + ide (browser: halaman Render realm)

Tampilkan halaman realm (katalog kosong/stats).

> "APIs and AI agents need to charge per call, but billing usually means
> accounts, API keys, and a payment backend. Paygate puts the whole
> billing loop in one Gno realm: list a service, prepay credits, pay
> per call, refund what's unused."

## 0:20–0:45 — Provider daftar layanan (terminal)

Jalankan `RegisterService "Weather API" "Forecast per call" 100`.
Tunjuk output `(1 int64)` = service ID 1. Refresh halaman realm:
layanan muncul di katalog, 100 ugnot/call.

> "A provider lists a service with a price per call — here, a weather
> API at 100 ugnot per call. It shows up in the public catalog anyone
> can read, no wallet needed."

## 0:45–1:10 — Pembeli beli kredit (terminal)

Jalankan `BuyCredits 1 10` dengan `-send 1000ugnot`. Tunjuk output
`(10 int64)`. (Opsional, 5 detik: tunjukkan percobaan bayar kurang
yang ditolak — `-send 900ugnot` → abort "send exactly 1000ugnot".)

> "A buyer prepays ten call credits. The realm checks the exact amount
> attached to the transaction — underpay, overpay, or pay through an
> intermediary realm, and it aborts. The coins sit in escrow."

## 1:10–1:35 — Panggilan berbayar + receipt (terminal → browser)

Jalankan `CallService 1 "demo-call-1"` → receipt ID 1. Buka
`receipts` di browser: receipt tercatat (buyer, price, height, note).
Refresh katalog: Paid calls = 1, escrow = 1000 ugnot.

> "Each call spends one credit, pays the provider, and leaves an
> on-chain receipt the provider can match to the off-chain request."

## 1:35–1:55 — Refund + withdraw (terminal)

`RefundCredits 1 2` (200 ugnot kembali ke pembeli), lalu
`Withdraw 100` (provider menarik hasil 1 panggilan). Tunjuk
`EscrowHeld()` = 700 — sisa 7 kredit yang masih bisa dipakai/refund.

> "Unused credits are refundable any time — buyer money is never
> trapped. The provider withdraws earnings whenever they like. The
> escrow always equals unused credits plus unwithdrawn earnings."

## 1:55–2:00 — Penutup (browser: katalog)

> "One realm, no backend: Paygate is pay-per-call billing for APIs and
> agents, native to Gno.land."

## Checklist rekam

- [ ] Terminal font besar, perintah sudah disiapkan (paste, jangan ketik live)
- [ ] `<ADDR>`/`<KEY>` sudah diganti nilai asli di perintah
- [ ] Browser tab: halaman realm + tab receipts siap refresh
- [ ] Jangan tampilkan mnemonic/password di layar
- [ ] Kalau pakai key kedua sebagai pembeli, labeli terminalnya
      "provider" / "buyer" biar juri tidak bingung
