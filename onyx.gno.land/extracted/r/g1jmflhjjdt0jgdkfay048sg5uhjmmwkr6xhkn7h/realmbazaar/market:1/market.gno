// Package market — RealmBazaar, marketplace realm Gno.
//
// Jual-beli realm jadi: penjual bikin listing, pembeli bayar ke escrow,
// dana cair ke penjual setelah pembeli konfirmasi (atau refund lewat
// dispute yang diputuskan admin). Fee 2% dari harga, dipotong saat cair.
//
// Soal admin: marketplace ini pakai satu admin yang diklaim sekali
// (ClaimAdmin, pemanggil pertama). Admin cuma dipakai buat tiga hal:
// verifikasi listing, mutusin dispute, dan narik fee. Jual-beli
// sendiri tanpa role — siapa pun bisa listing dan beli.
//
// Verifikasi di sini jujur-jujuran: admin ngecek path realm live di
// Onyx + fungsi yang dijanjikan ada, lalu menandai listing + catatan.
// Realm Gno tidak bisa HTTP-fetch sendiri, jadi tidak ada pengecekan
// otomatis di dalam realm — yang otomatis cuma penandanya. Listing
// yang belum terverifikasi tetap bisa dibeli, tapi pembeli diperingatkan
// di Render buat ngecek sendiri dulu.
package market

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
)

// Fee marketplace: 2% dari harga, pembulatan ke bawah (integer).
const feePercent = 2

// Status listing.
const (
	listingActive    = "active"
	listingSold      = "sold"
	listingCancelled = "cancelled"
)

// Status transaksi.
const (
	txEscrow   = "escrow"
	txReleased = "released"
	txRefunded = "refunded"
	txDisputed = "disputed"
)

// Status dispute.
const (
	disputeOpen     = "open"
	disputeResolved = "resolved"
)

// Listing — satu realm yang dijual.
type Listing struct {
	ID          int
	Seller      address
	RealmPath   string
	Title       string
	Description string
	Category    string
	PriceUgnot  int64
	Verified    bool
	VerifyNote  string
	Status      string
}

// Transaction — satu pembelian, dananya ditahan escrow di realm.
type Transaction struct {
	ID          int
	ListingID   int
	Buyer       address
	Seller      address
	AmountUgnot int64
	FeeUgnot    int64
	Status      string
}

// Review — satu ulasan dari satu pihak untuk satu transaksi.
type Review struct {
	ID            int
	TransactionID int
	Reviewer      address
	Rating        int
	Comment       string
}

// Dispute — sengketa atas satu transaksi, diputuskan admin.
type Dispute struct {
	ID             int
	TransactionID  int
	Reporter       address
	Reason         string
	SellerResponse string
	Status         string
	Refunded       bool
}

var (
	listings       = map[int]*Listing{}
	listingIDs     []int
	transactions   = map[int]*Transaction{}
	transactionIDs []int
	reviews        = map[int]*Review{}
	reviewIDs      []int
	disputes       = map[int]*Dispute{}
	disputeIDs     []int
	nextListingID  int
	nextTxID       int
	nextReviewID   int
	nextDisputeID  int
	feesCollected  int64
	totalVolume    int64 // jumlah ugnot dari transaksi yang cair (released)
	admin          address
	adminClaimed   bool
)

// MarketplaceFeePercent — fee marketplace dalam persen.
func MarketplaceFeePercent() int {
	return feePercent
}

// FeeFor — fee untuk satu harga (price * 2 / 100, dibulatkan ke bawah).
func FeeFor(price int64) int64 {
	if price <= 0 {
		return 0
	}
	return price * feePercent / 100
}

// Admin — alamat admin marketplace, kosong kalau belum ada yang klaim.
func Admin() address {
	return admin
}

// ClaimAdmin — pemanggil pertama jadi admin. Sekali saja, tidak bisa
// diganti, dan cuma bisa lewat direct user call (bukan dari realm lain),
// biar tidak ada realm yang nyalip klaim.
func ClaimAdmin(cur realm) {
	if !cur.Previous().IsUserCall() {
		panic("ClaimAdmin hanya lewat direct user call")
	}
	if adminClaimed {
		panic("admin sudah diklaim")
	}
	admin = cur.Previous().Address()
	adminClaimed = true
}

// mustAdmin — panik kalau pemanggil bukan admin.
func mustAdmin(cur realm) {
	if !adminClaimed {
		panic("admin belum diklaim")
	}
	if cur.Previous().Address() != admin {
		panic("hanya admin marketplace yang boleh")
	}
}

