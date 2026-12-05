package certly // realm Certly: cấp và tra cứu chứng chỉ [tự đặt]

import ( // các thư viện dùng trong file
	"chain"         // phát event cho indexer và ví
	"chain/runtime" // lấy số block hiện tại
	"strconv"       // đổi số sang chữ và ngược lại
	"strings"       // xử lý chuỗi
	"time"          // lấy thời gian block

	"gno.land/p/nt/avl/v0"               // cây avl để lưu và tra theo khóa
	"gno.land/p/nt/markdown/sanitize/v0" // lọc ký tự ẩn trước khi lưu
) // hết import

const ( // giới hạn độ dài và số lượng, chống phình dữ liệu
	maxName    = 64  // tên người nhận hoặc người cấp tối đa 64 ký tự [tự đặt]
	maxTitle   = 100 // tên khóa học tối đa 100 ký tự [tự đặt]
	maxWebsite = 100 // website tối đa 100 ký tự [tự đặt]
	maxReason  = 140 // lý do thu hồi tối đa 140 ký tự [tự đặt]
	maxBatch   = 50  // cấp hàng loạt tối đa 50 người [tự đặt]
) // hết const

type Issuer struct { // thông tin người cấp [tự đặt]
	Addr    address // địa chỉ ví người cấp [tự đặt]
	Name    string  // tên hiển thị hiện tại [tự đặt]
	Website string  // website để người khác đối chiếu địa chỉ ví [tự đặt]
	Height  int64   // block lúc đăng ký [tự đặt]
	Count   int     // số chứng chỉ đã cấp [tự đặt]
} // hết Issuer

type Cert struct { // một chứng chỉ [tự đặt]
	ID            int       // mã số chứng chỉ [tự đặt]
	Issuer        address   // ví đã cấp [tự đặt]
	IssuerName    string    // tên người cấp lúc cấp, không đổi theo tên mới [tự đặt]
	RecipientName string    // tên người nhận [tự đặt]
	RecipientAddr address   // ví người nhận, có thể rỗng [tự đặt]
	Title         string    // tên khóa học hoặc giải thưởng [tự đặt]
	FileHash      string    // mã băm sha256 của file PDF, có thể rỗng [tự đặt]
	Height        int64     // block lúc cấp [tự đặt]
	IssuedAt      time.Time // thời gian lúc cấp [tự đặt]
	Revoked       bool      // đã thu hồi chưa [tự đặt]
	Accepted      bool      // người nhận đã xác nhận bằng ví chưa [tự đặt]
	RevokeReason  string    // lý do thu hồi [tự đặt]
} // hết Cert

var ( // dữ liệu lưu trên chain
	issuers      avl.Tree // địa chỉ người cấp -> *Issuer [tự đặt]
	certs        avl.Tree // mã số đệm 0 -> *Cert [tự đặt]
	byIssuer     avl.Tree // "người cấp/mã số" -> true, mỗi chứng chỉ một khóa riêng [tự đặt]
	holderIndex  avl.Tree // "người nhận/người cấp/tên khóa" -> số chứng chỉ còn hiệu lực [tự đặt]
	holderCerts  avl.Tree // "người nhận/mã số" -> true, cho trang hồ sơ người nhận [tự đặt]
	lastID       int      // mã số lớn nhất đã cấp [tự đặt]
	revokedCount int      // số chứng chỉ đã thu hồi, để trang chủ không phải đếm lại [tự đặt]
) // hết var

// RegisterIssuer đăng ký hoặc sửa thông tin người cấp cho ví đang gọi.
func RegisterIssuer(cur realm, name, website string) { // [tự đặt]
	caller := cur.Previous().Address()                  // ví đang gọi hàm [tự đặt]
	name, website = clean(name), clean(website)         // bỏ ký tự ẩn
	mustText(checkText("name", name, maxName))          // tên bắt buộc, giới hạn độ dài
	mustText(checkText("website", website, maxWebsite)) // website bắt buộc, giới hạn độ dài
	if !strings.HasPrefix(website, "https://") {        // website phải là https
		panic("website must start with https://") // từ chối giao dịch
	} // hết if
	iss := &Issuer{Addr: caller, Name: name, Website: website, Height: runtime.ChainHeight()} // thông tin mới [tự đặt]
	if old, ok := issuers.Get(caller.String()).(*Issuer); ok {                                // đã đăng ký trước đó [tự đặt: old]
		iss.Height, iss.Count = old.Height, old.Count // giữ block đăng ký đầu và số đã cấp
	} // hết if
	issuers.Set(caller.String(), iss)                                       // lưu người cấp
	chain.Emit("IssuerRegistered", "issuer", caller.String(), "name", name) // báo cho indexer
} // hết RegisterIssuer

