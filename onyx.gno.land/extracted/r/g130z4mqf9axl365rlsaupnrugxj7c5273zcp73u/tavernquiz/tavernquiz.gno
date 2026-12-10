// Tavern Quiz — kuis hewan harian on-chain (Gnome Tavern Hackathon).
//
// Realm tipis dan coin-free: tidak memegang token, tidak ada escrow,
// tidak ada oracle. Realm hanya menyimpan bank soal, jawaban, dan skor.
// Satu jawaban per alamat per soal; skor tersimpan on-chain.
//
// Path modul deploy (namespace alamat pemilik key `tavernquiz`):
// gno.land/r/g130z4mqf9axl365rlsaupnrugxj7c5273zcp73u/tavernquiz
package tavernquiz

import (
	"strconv"

	"chain/runtime/unsafe"
)

// Question adalah satu soal pilihan ganda dengan 4 pilihan jawaban.
type Question struct {
	ID      int
	Text    string
	Choices [4]string
	Correct int // index 0..3
}

// ScoreEntry adalah satu baris leaderboard.
type ScoreEntry struct {
	Address string
	Score   int
}

var owner address
var questions []Question
var activeID int // -1 = belum ada soal aktif
var scores map[address]int
var answered map[string]bool // kunci: alamat + "/" + id soal

func init(cur realm) {
	// cur.Previous() kosong saat init, jadi owner diambil dari EOA
	// penandatangan transaksi deploy (sekali saja saat init).
	owner = unsafe.OriginCaller()
	activeID = -1
	scores = make(map[address]int)
	answered = make(map[string]bool)
}

// addQuestion adalah helper internal (dipakai AddQuestion dan SeedQuestions).
func addQuestion(text, c0, c1, c2, c3 string, correct int) int {
	id := len(questions)
	questions = append(questions, Question{
		ID:      id,
		Text:    text,
		Choices: [4]string{c0, c1, c2, c3},
		Correct: correct,
	})
	if activeID == -1 {
		activeID = id
	}
	return id
}

// AddQuestion menambahkan satu soal baru. Hanya pemilik realm.
func AddQuestion(cur realm, text, c0, c1, c2, c3 string, correct int) int {
	caller := cur.Previous().Address()
	if caller != owner {
		panic("only the realm owner can add questions")
	}
	if text == "" || c0 == "" || c1 == "" || c2 == "" || c3 == "" {
		panic("question text and all 4 choices must be non-empty")
	}
	if correct < 0 || correct > 3 {
		panic("correct must be 0..3")
	}
	return addQuestion(text, c0, c1, c2, c3, correct)
}

// SeedQuestions menambahkan 7 soal fakta hewan terverifikasi sebagai bank
// soal awal. Hanya pemilik realm, dan hanya sekali (saat bank soal kosong).
func SeedQuestions(cur realm) string {
	caller := cur.Previous().Address()
	if caller != owner {
		panic("only the realm owner can seed questions")
	}
	if len(questions) > 0 {
		return "already seeded"
	}
	addQuestion("Hewan apa yang dikenal sebagai hewan paling bahagia di dunia?",
		"Quokka", "Capybara", "Koala", "Panda Merah", 0)
	addQuestion("Berapa lama koala tidur dalam sehari?",
		"8 jam", "12 jam", "Sekitar 20 jam", "4 jam", 2)
	addQuestion("Axolotl adalah hewan yang bisa...",
		"Terbang", "Meregenerasi anggota tubuhnya", "Berubah warna seperti bunglon", "Hidup di gurun", 1)
	addQuestion("Capybara adalah...",
		"Kera terkecil di dunia", "Hewan pengerat terbesar di dunia", "Burung air", "Reptil", 1)
	addQuestion("Berang-berang laut (sea otter) berpegangan tangan saat tidur agar...",
		"Tetap hangat", "Tidak hanyut terpisah", "Berburu bersama", "Bermain", 1)
	addQuestion("Makanan utama panda merah adalah...",
		"Bambu", "Ikan", "Serangga", "Buah-buahan", 0)
	addQuestion("Quokka berasal dari...",
		"Australia", "Madagaskar", "Brasil", "Jepang", 0)
	return "seeded 7 questions"
}

