#!/bin/bash

# ======================================================================
# SCRIPT: update-lxc.sh
# VERSIONE: 2.5.2 (stack critici per ultimi + controllo spazio disco +
#                  notifiche HA con server e nome/ID LXC +
#                  modalità auto: senza snapshot se non supportato +
#                  notifica push breve + report completo persistente in HA +
#                  rebuild automatico degli stack con build:)
# ======================================================================

# Rileva le dimensioni del terminale
TERM_WIDTH=$(tput cols 2>/dev/null || echo 80)
TERM_HEIGHT=$(tput lines 2>/dev/null || echo 24)

# Calcola una larghezza sicura (80% dello schermo, max 70, min 40)
IFACE_WIDTH=$(( TERM_WIDTH * 80 / 100 ))
if [ $IFACE_WIDTH -gt 70 ]; then IFACE_WIDTH=70; fi
if [ $IFACE_WIDTH -lt 40 ]; then IFACE_WIDTH=40; fi

# Calcola un'altezza safe (80% dello schermo)
IFACE_HEIGHT=$(( TERM_HEIGHT * 80 / 100 ))
if [ $IFACE_HEIGHT -lt 15 ]; then IFACE_HEIGHT=15; fi

# Altezza della lista interna (altezza finestra - 10 righe di bordi/testo)
LIST_HEIGHT=$(( IFACE_HEIGHT - 10 ))

echo $$ > /var/run/update-lxc.pid
trap "echo -ne '\033[0m'; rm -f /var/run/update-lxc.pid" EXIT

# --- USER CONFIG ---
SCAN_ROOTS="/root /opt/stacks"
DOCKGE_PATHS="/root/dockge_install/dockge /opt/dockge"
KEEP_LAST_SNAPSHOT=true
LOG_FILE="/root/script.tmp"
CRITICAL_STACKS="tailscale termix wireguard nginx proxy npmplus"   # nomi (anche parziali) degli stack da aggiornare per ultimi
CRITICAL_WAIT_TRIES=9                # tentativi di verifica ripartenza (10s ciascuno)
BUILD_LOCAL_IMAGES=true              # stack con "build:" -> ricostruiti con --pull (immagine base aggiornata)

# Spazio disco
DISK_WARN_PCT=85                     # LXC: sopra questa % -> avviso
DISK_CRIT_PCT=95                     # LXC: sopra questa % -> critico, aggiornamento saltato
DISK_MIN_FREE_MB=1024                # LXC: sotto questi MB liberi -> critico (serve spazio per i pull)
HOST_STORAGE_WARN_PCT=85             # Host: storage Proxmox (pvesm) e metadata thin pool sopra questa % -> avviso

# Notifiche Home Assistant
HA_PUSH_MAX=350                      # caratteri massimi della notifica push sul telefono (riepilogo)
HA_PERSISTENT=true                   # report completo anche nelle notifiche persistenti di HA (senza limiti)
HA_CLICK_URL=""                      # opzionale: pagina HA aperta toccando la notifica (es. "/lovelace/0")
# -------------------

# --- CONFIGURAZIONE VARIABILI INTERNE ---
SCRIPT_VERSION="2.5.2"
SNAP_PREFIX="AUTO_UPDATE_SNAP"
HOST_IP=$(hostname -I | awk '{print $1}')
HOST_NAME=$(hostname -s)

# Percorso reale di questo script (serve per rilanciarsi dalla GUI e in background).
# Non usa più /tmp/script.sh: potrebbe contenere lo script scaricato da un altro lanciatore.
SCRIPT_FISICO="$(readlink -f "$0" 2>/dev/null)"

C_DEFAULT='\033[0m'
C_RED='\033[0;31m'
C_GREEN='\033[0;32m'
C_YELLOW='\033[1;33m'
C_CYAN='\033[0;36m'

declare -a UPDATE_LOGS
declare -a HOST_ALERTS          # avvisi storage dell'host
declare -a LXC_PROCESSED        # ID delle LXC effettivamente controllate
declare -a LXC_SKIPPED          # etichette delle LXC spente
declare -A LXC_LABEL            # ID -> "LXC 101 (nome)"
declare -A DISK_ALERT           # ID -> avviso spazio (stato finale)
DRY_RUN=false
CLEAN_MODE=false
SKIP_SNAPSHOT=false
HA_MODE=false
DISK_ONLY=false
SNAP_FALLBACK=false             # true = se lo snapshot non è supportato aggiorna senza
ARGS=()

# --- FUNZIONE HELP ---
show_help() {
    echo -e "${C_CYAN}Utilizzo:${C_DEFAULT} $0 <ID_LXC|all> [opzioni]"
    echo ""
    echo -e "${C_YELLOW}Opzioni CLI:${C_DEFAULT}"
    echo "  -i <ID>        ID del container (usato dalla GUI)"
    echo "  --dry-run      Simulazione senza modifiche"
    echo "  --no-snap      Salta la creazione degli snapshot"
    echo "  clean          Esegui pulizia snapshot"
    echo "  ha             Notifiche Home Assistant"
    echo "  auto           Snapshot + pulizia (come clean); se lo snapshot non è"
    echo "                 supportato dalla LXC, la aggiorna comunque senza snapshot"
    echo "  disk           Solo controllo spazio disco (nessun aggiornamento)."
    echo "                 Con 'ha' notifica solo se ci sono problemi: adatto a cron."
    echo ""
    echo "Esempio aggiornamento completo: $0 all auto ha"
    echo "Esempio cron (ogni 6 ore): 0 */6 * * * $0 all disk ha"
    echo ""
    echo "Info: Avvia senza argomenti per l'interfaccia grafica."
    exit 0
}

