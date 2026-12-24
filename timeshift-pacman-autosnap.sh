#!/usr/bin/env bash
# =============================================================================
#  timeshift-pacman-autosnap.sh
#
#  Arch Linux'ta pacman, yay veya paru ile yapılan her güncellemeden ÖNCE
#  Timeshift ile otomatik anlık görüntü (snapshot) alır.
#
#  Nasıl çalışır?
#    yay ve paru paket kurmak için arka planda her zaman pacman'i çağırır.
#    Bu yüzden tek bir pacman "PreTransaction" kancası (hook) üçünü de kapsar.
#    Kanca /etc/pacman.d/hooks altına, çalıştırıcı /usr/local/bin altına
#    kurulur; ikisi de hiçbir paket güncellemesiyle ezilmez -> kalıcıdır.
#
#  Kullanım:
#    sudo ./timeshift-pacman-autosnap.sh install [--trigger upgrade|all]
#    sudo ./timeshift-pacman-autosnap.sh uninstall [--purge]
#         ./timeshift-pacman-autosnap.sh status
#
#    --trigger upgrade : yalnızca paket güncellemelerinde (varsayılan)
#    --trigger all     : güncelleme + yeni paket kurma + paket kaldırma
#    --purge           : ayar dosyasını ve durum dizinini de siler
#
#  Kurulumdan sonra:
#    Ayarlar           : /etc/timeshift-autosnap.conf
#    Elle test         : sudo timeshift-autosnap --force
#    Tek seferlik atla : sudo SKIP_AUTOSNAP=1 pacman -Syu
#    Kayıtlar          : journalctl -t timeshift-autosnap
# =============================================================================
set -euo pipefail

# DESTDIR yalnızca test amaçlıdır (dosyaları sahte bir köke kurar).
DESTDIR=${DESTDIR:-}

RUNNER_PATH=/usr/local/bin/timeshift-autosnap
HOOK_PATH=/etc/pacman.d/hooks/00-timeshift-autosnap.hook
CONFIG_PATH=/etc/timeshift-autosnap.conf
STATE_PATH=/var/lib/timeshift-autosnap

c_info=$'\e[1;34m' c_ok=$'\e[1;32m' c_warn=$'\e[1;33m' c_err=$'\e[1;31m' c_off=$'\e[0m'
[[ -t 1 ]] || c_info='' c_ok='' c_warn='' c_err='' c_off=''
info() { printf '%s::%s %s\n' "$c_info" "$c_off" "$*"; }
ok()   { printf '%s==>%s %s\n' "$c_ok" "$c_off" "$*"; }
warn() { printf '%suyarı:%s %s\n' "$c_warn" "$c_off" "$*" >&2; }
die()  { printf '%shata:%s %s\n' "$c_err" "$c_off" "$*" >&2; exit 1; }

usage() { sed -n '/^#  Kullanım:/,/^#  Kurulumdan/p' "$0" | sed '$d; s/^#//'; }

