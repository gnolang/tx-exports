// Package market — RealmBazaar, marketplace realm Gno.
//
// Jual-beli realm jadi: penjual bikin listing, pembeli bayar ke escrow,
// dana cair ke penjual setelah pembeli konfirmasi (atau refund lewat
// dispute yang diputuskan admin). Fee 2% dari harga, dipotong saat cair.
// Pembeli diam bukan jalan buntu: lewat tenggat escrow (14 hari sejak
// beli) dana bisa dicairkan ke penjual lewat ClaimEscrowTimeout —
// kecuali pembeli sudah membuka dispute, yang membekukan tenggat itu.
//
// Soal admin: admin DITUNJUK sebagai literal alamat deployer di kode
// (designatedAdmin), bukan pemanggil pertama — ClaimAdmin versi awal
// bisa di-front-run siapa pun begitu package live, dan admin palsu
// bisa memutuskan dispute + menarik fee. Init realm jalan di tx
// approver gpas, jadi admin juga tidak bisa diambil dari OriginCaller
// saat init. Admin cuma dipakai buat tiga hal:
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
	"time"
)

// Fee marketplace: 2% dari harga, pembulatan ke bawah (integer).
const feePercent = 2

// Tenggat escrow: 14 hari sejak Buy. Lewat itu, kalau pembeli tidak
// konfirmasi DAN tidak membuka dispute, dana cair ke penjual lewat
// ClaimEscrowTimeout. Arahnya sengaja ke penjual, bukan refund otomatis
// ke pembeli: penyerahan realm itu off-chain (hak admin/repo/docs),
// jadi refund otomatis berarti pembeli bisa menerima penyerahan lalu
// diam dan dapat uangnya kembali — dobel untung, penjual tidak punya
// cara menarik realm-nya lagi. Cair-ke-penjual adalah arah standar
// escrow marketplace: pembeli tahu tenggatnya di muka (ditampilkan di
// halaman tx + guide) dan cukup membuka dispute sebelum tenggat untuk
// membekukannya. 14 hari: cukup buat membaca kode realm + serah-terima
// off-chain lintas zona waktu/libur, tidak selama 30 hari yang mengunci
// modal penjual. Waktu yang dipakai time.Now() = waktu blok chain
// (monoton, drift validator jauh di bawah jendela 14 hari); block
// height tidak dipakai karena durasi blok Onyx tidak dijamin konstan,
// jadi "X blok" bukan tenggat kalender yang bisa dijanjikan ke pembeli.
const escrowTimeoutSeconds int64 = 14 * 24 * 60 * 60

// Pagination: ukuran halaman Render + batas limit getter berpaginasi.
// Tanpa ini Render/search mengembalikan SEMUA listing — makin banyak
// listing, makin berat halaman (dan makin gampang di-DoS dengan listing
// spam). Getter lama (Listings/SearchListings/ListingsByCategory)
// dipertahankan buat kompatibilitas pemanggil, tapi tidak terbatas;
// pemanggil baru pakai varian *Page.
const (
	pageSize     = 20
	maxPageLimit = 50
)

// designatedAdmin — satu-satunya alamat yang boleh jadi admin.
// Literal deployer; ganti alamat ini sebelum redeploy bila admin
// mau dipindah. Tidak ada jalur ganti admin sesudah deploy.
const designatedAdmin address = "g1jmflhjjdt0jgdkfay048sg5uhjmmwkr6xhkn7h"

