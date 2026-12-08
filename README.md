---
🌍 Language / Lingua

- [🇮🇹 Leggi in Italiano](#-proxmox-lxc-docker-updater-italiano)
- [🇬🇧 Read in English](#-proxmox-lxc-docker-updater-english)

---

# 🇮🇹 Proxmox LXC Docker Updater (Italiano)

## 🚀 Proxmox LXC Docker Updater (v2.5.2)

[![Bash Script](https://img.shields.io/badge/language-Bash-4EAA25.svg)](https://www.gnu.org/software/bash/)
[![Proxmox](https://img.shields.io/badge/Platform-Proxmox-E57020.svg)](https://www.proxmox.com)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](https://opensource.org/licenses/MIT)

Script avanzato per l'aggiornamento automatizzato di container Docker all'interno di LXC Proxmox. Gestisce l'esecuzione in **background persistente** (protetta da disconnessioni SSH/Tailscale) e la **prioritizzazione degli stack critici** (es. WireGuard, Tailscale, Termix, Nginx Proxy Manager), aggiornati per ultimi. Include il **controllo dello spazio disco** (LXC e host Proxmox), **notifiche Home Assistant che indicano sempre server e LXC** la **modalità `auto`**, che aggiorna senza snapshot le LXC che non li supportano invece di saltarle, e dalla 2.4.0 **notifiche push brevi con il report completo nelle notifiche persistenti di HA**, per non perdere righe per i limiti di lunghezza.

---

## 🌟 Novità Versione 2.5.2

- **Correzione lanciatori**: lo script non usa più `/tmp/script.sh` per rilanciarsi (menu e `BACKGROUND`), così non può eseguire per errore lo script scaricato da un altro lanciatore. Per il menu interattivo lo script deve essere salvato come file.

## 🌟 Novità Versione 2.5.1

- **Pulizia Docker più completa**: dopo ogni LXC aggiornata con successo, oltre alle immagini non usate vengono rimosse anche le reti non usate e la cache di build orfana. Il log indica lo spazio liberato. Volumi e container fermi non vengono mai toccati, perché possono contenere dati. Sostituisce lo script separato `clean-docker-lxc.sh`.

## 🌟 Novità Versione 2.5.0

- **Stack con immagini costruite in locale (`build:`)**: Il pull usa `--ignore-buildable`, quindi non prova più a scaricare immagini che esistono solo in locale (niente più errori `pull access denied`). Questi stack vengono ricostruiti con `docker compose build --pull`, che scarica l'immagine di base aggiornata del `FROM`. Il container viene ricreato solo se l'immagine è davvero cambiata.
- **Build fallita**: Viene saltato solo lo stack interessato, senza rollback; il motivo compare nel log e nella notifica.
- **Compatibilità**: Con versioni di Docker Compose che non supportano `--ignore-buildable`, il pull viene ripetuto automaticamente senza l'opzione.
- **Nuova impostazione**: `BUILD_LOCAL_IMAGES` (default `true`) per attivare o disattivare la ricostruzione.

## 🌟 Novità Versione 2.4.0

- **Notifica push breve**: Sul telefono arriva un riepilogo con i numeri (aggiornati, errori, avvisi spazio), seguito dalle righe più importanti (prima errori e spazio, poi aggiornamenti) finché c'è posto. Se qualche riga non entra, viene indicato quante ne mancano.
- **Report completo in HA**: Il report intero viene salvato nelle notifiche persistenti di Home Assistant (campanella nella barra laterale), che non hanno limiti di lunghezza. Ogni server ha la propria notifica, sostituita a ogni esecuzione.
- **Niente accumulo sul telefono**: Ogni server sostituisce la propria notifica push precedente.
- **Nuove impostazioni**: `HA_PUSH_MAX`, `HA_PERSISTENT`, `HA_CLICK_URL`.

### Correzioni 2.4.1 / 2.4.2

- **Snapshot**: Una LXC viene considerata "senza supporto snapshot" solo con il messaggio specifico di Proxmox (`snapshot feature is not available`). Se lo snapshot fallisce, il log mostra l'errore reale di Proxmox.
- **Pull fallito**: Viene saltato solo lo stack interessato, senza rollback né riavvio della LXC, dato che lo stack non è stato modificato. Il motivo dell'errore compare nel log e nella notifica.

## 🌟 Funzionalità dalla 2.3.0

- **Modalità `auto`**: Snapshot + pulizia (come `clean`). Se lo storage o un mount point della LXC non supporta gli snapshot, la LXC viene aggiornata comunque senza snapshot, invece di essere saltata. In notifica compare `🔵 LXC 105 (nome): snapshot non supportato, aggiornamento eseguito senza snapshot`.
- **Sicurezza mantenuta**: Se lo snapshot fallisce per un altro motivo (es. storage host pieno), la LXC viene comunque saltata.
- **Errore snapshot più chiaro**: Il log riporta il messaggio di errore di Proxmox. Senza `auto`, la notifica suggerisce di usare `auto` o `--no-snap`.

## 🌟 Funzionalità dalla 2.2.0

- **Notifiche HA con server e LXC**: Il titolo della notifica contiene l'hostname del server (es. `LXC Update - pve2`) e il corpo riporta hostname e IP. Ogni voce indica ID e nome della LXC (es. `✅ LXC 104 (media) - immich: immich_server`).
- **Riepilogo LXC senza aggiornamenti**: Invece del generico "Nessun aggiornamento rilevato", la notifica elenca le LXC controllate senza aggiornamenti e quelle spente (non controllate).
- **Controllo spazio nelle LXC**: Verifica di `/` e `/var/lib/docker` (se su disco separato) prima e dopo l'aggiornamento.
  - 🟠 Avviso oltre l'85% di utilizzo.
  - 🔴 Critico oltre il 95% o con meno di 1 GB libero: l'aggiornamento di quella LXC viene saltato.
- **Controllo spazio sull'host**: Verifica degli storage Proxmox (`pvesm status`) e dei metadata dei thin pool LVM.
- **Errori di spazio riconosciuti**: Se un pull o un avvio fallisce con `no space left on device`, la notifica lo segnala esplicitamente. Anche il fallimento della creazione dello snapshot viene notificato.
- **Nuova modalità `disk`**: Solo controllo spazio, senza aggiornamenti. Con `ha` invia una notifica solo se c'è un problema: ideale in cron.
- **JSON più robusto**: Il payload per Home Assistant è generato con `python3`, quindi virgolette e caratteri speciali non lo rompono più.

## 🌟 Funzionalità dalla 2.1.x

- **Esecuzione in Background (`BACKGROUND`)**: Dall'interfaccia interattiva è possibile inviare l'aggiornamento in background tramite `setsid`, permettendo al processo di continuare anche se la VPN o la connessione SSH cadono.
- **Stack Critici per Ultimi**: Rilevamento e ordinamento automatico di LXC e stack critici (es. Tailscale, WireGuard, Termix) eseguiti alla fine, con verifica automatica (`polling`) della ripartenza.
- **Interfaccia Grafica (GUI) Dinamica**: Menu interattivo tramite `whiptail` con calcolo automatico delle dimensioni del terminale.
- **Supporto Nativo Dockge & Deep Tag Resolution**: Gestione prioritaria dei percorsi Dockge e confronto degli ID delle immagini per evitare riavvii superflui.
- **Modalità Clean & Smart Rollback**: Pulizia degli snapshot temporanei e rollback automatico in caso di errori.

---

## 🚀 Modalità di Esecuzione

### 1. Modalità Interattiva (GUI)

Esegui lo script senza parametri:

```bash
bash update-lxc.sh
```

Il menu interattivo permetterà di:

1. Selezionare i container desiderati o le opzioni `BACKGROUND` / `ALL`.
2. Scegliere le flag desiderate (`auto`, `clean`, `nosnap`, `dryrun`, `ha`, `disk`).

### 2. Modalità CLI (Terminale)

| Comando | Descrizione |
| --- | --- |
| `update-lxc.sh all auto ha` | **Consigliato**: aggiorna tutto con snapshot e pulizia, senza snapshot dove non supportato, e invia il report a HA. |
| `update-lxc.sh all` | Aggiorna tutti i LXC rilevati (prima i normali, per ultimi quelli critici). |
| `update-lxc.sh -i 100 clean` | Aggiorna il LXC 100 e pulisce i vecchi snapshot. |
| `update-lxc.sh all ha` | Esegue l'aggiornamento e invia il report a Home Assistant. |
| `update-lxc.sh all --dry-run` | Simula l'operazione senza applicare modifiche. |
| `update-lxc.sh all --no-snap` | Salta la creazione degli snapshot di sicurezza. |
| `update-lxc.sh all disk` | Solo controllo spazio disco, nessun aggiornamento. |
| `update-lxc.sh all disk ha` | Controllo spazio con notifica HA solo in caso di problemi. |

### 3. Controllo spazio periodico (cron)

Su ogni server Proxmox (`crontab -e`):

```bash
0 */6 * * * /root/update-lxc.sh all disk ha
```

---

## ⚙️ Configurazione

Le impostazioni si trovano nella sezione `USER CONFIG` in cima allo script:

| Variabile | Default | Descrizione |
| --- | --- | --- |
| `SCAN_ROOTS` | `/root /opt/stacks` | Cartelle in cui cercare gli stack compose. |
| `DOCKGE_PATHS` | `/root/dockge_install/dockge /opt/dockge` | Percorsi di Dockge, aggiornato per primo. |
| `CRITICAL_STACKS` | `tailscale termix wireguard nginx proxy npmplus` | Nomi (anche parziali) degli stack da aggiornare per ultimi. |
| `BUILD_LOCAL_IMAGES` | `true` | Ricostruisce con `--pull` gli stack con `build:`. |
| `KEEP_LAST_SNAPSHOT` | `true` | Mantiene l'ultimo snapshot automatico. |
| `DISK_WARN_PCT` | `85` | Soglia di avviso spazio nelle LXC (%). |
| `DISK_CRIT_PCT` | `95` | Soglia critica nelle LXC (%): aggiornamento saltato. |
| `DISK_MIN_FREE_MB` | `1024` | Sotto questi MB liberi la LXC è considerata critica. |
| `HOST_STORAGE_WARN_PCT` | `85` | Soglia di avviso per storage host e metadata thin pool (%). |
| `HA_PUSH_MAX` | `350` | Caratteri massimi della notifica push sul telefono. Abbassalo se vedi ancora tagli. |
| `HA_PERSISTENT` | `true` | Salva il report completo nelle notifiche persistenti di HA. |
| `HA_CLICK_URL` | *(vuoto)* | Pagina di HA aperta toccando la notifica (es. `/lovelace/0`). |

---

## 🔑 Integrazione Home Assistant

1. **File Segreti**: Crea `/root/ha_secret.conf`:

   ```bash
   HA_URL="https://tuo-ha.duckdns.org/api/services/notify/mobile_app_tuo_smartphone"
   HA_TOKEN="Bearer TUO_TOKEN_LONG_LIVED"
   ```

2. **Comando Shell**: In `configuration.yaml`:

   ```yaml
   shell_command:
     aggiorna_lxc: 'ssh -o StrictHostKeyChecking=no root@IP_PROXMOX "bash /root/update-lxc.sh {{ lxc_id }} auto ha"'
   ```

### Esempio di notifica

**Sul telefono (push, breve):**

```text
⚠️ LXC Update - pve2

🖥️ pve2: 1 aggiornati | 1 avvisi spazio
🟠 Spazio in esaurimento LXC 104 (media): / al 88% (2.3 GB liberi)
🔴 Storage host 'local-lvm' (lvmthin) al 92% (28.6 GB liberi)
✅ LXC 104 (media) - immich: immich_server
... altre 3 righe. Report completo nelle notifiche di HA.
```

**In Home Assistant (notifica persistente, completa):**

```text
⚠️ LXC Update - pve2

🖥️ Server: pve2 (192.168.1.20)
✅ LXC 104 (media) - immich: immich_server
🔵 LXC 105 (vpn): snapshot non supportato, aggiornamento eseguito senza snapshot
🟡 Nessun aggiornamento: 101 (dns), 102 (tools)
⏸️ Spente (non controllate): 110 (test)
💾 Spazio disco:
🟠 Spazio in esaurimento LXC 104 (media): / al 88% (2.3 GB liberi)
🔴 Storage host 'local-lvm' (lvmthin) al 92% (28.6 GB liberi)
```

> Il token in `HA_TOKEN` deve appartenere a un utente amministratore per creare le notifiche persistenti. L'indirizzo di HA viene ricavato da `HA_URL`; se serve, puoi impostarlo a mano con `HA_BASE_URL="https://tuo-ha.duckdns.org"` in `ha_secret.conf`.

---

## 📋 Note Tecniche e Sicurezza

* **Protezione VPN/SSH**: L'esecuzione in background disaccoppia il processo (`setsid`), ideale per aggiornare container di networking critici (WireGuard/Tailscale) senza rischiare di interrompere il comando a metà.
* **Snapshot e Rollback**: Creazione automatica di snapshot `AUTO_UPDATE_SNAP_...` con rollback per gli stack standard quando l'avvio (`docker compose up -d`) fallisce; un pull o una build fallita saltano solo lo stack. Per gli stack critici lo snapshot viene mantenuto per un eventuale rollback manuale. Con `auto`, le LXC aggiornate senza snapshot non hanno rollback automatico in caso di errore.
* **Spazio disco**: Le LXC con spazio critico non vengono aggiornate, perché il pull fallirebbe comunque. Il controllo viene ripetuto dopo l'aggiornamento, quindi la notifica riflette lo stato finale.
* **Pruning**: Al termine di ogni LXC aggiornato con successo vengono eseguiti `docker image prune -af`, `docker network prune -f` e `docker builder prune -f` (la cache ancora in uso per i rebuild resta). Volumi e container fermi non vengono toccati.
* **Requisiti**: `bash`, `pct`, `pvesm`, `python3` (presenti di default su Proxmox VE) e `whiptail` per la GUI.

---

## 📝 Licenza

Sviluppato con il supporto di **Gemini AI**. Licenza MIT.

---

# 🇬🇧 Proxmox LXC Docker Updater (English)

## 🚀 Proxmox LXC Docker Updater (v2.5.2)

[![Bash Script](https://img.shields.io/badge/language-Bash-4EAA25.svg)](https://www.gnu.org/software/bash/)
[![Proxmox](https://img.shields.io/badge/Platform-Proxmox-E57020.svg)](https://www.proxmox.com)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](https://opensource.org/licenses/MIT)

Advanced script for automated Docker container updates inside Proxmox LXCs. It supports **persistent background execution** (safe against SSH/Tailscale drops) and **critical stack prioritization** (e.g., WireGuard, Tailscale, Termix, Nginx Proxy Manager), which are updated last. It includes **disk space monitoring** (LXCs and Proxmox host), **Home Assistant notifications that always name the server and the LXC** the **`auto` mode**, which updates LXCs that don't support snapshots without one instead of skipping them, and since 2.4.0 **short push notifications with the full report in HA persistent notifications**, so no lines are lost to length limits.

---

## 🌟 Version 2.5.2 Highlights

- **Launcher fix**: the script no longer uses `/tmp/script.sh` to relaunch itself (menu and `BACKGROUND`), so it can't accidentally run a script downloaded by another launcher. The interactive menu requires the script to be saved as a file.

## 🌟 Version 2.5.1 Highlights

- **More complete Docker cleanup**: after each successfully updated LXC, unused networks and dangling build cache are removed in addition to unused images. The log shows the space freed. Volumes and stopped containers are never touched, since they may hold data. Replaces the separate `clean-docker-lxc.sh` script.

## 🌟 Version 2.5.0 Highlights

- **Locally built stacks (`build:`)**: The pull uses `--ignore-buildable`, so it no longer tries to download images that only exist locally (no more `pull access denied` errors). These stacks are rebuilt with `docker compose build --pull`, which fetches the updated base image from `FROM`. The container is recreated only if the image actually changed.
- **Failed build**: Only the affected stack is skipped, with no rollback; the reason appears in the log and in the notification.
- **Compatibility**: With Docker Compose versions that don't support `--ignore-buildable`, the pull is automatically retried without the option.
- **New setting**: `BUILD_LOCAL_IMAGES` (default `true`) to enable or disable rebuilding.

## 🌟 Version 2.4.0 Highlights

- **Short push notification**: Your phone gets a summary with the counts (updated, errors, disk warnings), followed by the most important lines (errors and disk first, then updates) as long as they fit. If some lines don't fit, the notification says how many are missing.
- **Full report in HA**: The whole report is saved in Home Assistant persistent notifications (bell icon in the sidebar), which have no length limit. Each server has its own notification, replaced on every run.
- **No pile-up on the phone**: Each server replaces its own previous push notification.
- **New settings**: `HA_PUSH_MAX`, `HA_PERSISTENT`, `HA_CLICK_URL`.

### Fixes 2.4.1 / 2.4.2

- **Snapshots**: An LXC is treated as "no snapshot support" only on Proxmox's specific message (`snapshot feature is not available`). When a snapshot fails, the log shows Proxmox's real error.
- **Failed pull**: Only the affected stack is skipped, with no rollback or LXC restart, since the stack was not modified. The reason appears in the log and in the notification.

## 🌟 Features from 2.3.0

- **`auto` mode**: Snapshot + cleanup (like `clean`). If the LXC's storage or a mount point doesn't support snapshots, the LXC is still updated without a snapshot instead of being skipped. The notification shows `🔵 LXC 105 (name): snapshot non supportato, aggiornamento eseguito senza snapshot`.
- **Safety kept**: If the snapshot fails for any other reason (e.g., full host storage), the LXC is still skipped.
- **Clearer snapshot errors**: The log shows Proxmox's error message. Without `auto`, the notification suggests using `auto` or `--no-snap`.

## 🌟 Features from 2.2.0

- **HA notifications with server and LXC**: The notification title includes the server hostname (e.g., `LXC Update - pve2`) and the body shows hostname and IP. Every entry names the LXC ID and hostname (e.g., `✅ LXC 104 (media) - immich: immich_server`).
- **Summary of LXCs without updates**: Instead of a generic "No updates found", the notification lists the LXCs checked with no updates and the ones that were stopped (not checked).
- **LXC disk space check**: `/` and `/var/lib/docker` (if on a separate disk) are checked before and after the update.
  - 🟠 Warning above 85% usage.
  - 🔴 Critical above 95% or with less than 1 GB free: the update for that LXC is skipped.
- **Host storage check**: Proxmox storages (`pvesm status`) and LVM thin pool metadata are checked.
- **Disk-full errors detected**: If a pull or start fails with `no space left on device`, the notification says so explicitly. Snapshot creation failures are reported too.
- **New `disk` mode**: Disk check only, no updates. With `ha`, a notification is sent only when there is a problem: ideal for cron.
- **Safer JSON**: The Home Assistant payload is built with `python3`, so quotes and special characters no longer break it.

## 🌟 Features from 2.1.x

- **Background Execution (`BACKGROUND`)**: Send the update to the background from the interactive menu (`setsid`), so it finishes even if your VPN or SSH connection drops.
- **Critical Stacks Last**: Automatic detection and sorting of critical LXCs and stacks (e.g., Tailscale, WireGuard, Termix) to run at the very end, with automatic restart polling.
- **Dynamic Interactive GUI**: Whiptail-powered interface with automatic terminal size calculation.
- **Dockge Native Support & Deep Tag Resolution**: Priority handling of Dockge paths and image ID comparison to prevent redundant restarts.
- **Clean Mode & Smart Rollback**: Temporary snapshot cleanup and automatic rollback on errors.

---

## 🚀 Execution Modes

### 1. Interactive Mode (GUI)

Run the script with no parameters:

```bash
bash update-lxc.sh
```

The interactive menu lets you:

1. Select target LXCs, toggle `BACKGROUND` execution, or choose `ALL`.
2. Pick the desired flags (`auto`, `clean`, `nosnap`, `dryrun`, `ha`, `disk`).

### 2. CLI Mode (Terminal)

| Command | Description |
| --- | --- |
| `update-lxc.sh all auto ha` | **Recommended**: updates everything with snapshots and cleanup, without snapshots where unsupported, and sends the report to HA. |
| `update-lxc.sh all` | Updates all detected LXCs (normal ones first, critical ones last). |
| `update-lxc.sh -i 100 clean` | Updates LXC 100 and cleans up old snapshots. |
| `update-lxc.sh all ha` | Runs updates and sends the report to Home Assistant. |
| `update-lxc.sh all --dry-run` | Simulates the operation without making changes. |
| `update-lxc.sh all --no-snap` | Runs updates without creating safety snapshots. |
| `update-lxc.sh all disk` | Disk space check only, no updates. |
| `update-lxc.sh all disk ha` | Disk check with an HA notification only when there is a problem. |

### 3. Periodic disk check (cron)

On each Proxmox server (`crontab -e`):

```bash
0 */6 * * * /root/update-lxc.sh all disk ha
```

---

## ⚙️ Configuration

Settings live in the `USER CONFIG` section at the top of the script:

| Variable | Default | Description |
| --- | --- | --- |
| `SCAN_ROOTS` | `/root /opt/stacks` | Folders scanned for compose stacks. |
| `DOCKGE_PATHS` | `/root/dockge_install/dockge /opt/dockge` | Dockge paths, updated first. |
| `CRITICAL_STACKS` | `tailscale termix wireguard nginx proxy npmplus` | Stack names (partial match) to update last. |
| `BUILD_LOCAL_IMAGES` | `true` | Rebuilds stacks with `build:` using `--pull`. |
| `KEEP_LAST_SNAPSHOT` | `true` | Keeps the latest automatic snapshot. |
| `DISK_WARN_PCT` | `85` | LXC disk usage warning threshold (%). |
| `DISK_CRIT_PCT` | `95` | LXC critical threshold (%): update skipped. |
| `DISK_MIN_FREE_MB` | `1024` | Below this many free MB the LXC is considered critical. |
| `HOST_STORAGE_WARN_PCT` | `85` | Warning threshold for host storages and thin pool metadata (%). |
| `HA_PUSH_MAX` | `350` | Maximum length of the phone push notification. Lower it if you still see truncation. |
| `HA_PERSISTENT` | `true` | Saves the full report in HA persistent notifications. |
| `HA_CLICK_URL` | *(empty)* | HA page opened when tapping the notification (e.g., `/lovelace/0`). |

---

## 🔑 Home Assistant Integration

1. **Secrets File**: Create `/root/ha_secret.conf`:

   ```bash
   HA_URL="https://your-ha.duckdns.org/api/services/notify/mobile_app_your_phone"
   HA_TOKEN="Bearer YOUR_LONG_LIVED_TOKEN"
   ```

2. **Shell Command**: In `configuration.yaml`:

   ```yaml
   shell_command:
     update_lxc: 'ssh -o StrictHostKeyChecking=no root@PROXMOX_IP "bash /root/update-lxc.sh {{ lxc_id }} auto ha"'
   ```

### Notification example

**On the phone (push, short):**

```text
⚠️ LXC Update - pve2

🖥️ pve2: 1 aggiornati | 1 avvisi spazio
🟠 Spazio in esaurimento LXC 104 (media): / al 88% (2.3 GB liberi)
🔴 Storage host 'local-lvm' (lvmthin) al 92% (28.6 GB liberi)
✅ LXC 104 (media) - immich: immich_server
... altre 3 righe. Report completo nelle notifiche di HA.
```

**In Home Assistant (persistent notification, full):**

```text
⚠️ LXC Update - pve2

🖥️ Server: pve2 (192.168.1.20)
✅ LXC 104 (media) - immich: immich_server
🔵 LXC 105 (vpn): snapshot non supportato, aggiornamento eseguito senza snapshot
🟡 Nessun aggiornamento: 101 (dns), 102 (tools)
⏸️ Spente (non controllate): 110 (test)
💾 Spazio disco:
🟠 Spazio in esaurimento LXC 104 (media): / al 88% (2.3 GB liberi)
🔴 Storage host 'local-lvm' (lvmthin) al 92% (28.6 GB liberi)
```

*(Notification texts are in Italian.)*

> The token in `HA_TOKEN` must belong to an administrator user to create persistent notifications. The HA address is derived from `HA_URL`; if needed, set it manually with `HA_BASE_URL="https://your-ha.duckdns.org"` in `ha_secret.conf`.

---

## 📋 Technical Notes & Safety

* **VPN/SSH Drop Protection**: Background mode detaches the process (`setsid`), making it ideal for updating critical networking containers (WireGuard/Tailscale) without risking termination midway.
* **Snapshots & Rollbacks**: Automatic `AUTO_UPDATE_SNAP_...` snapshots with rollback for standard stacks when startup (`docker compose up -d`) fails; a failed pull or build only skips the stack. For critical stacks the snapshot is kept for a possible manual rollback. With `auto`, LXCs updated without a snapshot have no automatic rollback on errors.
* **Disk space**: LXCs with critical disk space are not updated, since the pull would fail anyway. The check runs again after the update, so the notification reflects the final state.
* **Pruning**: After each successfully updated LXC, `docker image prune -af`, `docker network prune -f` and `docker builder prune -f` are run (cache still used for rebuilds is kept). Volumes and stopped containers are not touched.
* **Requirements**: `bash`, `pct`, `pvesm`, `python3` (all included in Proxmox VE) and `whiptail` for the GUI.

---

## 📝 License

Developed with **Gemini AI** support. MIT License.