# --- LOGICA INTERATTIVA (Solo se mancano argomenti) ---
if [ $# -eq 0 ]; then
    if [ ! -f "$SCRIPT_FISICO" ]; then
        echo -e "${C_RED}Errore: per il menu interattivo lo script deve essere salvato come file (non lanciato con bash -c).${C_DEFAULT}"
        exit 1
    fi
    if ! command -v whiptail &> /dev/null; then
        echo -e "${C_RED}Errore: whiptail non trovato.${C_DEFAULT}"
        exit 1
    fi

    LXC_RAW=$(pct list | awk 'NR>1 {print $1 " [" $3 "] off"}')
    LXC_MENU="BACKGROUND [Esegui_in_background] off ALL [Tutti] off $LXC_RAW"

    CHOICES=$(whiptail --title "Proxmox LXC Updater v$SCRIPT_VERSION - $HOST_NAME" \
        --checklist "Seleziona i container (Spazio per selezionare):" \
        $IFACE_HEIGHT $IFACE_WIDTH $LIST_HEIGHT \
        $LXC_MENU 3>&1 1>&2 2>&3)

    exit_status=$?
    if [ $exit_status -ne 0 ]; then
        echo -e "\n${C_YELLOW}Operazione annullata.${C_DEFAULT}"
        exit 0
    fi

    [ -z "$CHOICES" ] && exit 0
    CHOICES=$(echo "$CHOICES" | tr -d '"')

    # Rilevamento flag BACKGROUND
    IS_PERSISTENT=false
    if [[ " $CHOICES " == *" BACKGROUND "* ]]; then
        IS_PERSISTENT=true
        CHOICES=$(echo "$CHOICES" | sed 's/BACKGROUND//g')
    fi

    if [[ " $CHOICES " == *" ALL "* ]]; then
        CHOICES="all"
    fi

    OPTIONS=$(whiptail --title "Opzioni di Aggiornamento" \
        --checklist "Seleziona le flag desiderate:" \
        $IFACE_HEIGHT $IFACE_WIDTH 7 \
        "auto" "Snap + pulizia, senza snap se non supportato" OFF \
        "clean" "Esegui pulizia snapshot [-c]" OFF \
        "nosnap" "Salta snapshot [-s]" OFF \
        "dryrun" "Simulazione (Dry Run) [-n]" OFF \
        "ha" "Modalità Home Assistant [-ha]" OFF \
        "disk" "Solo controllo spazio disco" OFF 3>&1 1>&2 2>&3)

    if [ $? -ne 0 ]; then
        echo -e "\n${C_YELLOW}Operazione annullata.${C_DEFAULT}"
        exit 0
    fi

    FINAL_OPTS=""
    [[ "$OPTIONS" == *"auto"* ]] && FINAL_OPTS="$FINAL_OPTS auto"
    [[ "$OPTIONS" == *"clean"* ]] && FINAL_OPTS="$FINAL_OPTS clean"
    [[ "$OPTIONS" == *"nosnap"* ]] && FINAL_OPTS="$FINAL_OPTS --no-snap"
    [[ "$OPTIONS" == *"dryrun"* ]] && FINAL_OPTS="$FINAL_OPTS --dry-run"
    [[ "$OPTIONS" == *"\"ha\""* || " $OPTIONS " == *" ha "* ]] && FINAL_OPTS="$FINAL_OPTS ha"
    [[ "$OPTIONS" == *"disk"* ]] && FINAL_OPTS="$FINAL_OPTS disk"

    # Costruisce gli argomenti ID: una SOLA esecuzione con tutti i container,
    # così l'ordinamento (critici per ultimi) vale su tutta la lista
    if [[ " $CHOICES " == *"all"* ]]; then
        IDS_ARGS="all"
    else
        IDS_ARGS=""
        for VMID in $CHOICES; do IDS_ARGS="$IDS_ARGS -i $VMID"; done
    fi

    # --- GESTIONE BACKGROUND ASINCRONO ---
    if [ "$IS_PERSISTENT" = true ]; then
        > "$LOG_FILE"
        echo -e "🚀 Aggiornamento Docker LXC avviato in background alle $(date)\n" >> "$LOG_FILE"

        # Sessione completamente scollegata dal terminale (anti-SIGHUP / anti-drop Tailscale)
        setsid bash -c '
            LOG="$1"; SCRIPT="$2"; shift 2
            bash "$SCRIPT" "$@" >> "$LOG" 2>&1
            echo -e "\n🏁 Tutti i task completati alle $(date)" >> "$LOG"
        ' _ "$LOG_FILE" "$SCRIPT_FISICO" $IDS_ARGS $FINAL_OPTS </dev/null >/dev/null 2>&1 &
        disown

        echo -e "${C_GREEN}🚀 Processo inviato in background con successo!${C_DEFAULT}"
        echo -e "⚠️  L'aggiornamento CONTINUERÀ anche in caso di disconnessione Tailscale o SSH."
        echo -e "--------------------------------------------------------"
        echo -e "📋 Apertura log... (Ctrl+C per uscire dal log senza fermare l'esecuzione)\n"
        sleep 1
        tail -f "$LOG_FILE"
        exit 0
    fi

    # Esecuzione standard in primo piano (unica esecuzione, ordine gestito dallo script)
    bash "$SCRIPT_FISICO" $IDS_ARGS $FINAL_OPTS
    exit 0
fi

# --- GESTIONE ARGOMENTI (CLI) ---
while [[ $# -gt 0 ]]; do
    case "$1" in
        -i)                 ARGS+=("$2"); shift 2 ;;
        --dry-run)          DRY_RUN=true; shift ;;
        --no-snap)          SKIP_SNAPSHOT=true; shift ;;
        clean|--clean)      CLEAN_MODE=true; shift ;;
        ha|--ha)            HA_MODE=true; shift ;;
        disk|--disk)        DISK_ONLY=true; shift ;;
        auto|--auto)        CLEAN_MODE=true; SNAP_FALLBACK=true; shift ;;
        -h|--help)          show_help ;;
        *)                  ARGS+=("$1"); shift ;;
    esac
done

# Setup Home Assistant
if [ "$HA_MODE" = true ]; then
    [ -f "/root/ha_secret.conf" ] && source /root/ha_secret.conf
    # Indirizzo base di HA ricavato da HA_URL (sovrascrivibile in ha_secret.conf)
    HA_BASE_URL="${HA_BASE_URL:-${HA_URL%%/api/*}}"
    C_RED="" ; C_GREEN="" ; C_YELLOW="" ; C_CYAN="" ; C_DEFAULT=""
fi

log_msg() { [ "$HA_MODE" = false ] && echo -e "${1}${C_DEFAULT}"; }
log_status() { echo -e "$1" >&2; }