// Batas input — cegah state bloat, overflow accounting, dan Render
// yang berat karena teks raksasa.
const (
	maxPriceUgnot  = 1000000000000000 // 1e15 ugnot = 1e9 GNOT
	maxTitleLen    = 120
	maxDescLen     = 2000
	maxCategoryLen = 40
	maxPathLen     = 200
	maxNoteLen     = 500
	maxCommentLen  = 500
	maxDisputeLen  = 1000
)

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
	// DeadlineUnix — tenggat escrow (unix detik, waktu blok saat Buy
	// + escrowTimeoutSeconds). Lewat tenggat + status masih escrow
	// (bukan dispute) = dana boleh cair ke penjual.
	DeadlineUnix int64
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
	// Admin sudah terisi sejak init (literal), bukan menunggu klaim:
	// tidak ada jendela front-run antara package live dan ClaimAdmin.
	admin        address = designatedAdmin
	adminClaimed bool    = true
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
	// price/50 == price*2/100 persis, tapi tidak overflow di harga
	// mendekati maxInt64 seperti price*2.
	return price / 50
}

// Admin — alamat admin marketplace, kosong kalau belum ada yang klaim.
func Admin() address {
	return admin
}

// ClaimAdmin — dipertahankan buat kompatibilitas pemanggil lama,
// tapi admin sudah ditunjuk literal di kode dan terisi sejak init.
// Hanya designatedAdmin yang lolos cek pertama; sesudah itu tetap
// panik karena admin sudah diklaim. Orang asing tidak pernah bisa
// jadi admin, termasuk di blok pertama package live.
func ClaimAdmin(cur realm) {
	if !cur.Previous().IsUserCall() {
		panic("ClaimAdmin hanya lewat direct user call")
	}
	if cur.Previous().Address() != designatedAdmin {
		panic("hanya admin yang ditunjuk yang boleh klaim")
	}
	if adminClaimed {
		panic("admin sudah diklaim")
	}
	admin = designatedAdmin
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
	if priceUgnot > maxPriceUgnot {
		panic("harga melebihi batas maksimum")
	}
	if len(title) > maxTitleLen || len(description) > maxDescLen ||
		len(category) > maxCategoryLen || len(realmPath) > maxPathLen {
		panic("input listing terlalu panjang")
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
	seller := cur.Previous().Address()
	// Namespace alamat (gno.land/r/g1.../...) hanya boleh dilisting
	// pemilik namespace itu sendiri — cegah jual realm orang lain.
	// Namespace nama (gno.land/r/demo/...) tidak bisa dibuktikan
	// kepemilikannya di dalam realm; itu tugas verifikasi admin.
	if ns := realmNamespace(realmPath); isAddressLike(ns) && address(ns) != seller {
		panic("namespace alamat realm bukan milik penjual")
	}
	// Satu path hanya boleh punya satu listing aktif — cegah realm
	// yang sama dijual dua kali bersamaan.
	for _, id := range listingIDs {
		if listings[id].RealmPath == realmPath && listings[id].Status == listingActive {
			panic("sudah ada listing aktif untuk path realm ini")
		}
	}
	nextListingID++
	id := nextListingID
	listings[id] = &Listing{
		ID:          id,
		Seller:      seller,
		RealmPath:   realmPath,
		Title:       title,
		Description: description,
		Category:    strings.ToLower(strings.TrimSpace(category)),
		PriceUgnot:  priceUgnot,
		Verified:    false,
		Status:      listingActive,
	}
	listingIDs = append(listingIDs, id)
	return id
}

// realmNamespace — segmen pertama sesudah gno.land/r/.
func realmNamespace(path string) string {
	rest := path[len("gno.land/r/"):]
	if i := strings.Index(rest, "/"); i >= 0 {
		return rest[:i]
	}
	return rest
}

// isAddressLike — segmen namespace berbentuk alamat g1 (40 char).
func isAddressLike(ns string) bool {
	return len(ns) == 40 && strings.HasPrefix(ns, "g1")
}

// Getter mengembalikan COPY, bukan pointer ke state realm — pemanggil
// (termasuk realm lain yang import package ini) tidak boleh bisa
// mengubah status/harga listing atau transaksi lewat pointer bocor.
func copyListing(l *Listing) *Listing {
	if l == nil {
		return nil
	}
	c := *l
	return &c
}

func copyTx(tx *Transaction) *Transaction {
	if tx == nil {
		return nil
	}
	c := *tx
	return &c
}

func copyReview(r *Review) *Review {
	if r == nil {
		return nil
	}
	c := *r
	return &c
}

func copyDispute(d *Dispute) *Dispute {
	if d == nil {
		return nil
	}
	c := *d
	return &c
}

// Listings — semua listing, urut dibuat.
func Listings() []*Listing {
	out := []*Listing{}
	for _, id := range listingIDs {
		out = append(out, copyListing(listings[id]))
	}
	return out
}

// Listing — satu listing, atau nil kalau ID tidak ada.
func GetListing(id int) *Listing {
	return copyListing(listings[id])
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
			out = append(out, copyListing(l))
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
			out = append(out, copyListing(listings[id]))
		}
	}
	return out
}

