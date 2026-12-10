# Tavern Board — Gnome Tavern Hackathon (Konsep A)

Papan quest ber-escrow di Gno.land. Poster mengunci hadiah ugnot di
escrow saat membuat quest; hunter klaim, kirim bukti, poster merilis
hadiah. Poster bisa membatalkan quest yang belum diklaim (refund) atau
membuka sengketa atas quest yang sudah diklaim.

- **Status tahap 1 (3 Des 2026):** toolchain JALAN, realm inti + test
  LOLOS (`gno test` 9/9, `gno lint` bersih, `gno fmt` bersih,
  `gnodev local` me-render halaman realm).
- **Belum:** Render UI terpisah (rencana: halaman gnoweb bawaan realm
  dulu), deploy Onyx testnet, video demo, repo publik, submit BUIDL.

## Toolchain (terpasang di VM ini)

| Komponen | Lokasi | Versi |
|---|---|---|
| Go | `~/workspace/tools/go` | go1.27.4 (sudah ada sebelum tahap 1) |
| gno source | `~/workspace/tools/gno-src` | v1.8.1 (clone dangkal, 197 MB) |
| gno, gnokey, gnodev | `~/workspace/tools/gno-bin` | v1.8.1, build from-source (`make install`) |

Build `make install` selesai ±7,5 menit dengan `GOMAXPROCS=2`,
`GOFLAGS=-p=1`, tanpa OOM (RAM available sempat ±670 MB–1,3 GB).
Log: `../toolchain-build.log`.

> Catatan: binary resmi (`install.sh` default) TIDAK dipakai — GNOROOT
> hasil build CI rusak (temuan PASS-1). Build from-source adalah satu-
> satunya jalur yang diverifikasi di sini.

## File

- `tavernboard.gno` — realm inti (escrow, state machine, Render)
- `tavernboard_test.gno` — 9 test (buat, klaim, alur penuh + rilis,
  batal + refund, sengketa + resolusi dua arah, input buruk, Render)
- `gnomod.toml` — module `gno.land/r/demo/tavernboard`

## Cara uji (lokal)

`gno test`/`gno lint` untuk paket di luar tree gno-src mencoba
mengunduh `gno.land/p/...` dari chain (rpc.gno.land) — jaringan VM
ini gagal TLS ke sana. Karena itu pengujian lokal dijalankan dari
workspace examples gno-src, lewat symlink:

```bash
export PATH=$HOME/workspace/tools/gno-bin:$HOME/workspace/tools/go/bin:$PATH
# mirror (sekali saja, sudah dibuat):
#   mkdir -p ~/workspace/tools/gno-src/examples/gno.land/r/demo/tavernboard
#   ln -s <build>/tavernboard.gno <build>/tavernboard_test.gno <build>/gnomod.toml \
#     ~/workspace/tools/gno-src/examples/gno.land/r/demo/tavernboard/
cd ~/workspace/tools/gno-src/examples
gno test ./gno.land/r/demo/tavernboard/ -v   # 9/9 PASS
gno lint ./gno.land/r/demo/tavernboard/       # bersih
gno fmt -diff ./gno.land/r/demo/tavernboard/  # bersih
```

Smoke test `gnodev local` (3 Des, port 8899): node naik ±17 dtk,
`GET /r/demo/tavernboard` me-render judul + deskripsi realm. Log:
`/tmp/gnodev-smoke.log` (ephemeral; hasil dicatat di sini).

## Fungsi realm

| Fungsi | Siapa | Syarat |
|---|---|---|
| `CreateQuest(title, description)` + `-send <reward>ugnot` | siapa saja (EOA langsung) | reward 1–1.000.000.000.000 ugnot, judul 1–120, deskripsi 1–1000 karakter |
| `ClaimQuest(id)` | siapa saja kecuali poster | status Open |
| `SubmitProof(id, proof)` | hunter | status Claimed, bukti 1–1000 karakter |
| `ReleaseReward(id)` | poster | status Claimed + bukti sudah dikirim |
| `CancelQuest(id)` | poster | status Open → refund ke poster |
| `DisputeQuest(id)` | poster / hunter | status Claimed → reward tetap terkunci |
| `ResolveDispute(id, payHunter)` | poster | status Disputed → bayar hunter / refund poster |
| `GetQuest(id)`, `GetQuestInfo(id)`, `QuestCount()`, `Render(path)` | baca | — |

Keamanan: `CreateQuest` memakai pasangan `cur.Previous().IsUserCall()`
+ `unsafe.OriginSend()` (pola effective-gno.md — tanpa pasangan ini,
pembayaran bisa dipalsukan realm perantara / `maketx run`). Semua
pergerakan koin mengikuti checks-effects-interactions (status diubah
dulu, baru `banker` mengirim). Render men-sanitize teks pengguna
(`sanitize.InlineText`).

## Keterbatasan yang diketahui (tahap 1)

- **Sengketa diselesaikan poster sendiri** — belum ada arbiter netral.
  Ini sengaja untuk tahap 1; bila waktu memungkinkan sebelum 16 Des,
  tambahkan peran arbiter (alamat yang ditunjuk saat buat quest, atau
  voting sederhana). Juri mungkin mempertanyakannya; catat di README
  submisi sebagai "known limitation + rencana".
- Path deploy belum final: module lokal `gno.land/r/demo/tavernboard`
  akan menjadi `gno.land/r/<alamat-deployer>/tavernboard` saat deploy
  Onyx — ubah `gnomod.toml` + `pkgAddr` di test saat itu.
- Belum ada UI frontend terpisah; Render gnoweb bawaan adalah UI
  tahap 1. Bila sempat: halaman statis sederhana yang memanggil realm
  via gnoclient (tahap 2).

## Sisa pekerjaan menuju submisi

1. (Asisten) Uji deploy lokal end-to-end via `gnodev` + `gnokey`
   maketx call (buat/klaim/rilis) — tahap 2.
2. (Asisten) Deploy ke Onyx testnet + uji end-to-end + video demo —
   butuh faucet test-GNOT (gratis), tanpa ketuk Mas.
3. (Asisten) README submisi + deskripsi singkat.
4. (Mas) Putuskan repo: **Bitbucket baru** (rekomendasi PASS-1) atau
   GitLab lama — lalu buat repo publik.
5. (Mas) Buat akun DoraHacks + tekan Submit BUIDL (deployment link
   Onyx, link repo, README, video demo, deskripsi).
6. (Hanya bila menang) KYC penyelenggara GnoLand (BVI) — jenis ID yang
   diterima belum diketahui; risiko dicatat di PASS-1.

Target internal submit: **16 Des 2026**. Tenggat: **18 Des 2026
08:00 WIB**.
