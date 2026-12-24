# Minidoracat Vehicle Spawn Control

讓伺服器管理員用遊戲內面板或設定檔，調整各區域生成多少車、生成哪些車；原版與 MOD 車輛都會自動列出。單人遊戲也能使用。

Project Zomboid Build 42 MOD。

## 截圖

### 繁體中文

| | |
|---|---|
| ![車輛分頁與 3D 預覽](docs/screenshots/zh/01-vehicle-preview.png) | ![多款塗裝的色票](docs/screenshots/zh/02-paint-swatches.png) |
| ![多選車款一起調整](docs/screenshots/zh/03-batch-edit.png) | ![區域的車型組成](docs/screenshots/zh/04-zone-composition.png) |
| ![套用前的變更清單](docs/screenshots/zh/05-pending-changes.png) | ![變更紀錄與明細](docs/screenshots/zh/06-change-history.png) |

### English

| | |
|---|---|
| ![Vehicle tab with 3D preview](docs/screenshots/en/01-vehicle-preview.png) | ![Paint swatches for multi-skin vehicles](docs/screenshots/en/02-paint-swatches.png) |
| ![Batch edit of selected vehicles](docs/screenshots/en/03-batch-edit.png) | ![Vehicle mix of a zone](docs/screenshots/en/04-zone-composition.png) |
| ![Pending changes before applying](docs/screenshots/en/05-pending-changes.png) | ![Change history with details](docs/screenshots/en/06-change-history.png) |

日文截圖在 `docs/screenshots/jp/`。Steam Workshop 用的 JPG（每張 ≤280KB）在 `docs/screenshots/steam/{en,zh,jp}/`，作品頁依英文→中文→日文、檔名順序排列。

## 功能

- **自動收錄車輛**：開服時列出原版與所有已安裝 MOD 的車輛，依實際載入紀錄分出來源 MOD，同名變體收成一組
- **調整生成數量**：調整一般車位的每格生成機率，以及一般車、燒毀車、特殊車、零件損壞、附鑰匙的機率與車況。塞車路段的密度由遊戲決定，仍可調車款權重
- **調整車型比例**：整個 MOD 一起調的整包倍率、單一車款的倍率、各區域的車款權重；可以停用車款、把車加進原本沒有它的區域、指定生成的塗裝
- **遊戲內面板**：多人從原版管理面板最後一格進入；單人在地上按右鍵選「車輛生成控制」。分成車輛、區域、補車、設定檔同步、變更紀錄五個分頁；3D 預覽可旋轉、平移、縮放，多塗裝車款會列出各款塗裝色票，點色票就能切換 3D 預覽的塗裝（受遊戲內建引擎限制，預覽車色固定，實際生成的車照常隨機上色）
- **生成到身邊**：車輛分頁只選一台車時，按「生成到身邊」就在身邊 12 格內的戶外空地放一台目前預覽的車款與塗裝；車況同原版管理員生車（全部修好、鑰匙插在車上、駕駛座車門沒鎖），不會放進室內、卡在牆或圍籬上，也不會壓到其他車
- **設定檔**：也可以直接編輯 `config.json`。運行時每分鐘檢查一次，空服暫停時要等有人上線。執行中遇到無效設定沿用目前值；開服時讀到無效設定則保留原檔，使用原版與各 MOD 的初始分布
- **防誤操作**：按「檢視並套用」逐項核對或撤銷，再確認套用。遇到新修訂請重新核對；儲存失敗會保留草稿，若無法確認舊檔已復原，重啟前請先核對 `config.json`。最近 10 份生效設定中，有備份的可從變更紀錄還原；備份不見或壞了的那一版會標成「少了還原點」
- **權限**：沿用原版角色的「沙盒設定」權限（預設為版主與管理員），伺服器端也會再次檢查；「生成到身邊」另外要原版生車用的 ManipulateVehicle 權限（預設也是版主與管理員）；單人不需要權限

調整只影響之後第一次生成的區塊，已經生成的車不會重抽。

## 設定檔

看「設定檔同步」分頁的資料夾。專服改伺服器主機、合作改房主、單人改自己的 PZ 使用者目錄（預設 `~/Zomboid`，Windows 為 `%USERPROFILE%\Zomboid`；指定 `-cachedir` 時用它取代 `Zomboid`）。例如：

- 42.22.2：`Zomboid/Lua/MinidoracatVehicleSpawnControl/config.json`
- 42.23 起：`Zomboid/mod_storage/minidoracatvehiclespawncontrolfor42/MinidoracatVehicleSpawnControl/config.json`

**升級與回復**

