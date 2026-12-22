[h1]Minidoracat Vehicle Spawn Control for B42 42.23.0-0.6.1[/h1]
[i]2026-12-22[/i]

[b]English summary[/b]
[list]
[*] If the config file is missing when the server starts, the mod now creates default settings and keeps working instead of stopping completely.
[*] The Config file tab warns you and names the revision you can restore from History.
[*] Refill stays paused with its records kept until you restore or change the settings.
[*] Returning to 42.23 after running 42.22 no longer stops the mod because of an extra backup file. Changes made on 42.22 are not carried over.
[/list]

[h3]🔧 修正[/h3]
[list]
[*] [b]設定檔不見後重開伺服器，整個 MOD 停擺[/b]：現在會自動建立預設設定並照常運作，「設定檔同步」分頁用警告色提醒，並寫出可以從變更紀錄還原哪一版。更新後要重啟伺服器。
[*] [b]退回 42.22 開過服再升回 42.23，多出一份舊備份就停擺[/b]：現在照常運作，沿用升級後那份設定；退回期間改的設定不會帶過來。
[/list]