// Issue cấp một chứng chỉ, trả về mã số.
func Issue(cur realm, recipientName, recipientAddr, title, fileHash string) int { // [tự đặt]
	iss := mustIssuer(cur.Previous().Address())                                            // phải là người cấp đã đăng ký [tự đặt]
	recipientName, title = clean(recipientName), clean(title)                              // bỏ ký tự ẩn
	mustText(checkCert(recipientName, recipientAddr, title, strings.ToLower(fileHash)))    // kiểm tra input
	return createCert(iss, recipientName, recipientAddr, title, strings.ToLower(fileHash)) // cấp và trả mã số
} // hết Issue

// IssueBatch cấp cho nhiều người cùng một khóa. recipients dạng "Tên,địa chỉ;Tên2,".
func IssueBatch(cur realm, title, recipients string) string { // [tự đặt]
	iss := mustIssuer(cur.Previous().Address())                       // phải là người cấp đã đăng ký [tự đặt]
	title = clean(title)                                              // bỏ ký tự ẩn
	parts := strings.Split(strings.TrimSpace(recipients), ";")        // tách từng người [tự đặt]
	if strings.TrimSpace(recipients) == "" || len(parts) > maxBatch { // rỗng hoặc quá nhiều
		panic("recipients must have 1 to 50 entries") // từ chối giao dịch
	} // hết if
	names, addrs := make([]string, len(parts)), make([]string, len(parts)) // tên và ví từng người [tự đặt]
	for i, p := range parts {                                              // kiểm tra hết trước khi cấp [tự đặt: i, p]
		fields := strings.SplitN(p, ",", 2)            // tách tên và địa chỉ [tự đặt]
		names[i] = clean(strings.TrimSpace(fields[0])) // tên đã làm sạch
		if len(fields) == 2 {                          // có phần địa chỉ
			addrs[i] = strings.TrimSpace(fields[1]) // lấy địa chỉ
		} // hết if
		if e := checkCert(names[i], addrs[i], title, ""); e != "" { // sai input
			panic("entry " + strconv.Itoa(i+1) + ": " + e) // báo đúng người thứ mấy
		} // hết if
	} // hết for
	ids := make([]string, len(parts)) // mã số đã cấp, dạng chữ [tự đặt]
	for i := range parts {            // cấp từng người
		ids[i] = strconv.Itoa(createCert(iss, names[i], addrs[i], title, "")) // cấp và ghi mã số
	} // hết for
	return strings.Join(ids, ",") // trả về các mã số, cách nhau dấu phẩy
} // hết IssueBatch

// Revoke thu hồi chứng chỉ, chỉ người đã cấp mới làm được.
func Revoke(cur realm, id int, reason string) { // [tự đặt]
	caller := cur.Previous().Address() // ví đang gọi hàm [tự đặt]
	c := mustCert(id)                  // lấy chứng chỉ, không có thì báo lỗi [tự đặt]
	if c.Issuer != caller {            // không phải người cấp
		panic("only the issuer can revoke") // từ chối giao dịch
	} // hết if
	if c.Revoked { // đã thu hồi rồi
		panic("already revoked") // từ chối giao dịch
	} // hết if
	reason = clean(reason)                           // bỏ ký tự ẩn
	mustText(checkText("reason", reason, maxReason)) // lý do bắt buộc, giới hạn độ dài
	c.Revoked = true                                 // đánh dấu đã thu hồi
	c.RevokeReason = reason                          // lưu lý do
	revokedCount++                                   // tăng số đã thu hồi
	if c.RecipientAddr != "" {                       // có ví người nhận
		k := holderKey(c.RecipientAddr, c.Issuer, c.Title) // khóa chỉ mục [tự đặt]
		holderIndex.Set(k, holderIndex.Get(k).(int)-1)     // bớt 1 chứng chỉ còn hiệu lực
	} // hết if
	chain.Emit("CertRevoked", "id", strconv.Itoa(id), "issuer", caller.String()) // báo cho indexer
} // hết Revoke

