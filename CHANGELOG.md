## 0.3.0

**Đủ cho app lấy danh mục gói từ server và giữ giao dịch treo để thử lại.**
Mọi tuỳ chọn mới có mặc định giữ y hành vi 0.2.x.

### ⚠️ Nâng cấp
- `BillingRepository` có thêm `syncWithStore()` và `recoverTransactions()`.
  Lớp giả `implements BillingRepository` (test, màn preview) phải thêm hai hàm
  này.
- Cần `in_app_purchase_storekit` ≥ 0.4.16 (`SK2Transaction.currentEntitlements`).
  App đang khoá bản cũ hơn sẽ được `pub get` nâng lên.
- `buyProduct` **ném `PurchaseNotLaunched`** khi store từ chối mở luồng thanh
  toán (Play: `launchBillingFlow` trả mã khác `OK`). Bản cũ nuốt giá trị `false`
  này nên bên gọi chờ một kết quả không bao giờ tới (Play không phát gì lên
  `purchaseStream` trong ca đó).

### Thêm
- `BillingRequestProvider`:
  - `replace(requests)` — thay danh mục lúc chạy (product id đến từ server).
  - `loadOnStart` (mặc định `true`) — tắt để không hỏi store lúc dựng
    repository khi chưa biết id.
  - `restoreAfterLoad` (mặc định `true`) — tắt để `loadProducts` không tự khôi
    phục (mỗi lượt khôi phục là một loạt request verify lên server).
  - `storeTimeout` (mặc định `null` = chờ mãi) — chặn trên cho mỗi lần gọi store
    không cần người dùng thao tác.
- `ProductItem.promotionalOffer` — ưu đãi App Store có chữ ký của server;
  `buyProduct` dùng `Sk2PurchaseParam` khi có.
- `syncWithStore()` — `AppStore.sync()` trên iOS, cho nút "Khôi phục".
- `recoverTransactions({includeEntitlements, where})` — đưa
  `Transaction.unfinished` (+ `currentEntitlements`) qua cùng đường verify →
  đóng, rồi chờ xong. Mọi nền tảng: chờ các giao dịch đang xử lý.
- `BillingRepository_Impl.verifier` — gắn verifier thẳng (ưu tiên hơn GetIt),
  cho verifier phụ thuộc ngược vào repository và cho test.
- `BillingUnavailable.storeDisabled` — phân biệt "máy tắt mua hàng" với "store
  trả lỗi".
- `PurchaseResponse.cause` + hằng số `BillingErrorCode`.

### Sửa lỗi
- **Giao dịch xử lý chồng nhau.** Hai lượt phát của `purchaseStream` từng chạy
  song song (callback `async` của `listen` không chờ nhau). Giờ mọi giao dịch đi
  qua một hàng đợi tuần tự.
- **`completePurchase` lỗi rơi vào zone gốc, treo thì chặn mãi.** Giờ phát
  `complete_failed` (sau `purchased` của cùng giao dịch) và đi tiếp; có
  `storeTimeout` thì treo cũng hết.
- **Lỗi của `purchaseStream` không ai bắt.** Giờ phát `stream_error`.
- **Exception khi xử lý một giao dịch làm mất các giao dịch sau trong cùng lượt
  phát.** Giờ phát `handle_failed` cho giao dịch đó và đi tiếp.
- Lỗi của lượt khôi phục tự động sau `loadProducts` được log thay vì rơi vào
  zone gốc.

## 0.2.1

- `buyProduct(item, {appAccountToken})`: truyền mã tài khoản của app (UUID) vào
  lượt mua. StoreKit 2 ghi nó vào giao dịch đã ký, server đọc ra được **ai trả
  tiền** — chặn một Apple ID khôi phục Premium cho nhiều tài khoản. Không truyền
  thì giữ nguyên hành vi 0.2.0.

## 0.2.0

**Mở đường xác minh ở server.** Bản 0.1.0 công nhận quyền theo lời của *thiết
bị* — thứ người dùng kiểm soát được. Hai bổ sung để app hỏi server của mình:

- `PurchaseResponse` mang thêm `details` (giao dịch thô), kèm getter
  **`serverVerificationData`** (JWS của StoreKit 2 / `purchaseToken` của Play),
  `transactionId`, `isRestored`. Không có nó thì app phải mở **listener thứ hai**
  trên `InAppPurchase.instance.purchaseStream` để lấy JWS — và hai listener sẽ
  tranh nhau gọi `completePurchase`.
