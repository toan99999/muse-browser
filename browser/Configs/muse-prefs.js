// MuSe Phase 2 (opt2test, 2026-12-26): pref riêng cho MuSe, đặt ngoài
// patches/** và engine/** (browser/Configs/) và được AddGecko.sh chép vào
// GeckoView.framework/Frameworks/defaults/pref/00-muse-prefs.js (tên 00- để
// được nạp sau mobile.js: Gecko nạp defaults/pref/*.js Z->A) TRƯỚC codesign
// cuối, nên ENGINE_ID của prebuilt không đổi.
//
// Đối chiếu từng pref với Gecko 162.0.2 thật trong tipa opt1
// (Muse-TrollStore-0.26.1-ec8bfd5-nostrip-opt1.tipa, greprefs.js +
// modules/ + chrome/toolkit/res/nimbus/ + AppConstants.sys.mjs):
//
// 1. Translations / CLD2: browser.translations.enable đã mặc định false
//    trong greprefs.js (ActorManagerParent dùng nó làm enablePreference
//    cho Translations actor) — giữ tường minh để khóa, không cho
//    Nimbus/feature flip bật lại worker CLD2 (cld-worker.js.mem ~1,1 MB)
//    trên SpiderMonkey interpreter. automaticallyPopup mặc định true
//    nên tắt hẳn.
pref("browser.translations.enable", false);
pref("browser.translations.automaticallyPopup", false);

// 2. Telemetry / Health Report / data submission: MOZ_TELEMETRY_REPORTING
//    và MOZ_DATA_REPORTING đều false trong AppConstants của bản này, các
//    pref dưới là khóa tường minh (đều tồn tại thật: greprefs.js,
//    TelemetryControllerBase/TelemetryUtils). Riêng
//    datareporting.healthreport.uploadEnabled còn là cổng
//    TELEMETRY_ENABLED của Nimbus ExperimentAPI.
pref("toolkit.telemetry.unified", false);
pref("toolkit.telemetry.enabled", false);
pref("datareporting.healthreport.uploadEnabled", false);
pref("datareporting.policy.dataSubmissionEnabled", false);

// 3. Normandy/Nimbus: hai pref trong mẫu audit KHÔNG tồn tại ở Gecko 162
//    này nên đã BỎ: app.normandy.enabled (MOZ_NORMANDY=false, không có
//    occurrence nào) và messaging-system.rsexperimentloader.enabled
//    (chỉ có messaging-system.rsexperimentloader.collection_id).
//    Cổng thật của Nimbus trong ExperimentAPI.sys.mjs (Prefs) là
//    nimbus.rollouts.enabled + app.shield.optoutstudies.enabled
//    (cộng healthreport ở mục 2) — tắt cả hai để RemoteSettings
//    experiment loader không polling/enroll nền.
pref("nimbus.rollouts.enabled", false);
pref("app.shield.optoutstudies.enabled", false);
