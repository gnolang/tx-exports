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
const offerExpirySeconds int64 = 7 * 24 * 60 * 60
const reservationSeconds int64 = 3 * 24 * 60 * 60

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

const (
	offerPending   = "pending"
	offerAccepted  = "accepted"
	offerRejected  = "rejected"
	offerWithdrawn = "withdrawn"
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
	// Accepted-offer reservation: only this buyer may Buy until the
	// reservation expires; price was set to the accepted offer amount.
	ReservedBuyer     address
	ReservedUntilUnix int64
	AcceptedOfferID   int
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
	// Delivery acknowledgement: seller records off-chain handover.
	DeliveredUnix int64
	DeliveryNote  string
}

// Review — satu ulasan dari satu pihak untuk satu transaksi.
type Review struct {
	ID            int
	TransactionID int
	Reviewer      address
	Rating        int
	Comment       string
}

// VerificationRequest — seller asks the admin to check a listing.
// Public on-chain queue: anyone can see what awaits verification.
type VerificationRequest struct {
	ID        int
	ListingID int
	Seller    address
	Message   string
	Pending   bool
}

// Dispute — sengketa atas satu transaksi, diputuskan admin.
// Offer — a buyer's priced bid on an active listing. No funds move
// until the seller accepts (reserving the listing for that buyer at
// the offer price) and the buyer then calls Buy with exact send.
type Offer struct {
	ID          int
	ListingID   int
	Buyer       address
	AmountUgnot int64
	Message     string
	Status      string
	ExpiresUnix int64
}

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
	listings        = map[int]*Listing{}
	listingIDs      []int
	transactions    = map[int]*Transaction{}
	transactionIDs  []int
	reviews         = map[int]*Review{}
	reviewIDs       []int
	disputes        = map[int]*Dispute{}
	disputeIDs      []int
	verifyRequests  = map[int]*VerificationRequest{}
	verifyReqIDs    []int
	offers          = map[int]*Offer{}
	offerIDs        []int
	nextListingID   int
	nextTxID        int
	nextReviewID    int
	nextDisputeID   int
	nextVerifyReqID int
	nextOfferID     int
	feesCollected   int64 // fee cair yang belum ditarik admin
	totalFees       int64 // total fee sepanjang umur marketplace
	totalVolume     int64 // jumlah ugnot dari transaksi yang cair (released)
	soldCount       int
	escrowHeld      int64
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

// addSaturating — accounting tidak boleh wrap negatif di volume ekstrem.
func addSaturating(a, b int64) int64 {
	const maxInt64 = int64(^uint64(0) >> 1)
	if b > 0 && a > maxInt64-b {
		return maxInt64
	}
	return a + b
}

// recordRelease — satu-satunya jalur accounting cair ke penjual.
func recordRelease(tx *Transaction) {
	tx.Status = txReleased
	feesCollected = addSaturating(feesCollected, tx.FeeUgnot)
	totalFees = addSaturating(totalFees, tx.FeeUgnot)
	totalVolume = addSaturating(totalVolume, tx.AmountUgnot)
	if escrowHeld >= tx.AmountUgnot {
		escrowHeld -= tx.AmountUgnot
	} else {
		escrowHeld = 0
	}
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
		panic("ClaimAdmin is only allowed via a direct user call")
	}
	if cur.Previous().Address() != designatedAdmin {
		panic("only the designated admin may claim admin")
	}
	if adminClaimed {
		panic("admin already claimed")
	}
	admin = designatedAdmin
	adminClaimed = true
}

// mustAdmin — panik kalau pemanggil bukan admin.
func mustAdmin(cur realm) {
	if !adminClaimed {
		panic("admin not claimed yet")
	}
	if cur.Previous().Address() != admin {
		panic("only the marketplace admin may do this")
	}
}

// mustListing — panik kalau listing tidak ada.
func mustListing(id int) *Listing {
	l, ok := listings[id]
	if !ok || l == nil {
		panic("listing not found")
	}
	return l
}

// mustTx — panik kalau transaksi tidak ada.
func mustTx(id int) *Transaction {
	tx, ok := transactions[id]
	if !ok || tx == nil {
		panic("transaction not found")
	}
	return tx
}

// mustDispute — panik kalau dispute tidak ada.
func mustDispute(id int) *Dispute {
	d, ok := disputes[id]
	if !ok || d == nil {
		panic("dispute not found")
	}
	return d
}