// mustListing — panik kalau listing tidak ada.
func mustListing(id int) *Listing {
	l, ok := listings[id]
	if !ok || l == nil {
		panic("listing tidak ditemukan")
	}
	return l
}

// mustTx — panik kalau transaksi tidak ada.
func mustTx(id int) *Transaction {
	tx, ok := transactions[id]
	if !ok || tx == nil {
		panic("transaksi tidak ditemukan")
	}
	return tx
}

// mustDispute — panik kalau dispute tidak ada.
func mustDispute(id int) *Dispute {
	d, ok := disputes[id]
	if !ok || d == nil {
		panic("dispute tidak ditemukan")
	}
	return d
}

// CreateListing — daftarkan realm buat dijual. Status awal aktif,
// belum terverifikasi. Harga harus > 0, judul/deskripsi/path wajib isi,
// path harus realm Gno (gno.land/r/...).
func CreateListing(cur realm, realmPath, title, description, category string, priceUgnot int64) int {
	if priceUgnot <= 0 {
		panic("harga harus lebih dari 0 ugnot")
	}
	if strings.TrimSpace(title) == "" {
		panic("judul tidak boleh kosong")
	}
	if strings.TrimSpace(description) == "" {
		panic("deskripsi tidak boleh kosong")
	}
	if strings.TrimSpace(realmPath) == "" {
		panic("path realm tidak boleh kosong")
	}
	if !strings.HasPrefix(realmPath, "gno.land/r/") {
		panic("path realm harus diawali gno.land/r/")
	}
	nextListingID++
	id := nextListingID
	listings[id] = &Listing{
		ID:          id,
		Seller:      cur.Previous().Address(),
		RealmPath:   realmPath,
		Title:       title,
		Description: description,
		Category:    category,
		PriceUgnot:  priceUgnot,
		Verified:    false,
		Status:      listingActive,
	}
	listingIDs = append(listingIDs, id)
	return id
}

// Listings — semua listing, urut dibuat.
func Listings() []*Listing {
	out := []*Listing{}
	for _, id := range listingIDs {
		out = append(out, listings[id])
	}
	return out
}

// Listing — satu listing, atau nil kalau ID tidak ada.
func GetListing(id int) *Listing {
	return listings[id]
}

// SearchListings — cari substring (tidak peduli huruf besar-kecil) di
// judul, deskripsi, kategori, atau path realm. Keyword kosong = semua.
func SearchListings(keyword string) []*Listing {
	kw := strings.ToLower(keyword)
	out := []*Listing{}
	for _, id := range listingIDs {
		l := listings[id]
		if strings.Contains(strings.ToLower(l.Title), kw) ||
			strings.Contains(strings.ToLower(l.Description), kw) ||
			strings.Contains(strings.ToLower(l.Category), kw) ||
			strings.Contains(strings.ToLower(l.RealmPath), kw) {
			out = append(out, l)
		}
	}
	return out
}

// ListingsByCategory — listing dengan kategori yang sama (tidak peduli
// huruf besar-kecil).
func ListingsByCategory(category string) []*Listing {
	cat := strings.ToLower(category)
	out := []*Listing{}
	for _, id := range listingIDs {
		if strings.ToLower(listings[id].Category) == cat {
			out = append(out, listings[id])
		}
	}
	return out
}

// TransactionsForListing — semua transaksi untuk satu listing.
func TransactionsForListing(listingID int) []*Transaction {
	out := []*Transaction{}
	for _, id := range transactionIDs {
		if transactions[id].ListingID == listingID {
			out = append(out, transactions[id])
		}
	}
	return out
}

// Transaction — satu transaksi, atau nil kalau ID tidak ada.
func GetTransaction(id int) *Transaction {
	return transactions[id]
}

// ReviewsForTx — semua review untuk satu transaksi.
func ReviewsForTx(txID int) []*Review {
	out := []*Review{}
	for _, id := range reviewIDs {
		if reviews[id].TransactionID == txID {
			out = append(out, reviews[id])
		}
	}
	return out
}

// Dispute — satu dispute, atau nil kalau ID tidak ada.
func GetDispute(id int) *Dispute {
	return disputes[id]
}

// FeesCollected — total fee yang sudah masuk dan belum ditarik admin.
func FeesCollected() int64 {
	return feesCollected
}

