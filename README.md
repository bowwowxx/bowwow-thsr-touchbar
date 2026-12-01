# Bowwow THSR TouchBar

由 **Bowwow** 開發的 macOS 高鐵班表工具。把所選車站的南北向發車倒數放上 MacBook Pro 的 Touch Bar，點一下像素列車即可切換到全線列車視圖。一般 Mac 也能從選單列開啟桌面預覽看板。內建「像素鐵道」，可在桌面或 Touch Bar 離線玩迷你鐵道。

## 模擬畫面

下列截圖由 App 的 AppKit 看板產生，尺寸為 660 × 30 點。班表畫面使用固定測試資料。

**發車倒數**　預設桃園站，北上、南下各列出最近兩班，顯示車次、表定發車時間與倒數。

![桃園站北上與南下的發車倒數模擬畫面](docs/images/touchbar-countdown.png)

**方向詳情**　點選方向查看後續最多五班車及終點站，空間不足時可分頁。

![北上班次詳情的 Touch Bar 模擬畫面](docs/images/touchbar-details.png)

**全線追蹤**　點選像素列車切換全線視圖。橘色站點是目前所選車站，列車位置依班表到發時間推算。

![台灣高鐵全線列車位置推算的 Touch Bar 模擬畫面](docs/images/touchbar-route.png)

## 像素鐵道

從選單列選「像素鐵道」直接開啟。在 Touch Bar 點站名旁的像素列車進入全線圖，再點右側「鐵道」。桌面預覽的右下角也有入口。

![白天的像素鐵道，火車經過山景、田野和小站](docs/images/pixel-railway-day.png)

- 小火車會從兩端隧道交替出發。點小站，下一班車會停靠、開門讓乘客上車，再繼續行駛。
- 點火車會鳴笛、亮起車燈。左右滑動或拖曳可以調速，也可按「−」「＋」。最右邊的速度按鈕可暫停和繼續。
- 場景隨台灣時間切換。晚上會出現月亮、星星和點燈的小站。像素鐵道可在離線及尚未同步班表時遊玩。

![夜間的像素鐵道，火車在亮燈的小站開門讓乘客上車](docs/images/pixel-railway-night.png)

## 下載與安裝

從 GitHub Releases 取得 `Bowwow-THSR-TouchBar-v1.2-universal.zip` 與同名 `.sha256` 檔。本機建置的成品放在 `dist/`。Universal App 含 Intel 與 Apple Silicon 兩個架構，使用 macOS 內建程式庫。

| 架構 | 最低部署版本 |
| --- | --- |
| Intel `x86_64` | macOS 10.15 |
| Apple Silicon `arm64` | macOS 11.0 |

1. 把 ZIP 與 `.sha256` 放在同一個資料夾，執行下列指令核對檔案。

   ```sh
   shasum -a 256 -c Bowwow-THSR-TouchBar-v1.2-universal.zip.sha256
   ```

2. 解壓縮，把 `Bowwow THSR TouchBar.app` 放入 `~/Applications/` 或 `/Applications/`，從 Finder 開啟。升級時先結束正在執行的舊版，原有桃園班表可繼續使用。
3. 從 macOS 選單列的列車圖示開啟「顯示 Touch Bar」或「預覽看板」。

發行包採 ad-hoc 簽章。若目標機受 Gatekeeper 或企業 MDM 管理，請依該環境核准的簽署、公證或允許清單流程部署。全域 Touch Bar 使用 macOS 私有 API，實際顯示依系統版本和硬體而定。 [測試結果與實機驗收](TEST-RESULTS.md)

## 使用與離線

- **選站**　從選單列的「選擇車站」或預覽看板的站別選單選取全線 12 站之一。App 會記住所選車站。
- **同步**　連上可存取 GitHub 的網路後，按「同步班表」或 Touch Bar 的「↻」。App 會嘗試下載台灣當日的所選站班表與全線路線。自動同步預設每五分鐘嘗試更新，可從選單列停用。
- **離線**　已儲存的車站與路線資料可離線查看。當日檔案尚未發布或同步失敗時，App 保留最近一份有效資料，標示「舊班表」或「舊路線」與來源日期。舊班表暫停倒數，保留表定時間作參考。
- **匯入**　可在其他電腦下載 JSON，再透過「匯入車站或全線 JSON…」帶入。匯入車站檔前先選相應車站。
- **登入時啟動**　可從選單列開啟，預設關閉。卸載前先關閉此設定並結束 App。班表快取留在 `~/THSR/`。

## 資料來源與本機檔案

班表日期採台灣時間（`Asia/Taipei`）。車站班表與全線路線分別驗證，只有有效的資料才會替換本機檔案。車站資料適合發車倒數，全線動畫則依表定停靠與區間行駛時間推算，畫面標示「班表推算」。 [站碼對照](https://github.com/bowwowxx/thsr/blob/main/stations.json) · [班表及路線格式](https://github.com/bowwowxx/thsr/blob/main/README.md)

| 資料 | GitHub 路徑 | `~/THSR/` 內的檔名 |
| --- | --- | --- |
| 桃園站 | `timetable/YYYY-MM-DD-station-1020.json` | `timetable.json` |
| 其他車站 | `timetable/YYYY-MM-DD-station-站碼.json` | `timetable-station-站碼.json` |
| 全線路線 | `routes/YYYY-MM-DD.json` | `routes.json` |

手動取得當天班表的指令如下。將 `station` 改為所需站碼即可。

```sh
today=$(TZ=Asia/Taipei date +%F)
station=1020
base=https://raw.githubusercontent.com/bowwowxx/thsr/main
curl -fsS "$base/timetable/$today-station-$station.json" -o "$today-station-$station.json"
curl -fsS "$base/routes/$today.json" -o "$today-routes.json"
```

## 建置與測試

在具備相容 macOS SDK 與 Swift 5.7 或更新工具鏈的 Mac 上執行。

```sh
./test.sh
./build.sh
./package.sh
```

`./build.sh arm64` 和 `./build.sh x86_64` 可指定單一架構。`CODESIGN_IDENTITY` 可指定已安裝的 Developer ID Application。`Tests/preview.sh` 會驗證預覽畫面並將截圖存到 `build/preview-tests/`。 [完整測試報告](TEST-RESULTS.md)

專案的授權與版權聲明見 [LICENSE](LICENSE)。
