package certly // phần giao diện gnoweb của realm Certly

import ( // thư viện dùng để dựng trang
	"strconv" // đổi số sang chữ
	"strings" // xử lý chuỗi

	"gno.land/p/nt/markdown/sanitize/v0" // làm sạch chữ người dùng nhập trước khi hiện
) // hết import

const base = "/r/g1arsnq04n6vve7a99uq7mecnmfl9zx9wq8wlrq7/certly/v1" // đường dẫn web của realm [tự đặt]

const latestRows = 10 // số chứng chỉ mới nhất trên trang chủ [tự đặt]

const issuerRows = 20 // số chứng chỉ hiện trên trang người cấp [tự đặt]

// Render trả về trang markdown cho gnoweb. Tên và chữ ký do Gno quy định.
func Render(path string) string {
	route, query := path, ""                   // tách phần đường dẫn và phần sau dấu ? [tự đặt]
	if i := strings.Index(path, "?"); i >= 0 { // có dấu ?
		route, query = path[:i], path[i+1:] // cắt làm hai
	} // hết if
	switch { // chọn trang theo đường dẫn
	case route == "": // trang chủ
		return renderHome() // dựng trang chủ
	case route == "guide": // trang hướng dẫn người cấp
		return renderGuide() // dựng trang hướng dẫn
	case route == "check": // kết quả form tra cứu
		return renderCheck(query) // đọc mã số từ form
	case strings.HasPrefix(route, "cert/"): // trang một chứng chỉ
		return renderCertByText(strings.TrimPrefix(route, "cert/")) // dựng trang chứng chỉ
	case strings.HasPrefix(route, "issuer/"): // trang một người cấp
		return renderIssuer(strings.TrimPrefix(route, "issuer/")) // dựng trang người cấp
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
	b.WriteString("<gno-button href=\"" + base + ":guide\" label=\"Open the issuer guide\" />\n\n")                                                                                    // nút sang trang hướng dẫn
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

// renderCheck đọc "id=..." từ form tra cứu rồi hiện chứng chỉ.
func renderCheck(query string) string { // [tự đặt]
	for _, kv := range strings.Split(query, "&") { // duyệt từng cặp khóa=giá trị [tự đặt: kv]
		if strings.HasPrefix(kv, "id=") { // tìm khóa id
			return renderCertByText(strings.TrimPrefix(kv, "id=")) // hiện chứng chỉ
		} // hết if
	} // hết for
	return renderCertByText("") // không có id thì báo lỗi nhập
} // hết renderCheck

// renderCertByText đổi chữ sang số rồi dựng trang chứng chỉ, có thông báo lỗi dễ hiểu.
func renderCertByText(text string) string { // [tự đặt]
	id, err := strconv.Atoi(strings.TrimSpace(text)) // đổi chữ sang số [tự đặt: id, err]
	if err != nil || id <= 0 {                       // không phải số dương
		return notFound("That is not a certificate ID. IDs are whole numbers such as 1, 2 or 3.") // báo lỗi nhập
	} // hết if
	c, ok := certs.Get(certKey(id)).(*Cert) // tìm chứng chỉ
	if !ok {                                // không có
		return notFound("No certificate has ID " + strconv.Itoa(id) + ". Check the number on the certificate and try again.") // báo không tìm thấy
	} // hết if
	return renderCert(c) // dựng trang chứng chỉ
} // hết renderCertByText

// renderCert dựng trang một chứng chỉ: kết luận trước, chi tiết sau.
func renderCert(c *Cert) string { // [tự đặt]
	iss := issuers.Get(c.Issuer.String()).(*Issuer)               // người cấp, luôn tồn tại [tự đặt: iss]
	var b strings.Builder                                         // bộ ghép chuỗi
	b.WriteString("# Certificate " + strconv.Itoa(c.ID) + "\n\n") // tiêu đề có mã số
	if c.Revoked {                                                // đã thu hồi
		b.WriteString("> [!CAUTION]\n> **Revoked.** " + sanitize.InlineText(c.IssuerName) + " withdrew this certificate. Reason: " + sanitize.InlineText(c.RevokeReason) + "\n\n") // kết luận: đã thu hồi
	} else { // còn hiệu lực
		b.WriteString("> [!SUCCESS]\n> **Valid.** Signed on-chain by " + sanitize.InlineText(c.IssuerName) + " and not revoked.\n\n") // kết luận: hợp lệ
	} // hết if
	b.WriteString("| Field | Value |\n|---|---|\n")                                                                              // mở bảng 2 cột
	b.WriteString("| Recipient | " + sanitize.TableCell(c.RecipientName) + " |\n")                                               // người nhận
	b.WriteString("| Course or award | " + sanitize.TableCell(c.Title) + " |\n")                                                 // tên khóa
	b.WriteString("| Issued by | [" + sanitize.TableCell(c.IssuerName) + "](" + base + ":issuer/" + iss.Addr.String() + ") |\n") // người cấp, có link
	b.WriteString("| Issuer wallet | `" + iss.Addr.String() + "` |\n")                                                           // địa chỉ ví người cấp
	recipient := "Not linked"                                                                                                    // mặc định chưa gắn ví [tự đặt]
	if c.RecipientAddr != "" {                                                                                                   // có ví người nhận
		recipient = "`" + c.RecipientAddr.String() + "`" // hiện địa chỉ
	} // hết if
	b.WriteString("| Recipient wallet | " + recipient + " |\n")                                                                            // ví người nhận
	b.WriteString("| Issued | " + c.IssuedAt.UTC().Format("2006-01-02 15:04 UTC") + ", block " + strconv.FormatInt(c.Height, 10) + " |\n") // thời điểm cấp
	file := "No file attached"                                                                                                             // mặc định không gắn file [tự đặt]
	if c.FileHash != "" {                                                                                                                  // có mã băm
		file = "`" + c.FileHash + "`" // hiện mã băm
	} // hết if
	b.WriteString("| PDF fingerprint (SHA-256) | " + file + " |\n\n") // mã băm file
	if c.FileHash != "" {                                             // có file thì hướng dẫn so khớp
		b.WriteString("## Check the PDF you received\n\n")                                                                                             // tiêu đề phần so file
		b.WriteString("Compute the file's SHA-256 fingerprint and compare it with the one above. Any change to the file changes the fingerprint.\n\n") // giải thích
		b.WriteString("- Windows PowerShell: `Get-FileHash certificate.pdf`\n- macOS or Linux: `shasum -a 256 certificate.pdf`\n\n")                   // lệnh cho từng hệ điều hành
	} // hết if
	b.WriteString("> [!INFO]\n> **What this proves.** The wallet `" + iss.Addr.String() + "` issued this certificate. To confirm that wallet belongs to " + sanitize.InlineText(c.IssuerName) + ", look for the same address on their website: " + sanitize.InlineText(iss.Website) + "\n\n") // nói rõ chain chứng minh gì, không chứng minh gì
	b.WriteString("[Check another certificate](" + base + ")\n")                                                                                                                                                                                                                              // quay về trang chủ
	return b.String()                                                                                                                                                                                                                                                                         // trả trang
} // hết renderCert

// renderIssuer dựng trang một người cấp và các chứng chỉ họ đã cấp.
func renderIssuer(addr string) string { // [tự đặt]
	iss, ok := issuers.Get(addr).(*Issuer) // tìm người cấp
	if !ok {                               // không có
		return notFound("No issuer is registered with this wallet address.") // báo không tìm thấy
	} // hết if
	latest := []int{}                                                        // mã số mới nhất trước, tối đa 20 [tự đặt]
	byIssuer.ReverseIterate(addr+"/", addr+"0", func(k string, _ any) bool { // duyệt khóa của người cấp này, từ mới tới cũ; '0' đứng ngay sau '/'
		id, _ := strconv.Atoi(k[len(addr)+1:]) // lấy mã số từ khóa [tự đặt]
		latest = append(latest, id)            // ghi mã số
		return len(latest) >= issuerRows       // đủ 20 thì dừng
	}) // hết duyệt
	var b strings.Builder                                                                                                                   // bộ ghép chuỗi
	b.WriteString("# " + sanitize.InlineText(iss.Name) + "\n\n")                                                                            // tên người cấp
	b.WriteString("| Field | Value |\n|---|---|\n")                                                                                         // mở bảng 2 cột
	b.WriteString("| Wallet | `" + iss.Addr.String() + "` |\n")                                                                             // địa chỉ ví
	b.WriteString("| Website | " + sanitize.TableCell(iss.Website) + " |\n")                                                                // website, hiện dạng chữ để tránh link lừa
	b.WriteString("| Registered at block | " + strconv.FormatInt(iss.Height, 10) + " |\n")                                                  // block đăng ký
	b.WriteString("| Certificates issued | " + strconv.Itoa(iss.Count) + " |\n\n")                                                          // số chứng chỉ
	b.WriteString("> [!INFO]\n> Anyone can register any name. Trust this issuer only if their website shows the wallet address above.\n\n") // cảnh báo đúng mức tin cậy
	if iss.Count == 0 {                                                                                                                     // chưa cấp gì
		b.WriteString("This issuer has not signed any certificates yet.\n") // trạng thái rỗng
		return b.String()                                                   // trả trang
	} // hết if
	b.WriteString("## Certificates\n\n") // tiêu đề bảng
	b.WriteString(certTable(latest))     // bảng chứng chỉ
	if iss.Count > issuerRows {          // còn nhiều hơn số hiện
		b.WriteString("\nShowing the latest " + strconv.Itoa(issuerRows) + ". Open any older certificate by its ID.\n") // nói rõ đang rút gọn
	} // hết if
	return b.String() // trả trang
} // hết renderIssuer

// renderGuide dựng trang hướng dẫn người cấp, có form gửi giao dịch qua ví trên gnoweb.
func renderGuide() string { // [tự đặt]
	var b strings.Builder                                                                                                                                                                                                                                                                                                                                                                                                                                       // bộ ghép chuỗi
	b.WriteString("# Issuer guide\n\n")                                                                                                                                                                                                                                                                                                                                                                                                                         // tiêu đề
	b.WriteString("Each form below sends a transaction signed by your wallet. You pay a small network fee and a storage deposit for the data you add. Fill the forms in order.\n\n")                                                                                                                                                                                                                                                                            // giải thích chung
	b.WriteString("## 1. Register your organization\n\n")                                                                                                                                                                                                                                                                                                                                                                                                       // bước 1
	b.WriteString("Do this once. Use your real name and the website where you will publish this wallet address, so people can confirm it is you.\n\n")                                                                                                                                                                                                                                                                                                          // giải thích bước 1
	b.WriteString("<gno-form exec=\"RegisterIssuer\">\n<gno-input name=\"name\" type=\"text\" placeholder=\"Organization name, up to 64 characters\" />\n<gno-input name=\"website\" type=\"text\" placeholder=\"https://your-website.example\" />\n</gno-form>\n\n")                                                                                                                                                                                           // form đăng ký
	b.WriteString("## 2. Issue a certificate\n\n")                                                                                                                                                                                                                                                                                                                                                                                                              // bước 2
	b.WriteString("Recipient wallet and PDF fingerprint are optional. Leave them empty if you do not have them. The fingerprint is the SHA-256 of the PDF you send the recipient.\n\n")                                                                                                                                                                                                                                                                         // giải thích bước 2
	b.WriteString("<gno-form exec=\"Issue\">\n<gno-input name=\"recipientName\" type=\"text\" placeholder=\"Recipient name\" />\n<gno-input name=\"recipientAddr\" type=\"text\" placeholder=\"Recipient wallet g1... (optional)\" />\n<gno-input name=\"title\" type=\"text\" placeholder=\"Course or award, up to 100 characters\" />\n<gno-input name=\"fileHash\" type=\"text\" placeholder=\"PDF SHA-256, 64 characters (optional)\" />\n</gno-form>\n\n") // form cấp 1 chứng chỉ
	b.WriteString("## 3. Issue to a whole class\n\n")                                                                                                                                                                                                                                                                                                                                                                                                           // bước 3
	b.WriteString("Up to 50 people in one transaction. Write each person as `Name,wallet` and separate people with `;`. The wallet part may be empty, for example `Lan,g1...;Minh,`.\n\n")                                                                                                                                                                                                                                                                      // giải thích bước 3
	b.WriteString("<gno-form exec=\"IssueBatch\">\n<gno-input name=\"title\" type=\"text\" placeholder=\"Course or award\" />\n<gno-input name=\"recipients\" type=\"text\" placeholder=\"Lan,g1...;Minh,\" />\n</gno-form>\n\n")                                                                                                                                                                                                                               // form cấp hàng loạt
	b.WriteString("## 4. Revoke a certificate\n\n")                                                                                                                                                                                                                                                                                                                                                                                                             // bước 4
	b.WriteString("Only the issuer can revoke. The certificate stays visible, marked as revoked with your reason.\n\n")                                                                                                                                                                                                                                                                                                                                         // giải thích bước 4
	b.WriteString("<gno-form exec=\"Revoke\">\n<gno-input name=\"id\" type=\"number\" placeholder=\"Certificate ID\" />\n<gno-input name=\"reason\" type=\"text\" placeholder=\"Reason, up to 140 characters\" />\n</gno-form>\n\n")                                                                                                                                                                                                                            // form thu hồi
	b.WriteString("## For other realms\n\n")                                                                                                                                                                                                                                                                                                                                                                                                                    // phần cho dev
	b.WriteString("Read-only checks your realm can call: `IsValid(id)`, `VerifyFile(id, fileHash)` and `HasCert(holder, issuer, title)`.\n\n")                                                                                                                                                                                                                                                                                                                  // liệt kê getter
	b.WriteString("[Back to Certly](" + base + ")\n")                                                                                                                                                                                                                                                                                                                                                                                                           // quay về
	return b.String()                                                                                                                                                                                                                                                                                                                                                                                                                                           // trả trang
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
		} // hết if
		b.WriteString("| [" + strconv.Itoa(id) + "](" + base + ":cert/" + strconv.Itoa(id) + ") | " + sanitize.TableCell(c.Title) + " | " + sanitize.TableCell(c.RecipientName) + " | " + sanitize.TableCell(c.IssuerName) + " | " + status + " |\n") // một dòng
	} // hết for
	return b.String() // trả bảng
} // hết certTable

// notFound dựng trang báo lỗi tra cứu kèm ô nhập lại.
func notFound(msg string) string { // [tự đặt]
	return "# Not found\n\n> [!WARNING]\n> " + msg + "\n\n<gno-form path=\"check\">\n<gno-input name=\"id\" type=\"number\" placeholder=\"Certificate ID\" />\n</gno-form>\n\n[Back to Certly](" + base + ")\n" // thông báo và ô nhập lại
} // hết notFound

// plural ghép số với danh từ, thêm s khi khác 1.
func plural(n int, word string) string { // [tự đặt]
	if n == 1 { // đúng 1
		return "1 " + word // số ít
	} // hết if
	return strconv.Itoa(n) + " " + word + "s" // số nhiều
} // hết plural