1. 關服或退出遊戲，停止自動改檔，將世界與兩處已有的本 MOD 資料夾一起備份到別處，包含 `backups/` 和各世界的 `respawn/`。先查最後成功修訂和有無待復原警告。
2. 新位置還沒有 `storage.txt` 時，載入會逐檔採用新位置已有的檔案，缺的才從舊位置補（舊版本 MOD 在 42.23 開過服，就會在新位置留下部分檔案）。整組先核對設定、狀態、歷史及可還原的槽，補齊後讀回確認，最後才切換設定；補車足跡在各世界首次載入時另行處理。原檔保留。專服建議停機先複製整個本 MOD 資料夾到新位置旁的暫存目錄，逐檔比對大小、SHA-256，確認新目標不存在再改名就位，將舊目錄移到兩個搜尋位置之外。不要搬整棵 `Lua/`。
3. 轉存中斷，或 `state.json`、`history.json` 缺了或損毀時，本 MOD 會暫停相應的初始化，面板寫出原因和是哪一個檔；先停機保留現場，查主機日誌，舊的狀態檔不代表這次成功。轉存完成後，`backups/` 裡少一份或壞一份不會停，只有那一版不能還原。不要按日期混拼、刪新檔或雙寫。對照備份、修訂、最近十個槽及足跡代數，確認一套完整資料後再啟動。若曾在 42.23 用舊版本改設定、之後退回 42.22 又改過，退回期間的修改在舊位置會被新位置的同名檔遮住：升級前把新位置的本 MOD 資料夾整份移到兩個搜尋位置之外，改由舊資料完整轉存。
4. 開服後只改目前版本的 `config.json`。例如將下例的 `spawnRate` 從 16 改成 18，在同一資料夾另存、確認原文與修訂仍相同再替換。看本次 `status.json` 的 `checkedAt`、`ok`、`revision` 和同修訂的 `catalog.json`，再重開確認未多一筆。`PauseEmpty` 開著時要有人在線才輪詢。
5. 回退先停機備份變更，核對要保留的修訂。把本 MOD 的 42.23 資料夾整份移到兩個搜尋位置之外，再還原相配的遊戲、MOD、世界與 42.22 資料。否則再升級時，同名的新檔可能遮住回退期間的變更。

**恢復預設**：停機刪掉 `config.json` 等於恢復預設。下次開服會建立新的預設檔並照常運作，變更紀錄與備份都留著；面板「設定檔同步」分頁會用警告色提醒，並指出可以從變更紀錄還原哪一版，改過設定或還原後就消失。原本開著的補車會先停著，足跡紀錄保留到你還原或改設定為止：想還原就先還原，不要先套用別的設定。只刪這一個檔。`storage.txt` 還不在（沒搬完舊資料）時例外：舊位置還有 `config.json` 就照舊接手它，只剩變更紀錄或備份就停下等你核對，兩種都不建預設。另外，`backups/` 只剩一份能用、而且重建預設會把它蓋掉時也會停下，面板寫出是哪一份：把它複製成 `config.json`，約一分鐘後就恢復；車輛 MOD 換過的話，可能還要照面板的錯誤改幾處；讀不到的話先修好讀取權限。

如果找不到完整備份，而你願意放棄歷史、還原槽與車款首次出現的紀錄，請先停機封存兩處原件，只將確認有效的 `config.json` 放回使用中的空目錄，修訂會從 1 重新開始。另行核對並保留相符世界的 `respawn/`，不要混用不同存檔的足跡。

| 檔案 | 用途 |
|---|---|
| `config.json` | 管理員編輯的設定，只記和原本不同的地方 |
| `catalog.json` | 唯讀：所有車款、來源 MOD、出現在哪些區域與實際占比，用來查正確的車款名與區域名 |
| `status.json` | 唯讀：最近一次檢查是否成功、錯誤、警告與新偵測的車 |
| `history.json`、`backups/` | 變更紀錄（最近 50 筆）與最近 10 份生效設定的備份 |
| `state.json` | 內部狀態（修訂號、各車款第一次出現的時間），不要手改 |
| `storage.txt` | 自動轉存確認記號，主目錄與各世界的足跡目錄分開記錄；請連同資料保留，不要自行建立 |
| `rebuilding.txt` | 重建不見的 `config.json` 時的進度記號，不要手改 |

```json
{
  "schema": 1,
  "newVehicles": "keep",
  "sources": {
    "pz-vanilla": { "multiplier": 1.0 },
    "SomeVehiclePack": { "multiplier": 0.5 }
  },
  "vehicles": {
    "Base.CarLightsPolice": { "enabled": false },
    "Base.PickUpTruck": { "multiplier": 2.0 }
  },
  "zones": {
    "parkingstall": {
      "spawnRate": 16,
      "chanceToSpawnBurnt": 0,
      "weights": { "Base.CarNormal": 20, "Base.VanAmbulance": 3 },
      "skins": { "Base.CarNormal": 2 }
    }
  }
}
```

