[h1]Minidoracat Vehicle Spawn Control for B42 42.23.0-0.6.0[/h1]
[i]2026-12-14[/i]

[b]English summary[/b]
[list]
[*] Requires Project Zomboid 42.23.0. Settings move to a new folder and old data is checked before it is carried over, so back up first.
[*] Compare current and draft values side by side, undo individual edits and confirm before applying.
[*] Failed saves keep your draft, but if recovery is uncertain, check your settings and backup before restarting.
[*] Multiplayer warns you about newer settings before you overwrite them and keeps edits made while applying or restoring.
[*] Apply or discard pending edits before restoring, and check History before retrying if the server does not reply.
[*] Tiny weights no longer round to zero, and an empty special vehicle list no longer disrupts other spawns.
[*] In traffic jams you can adjust the vehicle mix, but the game sets the density.
[/list]

[h3]🔄 變更[/h3]
[list]
[*] [b]支援 Project Zomboid 42.23.0，升級前請先備份[/b]：這版起需要 42.23.0。設定改存新資料夾，設定檔同步分頁會顯示位置；舊資料會核對後轉存，保留變更紀錄、備份與各世界的補車紀錄；在 42.23 開過舊版本留下的新檔會優先沿用。資料不完整時會暫停載入，避免覆蓋原檔
[*] [b]管理面板重新設計[/b]：上方看 3D 預覽，下方比較這台車在各區的權重。區域分頁並排列出生成設定與車款
[*] [b]套用前先看清單[/b]：按「檢視並套用 N 項變更」逐項核對、撤銷，再按「套用 N 項變更」才生效
[*] [b]占比可對照目前與草稿[/b]：車輛與區域分頁都能比較，滑鼠移到占比上還能看原版數字
[*] [b]多選車款時能逐台取消[/b]：已選車款集中列出，可一鍵把倍率設為 0.5、1 或 2
[*] [b]區域分頁能搜尋並加入車款[/b]：「更多參數」可調附鑰匙與零件損壞的機率
[*] [b]補車改用開關[/b]：統計卡列出執行情況，表格顯示最近補車的位置與數量
[*] [b]設定檔同步分頁更好讀[/b]：可篩選錯誤與警告，分頁標出待處理數。新增檔案用途說明，用下拉選單設定新偵測車款
[/list]

[h3]🔧 修正[/h3]
[list]
[*] [b]按下套用或還原後繼續編輯，剛改的內容會消失[/b]：現在保留新編輯。途中放棄再改也不會多出一筆反向變更
[*] [b]重開後補車紀錄可能消失[/b]：設定損毀時不再清空足跡，地圖邊緣的足跡也能讀回。存檔中斷時保留最後一份完整紀錄
[*] [b]塞車路段調了每格生成機率也沒用[/b]：純塞車區不再提供這項調整。遊戲決定密度，仍可調車款權重
[*] [b]儲存失敗卻顯示成功[/b]：現在會提示失敗，保留草稿與生效中的設定。若無法確認舊檔已復原，重啟前請先核對設定與備份
[*] [b]剛存好的設定檔可能被蓋掉[/b]：套用或還原前會先檢查外部修改。遇到有錯的檔案會保留原檔，請先修好再試
[*] [b]很小的車款權重可能被存成零[/b]：儲存不再把小數四捨五入到第六位，避免誤停用車款
[*] [b]多人面板卡在載入或套用中[/b]：現在會等設定收齊才顯示。沒收到回覆會提示核對，不會自動重送；草稿太大會提示改用設定檔
[*] [b]停用所有特殊車可能連其他車位都生不出車[/b]：特殊車機率暫降為 0%，恢復可用車款後會沿用原設定
[*] [b]關閉面板後仍能按舊按鈕[/b]：對話框與選單會一起關閉。按住套用時若重新載入，放開也不會送出
[*] [b]多人編輯可能互相覆蓋[/b]：從第一版起，重開面板或確認途中可能漏掉更新。現在設定再變就要重新核對才能覆寫
[*] [b]還原舊版會丟掉未套用的編輯[/b]：從第一版起，提示誤稱不受影響。現在有草稿時不能還原，請先套用或放棄
[*] [b]別人更新後按「放棄變更」仍看到舊設定[/b]：從第一版起要再手動載入。現在放棄就會重載，即使沒有本機編輯也能更新
[*] [b]變更標示和清單對不上[/b]：整區還原會標出已修改，倍率改回原值不再多算一項
[*] [b]清空車款仍顯示原來的生成機率[/b]：確定無車時顯示 0%；若可能改抽特殊車或燒毀車，會說明機率不固定
[/list]