// CreateListing — daftarkan realm buat dijual. Status awal aktif,
// belum terverifikasi. Harga harus > 0, judul/deskripsi/path wajib isi,
// path harus realm Gno (gno.land/r/...).
func CreateListing(cur realm, realmPath, title, description, category string, priceUgnot int64) int {
	if !cur.Previous().IsUserCall() {
		panic("CreateListing is only allowed via a direct user call")
	}
	realmPath = strings.TrimSpace(realmPath)
	title = strings.TrimSpace(title)
	description = strings.TrimSpace(description)
	category = strings.ToLower(strings.TrimSpace(category))
	if priceUgnot <= 0 {
		panic("price must be more than 0 ugnot")
	}
	if priceUgnot > maxPriceUgnot {
		panic("price exceeds the maximum limit")
	}
	if len(title) > maxTitleLen || len(description) > maxDescLen ||
		len(category) > maxCategoryLen || len(realmPath) > maxPathLen {
		panic("listing input too long")
	}
	if title == "" {
		panic("title must not be empty")
	}
	if description == "" {
		panic("description must not be empty")
	}
	if realmPath == "" {
		panic("realm path must not be empty")
	}
	if !validRealmPath(realmPath) {
		panic("realm path must be a valid gno.land/r/<namespace>/<name> path")
	}
	if category == "" {
		panic("category must not be empty")
	}
	seller := cur.Previous().Address()
	// Namespace alamat (gno.land/r/g1.../...) hanya boleh dilisting
	// pemilik namespace itu sendiri — cegah jual realm orang lain.
	// Namespace nama (gno.land/r/demo/...) tidak bisa dibuktikan
	// kepemilikannya di dalam realm; itu tugas verifikasi admin.
	if ns := realmNamespace(realmPath); isAddressLike(ns) && address(ns) != seller {
		panic("realm address namespace does not belong to the seller")
	}
	// Satu path hanya boleh punya satu listing aktif — cegah realm
	// yang sama dijual dua kali bersamaan.
	for _, id := range listingIDs {
		l := listings[id]
		if l.RealmPath != realmPath {
			continue
		}
		if l.Status == listingActive {
			panic("an active listing already exists for this realm path")
		}
		if l.Status == listingSold && l.Seller == seller {
			panic("this seller has already sold this realm path")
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
		Category:    category,
		PriceUgnot:  priceUgnot,
		Verified:    false,
		Status:      listingActive,
	}
	listingIDs = append(listingIDs, id)
	chain.Emit("ListingCreated", "listingID", strconv.Itoa(id), "seller", seller.String(), "realmPath", realmPath, "priceUgnot", strconv.FormatInt(priceUgnot, 10))
	return id
}

// validRealmPath — path realm kanonis: namespace + nama, tanpa spasi,
// segmen kosong, atau traversal.
func validRealmPath(path string) bool {
	if !strings.HasPrefix(path, "gno.land/r/") {
		return false
	}
	rest := path[len("gno.land/r/"):]
	parts := strings.Split(rest, "/")
	if len(parts) < 2 {
		return false
	}
	for _, part := range parts {
		if part == "" || part == "." || part == ".." {
			return false
		}
		for _, ch := range part {
			if ch <= ' ' || ch == 127 {
				return false
			}
		}
	}
	return true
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

func copyVerifyRequest(r *VerificationRequest) *VerificationRequest {
	if r == nil {
		return nil
	}
	c := *r
	return &c
}

// Listings — semua listing, urut dibuat.
func copyOffer(o *Offer) *Offer { c := *o; return &c }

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
	cat := strings.ToLower(strings.TrimSpace(category))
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
	cat := strings.ToLower(strings.TrimSpace(category))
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

// FeesCollected — fee cair yang belum ditarik admin (kompatibilitas).
func FeesCollected() int64 {
	return feesCollected
}

// FeesAwaitingWithdrawal — nama eksplisit untuk FeesCollected.
func FeesAwaitingWithdrawal() int64 { return feesCollected }

// TotalFeesCollected — total fee sepanjang umur marketplace.
func TotalFeesCollected() int64 { return totalFees }

// TotalVolume — total ugnot dari transaksi yang cair (released).
func TotalVolume() int64 {
	return totalVolume
}

// TotalListings — jumlah listing yang pernah dibuat.
func TotalListings() int {
	return len(listingIDs)
}

// SoldCount — jumlah listing yang sudah terjual.
func SoldCount() int { return soldCount }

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
func EscrowHeld() int64 { return escrowHeld }

// RequestVerification — seller queues an active, unverified listing
// for the admin check. One pending request per listing; the queue is
// public (Render `verification-queue`) so verification work is visible
// instead of happening in private messages.
func reservationActive(l *Listing) bool {
	return l.ReservedBuyer != "" && time.Now().Unix() < l.ReservedUntilUnix
}

func mustOffer(id int) *Offer {
	o, ok := offers[id]
	if !ok || o == nil {
		panic("offer not found")
	}
	return o
}

// MakeOffer — buyer bids on an active listing. One pending offer per
// buyer per listing; offers expire after 7 days. No funds move here.
func MakeOffer(cur realm, listingID int, amountUgnot int64, message string) int {
	if !cur.Previous().IsUserCall() {
		panic("MakeOffer is only allowed via a direct user call")
	}
	l := mustListing(listingID)
	if l.Status != listingActive {
		panic("only an active listing can receive offers")
	}
	buyer := cur.Previous().Address()
	if buyer == l.Seller {
		panic("seller cannot offer on their own listing")
	}
	if amountUgnot <= 0 {
		panic("offer amount must be more than 0 ugnot")
	}
	if amountUgnot > maxPriceUgnot {
		panic("offer amount exceeds the maximum limit")
	}
	if len(message) > maxNoteLen {
		panic("offer message too long")
	}
	for _, id := range offerIDs {
		o := offers[id]
		if o.ListingID == listingID && o.Buyer == buyer && o.Status == offerPending && time.Now().Unix() < o.ExpiresUnix {
			panic("a pending offer from this buyer already exists for this listing")
		}
	}
	nextOfferID++
	id := nextOfferID
	offers[id] = &Offer{ID: id, ListingID: listingID, Buyer: buyer, AmountUgnot: amountUgnot, Message: strings.TrimSpace(message), Status: offerPending, ExpiresUnix: time.Now().Unix() + offerExpirySeconds}
	offerIDs = append(offerIDs, id)
	chain.Emit("OfferMade", "offerID", strconv.Itoa(id), "listingID", strconv.Itoa(listingID), "buyer", buyer.String(), "amountUgnot", strconv.FormatInt(amountUgnot, 10))
	return id
}

// WithdrawOffer — buyer retracts a pending offer.
func WithdrawOffer(cur realm, offerID int) {
	if !cur.Previous().IsUserCall() {
		panic("WithdrawOffer is only allowed via a direct user call")
	}
	o := mustOffer(offerID)
	if cur.Previous().Address() != o.Buyer {
		panic("only the buyer who made this offer can withdraw it")
	}
	if o.Status != offerPending {
		panic("only a pending offer can be withdrawn")
	}
	o.Status = offerWithdrawn
	chain.Emit("OfferWithdrawn", "offerID", strconv.Itoa(offerID))
}

// RejectOffer — seller declines a pending offer.
func RejectOffer(cur realm, offerID int) {
	if !cur.Previous().IsUserCall() {
		panic("RejectOffer is only allowed via a direct user call")
	}
	o := mustOffer(offerID)
	l := mustListing(o.ListingID)
	if cur.Previous().Address() != l.Seller {
		panic("only the seller of this listing can reject offers")
	}
	if o.Status != offerPending {
		panic("only a pending offer can be rejected")
	}
	o.Status = offerRejected
	chain.Emit("OfferRejected", "offerID", strconv.Itoa(offerID))
}

// AcceptOffer — seller accepts a pending, unexpired offer: the listing
// price becomes the offer amount and the listing is reserved for that
// buyer for 3 days. Other pending offers are rejected. Funds still
// move only when the reserved buyer calls Buy with exact send.
func AcceptOffer(cur realm, offerID int) {
	if !cur.Previous().IsUserCall() {
		panic("AcceptOffer is only allowed via a direct user call")
	}
	o := mustOffer(offerID)
	l := mustListing(o.ListingID)
	if cur.Previous().Address() != l.Seller {
		panic("only the seller of this listing can accept offers")
	}
	if l.Status != listingActive {
		panic("only an active listing can accept an offer")
	}
	if o.Status != offerPending {
		panic("only a pending offer can be accepted")
	}
	if time.Now().Unix() >= o.ExpiresUnix {
		panic("offer has expired")
	}
	if reservationActive(l) {
		panic("listing is already reserved for an accepted offer")
	}
	o.Status = offerAccepted
	l.PriceUgnot = o.AmountUgnot
	l.ReservedBuyer = o.Buyer
	l.ReservedUntilUnix = time.Now().Unix() + reservationSeconds
	l.AcceptedOfferID = o.ID
	for _, id := range offerIDs {
		other := offers[id]
		if other.ListingID == l.ID && other.ID != o.ID && other.Status == offerPending {
			other.Status = offerRejected
		}
	}
	chain.Emit("OfferAccepted", "offerID", strconv.Itoa(offerID), "listingID", strconv.Itoa(l.ID), "buyer", o.Buyer.String(), "amountUgnot", strconv.FormatInt(o.AmountUgnot, 10))
}

// OffersForListing — all offers on one listing (copies, oldest first).
func OffersForListing(listingID int) []*Offer {
	out := []*Offer{}
	for _, id := range offerIDs {
		if offers[id].ListingID == listingID {
			out = append(out, copyOffer(offers[id]))
		}
	}
	return out
}

func GetOffer(id int) *Offer {
	o, ok := offers[id]
	if !ok || o == nil {
		return nil
	}
	return copyOffer(o)
}

func RequestVerification(cur realm, listingID int, message string) int {
	if !cur.Previous().IsUserCall() {
		panic("RequestVerification is only allowed via a direct user call")
	}
	l := mustListing(listingID)
	if cur.Previous().Address() != l.Seller {
		panic("only the seller of this listing can request verification")
	}
	if l.Status != listingActive {
		panic("only an active listing can request verification")
	}
	if l.Verified {
		panic("listing is already verified")
	}
	if len(message) > maxNoteLen {
		panic("verification request message too long")
	}
	for _, id := range verifyReqIDs {
		r := verifyRequests[id]
		if r.ListingID == listingID && r.Pending {
			panic("a verification request is already pending for this listing")
		}
	}
	nextVerifyReqID++
	id := nextVerifyReqID
	verifyRequests[id] = &VerificationRequest{ID: id, ListingID: listingID, Seller: l.Seller, Message: strings.TrimSpace(message), Pending: true}
	verifyReqIDs = append(verifyReqIDs, id)
	chain.Emit("VerificationRequested", "requestID", strconv.Itoa(id), "listingID", strconv.Itoa(listingID))
	return id
}

// PendingVerificationRequests — the public verification queue (copies).
func PendingVerificationRequests() []*VerificationRequest {
	out := []*VerificationRequest{}
	for _, id := range verifyReqIDs {
		if verifyRequests[id].Pending {
			out = append(out, copyVerifyRequest(verifyRequests[id]))
		}
	}
	return out
}

// UpdatePrice — seller reprices an active listing. Sold/cancelled
// listings are frozen; escrow always snapshots the price at Buy, so a
// price change can never alter a funded transaction.
func UpdatePrice(cur realm, listingID int, newPriceUgnot int64) {
	if !cur.Previous().IsUserCall() {
		panic("UpdatePrice is only allowed via a direct user call")
	}
	l := mustListing(listingID)
	if cur.Previous().Address() != l.Seller {
		panic("only the seller of this listing can update its price")
	}
	if l.Status != listingActive {
		panic("only an active listing can be repriced")
	}
	if newPriceUgnot <= 0 {
		panic("price must be more than 0 ugnot")
	}
	if newPriceUgnot > maxPriceUgnot {
		panic("price exceeds the maximum limit")
	}
	if reservationActive(l) {
		panic("listing is reserved for an accepted offer and cannot be repriced")
	}
	if newPriceUgnot == l.PriceUgnot {
		panic("new price must differ from the current price")
	}
	l.PriceUgnot = newPriceUgnot
	chain.Emit("ListingPriceUpdated", "listingID", strconv.Itoa(listingID), "priceUgnot", strconv.FormatInt(newPriceUgnot, 10))
}

// ListingsBySellerPage — one seller's listings, paginated (storefront).
func ListingsBySellerPage(seller address, offset, limit int) ([]*Listing, bool) {
	offset, limit = clampPage(offset, limit)
	out := []*Listing{}
	seen := 0
	for _, id := range listingIDs {
		if listings[id].Seller != seller {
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

// AuditTotals — invariant check anyone can run: the sum of open
// escrow/disputed transactions must equal the EscrowHeld counter.
// Read-only; scans transactions, so it is an audit tool, not a hot path.
func AuditTotals() (openEscrowSum int64, escrowHeldCounter int64, consistent bool) {
	for _, id := range transactionIDs {
		tx := transactions[id]
		if tx.Status == txEscrow || tx.Status == txDisputed {
			openEscrowSum = addSaturating(openEscrowSum, tx.AmountUgnot)
		}
	}
	return openEscrowSum, escrowHeld, openEscrowSum == escrowHeld
}

// ListingsByPricePage — active listings in a price range, paginated.
func ListingsByPricePage(minPrice, maxPrice int64, offset, limit int) ([]*Listing, bool) {
	offset, limit = clampPage(offset, limit)
	out := []*Listing{}
	if maxPrice < minPrice {
		return out, false
	}
	seen := 0
	for _, id := range listingIDs {
		l := listings[id]
		if l.Status != listingActive || l.PriceUgnot < minPrice || l.PriceUgnot > maxPrice {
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

// RevokeVerification — admin removes a verification mark (e.g. the
// realm changed after checking). Seller may request verification again.
func RevokeVerification(cur realm, id int) {
	mustAdmin(cur)
	l := mustListing(id)
	if l.Status != listingActive {
		panic("only an active listing can have verification revoked")
	}
	if !l.Verified {
		panic("listing is not verified")
	}
	l.Verified = false
	l.VerifyNote = ""
	chain.Emit("ListingVerificationRevoked", "listingID", strconv.Itoa(id))
}

// MarkDelivered — seller records that off-chain handover is done.
// This does not release funds: buyer still confirms, disputes, or the
// disclosed deadline applies. It gives disputes a timestamped record.
func MarkDelivered(cur realm, txID int, note string) {
	if !cur.Previous().IsUserCall() {
		panic("MarkDelivered is only allowed via a direct user call")
	}
	tx := mustTx(txID)
	if cur.Previous().Address() != tx.Seller {
		panic("only the seller of this transaction can mark delivery")
	}
	if tx.Status != txEscrow {
		panic("delivery can only be marked while funds are held in escrow")
	}
	if tx.DeliveredUnix != 0 {
		panic("delivery already marked")
	}
	if time.Now().Unix() >= tx.DeadlineUnix {
		panic("escrow deadline has passed; delivery can no longer be marked")
	}
	if strings.TrimSpace(note) == "" {
		panic("delivery note must not be empty")
	}
	if len(note) > maxNoteLen {
		panic("delivery note too long")
	}
	tx.DeliveredUnix = time.Now().Unix()
	tx.DeliveryNote = strings.TrimSpace(note)
	chain.Emit("DeliveryMarked", "transactionID", strconv.Itoa(txID))
}

// VerifyListing — admin menandai listing terverifikasi + catatan hasil
// ceknya (path live di Onyx, fungsi yang dijanjikan ada). Ceknya manual
// oleh admin — realm tidak bisa fetch HTTP sendiri.
func VerifyListing(cur realm, id int, note string) {
	mustAdmin(cur)
	l := mustListing(id)
	// Verifikasi adalah sinyal sebelum beli; badge tidak boleh
	// ditambah/diubah sesudah listing terjual atau dibatalkan.
	if l.Status != listingActive {
		panic("only an active listing can be verified")
	}
	if l.Verified {
		panic("listing is already verified")
	}
	if strings.TrimSpace(note) == "" {
		panic("verification note must not be empty")
	}
	if len(note) > maxNoteLen {
		panic("verification note too long")
	}
	l.Verified = true
	l.VerifyNote = strings.TrimSpace(note)
	for _, rid := range verifyReqIDs {
		if verifyRequests[rid].ListingID == id {
			verifyRequests[rid].Pending = false
		}
	}
	chain.Emit("ListingVerified", "listingID", strconv.Itoa(id))
}

// Buy — beli listing. Pembeli kirim tepat harga (1 koin ugnot) lewat
// -send; dana ditahan escrow di realm. Listing langsung jadi terjual,
// jadi tidak bisa dibeli dua kali. Cuma direct user call yang diterima
// — kalau lewat realm lain, OriginSend-nya tidak bisa dipercaya.
func Buy(cur realm, listingID int) int {
	if !cur.Previous().IsUserCall() {
		panic("Buy is only allowed via a direct user call")
	}
	l := mustListing(listingID)
	if l.Status != listingActive {
		panic("listing is not active or already sold")
	}
	buyer := cur.Previous().Address()
	if buyer == l.Seller {
		panic("seller cannot buy their own listing")
	}
	if reservationActive(l) && buyer != l.ReservedBuyer {
		panic("listing is reserved for the buyer whose offer was accepted")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != "ugnot" || sent[0].Amount != l.PriceUgnot {
		panic("send exactly " + strconv.FormatInt(l.PriceUgnot, 10) + " ugnot")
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
	for _, rid := range verifyReqIDs {
		if verifyRequests[rid].ListingID == listingID {
			verifyRequests[rid].Pending = false
		}
	}
	for _, oid := range offerIDs {
		if offers[oid].ListingID == listingID && offers[oid].Status == offerPending {
			offers[oid].Status = offerRejected
		}
	}
	soldCount++
	escrowHeld = addSaturating(escrowHeld, l.PriceUgnot)
	chain.Emit("EscrowFunded", "transactionID", strconv.Itoa(id), "listingID", strconv.Itoa(listingID), "buyer", buyer.String(), "amountUgnot", strconv.FormatInt(l.PriceUgnot, 10))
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
		panic("transaction is not in escrow (already settled or disputed)")
	}
	if cur.Previous().Address() != tx.Buyer {
		panic("only the buyer of this transaction can confirm receipt")
	}
	// Ubah state dulu, baru transfer.
	recordRelease(tx)
	payOut(cur, tx.Seller, tx.AmountUgnot-tx.FeeUgnot)
	chain.Emit("EscrowReleased", "transactionID", strconv.Itoa(tx.ID), "seller", tx.Seller.String(), "amountUgnot", strconv.FormatInt(tx.AmountUgnot-tx.FeeUgnot, 10), "feeUgnot", strconv.FormatInt(tx.FeeUgnot, 10))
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
		panic("transaction is not in escrow (already settled or disputed)")
	}
	if time.Now().Unix() < tx.DeadlineUnix {
		panic("escrow deadline has not passed yet")
	}
	// Ubah state dulu, baru transfer (CEI, sama seperti ConfirmReceipt).
	recordRelease(tx)
	payOut(cur, tx.Seller, tx.AmountUgnot-tx.FeeUgnot)
	chain.Emit("EscrowReleased", "transactionID", strconv.Itoa(tx.ID), "seller", tx.Seller.String(), "amountUgnot", strconv.FormatInt(tx.AmountUgnot-tx.FeeUgnot, 10), "feeUgnot", strconv.FormatInt(tx.FeeUgnot, 10))
}

// CancelListing — penjual batalkan listing-nya, cuma boleh sebelum ada
// pembeli (listing masih aktif). Kalau sudah terjual, batalnya cuma
// lewat dispute/refund.
func CancelListing(cur realm, id int) {
	l := mustListing(id)
	if cur.Previous().Address() != l.Seller {
		panic("only the seller of this listing can cancel it")
	}
	if l.Status != listingActive {
		panic("listing already sold or cancelled, cannot be cancelled")
	}
	if reservationActive(l) {
		panic("listing is reserved for an accepted offer and cannot be cancelled")
	}
	l.Status = listingCancelled
	for _, oid := range offerIDs {
		if offers[oid].ListingID == id && offers[oid].Status == offerPending {
			offers[oid].Status = offerRejected
		}
	}
	for _, rid := range verifyReqIDs {
		if verifyRequests[rid].ListingID == id {
			verifyRequests[rid].Pending = false
		}
	}
	chain.Emit("ListingCancelled", "listingID", strconv.Itoa(id))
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
	chain.Emit("FeesWithdrawn", "amountUgnot", strconv.FormatInt(amount, 10))
	return amount
}

// AddReview — kasih rating 1-5 + komentar setelah transaksi selesai
// (cair atau refund). Satu review per pihak per transaksi.
func AddReview(cur realm, txID int, rating int, comment string) int {
	tx := mustTx(txID)
	if tx.Status != txReleased && tx.Status != txRefunded {
		panic("reviews are only allowed after the transaction settles (released or refunded)")
	}
	reviewer := cur.Previous().Address()
	if reviewer != tx.Buyer && reviewer != tx.Seller {
		panic("only the buyer or seller of this transaction can leave a review")
	}
	if rating < 1 || rating > 5 {
		panic("rating must be between 1 and 5")
	}
	if len(comment) > maxCommentLen {
		panic("review comment too long")
	}
	for _, id := range reviewIDs {
		r := reviews[id]
		if r.TransactionID == txID && r.Reviewer == reviewer {
			panic("one review per party per transaction")
		}
	}
	nextReviewID++
	id := nextReviewID
	reviews[id] = &Review{
		ID:            id,
		TransactionID: txID,
		Reviewer:      reviewer,
		Rating:        rating,
		Comment:       strings.TrimSpace(comment),
	}
	reviewIDs = append(reviewIDs, id)
	chain.Emit("ReviewAdded", "reviewID", strconv.Itoa(id), "transactionID", strconv.Itoa(txID), "rating", strconv.Itoa(rating))
	return id
}

// OpenDispute — pembeli buka dispute kalau realm tidak sesuai deskripsi.
// Dana tetap ditahan, transaksi jadi berstatus dispute sampai admin
// memutuskan.
func OpenDispute(cur realm, txID int, reason string) int {
	tx := mustTx(txID)
	if tx.Status != txEscrow {
		panic("a dispute can only be opened while funds are held in escrow")
	}
	if cur.Previous().Address() != tx.Buyer {
		panic("only the buyer of this transaction can open a dispute")
	}
	if time.Now().Unix() >= tx.DeadlineUnix {
		panic("escrow deadline has passed; disputes must be opened before the deadline")
	}
	if strings.TrimSpace(reason) == "" {
		panic("dispute reason must not be empty")
	}
	if len(reason) > maxDisputeLen {
		panic("dispute reason too long")
	}
	// Satu dispute terbuka per transaksi sudah dijamin cek status di
	// atas: selama dispute terbuka, tx berstatus disputed, bukan escrow.
	nextDisputeID++
	id := nextDisputeID
	disputes[id] = &Dispute{
		ID:            id,
		TransactionID: txID,
		Reporter:      tx.Buyer,
		Reason:        strings.TrimSpace(reason),
		Status:        disputeOpen,
	}
	disputeIDs = append(disputeIDs, id)
	tx.Status = txDisputed
	chain.Emit("DisputeOpened", "disputeID", strconv.Itoa(id), "transactionID", strconv.Itoa(txID))
	return id
}

// RespondDispute — penjual jawab dispute yang terbuka.
func RespondDispute(cur realm, disputeID int, response string) {
	d := mustDispute(disputeID)
	if d.Status != disputeOpen {
		panic("dispute already resolved")
	}
	tx := mustTx(d.TransactionID)
	if cur.Previous().Address() != tx.Seller {
		panic("only the seller of this transaction can respond to the dispute")
	}
	if strings.TrimSpace(response) == "" {
		panic("dispute response must not be empty")
	}
	if len(response) > maxDisputeLen {
		panic("dispute response too long")
	}
	if d.SellerResponse != "" {
		panic("dispute already answered by the seller")
	}
	d.SellerResponse = strings.TrimSpace(response)
	chain.Emit("DisputeResponded", "disputeID", strconv.Itoa(disputeID))
}

// ResolveDispute — admin putuskan dispute. refundBuyer=true: dana penuh
// balik ke pembeli (fee tidak dipotong). false: dana cair ke penjual
// dikurangi fee, seperti konfirmasi biasa.
func ResolveDispute(cur realm, disputeID int, refundBuyer bool) {
	mustAdmin(cur)
	d := mustDispute(disputeID)
	if d.Status != disputeOpen {
		panic("dispute already resolved")
	}
	tx := mustTx(d.TransactionID)
	if tx.Status != txDisputed {
		panic("transaction is not in disputed status")
	}
	// Putuskan dulu, baru transfer.
	d.Status = disputeResolved
	d.Refunded = refundBuyer
	if refundBuyer {
		tx.Status = txRefunded
		if escrowHeld >= tx.AmountUgnot {
			escrowHeld -= tx.AmountUgnot
		} else {
			escrowHeld = 0
		}
		payOut(cur, tx.Buyer, tx.AmountUgnot)
		chain.Emit("EscrowRefunded", "transactionID", strconv.Itoa(tx.ID), "buyer", tx.Buyer.String(), "amountUgnot", strconv.FormatInt(tx.AmountUgnot, 10))
		return
	}
	recordRelease(tx)
	payOut(cur, tx.Seller, tx.AmountUgnot-tx.FeeUgnot)
	chain.Emit("EscrowReleased", "transactionID", strconv.Itoa(tx.ID), "seller", tx.Seller.String(), "amountUgnot", strconv.FormatInt(tx.AmountUgnot-tx.FeeUgnot, 10), "feeUgnot", strconv.FormatInt(tx.FeeUgnot, 10))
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
		return "Active"
	case listingSold:
		return "Sold"
	case listingCancelled:
		return "Cancelled"
	}
	return s
}

// txStatusLabel — label status transaksi buat Render.
func txStatusLabel(s string) string {
	switch s {
	case txEscrow:
		return "Held in escrow"
	case txReleased:
		return "Released to seller"
	case txRefunded:
		return "Refunded to buyer"
	case txDisputed:
		return "Disputed — funds held"
	}
	return s
}

// verifyLabel — label verifikasi buat tabel.
func verifyLabel(l *Listing) string {
	if l.Verified {
		return "Verified"
	}
	return "Not verified"
}

// Render — halaman realm di gnoweb. Rute:
// "" = beranda halaman 1, "page/<n>", "listing/<id>", "tx/<id>",
// "user/<address>", "stats", "guide".
func Render(path string) string {
	switch {
	case path == "":
		return renderHome(1)
	case strings.HasPrefix(path, "page/"):
		n, err := strconv.Atoi(path[len("page/"):])
		if err != nil || n < 1 {
			return "# Page not found\n\nInvalid page number.\n"
		}
		return renderHome(n)
	case path == "active":
		return renderFiltered("Active listings", func(l *Listing) bool { return l.Status == listingActive })
	case path == "verified":
		return renderFiltered("Verified listings", func(l *Listing) bool { return l.Status == listingActive && l.Verified })
	case strings.HasPrefix(path, "category/"):
		cat := strings.ToLower(strings.TrimSpace(path[len("category/"):]))
		return renderFiltered("Category: "+cat, func(l *Listing) bool { return strings.ToLower(l.Category) == cat })
	case strings.HasPrefix(path, "seller/"):
		return renderSeller(path[len("seller/"):])
	case strings.HasPrefix(path, "price/"):
		parts := strings.Split(path[len("price/"):], "-")
		if len(parts) != 2 {
			return "# Price filter\n\nUse `price/<min>-<max>` in ugnot.\n"
		}
		minP, err1 := strconv.ParseInt(parts[0], 10, 64)
		maxP, err2 := strconv.ParseInt(parts[1], 10, 64)
		if err1 != nil || err2 != nil || minP < 0 || maxP < minP {
			return "# Price filter\n\nUse `price/<min>-<max>` in ugnot.\n"
		}
		return renderFiltered("Active listings "+parts[0]+"-"+parts[1]+" ugnot", func(l *Listing) bool {
			return l.Status == listingActive && l.PriceUgnot >= minP && l.PriceUgnot <= maxP
		})
	case path == "lifecycle":
		return renderLifecycle()
	case strings.HasPrefix(path, "offers/"):
		id, err := strconv.Atoi(path[len("offers/"):])
		if err != nil {
			return "# Offers not found\n\nInvalid listing ID.\n"
		}
		return renderOffers(id)
	case path == "verification-queue":
		return renderVerificationQueue()
	case path == "stats":
		return renderStats()
	case path == "guide":
		return renderGuide()
	case strings.HasPrefix(path, "listing/"):
		id, err := strconv.Atoi(path[len("listing/"):])
		if err != nil {
			return "# Listing not found\n\nInvalid listing ID.\n"
		}
		return renderListing(id)
	case strings.HasPrefix(path, "tx/"):
		id, err := strconv.Atoi(path[len("tx/"):])
		if err != nil {
			return "# Transaction not found\n\nInvalid transaction ID.\n"
		}
		return renderTx(id)
	case strings.HasPrefix(path, "user/"):
		return renderUser(path[len("user/"):])
	default:
		return "# RealmBazaar\n\nUnknown route: " + escCell(path) + "\n\nAvailable routes: home (empty), `page/<n>`, `active`, `verified`, `category/<name>`, `seller/<address>`, `price/<min>-<max>`, `verification-queue`, `offers/<listing-id>`, `lifecycle`, `listing/<id>`, `tx/<id>`, `user/<address>`, `stats`, `guide`.\n"
	}
}

// renderHome — daftar listing satu halaman (pageSize per halaman,
// halaman 1 = rute kosong) + angka ringkas. Output dibatasi ukuran
// halaman, bukan jumlah seluruh listing.
func renderHome(page int) string {
	out := "# RealmBazaar\n\n"
	out += "A marketplace for finished Gno realms — the payment is held in escrow until the buyer confirms. Fee " + strconv.Itoa(feePercent) + "% of the price, deducted when the funds are released.\n\n"
	out += "Total listings: " + strconv.Itoa(TotalListings()) + " · Sold: " + strconv.Itoa(SoldCount()) + " · Released volume: " + strconv.FormatInt(totalVolume, 10) + " ugnot · Fees awaiting withdrawal: " + strconv.FormatInt(feesCollected, 10) + " ugnot · Held in escrow: " + strconv.FormatInt(EscrowHeld(), 10) + " ugnot\n\n"
	out += "## Listings\n\n"
	if len(listingIDs) == 0 {
		out += "No listings yet. Sellers can create one with `CreateListing` — see `guide`.\n"
		return out
	}
	totalPages := (len(listingIDs) + pageSize - 1) / pageSize
	if page > totalPages {
		out += "Page " + strconv.Itoa(page) + " does not exist — there are " + strconv.Itoa(totalPages) + " pages in total. Open the home page (empty route) for page 1.\n"
		return out
	}
	// Beranda menampilkan listing terbaru dulu; getter ListingsPage
	// tetap urut dibuat untuk pemanggil programatik.
	start := len(listingIDs) - (page-1)*pageSize
	end := start - pageSize
	if end < 0 {
		end = 0
	}
	hasMore := end > 0
	pageListings := []*Listing{}
	for i := start - 1; i >= end; i-- {
		pageListings = append(pageListings, copyListing(listings[listingIDs[i]]))
	}
	out += "| ID | Title | Price | Status | Verification | Seller |\n| --- | --- | --- | --- | --- | --- |\n"
	for _, l := range pageListings {
		out += "| " + strconv.Itoa(l.ID) + " | " + escCell(l.Title) + " | " + strconv.FormatInt(l.PriceUgnot, 10) + " ugnot | " + listingStatusLabel(l.Status) + " | " + verifyLabel(l) + " | " + escCell(l.Seller.String()) + " |\n"
	}
	out += "\nPage " + strconv.Itoa(page) + " of " + strconv.Itoa(totalPages) + "."
	if page > 1 {
		out += " Previous: `page/" + strconv.Itoa(page-1) + "`."
	}
	if hasMore {
		out += " Next: `page/" + strconv.Itoa(page+1) + "`."
	}
	out += "\n"
	out += "\nOpen a listing: `listing/<id>`. Unverified listings can still be bought, but check the realm path yourself before paying — admin verification is not a guarantee that a realm is 100% safe.\n"
	out += "\nSee also: `active` · `verified` · `category/<name>` · `seller/<address>` · `price/<min>-<max>` · `verification-queue` · `user/<address>` (your open escrows) · `stats` · `guide`.\n"
	return out
}

// renderListing — detail satu listing + fee + riwayat transaksinya.
func renderListing(id int) string {
	l := GetListing(id)
	if l == nil {
		return "# Listing not found\n\nThere is no listing with ID " + strconv.Itoa(id) + ".\n"
	}
	out := "# " + escCell(l.Title) + "\n\n"
	out += "- Realm path: `" + escCell(l.RealmPath) + "`\n"
	out += "- Seller: " + escCell(l.Seller.String()) + "\n"
	rel, ref, rc, rs := SellerReputation(l.Seller)
	out += "- Seller reputation: " + strconv.Itoa(rel) + " released, " + strconv.Itoa(ref) + " refunded"
	if rc > 0 {
		out += ", buyer rating " + strconv.Itoa(rs) + "/" + strconv.Itoa(rc*5) + " from " + strconv.Itoa(rc) + " reviews"
	}
	out += "\n"
	out += "- Category: " + escCell(l.Category) + "\n"
	out += "- Price: " + strconv.FormatInt(l.PriceUgnot, 10) + " ugnot\n"
	out += "- Marketplace fee (" + strconv.Itoa(feePercent) + "%): " + strconv.FormatInt(FeeFor(l.PriceUgnot), 10) + " ugnot — deducted on release; the seller receives " + strconv.FormatInt(l.PriceUgnot-FeeFor(l.PriceUgnot), 10) + " ugnot\n"
	out += "- Status: " + listingStatusLabel(l.Status) + "\n"
	if l.Verified {
		out += "- Verification: Verified — an admin checked this realm path is live and the promised functions exist.\n"
		if l.VerifyNote != "" {
			out += "- Verification note: " + escCell(l.VerifyNote) + "\n"
		}
	} else {
		out += "- Verification: Not verified — an admin has not checked this realm path yet. Do not rush to buy; open the realm path and read the code yourself first. This mark does not mean the listing is fake, only that it has not been checked yet.\n"
	}
	if reservationActive(l) {
		out += "- Reserved for the accepted-offer buyer until unix " + strconv.FormatInt(l.ReservedUntilUnix, 10) + "; only that buyer can buy before then.\n"
	}
	out += "- Offers: " + strconv.Itoa(len(OffersForListing(l.ID))) + " (see `offers/" + strconv.Itoa(l.ID) + "`; bid with `MakeOffer`)\n"
	out += "\n## Description\n\n" + escText(l.Description) + "\n"
	out += "\n## How to buy\n\n"
	out += "Call `Buy` with `-send` set to exactly " + strconv.FormatInt(l.PriceUgnot, 10) + "ugnot. The funds are held in escrow in this realm until you call `ConfirmReceipt` — or open a dispute with `OpenDispute` if the realm is not as described. The escrow deadline is 14 days after purchase: after that, with no confirmation and no dispute, the funds are released to the seller.\n"
	txs := TransactionsForListing(l.ID)
	if len(txs) == 0 {
		out += "\nNo transactions for this listing yet.\n"
		return out
	}
	out += "\n## Transactions for this listing\n\n"
	out += "| ID | Buyer | Amount | Status |\n| --- | --- | --- | --- |\n"
	for _, tx := range txs {
		out += "| " + strconv.Itoa(tx.ID) + " | " + escCell(tx.Buyer.String()) + " | " + strconv.FormatInt(tx.AmountUgnot, 10) + " ugnot | " + txStatusLabel(tx.Status) + " |\n"
	}
	return out
}

// renderTx — detail satu transaksi + dispute + review-nya.
func renderTx(id int) string {
	tx := GetTransaction(id)
	if tx == nil {
		return "# Transaction not found\n\nThere is no transaction with ID " + strconv.Itoa(id) + ".\n"
	}
	l := GetListing(tx.ListingID)
	title := "?"
	if l != nil {
		title = l.Title
	}
	out := "# Transaction " + strconv.Itoa(tx.ID) + " — " + escCell(title) + "\n\n"
	out += "- Status: " + txStatusLabel(tx.Status) + "\n"
	out += "- Buyer: " + escCell(tx.Buyer.String()) + "\n"
	out += "- Seller: " + escCell(tx.Seller.String()) + "\n"
	out += "- Amount: " + strconv.FormatInt(tx.AmountUgnot, 10) + " ugnot\n"
	if tx.Status == txEscrow {
		out += "- Escrow deadline (unix): " + strconv.FormatInt(tx.DeadlineUnix, 10) + " — after that deadline, if the buyer has neither confirmed nor opened a dispute, the funds are released to the seller via `ClaimEscrowTimeout`. Opening a dispute freezes the deadline.\n"
	}
	out += "- Marketplace fee (" + strconv.Itoa(feePercent) + "%): " + strconv.FormatInt(tx.FeeUgnot, 10) + " ugnot\n"
	if tx.DeliveredUnix != 0 {
		out += "- Seller marked delivery (unix): " + strconv.FormatInt(tx.DeliveredUnix, 10) + " — " + escCell(tx.DeliveryNote) + ". Funds still release only on buyer confirmation, dispute settlement, or the deadline.\n"
	}
	if tx.Status == txReleased {
		out += "- Seller received: " + strconv.FormatInt(tx.AmountUgnot-tx.FeeUgnot, 10) + " ugnot\n"
	}
	for _, did := range disputeIDs {
		d := disputes[did]
		if d.TransactionID == tx.ID {
			out += "\n## Dispute " + strconv.Itoa(d.ID) + "\n\n"
			out += "- Status: " + d.Status + "\n"
			out += "- Buyer's reason: " + escCell(d.Reason) + "\n"
			if d.SellerResponse != "" {
				out += "- Seller's response: " + escCell(d.SellerResponse) + "\n"
			}
			if d.Status == disputeResolved {
				if d.Refunded {
					out += "- Admin decision: full refund to the buyer.\n"
				} else {
					out += "- Admin decision: funds released to the seller.\n"
				}
			}
		}
	}
	revs := ReviewsForTx(tx.ID)
	if len(revs) > 0 {
		out += "\n## Reviews\n\n"
		for _, r := range revs {
			out += "- " + strconv.Itoa(r.Rating) + "/5 by " + escCell(r.Reviewer.String()) + ": " + escCell(r.Comment) + "\n"
		}
	}
	return out
}

// renderUser — escrow terbuka milik satu alamat (sebagai pembeli atau
// penjual), dikelompokkan Active / Disputed / Timed out. Read-only:
// tidak mengubah state, status Timed out diturunkan dari tenggat vs
// waktu blok, sama seperti syarat ClaimEscrowTimeout. Baris dibatasi
// maxPageLimit biar Render tidak membengkak buat alamat super aktif;
// hitungan ringkasnya tetap atas semua escrow terbuka alamat itu.
func renderUser(addr string) string {
	if len(addr) != 40 || !strings.HasPrefix(addr, "g1") {
		return "# User escrows\n\nInvalid address: " + escCell(addr) + "\n\nOpen `user/<address>` with a full g1 address.\n"
	}
	user := address(addr)
	now := time.Now().Unix()
	active, disputed, timedOut := 0, 0, 0
	totalOpen, shown := 0, 0
	rows := ""
	for _, id := range transactionIDs {
		tx := transactions[id]
		if tx.Buyer != user && tx.Seller != user {
			continue
		}
		if tx.Status != txEscrow && tx.Status != txDisputed {
			continue
		}
		totalOpen++
		role := "Buyer"
		if tx.Seller == user {
			role = "Seller"
		}
		label := "Active — held in escrow"
		switch {
		case tx.Status == txDisputed:
			disputed++
			label = "Disputed — funds held"
		case now >= tx.DeadlineUnix:
			timedOut++
			label = "Timed out — releasable to the seller"
		default:
			active++
		}
		if shown < maxPageLimit {
			rows += "| " + strconv.Itoa(tx.ID) + " | " + role + " | " + strconv.FormatInt(tx.AmountUgnot, 10) + " ugnot | " + label + " | " + strconv.FormatInt(tx.DeadlineUnix, 10) + " |\n"
			shown++
		}
	}
	out := "# Escrows for " + escCell(addr) + "\n\n"
	out += "Open escrows: " + strconv.Itoa(totalOpen) + " · Active: " + strconv.Itoa(active) + " · Disputed: " + strconv.Itoa(disputed) + " · Timed out: " + strconv.Itoa(timedOut) + "\n\n"
	if totalOpen == 0 {
		out += "No open escrows for this address.\n"
		return out
	}
	out += "| Tx | Role | Amount | Status | Deadline (unix) |\n| --- | --- | --- | --- | --- |\n" + rows
	if totalOpen > shown {
		out += "\nShowing the first " + strconv.Itoa(shown) + " of " + strconv.Itoa(totalOpen) + " open escrows.\n"
	}
	out += "\nOpen a transaction: `tx/<id>`. A timed-out escrow can be released to the seller with `ClaimEscrowTimeout`; opening a dispute before the deadline freezes it.\n"
	return out
}

// renderFiltered — discovery pages (active / verified / category):
// newest first, bounded to maxPageLimit rows.
func renderFiltered(title string, keep func(*Listing) bool) string {
	out := "# " + escCell(title) + "\n\n"
	rows := ""
	shown, total := 0, 0
	for i := len(listingIDs) - 1; i >= 0; i-- {
		l := listings[listingIDs[i]]
		if !keep(l) {
			continue
		}
		total++
		if shown < maxPageLimit {
			rows += "| " + strconv.Itoa(l.ID) + " | " + escCell(l.Title) + " | " + escCell(l.Category) + " | " + strconv.FormatInt(l.PriceUgnot, 10) + " ugnot | " + listingStatusLabel(l.Status) + " | " + verifyLabel(l) + " | " + escCell(l.Seller.String()) + " |\n"
			shown++
		}
	}
	if total == 0 {
		return out + "No listings match.\n"
	}
	out += strconv.Itoa(total) + " listing(s), newest first.\n\n"
	out += "| ID | Title | Category | Price | Status | Verification | Seller |\n| --- | --- | --- | --- | --- | --- | --- |\n" + rows
	if total > shown {
		out += "\nShowing the newest " + strconv.Itoa(shown) + " of " + strconv.Itoa(total) + ".\n"
	}
	out += "\nOpen a listing: `listing/<id>`.\n"
	return out
}

// renderSeller — public storefront: reputation + that seller's listings.
func renderSeller(addr string) string {
	if len(addr) != 40 || !strings.HasPrefix(addr, "g1") {
		return "# Seller storefront\n\nInvalid address: " + escCell(addr) + "\n"
	}
	seller := address(addr)
	rel, ref, rc, rs := SellerReputation(seller)
	out := "# Seller " + escCell(addr) + "\n\n"
	out += "Reputation: " + strconv.Itoa(rel) + " released, " + strconv.Itoa(ref) + " refunded"
	if rc > 0 {
		out += ", buyer rating " + strconv.Itoa(rs) + "/" + strconv.Itoa(rc*5) + " from " + strconv.Itoa(rc) + " reviews"
	}
	out += "\n\n"
	page, hasMore := ListingsBySellerPage(seller, 0, maxPageLimit)
	if len(page) == 0 {
		return out + "No listings from this seller yet.\n"
	}
	out += "| ID | Title | Category | Price | Status | Verification |\n| --- | --- | --- | --- | --- | --- |\n"
	for i := len(page) - 1; i >= 0; i-- {
		l := page[i]
		out += "| " + strconv.Itoa(l.ID) + " | " + escCell(l.Title) + " | " + escCell(l.Category) + " | " + strconv.FormatInt(l.PriceUgnot, 10) + " ugnot | " + listingStatusLabel(l.Status) + " | " + verifyLabel(l) + " |\n"
	}
	if hasMore {
		out += "\nMore listings exist; page them with `ListingsBySellerPage`.\n"
	}
	out += "\nOpen a listing: `listing/<id>`. Open escrows: `user/" + escCell(addr) + "`.\n"
	return out
}

// renderVerificationQueue — public queue of pending admin checks.
func renderVerificationQueue() string {
	out := "# Verification queue\n\n"
	out += "Sellers request a check with `RequestVerification`; an admin verifies the realm path is live and the promised functions exist, then marks the listing with `VerifyListing`. Verification is admin-checked, not automated — a realm cannot HTTP-fetch.\n\n"
	reqs := PendingVerificationRequests()
	if len(reqs) == 0 {
		return out + "No pending verification requests.\n"
	}
	out += "| Request | Listing | Seller | Message |\n| --- | --- | --- | --- |\n"
	shown := 0
	for _, r := range reqs {
		if shown >= maxPageLimit {
			break
		}
		out += "| " + strconv.Itoa(r.ID) + " | " + strconv.Itoa(r.ListingID) + " | " + escCell(r.Seller.String()) + " | " + escCell(r.Message) + " |\n"
		shown++
	}
	if len(reqs) > shown {
		out += "\nShowing " + strconv.Itoa(shown) + " of " + strconv.Itoa(len(reqs)) + " pending requests.\n"
	}
	return out
}

// renderStats — angka marketplace.
func renderStats() string {
	out := "# RealmBazaar statistics\n\n"
	out += "- Total listings: " + strconv.Itoa(TotalListings()) + "\n"
	out += "- Sold: " + strconv.Itoa(SoldCount()) + "\n"
	out += "- Released volume: " + strconv.FormatInt(totalVolume, 10) + " ugnot\n"
	out += "- Held in escrow: " + strconv.FormatInt(EscrowHeld(), 10) + " ugnot\n"
	out += "- Fees awaiting withdrawal: " + strconv.FormatInt(feesCollected, 10) + " ugnot (" + strconv.Itoa(feePercent) + "% per released transaction)\n"
	out += "- Total fees collected: " + strconv.FormatInt(totalFees, 10) + " ugnot\n"
	out += "- Total transactions: " + strconv.Itoa(len(transactionIDs)) + "\n"
	out += "- Total reviews: " + strconv.Itoa(len(reviewIDs)) + "\n"
	out += "- Total disputes: " + strconv.Itoa(len(disputeIDs)) + "\n"
	out += "- Pending verification requests: " + strconv.Itoa(len(PendingVerificationRequests())) + "\n"
	out += "- Total offers: " + strconv.Itoa(len(offerIDs)) + "\n"
	openSum, held, ok := AuditTotals()
	out += "- Escrow audit: open transactions sum " + strconv.FormatInt(openSum, 10) + " ugnot, counter " + strconv.FormatInt(held, 10) + " ugnot, consistent: " + strconv.FormatBool(ok) + "\n"
	if adminClaimed {
		out += "- Admin: " + escCell(admin.String()) + "\n"
	} else {
		out += "- Admin: not claimed yet\n"
	}
	return out
}

func renderOffers(listingID int) string {
	l := GetListing(listingID)
	if l == nil {
		return "# Offers not found\n\nThere is no listing with ID " + strconv.Itoa(listingID) + ".\n"
	}
	out := "# Offers for listing " + strconv.Itoa(listingID) + " — " + escCell(l.Title) + "\n\n"
	out += "Asking price: " + strconv.FormatInt(l.PriceUgnot, 10) + " ugnot. Bid with `MakeOffer`; if the seller accepts, the listing is reserved for that buyer for 3 days at the offer price, and funds move only when the buyer calls `Buy` with exact send.\n\n"
	offs := OffersForListing(listingID)
	if len(offs) == 0 {
		return out + "No offers yet.\n"
	}
	out += "| ID | Buyer | Amount | Status | Expires (unix) | Message |\n| --- | --- | --- | --- | --- | --- |\n"
	shown := 0
	for i := len(offs) - 1; i >= 0 && shown < maxPageLimit; i-- {
		o := offs[i]
		out += "| " + strconv.Itoa(o.ID) + " | " + escCell(o.Buyer.String()) + " | " + strconv.FormatInt(o.AmountUgnot, 10) + " ugnot | " + o.Status + " | " + strconv.FormatInt(o.ExpiresUnix, 10) + " | " + escCell(o.Message) + " |\n"
		shown++
	}
	return out
}

func renderLifecycle() string {
	return "# RealmBazaar lifecycle and trust boundary\n\n" +
		"1. Seller lists a finished realm (`CreateListing`) and may request admin verification (`RequestVerification`).\n" +
		"2. Buyers may bid (`MakeOffer`); seller acceptance reserves the listing for that buyer for 3 days at the offer price. No funds move on an offer.\n" +
		"3. Buyer pays exact price into escrow (`Buy`). Seller records off-chain handover (`MarkDelivered`); that note never releases funds.\n" +
		"4. Buyer confirms (`ConfirmReceipt`) and seller receives price minus 2%, or buyer disputes before the 14-day deadline and admin refunds in full or releases. Silence past the deadline releases to the seller (`ClaimEscrowTimeout`).\n" +
		"5. Both parties may review once after settlement; reputation is derived from on-chain history.\n\n" +
		"Trust boundary, honestly: verification is admin-checked because a realm cannot HTTP-fetch; escrow holds payment only; realm handover is off-chain; the admin is one hardcoded address who can verify, settle disputes, and withdraw collected fees, but cannot redirect escrow to itself.\n"
}

// renderGuide — cara pakai + fee + peringatan verifikasi.
func renderGuide() string {
	out := "# RealmBazaar guide\n\n"
	out += "A marketplace for finished Gno realms, with escrow.\n\n"
	out += "## For sellers\n\n"
	out += "1. Call `CreateListing` with the realm path (`gno.land/r/...`), title, description, category, and price in ugnot.\n"
	out += "2. Request verification with `RequestVerification` (the public queue is at `verification-queue`), then wait for admin verification: an admin checks that your realm path is live and the promised functions exist, then marks the listing with a note.\n"
	out += "3. After handover, record it with `MarkDelivered` (timestamped note; funds still release only on buyer confirmation, dispute settlement, or the deadline).\n"
	out += "4. When someone buys, the funds are held in escrow. They are released to you (price minus the 2% fee) after the buyer confirms, after an admin settles a dispute in your favor, or after the 14-day escrow deadline if the buyer stays silent (`ClaimEscrowTimeout`).\n"
	out += "5. A listing can be cancelled with `CancelListing` — only before anyone buys it.\n\n"
	out += "## For buyers\n\n"
	out += "1. Browse the home page, `active`, `verified`, `category/<name>`, or `price/<min>-<max>`, then open `listing/<id>`. Your own open escrows are listed at `user/<address>`.\n"
	out += "2. Check the verification status and the 2% fee before paying. Unverified listings can still be bought, but open the realm path and read the code yourself first.\n"
	out += "3. Buy with `Buy`, sending exactly the price in ugnot with `-send`. The funds are held in escrow in this realm — they do not go straight to the seller.\n"
	out += "4. Check the realm you bought. If it matches the description, call `ConfirmReceipt` and the funds are released to the seller. If not, call `OpenDispute` with your reason; the seller can respond, and an admin decides (full refund or release to the seller).\n"
	out += "5. After the transaction settles, you and the seller can each leave a review with `AddReview` (rating 1-5, one per party).\n\n"
	out += "## Fee\n\n"
	out += "The marketplace fee is " + strconv.Itoa(feePercent) + "% of the price, deducted automatically when the funds are released. Example: price 10,000 ugnot, fee 200 ugnot, seller receives 9,800 ugnot. If a dispute is settled as a refund, the buyer gets the full 10,000 ugnot back — no fee.\n\n"
	out += "## Good to know\n\n"
	out += "- Verified means an admin checked this realm path is live and the promised functions exist — it is not a guarantee that the realm is 100% safe or bug-free. Read the code before buying.\n"
	out += "- Escrowed funds leave through three paths: buyer confirmation, an admin dispute decision, or the escrow deadline. The deadline is 14 days after purchase — after that, if the buyer stays silent (no confirmation, no dispute), anyone can release the funds to the seller with `ClaimEscrowTimeout`. A buyer whose realm is faulty must open a dispute BEFORE the deadline; an open dispute freezes the deadline until an admin decides.\n"
	out += "- The admin cannot take escrowed funds; the admin can only withdraw fees already collected, via `WithdrawFees`.\n"
	return out
}
