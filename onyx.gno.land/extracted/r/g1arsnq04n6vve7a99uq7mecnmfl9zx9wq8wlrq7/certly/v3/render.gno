package certly // phần giao diện gnoweb của realm Certly

import ( // thư viện dùng để dựng trang
	"strconv" // đổi số sang chữ
	"strings" // xử lý chuỗi
	"time"    // đổi giây Unix sang ngày giờ

	"gno.land/p/nt/markdown/sanitize/v0" // làm sạch chữ người dùng nhập trước khi hiện
) // hết import

const base = "/r/g1arsnq04n6vve7a99uq7mecnmfl9zx9wq8wlrq7/certly/v3" // đường dẫn web của realm [tự đặt]

const latestRows = 10 // số chứng chỉ mới nhất trên trang chủ [tự đặt]

const pageRows = 20 // số chứng chỉ mỗi trang ở trang người cấp và hồ sơ người nhận [tự đặt]

// Render trả về trang markdown cho gnoweb. Tên và chữ ký do Gno quy định.
func Render(path string) string {
	route, query := path, ""                   // tách phần đường dẫn và phần sau dấu ? [tự đặt]
	if i := strings.Index(path, "?"); i >= 0 { // có dấu ?
		route, query = path[:i], path[i+1:] // cắt làm hai
	} // hết if
	switch { // chọn trang theo đường dẫn
	case route == "": // trang chủ
		return renderHome() // dựng trang chủ
	case route == "guide": // trang hướng dẫn
		return renderGuide() // dựng trang hướng dẫn
	case route == "check": // kết quả form tra cứu
		return renderCertByText(queryValue(query, "id"), "") // đọc mã số từ form
	case route == "verify": // kết quả form so mã băm PDF
		return renderCertByText(queryValue(query, "id"), queryValue(query, "hash")) // hiện chứng chỉ kèm kết quả so
	case strings.HasPrefix(route, "cert/"): // trang một chứng chỉ
		return renderCertByText(strings.TrimPrefix(route, "cert/"), "") // dựng trang chứng chỉ
	case strings.HasPrefix(route, "ref/"): // link in trên PDF: ref/<ví người cấp>/<mã tự đặt>
		id, ok := refs.Get(strings.TrimPrefix(route, "ref/")).(int) // tìm mã số [tự đặt]
		if !ok {                                                    // chưa có
			return notFound("This issuer has not issued a certificate with that reference. If it is printed on a PDF, do not trust the PDF.") // cảnh báo
		} // hết if
		return renderCertByText(strconv.Itoa(id), "") // dựng trang chứng chỉ
	case strings.HasPrefix(route, "issuer/"): // trang một người cấp
		return renderIssuer(strings.TrimPrefix(route, "issuer/"), pageNum(query)) // dựng trang người cấp
	case strings.HasPrefix(route, "holder/"): // hồ sơ một người nhận
		return renderHolder(strings.TrimPrefix(route, "holder/"), pageNum(query)) // dựng hồ sơ người nhận
	} // hết switch
	return "# Page not found\n\n[Back to Certly](" + base + ")\n" // đường dẫn lạ
} // hết Render