// clampPage — normalisasi offset/limit pagination: offset negatif
// jadi 0, limit <= 0 jadi pageSize, limit di atas maxPageLimit
// dipotong. Getter query tidak panik gara-gara parameter halaman —
// halaman di luar jangkauan cukup mengembalikan slice kosong.
func clampPage(offset, limit int) (int, int) {
	if offset < 0 {
		offset = 0
	}
	if limit <= 0 {
		limit = pageSize
	}
	if limit > maxPageLimit {
		limit = maxPageLimit
	}
	return offset, limit
}

// ListingsPage — satu halaman listing (urut dibuat) + hasMore.
// Kerja O(limit): slice langsung dari listingIDs, tidak iterasi semua.
func ListingsPage(offset, limit int) ([]*Listing, bool) {
	offset, limit = clampPage(offset, limit)
	out := []*Listing{}
	if offset >= len(listingIDs) {
		return out, false
	}
	end := offset + limit
	hasMore := end < len(listingIDs)
	if end > len(listingIDs) {
		end = len(listingIDs)
	}
	for _, id := range listingIDs[offset:end] {
		out = append(out, copyListing(listings[id]))
	}
	return out, hasMore
}

// SearchListingsPage — seperti SearchListings tapi berpaginasi.
// Scan berhenti begitu offset+limit+1 kecocokan terkumpul (yang +1
// buat hasMore), jadi halaman awal tidak membayar scan seluruh
// katalog. Halaman dalam tetap scan dari awal — tanpa indeks, itu
// batas jujurnya; yang dibatasi di sini ukuran hasil + kerja halaman
// awal, bukan kompleksitas worst-case.
func SearchListingsPage(keyword string, offset, limit int) ([]*Listing, bool) {
	offset, limit = clampPage(offset, limit)
	kw := strings.ToLower(keyword)
	out := []*Listing{}
	seen := 0
	for _, id := range listingIDs {
		l := listings[id]
		if !strings.Contains(strings.ToLower(l.Title), kw) &&
			!strings.Contains(strings.ToLower(l.Description), kw) &&
			!strings.Contains(strings.ToLower(l.Category), kw) &&
			!strings.Contains(strings.ToLower(l.RealmPath), kw) {
			continue
		}
		if seen >= offset && len(out) < limit {
			out = append(out, copyListing(l))
		}
		seen++
		if seen > offset+limit {
			return out, true
		}
	}
	return out, false
}

// ListingsByCategoryPage — seperti ListingsByCategory tapi berpaginasi,
// scan berhenti dini sama seperti SearchListingsPage.
func ListingsByCategoryPage(category string, offset, limit int) ([]*Listing, bool) {
	offset, limit = clampPage(offset, limit)
	cat := strings.ToLower(category)
	out := []*Listing{}
	seen := 0
	for _, id := range listingIDs {
		if strings.ToLower(listings[id].Category) != cat {
			continue
		}
		if seen >= offset && len(out) < limit {
			out = append(out, copyListing(listings[id]))
		}
		seen++
		if seen > offset+limit {
			return out, true
		}
	}
	return out, false
}

