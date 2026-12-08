package lelangkopi

import (
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/ufmt/v0"
)

// Render serves the realm's web view (gnoweb / qeval).
// Paths: "" -> home (open lots), "lot/<id>" -> detail,
// "seller/<addr>" -> etalase. All user-controlled text is sanitized
// with sanitize.InlineText before it is interpolated.
func Render(path string) string {
	path = strings.TrimPrefix(path, "/")
	if path == "" {
		return renderHome()
	}
	parts := strings.Split(path, "/")
	if len(parts) == 2 && parts[0] == "lot" {
		id, err := strconv.ParseInt(parts[1], 10, 64)
		if err == nil {
			lot, ok := lots[id]
			if ok && lot != nil {
				return renderLot(lot)
			}
		}
		return "# Lot tidak ditemukan\n\nLot dengan id itu tidak ada di Lelang Kopi Temanggung.\n"
	}
	if len(parts) == 2 && parts[0] == "seller" {
		seller := address(parts[1])
		return renderSeller(seller)
	}
	return "# Lelang Kopi Temanggung\n\nHalaman tidak dikenal. Kembali ke [beranda](/r/dev/lelangkopi).\n"
}

func renderHome() string {
	now := runtime.ChainHeight()
	out := "# Lelang Kopi Temanggung\n\n"
	out += "Lelang lot kopi Temanggung, dibayar di blockchain. " +
		"Pembeli membayar di awal — uangnya dikunci di lelang sampai " +
		"kopi sampai dan pembeli mengonfirmasi. Penjual yang tidak " +
		"kirim: pembeli dikembalikan penuh. Tidak ada biaya, tidak ada admin.\n\n"
	out += "## Lot yang sedang dibuka\n\n"
	shown := 0
	for id := int64(1); id < nextLotID && shown < 20; id++ {
		lot, ok := lots[id]
		if !ok || lot.Status != StatusOpen {
			continue
		}
		blocksLeft := lot.EndHeight - now
		if blocksLeft < 0 {
			blocksLeft = 0
		}
		out += ufmt.Sprintf("### #%d %s\n\n", lot.ID, sanitize.InlineText(lot.Name))
		out += ufmt.Sprintf("Asal: %s, Desa %s, %d mdpl\n\n",
			sanitize.InlineText(lot.Origin), sanitize.InlineText(lot.Village), lot.AltitudeM)
		out += ufmt.Sprintf("Varietas: %s | Proses: %s | Berat: %d g | Cupping: %d | Panen: %d\n\n",
			lot.Varietal, lot.Process, lot.WeightGrams, lot.CuppingScore, lot.HarvestYear)
		out += ufmt.Sprintf("Tawaran tertinggi: %d ugnot (%d bid) — berakhir dalam %d blok\n\n",
			lot.HighBid, lot.BidCount, blocksLeft)
		out += ufmt.Sprintf("[Lihat lot](/r/dev/lelangkopi:lot/%d)\n\n", lot.ID)
		shown++
	}
	if shown == 0 {
		out += "Belum ada lot yang dibuka. Coba lagi nanti.\n"
	}
	return out
}

func renderLot(lot *Lot) string {
	now := runtime.ChainHeight()
	blocksLeft := lot.EndHeight - now
	if lot.Status != StatusOpen || blocksLeft < 0 {
		blocksLeft = 0
	}
	out := ufmt.Sprintf("# Lot #%d — %s\n\n", lot.ID, sanitize.InlineText(lot.Name))
	out += ufmt.Sprintf("Asal: %s, Desa %s, %d mdpl\n\n",
		sanitize.InlineText(lot.Origin), sanitize.InlineText(lot.Village), lot.AltitudeM)
	out += ufmt.Sprintf("Varietas: %s | Proses: %s | Berat: %d g\n\n",
		lot.Varietal, lot.Process, lot.WeightGrams)
	out += ufmt.Sprintf("Cupping: %d | Panen: %d\n\n", lot.CuppingScore, lot.HarvestYear)
	out += ufmt.Sprintf("Penjual: %s\n\n", lot.Seller.String())
	out += ufmt.Sprintf("Status: %s\n\n", string(lot.Status))
	out += ufmt.Sprintf("Reserve: %d ugnot\n\n", lot.ReservePrice)
	highBidder := "-"
	if lot.HighBidder != zeroAddress {
		highBidder = lot.HighBidder.String()
	}
	out += ufmt.Sprintf("Tawaran tertinggi: %d ugnot oleh %s (%d bid)\n\n",
		lot.HighBid, highBidder, lot.BidCount)
	winner := "-"
	if lot.Winner != zeroAddress {
		winner = lot.Winner.String()
	}
	out += ufmt.Sprintf("Pemenang: %s\n\n", winner)
	out += ufmt.Sprintf("Berakhir di blok: %d (tersisa %d blok)\n\n", lot.EndHeight, blocksLeft)
	out += ufmt.Sprintf("Batas kirim: %d | Batas konfirmasi: %d\n\n",
		lot.ShipDeadline, lot.ReceiptDeadline)
	tracking := "-"
	if lot.TrackingNote != "" {
		tracking = sanitize.InlineText(lot.TrackingNote)
	}
	out += ufmt.Sprintf("Resi: %s\n", tracking)
	return out
}

func renderSeller(seller address) string {
	out := ufmt.Sprintf("# Etalase %s\n\n", seller.String())
	out += ufmt.Sprintf("Terkirim: %d lot | Gagal kirim: %d lot\n\n",
		sellerSettled[seller], sellerRefunded[seller])
	found := false
	for id := int64(1); id < nextLotID; id++ {
		lot, ok := lots[id]
		if !ok || lot.Seller != seller {
			continue
		}
		found = true
		out += ufmt.Sprintf("### #%d %s\n\n", lot.ID, sanitize.InlineText(lot.Name))
		out += ufmt.Sprintf("Status: %s | Tawaran tertinggi: %d ugnot (%d bid)\n\n",
			string(lot.Status), lot.HighBid, lot.BidCount)
		out += ufmt.Sprintf("[Lihat lot](/r/dev/lelangkopi:lot/%d)\n\n", lot.ID)
	}
	if !found {
		out += "Penjual ini belum pernah membuat lot.\n"
	}
	return out
}
