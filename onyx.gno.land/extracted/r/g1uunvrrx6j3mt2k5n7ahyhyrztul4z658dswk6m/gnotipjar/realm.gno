package gnotipjar

import "strconv"

// TipJar menyimpan tip dengan leaderboard donor sederhana.
// Diekspos sebagai realm di Gno.land.

var (
    total  int64
    donors []Donor
)

type Donor struct {
    Address string
    Amount  int64
}

// Tip menambahkan tip dari caller. Crossing: butuh realm param.
func Tip(cur realm, amount int64) int64 {
    if amount <= 0 {
        panic("amount must be positive")
    }
    caller := cur.Previous().Address()
    total += amount
    donors = append(donors, Donor{Address: string(caller), Amount: amount})
    return total
}

// Total mengembalikan total tip terkumpul.
func Total() int64 {
    return total
}

// Donors mengembalikan semua donor.
func Donors() []Donor {
    return donors
}

// Render menampilkan halaman realm.
func Render(path string) string {
    out := "# GnoTipJar\n\n"
    out += "Total tips: **" + strconv.FormatInt(total, 10) + " ugnot**\n\n"
    out += "## Donors\n\n"
    if len(donors) == 0 {
        out += "Belum ada donor. Jadilah yang pertama!\n"
    } else {
        out += "| # | Address | Amount |\n|---|---------|--------|\n"
        for i, d := range donors {
            out += "| " + strconv.Itoa(i+1) + " | " + d.Address + " | " + strconv.FormatInt(d.Amount, 10) + " |\n"
        }
    }
    return out
}
