# Thông báo 5013 v3.2.17 — Build 37

Mã nguồn và nội dung thông báo đã đẩy lên release hosting. Chỉ đăng phần bên dưới
sau khi workflow build 3.2.17 thành công; xem release hosting Actions/Release để kiểm
tra trạng thái hiện tại. Bản tích hợp 3.2.16 đã build thành công; các sửa
lỗi khởi động bổ sung thuộc 3.2.17.

---

5013 v3.2.17 — Build 37

CẬP NHẬT:
• Tích hợp các sửa lỗi phù hợp từ 3106 v3.2.7.
• Thêm tiếng Hàn; hỗ trợ Tiếng Việt, English, 简体中文 và 한국어.
• Nhận patch chia sẻ trực tiếp vào app: .5013, .3106, .3105, gồm cả gói có mật khẩu.
• Đồng bộ lại danh sách ứng dụng với cache; chờ xác nhận quyền trước khi quét Tệp/Dọn dẹp.
• Tối ưu luồng cấp quyền và tự thử lại một lần khi đọc thư mục bị từ chối quyền.
• Bổ sung chẩn đoán lỗi quyền truy cập; cải thiện xử lý Date trong plist và WAL/SHM khi khôi phục SQLite.
• Giữ kiểm tra an toàn, bản sao lưu và khả năng rollback cho các thao tác đã tích hợp.

HỖ TRỢ iOS:
✅ iOS 15.0–15.7.x: chế độ MHA giới hạn.
✅ iOS 17.0–17.7.x và iOS 18.0–18.7.1: backend kernel.
⚠️ iOS 18.7.2–18.7.10: chế độ AirLift giới hạn.
✅ iOS 26.0–26.7.2.
✅ iOS 27.0–27.2.1.
✅ iOS 27.3.0 beta 1: chỉ build 24C5037i.
❌ iOS 27.3 beta 2 trở lên và các build 27.3 chưa được xác minh.

AIRLIFT / PAIRING:
✅ Các nhánh iOS 26/27 được hỗ trợ chạy trực tiếp, không cần AirLift hoặc file pairing.
⚠️ Backend worse_query cần giữ App Group entitlement khi ký app.
⚠️ iOS 18.7.2–18.7.10 vẫn cần AirLift, pairing hợp lệ và thiết lập kết nối theo hướng dẫn trong app.
⚠️ AirLift không cung cấp quyền ghi filesystem cục bộ; patch giao dịch và khôi phục file cục bộ không được bật trong chế độ này.

LƯU Ý:
• Lỗi kgvn/patch cần được kiểm tra lại trên thiết bị bằng bản mới; kiểm thử CI không thay thế kiểm tra máy thật.
• Khi báo lỗi, gửi Nhật ký chạy/Chẩn đoán có đầy đủ phiên bản và mã build.