// TotalVolume — total ugnot dari transaksi yang cair (released).
func TotalVolume() int64 {
	return totalVolume
}

// TotalListings — jumlah listing yang pernah dibuat.
func TotalListings() int {
	return len(listingIDs)
}

// SoldCount — jumlah listing yang sudah terjual.
func SoldCount() int {
	n := 0
	for _, id := range listingIDs {
		if listings[id].Status == listingSold {
			n++
		}
	}
	return n
}

// EscrowHeld — total ugnot yang masih ditahan (escrow + dispute).
func EscrowHeld() int64 {
	var held int64
	for _, id := range transactionIDs {
		tx := transactions[id]
		if tx.Status == txEscrow || tx.Status == txDisputed {
			held += tx.AmountUgnot
		}
	}
	return held
}

// VerifyListing — admin menandai listing terverifikasi + catatan hasil
// ceknya (path live di Onyx, fungsi yang dijanjikan ada). Ceknya manual
// oleh admin — realm tidak bisa fetch HTTP sendiri.
func VerifyListing(cur realm, id int, note string) {
	mustAdmin(cur)
	l := mustListing(id)
	l.Verified = true
	l.VerifyNote = note
}

// Buy — beli listing. Pembeli kirim tepat harga (1 koin ugnot) lewat
// -send; dana ditahan escrow di realm. Listing langsung jadi terjual,
// jadi tidak bisa dibeli dua kali. Cuma direct user call yang diterima
// — kalau lewat realm lain, OriginSend-nya tidak bisa dipercaya.
func Buy(cur realm, listingID int) int {
	if !cur.Previous().IsUserCall() {
		panic("Buy hanya lewat direct user call")
	}
	l := mustListing(listingID)
	if l.Status != listingActive {
		panic("listing tidak aktif atau sudah terjual")
	}
	buyer := cur.Previous().Address()
	if buyer == l.Seller {
		panic("penjual tidak bisa membeli listing sendiri")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != "ugnot" || sent[0].Amount != l.PriceUgnot {
		panic("kirim tepat " + strconv.FormatInt(l.PriceUgnot, 10) + " ugnot")
	}
	nextTxID++
	id := nextTxID
	transactions[id] = &Transaction{
		ID:          id,
		ListingID:   listingID,
		Buyer:       buyer,
		Seller:      l.Seller,
		AmountUgnot: l.PriceUgnot,
		FeeUgnot:    FeeFor(l.PriceUgnot),
		Status:      txEscrow,
	}
	transactionIDs = append(transactionIDs, id)
	l.Status = listingSold
	return id
}

// payOut kirim koin dari realm ke satu alamat. Dipanggil HANYA dari
// ConfirmReceipt dan ResolveDispute — dua-duanya sudah ubah status dan
// accounting dulu sebelum manggil ini (CEI). Tidak ada jalur lain yang
// mengirim koin ke penjual/pembeli.
func payOut(cur realm, to address, amount int64) {
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.Coins{{Denom: "ugnot", Amount: amount}})
}

// ConfirmReceipt — pembeli konfirmasi realm sesuai deskripsi. Dana cair
// ke penjual sebesar harga dikurangi fee; fee-nya tinggal di realm.
func ConfirmReceipt(cur realm, txID int) {
	tx := mustTx(txID)
	if tx.Status != txEscrow {
		panic("transaksi tidak dalam escrow (sudah selesai atau dispute)")
	}
	if cur.Previous().Address() != tx.Buyer {
		panic("hanya pembeli transaksi ini yang bisa konfirmasi")
	}
	// Ubah state dulu, baru transfer.
	tx.Status = txReleased
	feesCollected += tx.FeeUgnot
	totalVolume += tx.AmountUgnot
	payOut(cur, tx.Seller, tx.AmountUgnot-tx.FeeUgnot)
}

// CancelListing — penjual batalkan listing-nya, cuma boleh sebelum ada
// pembeli (listing masih aktif). Kalau sudah terjual, batalnya cuma
// lewat dispute/refund.
func CancelListing(cur realm, id int) {
	l := mustListing(id)
	if cur.Previous().Address() != l.Seller {
		panic("hanya penjual listing ini yang bisa membatalkan")
	}
	if l.Status != listingActive {
		panic("listing sudah terjual atau dibatalkan, tidak bisa dibatalkan")
	}
	l.Status = listingCancelled
}