if [ ${#ARGS[@]} -eq 0 ]; then show_help; fi

# --- MESSAGGI DI INTESTAZIONE ---
log_msg "${C_CYAN}Aggiornamento LXC Docker (v$SCRIPT_VERSION) - Host: $HOST_NAME ($HOST_IP)${C_DEFAULT}"
[ "$DRY_RUN" = true ] && log_msg "${C_YELLOW}*** MODALITÀ DRY-RUN ATTIVA ***${C_DEFAULT}"
[ "$SKIP_SNAPSHOT" = true ] && log_msg "${C_YELLOW}*** SNAPSHOT DISABILITATI ***${C_DEFAULT}"
[ "$SNAP_FALLBACK" = true ] && [ "$SKIP_SNAPSHOT" = false ] && log_msg "${C_YELLOW}*** MODALITÀ AUTO: senza snapshot dove non supportato ***${C_DEFAULT}"
[ "$DISK_ONLY" = true ] && log_msg "${C_YELLOW}*** SOLO CONTROLLO SPAZIO DISCO ***${C_DEFAULT}"

# ======================================================================
# FUNZIONI CORE
# ======================================================================

esegui_remoto() {
    local ID=$1
    local CMD=$2
    pct exec "$ID" -- bash -c "export LC_ALL=C.UTF-8 && $CMD" 2>/dev/null
}

# Converte MB in testo leggibile (MB/GB)
fmt_mb() {
    awk -v m="$1" 'BEGIN { if (m >= 1024) printf "%.1f GB", m/1024; else printf "%d MB", m }'
}

# Salva l'etichetta "LXC 101 (nome)" usata in log e notifiche
imposta_label() {
    local ID=$1 NOME
    NOME=$(pct config "$ID" 2>/dev/null | awk '/^hostname:/ {print $2}')
    LXC_LABEL[$ID]="LXC $ID (${NOME:-senza-nome})"
}

# Controlla lo spazio dentro l'LXC (/ e /var/lib/docker se separato).
# Aggiorna DISK_ALERT[ID]. Ritorna 0=ok, 1=avviso, 2=critico
controlla_spazio_lxc() {
    local ID=$1
    local LABEL="${LXC_LABEL[$ID]:-LXC $ID}"
    local OUT MNT PCT FREE L LEVEL="ok" MSG=""

    unset 'DISK_ALERT[$ID]'

    OUT=$(esegui_remoto "$ID" "df -P / /var/lib/docker 2>/dev/null | awk 'NR>1 {gsub(\"%\",\"\",\$5); print \$6, \$5, int(\$4/1024)}' | sort -u")
    [ -z "$OUT" ] && return 0

    while read -r MNT PCT FREE; do
        [[ "$PCT" =~ ^[0-9]+$ && "$FREE" =~ ^[0-9]+$ ]] || continue
        if [ "$PCT" -ge "$DISK_CRIT_PCT" ] || [ "$FREE" -lt "$DISK_MIN_FREE_MB" ]; then
            L="crit"
        elif [ "$PCT" -ge "$DISK_WARN_PCT" ]; then
            L="warn"
        else
            continue
        fi
        [ "$L" = "crit" ] && LEVEL="crit"
        [ "$L" = "warn" ] && [ "$LEVEL" = "ok" ] && LEVEL="warn"
        MSG+="${MSG:+, }$MNT al ${PCT}% ($(fmt_mb "$FREE") liberi)"
    done <<< "$OUT"

    case "$LEVEL" in
        crit)
            DISK_ALERT[$ID]="🔴 Spazio CRITICO $LABEL: $MSG"
            log_status "${C_RED}      💾 Spazio critico: $MSG${C_DEFAULT}"
            return 2 ;;
        warn)
            DISK_ALERT[$ID]="🟠 Spazio in esaurimento $LABEL: $MSG"
            log_status "${C_YELLOW}      💾 Spazio in esaurimento: $MSG${C_DEFAULT}"
            return 1 ;;
    esac
    return 0
}

# Controlla gli storage dell'host Proxmox e i metadata dei thin pool LVM
controlla_storage_host() {
    local NAME TYPE STATUS TOTAL USED AVAIL PCT VG LV DATA META

    while read -r NAME TYPE STATUS TOTAL USED AVAIL PCT; do
        [ "$STATUS" != "active" ] && continue
        PCT=${PCT%\%}; PCT=${PCT%%.*}
        [[ "$PCT" =~ ^[0-9]+$ && "$AVAIL" =~ ^[0-9]+$ ]] || continue
        if [ "$PCT" -ge "$HOST_STORAGE_WARN_PCT" ]; then
            HOST_ALERTS+=("🔴 Storage host '$NAME' ($TYPE) al ${PCT}% ($(fmt_mb $((AVAIL / 1024))) liberi)")
        fi
    done < <(LC_ALL=C timeout 30 pvesm status 2>/dev/null | tail -n +2)

    # Metadata pieni su un thin pool = LXC/VM bloccate, anche se i dati hanno spazio
    if command -v lvs &>/dev/null; then
        while read -r VG LV DATA META; do
            META=${META%%.*}
            [[ "$META" =~ ^[0-9]+$ ]] || continue
            if [ "$META" -ge "$HOST_STORAGE_WARN_PCT" ]; then
                HOST_ALERTS+=("🔴 Thin pool $VG/$LV: metadata al ${META}%")
            fi
        done < <(LC_ALL=C lvs --noheadings -o vg_name,lv_name,data_percent,metadata_percent -S 'segtype=thin-pool' 2>/dev/null)
    fi

    local A
    for A in "${HOST_ALERTS[@]}"; do log_status "${C_RED}$A${C_DEFAULT}"; done
}

# Ritorna 0 se lo stack è tra quelli critici (Tailscale/Termix)
is_critical() {
    local NAME="${1,,}"
    local C
    for C in $CRITICAL_STACKS; do
        [[ "$NAME" == *"$C"* ]] && return 0
    done
    return 1
}

# Elenca le cartelle degli stack compose dentro un LXC
trova_stacks_remoto() {
    local ID=$1
    esegui_remoto "$ID" "find $SCAN_ROOTS -mindepth 1 -maxdepth 2 -type f -regex \".*\(docker-compose\|compose\).y\(a\)?ml\" -print0 2>/dev/null | xargs -0 -I {} dirname {} | sort -u"
}