// renderHome dựng trang chủ kiểu hai cửa: kiểm tra và cấp.
func renderHome() string { // [tự đặt]
	var b strings.Builder                                                                                                                                                              // bộ ghép chuỗi [tự đặt: b]
	b.WriteString("# Certly\n\n")                                                                                                                                                      // tên sản phẩm
	b.WriteString("Certificates anyone can check. Each one is signed on-chain by the wallet of the school, club or event that issued it, and stays public even if it is revoked.\n\n") // một câu nói rõ đây là gì
	b.WriteString("<gno-columns>\n\n")                                                                                                                                                 // mở 2 cột
	b.WriteString("## <gno-icon name=\"search\" /> I need to check\n\n")                                                                                                               // cửa 1: người kiểm tra
	b.WriteString("Someone sent you a Certly ID or link. Enter the ID to see who issued it, to whom, and whether it is still valid. No wallet needed.\n\n")                            // giải thích ngắn
	b.WriteString("<gno-form path=\"check\">\n<gno-input name=\"id\" type=\"number\" placeholder=\"Certificate ID, for example 1\" />\n</gno-form>\n\n")                               // ô nhập mã số
	b.WriteString("<gno-columns-sep />\n\n")                                                                                                                                           // ngăn cột
	b.WriteString("## <gno-icon name=\"shield-check\" /> I need to issue\n\n")                                                                                                         // cửa 2: người cấp
	b.WriteString("Register your school, club or event once. Then sign certificates from your wallet, one at a time or up to 50 at once, and revoke any you issued by mistake.\n\n")   // giải thích ngắn
	b.WriteString("<gno-button href=\"" + base + ":guide\" label=\"Open the guide\" />\n\n")                                                                                           // nút sang trang hướng dẫn
	b.WriteString("</gno-columns>\n\n")                                                                                                                                                // đóng cột
	b.WriteString("## Latest certificates\n\n")                                                                                                                                        // tiêu đề bảng
	if certs.Size() == 0 {                                                                                                                                                             // chưa có chứng chỉ nào
		b.WriteString("No certificates yet. The first one will appear here as soon as an issuer signs it.\n") // trạng thái rỗng
		return b.String()                                                                                     // trả trang
	} // hết if
	ids := []int{}                                                           // mã số cần hiện [tự đặt]
	certs.ReverseIterateByOffset(0, latestRows, func(_ string, v any) bool { // duyệt từ mới nhất
		ids = append(ids, v.(*Cert).ID) // ghi mã số
		return false                    // đi tiếp
	}) // hết duyệt
	b.WriteString(certTable(ids))                                                                                                                                    // bảng chứng chỉ
	b.WriteString("\n" + plural(certs.Size(), "certificate") + " issued by " + plural(issuers.Size(), "issuer") + ", " + strconv.Itoa(revokedCount) + " revoked.\n") // một dòng thống kê
	return b.String()                                                                                                                                                // trả trang
} // hết renderHome

// renderCertByText đổi chữ sang số rồi dựng trang chứng chỉ; hash khác rỗng thì so với mã băm đã lưu.
func renderCertByText(text, hash string) string { // [tự đặt]
	id, err := strconv.Atoi(strings.TrimSpace(text)) // đổi chữ sang số [tự đặt: id, err]
	if err != nil || id <= 0 {                       // không phải số dương
		return notFound("That is not a certificate ID. IDs are whole numbers such as 1, 2 or 3.") // báo lỗi nhập
	} // hết if
	c, ok := certs.Get(certKey(id)).(*Cert) // tìm chứng chỉ
	if !ok {                                // không có
		return notFound("No certificate has ID " + strconv.Itoa(id) + ". Check the number on the certificate and try again.") // báo không tìm thấy
	} // hết if
	return renderCert(c, strings.TrimSpace(hash)) // dựng trang chứng chỉ
} // hết renderCertByText

