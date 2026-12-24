# 車輛生成控制：設計提案

狀態：介面方向定案為 **C 車輛展示間**（2026-09-26）；其餘待決定見第 8 節。定稿視覺稿 `images/C1-*.png`、`images/C2-*.png`，prompt 在 `images/PROMPTS.md`。
證據行號：Java 以反編譯快照根目錄（`environment.md` 指定版本）為基準，原版 Lua 以 `ProjectZomboid/media/` 為基準。

## 1. 範圍

本 MOD 控制「世界生成新車時，各區域生成多少車、生成哪些車型」。不處理已存在於世界上的車（所有權、刪除、傳送屬 `MinidoracatVehicleManagerFor42`）。例外有兩個，都**只加車**，不刪、不移、不修已在世界上的車：第 9 節的補車（玩家很久沒去的停車區），以及第 6 節第 11 項的「生成到身邊」（管理員自己按的單台生車）。

## 2. 需求可行性

| 需求 | 判定 | 依據 | 做法 |
|---|---|---|---|
| 遊戲內面板批量管理 | 可行 | 分布表是 Lua 全域 `VehicleZoneDistribution`（`lua/shared/VehicleZoneDefinition.lua:1-26`） | 伺服器端改表，面板只送意圖 |
| 自動加入 MOD 車輛 | 可行 | `ScriptManager.getAllVehicleScripts()`（`ScriptManager.java:849-855`） | 開服時列舉全部車輛 script |
| 原版／MOD 分類 | 可行 | `BaseScriptObject.getLoadedScriptBodies()` 交錯記錄 modId／body（`BaseScriptObject.java:137-144`、`ScriptBucket.java:98-132`），原版為 `pz-vanilla`（`ScriptManager.java:652`）；`getModInfoByID` 取 MOD 名（`LuaManager.java:5363-5367`） | 以來源 modId 分類，**不看 module 名**（MOD 常用 `module Base`） |
| JSON 改檔自動同步 | 可行（輪詢） | Lua 只能讀寫 `<cacheDir>/Lua/`，沒有 mtime API（`LuaManager.java:5932-5958,6019-6030`） | 每分鐘讀檔比對內容，變了才解析驗證 |
| 改完立即影響遊戲 | **可行（2026-09-26 實機驗證）** | Java 在第一次生車時把 Lua 表複製成快取（`VehicleType.java:38-126`、`IsoChunk.java:1730-1734`）；`VehicleType.Reset()` 可清快取且類別有對 Lua 公開（`VehicleType.java:231-234`、`LuaManager.java:2445`）；伺服器生車與 Lua 同在主迴圈（`GameServer.java:972`） | 改表後呼叫 `Reset()`，之後新生成的區塊立即採用新比例 |
| 3D 外觀預覽 | 可行（2026-09-26 非 debug MP 客戶端實機驗證） | `UI3DScene` 的 `createVehicle`／`setVehicleScript`（`UI3DScene.java:590-598,1424-1427`），非 debug 限定 | 單一場景，只在選車時渲染 |
| 切換塗裝預覽 | **可行（預覽代理車種；2026-10-06 42.21.0 SP 實機驗證）** | 場景只畫 `getSkin(0)`（`UI3DScene.java:6115-6117`）；`VehicleScript.skins` 只能附加、無刪改 API（`VehicleScript.java:341-345`），也沒有刪除車種的 API；腳本在進遊戲時重載（`IngameState.java:980,1048`、`Core.java:3882,3931`）；缺車種的車由 `BaseVehicle.chooseRandomScript` 換成隨機車種（`BaseVehicle.java:1584-1608`）；每台加入世界的車（新生成與從存檔載入）都觸發 `OnSpawnVehicleStart`（`IsoChunk.java:3773`、`VehiclesDB2.java:519,582` → `BaseVehicle.addToWorld` `:7964` → `createPhysics` `:811`） | MOD 內附 64 個預覽專用車種 `MVSCPreview.PreviewBurnt01`–`64`（不在任何區域／`catalog.json`／設定檔）；點色票時客戶端用 `VehicleScript:Load` 把選到的車模型與塗裝載入其中一個（塗裝成為第一款），再 `copyPartsFrom`／`copyWheelsFrom`，只存在客戶端記憶體。每次進遊戲 64 組「車＋塗裝」額度，用完以平面貼圖代替並註明；回主選單／重連時腳本重載而重置。代理車種進入世界有兩條路：伺服器移除車輛 MOD 後 `chooseRandomScript` 抽中，或管理員從原版生車清單（「burnt」篩選）生出；伺服器在 `OnSpawnVehicleStart` 把它換成一般車種，零輪的換成其他零輪車種（多半是燒毀車；車輛 MOD 的零輪車種如 W900 貨櫃也在候選裡，和原版頂替相同）、有輪的（只有單人，面板用過的代理）換成隨機一般車，分法同原版但排除代理車種（2026-10-06 42.21.0 MP／SP 實機驗證）。世界上因此沒有無貼圖的黑色燒毀車殼，正在預覽的管理員也不會看到世界上的代理車變成預覽中的車。代理車種仍定義成原版燒毀轎車車殼（模型＋碰撞、無塗裝、無輪子）作為備援 |
| 切換顏色預覽 | **原版 API 做不到** | 預覽車漆色寫死（`UI3DScene.java:7040-7050`）；真車顏色是生成時隨機 HSV（`BaseVehicle.java:732-775`） | 顯示「隨機車色」或 script 的固定色 |
| 零件預覽 | **可行（預覽代理車種；2026-10-06 42.21.0 SP 實機驗證）** | 場景每個零件只畫第一個模型（`UI3DScene.java:7439`），所有零件模型不管有沒有裝都畫（`:6124-6149`），也沒有隱藏零件模型的命令 | 代理車種複製零件後再 `Load` 一段零件補丁：零件的每個額外模型拆成自己的零件（成為第一個模型），由場景照常畫出，位置與車身塗裝正確。0.1.3 面板另建場景模型補畫的做法已移除（KI5 部分子網格位置／比例錯誤，車頭外與輪拱多出深色板塊）；選配零件照引擎全部畫出 |