# Ritorna 0 se l'LXC (acceso) contiene almeno uno stack critico
lxc_ha_critici() {
    local ID=$1
    [ "$(pct status $ID 2>/dev/null)" = "status: running" ] || return 1
    local P
    for P in $(trova_stacks_remoto "$ID"); do
        is_critical "$(basename "$P")" && return 0
    done
    return 1
}

trova_lxc_ids() {
    local SEARCH_TERMS=("$@")
    local ACTIVE_IDS=$(pct list | awk 'NR>1 {print $1}' || true)
    local FILTERED_IDS=()
    for TERM in "${SEARCH_TERMS[@]}"; do
        if [ "$TERM" == "all" ]; then FILTERED_IDS+=($ACTIVE_IDS); break; fi
        for ID in $ACTIVE_IDS; do
            if [ "$ID" == "$TERM" ]; then FILTERED_IDS+=("$ID"); continue; fi
            local HOSTNAME=$(pct config "$ID" 2>/dev/null | grep 'hostname' | awk '{print $2}' || true)
            if echo "$HOSTNAME" | grep -qi "$TERM"; then FILTERED_IDS+=("$ID"); fi
        done
    done
    echo "${FILTERED_IDS[@]}" | tr ' ' '\n' | sort -u | tr '\n' ' '
}

crea_snapshot() {
    local ID=$1
    local NAME="${SNAP_PREFIX}_$(date +%Y%m%d%H%M%S)_${ID}"
    log_status "${C_CYAN}Creazione snapshot $NAME...${C_DEFAULT}"
    if [ "$DRY_RUN" = true ]; then echo "$NAME"; return 0; fi
    local OUT
    if OUT=$(pct snapshot $ID "$NAME" 2>&1); then echo "$NAME"; return 0; fi
    # Messaggio reale di Proxmox, sempre visibile nel log
    log_status "${C_YELLOW}      Proxmox: $(echo "$OUT" | grep -v '^[[:space:]]*$' | tail -n 3 | paste -sd ' ' -)${C_DEFAULT}"
    # Solo il messaggio specifico di Proxmox indica "snapshot non supportato" -> codice 2
    if echo "$OUT" | grep -qi "snapshot feature is not available"; then
        log_status "${C_YELLOW}Snapshot non supportato su questa LXC.${C_DEFAULT}"
        return 2
    fi
    log_status "${C_RED}ERRORE snapshot.${C_DEFAULT}"
    return 1
}

esegui_rollback() {
    local ID=$1
    local RAW_SNAP=$2
    local CLEAN_SNAP=$(echo "$RAW_SNAP" | grep -o "${SNAP_PREFIX}_[0-9]*_${ID}" | tail -n 1)
    [ -z "$CLEAN_SNAP" ] && return 1
    log_status "${C_RED}#### ROLLBACK LXC $ID A $CLEAN_SNAP ####${C_DEFAULT}"
    pct rollback $ID "$CLEAN_SNAP" && pct start $ID && pct delsnapshot $ID "$CLEAN_SNAP"
}