// Accept để người nhận xác nhận chứng chỉ bằng ví của mình, cho thấy họ công nhận nó.
func Accept(cur realm, id int) { // [tự đặt]
	caller := cur.Previous().Address()                      // ví đang gọi hàm [tự đặt]
	c := mustCert(id)                                       // lấy chứng chỉ, không có thì báo lỗi [tự đặt]
	if c.RecipientAddr == "" || c.RecipientAddr != caller { // không phải ví người nhận
		panic("only the recipient wallet can accept") // từ chối giao dịch
	} // hết if
	if c.Revoked { // đã thu hồi
		panic("certificate is revoked") // từ chối giao dịch
	} // hết if
	if c.Accepted { // đã xác nhận rồi
		panic("already accepted") // từ chối giao dịch
	} // hết if
	c.Accepted = true                                                                // đánh dấu đã xác nhận
	chain.Emit("CertAccepted", "id", strconv.Itoa(id), "recipient", caller.String()) // báo cho indexer
} // hết Accept

// IsValid trả về true nếu chứng chỉ tồn tại và chưa bị thu hồi. Chỉ đọc.
func IsValid(id int) bool { // [tự đặt]
	c, ok := certs.Get(certKey(id)).(*Cert) // tìm chứng chỉ [tự đặt: c, ok]
	return ok && !c.Revoked                 // có và chưa thu hồi
} // hết IsValid

// VerifyFile trả về true nếu mã băm khớp và chứng chỉ còn hiệu lực. Chỉ đọc.
func VerifyFile(id int, fileHash string) bool { // [tự đặt]
	c, ok := certs.Get(certKey(id)).(*Cert)                                                // tìm chứng chỉ
	return ok && !c.Revoked && c.FileHash != "" && c.FileHash == strings.ToLower(fileHash) // so khớp mã băm
} // hết VerifyFile

// HasCert cho realm khác hỏi: ví holder có chứng chỉ còn hiệu lực đúng khóa, đúng người cấp không. Chỉ đọc, tra 1 lần.
func HasCert(holder, issuer address, title string) bool { // [tự đặt]
	n, _ := holderIndex.Get(holderKey(holder, issuer, clean(title))).(int) // số chứng chỉ còn hiệu lực [tự đặt]
	return n > 0                                                           // có ít nhất 1
} // hết HasCert

// createCert tạo chứng chỉ sau khi input đã được kiểm tra.
func createCert(iss *Issuer, recipientName, recipientAddr, title, fileHash string) int { // [tự đặt]
	lastID++    // tăng mã số
	c := &Cert{ // tạo chứng chỉ mới [tự đặt: c]
		ID:            lastID,                 // mã số mới
		Issuer:        iss.Addr,               // ví người cấp
		IssuerName:    iss.Name,               // tên người cấp lúc này
		RecipientName: recipientName,          // tên người nhận
		RecipientAddr: address(recipientAddr), // ví người nhận
		Title:         title,                  // tên khóa
		FileHash:      fileHash,               // mã băm file
		Height:        runtime.ChainHeight(),  // block hiện tại
		IssuedAt:      time.Now(),             // thời gian block hiện tại
	} // hết khởi tạo
	certs.Set(certKey(lastID), c)                             // lưu chứng chỉ
	byIssuer.Set(iss.Addr.String()+"/"+certKey(lastID), true) // ghi chỉ mục người cấp, một khóa riêng
	iss.Count++                                               // tăng số đã cấp của người cấp
	if recipientAddr != "" {                                  // có ví người nhận
		k := holderKey(c.RecipientAddr, iss.Addr, title)         // khóa chỉ mục [tự đặt]
		n, _ := holderIndex.Get(k).(int)                         // số hiện có [tự đặt]
		holderIndex.Set(k, n+1)                                  // tăng thêm 1
		holderCerts.Set(recipientAddr+"/"+certKey(lastID), true) // ghi vào hồ sơ người nhận
	} // hết if
	chain.Emit("CertIssued", "id", strconv.Itoa(lastID), "issuer", iss.Addr.String(), "recipient", recipientAddr) // báo cho indexer
	return lastID                                                                                                 // trả mã số
} // hết createCert

// checkCert kiểm tra input của một chứng chỉ, trả về thông báo lỗi hoặc chuỗi rỗng.
func checkCert(recipientName, recipientAddr, title, fileHash string) string { // [tự đặt]
	if e := checkText("recipient name", recipientName, maxName); e != "" { // tên người nhận
		return e // trả lỗi
	} // hết if
	if e := checkText("title", title, maxTitle); e != "" { // tên khóa
		return e // trả lỗi
	} // hết if
	if recipientAddr != "" && !address(recipientAddr).IsValid() { // địa chỉ có nhập thì phải hợp lệ
		return "invalid recipient address" // trả lỗi
	} // hết if
	if fileHash != "" && !isHex64(fileHash) { // mã băm có nhập thì phải đúng 64 ký tự hex
		return "file hash must be 64 hex characters" // trả lỗi
	} // hết if
	return "" // không lỗi
} // hết checkCert