## 3. 設計必須遵守的限制

1. **只影響之後新生成的區塊。**車輛只在區塊第一次載入且未被車輛資料庫看過時生成（`IsoChunk.java:3712-3714`）；已生成的車不會重抽。介面要明講，不能讓管理員以為整張地圖會重配。
2. **伺服器是唯一權威。**MP client 不跑生車（`IsoChunk.java:1736` 的 `!GameClient.client`），面板只送意圖，伺服器驗證權限與 schema 後套用。
3. **權重是相對值。**Java 會把同區域權重正規化成百分比（`VehicleType.java:56-63`），所以面板要同時顯示「權重」和「實際占比」。
4. **區域不只停車場。**原版有 40 多個區域：一般停車、住宅品質、交通壅塞、品牌／服務車、故事用分布（`trades`、`delivery` 等，`VehicleZoneDefinition.lua:501-577`）；`business2`–`business12` 是 `business` 的別名（`:454-464`），不能當成獨立區域寫回。MOD 也會新增區域，清單以執行期的表為準。
5. **不是所有車都走區域表。**部分故事事件直接指定車型（例 `RVSAmbulanceCrash.java:57-60`、`RVSRichJerk.java:98-102`），本 MOD 管不到。
6. **同名車很多。**原版繁中翻譯有 34 個 script 都叫「富蘭克林·瓦盧林」、損毀版也共用名稱（`Translate/CH/IG_UI.json` 的 `IGUI_VehicleName*`）。清單必須顯示 script 名，並能按車款分組批次處理。
7. **大型資料不整包廣播。**單一命令走 1 MB 緩衝（`UdpConnection.java:39-44`）；按目前區域或搜尋結果分頁傳給 client。
8. **停用只能「從清單移除」，整區停用還要讓別的區抽不到它。**權重全為 0 時 `init()` 正規化成 NaN（`VehicleType.java:72-81`），抽選會固定選到清單最後一台（`IsoChunk.java:1322-1334`）；`spawnRate` 設 0 也仍有 1%（`:996`）。停用的車要從該區 `vehicles` 移除；整區停用就是清單為空。停車區抽到空清單時，那塊停車區在這個區塊剩下的車位都不生（`:1004-1006,1318-1320`）；別的區會經隨機特殊車、燒毀車、特殊區換一般車抽到它（`VehicleType.java:178-193`）。所以清單空的區取消 `specialCar`、不改抽特殊車與燒毀車，`parkingstall` 空時特殊區不換一般車（設定檔明寫的參數照用）；車輛 MOD 自己留下的空特殊區（例 PZK VLC 的 kytc）同樣處理。區域表裡查不到車種的條目被抽到時也會中斷（`:1334-1338`），快照時丟掉並記 log。
9. **區域名大小寫要和表完全一致，有大寫的鍵另補小寫別名。**快取以原樣鍵存入（`VehicleType.java:55,135`），查詢時先轉小寫（`:160,173`），有大寫的鍵引擎永遠查不到，畫了它的車位不生車（`IsoChunk.java:1802`）。原版本身就有 `luxuryDealership`、`middleClass` 這類混用鍵，MOD 也會加（例如 `SemiTankerOnly`，2026-09-26 E2E 伺服器實見），所以設定檔用執行期表的原樣鍵；只差大小寫時報錯並給正確寫法。2026-10-18 使用者同意修：開服時替有大寫的鍵補指向同一張表的小寫別名，快照記成別名；特殊區不補（每個鍵各算一次隨機特殊車，`VehicleType.java:136-138`）。

## 4. 資料模型

### 4.1 設定檔：`config.json`