// WithdrawFees — admin tarik fee yang terkumpul ke alamat admin.
// Return jumlah yang ditarik (0 kalau tidak ada fee).
func WithdrawFees(cur realm) int64 {
	mustAdmin(cur)
	amount := feesCollected
	if amount == 0 {
		return 0
	}
	feesCollected = 0
	payOut(cur, admin, amount)
	return amount
}

// AddReview — kasih rating 1-5 + komentar setelah transaksi selesai
// (cair atau refund). Satu review per pihak per transaksi.
func AddReview(cur realm, txID int, rating int, comment string) int {
	tx := mustTx(txID)
	if tx.Status != txReleased && tx.Status != txRefunded {
		panic("review hanya setelah transaksi selesai (cair atau refund)")
	}
	reviewer := cur.Previous().Address()
	if reviewer != tx.Buyer && reviewer != tx.Seller {
		panic("hanya pembeli atau penjual transaksi ini yang bisa review")
	}
	if rating < 1 || rating > 5 {
		panic("rating harus 1 sampai 5")
	}
	for _, id := range reviewIDs {
		r := reviews[id]
		if r.TransactionID == txID && r.Reviewer == reviewer {
			panic("satu review per pihak per transaksi")
		}
	}
	nextReviewID++
	id := nextReviewID
	reviews[id] = &Review{
		ID:            id,
		TransactionID: txID,
		Reviewer:      reviewer,
		Rating:        rating,
		Comment:       comment,
	}
	reviewIDs = append(reviewIDs, id)
	return id
}

// OpenDispute — pembeli buka dispute kalau realm tidak sesuai deskripsi.
// Dana tetap ditahan, transaksi jadi berstatus dispute sampai admin
// memutuskan.
func OpenDispute(cur realm, txID int, reason string) int {
	tx := mustTx(txID)
	if tx.Status != txEscrow {
		panic("dispute hanya saat dana masih ditahan di escrow")
	}
	if cur.Previous().Address() != tx.Buyer {
		panic("hanya pembeli transaksi ini yang bisa buka dispute")
	}
	if strings.TrimSpace(reason) == "" {
		panic("alasan dispute tidak boleh kosong")
	}
	// Satu dispute terbuka per transaksi sudah dijamin cek status di
	// atas: selama dispute terbuka, tx berstatus disputed, bukan escrow.
	nextDisputeID++
	id := nextDisputeID
	disputes[id] = &Dispute{
		ID:            id,
		TransactionID: txID,
		Reporter:      tx.Buyer,
		Reason:        reason,
		Status:        disputeOpen,
	}
	disputeIDs = append(disputeIDs, id)
	tx.Status = txDisputed
	return id
}

// RespondDispute — penjual jawab dispute yang terbuka.
func RespondDispute(cur realm, disputeID int, response string) {
	d := mustDispute(disputeID)
	if d.Status != disputeOpen {
		panic("dispute sudah diputuskan")
	}
	tx := mustTx(d.TransactionID)
	if cur.Previous().Address() != tx.Seller {
		panic("hanya penjual transaksi ini yang bisa menjawab dispute")
	}
	if strings.TrimSpace(response) == "" {
		panic("jawaban dispute tidak boleh kosong")
	}
	d.SellerResponse = response
}

// ResolveDispute — admin putuskan dispute. refundBuyer=true: dana penuh
// balik ke pembeli (fee tidak dipotong). false: dana cair ke penjual
// dikurangi fee, seperti konfirmasi biasa.
func ResolveDispute(cur realm, disputeID int, refundBuyer bool) {
	mustAdmin(cur)
	d := mustDispute(disputeID)
	if d.Status != disputeOpen {
		panic("dispute sudah diputuskan")
	}
	tx := mustTx(d.TransactionID)
	if tx.Status != txDisputed {
		panic("transaksi tidak dalam status dispute")
	}
	// Putuskan dulu, baru transfer.
	d.Status = disputeResolved
	d.Refunded = refundBuyer
	if refundBuyer {
		tx.Status = txRefunded
		payOut(cur, tx.Buyer, tx.AmountUgnot)
		return
	}
	tx.Status = txReleased
	feesCollected += tx.FeeUgnot
	totalVolume += tx.AmountUgnot
	payOut(cur, tx.Seller, tx.AmountUgnot-tx.FeeUgnot)
}