// checkText kiểm tra chuỗi bắt buộc: không rỗng, không quá dài, không xuống dòng.
func checkText(field, s string, max int) string { // [tự đặt]
	if strings.TrimSpace(s) == "" { // rỗng
		return field + " is required" // trả lỗi
	} // hết if
	if len(s) > max { // quá dài (tính theo byte)
		return field + " is too long" // trả lỗi
	} // hết if
	if strings.ContainsAny(s, "\n\r") { // có ký tự xuống dòng
		return field + " must be one line" // trả lỗi
	} // hết if
	return "" // không lỗi
} // hết checkText

// mustText từ chối giao dịch nếu có thông báo lỗi.
func mustText(e string) { // [tự đặt]
	if e != "" { // có lỗi
		panic(e) // từ chối giao dịch
	} // hết if
} // hết mustText

// clean bỏ ký tự đảo chiều và ký tự vô hình, để tên không đánh lừa mắt.
func clean(s string) string { // [tự đặt]
	return sanitize.StripBidiAndZeroWidth(s) // dùng hàm có sẵn của Gno
} // hết clean

// mustIssuer trả người cấp, báo lỗi nếu ví chưa đăng ký.
func mustIssuer(addr address) *Issuer { // [tự đặt]
	iss, ok := issuers.Get(addr.String()).(*Issuer) // tìm người cấp
	if !ok {                                        // chưa có trong danh sách
		panic("caller is not a registered issuer") // từ chối giao dịch
	} // hết if
	return iss // trả người cấp
} // hết mustIssuer

// mustCert lấy chứng chỉ theo mã số, không có thì báo lỗi.
func mustCert(id int) *Cert { // [tự đặt]
	c, ok := certs.Get(certKey(id)).(*Cert) // tìm chứng chỉ
	if !ok {                                // không tìm thấy
		panic("certificate not found") // từ chối giao dịch
	} // hết if
	return c // trả chứng chỉ
} // hết mustCert

// isHex64 kiểm tra chuỗi đúng 64 ký tự 0-9, a-f.
func isHex64(s string) bool { // [tự đặt]
	if len(s) != 64 { // sai độ dài
		return false // không hợp lệ
	} // hết if
	for _, r := range s { // duyệt từng ký tự [tự đặt: r]
		if !(r >= '0' && r <= '9' || r >= 'a' && r <= 'f') { // không phải hex
			return false // không hợp lệ
		} // hết if
	} // hết for
	return true // hợp lệ
} // hết isHex64

// certKey đệm số 0 để cây avl sắp đúng thứ tự số.
func certKey(id int) string { // [tự đặt]
	s := strconv.Itoa(id) // đổi số sang chữ [tự đặt]
	for len(s) < 10 {     // chưa đủ 10 ký tự
		s = "0" + s // thêm số 0 phía trước
	} // hết for
	return s // trả khóa
} // hết certKey

// holderKey ghép khóa tra nhanh cho HasCert.
func holderKey(holder, issuer address, title string) string { // [tự đặt]
	return holder.String() + "/" + issuer.String() + "/" + title // ghép 3 phần bằng dấu /
} // hết holderKey

// pageIDs lấy một trang mã số trong chỉ mục dạng "chủ/mã số", mới nhất trước. Trả thêm cờ còn trang sau.
func pageIDs(t *avl.Tree, owner string, page, size int) ([]int, bool) { // [tự đặt]
	ids, skip, more := []int{}, page*size, false                        // kết quả, số khóa bỏ qua, còn trang sau [tự đặt]
	t.ReverseIterate(owner+"/", owner+"0", func(k string, _ any) bool { // duyệt khóa của chủ này; '0' đứng ngay sau '/'
		if skip > 0 { // chưa tới trang cần xem
			skip--       // bỏ qua khóa này
			return false // đi tiếp
		} // hết if
		if len(ids) == size { // đã đủ một trang
			more = true // còn khóa phía sau
			return true // dừng
		} // hết if
		id, _ := strconv.Atoi(k[len(owner)+1:]) // lấy mã số từ khóa [tự đặt]
		ids = append(ids, id)                   // ghi mã số
		return false                            // đi tiếp
	}) // hết duyệt
	return ids, more // trả trang và cờ
} // hết pageIDs
