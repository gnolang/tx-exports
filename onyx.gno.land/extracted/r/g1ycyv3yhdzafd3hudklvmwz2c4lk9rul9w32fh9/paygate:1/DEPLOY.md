# DEPLOY.md — Paygate ke testnet Onyx (runbook)

Status per 15 Des 2026 malam: kode + test lokal hijau, **belum deploy**.
Deadline lomba: 18 Des 2026 08:00 WIB. Target: deploy + smoke test
16 Des, demo video + submit 17 Des.

Placeholder yang harus diganti sebelum jalan:

- `<KEY>` — nama key di gnokey (mis. `sky`)
- `<ADDR>` — alamat `g1...` dari key itu
- Package path final: `gno.land/r/<ADDR>/paygate`

Network: chain-id `onyx-1`, RPC `https://rpc.onyx.testnets.gno.land:443`.

## 0. Toolchain (sudah terpasang 15 Des)

```sh
export GNOROOT=$HOME/.gno/src
export PATH=$HOME/.gno/bin:$PATH
gno version && gnokey version   # v1.9.0
cd ~/workspace/gnome-tavern-paygate
gno fmt -w ./... && gno lint ./... && gno test ./...
```

Test harus hijau sebelum lanjut. Deploy di path yang sama tidak bisa
diulang — sekali addpkg sukses, kode di path itu permanen.

## 1. Buat key (LANGKAH MANUSIA — sky sendiri)

```sh
gnokey add <KEY>
gnokey list    # catat <ADDR> g1...
```

`gnokey add` minta password enkripsi + menampilkan mnemonic 24 kata.
Simpan mnemonic di tempat aman, jangan kirim ke siapa pun / jangan
paste ke chat. Ini key testnet, tapi perlakukan seperti key asli.

## 2. Faucet (LANGKAH MANUSIA — ada hCaptcha)

1. Buka https://faucet.gno.land
2. Paste `<ADDR>`, pilih network testnet saat ini (Onyx), selesaikan
   hCaptcha, submit.
3. Tunggu beberapa detik, lalu verifikasi saldo:

```sh
gnokey query bank/balances/<ADDR> -remote https://rpc.onyx.testnets.gno.land:443
```

Harus muncul saldo `<amount>ugnot`. Deploy mengunci storage deposit
100 ugnot/byte kode+state (realm ini perkiraan beberapa ratus ribu
ugnot) + gas. Kalau saldo kurang, request faucet lagi setelah cooldown.

## 3. Set namespace di gnomod.toml

Edit baris module jadi alamat deployer:

```toml
module = "gno.land/r/<ADDR>/paygate"
gno = "0.9"
```

Lalu test ulang (path berubah, test harus tetap hijau; catatan: test
`fundRealm` memakai path lama `gno.land/r/paygate/paygate` — ganti juga
string itu di `paygate_test.gno` ke path baru):

```sh
gno test ./...
```

## 4. Simulasi deploy (dry run, tanpa broadcast)

```sh
gnokey maketx addpkg \
  -pkgpath "gno.land/r/<ADDR>/paygate" \
  -pkgdir . \
  -gas-fee 5000ugnot -gas-wanted 5000000 \
  -simulate only \
  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 \
  <KEY>
```

Kalau simulasi gagal (gas kurang / deposit kurang), naikkan
`-gas-wanted`/`-gas-fee` sebanding (gas price lantai 1 ugnot per
1000 gas) atau top-up faucet. Jangan broadcast sebelum simulasi bersih.

## 5. Deploy beneran

```sh
gnokey maketx addpkg \
  -pkgpath "gno.land/r/<ADDR>/paygate" \
  -pkgdir . \
  -gas-fee 5000ugnot -gas-wanted 5000000 \
  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 \
  <KEY>
```

Catat `TX HASH` dan `PKGPATH` dari output. Package aktif beberapa detik
setelah addpkg; kalau call langsung gagal, tunggu lalu coba lagi.
Halaman realm: `https://onyx.testnets.gno.land/r/<ADDR>/paygate`
(cek juga `https://latest.testnets.gno.land/r/<ADDR>/paygate`).