// escCell — amankan teks input pengguna buat masuk sel tabel Markdown:
// '|' di-escape, newline dibuang biar baris tabel tidak pecah.
func escCell(s string) string {
	s = strings.ReplaceAll(s, "|", "\\|")
	s = strings.ReplaceAll(s, "\n", " ")
	s = strings.ReplaceAll(s, "\r", "")
	return s
}

// listingStatusLabel — label status listing buat Render.
func listingStatusLabel(s string) string {
	switch s {
	case listingActive:
		return "Aktif"
	case listingSold:
		return "Terjual"
	case listingCancelled:
		return "Dibatalkan"
	}
	return s
}

// txStatusLabel — label status transaksi buat Render.
func txStatusLabel(s string) string {
	switch s {
	case txEscrow:
		return "Ditahan (escrow)"
	case txReleased:
		return "Cair ke penjual"
	case txRefunded:
		return "Refund ke pembeli"
	case txDisputed:
		return "Dispute — dana ditahan"
	}
	return s
}

// verifyLabel — label verifikasi buat tabel.
func verifyLabel(l *Listing) string {
	if l.Verified {
		return "Terverifikasi"
	}
	return "Belum terverifikasi"
}

// Render — halaman realm di gnoweb. Rute:
// "" = beranda (daftar listing), "listing/<id>", "tx/<id>",
// "stats", "guide".
func Render(path string) string {
	switch {
	case path == "":
		return renderHome()
	case path == "stats":
		return renderStats()
	case path == "guide":
		return renderGuide()
	case strings.HasPrefix(path, "listing/"):
		id, err := strconv.Atoi(path[len("listing/"):])
		if err != nil {
			return "# Listing tidak ditemukan\n\nID listing tidak valid.\n"
		}
		return renderListing(id)
	case strings.HasPrefix(path, "tx/"):
		id, err := strconv.Atoi(path[len("tx/"):])
		if err != nil {
			return "# Transaksi tidak ditemukan\n\nID transaksi tidak valid.\n"
		}
		return renderTx(id)
	default:
		return "# RealmBazaar\n\nRute tidak dikenal: " + escCell(path) + "\n\nRute yang ada: halaman utama (kosong), `listing/<id>`, `tx/<id>`, `stats`, `guide`.\n"
	}
}

// renderHome — daftar listing + angka ringkas.
func renderHome() string {
	out := "# RealmBazaar\n\n"
	out += "Marketplace realm Gno — jual-beli realm jadi, dana ditahan escrow sampai pembeli konfirmasi. Fee " + strconv.Itoa(feePercent) + "% dari harga, dipotong saat dana cair.\n\n"
	out += "Total listing: " + strconv.Itoa(TotalListings()) + " · Terjual: " + strconv.Itoa(SoldCount()) + " · Volume cair: " + strconv.FormatInt(totalVolume, 10) + " ugnot · Fee terkumpul: " + strconv.FormatInt(feesCollected, 10) + " ugnot · Dana ditahan escrow: " + strconv.FormatInt(EscrowHeld(), 10) + " ugnot\n\n"
	out += "## Daftar listing\n\n"
	if len(listingIDs) == 0 {
		out += "Belum ada listing. Penjual bisa buat listing lewat `CreateListing` — lihat `guide`.\n"
		return out
	}
	out += "| ID | Judul | Harga | Status | Verifikasi | Penjual |\n| --- | --- | --- | --- | --- | --- |\n"
	for _, id := range listingIDs {
		l := listings[id]
		out += "| " + strconv.Itoa(l.ID) + " | " + escCell(l.Title) + " | " + strconv.FormatInt(l.PriceUgnot, 10) + " ugnot | " + listingStatusLabel(l.Status) + " | " + verifyLabel(l) + " | " + escCell(l.Seller.String()) + " |\n"
	}
	out += "\nBuka detail: `listing/<id>`. Listing yang belum terverifikasi tetap bisa dibeli, tapi cek dulu path realm-nya sendiri sebelum bayar — verifikasi admin bukan jaminan realm aman 100%.\n"
	out += "\nLihat juga: `stats` · `guide`.\n"
	return out
}