aggiorna_stack() {
    local ID=$1; local PATH_STACK=$2; local NOME_STACK=$3
    local LABEL="${LXC_LABEL[$ID]:-LXC $ID}"
    local CHECK=$(esegui_remoto "$ID" "[ -d \"$PATH_STACK\" ] && echo 'ok'")
    [ "$CHECK" != "ok" ] && return 0
    log_status "      Check $NOME_STACK..."

    local RUNNING_BEFORE=$(esegui_remoto "$ID" "cd \"$PATH_STACK\" && docker compose ps --format '{{.Service}}' --filter \"status=running\" 2>/dev/null" | xargs)
    # PRE calcolato con lo stesso metodo di POST (immagini configurate nel compose), così il confronto vede solo ciò che cambia con il pull
    local PRE_IDS=$(esegui_remoto "$ID" "cd \"$PATH_STACK\" && docker compose config --images 2>/dev/null | xargs -r docker inspect --format='{{.Id}}' 2>/dev/null | sed 's/sha256://g' | sort -u | xargs")

    # Pull con output catturato, per riconoscere l'errore "disco pieno".
    # --ignore-buildable: le immagini costruite in locale (build:) non si scaricano, si ricostruiscono sotto
    local PULL_OUT PULL_RC
    PULL_OUT=$(esegui_remoto "$ID" "cd \"$PATH_STACK\" && docker compose pull -q --ignore-buildable 2>&1")
    PULL_RC=$?
    if [ $PULL_RC -ne 0 ] && echo "$PULL_OUT" | grep -qi "unknown flag"; then
        # Docker Compose vecchio senza --ignore-buildable
        PULL_OUT=$(esegui_remoto "$ID" "cd \"$PATH_STACK\" && docker compose pull -q 2>&1")
        PULL_RC=$?
    fi
    if [ $PULL_RC -ne 0 ]; then
        if echo "$PULL_OUT" | grep -qi "no space left on device"; then
            log_status "${C_RED}      ✖ Pull fallito su $NOME_STACK: spazio disco esaurito${C_DEFAULT}"
            UPDATE_LOGS+=("❌ $LABEL - $NOME_STACK: pull fallito, spazio disco esaurito")
        else
            # Motivo reale del fallimento (ultima riga significativa dell'output)
            local PULL_ERR
            PULL_ERR=$(echo "$PULL_OUT" | grep -v '^[[:space:]]*$' | tail -n 1 | cut -c1-150)
            log_status "${C_RED}      ✖ Errore Pull su $NOME_STACK: ${PULL_ERR:-motivo sconosciuto}${C_DEFAULT}"
            UPDATE_LOGS+=("❌ $LABEL - $NOME_STACK: pull fallito, stack saltato (${PULL_ERR:-motivo sconosciuto})")
        fi
        # Codice 2 = pull fallito: lo stack non è stato modificato, non serve il rollback
        return 2
    fi

    # Stack con immagini costruite in locale: rebuild con --pull.
    # Se base e Dockerfile non cambiano, la cache restituisce la stessa immagine e non si riavvia nulla.
    if [ "$BUILD_LOCAL_IMAGES" = true ] && esegui_remoto "$ID" "cd \"$PATH_STACK\" && docker compose config 2>/dev/null | grep -qE '^[[:space:]]+build:'"; then
        log_status "      Rebuild immagine locale di $NOME_STACK (--pull)..."
        local BUILD_OUT BUILD_RC
        BUILD_OUT=$(esegui_remoto "$ID" "cd \"$PATH_STACK\" && docker compose build --pull -q 2>&1")
        BUILD_RC=$?
        if [ $BUILD_RC -ne 0 ]; then
            local BUILD_ERR
            BUILD_ERR=$(echo "$BUILD_OUT" | grep -v '^[[:space:]]*$' | tail -n 1 | cut -c1-150)
            log_status "${C_RED}      ✖ Build fallita su $NOME_STACK: ${BUILD_ERR:-motivo sconosciuto}${C_DEFAULT}"
            UPDATE_LOGS+=("❌ $LABEL - $NOME_STACK: build fallita, stack saltato (${BUILD_ERR:-motivo sconosciuto})")
            return 2
        fi
    fi

    local POST_IDS=$(esegui_remoto "$ID" "cd \"$PATH_STACK\" && docker compose config --images 2>/dev/null | xargs -r docker inspect --format='{{.Id}}' 2>/dev/null | sed 's/sha256://g' | sort -u | xargs")

    if [ -n "$POST_IDS" ] && [ "$PRE_IDS" != "$POST_IDS" ]; then
        log_status "${C_GREEN}      ✔ Aggiornamento trovato per $NOME_STACK!${C_DEFAULT}"
        if [ "$DRY_RUN" = true ]; then UPDATE_LOGS+=("✅ $LABEL - $NOME_STACK: Disponibile (Dry Run)"); return 0; fi

        local UP_OUT UP_RC IDS_BEFORE IDS_AFTER
        # ID dei container prima di up -d: se cambiano, il container è stato davvero ricreato
        IDS_BEFORE=$(esegui_remoto "$ID" "cd \"$PATH_STACK\" && docker compose ps -a -q | sort | xargs")

        if is_critical "$NOME_STACK"; then
            log_status "${C_YELLOW}      ⚠ Stack critico: avvio staccato dalla sessione${C_DEFAULT}"

            # Lo script staccato gira sull'HOST (non dentro l'LXC): sopravvive al drop della VPN
            # e il log resta leggibile sull'host
            local HLOG="/root/critical_up_${ID}_${NOME_STACK}.log"
            local HSCRIPT
            HSCRIPT=$(mktemp /tmp/critical_up.XXXXXX)
            cat > "$HSCRIPT" <<EOF
#!/bin/bash
pct exec $ID -- bash -c 'export LC_ALL=C.UTF-8; cd "$PATH_STACK" && docker compose up -d 2>&1; sleep 5; docker compose up -d 2>&1'
echo __DONE__
EOF
            : > "$HLOG"
            setsid nohup bash "$HSCRIPT" >"$HLOG" 2>&1 </dev/null &

            # Quanti servizi dovevano essere attivi (minimo 1)
            local EXPECTED=$(echo "$RUNNING_BEFORE" | wc -w)
            [ "${EXPECTED:-0}" -lt 1 ] && EXPECTED=1

            # 1) Attende la fine di up -d (marker nel log)
            local TRY
            for TRY in $(seq 1 "$CRITICAL_WAIT_TRIES"); do
                sleep 10
                grep -q "__DONE__" "$HLOG" 2>/dev/null && break
            done

            # 2) Verifica che i servizi siano ripartiti
            local CHK=0
            UP_RC=1
            for TRY in 1 2 3 4 5 6; do
                CHK=$(esegui_remoto "$ID" "cd \"$PATH_STACK\" && docker compose ps --status running -q | wc -l")
                if [ "${CHK:-0}" -ge "$EXPECTED" ]; then UP_RC=0; break; fi
                sleep 10
            done

            UP_OUT=$(cat "$HLOG" 2>/dev/null)
            rm -f "$HSCRIPT"

            if [ $UP_RC -ne 0 ]; then
                log_status "${C_RED}      ✖ $NOME_STACK non ripartito (log: $HLOG)${C_DEFAULT}"
            fi
        else
            UP_OUT=$(esegui_remoto "$ID" "cd \"$PATH_STACK\" && docker compose up -d 2>&1")
            UP_RC=$?
        fi

        IDS_AFTER=$(esegui_remoto "$ID" "cd \"$PATH_STACK\" && docker compose ps -a -q | sort | xargs")

        if [ $UP_RC -eq 0 ]; then
            # Ferma i servizi che erano spenti prima dell'aggiornamento
            local ALL_SERVICES=$(esegui_remoto "$ID" "cd \"$PATH_STACK\" && docker compose config --services 2>/dev/null")
            for SERVICE in $ALL_SERVICES; do
                if [[ ! " $RUNNING_BEFORE " =~ " $SERVICE " ]]; then
                    esegui_remoto "$ID" "cd \"$PATH_STACK\" && docker compose stop $SERVICE" >/dev/null 2>&1
                fi
            done
            local UPDATED_NAMES=$(echo "$UP_OUT" | grep -E 'Recreated|Started|Created' | sed -E 's/.*Container //;s/ .*//' | sort -u | paste -sd ", " -)
            # Se gli ID dei container sono cambiati, è stato ricreato anche se il testo non lo dice
            if [ -z "$UPDATED_NAMES" ] && [ -n "$IDS_AFTER" ] && [ "$IDS_AFTER" != "$IDS_BEFORE" ]; then
                UPDATED_NAMES="container ricreati"
            fi
            if [ -n "$UPDATED_NAMES" ]; then
                UPDATE_LOGS+=("✅ $LABEL - $NOME_STACK: $UPDATED_NAMES")
            else
                # up -d non ha ricreato nulla: falso positivo del confronto immagini
                UPDATE_LOGS+=("🟡 $LABEL - $NOME_STACK: Nessuna modifica (nessun container ricreato).")
            fi
            return 0
        else
            if echo "$UP_OUT" | grep -qi "no space left on device"; then
                UPDATE_LOGS+=("❌ $LABEL - $NOME_STACK: avvio fallito, spazio disco esaurito")
            fi
            return 1
        fi
    else
        UPDATE_LOGS+=("🟡 $LABEL - $NOME_STACK: Nessuna modifica.")
        return 0
    fi
}

