<!-- 指南網址：https://steamcommunity.com/sharedfiles/filedetails/?id=3817839906 -->
<!-- Steam guide source (English): the full reference for this mod; the Workshop description only summarizes. Format and sync: pz-family-docs/release.md「完整說明：Steam 指南」 -->
<!-- 標題：📖 Vehicle Spawn Control Mod Guide: Panel & Config File -->
<!-- 摘要：Illustrated guide to the Minidoracat Vehicle Spawn Control mod: using the in-game panel to set each zone's spawn amount and vehicle mix, the 3D preview and paint jobs, spawning a vehicle next to you, batch edits, history and restore, parking lot refill, plus permissions, the config file format, known limitations and FAQ. -->
=== 🚀 Quick start
[b]繁體中文版：[/b][url=https://steamcommunity.com/sharedfiles/filedetails/?id=3817839865]車輛生成控制 MOD 完整說明[/url]

The mod on Steam Workshop:
https://steamcommunity.com/sharedfiles/filedetails/?id=3812410742

Vehicle Spawn Control lets server admins (or singleplayer players) decide how many vehicles spawn in each zone and which ones, whenever the world generates new vehicles. You can use the in-game panel or edit the config file directly.
{{img:spiffo-lot.gif}}
[i]Raise the spawn chance per slot and leave only this van on the list, and you get a parking lot like this[/i]
[list]
[*] [b]Required[/b]: also subscribe to [url=https://steamcommunity.com/sharedfiles/filedetails/?id=3789836701]Minidoracat UI Library[/url].
[*] [b]Multiplayer[/b]: the server must enable this mod.
[/list]
[olist]
[*] [b]Open the panel[/b]:
[list]
[*] Multiplayer: an admin with the Sandbox Options permission opens the vanilla Admin Panel and clicks the last button, "Vehicle Spawn Control".
[*] Singleplayer: right-click the ground and choose "Vehicle Spawn Control".
[/list]
[*] [b]Make changes[/b]: on the Vehicles or Zones tab.
[*] [b]Apply[/b]: press "Review and apply (N)" at the bottom, check the list (you can undo single items) and press "Apply N changes". Areas generated from then on follow the new settings; vehicles already in the world stay as they are.
[/olist]
[list]
[*] [b]Edit the file directly[/b]: save config.json (see "Config file location & sync"). The game checks it once a minute while running. If the server pauses when empty, checks resume when someone joins.
[/list]
=== 🧰 Automatic vehicle list
[list]
[*] [b]No manual setup[/b]: at startup the mod reads every vehicle and each zone's vehicle distribution, so vanilla vehicles and vehicles added by mods all show up.
[*] [b]Source mod[/b]: comes from the game's own record of which mod loaded each vehicle, not from the name prefix.
[*] [b]Overridden vanilla vehicles[/b]: still count as vanilla and list the mod that overrides them.
[*] [b]Variant groups[/b]: variants with the same name (burnt or wrecked versions of one model, for example) are grouped so you can adjust them together.
[*] [b]New[/b]: vehicles that first appear after this mod was installed are marked "New", and you can keep them from spawning until you approve them (see newVehicles under "config.json fields").
[*] [b]Broken spawn entries[/b]: when a vehicle mod's spawn list names a vehicle that does not exist (a typo, or a mod that is not installed), the server drops the entry at startup and notes it in the server log, so it can't leave the rest of a parking lot empty.
[*] [b]Zones with capital letters[/b]: the server adds a lowercase name at startup so the game finds them, for example vanilla luxuryDealership and middleClass. The vanilla map does not use these two zones; only custom maps that do will start spawning vehicles there.
[/list]
=== 🧰 Spawn amount & vehicle mix
{{img:zone-mix-en.gif}}
[i]Pick a zone, set its spawn chance, click a source to select its vehicles, and compare current and draft shares[/i]
[h3]Spawn amount[/h3]
[list]
[*] [b]Spawn chance per slot[/b]: set on the Zones tab; it decides how many of the zone's parking slots get a vehicle. Vehicles can still appear at 0; to stop them all, see "Disabling a whole zone" below.
[*] [b]Traffic jams[/b]: the game sets the spawn chance at each spot. The slider is disabled for all four traffic jam directions. Editing spawnRate in the config file won't change traffic density either. Vehicle weights still work.
[*] [b]Other odds and condition[/b]: you can also change the odds of normal, burnt and special vehicles and the vehicle condition; the key and part damage odds are under "More settings".
[*] [b]Sandbox "Vehicle Spawn Rate"[/b]: affects ordinary parking spots, not traffic jam density. The panel shows the current sandbox value.
[/list]
[h3]Vehicle mix[/h3]
[list]
[*] [b]Pack multiplier[/b]: on the Vehicles tab, pick a source (vanilla or a mod) to make all of its vehicles more or less common in every zone at once; 0 disables the whole pack.
[*] [b]Per-vehicle multiplier and disable[/b]: pick a vehicle to set its all-zones multiplier, or disable it everywhere.
[*] [b]Zone weights[/b]: on the Zones tab, change each vehicle's weight in a zone, or use "Add vehicle..." to search for any vehicle and add it to a zone that never had it; weight 0 removes it from that zone.
[*] [b]Disabling a whole zone[/b]: removing or disabling every vehicle stops spawns by default. If you set custom odds for special or burnt vehicles, the game can still pick those instead. Set both to 0% to stop those spawns too. Setting only "Spawn chance per slot" to 0 isn't enough: the way vanilla checks it, an ordinary slot still has about a 1% chance of a vehicle.
[*] [b]No special cars available[/b]: when all special zones are empty, the chance of a special car is locked at 0%. Your previous setting takes effect again as soon as a special zone has a vehicle to pick.
[*] [b]Spawn paint[/b]: which paint job a vehicle uses when it spawns in a zone is set with skins in config.json (see "config.json fields"); the panel can't change it.
[/list]
[h3]Resetting one zone[/h3]
[list]
[*] [b]How[/b]: on the Zones tab, pick the zone, press "Reset this zone…" at the top right and confirm. It only takes effect after you apply it with "Review and apply (N)" at the bottom.
[*] [b]What it clears[/b]: every change made to this zone, including all its odds, vehicle condition, vehicle weights and any paint jobs set for it in config.json. Vehicles added to the zone are taken out, and original ones that were removed come back.
[*] [b]What it leaves alone[/b]: other zones, plus the pack multipliers, per-vehicle multipliers and vehicles disabled in every zone on the Vehicles tab, which still affect this zone. If the button can't be pressed, this zone has no changes of its own.
[*] [b]Only a few vehicles[/b]: select them in the zone's vehicle table and press "Reset selected"; this only resets their weights in this zone.
[*] [b]All settings back to an earlier revision[/b]: see "History & restore".
[/list]
[h3]How weights work[/h3]
[list]
[*] [b]Effective weight[/b] = zone weight × vehicle multiplier × source multiplier.
[*] [b]Relative odds[/b]: a zone weight of 20 with two multipliers of 0.5 gives an effective weight of 5. If the only other eligible model has a weight of 15, the first model gets 5 ÷ (5 + 15) = 25% of the picks. This is not a 25% chance of a vehicle occupying each spot.
[*] [b]Current and draft[/b]: compare the active share with your proposed share (for example "17.8% -> 9.4%"). The Vehicles tab can show both values even when they match. Hover for the vanilla share.
[/list]
=== 🧰 3D preview & paint swatches
{{img:vehicle-3d-preview.gif}}
[i]Preview vanilla and modded vehicles, switch paint jobs and turn them around[/i]
[h3]Controls[/h3]
Left-drag to rotate, right-drag to pan, scroll to zoom, double-click to reset; there are also front, side and top buttons.
[h3]Paint swatches[/h3]
{{img:02-paint-swatches-en.jpg}}
[list]
[*] [b]Switch paint jobs[/b]: for vehicles with several paint jobs, click a swatch under the preview; this works for vanilla and modded vehicles alike. It only applies to the preview and "Spawn near me", not to the paint jobs zones spawn.
[*] [b]Fixed color[/b]: a limit of the game's built-in engine: the 3D preview uses a fixed color. Spawned vehicles are not affected and still get random colors.
[/list]
[h3]Extra and optional parts[/h3]
[list]
[*] [b]Extra part models[/b]: extra part models of modded vehicles (the school, military and prison bus roofs of the '87 Ford B700, the light bar of the KI5 '85 Chevrolet Step-Van SWAT, for example) are drawn too.
[*] [b]Optional parts[/b]: the preview shows every optional part (armor, roof racks, spare tires and so on); spawned vehicles are equipped by the vehicle mod's own rules.
[/list]
[h3]64 per game session[/h3]
[list]
[*] [b]Limit[/b]: each game session the panel can preview 64 "vehicle + paint" combinations.
[*] [b]Uses one[/b]: the first time you view a non-default paint job of a vehicle, or the first time you view a modded vehicle whose extra parts need drawing.
[*] [b]Free[/b]: switching back to a combination you already viewed, or browsing vehicles at their default paint (and vanilla vehicles without extra parts).
[*] [b]When used up[/b]: new paint jobs show as a flat texture in the preview area and some parts may be missing; the panel says so.
[*] [b]Reset[/b]: return to the main menu or reconnect.
[/list]
[h3]Vehicles without a 3D preview[/h3]
Some mods give vehicles wheel parts without a model (the first release of Immersive Snow 0.5.2, for example; its author fixed it in Patch 1). Those vehicles show no 3D preview, with a note underneath; the rest of the panel and spawned vehicles are not affected.
=== 🧰 Spawn near me
[list]
[*] [b]Where[/b]: with exactly one vehicle selected on the Vehicles tab, "Spawn near me" sits to the right of the 3D preview.
[*] [b]What spawns[/b]: the previewed model with the paint swatch you picked; the color is random as usual. Vanilla spawning swaps some models, such as the mural vans and police cars, for a local version; this button does not, so you get exactly the model you picked.
[*] [b]Condition[/b]: the same as the vanilla admin /addvehicle: every part installed and fully repaired, a full gas tank and battery, the key in the ignition and the driver's door unlocked.
[*] [b]Where it goes[/b]: the mod searches outward from you ring by ring, up to 12 tiles away, and uses the first open outdoor spot that fits the whole vehicle. It never goes indoors, across walls, fences, doors, windows, garage doors or stairs, onto another vehicle or right next to you; clicking several times does not stack new vehicles on the one just placed.
[*] [b]When it cannot place one[/b]: the bottom of the panel says why: no open spot nearby (try again somewhere more open), you are not on the ground floor (upstairs and basements do not work), the area around you just loaded (on a multiplayer server, right after you teleport or arrive, wait a few seconds for the existing vehicles to load and click again), or you lack the permission.
[*] [b]Permission[/b]: singleplayer can always use it; in multiplayer you need the panel permission plus the vanilla ManipulateVehicle permission (see Permissions).
[*] [b]Log[/b]: every spawn is written to the server log (who, which vehicle, the result); it does not appear on the History tab and does not change the config file.
[/list]
=== 🧰 Batch edits
{{img:batch-edit-en.gif}}
[i]Search for police cars, select them all and change the multiplier together; check the list before applying, and find it in the history afterwards[/i]
[h3]Vehicle list[/h3]
[list]
[*] [b]Multi-select[/b]: Ctrl adds, Shift selects a range, the checkbox selects all.
[*] [b]Selected vehicles[/b]: with two or more selected, the middle lists them; remove single ones, or press "Clear selection".
[*] [b]Batch actions[/b]: the right side turns into batch actions:
[list]
[*] Set a multiplier (one click for x0.5, x1 or x2)
[*] Add to or remove from zones
[*] Disable or enable in every zone
[/list]
[/list]
[h3]Zones tab vehicle table[/h3]
[list]
[*] [b]Multi-select[/b]: click, Ctrl/Shift multi-select and select-all work here too.
[*] [b]Edit together[/b]: halve, double, set weights, remove from the zone or restore.
[*] [b]Select by source[/b]: click a source in the composition bar to select all of its vehicles in that zone.
[/list]
=== 🧰 History & restore
{{img:06-change-history-en.jpg}}
[list]
[*] [b]What's recorded[/b]: the latest 50 revisions, each with its time, source (panel, config file, startup or restore), the number of changes and details of the first 40.
[*] [b]Who made it[/b]: applying or restoring from the panel records the player's name; editing the file directly doesn't.
[*] [b]Restarts[/b]: a restart with unchanged settings does not add an entry, though one may be added if the current revision's backup is missing or damaged.
[*] [b]Restore[/b]: you can restore a revision if it's among the last 10 and has a backup. A revision whose backup is missing or damaged is marked "No restore point"; spawning and refilling are not affected. Apply or discard pending changes first. Edits made after you send an apply or restore request stay in the pending list.
[*] [b]If saving fails[/b]: your draft stays open and the previous settings remain in effect. Check server write permissions and free space before retrying. If the first attempt to create the default file was interrupted, you can save from the panel before restarting.
[*] [b]If the server cannot confirm recovery[/b]: the panel warns you immediately. The server also tries to record a warning in status.json. The file config.json may be incomplete or contain changes the server rejected. Before restarting, compare it with the last settings you successfully applied. Restore that version from backups if needed.
[*] [b]Concurrent file edits[/b]: before applying or restoring, the server checks for changes saved outside the game. If the revision changed, review the differences before overwriting or select the revision to restore again.
[*] [b]No reply in multiplayer[/b]: reload and check the change history before retrying. If the panel says the settings are too large to send, ask the host to edit config.json on the server.
[*] [b]Offline edits[/b]: edits made to the config file while the server was offline are listed at the next startup.
[/list]
=== 🧰 Parking lot refill (off by default)
{{img:restock.gif}}
[i]The same lot after every car was driven away, and after nobody came near for a long time and it refilled. The spawn chance per parking spot is raised here; you normally won't get this many.[/i]
Vanilla only spawns vehicles the first time an area generates; after that, an emptied spot stays empty. With refill on, parking lots, driveways and other vehicle spots that players have visited but nobody has been near for a long time slowly get back the vanilla average number of vehicles.
{{img:07-parking-refill-en.jpg}}
[list]
[*] [b]Turning it on[/b]: on panel page 3 "Refill", turn on the switch and confirm with "Review and apply" at the bottom, or add respawn to config.json (see "config.json fields"). No server restart needed.
[*] [b]How long nobody must be there[/b]: 168 hours (7 days) by default, in real time, whatever the day length is; time with the server or game closed, or paused while empty, also counts. Nothing happens the moment the time is up: a lot is checked the next time someone comes near and the area loads again, and only once per visit.
[*] [b]How many vehicles[/b]: each block (64×64 tiles) is filled up to the "vanilla average", counting the cars already there, so not every spot gets a car. The vanilla average isn't a fixed number: it uses the vanilla formula with the zone's current spawn chance per slot and the sandbox Vehicle Spawn Rate. For example, at the default sandbox Vehicle Spawn Rate a regular parking spot has a car about 17% of the time, so 10 spots get 1 or 2 cars. "Refill up to this share" can be set from 10% to 100% of the vanilla average.
[*] [b]Which spots[/b]: every place where the game parks vehicles in stalls, such as parking lots, house driveways, police and fire stations, farms, junkyards and company lots, each drawing from that zone's spawn list. Traffic jams and crash scenes on roads are not stall spawns and are never refilled.
[*] [b]Only places someone has visited[/b]: spots nobody ever saw still have their original cars, so they are skipped. "Visited" means the game's own record for that area, or a player coming near after refill was turned on.
[*] [b]Where it never refills[/b]: anywhere players can see (within about 88 tiles of any player in multiplayer, 40 in singleplayer), around safehouses (10 tiles by default, plus half the car's length), where players have built something, and spots blocked by a vehicle, item, corpse, wall, tree or water.
[*] [b]What gets added[/b]: vehicle types are drawn from that zone's spawn list (burnt and special vehicles included); condition, rust, fuel and alarms follow vanilla odds.
[*] [b]It only adds vehicles[/b]: no vehicle already in the world is deleted, moved or repaired; vehicles managed by ownership or vehicle-claim mods are untouched, and the new cars are ordinary unowned vehicles to them.
[*] [b]Right after turning it on[/b]: recording starts at that moment; places without enough record yet use the game's own "last seen" game time, converted with the day length, so lots long left alone can be refilled on day one. On a multiplayer server the game only records that time when a player sees inside a building, so an outdoor lot whose nearby buildings nobody looked into has no record: it is refilled only after someone visits it once with refill on and then nobody comes near for the threshold. Turning refill off clears the record, and turning it back on starts over.
[*] [b]Player footprints stay on the server[/b]: the record lives in a folder on the server and players cannot request it; the panel only shows totals (vehicles added since the server started, where the latest refills were, why spots were skipped last time).
[*] [b]Checking that it works[/b]: the panel's totals are also in the respawn section of status.json, updated every 10 minutes; the server log prints one line per refilled block, "respawn: +count at x,y zone (block target T, had H)", plus a total every 10 minutes when anything was added or skipped.
[*] [b]Server load[/b]: blocks are checked only when players load a place with vehicle spots, at most one block per tick; player positions are read once a second and the record is saved every 5 minutes, plus once within 10 seconds after a place with vehicle spots came due for a refill (even if nothing was added) or was newly generated. It only covers places with vehicle spots, so it does not keep growing over time.
[/list]
=== ⚙️ Permissions
[list]
[*] [b]Multiplayer[/b]: uses the vanilla role permission "Sandbox Options" (moderators and admins have it by default, GMs do not).
[*] [b]Other roles[/b]: admins can grant it to any role in the role settings.
[*] [b]Spawn near me[/b]: also needs the vanilla ManipulateVehicle permission (the one /addvehicle uses; moderators and admins have it by default).
[*] [b]Singleplayer[/b]: no permission check.
[/list]
=== ⚙️ Config file location & sync
Hover over the folder in the Config file tab to see the full path. Use the dedicated server's folder, the co-op host's folder, or your own folder in singleplayer. Paths below start inside Zomboid (%USERPROFILE%/Zomboid on Windows), or the directory specified by -cachedir.
[list]
[*] [b]42.22.2[/b]: Lua/MinidoracatVehicleSpawnControl/
[*] [b]42.23 and later[/b]: mod_storage/minidoracatvehiclespawncontrolfor42/MinidoracatVehicleSpawnControl/
[/list]
[h3]Upgrading from 42.22[/h3]
[olist]
[*] Stop the game or server and any automated edits. Back up the world and both mod folders if present, including backup slots and all worlds' refill records.
[*] Files already in the new folder are used first; only missing ones are checked, copied from the old folder and verified (an older version of this mod run on 42.23 leaves some files there). Originals remain intact. Refill records migrate per world. To move a dedicated server's files offline, copy only this mod's entire folder to a new destination, verify each file, then archive the old folder outside both locations.
[*] If a record is damaged or the copy was interrupted, loading pauses for the affected data and the panel names the file and the reason; stop and check the host log. Compare revisions, history, backup slots and refill records. Use one complete set; never merge or write both copies. If you changed settings with an older version on 42.23, then rolled back to 42.22 and changed them again, move this mod's entire folder out of the new location before upgrading so the old data is migrated as a whole; otherwise the rollback edits stay hidden.
[*] Edit only config.json in the new location and update any automation. Check that status.json is fresh, ok is true, there is no unreadable entry and the revision is correct. Restarting without changes should not add a revision.
[*] To roll back, stop and back up newer changes. Confirm the revision to keep. Move this mod’s entire 42.23 folder outside both locations before restoring matching game, mod, world and 42.22 data backups. Otherwise the next upgrade may ignore edits made after rollback.
[*] Without a complete backup, restart at revision 1 only if you accept losing history, restore slots and first-seen dates. Stop, archive both originals and put only a verified config.json in the empty active folder. Check and preserve each matching world’s respawn/ separately.
[/olist]
[h3]Files in the folder[/h3]
[table]
[tr][th]File[/th][th]What it is[/th][/tr]
[tr][td]config.json[/td][td]The settings you edit; it only records what differs from the original[/td][/tr]
[tr][td]catalog.json (read-only)[/td][td]Every vehicle, its source mod, the zones it appears in and its actual share. Copy vehicle and zone names from here[/td][/tr]
[tr][td]status.json (read-only)[/td][td]Whether the last check succeeded, plus errors, warnings, newly detected vehicles and refill totals[/td][/tr]
[tr][td]history.json, backups/[/td][td]The change history and backups of the last 10 applied configs[/td][/tr]
[tr][td]respawn/<world name>/[/td][td]The refill record of where players have been (only which blocks were visited and when); do not edit it[/td][/tr]
[tr][td]state.json[/td][td]Internal state; do not edit it[/td][/tr]
[tr][td]storage.txt[/td][td]Marks a finished migration, one in the main folder and one in each world's refill folder. Once present, nothing more is taken from the old location. Keep it with the data and never create it yourself[/td][/tr]
[tr][td]rebuilding.txt[/td][td]Progress marker used while a missing config.json is being recreated; do not edit it[/td][/tr]
[/table]
[h3]Config file sync[/h3]
[list]
[*] [b]How often[/b]: config.json is checked once a minute and only re-read when its content changed; a valid file is applied and status.json is updated.
[*] [b]PauseEmpty[/b]: if this server option is on (the default), nothing is checked while no player is online; it waits until someone joins.
[*] [b]Invalid files[/b]: while running, the server rejects the entire edit and keeps the active settings. If the file is invalid at startup, it is left untouched. The game uses the original distribution from vanilla and installed mods, not your last backup. The panel shows where the error is; once the file is fixed, it is applied within about a minute.
[*] [b]Deleting the file[/b]: deleting config.json while the server is stopped resets everything to defaults. The next start creates a new default file, and the Config file tab shows a warning; if a usable backup exists, it names the revision you can restore from History. The warning goes away once you change or restore the settings. If refilling was on, it pauses and its records are kept until you restore or change the settings, so restore first if you want them back. Exception: if the move from 42.22 has not finished, a config.json in the old location is taken over as usual, and if only the history or backups are left there, the mod stops for you to check the files. Neither creates a default file. The mod also stops if only one usable backup is left and a new default file would overwrite it: copy the backup named in the panel to config.json. If your vehicle mods have changed, you may also need to fix the errors the panel then lists.
[*] [b]Avoid simultaneous saves[/b]: the panel checks the file before applying or restoring but does not lock external editors. Wait for the other person to finish before saving.
[*] [b]Editing at the same time[/b]: if someone changes the settings while you are editing in the panel (in the file or from another admin's panel), the review marks your view as out of date and the "Current" column switches to the server's new values; only "Overwrite and apply" replaces their changes, and discarding reloads their settings.
[/list]
=== ⚙️ config.json fields
[code]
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
      "skins": { "Base.CarNormal": 0 }
    }
  },
  "respawn": { "enabled": true, "unseenHours": 168, "density": 100, "safehouseMargin": 10 }
}
[/code]
[table]
[tr][th]Field[/th][th]What to write[/th][/tr]
[tr][td]newVehicles[/td][td]"keep" uses each mod's own mix; "disable" keeps newly detected vehicles from spawning until you set "enabled": true for them under vehicles[/td][/tr]
[tr][td]sources[/td][td]Source mod ID to multiplier; vanilla is pz-vanilla[/td][/tr]
[tr][td]vehicles[/td][td]Full vehicle name (Module.Script) to "enabled" (true/false) and "multiplier" (0 or more)[/td][/tr]
[tr][td]zones[/td][td]Zone name to zone settings, weights and skins[/td][/tr]
[tr][td]weights[/td][td]0 or more; 0 removes the vehicle from that zone, and you can add vehicles the zone never had[/td][/tr]
[tr][td]skins[/td][td]Paint job number, starting at 0: 0 is the first one, -1 is random. The vehicle's skins count is in catalog.json; use a number below it[/td][/tr]
[tr][td]respawn[/td][td]Parking lot refill: enabled (default false), unseenHours real hours nobody was near before refilling (default 168, 1–8760), density refill up to this % of the vanilla average (default 100, 10–100), safehouseMargin no refill within this many tiles of a safehouse (default 10, whole numbers 0–50); missing fields use the defaults[/td][/tr]
[/table]
[h3]Zone settings[/h3]
[table]
[tr][th]Setting[/th][th]Range[/th][/tr]
[tr][td]spawnRate, chanceToSpawnNormal, chanceToSpawnBurnt, chanceToSpawnSpecial, chanceToPartDamage, chanceToSpawnKey[/td][td]0-100[/td][/tr]
[tr][td]baseVehicleQuality[/td][td]0-2[/td][/tr]
[/table]
[h3]Notes[/h3]
[list]
[*] [b]Zone names[/b]: must match catalog.json exactly, including upper and lower case. Zones with capital letters also get a lowercase alias at startup (for example luxurydealership); write the original name.
[*] [b]spawnRate at 0[/b]: ordinary slots still have about a 1% chance of a vehicle; to stop a whole zone, see "Disabling a whole zone" under "Spawn amount & vehicle mix".
[*] [b]business aliases[/b]: business2 to business12 are aliases of business, so write business.
[*] [b]Removed vehicles or zones[/b]: only produce a warning and do not block the rest of the file.
[*] [b]Nothing lingers[/b]: every apply is recalculated from the original distribution captured at startup, so old settings never linger.
[/list]
=== ⚠️ Known limitations
[list]
[*] [b]New areas only[/b]: only areas generated for the first time from now on are affected; areas that already generated keep their vehicles.
[*] [b]Random events[/b]: some random events spawn a fixed vehicle type (certain crash scenes, for example) without using the zone distribution, so this mod cannot change them.
[*] [b]3D preview[/b]: fixed color, up to 64 combinations per game session, and every optional part shown; see "3D preview & paint swatches". Spawned vehicles are not affected.
[*] [b]Shared config[/b]: the config file lives in the user folder, so every singleplayer save and self-hosted server using that folder shares one config.
[*] [b]Refill keys[/b]: refilled vehicles come with a key at the game's default 70%, regardless of the zone's key chance.
[*] [b]Refill parking zones[/b]: parking zones drawn as polylines are not refilled; refilled cars sit slightly off-center and at a small angle compared with vanilla spawns.
[/list]
=== ❓ FAQ
[h3]I changed the settings but the cars on the road are the same?[/h3]
[list]
[*] Settings only affect areas generated from now on; check a place you have not visited yet.
[/list]
[h3]Refill is on, but the parking lot is still empty?[/h3]
[list]
[*] It has not been empty long enough yet (7 days of real time by default), or it was already refilled on this visit. Being empty for much longer than that is fine; it still refills.
[*] On a multiplayer server, an outdoor lot whose nearby buildings nobody looked into must be visited once after refill is turned on, then stay empty for the threshold. Version 0.6.2 and earlier forgot lots that stayed empty for more than one day past the threshold; after updating, forgotten lots also need one new visit.
[*] Refill brings back the vanilla average, not a car in every spot; cars already there count.
[*] Cars are only added where no player can see; the area around you is already loaded when you walk up, so leave for a while and come back.
[*] The panel's "Refill" page lists why spots were skipped last time (player too close, spot blocked, near a safehouse).
[/list]
[h3]I raised a weight but the total number of cars did not go up?[/h3]
[list]
[*] Weights are relative within a zone.
[*] For more cars in ordinary parking spots, raise "Spawn chance per slot" or the sandbox Vehicle Spawn Rate. The game sets traffic jam density.
[/list]
[h3]How do I switch paint jobs in the 3D preview, and why is the color always the same?[/h3]
[list]
[*] Click a swatch under the preview to switch paint jobs; each game session can preview up to 64 combinations, see "3D preview & paint swatches".
[*] The fixed color is a limit of the game's built-in engine; spawned vehicles still get random colors.
[/list]
[h3]What are MVSCPreview.PreviewBurnt01 to 64 under the "burnt" filter of the admin vehicle spawn list?[/h3]
[list]
[*] [b]What they are[/b]: this mod's preview-only vehicle types. They are never saved and are not in any spawn zone.
[*] [b]They never stay in the world[/b]: if you spawn one from the list, the server immediately swaps it for another wheel-less vehicle type (usually a burnt wreck). If the game picks one to replace a leftover vehicle after a vehicle mod is removed, it is swapped for a regular vehicle type right away too.
[/list]
[h3]How do I make one mod's vehicles rarer?[/h3]
[list]
[*] On the Vehicles tab, pick that mod and lower its pack multiplier.
[/list]
[h3]My config edit did not apply?[/h3]
[list]
[*] Check the bottom of the panel or the Config file tab: they name the file and what is wrong. Without the game open, read status.json. The panel will not overwrite invalid external edits. Correct config.json and wait for a successful check before applying or restoring settings.
[*] With PauseEmpty on, the file is only checked once someone joins (see "Config file location & sync").
[/list]
[h3]I just installed a vehicle mod and do not want it to appear yet?[/h3]
[list]
[*] Set newVehicles to "disable", then enable vehicles one by one once you are happy.
[/list]
[h3]Does it work with other mods that change the vehicle distribution?[/h3]
[list]
[*] Changes made before startup are picked up normally.
[*] Changes another mod makes after startup may be overwritten the next time this mod applies its settings.
[*] Some vehicle packs define special zones without putting any vehicle in them (for example PZK VLC's highway maintenance, power and phone company zones). Ordinary parking lots do not pick these empty zones, so the rest of the lot is not left empty.
[/list]
[h3]What happens if I remove this mod?[/h3]
[list]
[*] The distribution goes back to vanilla and each mod's own settings.
[*] Vehicles that already spawned stay in the world.
[*] The config folder stays on disk but is no longer used, and it doesn't affect saves.
[/list]
=== 💬 Feedback
[list]
[*] [b]Where to report[/b]:
[list]
[*] [url=https://github.com/Minidoracat/MinidoracatVehicleSpawnControlFor42/issues]GitHub Issues[/url]
[*] [url=https://discord.gg/Gur2V67]Discord[/url]
[/list]
[*] [b]Please attach[/b]:
[list]
[*] status.json
[*] The lines starting with [MinidoracatVehicleSpawnControlFor42] from the server log (server-console.txt; console.txt in singleplayer)
[/list]
[/list]
