# TavernBoard

Scaffold awal untuk hackathon Gno.land "Gnome Tavern" (DoraHacks).
Nama proyek sengaja tidak berawalan "Gno", sesuai aturan hackathon.

Status: persiapan lokal saja. Belum deploy ke testnet, belum ada wallet,
belum terdaftar di DoraHacks. Semua langkah itu menunggu tangan user
(lihat daftar di bagian akhir).

## Konsep

TavernBoard adalah realm papan tavern on-chain yang sederhana:

- Check-in harian: tiap alamat boleh check-in sekali per hari (UTC).
  Realm menyimpan hari kunjungan terakhir dan total kunjungan per pengguna.
- Papan pesan: pengguna menulis pesan singkat (maksimal 280 byte) ke papan.
  Hanya 20 pesan terakhir yang disimpan, pesan lama terbuang.
- Halaman papan: fungsi `Render(path)` menampilkan total check-in dan
  daftar pesan terakhir, terbaru di atas, dalam format Markdown untuk gnoweb.

## Struktur berkas

| Berkas | Isi |
| --- | --- |
| `tavernboard.gno` | Realm utama: state, `CheckIn`, `PostMessage`, getter, `Render` |
| `tavernboard_test.gno` | Test Gno: check-in sekali per hari, check-in hari berikutnya, posting pesan, penolakan pesan kosong/terlalu panjang, batas 20 pesan, isi `Render` |
| `gnomod.toml` | Path modul contoh `gno.land/r/demo/tavernboard`, `gno = "0.9"` |
| `.gitignore` | Artefak build, state chain lokal, dan materi wallet (tidak boleh ter-commit) |

Path modul di `gnomod.toml` masih path contoh `r/demo`. Saat deploy nanti,
path diganti ke namespace alamat user sendiri, misalnya
`gno.land/r/<alamat-user>/tavernboard`.

## Toolchain

Toolchain dipasang di InstaBox (mesin `agent-browser-cc4w`), bukan di VM lokal:

- Lokasi: `/data/gno-toolchain/`
- Sumber: clone dangkal `https://github.com/gnolang/gno`
- Commit dan versi binary dicatat di laporan persiapan dan di
  `/data/gno-toolchain/COMMIT.txt` di mesin InstaBox.
- Binary: `/data/gno-toolchain/bin/gno`

## Menjalankan test lokal (di InstaBox)

Salin folder ini ke mesin, lalu:

```sh
export PATH=/data/gno-toolchain/bin:$PATH
cd /data/gno-toolchain/tavernboard
gno test . -v
```

`gno test` berjalan di GnoVM yang di-mock: tidak ada chain sungguhan dan
state hanya hidup selama perintah itu berjalan. Di mesin test,
`time.Now()` bernilai tetap, jadi logika check-in harian deterministik.

Format dan lint (opsional, sebelum submit):

```sh
gno fmt .
gno lint .
```

## Rencana deploy testnet (BELUM dilakukan)

Urutan rencana, semua langkah menunggu user:

1. Pasang wallet Adena (ekstensi browser) sendiri.
2. Buat wallet di Adena dan simpan mnemonic sendiri, di luar repo ini.
   Jangan pernah menaruh mnemonic/seed di berkas proyek atau di chat.
3. Klaim token testnet dari faucet di faucet.gno.land ke alamat wallet itu.
4. Sesuaikan path modul di `gnomod.toml` ke namespace alamat user.
5. Deploy realm ke testnet, misalnya dengan `gnokey maketx addpkg`
   atau `gno land addpkg` sesuai CLI versi toolchain yang terpasang,
   ditandatangani dari wallet user.
6. Verifikasi realm di gnoweb testnet: panggil `CheckIn`, `PostMessage`,
   dan buka halaman `Render`.
7. Daftar dan submit proyek di DoraHacks sebelum tenggat
   18 Des 2026 08:00 WIB, dengan tautan realm testnet dan repo.

## Catatan

- Modal persiapan: 0 USD. Toolchain dibangun dari sumber terbuka di
  mesin InstaBox yang sudah ada.
- Tidak ada wallet, mnemonic, atau seed yang dibuat selama persiapan ini.
