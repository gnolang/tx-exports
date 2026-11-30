package tipjar

import "strconv"

// TipJar menyimpan tip dengan leaderboard donor sederhana.
// Diekspos sebagai realm di Gno.land.

var (
    total  int
    donors []Donor
)

type Donor struct {
    Address string
    Amount  int
}

// Tip menambahkan tip dari caller.
func Tip(amount int, caller string) int {
    if amount <= 0 {
        panic("amount must be positive")
    }
    total += amount
    donors = append(donors, Donor{Address: caller, Amount: amount})
    return total
}

// Total mengembalikan total tip terkumpul.
func Total() int {
    return total
}

// Donors mengembalikan semua donor.
func Donors() []Donor {
    return donors
}

// Render menampilkan halaman realm.
func Render(_ string) string {
    out := "# GnoTipJar\n\n"
    out += "Total tips: **" + strconv.Itoa(total) + " ugnot**\n\n"
    out += "## Donors\n\n"
    if len(donors) == 0 {
        out += "Belum ada donor. Jadilah yang pertama!\n"
    } else {
        out += "| # | Address | Amount |\n|---|---------|--------|\n"
        for i, d := range donors {
            out += "| " + strconv.Itoa(i+1) + " | " + d.Address + " | " + strconv.Itoa(d.Amount) + " |\n"
        }
    }
    return out
}