# Aggiornamento vero e proprio di un LXC (snapshot, stack, pulizia)
aggiorna_lxc() {
    local ID=$1
    local LABEL="${LXC_LABEL[$ID]}"

    local SNAP_NAME=""
    if [ "$SKIP_SNAPSHOT" = false ]; then
        SNAP_NAME=$(crea_snapshot $ID)
        local SNAP_RC=$?
        if [ $SNAP_RC -eq 2 ] && [ "$SNAP_FALLBACK" = true ]; then
            log_status "${C_YELLOW}      Proseguo senza snapshot (modalità auto).${C_DEFAULT}"
            UPDATE_LOGS+=("🔵 $LABEL: snapshot non supportato, aggiornamento eseguito senza snapshot")
            SNAP_NAME=""
        elif [ $SNAP_RC -eq 2 ]; then
            UPDATE_LOGS+=("❌ $LABEL: snapshot non supportato, aggiornamento saltato (usa 'auto' o '--no-snap')")
            return 1
        elif [ $SNAP_RC -ne 0 ]; then
            # Errore diverso (es. storage pieno): non rischio l'aggiornamento senza rete di sicurezza
            UPDATE_LOGS+=("❌ $LABEL: creazione snapshot fallita (storage host pieno?), aggiornamento saltato")
            return 1
        fi
    fi

    local FAILED=false
    local CRIT_FAILED=false

    local PULL_FAILED=false RC

    # 1) Dockge (se non è uno stack critico)
    for D_PATH in $DOCKGE_PATHS; do
        aggiorna_stack "$ID" "$D_PATH" "Dockge"; RC=$?
        [ $RC -eq 2 ] && { PULL_FAILED=true; continue; }
        if [ $RC -ne 0 ]; then FAILED=true; break; fi
    done

    # 2) Altri stack: prima i normali, poi i critici per ultimi
    if [ "$FAILED" = false ]; then
        local STACKS=$(trova_stacks_remoto "$ID")

        local NORMAL="" CRIT="" P
        for P in $STACKS; do
            local SKIP_S=false
            for D in $DOCKGE_PATHS; do [[ "$P" == "$D"* ]] && SKIP_S=true; done
            [ "$SKIP_S" = true ] && continue
            if is_critical "$(basename "$P")"; then CRIT+="$P "; else NORMAL+="$P "; fi
        done

        # Stack normali: un errore in avvio innesca il rollback,
        # un pull fallito salta solo quello stack (non è stato modificato)
        for P in $NORMAL; do
            aggiorna_stack "$ID" "$P" "$(basename "$P")"; RC=$?
            [ $RC -eq 2 ] && { PULL_FAILED=true; continue; }
            if [ $RC -ne 0 ]; then FAILED=true; break; fi
        done

        # Stack critici: nessun rollback (la connessione può cadere senza che sia un vero errore)
        if [ "$FAILED" = false ]; then
            for P in $CRIT; do
                aggiorna_stack "$ID" "$P" "$(basename "$P")"; RC=$?
                [ $RC -eq 2 ] && { PULL_FAILED=true; continue; }
                if [ $RC -ne 0 ]; then
                    CRIT_FAILED=true
                    UPDATE_LOGS+=("⚠️ $LABEL - $(basename "$P"): non ripartito, controlla manualmente")
                fi
            done
        fi
    fi

    # Gestione esito
    if [ "$FAILED" = true ]; then
        if [ -n "$SNAP_NAME" ]; then
            esegui_rollback "$ID" "$SNAP_NAME"
            UPDATE_LOGS+=("❌ $LABEL: errore durante l'aggiornamento, rollback eseguito")
        else
            UPDATE_LOGS+=("❌ $LABEL: errore durante l'aggiornamento (nessuno snapshot, nessun rollback)")
        fi
        return 1
    fi

    # Se un critico è fallito mantengo lo snapshot per un eventuale rollback manuale
    if [ "$CRIT_FAILED" = true ]; then
        log_status "${C_YELLOW}      Snapshot mantenuto per rollback manuale: $SNAP_NAME${C_DEFAULT}"
        return 1
    fi

    [ "$PULL_FAILED" = true ] && log_status "${C_YELLOW}      Alcuni pull sono falliti: quegli stack sono stati saltati.${C_DEFAULT}"

    # Pulizia snapshot post-aggiornamento riuscito
    if [ "$DRY_RUN" = false ]; then
        if [ "$CLEAN_MODE" = true ]; then
            log_status "${C_YELLOW}      Pulizia totale snapshot temporanei...${C_DEFAULT}"
            local ALL_AUTO_SNAPS=$(pct listsnapshot $ID | awk '{print $2}' | grep "^$SNAP_PREFIX" || true)
            for S in $ALL_AUTO_SNAPS; do pct delsnapshot $ID $S &>/dev/null; done
        elif [ "$KEEP_LAST_SNAPSHOT" = true ] && [ -n "$SNAP_NAME" ]; then
            local OLD_SNAPS=$(pct listsnapshot $ID | awk '{print $2}' | grep "^$SNAP_PREFIX" | grep -v "$SNAP_NAME" || true)
            for OS in $OLD_SNAPS; do pct delsnapshot $ID $OS &>/dev/null; done
        fi

        # Pulizia Docker: immagini non usate, reti non usate, cache di build orfana.
        # Volumi e container fermi NON vengono toccati (possono contenere dati).
        # builder prune senza -a: mantiene la cache usata per i rebuild degli stack con build:
        local USED_BEFORE USED_AFTER
        USED_BEFORE=$(esegui_remoto "$ID" "df -Pk / | awk 'NR==2 {print \$3}'")
        esegui_remoto "$ID" "docker image prune -af; docker network prune -f; docker builder prune -f" >/dev/null
        USED_AFTER=$(esegui_remoto "$ID" "df -Pk / | awk 'NR==2 {print \$3}'")
        if [[ "$USED_BEFORE" =~ ^[0-9]+$ && "$USED_AFTER" =~ ^[0-9]+$ ]] && [ "$USED_BEFORE" -gt "$USED_AFTER" ]; then
            log_status "${C_GREEN}      Pulizia Docker: liberati $(fmt_mb $(( (USED_BEFORE - USED_AFTER) / 1024 )))${C_DEFAULT}"
        fi
    fi

    return 0
}

