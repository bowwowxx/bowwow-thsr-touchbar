# Bowwow THSR TouchBar 1.2 測試結果與部署驗收

測試日期為 2026-12-02（台灣時間）。開發機是 Apple M4 MacBook Air，macOS 26.5.2（25F84）、Xcode 26.6（17F113）、macOS SDK 26.5。開發機無實體 Touch Bar。

## 結果摘要

- 核心測試在 **arm64 原生與 x86_64（Rosetta）各 22／22 組通過**。使用固定時鐘、非台灣程序時區、測試 JSON、模擬網路及暫存檔案系統。
- 使用來源 2026-12-01 的實際 JSON 驗證站碼、全線資料與停站時序。全線檔有 149 班車、41,824 bytes，18:00 可推算 24 班行駛中列車；另用彙整檔驗證 12 站資料及排除終到紀錄。以固定在該服務日期的測試時鐘，透過實際 GitHub HTTPS 手動同步台北站及全線檔，兩份落地資料皆與來源位元組一致。 [高鐵資料來源](https://github.com/bowwowxx/thsr)
- 桌面測試確認選站、明確的同步按鈕、北上及南下班次、詳情、分頁、全線切換、舊資料標示。以 660 × 30 點渲染全線畫面，並驗證無 Touch Bar 時可降級至預覽。像素鐵道以相同尺寸驗證白天與夜景、點站、車門與乘客、鳴笛車燈、游標拖曳、速度按鈕、暫停、隱藏時停止動畫與桌面入口。
- 以封鎖網路的隔離測試 home 冷啟動已簽章 App。arm64 讀取舊版桃園快取及全線快取，x86_64 讀取獨立台北快取及全線快取，磁碟原檔保持一致。
- Universal 二進位與解壓副本通過架構、Info.plist、ad-hoc 簽章與雜湊檢查。Mach-O 最低部署版本為 x86_64 的 macOS 10.15、arm64 的 macOS 11.0。
- Gatekeeper 獨立評估為 **FAIL（rejected）**。開發環境無 Developer ID 憑證，成品使用 ad-hoc 簽章。正式公證與目標機公司的 MDM 允許清單驗收為 **NOT RUN**。

| ID | 結果 | 驗證範圍 |
|---|---|---|
| T01–T03 | PASS | 離線冷啟動、舊班表參考模式、當日 JSON 下載與原子儲存。 |
| T04–T07 | PASS／NOT RUN | HTTP、逾時、DNS／TLS、錯誤 JSON、匯入與寫入保護通過。實際 Finder 選檔及取消為 NOT RUN。 |
| T08–T09 | PASS | 真實目錄監控、原子替換、不完整檔案、刪除與輪詢恢復。 |
| T10–T14 | PASS／NOT RUN | 方向、排序、前置零、終到、倒數邊界、台灣午夜與模擬喚醒通過。實際系統時鐘調整與睡眠為 NOT RUN。 |
| T15–T18 | PASS／NOT RUN | 模擬網路恢復、限流、手動與自動同步、開關、取消、競態及寫入失敗通過。實體 Wi‑Fi 切換為 NOT RUN。 |
| T19–T20 | PASS／NOT RUN | 預覽、降級、兩架構、簽章、封鎖網路冷啟動。實體 Intel、舊版 macOS、目標機的 Finder／MDM 為 NOT RUN。 |
| T21–T23 | PASS／NOT RUN | 停止時取消請求、連續 12 次更新通過。新版的實體 Touch Bar、重新登入及長時間耗電為 NOT RUN。 |
| T24 | PASS | 預設桃園、站別選擇持久化、獨立離線檔案、沿用舊版桃園檔。 |
| T25 | PASS | 選定站碼與當日 URL，手動同步兩份資料，獨立處理 404，切站取消舊請求。 |
| T26 | PASS | 方向、跳站、停靠、區間插值、終點移除、跨午夜、舊路線推算。 |
| T27 | PASS | 匯入並驗證路線、拒絕不合法的資料，保留相應快取及原始位元組。 |
| T28 | PASS | 自動同步重用有效的當日路線，有效的記憶體快取可在磁碟檔案損壞時保留並修復。 |
| T29 | PASS | 速度上下限、各速度位移比例、不同畫格間隔下的連續運動、異常時間間隔。 |
| T30 | PASS | 點站排入停靠請求，停在月台、上車進度、停靠後繼續出發。 |
| T31 | PASS | 通過車站後保留請求，從右隧道折返停站，再從左隧道折返。 |

像素鐵道以原生 AppKit 預覽測試。實體 Touch Bar 上的手勢及實體喇叭聽感為 **NOT RUN**。

## 可重現指令

```sh
./test.sh
TEST_ARCH=x86_64 ./test.sh
TEST_NO_TOUCH_BAR=1 Tests/preview.sh
./build.sh
./package.sh
Tests/offline-app.sh /path/to/taoyuan.json /path/to/routes.json
TEST_ARCH=x86_64 TEST_STATION_ID=1000 Tests/offline-app.sh /path/to/taipei.json /path/to/routes.json
```

`TEST_NO_TOUCH_BAR=1` 適用無 Touch Bar 的測試機。Apple Silicon 機器執行 x86_64 測試時使用 Rosetta。離線 App 測試需要已簽章成品、真實班表及提供 `sandbox-exec` 的 macOS，會使用隔離 home 與該測試程序的統一日誌。

## 目標 MacBook 部署驗收

1. 依 [README](README.md) 核對 ZIP 雜湊、結束舊版並安裝。依公司規則處理簽章與允許清單。
2. 在選單列更換車站，連 Wi‑Fi 後按「同步班表」。確認所選站的班表日期，以及全線路線載入。
3. 斷網、結束並重新開啟 App。確認車站倒數可用，點像素列車確認全線仍可推算，再點「‹ 倒數」返回。
4. 在今日檔案尚未發布時同步，確認看板標示與舊檔日期。再次連上允許連外的網路並同步後確認資料切換至今日。
5. 在實體 Touch Bar 測試方向詳情、長按狀態、收起與托盤重開。從全線圖按「鐵道」，測試點站、鳴笛、左右滑動調速和暫停。依需要驗證睡眠喚醒與登入啟動。
