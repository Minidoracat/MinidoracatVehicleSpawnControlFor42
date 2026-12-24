[h1]Minidoracat Vehicle Spawn Control for B42 42.23.0-0.6.3[/h1]
[i]2026-12-25[/i]

[b]English summary[/b]
[list]
[*] On multiplayer servers, outdoor parking lots no longer stop refilling after being empty for too long. Any lot someone has visited refills once it has been empty for your set time.
[*] Lots that older versions already forgot need one more visit, then the full waiting time again.
[*] Staying in one area longer than the set time no longer refills nearby lots twice. Each visit refills once.
[*] Single-player was not affected by the first problem.
[*] Restart the server after updating. No settings to change.
[/list]

[h3]🔧 修正[/h3]
[list]
[*] [b]多人伺服器的戶外停車場，空太久反而不再補車[/b]：現在只要有人去過，空滿設定的時間就會補，空多久都一樣。更新後要重啟伺服器。
[list]
[*] 0.4.0 到 0.6.2 開了補車的多人伺服器受影響；單人，和室內有人看過的停車區，原本就正常。
[*] 舊版會忘掉空超過「設定的時間再多 1 天」的地方。更新前已經被忘掉的停車場，要有人再去一次，之後空滿設定的時間才會補。
[/list]
[*] [b]在同一個地方待得比設定的時間還久，附近停車場可能補第二次車[/b]：現在同一次造訪只補一次。剛生成過車的地方，離開一下馬上回來也不會多補。
[/list]