processa_lxc() {
    local ID=$1
    if ! pct status $ID &>/dev/null; then return 1; fi
    imposta_label "$ID"
    local LABEL="${LXC_LABEL[$ID]}"
    log_msg "--------------------------------------------------------"
    log_msg "${C_CYAN}#### PROCESSO $LABEL ####${C_DEFAULT}"

    if [ "$(pct status $ID)" != "status: running" ]; then
        log_status "LXC non in esecuzione."
        LXC_SKIPPED+=("$LABEL")
        return 0
    fi

    LXC_PROCESSED+=("$ID")

    # Controllo spazio PRIMA: se critico il pull fallirebbe comunque -> salto
    controlla_spazio_lxc "$ID"
    if [ $? -eq 2 ]; then
        log_status "${C_RED}      Spazio insufficiente: aggiornamento saltato.${C_DEFAULT}"
        UPDATE_LOGS+=("❌ $LABEL: aggiornamento saltato per spazio disco insufficiente")
        return 1
    fi

    aggiorna_lxc "$ID"
    local RC=$?

    # Controllo spazio DOPO (dopo il prune): l'avviso in notifica riflette lo stato finale
    controlla_spazio_lxc "$ID"

    return $RC
}

# Ritorna 0 se esiste in UPDATE_LOGS una voce che inizia con il prefisso dato
ha_voce() {
    local PREFIX="$1" E
    for E in "${UPDATE_LOGS[@]}"; do
        [[ "$E" == "$PREFIX"* ]] && return 0
    done
    return 1
}

# POST JSON verso Home Assistant
ha_post() {
    local URL="$1" PAYLOAD="$2"
    curl -k -s -X POST -H "Authorization: $HA_TOKEN" -H "Content-Type: application/json" \
         -d "$PAYLOAD" "$URL" > /dev/null
}