// TransactionsForListing — semua transaksi untuk satu listing.
func TransactionsForListing(listingID int) []*Transaction {
	out := []*Transaction{}
	for _, id := range transactionIDs {
		if transactions[id].ListingID == listingID {
			out = append(out, copyTx(transactions[id]))
		}
	}
	return out
}

// Transaction — satu transaksi, atau nil kalau ID tidak ada.
func GetTransaction(id int) *Transaction {
	return copyTx(transactions[id])
}

// ReviewsForTx — semua review untuk satu transaksi.
func ReviewsForTx(txID int) []*Review {
	out := []*Review{}
	for _, id := range reviewIDs {
		if reviews[id].TransactionID == txID {
			out = append(out, copyReview(reviews[id]))
		}
	}
	return out
}

// Dispute — satu dispute, atau nil kalau ID tidak ada.
func GetDispute(id int) *Dispute {
	return copyDispute(disputes[id])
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

// SellerReputation — reputasi penjual dihitung dari riwayat
// transaksi on-chain (bukan token, tidak bisa dipindah/dibeli):
// jumlah cair, jumlah refund, dan rating dari PEMBELI saja.
// Review penjual atas transaksinya sendiri tidak dihitung, dan
// review hanya bisa dibuat pihak transaksi yang sudah selesai
// (proof of transaction), jadi alamat acak tidak bisa spam rating.
func SellerReputation(seller address) (released, refunded, ratingCount, ratingSum int) {
	for _, id := range transactionIDs {
		tx := transactions[id]
		if tx.Seller != seller {
			continue
		}
		if tx.Status == txReleased {
			released++
		}
		if tx.Status == txRefunded {
			refunded++
		}
	}
	for _, id := range reviewIDs {
		r := reviews[id]
		tx := transactions[r.TransactionID]
		if tx != nil && tx.Seller == seller && r.Reviewer == tx.Buyer {
			ratingCount++
			ratingSum += r.Rating
		}
	}
	return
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
	// Aktif atau terjual (verifikasi sesudah beli masih berguna buat
	// pembeli sebelum konfirmasi); dibatalkan tidak.
	if l.Status == listingCancelled {
		panic("listing dibatalkan tidak bisa diverifikasi")
	}
	if strings.TrimSpace(note) == "" {
		panic("catatan verifikasi tidak boleh kosong")
	}
	if len(note) > maxNoteLen {
		panic("catatan verifikasi terlalu panjang")
	}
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
		ID:           id,
		ListingID:    listingID,
		Buyer:        buyer,
		Seller:       l.Seller,
		AmountUgnot:  l.PriceUgnot,
		FeeUgnot:     FeeFor(l.PriceUgnot),
		Status:       txEscrow,
		DeadlineUnix: time.Now().Unix() + escrowTimeoutSeconds,
	}
	transactionIDs = append(transactionIDs, id)
	l.Status = listingSold
	return id
}

// payOut kirim koin dari realm ke satu alamat. Dipanggil HANYA dari
// ConfirmReceipt, ClaimEscrowTimeout, dan ResolveDispute — semuanya
// sudah ubah status dan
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

// EscrowTimeoutSeconds — tenggat escrow dalam detik sejak Buy.
func EscrowTimeoutSeconds() int64 {
	return escrowTimeoutSeconds
}