# -----------------------------------------------------------------------------
#  Kanca tarafından çalıştırılan betik (/usr/local/bin/timeshift-autosnap)
# -----------------------------------------------------------------------------
write_runner() {
	cat >"$1" <<'RUNNER'
#!/usr/bin/env bash
# timeshift-autosnap — pacman PreTransaction kancası tarafından çağrılır.
# timeshift-pacman-autosnap.sh tarafından kurulmuştur. Ayarlar: /etc/timeshift-autosnap.conf
set -uo pipefail

CONFIG=${TSA_CONFIG:-/etc/timeshift-autosnap.conf}
STATE_DIR=${TSA_STATE_DIR:-/var/lib/timeshift-autosnap}
TIMESHIFT=${TSA_TIMESHIFT:-/usr/bin/timeshift}
MARKER='[pacman-autosnap]'

# Varsayılanlar (ayar dosyası bunları ezer)
ENABLED=true
MAX_SNAPSHOTS=5
MIN_INTERVAL_MINUTES=10
ABORT_ON_FAIL=false
TAGS=O
QUIET=true

# shellcheck source=/dev/null
[[ -r $CONFIG ]] && . "$CONFIG"
[[ $MAX_SNAPSHOTS =~ ^[0-9]+$ ]] || MAX_SNAPSHOTS=5
[[ $MIN_INTERVAL_MINUTES =~ ^[0-9]+$ ]] || MIN_INTERVAL_MINUTES=10
[[ $TAGS =~ ^[OBHDWM]+$ ]] || TAGS=O

FORCE=false
[[ ${1:-} == --force ]] && FORCE=true

log() {
	printf ':: timeshift-autosnap: %s\n' "$*"
	logger -t timeshift-autosnap -- "$*" 2>/dev/null || true
}
skip() { log "atlandı: $*"; exit 0; }
fail() {
	log "HATA: $*"
	if [[ $ABORT_ON_FAIL == true ]]; then
		log "ABORT_ON_FAIL=true -> paket işlemi iptal ediliyor"
		exit 1
	fi
	log "paket işlemi anlık görüntü ALINMADAN devam ediyor"
	exit 0
}

# NeedsTargets: pacman işlem görecek paketlerin listesini stdin'den verir.
targets=()
[[ -t 0 ]] || mapfile -t targets

[[ $ENABLED == true ]] || skip "ENABLED=$ENABLED ($CONFIG)"
[[ -z ${SKIP_AUTOSNAP:-} ]] || skip "SKIP_AUTOSNAP ortam değişkeni ayarlı"
[[ -x $TIMESHIFT ]] || skip "timeshift bulunamadı ($TIMESHIFT)"

# Süreç ağacında yukarı çıkarak pacman'i çağıran AUR yardımcısını bul.
# Çıktı: "<ad> <pid>:<başlangıç-zamanı>"  (pid tekrar kullanımına karşı güvenli kimlik)
find_helper() {
	local pid=$PPID comm ppid
	while [[ $pid =~ ^[0-9]+$ ]] && ((pid > 1)); do
		comm=$(</proc/"$pid"/comm) 2>/dev/null || return 1
		case $comm in
		yay | paru | pikaur | trizen)
			printf '%s %s:%s\n' "$comm" "$pid" "$(awk '{print $22}' /proc/"$pid"/stat 2>/dev/null)"
			return 0
			;;
		esac
		ppid=$(awk '/^PPid:/ {print $2}' /proc/"$pid"/status 2>/dev/null) || return 1
		pid=$ppid
	done
	return 1
}

mkdir -p "$STATE_DIR" 2>/dev/null || fail "durum dizini oluşturulamadı: $STATE_DIR"
exec 9>"$STATE_DIR/lock" || fail "kilit dosyası açılamadı: $STATE_DIR/lock"
flock -w 900 9 || fail "kilit alınamadı (başka bir anlık görüntü sürüyor olabilir)"