實際權重＝區域權重 × 車款倍率 × 來源倍率；結果是 0 或被停用的車會從該區移除。權重是同區車款的相對比例，不是每格生成機率。一般車位還受 `spawnRate` 和沙盒設定影響。區域名要和 `catalog.json` 列的完全相同（大小寫也算）。各欄位的完整說明見 [繁中指南](STEAM_GUIDE.md)。

## 安裝

- Steam Workshop：https://steamcommunity.com/sharedfiles/filedetails/?id=3812410742
- **必要前置 MOD**：[Minidoracat UI Library](https://steamcommunity.com/sharedfiles/filedetails/?id=3789836701)（`require=MinidoracatUIFor42`；沒有訂閱時本 MOD 不會載入）
- 專用伺服器：`Mods=` 加入 `MinidoracatUIFor42` 與 `MinidoracatVehicleSpawnControlFor42`，`WorkshopItems=` 加入兩者的 Workshop ID
- 手動安裝：把 `MOD/MinidoracatVehicleSpawnControlFor42/Contents/mods/MinidoracatVehicleSpawnControlFor42` 複製到 `%USERPROFILE%\Zomboid\mods\`

## 開發

- `link_workshop.bat`：手動同步、狀態檢查與歸檔卸載（實體副本，不建立連結）
- `PZ_Test.bat`：啟動前自動同步 MOD 與家族依賴；Steam／no-Steam／Debug／多開皆保留
- 提交前閘門：`uv run scripts/verify_mod.py`（靜態檢查）與 `lua scripts/smoke_harness.lua`（行為測試）
- 若 PZ 不在預設安裝路徑，用環境變數 `PZ_PATH` 指向遊戲目錄
- 設計提案與視覺稿：`docs/design-proposals/`

## 版本

版本號格式：`{PZ 版本}-{mod 版本}`（例 `42.21.0-0.1.0`），詳見 [CHANGELOG.md](CHANGELOG.md)。

## 授權

本專案採 [MIT License](LICENSE)（Copyright (c) 2026 Minidoracat），涵蓋作者持有權利的全部內容：`MOD/**/media/lua/` 下的 Lua 與翻譯 JSON、`mod.info`／`workshop.txt`、`scripts/` 下的 Python／PowerShell／Lua 工具與測試、專案文件，以及依自訂提示詞產製的封面與設計視覺稿（`preview.png`、`42/poster.png`、`workshop/preview.gif`、`docs/design-proposals/images/`）。

下列內容含第三方權利，不在 MIT 授權範圍內：

- `docs/screenshots/**`：Project Zomboid 實際遊戲畫面截圖，畫面內容權利屬 The Indie Stone，僅作為本 MOD 的說明用途。
- Project Zomboid 引擎、API、遊戲素材與商標屬 The Indie Stone；Steamworks API 屬 Valve，兩者都不隨本專案散布。

程式碼註解與文件中的 `*.java:行號` 是對 Project Zomboid 引擎行為的出處標註，本倉庫不含任何反編譯原始碼。

## 作者

Minidoracat — [Discord](https://discord.gg/Gur2V67) | [Twitch](https://www.twitch.tv/minidoracat)

### 發布到 Workshop

首發用遊戲內 Workshop 上傳器（只有它能建立新作品）。之後的更新雙擊 `Publish_Workshop.bat`：先確認 Steam 用戶端已以作者帳號登入，
再選擇更新 MOD 內容（含 `STEAM_CHANGELOG.md` 更新說明）／GIF 封面／簡介／預覽圖／全部；提交後回查 Steam，
任一不符即以非零碼結束。設定在 `scripts/workshop_publish.json`（Workshop ID、簡介語言槽來源、GIF 路徑）。

```
uv run --no-project python -B scripts/publish_workshop.py --mode all --yes       # 自動化／AI；或 content / preview / description / screenshots
uv run --no-project python -B scripts/publish_workshop.py --mode all --dry-run   # 只檢查、顯示計畫
```

退出碼：`0` 成功／`2` 參數或取消／`3` 未登入、帳號不是擁有者／`4` 前置檢查失敗／`5` 提交失敗／`6` 已提交但回查不符。
網頁動態封面放 `MOD/<資料夾>/workshop/preview.gif`（不在 `Contents/`，不會下載給玩家）；遊戲內上傳器仍用 `preview.png`，
且每次會把網頁封面覆回靜態，需要動態封面時一律改用本工具發布。