// renderCert dựng trang một chứng chỉ: kết luận trước, chi tiết sau.
func renderCert(c *Cert, hash string) string { // [tự đặt]
	iss := issuers.Get(c.Issuer.String()).(*Issuer)               // người cấp, luôn tồn tại [tự đặt: iss]
	var b strings.Builder                                         // bộ ghép chuỗi
	b.WriteString("# Certificate " + strconv.Itoa(c.ID) + "\n\n") // tiêu đề có mã số
	if hash != "" {                                               // vừa gửi form so mã băm
		if VerifyFile(c.ID, hash) { // khớp và còn hiệu lực
			b.WriteString("> [!SUCCESS]\n> **The PDF matches.** Its fingerprint is the one the issuer signed.\n\n") // báo khớp
		} else { // không khớp
			b.WriteString("> [!WARNING]\n> **The PDF does not match** this certificate, or the certificate is revoked. Do not trust that file.\n\n") // báo không khớp
		} // hết if
	} // hết if
	if c.Revoked { // đã thu hồi
		b.WriteString("> [!CAUTION]\n> **Revoked.** " + sanitize.InlineText(c.IssuerName) + " withdrew this certificate. Reason: " + sanitize.InlineText(c.RevokeReason) + "\n\n") // kết luận: đã thu hồi
	} else { // còn hiệu lực
		b.WriteString("> [!SUCCESS]\n> **Valid.** Signed on-chain and not revoked. The signing wallet calls itself \"" + sanitize.InlineText(c.IssuerName) + "\". Certly does not check who owns that wallet.\n\n") // kết luận: hợp lệ
	} // hết if
	if iss.Accreditor != "" && !accredited(iss) { // kiểm định đã bị rút
		b.WriteString("> [!WARNING]\n> **Accreditation withdrawn.** The accreditor of this issuer no longer stands behind it. The certificate itself was not revoked.\n\n") // cảnh báo, bằng vẫn còn
	} // hết if
	b.WriteString("| Field | Value |\n|---|---|\n")                                                                              // mở bảng 2 cột
	b.WriteString("| Recipient | " + sanitize.TableCell(c.RecipientName) + " |\n")                                               // người nhận
	b.WriteString("| Course or award | " + sanitize.TableCell(c.Title) + " |\n")                                                 // tên khóa
	b.WriteString("| Issued by | [" + sanitize.TableCell(c.IssuerName) + "](" + base + ":issuer/" + iss.Addr.String() + ") |\n") // người cấp, có link
	b.WriteString("| Issuer accreditation | " + accreditation(iss) + " |\n")                                                     // tình trạng kiểm định
	b.WriteString("| Reference | `" + c.Ref + "` |\n")                                                                           // mã người cấp tự đặt
	b.WriteString("| Issuer wallet | `" + iss.Addr.String() + "` |\n")                                                           // địa chỉ ví người cấp
	recipient, accepted := "Not linked", "No wallet linked"                                                                      // mặc định chưa gắn ví [tự đặt]
	if c.RecipientAddr != "" {                                                                                                   // có ví người nhận
		recipient = "[`" + c.RecipientAddr.String() + "`](" + base + ":holder/" + c.RecipientAddr.String() + ")" // link tới hồ sơ người nhận
		accepted = "Not yet"                                                                                     // chưa xác nhận
		if c.Accepted {                                                                                          // đã xác nhận
			accepted = "<gno-icon name=\"check-circle\" /> Yes, signed by the recipient wallet" // ghi đã xác nhận
		} // hết if
	} // hết if
	b.WriteString("| Recipient wallet | " + recipient + " |\n")                                                                                          // ví người nhận
	b.WriteString("| Accepted by recipient | " + accepted + " |\n")                                                                                      // người nhận đã xác nhận chưa
	b.WriteString("| Issued | " + time.Unix(c.IssuedAt, 0).UTC().Format("2006-01-02 15:04 UTC") + ", block " + strconv.FormatInt(c.Height, 10) + " |\n") // thời điểm cấp
	file := "No file attached"                                                                                                                           // mặc định không gắn file [tự đặt]
	if c.FileHash != "" {                                                                                                                                // có mã băm
		file = "`" + c.FileHash + "`" // hiện mã băm
	} // hết if
	b.WriteString("| PDF fingerprint (SHA-256) | " + file + " |\n\n") // mã băm file
	if c.FileHash != "" {                                             // có file thì cho so khớp ngay trên trang
		b.WriteString("## Check the PDF you received\n\n")                                                                                                                                                                                                     // tiêu đề phần so file
		b.WriteString("Compute the file's SHA-256 fingerprint and paste it below. Windows PowerShell: `Get-FileHash certificate.pdf`. macOS or Linux: `shasum -a 256 certificate.pdf`.\n\n")                                                                   // cách lấy mã băm
		b.WriteString("<gno-form path=\"verify\">\n<gno-input name=\"id\" type=\"number\" value=\"" + strconv.Itoa(c.ID) + "\" readonly=\"true\" />\n<gno-input name=\"hash\" type=\"text\" placeholder=\"Paste the SHA-256 of the PDF\" />\n</gno-form>\n\n") // form so mã băm, mã số điền sẵn
	} // hết if
	b.WriteString("> [!INFO]\n> **What this proves.** The wallet `" + iss.Addr.String() + "` issued this certificate. To confirm that wallet belongs to " + sanitize.InlineText(c.IssuerName) + ", look for the same address on their website: " + sanitize.InlineText(iss.Website) + "\n\n") // nói rõ chain chứng minh gì, không chứng minh gì
	b.WriteString("[Check another certificate](" + base + ")\n")                                                                                                                                                                                                                              // quay về trang chủ
	return b.String()                                                                                                                                                                                                                                                                         // trả trang
} // hết renderCert