Verifikasi Render dari CLI:

```sh
gnokey query vm/qrender --data "gno.land/r/<ADDR>/paygate:" \
  -remote https://rpc.onyx.testnets.gno.land:443
```

## 6. Smoke test urutan persis (satu key cukup untuk demo)

Semua call pakai pola yang sama; yang berubah `-func`, `-args`, `-send`.

```sh
# a) Provider daftar layanan: harga 100 ugnot/panggilan -> service ID 1
gnokey maketx call \
  -pkgpath "gno.land/r/<ADDR>/paygate" \
  -func "RegisterService" \
  -args "Weather API" -args "Forecast per call" -args "100" \
  -gas-fee 2000ugnot -gas-wanted 2000000 \
  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 \
  <KEY>
# harap: (1 int64)

# b) Pembeli beli 10 kredit: kirim tepat 1000ugnot
gnokey maketx call \
  -pkgpath "gno.land/r/<ADDR>/paygate" \
  -func "BuyCredits" \
  -args "1" -args "10" \
  -send "1000ugnot" \
  -gas-fee 2000ugnot -gas-wanted 2000000 \
  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 \
  <KEY>
# harap: (10 int64)

# c) Panggil layanan 1x -> receipt ID 1
gnokey maketx call \
  -pkgpath "gno.land/r/<ADDR>/paygate" \
  -func "CallService" \
  -args "1" -args "demo-call-1" \
  -gas-fee 2000ugnot -gas-wanted 2000000 \
  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 \
  <KEY>
# harap: (1 int64)

# d) Cek katalog + receipts (Render)
gnokey query vm/qrender --data "gno.land/r/<ADDR>/paygate:" \
  -remote https://rpc.onyx.testnets.gno.land:443
gnokey query vm/qrender --data "gno.land/r/<ADDR>/paygate:receipts" \
  -remote https://rpc.onyx.testnets.gno.land:443

# e) Refund 2 kredit belum terpakai -> 200ugnot kembali
gnokey maketx call \
  -pkgpath "gno.land/r/<ADDR>/paygate" \
  -func "RefundCredits" \
  -args "1" -args "2" \
  -gas-fee 2000ugnot -gas-wanted 2000000 \
  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 \
  <KEY>

# f) Provider withdraw hasil 1 panggilan -> 100ugnot
gnokey maketx call \
  -pkgpath "gno.land/r/<ADDR>/paygate" \
  -func "Withdraw" \
  -args "100" \
  -gas-fee 2000ugnot -gas-wanted 2000000 \
  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 \
  <KEY>

# g) Saldo akhir + escrow tersisa (7 kredit x 100 = 700ugnot)
gnokey query bank/balances/<ADDR> -remote https://rpc.onyx.testnets.gno.land:443
gnokey query vm/qeval --data "gno.land/r/<ADDR>/paygate.EscrowHeld()" \
  -remote https://rpc.onyx.testnets.gno.land:443
```

Catatan: smoke test satu key berarti provider = pembeli (alamat sama).
Itu valid untuk demo, tapi lebih meyakinkan pakai key kedua sebagai
pembeli (faucet lagi untuk alamat kedua) — putuskan saat rekam demo.

## 7. Setelah deploy hidup

1. Update README: status "deployed", link realm + tx hash.
2. Push repo publik (GitHub skydropz32) — persetujuan push per file dari sky.
3. Rekam demo video ikut DEMO-SCRIPT.md.
4. Submit DoraHacks sebelum 18 Des 08:00 WIB (target 17 Des): link
   deployment, repo, README, video, deskripsi singkat.

## Update 16 Des 2026 dini hari
- Key agent dibuat asep: `paygate-agent`, addr `g1ycyv3yhdzafd3hudklvmwz2c4lk9rul9w32fh9` (password di `.env.local` mode 600, gitignored; mnemonic tidak dicetak/disimpan).
- Menunggu sky: faucet https://faucet.gno.land (hCaptcha) ke alamat di atas, network Onyx.