// ClaimEscrowTimeout — cairkan escrow ke penjual setelah tenggat lewat
// dan pembeli diam (tidak konfirmasi, tidak dispute). Siapa pun boleh
// memanggil: tujuan dana tetap penjual transaksi ini, pemanggil tidak
// bisa mengarahkan dana ke dirinya, jadi tidak ada yang bisa dicuri —
// dan penjual yang kuncinya hilang/alamatnya pasif tidak mengunci dana
// selamanya. Balapan di detik tenggat (dispute pembeli vs klaim ini)
// melekat pada tenggat apa pun dan sama saja kalau hanya penjual yang
// boleh klaim; pembeli punya 14 hari penuh buat membuka dispute, dan
// dispute yang terbuka (status disputed) membekukan jalur ini total
// sampai admin memutuskan.
func ClaimEscrowTimeout(cur realm, txID int) {
	tx := mustTx(txID)
	if tx.Status != txEscrow {
		panic("transaksi tidak dalam escrow (sudah selesai atau dispute)")
	}
	if time.Now().Unix() < tx.DeadlineUnix {
		panic("tenggat escrow belum lewat")
	}
	// Ubah state dulu, baru transfer (CEI, sama seperti ConfirmReceipt).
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
	if len(comment) > maxCommentLen {
		panic("komentar review terlalu panjang")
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
	if len(reason) > maxDisputeLen {
		panic("alasan dispute terlalu panjang")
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
	if len(response) > maxDisputeLen {
		panic("jawaban dispute terlalu panjang")
	}
	if d.SellerResponse != "" {
		panic("dispute sudah dijawab penjual")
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

// escCell — amankan teks input pengguna buat Render Markdown.
// Bukan cuma '|': link/gambar markdown, HTML, heading, dan backtick
// dari judul/komentar penyerang tidak boleh jadi markup hidup di
// gnoweb (phishing + badge verifikasi palsu). Newline dibuang biar
// baris tabel/heading tidak pecah.
func escCell(s string) string {
	r := strings.NewReplacer(
		"\\", "\\\\",
		"`", "\\`",
		"*", "\\*",
		"_", "\\_",
		"[", "\\[",
		"]", "\\]",
		"(", "\\(",
		")", "\\)",
		"#", "\\#",
		"<", "&lt;",
		">", "&gt;",
		"|", "\\|",
		"\n", " ",
		"\r", "",
	)
	return r.Replace(s)
}

// escText — seperti escCell tapi newline dipertahankan buat
// deskripsi multi-paragraf; markup tetap mati, termasuk heading
// di awal baris karena '#' di-escape.
func escText(s string) string {
	r := strings.NewReplacer(
		"\\", "\\\\",
		"`", "\\`",
		"*", "\\*",
		"_", "\\_",
		"[", "\\[",
		"]", "\\]",
		"(", "\\(",
		")", "\\)",
		"#", "\\#",
		"<", "&lt;",
		">", "&gt;",
		"|", "\\|",
		"\r", "",
	)
	return r.Replace(s)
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
// "" = beranda halaman 1, "page/<n>", "listing/<id>", "tx/<id>",
// "stats", "guide".
func Render(path string) string {
	switch {
	case path == "":
		return renderHome(1)
	case strings.HasPrefix(path, "page/"):
		n, err := strconv.Atoi(path[len("page/"):])
		if err != nil || n < 1 {
			return "# Halaman tidak ditemukan\n\nNomor halaman tidak valid.\n"
		}
		return renderHome(n)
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
		return "# RealmBazaar\n\nRute tidak dikenal: " + escCell(path) + "\n\nRute yang ada: halaman utama (kosong), `page/<n>`, `listing/<id>`, `tx/<id>`, `stats`, `guide`.\n"
	}
}

// renderHome — daftar listing satu halaman (pageSize per halaman,
// halaman 1 = rute kosong) + angka ringkas. Output dibatasi ukuran
// halaman, bukan jumlah seluruh listing.
func renderHome(page int) string {
	out := "# RealmBazaar\n\n"
	out += "Marketplace realm Gno — jual-beli realm jadi, dana ditahan escrow sampai pembeli konfirmasi. Fee " + strconv.Itoa(feePercent) + "% dari harga, dipotong saat dana cair.\n\n"
	out += "Total listing: " + strconv.Itoa(TotalListings()) + " · Terjual: " + strconv.Itoa(SoldCount()) + " · Volume cair: " + strconv.FormatInt(totalVolume, 10) + " ugnot · Fee terkumpul: " + strconv.FormatInt(feesCollected, 10) + " ugnot · Dana ditahan escrow: " + strconv.FormatInt(EscrowHeld(), 10) + " ugnot\n\n"
	out += "## Daftar listing\n\n"
	if len(listingIDs) == 0 {
		out += "Belum ada listing. Penjual bisa buat listing lewat `CreateListing` — lihat `guide`.\n"
		return out
	}
	totalPages := (len(listingIDs) + pageSize - 1) / pageSize
	if page > totalPages {
		out += "Halaman " + strconv.Itoa(page) + " tidak ada — total " + strconv.Itoa(totalPages) + " halaman. Buka halaman utama (rute kosong) buat halaman 1.\n"
		return out
	}
	pageListings, hasMore := ListingsPage((page-1)*pageSize, pageSize)
	out += "| ID | Judul | Harga | Status | Verifikasi | Penjual |\n| --- | --- | --- | --- | --- | --- |\n"
	for _, l := range pageListings {
		out += "| " + strconv.Itoa(l.ID) + " | " + escCell(l.Title) + " | " + strconv.FormatInt(l.PriceUgnot, 10) + " ugnot | " + listingStatusLabel(l.Status) + " | " + verifyLabel(l) + " | " + escCell(l.Seller.String()) + " |\n"
	}
	out += "\nHalaman " + strconv.Itoa(page) + " dari " + strconv.Itoa(totalPages) + "."
	if page > 1 {
		out += " Sebelumnya: `page/" + strconv.Itoa(page-1) + "`."
	}
	if hasMore {
		out += " Berikutnya: `page/" + strconv.Itoa(page+1) + "`."
	}
	out += "\n"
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
	rel, ref, rc, rs := SellerReputation(l.Seller)
	out += "- Reputasi penjual: " + strconv.Itoa(rel) + " transaksi cair, " + strconv.Itoa(ref) + " refund"
	if rc > 0 {
		out += ", rating pembeli " + strconv.Itoa(rs) + "/" + strconv.Itoa(rc*5) + " dari " + strconv.Itoa(rc) + " review"
	}
	out += "\n"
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
	out += "\n## Deskripsi\n\n" + escText(l.Description) + "\n"
	out += "\n## Cara beli\n\n"
	out += "Panggil `Buy` dengan `-send` tepat " + strconv.FormatInt(l.PriceUgnot, 10) + "ugnot. Dana ditahan escrow di realm ini sampai kamu panggil `ConfirmReceipt` — atau buka dispute lewat `OpenDispute` kalau realm tidak sesuai deskripsi. Tenggat escrow 14 hari sejak beli: lewat itu tanpa konfirmasi/dispute, dana cair ke penjual.\n"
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
	if tx.Status == txEscrow {
		out += "- Tenggat escrow (unix): " + strconv.FormatInt(tx.DeadlineUnix, 10) + " — lewat tenggat itu, kalau pembeli belum konfirmasi dan belum membuka dispute, dana cair ke penjual lewat `ClaimEscrowTimeout`. Membuka dispute membekukan tenggat.\n"
	}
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
	out += "3. Kalau ada pembeli, dana ditahan escrow. Dana cair ke kamu (harga dikurangi fee 2%) setelah pembeli konfirmasi, setelah admin memutuskan dispute buat kamu, atau lewat tenggat escrow 14 hari kalau pembeli diam (`ClaimEscrowTimeout`).\n"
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
	out += "- Dana escrow keluar lewat tiga jalur: konfirmasi pembeli, keputusan dispute admin, atau tenggat escrow. Tenggatnya 14 hari sejak beli — lewat itu, kalau pembeli diam (tidak konfirmasi, tidak dispute), siapa pun bisa mencairkan dana ke penjual lewat `ClaimEscrowTimeout`. Pembeli yang realm-nya bermasalah wajib membuka dispute SEBELUM tenggat; dispute yang terbuka membekukan tenggat sampai admin memutuskan.\n"
	out += "- Admin tidak bisa ambil dana escrow; admin cuma bisa menarik fee yang sudah terkumpul lewat `WithdrawFees`.\n"
	return out
}