# Notifica push sul telefono (breve). Il tag fa sostituire la notifica precedente dello stesso server.
invia_ha() {
    local TITLE="$1" BODY="$2" TAG="$3" PAYLOAD
    PAYLOAD=$(python3 -c '
import json, sys
title, msg, tag, url = sys.argv[1:5]
data = {"tag": tag}
if url:
    data["url"] = url           # iOS
    data["clickAction"] = url   # Android
print(json.dumps({"title": title, "message": msg, "data": data}))
' "$TITLE" "$BODY" "$TAG" "$HA_CLICK_URL")
    ha_post "$HA_URL" "$PAYLOAD"
}

# Report completo nelle notifiche persistenti di HA (campanella). Stesso ID = sostituisce la precedente.
invia_ha_persistente() {
    local TITLE="$1" BODY="$2" NID="$3" PAYLOAD
    [ "$HA_PERSISTENT" = true ] || return 0
    [ -z "$HA_BASE_URL" ] && return 0
    PAYLOAD=$(python3 -c '
import json, sys
title, msg, nid = sys.argv[1:4]
# "a capo" markdown: due spazi prima del newline
print(json.dumps({"title": title, "message": msg.replace("\n", "  \n"), "notification_id": nid}))
' "$TITLE" "$BODY" "$NID")
    ha_post "$HA_BASE_URL/api/services/persistent_notification/create" "$PAYLOAD"
}

# Compone il testo push: riepilogo + righe (già in ordine di priorità) finché stanno in HA_PUSH_MAX.
# Le righe escluse vengono contate e segnalate.
componi_push() {
    local SUMMARY="$1" FOOTER=""
    [ "$HA_PERSISTENT" = true ] && FOOTER="Report completo nelle notifiche di HA."
    python3 -c '
import sys
summary, maxlen, footer = sys.argv[1], int(sys.argv[2]), sys.argv[3]
lines = [l for l in sys.stdin.read().splitlines() if l.strip()]
budget = maxlen - len(footer) - 30   # spazio per la riga finale
out, used = [summary], len(summary)
shown = 0
for l in lines:
    if used + 1 + len(l) > budget:
        break
    out.append(l); used += 1 + len(l); shown += 1
omitted = len(lines) - shown
if omitted:
    out.append(("... altre %d righe. %s" % (omitted, footer)).strip())
print("\n".join(out))
' "$SUMMARY" "$HA_PUSH_MAX" "$FOOTER"
}

# Elenco avvisi spazio (LXC + host), una riga per avviso
testo_avvisi_spazio() {
    local ID A
    for ID in $(printf '%s\n' "${!DISK_ALERT[@]}" | sort -n); do
        echo "${DISK_ALERT[$ID]}"
    done
    for A in "${HOST_ALERTS[@]}"; do echo "$A"; done
}

# --- ESECUZIONE ---
LXC_IDS=$(trova_lxc_ids "${ARGS[@]}")
[ -z "$LXC_IDS" ] && { echo "Nessun LXC trovato."; exit 1; }

# Storage dell'host: controllato sempre, prima di tutto
controlla_storage_host

# ======================================================================
# MODALITÀ SOLO CONTROLLO SPAZIO
# ======================================================================
if [ "$DISK_ONLY" = true ]; then
    for ID in $LXC_IDS; do
        imposta_label "$ID"
        [ "$(pct status $ID 2>/dev/null)" = "status: running" ] || continue
        log_status "Controllo spazio ${LXC_LABEL[$ID]}..."
        controlla_spazio_lxc "$ID"
    done

    AVVISI=$(testo_avvisi_spazio)
    if [ -z "$AVVISI" ]; then
        echo "DONE: spazio disco OK su $HOST_NAME."
        exit 0
    fi

    if [ "$HA_MODE" = true ]; then
        N_AVVISI=$(echo "$AVVISI" | grep -c .)
        PUSH=$(echo "$AVVISI" | componi_push "🖥️ $HOST_NAME: $N_AVVISI avvisi spazio")
        invia_ha "💾 Spazio disco - $HOST_NAME" "$PUSH" "lxc_disk_${HOST_NAME}"
        invia_ha_persistente "💾 Spazio disco - $HOST_NAME" "🖥️ Server: $HOST_NAME ($HOST_IP)"$'\n'"$AVVISI" "lxc_disk_${HOST_NAME}"
        echo "DONE: avvisi spazio inviati per $HOST_NAME."
    else
        echo -e "\n--- AVVISI SPAZIO DISCO ($HOST_NAME) ---"
        echo -e "${C_RED}${AVVISI}${C_DEFAULT}"
    fi
    exit 0
fi

# Ordina: prima gli LXC senza stack critici, per ultimi quelli con Tailscale/Termix/WireGuard
LXC_NORMAL=""
LXC_CRIT=""
for ID in $LXC_IDS; do
    if lxc_ha_critici "$ID"; then LXC_CRIT+="$ID "; else LXC_NORMAL+="$ID "; fi
done
[ -n "$LXC_CRIT" ] && log_msg "${C_YELLOW}LXC con stack critici (processati per ultimi): $LXC_CRIT${C_DEFAULT}"

for ID in $LXC_NORMAL $LXC_CRIT; do
    processa_lxc "$ID"
done

# --- REPORT FINALE E NOTIFICA ---
REPORT_TEXT=""
UPDATED_COUNT=0
ERROR_COUNT=0
for ENTRY in "${UPDATE_LOGS[@]}"; do
    if [[ "$ENTRY" == "✅"* ]]; then
        REPORT_TEXT+="${ENTRY}"$'\n'
        ((UPDATED_COUNT++))
    elif [[ "$ENTRY" == "⚠️"* || "$ENTRY" == "❌"* ]]; then
        REPORT_TEXT+="${ENTRY}"$'\n'
        ((ERROR_COUNT++))
    elif [[ "$ENTRY" == "🔵"* ]]; then
        REPORT_TEXT+="${ENTRY}"$'\n'
    fi
done

# LXC controllate senza aggiornamenti e senza errori
NO_UPDATE_LIST=""
for ID in "${LXC_PROCESSED[@]}"; do
    LBL="${LXC_LABEL[$ID]}"
    ha_voce "✅ $LBL" && continue
    ha_voce "❌ $LBL" && continue
    ha_voce "⚠️ $LBL" && continue
    NO_UPDATE_LIST+="${NO_UPDATE_LIST:+, }${LBL#LXC }"
done
[ -n "$NO_UPDATE_LIST" ] && REPORT_TEXT+="🟡 Nessun aggiornamento: $NO_UPDATE_LIST"$'\n'

if [ ${#LXC_SKIPPED[@]} -gt 0 ]; then
    SKIPPED_TXT=""
    for L in "${LXC_SKIPPED[@]}"; do SKIPPED_TXT+="${SKIPPED_TXT:+, }${L#LXC }"; done
    REPORT_TEXT+="⏸️ Spente (non controllate): $SKIPPED_TXT"$'\n'
fi

AVVISI=$(testo_avvisi_spazio)
[ -n "$AVVISI" ] && REPORT_TEXT+="💾 Spazio disco:"$'\n'"$AVVISI"$'\n'

if [ "$HA_MODE" = true ]; then
    TITLE="LXC Update - $HOST_NAME"
    if [ "$ERROR_COUNT" -gt 0 ] || [ -n "$AVVISI" ]; then
        TITLE="⚠️ $TITLE"
    fi
    BODY="🖥️ Server: $HOST_NAME ($HOST_IP)"$'\n'"${REPORT_TEXT:-Nessun LXC controllato.}"

    # Riepilogo con i numeri
    SUMMARY="🖥️ $HOST_NAME: $UPDATED_COUNT aggiornati"
    [ "$ERROR_COUNT" -gt 0 ] && SUMMARY+=" | $ERROR_COUNT errori"
    [ -n "$AVVISI" ] && SUMMARY+=" | $(echo "$AVVISI" | grep -c .) avvisi spazio"

    # Righe in ordine di importanza: errori, spazio, aggiornati, senza snapshot, nessun aggiornamento, spente
    PUSH=$( {
        for E in "${UPDATE_LOGS[@]}"; do [[ "$E" == "❌"* || "$E" == "⚠️"* ]] && echo "$E"; done
        [ -n "$AVVISI" ] && echo "$AVVISI"
        for E in "${UPDATE_LOGS[@]}"; do [[ "$E" == "✅"* ]] && echo "$E"; done
        for E in "${UPDATE_LOGS[@]}"; do [[ "$E" == "🔵"* ]] && echo "$E"; done
        [ -n "$NO_UPDATE_LIST" ] && echo "🟡 Nessun aggiornamento: $NO_UPDATE_LIST"
        [ ${#LXC_SKIPPED[@]} -gt 0 ] && echo "⏸️ Spente: $SKIPPED_TXT"
    } | componi_push "$SUMMARY" )

    invia_ha "$TITLE" "$PUSH" "lxc_update_${HOST_NAME}"
    invia_ha_persistente "$TITLE" "$BODY" "lxc_update_${HOST_NAME}"
    echo "DONE: Processo completato su $HOST_NAME. $UPDATED_COUNT stack aggiornati."
else
    echo -e "\n--- REPORT FINALE ($HOST_NAME - $HOST_IP) ---"
    for E in "${UPDATE_LOGS[@]}"; do
        if [[ "$E" == "✅"* ]]; then echo -e "${C_GREEN}$E${C_DEFAULT}"
        elif [[ "$E" == "🟡"* ]]; then echo -e "${C_YELLOW}$E${C_DEFAULT}"
        elif [[ "$E" == "🔵"* ]]; then echo -e "${C_CYAN}$E${C_DEFAULT}"
        else echo -e "${C_RED}$E${C_DEFAULT}"; fi
    done
    [ -n "$NO_UPDATE_LIST" ] && echo -e "${C_YELLOW}🟡 Nessun aggiornamento: $NO_UPDATE_LIST${C_DEFAULT}"
    [ ${#LXC_SKIPPED[@]} -gt 0 ] && echo -e "⏸️ Spente (non controllate): $SKIPPED_TXT"
    [ -n "$AVVISI" ] && echo -e "${C_RED}💾 Spazio disco:\n${AVVISI}${C_DEFAULT}"
fi