// renderIssuer dựng trang một người cấp, có phân trang.
func renderIssuer(addr string, page int) string { // [tự đặt]
	iss, ok := issuers.Get(addr).(*Issuer) // tìm người cấp
	if !ok {                               // không có
		return notFound("No issuer is registered with this wallet address.") // báo không tìm thấy
	} // hết if
	var b strings.Builder                                                                                                                   // bộ ghép chuỗi
	b.WriteString("# " + sanitize.InlineText(iss.Name) + "\n\n")                                                                            // tên người cấp
	b.WriteString("| Field | Value |\n|---|---|\n")                                                                                         // mở bảng 2 cột
	b.WriteString("| Wallet | `" + iss.Addr.String() + "` |\n")                                                                             // địa chỉ ví
	b.WriteString("| Website | " + sanitize.TableCell(iss.Website) + " |\n")                                                                // website, hiện dạng chữ để tránh link lừa
	b.WriteString("| Accreditation | " + accreditation(iss) + " |\n")                                                                       // tình trạng kiểm định
	b.WriteString("| Registered at block | " + strconv.FormatInt(iss.Height, 10) + " |\n")                                                  // block đăng ký
	b.WriteString("| Certificates issued | " + strconv.Itoa(iss.Count) + " |\n\n")                                                          // số chứng chỉ
	b.WriteString("> [!INFO]\n> Anyone can register any name. Trust this issuer only if their website shows the wallet address above.\n\n") // cảnh báo đúng mức tin cậy
	if iss.Count == 0 {                                                                                                                     // chưa cấp gì
		b.WriteString("This issuer has not signed any certificates yet.\n") // trạng thái rỗng
		return b.String()                                                   // trả trang
	} // hết if
	b.WriteString("## Certificates\n\n")                                                                   // tiêu đề bảng
	b.WriteString(pagedTable(iss.LastID, func(c *Cert) int { return c.PrevIssued }, "issuer/"+addr, page)) // bảng có phân trang
	return b.String()                                                                                      // trả trang
} // hết renderIssuer

// renderHolder dựng hồ sơ một ví người nhận: mọi chứng chỉ gắn với ví đó, có phân trang.
func renderHolder(addr string, page int) string { // [tự đặt]
	if !address(addr).IsValid() { // địa chỉ sai định dạng
		return notFound("That is not a valid wallet address.") // báo lỗi nhập
	} // hết if
	var b strings.Builder                                                                                                                                                                            // bộ ghép chuỗi
	b.WriteString("# Certificates held by `" + addr + "`\n\n")                                                                                                                                       // tiêu đề
	b.WriteString("One link for every certificate issued to this wallet. Share it on a CV or profile. \"Accepted\" means the wallet owner confirmed the certificate with a signed transaction.\n\n") // giải thích
	last, _ := holders.Get(addr).(int)                                                                                                                                                               // chứng chỉ mới nhất của ví [tự đặt]
	if last == 0 {                                                                                                                                                                                   // không có
		b.WriteString("No certificates are linked to this wallet yet.\n") // trạng thái rỗng
		return b.String()                                                 // trả trang
	} // hết if
	b.WriteString(pagedTable(last, func(c *Cert) int { return c.PrevHeld }, "holder/"+addr, page)) // bảng có phân trang
	return b.String()                                                                              // trả trang
} // hết renderHolder