// renderListing — detail satu listing + fee + riwayat transaksinya.
func renderListing(id int) string {
	l := GetListing(id)
	if l == nil {
		return "# Listing tidak ditemukan\n\nTidak ada listing dengan ID " + strconv.Itoa(id) + ".\n"
	}
	out := "# " + escCell(l.Title) + "\n\n"
	out += "- Path realm: `" + escCell(l.RealmPath) + "`\n"
	out += "- Penjual: " + escCell(l.Seller.String()) + "\n"
	out += "- Kategori: " + escCell(l.Category) + "\n"
	out += "- Harga: " + strconv.FormatInt(l.PriceUgnot, 10) + " ugnot\n"
	out += "- Fee marketplace (" + strconv.Itoa(feePercent) + "%): " + strconv.FormatInt(FeeFor(l.PriceUgnot), 10) + " ugnot — dipotong saat dana cair, penjual terima " + strconv.FormatInt(l.PriceUgnot-FeeFor(l.PriceUgnot), 10) + " ugnot\n"
	out += "- Status: " + listingStatusLabel(l.Status) + "\n"
	if l.Verified {
		out += "- Verifikasi: Terverifikasi — admin sudah cek path realm ini live di Onyx dan fungsi yang dijanjikan ada.\n"
		if l.VerifyNote != "" {
			out += "- Catatan verifikasi: " + escCell(l.VerifyNote) + "\n"
		}
	} else {
		out += "- Verifikasi: Belum terverifikasi — admin belum mengecek path realm ini. Jangan buru-buru beli; buka dulu path realm-nya dan baca kodenya sendiri. Tanda ini bukan berarti listing palsu, cuma belum dicek.\n"
	}
	out += "\n## Deskripsi\n\n" + l.Description + "\n"
	out += "\n## Cara beli\n\n"
	out += "Panggil `Buy` dengan `-send` tepat " + strconv.FormatInt(l.PriceUgnot, 10) + "ugnot. Dana ditahan escrow di realm ini sampai kamu panggil `ConfirmReceipt` — atau buka dispute lewat `OpenDispute` kalau realm tidak sesuai deskripsi.\n"
	txs := TransactionsForListing(l.ID)
	if len(txs) == 0 {
		out += "\nBelum ada transaksi untuk listing ini.\n"
		return out
	}
	out += "\n## Transaksi listing ini\n\n"
	out += "| ID | Pembeli | Jumlah | Status |\n| --- | --- | --- | --- |\n"
	for _, tx := range txs {
		out += "| " + strconv.Itoa(tx.ID) + " | " + escCell(tx.Buyer.String()) + " | " + strconv.FormatInt(tx.AmountUgnot, 10) + " ugnot | " + txStatusLabel(tx.Status) + " |\n"
	}
	return out
}

// renderTx — detail satu transaksi + dispute + review-nya.
func renderTx(id int) string {
	tx := GetTransaction(id)
	if tx == nil {
		return "# Transaksi tidak ditemukan\n\nTidak ada transaksi dengan ID " + strconv.Itoa(id) + ".\n"
	}
	l := GetListing(tx.ListingID)
	title := "?"
	if l != nil {
		title = l.Title
	}
	out := "# Transaksi " + strconv.Itoa(tx.ID) + " — " + escCell(title) + "\n\n"
	out += "- Status: " + txStatusLabel(tx.Status) + "\n"
	out += "- Pembeli: " + escCell(tx.Buyer.String()) + "\n"
	out += "- Penjual: " + escCell(tx.Seller.String()) + "\n"
	out += "- Jumlah: " + strconv.FormatInt(tx.AmountUgnot, 10) + " ugnot\n"
	out += "- Fee marketplace (" + strconv.Itoa(feePercent) + "%): " + strconv.FormatInt(tx.FeeUgnot, 10) + " ugnot\n"
	if tx.Status == txReleased {
		out += "- Diterima penjual: " + strconv.FormatInt(tx.AmountUgnot-tx.FeeUgnot, 10) + " ugnot\n"
	}
	for _, did := range disputeIDs {
		d := disputes[did]
		if d.TransactionID == tx.ID {
			out += "\n## Dispute " + strconv.Itoa(d.ID) + "\n\n"
			out += "- Status: " + d.Status + "\n"
			out += "- Alasan pembeli: " + escCell(d.Reason) + "\n"
			if d.SellerResponse != "" {
				out += "- Jawaban penjual: " + escCell(d.SellerResponse) + "\n"
			}
			if d.Status == disputeResolved {
				if d.Refunded {
					out += "- Keputusan admin: refund penuh ke pembeli.\n"
				} else {
					out += "- Keputusan admin: dana cair ke penjual.\n"
				}
			}
		}
	}
	revs := ReviewsForTx(tx.ID)
	if len(revs) > 0 {
		out += "\n## Review\n\n"
		for _, r := range revs {
			out += "- " + strconv.Itoa(r.Rating) + "/5 oleh " + escCell(r.Reviewer.String()) + ": " + escCell(r.Comment) + "\n"
		}
	}
	return out
}