以下路徑相對於權威端的使用者目錄。42.22.2 在 `Lua/MinidoracatVehicleSpawnControl/`，42.23 起在 `mod_storage/minidoracatvehiclespawncontrolfor42/MinidoracatVehicleSpawnControl/`。升級、手動替換與回復步驟見 [README](../../README.md#設定檔)。

管理員可直接編輯的唯一檔案。只記錄「和預設不同的地方」，沒寫到的就沿用原版／各 MOD 自己的設定。

```json
{
  "schema": 1,
  "newVehicles": "keep",
  "sources": {
    "pz-vanilla": { "multiplier": 1.0 },
    "SomeMilitaryPack": { "multiplier": 0.5 }
  },
  "vehicles": {
    "Base.CarLightsPolice": { "enabled": false },
    "MilPack.M35": { "multiplier": 2.0 }
  },
  "zones": {
    "parkingstall": {
      "spawnRate": 16,
      "chanceToSpawnBurnt": 0,
      "weights": { "Base.CarNormal": 20, "Base.VanAmbulance": 3, "MilPack.M35": 0 },
      "skins": { "Base.CarNormal": 2 }
    }
  }
}
```

實際權重 ＝ 區域權重（有覆寫用覆寫，否則用原設定）× 車輛倍率 × 來源倍率；結果 ≤ 0 或 `enabled:false` 的車從該區清單移除（限制 8）。每次都從開服時的原始分布重算，舊設定不殘留。

- `weights` 可以把車加進原本沒有它的區域（例如上面的 `Base.VanAmbulance`）；設 0 等於從該區移除。
- `skins`：指定這個區域生成哪一款塗裝，`-1` 為隨機。
- 區域參數：`spawnRate`、`chanceToSpawnNormal`、`chanceToSpawnBurnt`、`chanceToSpawnSpecial`、`chanceToPartDamage`、`chanceToSpawnKey`（0–100），`baseVehicleQuality`（0–2）。
- `newVehicles`：新偵測到的車怎麼處理——`keep`（照該 MOD 自己的比例）或 `disable`（先不生成；在 `vehicles` 明確寫 `"enabled": true` 才開）。「新偵測」＝首次安裝本 MOD 之後才出現的 script（記在 `state.json`）。
- 區域名要和 `catalog.json` 列的鍵完全相同（大小寫也一樣），且要用正式名稱（`business2`–`business12` 要寫成 `business`）；寫錯會整份拒絕並說明改法。
- 設定檔引用到已移除的車或區域：保留在檔案裡、在 `status.json` 列成 warning，不報錯中斷。
- 修訂號由伺服器管理（`state.json`、`status.json`），管理員不需要自己加。

### 4.2 車輛目錄：`catalog.json`（唯讀，開服自動產生）

列出所有車輛 script、顯示名、來源 MOD（依 script 載入紀錄，含覆寫者）、塗裝數、是否新偵測／啟用、出現在哪些區域；每個區域列出別名、生效參數、生效權重與占比，以及原始權重。讓管理員不進遊戲也知道能填哪些 script 名與區域名。

### 4.2a 狀態：`status.json`（唯讀）

最近一次檢查的結果：是否成功、來源（`boot`／`file`）、修訂號、錯誤（JSON 語法錯誤帶行號、值錯誤帶路徑與改法）、warning、新偵測車輛清單。不進遊戲改檔時，看這個檔就知道有沒有生效。

### 4.3 同步流程（`images/D-json-sync-flow.png` 的路徑是 42.22 範例）

開服先核對設定、狀態與變更紀錄；最近十版的備份槽缺、壞或讀不到，只把那一版標成「少了還原點」、照常運作（只記在記憶體，每次開服重新判斷，補回檔案就恢復）。例外是還在搬舊資料時：備份讀不到，或新根那份壞了而舊根還有同一份就停下，因為寫了收據就再也讀不到舊根。變更紀錄的修訂倒退過時從最後一筆往下數，倒退之前的紀錄也標成少了還原點（前後兩段共用備份槽，分不出是哪一段寫的）。停下時面板寫出原因與檔名，每輪輪詢自動重試。新根還沒有 `storage.txt` 時逐檔新根優先、舊根補缺：舊版本 MOD 在 42.23 照樣把當次寫的檔放進新根，同名的舊根檔已無 API 可讀，只能接手疊層。整組通過核對後，依備份與歷史、狀態、設定的順序只補新根缺的檔，核對新根實體及讀回內容後才寫入並驗證 `storage.txt`。足跡在各自的世界目錄另作相同確認，取疊層中代數最大且完整的一份。有收據後，主設定那組不再讀舊根（2026-12-22 起；舊根多出或殘留的檔不影響開服），足跡維持舊根再出現新根沒有的檔就拒絕；轉存後輪詢、還原和復原不退回舊目錄。已知限制：在 42.23 用舊版本改設定、退回 42.22 再改，退回期間的修改被新根遮住而偵測不到，處理方式是升級前把新根資料夾移走。

`config.json` 不見而其餘檔案通過核對時建一份預設、照常運作：有收據就建；沒有收據只在舊根一個本 MOD 的檔都沒有時建，否則整組停下。重建會多記一版、輪掉一個備份槽，輪到的是最後一份好備份時也停下，面板指出要複製哪一份。建之前先寫 `rebuilding.txt`（內容是變更紀錄最後一筆的修訂號），寫到一半中斷時下次開服才認得自己的殘檔並接著寫；紀錄多一筆就失效，沒撤成的由輪詢再撤。重建的那一筆變更紀錄帶 `rebuilt`（不見的是哪一版；不見的本來就是預設時不加修訂，記在原本那一筆）：它還是最後一筆時不載入補車足跡，免得暫用的預設把它清掉，`status.json` 帶 `rebuilt.restore`（可還原的那一版），面板用警告色顯示，直到有人改設定或還原。設定檔存在但空白、壞掉或讀不到時不覆蓋（2026-12-22 服主選定）。

1. 每次接受的設定都複製到 `backups/config-<1..10>.json`（依修訂號輪流覆寫最近 10 份）。
2. 伺服器每 60 秒（真實時間，用 `getTimestampMs` 節流，`LuaManager.java:9292`）讀一次 `config.json`，內容沒變就跳過。遊戲時間事件會隨日長設定變快變慢（`GameTime.java:635-644`），不拿來當計時器。輪詢掛在 `OnTick`：伺服器設定 `PauseEmpty=true`（預設）且沒有玩家在線時，`IngameState` 整個暫停、不跑 `OnTick`（`IngameState.java:1516-1520,1562-1563`），改檔要等有人上線才會套用（2026-10-03 E2E `reboot-mp` 實見）。
3. 變了就解析與驗證；失敗時保留舊設定，錯誤寫進 `status.json` 與伺服器 log（面板上線後再通知線上管理員）。開服時設定檔就壞掉，則以原始分布啟動。
4. 成功就改表 → `VehicleType.Reset()` → 修訂號加一 → 重寫 `catalog.json`／`status.json`（面板上線後通知線上管理員重新整理）。
   開服時每次都要重套（重開服後分布表回到原狀），但和上一筆變更紀錄的設定相同時，不加修訂號、不備份、不寫紀錄，只更新 `catalog.json`／`status.json`；開服時發現檔案改過（或沒有上一筆可比）才記成新修訂（2026-10-03 服主要求：原本每次重啟都多一筆「與前一版內容相同」，10 個備份槽幾天內就被同一份設定洗掉）。
5. 管理員在面板編輯期間若設定被外部修改（檔案或另一位管理員），按「檢視並套用」會先重新載入，確認框的「目前」欄換成伺服器現值並標出過期，要按「覆寫並套用」才送出（沿用 Economy `ECCodec.lua:157-224` 的 stale 比對模式）。覆寫只對確認框顯示的那個修訂有效：送出時帶 `seen`，伺服器的修訂又變了就照樣回 stale，確認框重新整理再問一次；沒有不比對修訂的強制套用（2026-12-12 拿掉 `force`）。

## 5. 介面候選

三個候選共用同一套後端與設定檔，差別在「管理員最常從哪裡開始」。

| | A 區域工作台 | B 規則矩陣 | C 車輛展示間 |
|---|---|---|---|
| 視覺稿 | `images/A-zone-workbench.png` | `images/B-rule-matrix.png` | `images/C-vehicle-showroom.png` |
| 主軸 | 先選區域，再調這區的車 | 車款 × 區域一覽，用規則批次改 | 先選車，再看它在哪些區域生成 |
| 最適合 | 「這個停車場車太多／太雜」 | 「所有 MOD 車減半」「軍車只在基地出現」 | 「這台 MOD 車我想讓它常見一點」 |
| 3D 預覽 | 右欄中型 | 小縮圖 | 中央大舞台 |
| 批次操作 | 勾選多台後倍率／停用 | 規則卡片 | 「套用到全部變體」 |
| 實作成本 | 中（清單＋參數＋預覽） | 高（自製矩陣格線、規則排序、全量資料） | 中（但區域參數要另開分頁） |
| 主要風險 | 跨區域的大範圍調整要點很多次 | 資料量最大、MP 傳輸最重；新手難懂 | 看不到單一區域的整體組成 |

**定案：C 車輛展示間。**分頁為「車輛」（C1，先選車再調它在各區域的權重，含「套用到全部變體」）與「區域」（C2，補上 C 看不到單一區域整體組成的缺口：區域參數、來源組成長條、車款表與批次列）。批次調整採第 4.1 節的固定三層倍率（來源／車輛／區域），不做 B 的可排序規則。

### 5.1 視覺稿審查後的介面規則（不論選哪案都適用）

1. 長清單與矩陣一律用原版 `ISScrollingListBox` 自帶捲軸，最後一列露出半列；矩陣固定首欄並顯示「顯示 7／44 個區域」這類計數。
2. 紅色只給「在所有區域停用此車」這類破壞性操作；關閉鈕與「已停用」狀態用中性色＋圖示。
3. 琥珀色只代表「可操作／已選取」。底部只有一顆主按鈕「檢視並套用 N 項變更」，按下開確認框，逐項列出目前值與新值、可逐項撤銷，確認後才送出（2026-12-12 使用者定案）；「新偵測」「已修改」用中性色＋圖示。
4. 熱度或比例底色上的文字依底色亮度切換深／淺字，確保至少 4.5:1。
5. 分頁統一叫「區域」，不叫「停車區域」（區域包含警察局、農場、故事分布）。
6. 清單列不放車輛縮圖：遊戲沒有現成縮圖，逐列建 3D 場景又太貴；預覽只保留一個場景。

### 5.2 入口與權限

**入口：原版管理面板（`ISAdminPanelUI`）多一顆「車輛生成控制」按鈕。**

- 原版在 `create()` 裡先加入所有按鈕，再依標題排序、排成兩欄，最後把「關閉」放在底部（`ISAdminPanelUI.lua:157-189`）。**本 MOD 的按鈕固定排在所有原版按鈕之後，不改動任何原版按鈕的位置。**做法是包裝 `create`：等原函式跑完，再把按鈕放進兩欄格子的下一格，寬度與間距沿用原版按鈕（`getWidth()`、`BUTTON_HGT`、`UI_BORDER_SPACING`）；接著把 `self.cancel` 下移一列，並用 `setHeight` 撐高面板。Workshop 上有 MOD 把按鈕直接貼在右下角（Skill Recovery Journal），會和「關閉」鈕搶位置，不採用。
- 另外包裝 `updateButtons`：先呼叫原函式（可能因權限不足直接關掉面板並 return，`:194-240`），再依權限設定本按鈕的 `enable`。原版在權限變動時會重新呼叫它（`RefreshCheats`、`OnRolesReceived`，`:412-441`），所以不需要自己輪詢。
- 管理面板只在多人連線時出現：左側圖示在 `isClient()` 內才建立（`ISEquippedItem.lua:905,939-941`），顯示條件是 `Role:hasAdminTool()`（`:147`、`Role.java:193-209`）。**單人改在地上按右鍵的選單加一項「車輛生成控制」**（2026-10-03 使用者選定，取代原本只有 debug 選單的入口）：`OnFillWorldObjectContextMenu`（`ISWorldObjectContextMenu.lua:213`）只在非多人時加這一項；本機玩家就是擁有者，不檢查權限。
- 面板本身沿用原版管理工具的慣例：`ISCollapsableWindow`、單一實例、再按一次就關閉。

**權限：沿用原版角色權限（Role／Capability），不另建名單。**

| 動作 | 需要的權限 | 原版預設誰有 |
|---|---|---|
| 看到按鈕、開啟面板、讀取設定 | `Capability.SandboxOptions` | moderator、admin（`Roles.java:446-469`）；gm 沒有（`:406-445`） |
| 套用變更、還原修訂 | 同上，**伺服器端**在 `OnClientCommand` 裡再檢查一次 | 同上 |

- 選 `SandboxOptions` 的理由：車輛生成比例屬於世界生成規則，性質和原版「沙盒設定」按鈕相同（原版以同一權限控管，`ISAdminPanelUI.lua:226`；封包層 `PacketTypes.java:421`）。家族 ItemCleaner 的沙盒寫入也用這個權限。
- 如果要**只限 admin**，改用 `Capability.ChangeAndReloadServerOptions`（moderator 預設被拿掉，`Roles.java:455`）。
- B42 的角色可以在伺服器上自訂，管理員可以把權限發給任何角色，不必改 MOD。
- UI 上的 `enable` 只是方便使用，真正的防線在伺服器：每個寫入命令都要重新檢查 `player:getRole():hasCapability(...)`。

## 6. 功能建議（原需求以外）

必要（沒有會出事或很難用）：

1. **實際占比顯示**：權重旁邊同時顯示正規化後的百分比。
2. **車款分組**：同名變體收成一組，可整組批次調整。
3. **新車政策與「新偵測」標記**：新 MOD 車第一次出現時標記，照 `newVehicles` 政策處理。
4. **車輛目錄匯出**：沒有 `catalog.json`，離線改 JSON 等於盲改。
5. **自動備份＋變更紀錄**：誰、何時、從面板或檔案、改了什麼；可一鍵還原到某個修訂。
6. **生效範圍提示**：面板與 Steam 說明都寫清楚「只影響之後新生成的區塊」。

建議（明顯加分）：

7. **區域數量參數**：每格生成機率、燒毀車、特殊車、車況、鑰匙機率；並唯讀顯示沙盒的 `CarSpawnRate`，說明它與區域參數的關係（`IsoChunk.java:967-986`）。
8. **指定生成塗裝**：區域表本來就能指定塗裝（`index`，`-1` 為隨機）；面板 3D 預覽可點色票切換塗裝（第 2 節）。
9. **故事分布分類**：`trades`、`delivery` 等表可以調，放在「進階」分組並註明只影響使用這些表的故事事件。
10. **權限**：沿用原版角色權限，見第 5.2 節。
11. **生成到身邊**（2026-11-09 定案，B 站玩家建議）：車輛分頁只選一台車時，3D 預覽右側的按鈕（2026-12-12 改版前在中欄底部）把目前預覽的車款與塗裝放在管理員身邊 12 格內的戶外空地。使用者裁定：車況同原版 `/addvehicle`（`AddVehicleCommand.java:111-115`：鑰匙插在點火開關、零件全修好、駕駛座車門解鎖）；單人與多人管理員都能用，多人另要 `Capability.ManipulateVehicle`（同 `/addvehicle`，`AddVehicleCommand.java:40-42`）。結果只寫 server-console，不進變更紀錄。車款不照原版換成當地版本（原版 `ProfessionVehicles.CheckSwap`，`/addvehicle` 也會換）：生的就是選的那一款，也不消耗當地獨一車（2026-11-10 E2E 發現後補的，車況裁定不受影響）。設計稿：https://share.onorca.dev/a/dmiL6IkBdq_y

暫不做（目前證據不支持或屬其他 MOD）：

- 3D 顏色切換：預覽車漆色寫死，需要 Java 層改動，Workshop MOD 做不到。
- 3D 預覽隱藏選配零件：場景沒有隱藏零件模型的命令，需要 Java 層改動。
- 重配已生成的車：屬 VehicleManager 的範圍。
- 控制直接指定車型的故事事件：原版沒有入口。

## 7. 實機驗證結果（2026-09-26，E2E `spike-mp`，42.20.4 no-Steam 專用伺服器＋一般模式客戶端，9 步 9 檢查 PASS）

1. **`VehicleType.Reset()` 可以在執行中的伺服器使用。**所有區域改成只生救護車並 `Reset()` 後，路易斯維爾新區塊 5/5、Rosewood 新區塊 10/10 都是救護車；基準區（改表前）0/2。移動途中每秒連續 `Reset()` 20 次也沒有錯誤或例外。這符合原始碼：伺服器生車（`ServerMap.preupdate` → `Load2` → `AddVehicles`）和 Lua 同在主迴圈（`GameServer.java:972`），不會競態。**設計採「立即生效」，不需要重啟。**
2. **套用時機不受限。**檔案載入、`OnGameBoot`、`OnInitWorld`、`OnInitGlobalModData`、`OnLoadMapZones`、`OnServerStarted` 塞進的哨兵區域全部進了快取；第一台車在 `OnServerStarted` 之後才生成（玩家連線時）。正式 MOD 在 `OnServerStarted` 套用設定並呼叫一次 `Reset()`，之後每次設定變更也是「改表 → `Reset()`」，不必依賴載入順序或 `loadModAfter`。
   - `VehicleType.vehicles` 靜態欄位 Lua 讀得到（`VehicleType.vehicles:size()`；本輪 70 個區域鍵，含 6 個哨兵與測試伺服器範本啟用的其他 MOD），可用來做健康檢查。
3. **3D 預覽在一般 MP 客戶端可用。**非 debug 客戶端建立 `ISUI3DScene` → `createVehicle` → `setVehicleScript` 顯示 `Base.StepVanMail`，切到 `Base.CarLuxury` 也立即換模型（截圖 `temp/e2e-spike/preview*.png`，本機）。兩台都是原版車；若初始化當下模型還沒載入，場景會一直空白，直到再次 `setVehicleScript`（`UI3DScene.java:6101-6105,6382-6387`），MOD 車第一次顯示時要在實作中處理。`setZoom 8` 對 640×400 的場景太近，實作時要依車身長度調整縮放。
4. **JSON 解析**：原版沒有 Lua JSON 函式庫；複製 Economy 的 `ECCore.lua` codec 到本 MOD 命名空間（第三個 consumer 出現時再抽共用）。

**單人（2026-10-03，E2E `core-sp`，42.21.0 一般模式、不帶 `-debug`）**：`OnInitGlobalModData` 開服即建立設定檔並套用修訂 1；真的在地上按右鍵出現入口、點選後開啟面板；經面板套用、外部改檔經輪詢套用都生效，新區塊 14/14 為標記車；壞檔被拒且保留舊設定。結論與多人相同。

**42.21.0 重驗（2026-10-02）**：`VehicleType.java`、`UI3DScene.java` 與 42.20.4 逐位元組相同，`IsoChunk` 的生車流程（`AddVehicles`、`RandomizeModel`）未改；`spike-mp` 重跑 PASS（哨兵六個事件全進快取、Reset 後 A 4/4、B 10/10 為標記車、預覽兩張車體正常），上述結論不變。原版區域表與車輛 script 也沒有變（`core-mp` 收回的目錄與 42.20.4 相同）。

## 8. 待決定

1. ~~介面方向~~：已定案 C（見第 5 節）。
2. ~~`newVehicles` 預設值~~：`keep`（2026-09-26 定案）。
3. ~~`Reset()` 安全性~~：實機驗證可用，採立即生效（2026-09-26，第 7 節）。
4. ~~3D 預覽~~：放 v1（2026-09-26 定案；一般 MP 客戶端已實機驗證可用）。
5. ~~面板權限~~：`Capability.SandboxOptions`（2026-09-26 定案）。

## 9. 已探索停車區補車（2026-10-22 定案；預設關閉）

原版只在區塊第一次生成時生車（第 3 節限制 1），長期伺服器上被開走、撞爛、拆掉的車不會回來。這個功能在**玩家很久沒去的停車區**補回原版平均的車數。設計稿（公開頁）：https://share.onorca.dev/a/XEuMtWDh7IY7

### 9.1 使用者裁定（2026-10-22）

1. 放在本 MOD、預設關閉；面板第 3 頁「補車」與設定檔 `respawn` 段都能開。
2. 每個 64×64 格（伺服器一次載入的單位）補到「這一格原版平均會有的車數」，不是每個車位都補滿。
3. 多人只補在每位線上玩家 88 格外（客戶端最大載入範圍外，看不到車憑空出現）；單人同一套規則，距離改成 40 格（單人的區塊要走近才載入）。
4. 門檻用**現實時間**，預設 168 小時（7 天），和日長設定無關。
5. 剛開啟、紀錄還不滿門檻時，改用引擎記在區域上的「最後有人看到」遊戲時間，照日長換算成現實時間。

### 9.2 設定（`config.json` 的 `respawn`，只寫和預設不同的值）

| 欄位 | 預設 | 範圍 | 意思 |
|---|---|---|---|
| `enabled` | `false` | 布林 | 開關 |
| `unseenHours` | 168 | 1–8760 | 這一格多少現實小時沒人去才補 |
| `density` | 100 | 10–100 | 補到原版平均的幾成 |
| `safehouseMargin` | 10 | 0–50 的整數 | 安全屋外圍幾格內不補（另加半個車長） |

### 9.3 運作

1. **停車區索引**（開服一次）：原版 `doMapZones`（`metazoneHandler.lua:82-155`，`OnLoadMapZones` 觸發，`IsoWorld.java:2053`）逐一呼叫 `IsoWorld.registerVehiclesZone`（只收 `Vehicle`／`ParkingStall`，`IsoMetaGrid.java:822-843`）。本 MOD 包住方法表上的這個函式（原函式存成 `MinidoracatVehicleSpawnControl_registerVehiclesZone`，Lua 重載不疊包），記下名稱、位置、大小、`Direction` 屬性（Lua 讀不到 `VehicleZone.dir`，`VehicleZone.java:16-28`）與 `isFaceDirection()`；跳過 z≠0、`TestVehicles`、名稱含 trafficjam、位置大小重複的區（引擎 `checkVehiclesZones` 也刪，`IsoMetaGrid.java:872-913`）。`OnLoadedMapZones`（`IsoWorld.java:2068`）照 `IsoChunk.AddVehicles_OnZone`（`:941-1118`）算出車位：預設朝北、寬 4–6 且高 ≤3 或 ≥6 朝西、有 `Direction` 照它；南北向每 3 格一位、每排 5 格，東西向相反。多邊線停車區由 Java 直接登記、不經過 Lua，不補。
2. **足跡**（`MVSC_RespawnTrack.lua`）：每秒讀一次線上玩家座標，把附近 88 格內、有車位的 64×64 格記成現在（`getTimestamp()`，`LuaManager.java:9287`；哪些格有車位由停車區索引給）；玩家移動 ≥16 格或滿 60 秒才重記。每格記 `last`（最後有人）、`start`（這次來訪開始）、`prev`（這次來訪前最後有人）；600 秒沒人靠近算這次來訪結束。記過的格一直留著，空多久都認得出有人去過（2026-12-24 起；之前空超過「門檻＋1 天」就丟掉，戶外停車場因此空越久越不補）。有停車區登記失敗時索引不完整（引擎沒收下的也算，例如 `Direction` 寫錯，`MethodCaller.java:34-43` 只記 log 不回傳），分不出哪些格沒有車位：這次開服一格都不丟，已有的格照樣更新，log 寫 `some zones failed`。
3. **觸發**：`LoadChunk`（伺服器載入區塊也觸發，`IsoChunk.doLoadGridsquare`）時，舊區塊（不是 `isNewChunk`）有車位就把它的 64×64 格排進佇列；新區塊引擎剛照原版生過車，立刻記成補過，之後卸下重載或重啟也不補（單人進場那批比第一個 tick 早，`IngameState.java:745`，先記下、讀完足跡檔再併進去；這次才開啟補車的話從開啟那刻算）。專用伺服器等 15 秒再處理（這 15 秒內卸下又載入就重新等）（存檔車在背景讀車輛資料庫，`ServerMap.java:809,817-825`、`VehiclesDB2.java:343-348,491-522`，沒有讀完的事件）；佇列放超過 300 秒丟掉；每個 tick 最多處理一格。實測（E2E `respawn-perf`，2026-10-22）：補了車的那個 tick，伺服器 Lua 多花 3–10 ms（一格補 1–2 台）；沒補車時的成本落在兩輪關閉之間的差異內（`Lua - OnTick` 每 frame 約 +0.03–0.05 ms）。
4. **哪些車位算數**：只算有人去過的車位，下面兩種任一成立就算。（a）引擎記到有人看過這一區：玩家看見格子時引擎更新區域的 `hourLastSeen`（`Meta.java:17-38`），生故事時會把 0 加 1（`IsoChunk.java:1861,3059`），所以 ≥2 才算；原版物資重生用同一組資料（`LootRespawn.java:112-115`）。單人由 `LightingJNI` 記，戶外也算（`LightingJNI.java:1510-1521`）；**專用伺服器只在看見房間裡的格子時更新**（`ServerLOS.java:247` → `IsoGridSquare.CalcVisibility`，room 為 nil 就跳過，javap 確認），戶外停車場要同一區有人看過室內才記得到。（b）足跡在這次來訪之前就有紀錄：開啟後有人來過這一格 88 格內（多人戶外主要靠這一條）。玩家在這區蓋過東西（`haveConstruction`，`Zone.java:245-269`）的車位不補。
5. **多久沒人**：`quietBefore`＝這次有人來之前，這一格空了多久。時間到了的區塊在第一次評估時就記成補過（車位這次才第一次被看見也一樣），從那一刻重新計時，同一次來訪不會在玩家看過之後再補；補過的紀錄不看門檻，要等之後又有人來過、走了（足跡比它晚）才丟，所以來訪待得比門檻久也不會補第二次；同一格裡這次還沒檢查過的區塊不受影響。「有人去過」只看足跡，補過的紀錄不算。開啟後還沒有紀錄的格子只能從開啟那刻算；不滿門檻時改用區域的「最後有人看到」遊戲小時換算（每遊戲小時 `minutesPerDay × 2.5` 現實秒）。
6. **補到多少**：目標＝`floor(Σ 已探索車位的每格機率 × density/100 + 雜湊(格座標))`。每格機率照引擎：`spawnRate` 依沙盒 CarSpawnRate 換算（2 是 ÷10 取上整、3 是 ÷1.5 取上整、5 是 ×2，1 不生車）再加 1%（`IsoChunk.java:985-996`；預設一般停車格 16 → 17%）。引擎用的是每個車位抽到的車種的 `spawnRate`，這裡用車位所在區的，抽到特殊車或燒毀車時略有差異。雜湊只看座標，同一格目標固定、不會越補越多。現有車數用車位格的 `isVehicleIntersecting()`（`IsoGridSquare.java:9895-9916`）判斷，60 秒內剛放的車也算（引擎要過幾幀才把新車放進區塊的車輛清單，單人區塊陸續載入時同一格會接連補幾次）；已有的車算在目標內，空車位隨機順序補到目標為止。
7. **放車**：車種用 `VehicleType.getRandomVehicleType`（`VehicleType.java:168-205`，含特殊車、燒毀車、特殊區換一般車），車款依生效表 `spawnChance` 加權、指定塗裝照 `index`（同 `RandomizeModel`，`IsoChunk.java:1317-1358`）。放車用 `addVehicleDebug`（`LuaManager.java:10791-10828`，Lua 唯一會把車寫進區塊與車輛資料庫的入口），`getSqlId() == -1` 算失敗。同一個 tick 內改回引擎生車的樣子：`setZone`、`setVehicleType`、特殊車不上色（`BaseVehicle.java:733-735`）、照沙盒 CarAlarm 擲警報、每個零件 `setRandomCondition`（`VehiclePart.java:225-291`）再跑零件的 create（`Vehicles.lua:114-288`）、依區域車況設鏽。客戶端在 88 格外，第一次收到這台車時車況已經改好。
8. **安全門**（放之前逐項檢查，任一不過就跳過這個車位）：車身外框（含 ±0.2 弧度與 0.3 格餘量）每一格要是實心地板、不是牆、樹、水，沒有車、人、殭屍、動物、屍體、地上物品或玩家蓋的東西；車心離每位玩家 ≥88 格（單人 40）；不在安全屋（原版 `SafeHouse`，範圍 `[x, x2) × [y, y2)`，`SafeHouse.java:596-653`）外圍 `safehouseMargin + ceil(車長/2)` 格內。
9. **只加不刪**：補車不刪、不移、不修任何已在世界上的車（`verify_mod.py` 檢查 14 擋這類呼叫）。綁車 MOD 的車不會被動到；Vehicle Manager 只把授權過的車記進帳本（`OwnershipSystem.lua:1040-1055`、`ParkedGuard.lua:264`），新補的車對它是一般無主的世界車。

### 9.4 紀錄與隱私

- 足跡只寫在第 4.1 節資料夾下的 `respawn/<世界名>/tracker-a.txt`、`tracker-b.txt`，每個世界首次載入各自核對轉存。平常每 300 秒輪流寫一份；有區塊到期評估過（補了幾台都算）或剛生成時，10 秒內再寫一次，多次合併成一次（專用伺服器關服不觸發 `OnSave`；沒人在線、伺服器暫停時由 `OnTickEvenPaused` 寫，`IngameState.java:1338,1509`）；單人存檔 `OnSave` 時也寫（`GameWindow.java:1020,1047`），確認結尾代數才進位，寫到一半當機就讀另一份。有車位的格子一直留著；足跡已經更晚的補車紀錄、沒有車位的格子（舊版記的）不寫回去。
- 檔案格式（純文字，一行一筆）：第 1 行版本 `# MinidoracatVehicleSpawnControl respawn tracker v1`；第 2 行 `gen=代數 world=世界識別碼 enabledAt=開啟時間 savedAt=存檔時間 worldAge=世界年齡（遊戲小時）`；`c 格x 格y last start prev`（64×64 格的座標＝世界座標 ÷ 64；三個時間是 Unix 秒，prev 0＝開啟後這是第一次來訪）；`r 區塊x 區塊y 補車時間`（8×8 區塊）；最後一行 `end gen=代數`，沒有這行就當作沒寫完。沒有玩家名稱、帳號或確切座標。每次存檔整份重寫，不會越存越大。
- 筆數上限：由停車場數量決定，和開服多久、多少玩家無關。原版地圖 65,040 個 64×64 格裡，有車位的只有 2,411 個，有車位的 8×8 區塊 12,572 個（2026-12-24 用 `R.buildIndex` 跑原版停車區算出）。一行最多 43 bytes（`c`）、23 bytes（`r`），所以原版地圖的檔案最大約 0.4 MB（全圖都有人去過、每個區塊都留著補車紀錄）；地圖 MOD 依它多出來的停車場增加；拿掉地圖 MOD 後，那裡最後一批補車紀錄會留著（每筆 23 bytes）。寫檔走 42.23 的 `ModStorage.writer`（`ModStorage.java:175-180`），沒有大小限制。
- 專用伺服器實測（2026-12-25，獨佔機器，每種規模各 1 輪、存 5 次取中位數）：4,300 格＋1,400 筆補車紀錄 202 KB，存一次 16 ms（12–42）、開服讀 108 ms；2,411＋12,572（原版地圖上限）385 KB，47 ms（24–50）、196 ms。路易斯維爾 16 個停車場去過、開空、空 30 天後走一圈：補 108 台（26 次檢查），補車的檢查中位數 8 ms、最長 47 ms，沒補車的 74 次 0–2 ms；有檢查的 100 個 tick 平均間隔 102 ms、最長 142 ms，沒檢查的 3,883 個平均 100 ms、最長 463 ms。
- 遊戲內實測（2026-10-22，Kahlua，單人 `--no-debug`，用真的 `T.save`／`T.init`）：5,000 格＋2,000 筆補車紀錄存一次 10 ms、讀 60 ms；20,000＋8,000 存 27 ms、讀 242 ms；整張地圖 65,040＋20,125 存 94 ms、讀 844 ms；80,896＋20,125 存 115 ms、讀 1,431 ms。存檔每 300 秒一次；讀檔只在開服後第一個 tick（兩份都讀，上面的讀檔時間含另一份較小的檔）。
- 不放全域 ModData：任何登入的玩家都能要走整張全域表（`GlobalModDataRequestPacket.java:15,32`、`GlobalModData.java:171-205`），這份紀錄等於全服玩家的行蹤。全域 ModData `MinidoracatVehicleSpawnControl_Respawn` 只放隨機的世界識別碼。
- 第一次開啟、或關閉後再開啟：從開啟那刻記（關閉就清空紀錄）。開服讀到的紀錄屬於同名的另一個世界（識別碼不同），或世界在沒有記錄的情況下多跑了超過兩次存檔間隔的遊戲時間（MOD 拿掉一陣子又裝回），也從頭記；這段期間由第 9.1 節第 5 點的換算接手。
- 面板與 `status.json` 只看統計：補了幾台、跳過原因、最近補在哪一區。伺服器每 10 分鐘在 console 印一行統計。

### 9.5 已知限制

1. 鑰匙機率固定是引擎預設的 70%：`addVehicleDebug` 把車加進世界時就決定了（`BaseVehicle.java:2912`，由 `:7996` 呼叫），區域的 `chanceToSpawnKey` 用不到。
2. 車心比原版偏約半格、角度多 ±0.2 弧度（`addVehicleDebug` 把車心放在格子西北角並加隨機角度）。
3. 單人用現實時間：關掉遊戲的時間也算。
4. 伺服器當機時最多少記 5 分鐘的足跡（存檔間隔），或 10 秒內的補車紀錄。
5. 多邊線停車區不補（由 Java 直接登記，Lua 看不到）。原版 Muldraugh 地圖的 9693 個停車區沒有一個是多邊線（`objects.lua` 2026-10-22 查），只有地圖 MOD 可能有。
6. 只看原版安全屋清單：安全屋 MOD 暫停保護的期間擋不到。
7. 車身跨進隔壁 64×64 格時：那邊的區塊沒載入就不放（格子是 nil，`R.squareFree` 算擋住）；那邊剛載入、存檔車還沒回到世界的不到 1 秒內（E2E 實測 0.1–0.6 秒），看不到那邊的車，因為只等補車這一格的 15 秒。
8. 多人：開啟前的來訪只能看引擎的區域紀錄，專用伺服器只在看見室內格子時更新（9.3 第 4 點）。旁邊建築沒人看過室內的戶外停車場，要開啟後有人來過一次，之後滿門檻沒人去才補。