// SetActiveQuestion menjadikan soal tertentu sebagai soal aktif
// (soal hari ini). Hanya pemilik realm.
func SetActiveQuestion(cur realm, id int) {
	caller := cur.Previous().Address()
	if caller != owner {
		panic("only the realm owner can set the active question")
	}
	if id < 0 || id >= len(questions) {
		panic("question not found")
	}
	activeID = id
}

// Answer menjawab soal. Mengembalikan (benar?, pesan).
// Satu jawaban per alamat per soal; jawaban kedua ditolak.
func Answer(cur realm, qid int, choice int) (bool, string) {
	if qid < 0 || qid >= len(questions) {
		return false, "question not found"
	}
	if choice < 0 || choice > 3 {
		return false, "choice must be 0..3"
	}
	caller := cur.Previous().Address()
	key := caller.String() + "/" + strconv.Itoa(qid)
	if answered[key] {
		return false, "already answered this question"
	}
	answered[key] = true
	if choice == questions[qid].Correct {
		scores[caller]++
		return true, "correct! +1 point"
	}
	return false, "wrong answer"
}

// GetQuestion mengembalikan soal berdasarkan ID.
func GetQuestion(id int) (Question, bool) {
	if id < 0 || id >= len(questions) {
		return Question{}, false
	}
	return questions[id], true
}

// GetActiveQuestion mengembalikan soal aktif (soal hari ini).
func GetActiveQuestion() (Question, bool) {
	if activeID < 0 || activeID >= len(questions) {
		return Question{}, false
	}
	return questions[activeID], true
}

// GetActiveID mengembalikan ID soal aktif (-1 bila belum ada).
func GetActiveID() int {
	return activeID
}

// QuestionCount mengembalikan jumlah soal di bank soal.
func QuestionCount() int {
	return len(questions)
}

// GetScore mengembalikan skor total satu alamat.
func GetScore(addr address) int {
	return scores[addr]
}

// GetOwner mengembalikan alamat pemilik realm.
func GetOwner() address {
	return owner
}

// Leaderboard mengembalikan 10 skor teratas, diurutkan skor tertinggi
// dulu (seri diurutkan berdasarkan alamat agar deterministik).
func Leaderboard() []ScoreEntry {
	entries := make([]ScoreEntry, 0, len(scores))
	for addr, score := range scores {
		entries = append(entries, ScoreEntry{Address: addr.String(), Score: score})
	}
	for i := 1; i < len(entries); i++ {
		for j := i; j > 0 && (entries[j].Score > entries[j-1].Score ||
			(entries[j].Score == entries[j-1].Score && entries[j].Address < entries[j-1].Address)); j-- {
			entries[j], entries[j-1] = entries[j-1], entries[j]
		}
	}
	if len(entries) > 10 {
		entries = entries[:10]
	}
	return entries
}

// Render menampilkan halaman gnoweb: soal hari ini + leaderboard.
func Render(path string) string {
	out := "# Tavern Quiz\n\nKuis hewan harian on-chain. Jawab soal hari ini dan naik ke leaderboard!\n\n"
	q, ok := GetActiveQuestion()
	if !ok {
		out += "Belum ada soal aktif. Pemilik realm akan menambahkan soal pertama.\n\n"
	} else {
		out += "## Soal hari ini\n\n" + q.Text + "\n\n"
		labels := [4]string{"A", "B", "C", "D"}
		for i := 0; i < 4; i++ {
			out += "- " + labels[i] + ". " + q.Choices[i] + "\n"
		}
		out += "\n"
	}
	out += "## Leaderboard\n\n"
	board := Leaderboard()
	if len(board) == 0 {
		out += "Belum ada skor. Jadilah yang pertama menjawab!\n"
	} else {
		for i, e := range board {
			out += strconv.Itoa(i+1) + ". " + e.Address + " — " + strconv.Itoa(e.Score) + " poin\n"
		}
	}
	out += "\nCara main: panggil `Answer` dari tab Actions dengan ID soal dan nomor pilihan (0=A, 1=B, 2=C, 3=D). Satu jawaban per alamat per soal.\n"
	return out
}