// accredited cho biết đơn vị kiểm định mà người cấp khai có còn công nhận họ không.
func accredited(iss *Issuer) bool { // [tự đặt]
	return iss.Accreditor != "" && HasCert(iss.Addr, iss.Accreditor, AccreditedTitle) // đọc trạng thái hiện tại
} // hết accredited

// accreditation mô tả tình trạng kiểm định cho một ô trong bảng.
func accreditation(iss *Issuer) string { // [tự đặt]
	if iss.Accreditor == "" { // chưa khai
		return "None declared" // không có
	} // hết if
	acc := issuers.Get(iss.Accreditor.String()).(*Issuer)                                                                      // đơn vị kiểm định, luôn đã đăng ký vì đã cấp chứng chỉ [tự đặt]
	who := "[" + sanitize.TableCell(acc.Name) + "](" + base + ":issuer/" + acc.Addr.String() + ") `" + acc.Addr.String() + "`" // tên kèm ví [tự đặt]
	if !accredited(iss) {                                                                                                      // đã bị rút
		return "<gno-icon name=\"close-circle\" /> Withdrawn by " + who // báo đã rút
	} // hết if
	return "<gno-icon name=\"check-circle\" /> Accredited by " + who // đang được công nhận
} // hết accreditation

// pagedTable dựng bảng chứng chỉ của một trang kèm link trang trước, trang sau.
func pagedTable(last int, prev func(*Cert) int, route string, page int) string { // [tự đặt]
	ids, more := pageIDs(last, prev, page, pageRows) // lấy một trang [tự đặt]
	if len(ids) == 0 {                               // trang trống
		return "No certificates on this page.\n" // báo trang trống
	} // hết if
	out := certTable(ids) // bảng của trang này [tự đặt]
	nav := []string{}     // các link điều hướng [tự đặt]
	if page > 0 {         // có trang trước
		nav = append(nav, "[Newer]("+base+":"+route+"?page="+strconv.Itoa(page-1)+")") // link trang trước
	} // hết if
	if more { // còn trang sau
		nav = append(nav, "[Older]("+base+":"+route+"?page="+strconv.Itoa(page+1)+")") // link trang sau
	} // hết if
	if len(nav) > 0 { // có link điều hướng
		out += "\nPage " + strconv.Itoa(page+1) + ". " + strings.Join(nav, " - ") + "\n" // ghi số trang và link
	} // hết if
	return out // trả bảng
} // hết pagedTable