// renderStats — angka marketplace.
func renderStats() string {
	out := "# Statistik RealmBazaar\n\n"
	out += "- Total listing: " + strconv.Itoa(TotalListings()) + "\n"
	out += "- Terjual: " + strconv.Itoa(SoldCount()) + "\n"
	out += "- Volume cair: " + strconv.FormatInt(totalVolume, 10) + " ugnot\n"
	out += "- Dana ditahan escrow: " + strconv.FormatInt(EscrowHeld(), 10) + " ugnot\n"
	out += "- Fee terkumpul: " + strconv.FormatInt(feesCollected, 10) + " ugnot (" + strconv.Itoa(feePercent) + "% per transaksi cair)\n"
	out += "- Total transaksi: " + strconv.Itoa(len(transactionIDs)) + "\n"
	out += "- Total review: " + strconv.Itoa(len(reviewIDs)) + "\n"
	out += "- Total dispute: " + strconv.Itoa(len(disputeIDs)) + "\n"
	if adminClaimed {
		out += "- Admin: " + escCell(admin.String()) + "\n"
	} else {
		out += "- Admin: belum diklaim\n"
	}
	return out
}

// renderGuide — cara pakai + fee + peringatan verifikasi.
func renderGuide() string {
	out := "# Panduan RealmBazaar\n\n"
	out += "Marketplace realm Gno — jual-beli realm jadi dengan escrow.\n\n"
	out += "## Buat penjual\n\n"
	out += "1. Panggil `CreateListing` dengan path realm (`gno.land/r/...`), judul, deskripsi, kategori, dan harga ugnot.\n"
	out += "2. Tunggu admin verifikasi: admin cek path realm kamu live di Onyx dan fungsi yang dijanjikan ada, lalu menandai listing + catatan.\n"
	out += "3. Kalau ada pembeli, dana ditahan escrow. Dana cair ke kamu (harga dikurangi fee 2%) setelah pembeli konfirmasi, atau setelah admin memutuskan dispute buat kamu.\n"
	out += "4. Listing bisa dibatalkan lewat `CancelListing` — cuma sebelum ada pembeli.\n\n"
	out += "## Buat pembeli\n\n"
	out += "1. Cari di beranda (kata kunci atau kategori), buka `listing/<id>`.\n"
	out += "2. Cek status verifikasi + fee 2% sebelum bayar. Listing belum terverifikasi tetap bisa dibeli, tapi buka dulu path realm-nya dan baca kodenya sendiri.\n"
	out += "3. Beli lewat `Buy` dengan `-send` tepat harga ugnot. Dana ditahan escrow di realm — bukan langsung ke penjual.\n"
	out += "4. Cek realm yang dibeli. Kalau sesuai, panggil `ConfirmReceipt` — dana cair ke penjual. Kalau tidak sesuai, panggil `OpenDispute` dengan alasan; penjual bisa jawab, admin yang memutuskan (refund penuh atau cair ke penjual).\n"
	out += "5. Setelah transaksi selesai, kamu dan penjual bisa kasih review lewat `AddReview` (rating 1-5, satu per pihak).\n\n"
	out += "## Fee\n\n"
	out += "Fee marketplace " + strconv.Itoa(feePercent) + "% dari harga, dipotong otomatis saat dana cair. Contoh: harga 10.000 ugnot, fee 200 ugnot, penjual terima 9.800 ugnot. Kalau dispute diputuskan refund, pembeli dapat penuh 10.000 ugnot — tidak ada fee.\n\n"
	out += "## Yang perlu diingat\n\n"
	out += "- Verifikasi admin artinya path realm sudah dicek live + fungsinya ada — bukan jaminan realm aman 100% atau bebas bug. Baca kodenya sebelum beli.\n"
	out += "- Dana escrow cuma keluar lewat dua jalur: konfirmasi pembeli atau keputusan dispute admin. Tidak ada pencairan otomatis dan tidak ada tenggat — kalau pembeli diam saja, dana tetap ditahan sampai ada aksi.\n"
	out += "- Admin tidak bisa ambil dana escrow; admin cuma bisa menarik fee yang sudah terkumpul lewat `WithdrawFees`.\n"
	return out
}