- **`PurchaseVerifier`** (tuỳ chọn, đăng ký vào GetIt): `BillingRepository` chờ
  server trả lời **trước khi** công nhận quyền và đóng giao dịch.
  - `granted` → phát `purchased`, cấp quyền, đóng giao dịch.
  - `rejected` → báo lỗi `server_rejected` và **đóng** (server sẽ mãi nói không;
    giữ lại chỉ để store phát lại một giao dịch vô dụng mỗi lần mở app).
  - `unavailable` → báo lỗi `verify_unavailable` và **KHÔNG đóng**: store giữ
    giao dịch và phát lại ở lần mở app sau, lúc đó verify lại. Đóng bây giờ là
    vứt mất cơ hội đó, và người vừa trả tiền phải tự bấm "Khôi phục".
  - Verifier ném ⇒ coi như `unavailable`. Không đăng ký ⇒ giữ nguyên hành vi
    0.1.0 (tin store).
- `pending` không còn bị đem đi đóng: lúc chờ duyệt `pendingCompletePurchase`
  vẫn `false`, nhưng tách nhánh ra cho rõ ý.

## 0.1.0

**Nâng cấp & sửa lỗi chặn đường iOS.**

### Bỏ vỏ plugin native
Bản 0.0.1 sinh ra từ `flutter create --template=plugin` nên mang theo `android/`
và `ios/` chỉ để trả về `getPlatformVersion` — không ai gọi. Đống đó ghim
AGP 7.3.0 / compileSdk 31 / minSdk 16 / Kotlin 1.7.10, đủ làm vỡ build của app
chạy AGP 9. Đã xoá `android/`, `ios/`, `FlutterBillingPlatform`,
`MethodChannelFlutterBilling` và mục `flutter: plugin:`.
`lib/flutter_billing.dart` giờ là barrel export toàn bộ API công khai.

### Dependency
- `in_app_purchase` ^3.1.11 → **^3.3.0** (iOS mặc định StoreKit 2).
- Khai báo `in_app_purchase_android` và `package_info_plus` — code vẫn `import`
  hai package này từ 0.0.1 mà **không** khai báo trong `pubspec.yaml`.
- `get_it` ^7.6.0 → **^8.0.0**, `injectable` ^2.1.2 → **^2.7.0**,
  `encrypt` ^5.0.1 → **^5.0.3**, `flutter_lints` ^2 → **^6**.
- Bỏ `plugin_platform_interface` (không còn là plugin).
- Import `package:flutter_core/core.dart` thay cho các đường dẫn file lẻ —
  flutter_core đã gom thành một thư viện với `part of`, import lẻ không còn biên
  dịch được.

### Sửa lỗi
- **`SignatureChecker` làm trượt mọi giao dịch iOS.** `PackageInfo.buildSignature`
  chỉ có trên Android; trên iOS nó rỗng nên `validSignature()` luôn `false`, và
  `BillingRepository` coi đó là lỗi. Giờ nền tảng không có chữ ký gói cài thì bỏ
  qua bước kiểm tra.
- **Không đăng ký `SignatureChecker` là app nổ.** Bản cũ gọi thẳng
  `appInject<SignatureChecker>()` trong listener của `purchaseStream`; GetIt ném
  lỗi ở chỗ không ai bắt và màn thanh toán treo im. Giờ không đăng ký = bỏ qua.
- **`PurchaseStatus.pending` bị báo là lỗi.** Ask-to-Buy / thẻ cần xác thực thêm
  không phải hỏng. Giờ phát `PurchaseResponse.pending`.
- **`PurchaseStatus.canceled` không có nhánh nào xử lý** → UI kẹt spinner vĩnh
  viễn khi người dùng bấm huỷ. Thêm `PurState.cancelled`.
- **Một product id chưa duyệt xong là mất sạch catalog.** `notFoundIDs.isNotEmpty`
  từng ném đi toàn bộ gói; giờ giữ những gói store trả về được.
- **Lượt `purchaseStream` phát `[]` xoá quyền Premium vô điều kiện.** Giờ chỉ xoá
  khi nó đến ngay sau một lượt `restorePurchases()`.
- **Lỗi gọi store bị nuốt.** Thêm `loadProducts()` chờ được, ném
  `BillingUnavailable` để màn paywall chọn được giữa trạng thái rỗng và lỗi.
- `PurchaseResponse.error` mang thêm `errorCode` / `errorMessage` của store.
- Thêm `restorePurchases()` vào API công khai (App Store bắt buộc có nút này).
- `int.parse(transactionDate)` → `int.tryParse` có giá trị dự phòng; sort giá
  dùng `compareTo` thay vì so sánh `>` (giá bằng nhau trả về thứ tự không ổn định).
- `_consumePurchase` (private, chưa dùng bao giờ) → `consumePurchase` công khai.

## 0.0.1

* Bản đầu.