// renderGuide dựng trang hướng dẫn, có form gửi giao dịch qua ví trên gnoweb.
func renderGuide() string { // [tự đặt]
	var b strings.Builder                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                               // bộ ghép chuỗi
	b.WriteString("# Guide\n\n")                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                        // tiêu đề
	b.WriteString("Each form below sends a transaction signed by your wallet. You pay a small network fee and a storage deposit for the data you add.\n\n> [!WARNING]\n> Names are public and permanent. Revoking a certificate does not erase it. Get the person's consent, or use initials or a student code.\n\n")                                                                                                                                                                                                                                                   // giải thích chung
	b.WriteString("## 1. Register your organization\n\n")                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                               // bước 1
	b.WriteString("Do this once. Use your real name and the website where you will publish this wallet address, so people can confirm it is you.\n\n")                                                                                                                                                                                                                                                                                                                                                                                                                  // giải thích bước 1
	b.WriteString("<gno-form exec=\"RegisterIssuer\">\n<gno-input name=\"name\" type=\"text\" placeholder=\"Organization name, up to 64 characters\" />\n<gno-input name=\"website\" type=\"text\" placeholder=\"https://your-website.example\" />\n</gno-form>\n\n")                                                                                                                                                                                                                                                                                                   // form đăng ký
	b.WriteString("## 2. Issue a certificate\n\nPick your own reference, such as `grb-2026-001`. The check link is `" + base + ":ref/<your wallet>/<reference>`, so you can print it or a QR code on the PDF before you compute the PDF's fingerprint.\n\n")                                                                                                                                                                                                                                                                                                            // bước 2
	b.WriteString("Recipient wallet and PDF fingerprint are optional. Leave them empty if you do not have them. The fingerprint is the SHA-256 of the PDF you send the recipient.\n\n")                                                                                                                                                                                                                                                                                                                                                                                 // giải thích bước 2
	b.WriteString("<gno-form exec=\"Issue\">\n<gno-input name=\"ref\" type=\"text\" placeholder=\"Reference: a-z, 0-9 or -, up to 40 characters\" />\n<gno-input name=\"recipientName\" type=\"text\" placeholder=\"Recipient name\" />\n<gno-input name=\"recipientAddr\" type=\"text\" placeholder=\"Recipient wallet g1... (optional)\" />\n<gno-input name=\"title\" type=\"text\" placeholder=\"Course or award, up to 100 characters\" />\n<gno-input name=\"fileHash\" type=\"text\" placeholder=\"PDF SHA-256, 64 characters (optional)\" />\n</gno-form>\n\n") // form cấp 1 chứng chỉ
	b.WriteString("## 3. Issue to a whole class\n\n")                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                   // bước 3
	b.WriteString("Up to 50 people in one transaction. Write each person as `reference|wallet|fingerprint|name` and separate people with `;`. Wallet and fingerprint may be empty, for example `w-01|g1...||Lan;w-02|||Minh`. Names cannot contain `;`.\n\n")                                                                                                                                                                                                                                                                                                           // giải thích bước 3
	b.WriteString("<gno-form exec=\"IssueBatch\">\n<gno-input name=\"title\" type=\"text\" placeholder=\"Course or award\" />\n<gno-input name=\"recipients\" type=\"text\" placeholder=\"w-01|g1...||Lan;w-02|||Minh\" />\n</gno-form>\n\n")                                                                                                                                                                                                                                                                                                                           // form cấp hàng loạt
	b.WriteString("## 4. Revoke a certificate\n\n")                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                     // bước 4
	b.WriteString("Only the issuer can revoke. The certificate stays visible, marked as revoked with your reason.\n\n")                                                                                                                                                                                                                                                                                                                                                                                                                                                 // giải thích bước 4
	b.WriteString("<gno-form exec=\"Revoke\">\n<gno-input name=\"id\" type=\"number\" placeholder=\"Certificate ID\" />\n<gno-input name=\"reason\" type=\"text\" placeholder=\"Reason, up to 140 characters\" />\n</gno-form>\n\n")                                                                                                                                                                                                                                                                                                                                    // form thu hồi
	b.WriteString("## 5. For recipients: accept your certificate\n\n")                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                  // bước 5
	b.WriteString("If a certificate is linked to your wallet, sign this once to confirm it is yours. The certificate page then shows it as accepted.\n\n")                                                                                                                                                                                                                                                                                                                                                                                                              // giải thích bước 5
	b.WriteString("<gno-form exec=\"Accept\">\n<gno-input name=\"id\" type=\"number\" placeholder=\"Certificate ID\" />\n</gno-form>\n\n")                                                                                                                                                                                                                                                                                                                                                                                                                              // form xác nhận
	b.WriteString("## 6. Accreditation\n\n")                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                            // bước 6
	b.WriteString("An accreditor registers as an issuer and issues a certificate titled `" + AccreditedTitle + "` to the school's wallet. The school then names its accreditor here. If the accreditor revokes that certificate, every page and realm that relies on it sees the change at once.\n\n")                                                                                                                                                                                                                                                                  // giải thích bước 6
	b.WriteString("<gno-form exec=\"SetAccreditor\">\n<gno-input name=\"accreditor\" type=\"text\" placeholder=\"Accreditor wallet g1...\" />\n</gno-form>\n\n")                                                                                                                                                                                                                                                                                                                                                                                                        // form khai đơn vị kiểm định
	b.WriteString("## For developers\n\n")                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                              // phần cho dev
	b.WriteString("Read-only checks your realm can call: `IsValid(id)`, `VerifyFile(id, fileHash)`, `HasCert(holder, issuer, title)` and `HasCertUnder(holder, issuer, accreditor, title)`. Events for indexers: `IssuerRegistered`, `CertIssued`, `CertRevoked`, `CertAccepted`, `AccreditorSet`.\n\n")                                                                                                                                                                                                                                                                // liệt kê getter và event
	b.WriteString("[Back to Certly](" + base + ")\n")                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                   // quay về
	return b.String()                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                   // trả trang
} // hết renderGuide