helper_name=pacman helper_id=
if h=$(find_helper); then
	helper_name=${h%% *}
	helper_id=${h#* }
fi

if [[ $FORCE != true ]]; then
	# yay/paru tek oturumda pacman'i birden çok kez çağırır (repo + her AUR paketi).
	# Aynı oturum için yalnızca ilk çağrıda anlık görüntü alınır.
	if [[ -n $helper_id && -r $STATE_DIR/last-helper ]] &&
		[[ $(<"$STATE_DIR/last-helper") == "$helper_id" ]]; then
		skip "bu $helper_name oturumu için anlık görüntü zaten alındı"
	fi
	if ((MIN_INTERVAL_MINUTES > 0)) && [[ -e $STATE_DIR/last-snapshot ]]; then
		age=$(($(date +%s) - $(stat -c %Y "$STATE_DIR/last-snapshot")))
		if ((age >= 0 && age < MIN_INTERVAL_MINUTES * 60)); then
			skip "son anlık görüntü $((age / 60)) dk önce alındı (MIN_INTERVAL_MINUTES=$MIN_INTERVAL_MINUTES)"
		fi
	fi
fi

# Açıklama: "[pacman-autosnap] yay öncesi: linux systemd mesa ... (+12)"
summary=
if ((${#targets[@]} > 0)); then
	summary=" ${targets[*]:0:5}"
	((${#targets[@]} > 5)) && summary+=" (+$((${#targets[@]} - 5)))"
fi
comment="$MARKER $helper_name öncesi:${summary:- elle}"

args=(--create --scripted --comments "$comment" --tags "$TAGS")
[[ $QUIET == true ]] && args+=(--quiet)

log "anlık görüntü alınıyor -> $comment"
"$TIMESHIFT" "${args[@]}" || fail "timeshift --create başarısız oldu (timeshift yapılandırıldı mı?)"
touch "$STATE_DIR/last-snapshot"
if [[ -n $helper_id ]]; then
	printf '%s\n' "$helper_id" >"$STATE_DIR/last-helper"
else
	rm -f "$STATE_DIR/last-helper"
fi
log "anlık görüntü tamam"

# Yalnızca bu betiğin oluşturduğu (MARKER içeren) eski görüntüleri temizle.
if ((MAX_SNAPSHOTS > 0)); then
	mapfile -t ours < <(
		"$TIMESHIFT" --list --scripted 2>/dev/null |
			awk -v m="$MARKER" 'index($0, m) && match($0, /[0-9]{4}-[0-9]{2}-[0-9]{2}_[0-9]{2}-[0-9]{2}-[0-9]{2}/) {
				print substr($0, RSTART, RLENGTH)
			}' | sort -u
	)
	excess=$((${#ours[@]} - MAX_SNAPSHOTS))
	for ((i = 0; i < excess; i++)); do
		log "eski anlık görüntü siliniyor: ${ours[i]} (MAX_SNAPSHOTS=$MAX_SNAPSHOTS)"
		"$TIMESHIFT" --delete --snapshot "${ours[i]}" --scripted --yes >/dev/null ||
			log "uyarı: ${ours[i]} silinemedi"
	done
fi
exit 0
RUNNER
}

# -----------------------------------------------------------------------------
#  pacman kancası
# -----------------------------------------------------------------------------
write_hook() {
	local file=$1 trigger=$2 ops
	if [[ $trigger == all ]]; then
		ops=$'Operation = Upgrade\nOperation = Install\nOperation = Remove'
	else
		ops='Operation = Upgrade'
	fi
	cat >"$file" <<HOOK
# timeshift-pacman-autosnap.sh tarafından kurulmuştur.
# pacman, yay ve paru (hepsi pacman'i kullanır) için işlem öncesi Timeshift anlık görüntüsü.
[Trigger]
$ops
Type = Package
Target = *

[Action]
Description = Timeshift ile güncelleme öncesi anlık görüntü alınıyor...
Depends = timeshift
When = PreTransaction
Exec = $RUNNER_PATH
NeedsTargets
AbortOnFail
HOOK
}

write_config() {
	cat >"$1" <<'CONF'
# /etc/timeshift-autosnap.conf — timeshift-autosnap ayarları
# Bu dosya yeniden kurulumda korunur.

# false yapılırsa otomatik anlık görüntü tamamen devre dışı kalır.
ENABLED=true

# Bu betiğin oluşturduğu en fazla kaç anlık görüntü tutulsun (0 = sınırsız).
# Timeshift'in kendi zamanlanmış görüntülerine dokunulmaz.
MAX_SNAPSHOTS=5

# Son anlık görüntüden bu kadar dakika geçmeden yenisi alınmaz (0 = kapalı).
# (Aynı yay/paru oturumu içinde zaten yalnızca bir kez alınır.)
MIN_INTERVAL_MINUTES=10

# true: anlık görüntü alınamazsa pacman işlemi iptal edilir.
# false: uyarı verilir, güncelleme devam eder.
ABORT_ON_FAIL=false

# Timeshift etiketi: O=ondemand, B=boot, H=hourly, D=daily, W=weekly, M=monthly
TAGS=O

# true: rsync çıktısını gizle.
QUIET=true
CONF
}

# -----------------------------------------------------------------------------
#  Komutlar
# -----------------------------------------------------------------------------
need_root() {
	[[ -n $DESTDIR || $EUID -eq 0 ]] && return 0
	info "root yetkisi gerekiyor, sudo ile yeniden çalıştırılıyor..."
	exec sudo -- bash "$(readlink -f "$0")" "$@"
}

preflight() {
	[[ -n $DESTDIR ]] && return 0
	[[ -f /etc/arch-release ]] || command -v pacman >/dev/null || die "bu betik Arch Linux (pacman) içindir"
	if ! command -v timeshift >/dev/null; then
		die "timeshift kurulu değil. Önce kurun:  sudo pacman -S timeshift"
	fi
	if [[ ! -s /etc/timeshift/timeshift.json ]] ||
		grep -Eq '"backup_device_uuid"[[:space:]]*:[[:space:]]*""' /etc/timeshift/timeshift.json; then
		warn "Timeshift henüz yapılandırılmamış görünüyor (yedek diski seçilmemiş)."
		warn "Önce 'sudo timeshift-gtk' veya 'sudo timeshift --snapshot-device /dev/XXX --create' ile ayarlayın."
	fi
	if pacman -Qq timeshift-autosnap &>/dev/null; then
		warn "AUR 'timeshift-autosnap' paketi kurulu; iki kez anlık görüntü alınır."
		warn "Kaldırmanız önerilir:  sudo pacman -R timeshift-autosnap"
	fi
	local f
	for f in /etc/pacman.d/hooks/*.hook /usr/share/libalpm/hooks/*.hook; do
		[[ -e $f && $f != "$HOOK_PATH" ]] || continue
		if grep -q 'timeshift' "$f" 2>/dev/null; then
			warn "Timeshift kullanan başka bir kanca bulundu: $f"
		fi
	done
}

cmd_install() {
	local trigger=upgrade
	while (($#)); do
		case $1 in
		--trigger)
			(($# >= 2)) || die "--trigger bir değer ister (upgrade|all)"
			trigger=$2
			shift 2
			;;
		--trigger=*)
			trigger=${1#*=}
			shift
			;;
		*) die "bilinmeyen seçenek: $1" ;;
		esac
	done
	[[ $trigger == upgrade || $trigger == all ]] || die "--trigger 'upgrade' veya 'all' olmalı"

	preflight

	install -d -m 755 "$DESTDIR${HOOK_PATH%/*}" "$DESTDIR${RUNNER_PATH%/*}" "$DESTDIR$STATE_PATH"

	TMP_FILE=$(mktemp)
	trap 'rm -f "$TMP_FILE"' EXIT
	local tmp=$TMP_FILE

	write_runner "$tmp"
	bash -n "$tmp" || die "çalıştırıcı betikte sözdizimi hatası"
	install -m 755 "$tmp" "$DESTDIR$RUNNER_PATH"
	ok "çalıştırıcı kuruldu : $RUNNER_PATH"

	write_hook "$tmp" "$trigger"
	install -m 644 "$tmp" "$DESTDIR$HOOK_PATH"
	ok "pacman kancası      : $HOOK_PATH  (tetikleyici: $trigger)"

	if [[ -e $DESTDIR$CONFIG_PATH ]]; then
		ok "ayar dosyası korundu: $CONFIG_PATH"
	else
		write_config "$tmp"
		install -m 644 "$tmp" "$DESTDIR$CONFIG_PATH"
		ok "ayar dosyası        : $CONFIG_PATH"
	fi

	echo
	info "Kurulum tamam. Artık her 'pacman -Syu', 'yay' ve 'paru' güncellemesinden önce"
	info "Timeshift otomatik anlık görüntü alacak."
	info "Elle denemek için:  sudo timeshift-autosnap --force"
}

cmd_uninstall() {
	local purge=false
	[[ ${1:-} == --purge ]] && purge=true
	rm -f "$DESTDIR$HOOK_PATH" && ok "kaldırıldı: $HOOK_PATH"
	rm -f "$DESTDIR$RUNNER_PATH" && ok "kaldırıldı: $RUNNER_PATH"
	if [[ $purge == true ]]; then
		rm -f "$DESTDIR$CONFIG_PATH" && ok "kaldırıldı: $CONFIG_PATH"
		rm -rf "$DESTDIR$STATE_PATH" && ok "kaldırıldı: $STATE_PATH"
	else
		info "ayar dosyası bırakıldı: $CONFIG_PATH  (silmek için: uninstall --purge)"
	fi
	info "Alınmış anlık görüntüler silinmedi; 'sudo timeshift --list' ile görebilirsiniz."
}

cmd_status() {
	local f
	for f in "$HOOK_PATH" "$RUNNER_PATH" "$CONFIG_PATH"; do
		if [[ -e $DESTDIR$f ]]; then ok "var : $f"; else warn "yok : $f"; fi
	done
	if [[ -e $DESTDIR$HOOK_PATH ]]; then
		info "tetikleyiciler: $(grep -oP '^Operation = \K\w+' "$DESTDIR$HOOK_PATH" | paste -sd, -)"
	fi
	if [[ -r $DESTDIR$CONFIG_PATH ]]; then
		info "ayarlar: $(LC_ALL=C grep -E '^[A-Z_]+=' "$DESTDIR$CONFIG_PATH" | paste -sd' ' -)"
	fi
	if [[ -e $DESTDIR$STATE_PATH/last-snapshot ]]; then
		info "son otomatik anlık görüntü: $(date -r "$DESTDIR$STATE_PATH/last-snapshot" '+%F %T')"
	else
		info "henüz otomatik anlık görüntü alınmadı"
	fi
	if [[ -z $DESTDIR && $EUID -eq 0 ]] && command -v timeshift >/dev/null; then
		echo
		info "bu betiğin aldığı anlık görüntüler:"
		timeshift --list --scripted 2>/dev/null | grep -F '[pacman-autosnap]' || echo "   (yok)"
	else
		info "anlık görüntü listesi için:  sudo $0 status"
	fi
}

main() {
	local cmd=${1:-}
	(($#)) && shift
	case $cmd in
	install)
		need_root install "$@"
		cmd_install "$@"
		;;
	uninstall | remove)
		need_root uninstall "$@"
		cmd_uninstall "$@"
		;;
	status) cmd_status ;;
	-h | --help | help | '') usage ;;
	*)
		usage
		die "bilinmeyen komut: $cmd"
		;;
	esac
}

main "$@"