// certTable dựng bảng các chứng chỉ theo danh sách mã số.
func certTable(ids []int) string { // [tự đặt]
	var b strings.Builder                                                     // bộ ghép chuỗi
	b.WriteString("| ID | Course or award | Recipient | Issuer | Status |\n") // dòng tiêu đề
	b.WriteString("|---|---|---|---|---|\n")                                  // dòng kẻ
	for _, id := range ids {                                                  // duyệt mã số
		c := certs.Get(certKey(id)).(*Cert)                  // lấy chứng chỉ
		status := "<gno-icon name=\"check-circle\" /> Valid" // trạng thái mặc định [tự đặt]
		if c.Revoked {                                       // đã thu hồi
			status = "<gno-icon name=\"close-circle\" /> Revoked" // đổi trạng thái
		} else if c.Accepted { // còn hiệu lực và đã xác nhận
			status += ", accepted" // thêm chữ đã xác nhận
		} // hết if
		b.WriteString("| [" + strconv.Itoa(id) + "](" + base + ":cert/" + strconv.Itoa(id) + ") | " + sanitize.TableCell(c.Title) + " | " + sanitize.TableCell(c.RecipientName) + " | " + sanitize.TableCell(c.IssuerName) + " | " + status + " |\n") // một dòng
	} // hết for
	return b.String() // trả bảng
} // hết certTable

// notFound dựng trang báo lỗi tra cứu kèm ô nhập lại.
func notFound(msg string) string { // [tự đặt]
	return "# Not found\n\n> [!WARNING]\n> " + msg + "\n\n<gno-form path=\"check\">\n<gno-input name=\"id\" type=\"number\" placeholder=\"Certificate ID\" />\n</gno-form>\n\n[Back to Certly](" + base + ")\n" // thông báo và ô nhập lại
} // hết notFound

// queryValue lấy giá trị của một khóa trong chuỗi "a=1&b=2".
func queryValue(query, key string) string { // [tự đặt]
	for _, kv := range strings.Split(query, "&") { // duyệt từng cặp [tự đặt: kv]
		if strings.HasPrefix(kv, key+"=") { // đúng khóa cần tìm
			return strings.TrimPrefix(kv, key+"=") // trả giá trị
		} // hết if
	} // hết for
	return "" // không có
} // hết queryValue

// pageNum đọc số trang từ "page=N", sai hoặc âm thì về trang đầu.
func pageNum(query string) int { // [tự đặt]
	n, err := strconv.Atoi(queryValue(query, "page")) // đổi chữ sang số [tự đặt]
	if err != nil || n < 0 || n > 500 {               // sai, âm hoặc quá lớn (giới hạn để không tốn gas)
		return 0 // về trang đầu
	} // hết if
	return n // trả số trang
} // hết pageNum

// plural ghép số với danh từ, thêm s khi khác 1.
func plural(n int, word string) string { // [tự đặt]
	if n == 1 { // đúng 1
		return "1 " + word // số ít
	} // hết if
	return strconv.Itoa(n) + " " + word + "s" // số nhiều
} // hết plural
