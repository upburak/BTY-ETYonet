#!/bin/sh
# Tahtada çalıştırılır:  sudo sh tahta-kurulum.sh
# Tekrar çalıştırmak güvenlidir: eksik/bozulan kurulum ve ayarları onarır.
# SSH sunucusunu kurar, giriş ekranında ve kullanıcı listelerinde GÖRÜNMEYEN (sistem hesabı) "tahtayonetici" hesabını açar,
# yalnızca yönetici bilgisayarın anahtarıyla girişe ve iki komuta (userdel, apt-get install) izin verir.
set -e
[ "$(id -u)" = 0 ] || { echo "sudo ile çalıştırın: sudo sh $0"; exit 1; }

K=tahtayonetici
# Kurulum betiğinde her değişiklikte aşağıdaki sayıyı ARTIRIN: USB'den güncelleme yalnızca daha büyük sürümü kabul eder (satırda başka yazı olmasın).
TAHTA_SURUM=2026122505
HOME_K=/var/lib/$K   # /home dışında: giriş ekranında çıkmaz, /home sıfırlanırsa etkilenmez
PUB='ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIIMOAfT9QUlK6Qdbqmd4Pj/4oEGFcaoKFkKkounU57x2 tahta-yonetici'

apt-get update
apt-get install -y openssh-server
apt-get install -y python3-gi gir1.2-gtk-3.0 || echo "UYARI: python3-gi/GTK kurulamadı, tahta ajanı çalışmayabilir."

# Sistem hesabı (UID < 1000): giriş ekranında ve kullanıcı listelerinde görünmez
if ! id "$K" >/dev/null 2>&1; then
  useradd --system --create-home --home-dir "$HOME_K" --shell /bin/bash "$K"
elif [ "$(id -u "$K")" -ge 1000 ]; then
  # Eski kurulumdan kalan görünür hesabı sistem hesabına çevir (oturumu açık değilse)
  if pgrep -u "$K" >/dev/null 2>&1; then
    echo "UYARI: $K hesabı şu an kullanımda, görünmez yapılamadı. Betiği biraz sonra tekrar çalıştırın."
  else
    yeni=999
    while [ "$yeni" -ge 100 ] && { getent passwd "$yeni" >/dev/null || getent group "$yeni" >/dev/null; }; do
      yeni=$((yeni - 1))
    done
    if [ "$yeni" -ge 100 ] && groupmod -g "$yeni" "$K" && usermod -u "$yeni" -g "$yeni" -d "$HOME_K" -m "$K"; then
      chown -R "$K:$K" "$HOME_K"
    else
      echo "UYARI: $K hesabı görünmez yapılamadı (çalışmaya devam eder, listede görünür)."
    fi
  fi
fi
usermod -p '*' "$K"   # parola ile giriş kapalı, yalnızca anahtar

install -d -m 700 -o "$K" -g "$K" "$HOME_K/.ssh"
echo "$PUB" > "$HOME_K/.ssh/authorized_keys"
chown "$K:$K" "$HOME_K/.ssh/authorized_keys"
chmod 600 "$HOME_K/.ssh/authorized_keys"

# Anahtarı ayrıca /home DIŞINDA tut: tahta açılışta ev dizinlerini sıfırlıyorsa giriş kaybolmasın
install -d -m 755 /etc/ssh/tahta-anahtar
echo "$PUB" > "/etc/ssh/tahta-anahtar/$K"
chmod 644 "/etc/ssh/tahta-anahtar/$K"
install -d /etc/ssh/sshd_config.d
printf 'AuthorizedKeysFile .ssh/authorized_keys /etc/ssh/tahta-anahtar/%%u\n' > /etc/ssh/sshd_config.d/tahta-yonetici.conf
# Ayar bozuksa geri al: yoksa SSH bir sonraki açılışta hiç başlamaz
/usr/sbin/sshd -t || { rm -f /etc/ssh/sshd_config.d/tahta-yonetici.conf; echo "sshd ayarı geçersiz, geri alındı"; exit 1; }

# Zamanlı oturum kapatma / kapanış yardımcısı (root'a ait; yönetici yalnızca "uygula"yı çalıştırabilir)
cat > /usr/local/sbin/tahta-zamanla <<'ZAMANLA_SON'
#!/bin/sh
# uygula: stdin'den GUNLER/UYAR/KAPAT/POWEROFF/MUAF alır, systemd zamanlayıcılarını yazar.
# uyar|kapat: zamanlayıcıların çağırdığı eylemler (muaf olmayan masaüstü oturumları).
D=/etc/systemd/system
C=/etc/tahta-zamanla.conf
G='(Mon|Tue|Wed|Thu|Fri|Sat|Sun)'
T='([01][0-9]|2[0-3]):[0-5][0-9]'
oturumlar() {
  # Muaf listesi okunamazsa hiçbir oturuma dokunma (yetkili hesap yanlışlıkla atılmasın)
  MUAF=$(sed -n 's/^MUAF=//p' "$C" 2>/dev/null) || exit 1
  [ -r "$C" ] || { echo "ayar dosyası yok: $C" >&2; exit 1; }
  loginctl list-sessions --no-legend | while read -r id uid user _; do
    [ "$(loginctl show-session "$id" -p Class --value)" = user ] || continue
    case "$(loginctl show-session "$id" -p Type --value)" in x11|wayland) ;; *) continue ;; esac
    case ",$MUAF," in *",$user,"*) continue ;; esac
    echo "$id $uid $user"
  done
}
vakti() { # zamanlayıcı şu an gerçekten vaktinde mi (en çok 10 dk geç)? Saat ileri alınınca systemd kaçmış saati hemen çalıştırır
  simdi=$(date +%H:%M | awk -F: '{print $1 * 60 + $2}')
  for t in $(sed -n 's/^OnCalendar=.* \([0-9:]*\):00$/\1/p' "$D/tahta-$1.timer"); do
    f=$(( simdi - $(echo "$t" | awk -F: '{print $1 * 60 + $2}') ))
    [ "$f" -ge 0 ] && [ "$f" -le 10 ] && return 0
  done
  echo "vakti değil, atlandı: tahta-$1 (saat değişmiş olabilir)"
  return 1
}
birim() { # ad  saatler  komut
  [ -n "$2" ] || return 0
  printf '[Unit]\nDescription=Tahta %s\n[Service]\nType=oneshot\nExecStart=%s\n' "$1" "$3" > "$D/tahta-$1.service"
  { printf '[Unit]\nDescription=Tahta %s\n[Timer]\n' "$1"
    for t in $(echo "$2" | tr , ' '); do echo "OnCalendar=$GUNLER $t:00"; done
    printf '[Install]\nWantedBy=timers.target\n'; } > "$D/tahta-$1.timer"
  systemctl enable "tahta-$1.timer" >/dev/null 2>&1 && systemctl restart "tahta-$1.timer" \
    && systemctl is-active --quiet "tahta-$1.timer" || { echo "HATA: tahta-$1.timer çalıştırılamadı"; exit 1; }
}
case "$1" in
  uyar)
    vakti uyar || exit 0
    # Kapatmaya kalan süre = sıradaki "oturum kapatma" zamanlayıcısı; okunamazsa 2 dk varsay
    s=$(systemctl show tahta-oturum.timer -p NextElapseUSecRealtime --value 2>/dev/null)
    son=; [ -n "$s" ] && son=$(date -d "$s" +%s 2>/dev/null)
    case "$son" in ''|*[!0-9]*) son=0 ;; esac
    [ "$son" -gt "$(date +%s)" ] || son=$(( $(date +%s) + 120 ))
    oturumlar | while read -r id uid user; do
      e=
      for p in $(pgrep -u "$user"); do  # ekran değişkenlerini oturumdaki bir süreçten al
        e=$( { tr '\0' '\n' < "/proc/$p/environ"; } 2>/dev/null | LC_ALL=C grep -E '^(DISPLAY|WAYLAND_DISPLAY|XAUTHORITY)=')
        [ -n "$e" ] && break
      done
      [ -n "$e" ] || e=DISPLAY=:0
      # Geri sayım penceresi zamanlayıcı hizmetinden bağımsız çalışır (hizmet bitince öldürülmesin).
      # systemd-run yoksa ya da başarısızsa eski küçük bildirime düşer.
      # shellcheck disable=SC2086
      systemd-run --quiet --no-block --collect runuser -u "$user" -- env $e \
        DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$uid/bus" XDG_RUNTIME_DIR="/run/user/$uid" \
        /usr/local/sbin/tahta-zamanla geri-sayim "$son" </dev/null >/dev/null 2>&1 \
      || runuser -u "$user" -- env DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$uid/bus" \
        notify-send -u critical -t 90000 "Oturum kapanacak" \
        "Birkaç dakika içinde oturumunuz kapatılacak. Çalışmanızı kaydedin." </dev/null
    done ;;
  geri-sayim)
    # Kullanıcının ekranında çalışır: kapatma anına kadar geri sayan, kapatılsa da yeniden açılan pencere.
    # Yöntemler sırayla denenir: python3 (kendi penceremiz: çarpısız, hep üstte) -> yad -> zenity -> büyük bildirim.
    son=$2
    case "$son" in ''|*[!0-9]*) exit 1 ;; esac
    ilk=$(date +%s); toplam=$((son - ilk)); [ "$toplam" -gt 0 ] || exit 0
    akis() { # pencereye saniyede bir kalan süreyi ve yüzdeyi yazar; pencere kapanınca yazma hatasıyla durur
      while n=$(date +%s); [ "$n" -lt "$son" ]; do
        k=$((son - n))
        printf '# Oturumunuz kapatılacak. Çalışmanızı kaydedin.   Kalan süre: %02d:%02d\n' $((k / 60)) $((k % 60))
        printf '%d\n' $(( (n - ilk) * 100 / toplam ))
        sleep 1
      done
      echo 100
    }
    yad_pencere() { akis | yad --progress --title="Oturum kapanacak" --width=560 --center --on-top \
      --undecorated --no-buttons --fixed --skip-taskbar --auto-close; }
    zenity_pencere() { akis | zenity --progress --title="Oturum kapanacak" --width=560 --no-cancel --auto-close; }
    bildirim() { k=$(( (son - $(date +%s)) / 60 + 1 ))
      notify-send -u critical -t 55000 "Oturum kapanacak" "$k dakika içinde oturumunuz kapatılacak. Çalışmanızı kaydedin."
      sleep 60; }
    python_pencere() { python3 /usr/local/sbin/tahta-geri-sayim.py "$son"; }
    for y in python3 yad zenity notify-send; do
      command -v "$y" >/dev/null 2>&1 || continue
      while [ "$(date +%s)" -lt "$son" ]; do
        t0=$(date +%s)
        case "$y" in python3) python_pencere ;; yad) yad_pencere ;; zenity) zenity_pencere ;; *) bildirim ;; esac
        # 2 sn'den kısa sürdüyse bu yöntem çalışmıyor (seçenek desteklenmiyor): sıradakine geç
        [ $(( $(date +%s) - t0 )) -ge 2 ] || break
      done
      [ "$(date +%s)" -lt "$son" ] || break
    done ;;
  aksam)
    vakti kapat || exit 0
    systemctl poweroff ;;
  kapat)
    vakti oturum || exit 0
    oturumlar | while read -r id _; do loginctl terminate-session "$id"; done ;;
  uygula)
    GUNLER=; UYAR=; KAPAT=; POWEROFF=; MUAF=; BITIS=; KALDIR=
    while IFS='=' read -r k v; do
      case "$k" in
        KALDIR) KALDIR=1 ;;
        GUNLER) echo "$v" | LC_ALL=C grep -Eq "^$G(\.\.$G|(,$G)*)\$" || { echo "geçersiz gün"; exit 1; }; GUNLER=$v ;;
        UYAR) printf '%s\n' "$v" | LC_ALL=C grep -Eq "^$T(,$T)*\$" || { echo "geçersiz saat"; exit 1; }; UYAR=$v ;;
        KAPAT) printf '%s\n' "$v" | LC_ALL=C grep -Eq "^$T(,$T)*\$" || { echo "geçersiz saat"; exit 1; }; KAPAT=$v ;;
        BITIS) [ -z "$v" ] || printf '%s\n' "$v" | LC_ALL=C grep -Eq "^$T(,$T)*\$" || { echo "geçersiz saat"; exit 1; }; BITIS=$v ;;
        POWEROFF) [ -z "$v" ] || printf '%s\n' "$v" | LC_ALL=C grep -Eq "^$T\$" || { echo "geçersiz saat"; exit 1; }; POWEROFF=$v ;;
        MUAF) [ -z "$v" ] || printf '%s\n' "$v" | LC_ALL=C grep -Eq '^[A-Za-z0-9_.][A-Za-z0-9_.-]*(,[A-Za-z0-9_.][A-Za-z0-9_.-]*)*$' || { echo "geçersiz hesap: $v"; exit 1; }; MUAF=$v ;;
        "") ;;
        *) echo "bilinmeyen alan"; exit 1 ;;
      esac
    done
    # Her şey doğrulanmadan eski programa dokunma
    [ -n "$KALDIR" ] || { [ -n "$GUNLER" ] && [ -n "$UYAR" ] && [ -n "$KAPAT" ] || { echo "eksik ayar"; exit 1; }; }
    for a in uyar oturum kapat; do
      systemctl disable --now "tahta-$a.timer" >/dev/null 2>&1; rm -f "$D/tahta-$a.timer" "$D/tahta-$a.service"
    done
    if [ -z "$KALDIR" ]; then
      printf 'MUAF=%s\nBITIS=%s\nGUNLER=%s\n' "$MUAF" "$BITIS" "$GUNLER" > "$C"  # tahta ajanı da okur
      systemctl daemon-reload
      birim uyar "$UYAR" "/usr/local/sbin/tahta-zamanla uyar"
      birim oturum "$KAPAT" "/usr/local/sbin/tahta-zamanla kapat"
      birim kapat "$POWEROFF" "/usr/local/sbin/tahta-zamanla aksam"
    else
      rm -f "$C"
    fi
    systemctl daemon-reload
    echo "zamanlayıcılar:"; systemctl list-timers 'tahta-*' --no-legend ;;
  *) echo "kullanım: tahta-zamanla uygula|uyar|kapat|geri-sayim"; exit 2 ;;
esac
ZAMANLA_SON
chmod 755 /usr/local/sbin/tahta-zamanla
# Önceden kurulmuş akşam kapanışı da vakit denetiminden geçsin
if [ -f /etc/systemd/system/tahta-kapat.service ]; then
  sed -i 's#^ExecStart=/usr/bin/systemctl poweroff$#ExecStart=/usr/local/sbin/tahta-zamanla aksam#' /etc/systemd/system/tahta-kapat.service
fi

# Geri sayım penceresi (tahta-zamanla geri-sayim çağırır): çarpısız, hep üstte, kapatılamaz; süre bitince kendi kapanır.
# GTK3 (python3-gi) denenir, yoksa Tk; ikisi de yoksa 3 koduyla çıkar ve çağıran sıradaki yönteme geçer.
cat > /usr/local/sbin/tahta-geri-sayim.py <<'GERI_SON'
#!/usr/bin/env python3
import os, sys, time

try:
    son = int(sys.argv[1])
except (IndexError, ValueError):
    sys.exit(2)
ilk = time.time()
toplam = max(1.0, son - ilk)
YAZI = "Oturumunuz kapatılacak.\nÇalışmanızı kaydedin."
SAG, ARA = 16, 4  # sağ altta, tahta ajanının kartının hemen üstünde
DIZIN = os.environ.get("XDG_RUNTIME_DIR", "/tmp")


def alt_kenar(ekran_alti):
    """Ajan kartının üst kenarı (kart yerini tahta-ajan-yer dosyasına yazar); ajan çalışmıyorsa kart kadar boşluk bırakılır."""
    try:
        y = int(open(os.path.join(DIZIN, "tahta-ajan-yer")).read())
        if ekran_alti // 2 < y <= ekran_alti:
            return y - ARA
    except (OSError, ValueError):
        pass
    return ekran_alti - 62 - ARA


def yerini_yaz(y):
    """Ajanın uyarı balonu bu pencerenin üstünde çıksın."""
    try:
        with open(os.path.join(DIZIN, "tahta-geri-sayim-yer"), "w") as f:
            f.write("%d %d" % (son, y))
    except OSError:
        pass


os.environ.setdefault("GDK_BACKEND", "x11,wayland")  # Wayland'de pencere köşeye konamaz, önce x11


def sure(k):
    return "%02d:%02d" % (k // 60, k % 60)


def gtk():
    import gi
    gi.require_version("Gtk", "3.0")
    from gi.repository import Gtk, Gdk, GLib
    css = Gtk.CssProvider()
    css.load_from_data(b"""
        window { background-color: #111827; border: 2px solid #f59e0b; }
        label { color: #ffffff; }
        label.yazi { font-size: 13px; }
        label.sure { color: #fbbf24; font-size: 30px; font-weight: bold; }
        progressbar trough { background-color: #374151; min-height: 6px; border: none; }
        progressbar progress { background-color: #f59e0b; min-height: 6px; border: none; }
    """)
    Gtk.StyleContext.add_provider_for_screen(Gdk.Screen.get_default(), css, Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION)
    pen = Gtk.Window(title="Oturum kapanacak")
    pen.set_decorated(False)  # çarpı yok
    pen.set_keep_above(True)
    pen.set_resizable(False)
    pen.set_skip_taskbar_hint(True)
    pen.set_accept_focus(False)  # yazı yazan öğretmenin elinden klavyeyi almasın
    pen.stick()
    pen.connect("delete-event", lambda *a: True)  # Alt+F4 vb. ile kapatılamaz
    kutu = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=4)
    kutu.set_border_width(10)
    yazi = Gtk.Label(label=YAZI)
    yazi.get_style_context().add_class("yazi")
    say = Gtk.Label()
    say.get_style_context().add_class("sure")
    cubuk = Gtk.ProgressBar()
    kutu.pack_start(yazi, False, False, 0)
    kutu.pack_start(say, True, True, 0)
    kutu.pack_start(cubuk, False, False, 0)
    pen.add(kutu)

    def tik():
        k = int(son - time.time())
        if k <= 0:
            Gtk.main_quit()
            return False
        say.set_text(sure(k))
        cubuk.set_fraction(min(1.0, (time.time() - ilk) / toplam))
        return True

    def konumla(*_):
        e = Gdk.Display.get_default()
        a = (e.get_primary_monitor() or e.get_monitor(0)).get_workarea()
        g, y = pen.get_size()
        ust = alt_kenar(a.y + a.height) - y
        pen.move(a.x + a.width - g - SAG, ust)
        yerini_yaz(ust)

    tik()
    GLib.timeout_add(1000, tik)
    pen.connect("size-allocate", lambda *a: GLib.idle_add(konumla))
    pen.show_all()
    Gtk.main()


def tk():
    import tkinter as tkk
    r = tkk.Tk()
    r.overrideredirect(True)  # çarpı yok
    r.attributes("-topmost", True)
    g, y = 240, 125
    ust = alt_kenar(r.winfo_screenheight()) - y
    r.geometry("%dx%d+%d+%d" % (g, y, r.winfo_screenwidth() - g - SAG, ust))
    yerini_yaz(ust)
    r.configure(bg="#111827", highlightbackground="#f59e0b", highlightcolor="#f59e0b", highlightthickness=3)
    tkk.Label(r, text=YAZI, font=("sans", 10), fg="#ffffff", bg="#111827").pack(pady=(8, 0))
    say = tkk.Label(r, font=("sans", 22, "bold"), fg="#fbbf24", bg="#111827")
    say.pack(expand=True)
    cv = tkk.Canvas(r, height=6, bg="#374151", highlightthickness=0)
    cv.pack(fill="x", padx=10, pady=(0, 10))
    dolu = cv.create_rectangle(0, 0, 0, 6, fill="#f59e0b", width=0)

    def tik():
        k = int(son - time.time())
        if k <= 0:
            r.destroy()
            return
        say.config(text=sure(k))
        cv.coords(dolu, 0, 0, cv.winfo_width() * min(1.0, (time.time() - ilk) / toplam), 6)
        r.lift()
        r.after(1000, tik)

    tik()
    r.mainloop()


for yontem in (gtk, tk):
    try:
        yontem()
        sys.exit(0)
    except SystemExit:
        raise
    except Exception:
        continue
sys.exit(3)
GERI_SON
chmod 755 /usr/local/sbin/tahta-geri-sayim.py

# Tahta ajanı: her masaüstü oturumu açılışında başlar, sağ altta ders bitimine kalan süreyi ve düğmeleri gösterir.
cat > /usr/local/sbin/tahta-ajan.py <<'AJAN_SON'
#!/usr/bin/env python3
# Tahta ajanı: her masaüstü oturumunda sağ altta ders bitimine kalan süreyi gösterir.
# Saate dokununca Çıkış (herkes) ile Yeniden başlat/Kapat (yalnızca muaf hesaplar) düğmeleri açılır.
import datetime, getpass, hashlib, os, shutil, socket, subprocess, sys, time

CONF = "/etc/tahta-zamanla.conf"
IMZACI = "/etc/ssh/tahta-anahtar/imzacilar"
GUNCEL, HATA = "/run/tahta-guncellendi", "/run/tahta-guncelleme-hata"  # tahta-kurulum.sh ve tahta-usb (root) yazar
GUNLER = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]


def ayar_oku():
    a = {}
    try:
        with open(CONF, encoding="utf-8") as f:
            for s in f:
                k, _, v = s.strip().partition("=")
                if k:
                    a[k] = v
    except OSError:
        pass
    return a


def gun_listesi(g):
    if ".." in g:
        x, _, y = g.partition("..")
        if x in GUNLER and y in GUNLER:
            i, j = GUNLER.index(x), GUNLER.index(y)
            return GUNLER[i:j + 1] if i <= j else GUNLER[i:] + GUNLER[:j + 1]
        return []
    return [d for d in g.split(",") if d in GUNLER]


def sonraki_bitis(simdi, gunler, bitis):
    """Bugünün sıradaki ders bitişi (datetime) ya da None."""
    if GUNLER[simdi.weekday()] not in gun_listesi(gunler):
        return None
    for t in sorted(bitis.split(",")):
        try:
            hedef = simdi.replace(hour=int(t[:2]), minute=int(t[3:5]), second=0, microsecond=0)
        except ValueError:
            continue
        if hedef > simdi:
            return hedef
    return None


def dosya_oku(yol):
    try:
        with open(yol, encoding="utf-8") as f:
            return f.read().strip()
    except OSError:
        return ""


def taze_oku(yol):
    """Son bir saat içinde yazılmış bildirim dosyasının içeriği (eski kayıt yeni oturumda yeniden gösterilmesin)."""
    try:
        return dosya_oku(yol) if time.time() - os.path.getmtime(yol) < 3600 else ""
    except OSError:
        return ""


def usb_dogrula(k):
    """USB'deki klasör yönetim anahtarıyla imzalı ve imzadan sonra değişmemiş mi? (imzasız USB'de panel açılmaz)"""
    m, s = os.path.join(k, "imzali", "MANIFEST"), os.path.join(k, "imzali", "MANIFEST.sig")
    try:
        with open(m, "rb") as f:
            if subprocess.run(["ssh-keygen", "-Y", "verify", "-f", IMZACI, "-I", "tahtayonetici", "-n", "tahta-kurulum",
                               "-s", s], stdin=f, capture_output=True, timeout=10).returncode != 0:
                return False
        satirlar = dosya_oku(m).splitlines()
        for satir in satirlar:
            h, _, ad = satir.partition("  ")
            if not ad or ad.startswith("/") or ".." in ad.split("/"):
                return False
            with open(os.path.join(k, ad), "rb") as f:
                if hashlib.sha256(f.read()).hexdigest() != h:
                    return False
        return bool(satirlar)
    except (OSError, subprocess.SubprocessError):
        return False


def panel_ac(k):
    """Yönetim panelini başlatır (zaten çalışıyorsa yalnızca tarayıcıda açar)."""
    try:
        socket.create_connection(("127.0.0.1", 8765), 0.5).close()
        komut, cwd = ["xdg-open", "http://127.0.0.1:8765/"], None
    except OSError:
        komut, cwd = ["python3", os.path.join(k, "baslat.py")], k
        if os.path.exists("/usr/bin/tahta-yonetici"):  # .deb kuruluysa kendini güncelleyen program açılır
            komut = ["/usr/bin/tahta-yonetici", k]
    subprocess.Popen(komut, cwd=cwd, start_new_session=True, stdin=subprocess.DEVNULL,
                     stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def sure_yaz(k):
    return "%d:%02d:%02d" % (k // 3600, k % 3600 // 60, k % 60) if k >= 3600 else "%02d:%02d" % (k // 60, k % 60)


CSS = b"""
window { background: transparent; }
.kart { background-image: linear-gradient(to bottom, rgba(28,48,104,.93), rgba(10,20,52,.96));
        border: 1px solid rgba(160,190,255,.55); border-radius: 12px; }
.et { color: #a9c0ff; font-size: 8pt; }
.sure { color: #ffffff; font-size: 17px; font-weight: bold; }
.bal { border-radius: 12px; padding: 12px; }
.bal label { color: #ffffff; font-size: 12px; }
.bal .bas { color: #fcd34d; font-weight: bold; font-size: 13px; }
button.d { min-width: 30px; min-height: 30px; padding: 0; border-radius: 50%; color: #ffffff;
           border: 1px solid rgba(255,255,255,.7); box-shadow: none; text-shadow: none; }
button.m { background-image: linear-gradient(to bottom, #5ea8ff, #1e6df0); }
button.p { background-image: linear-gradient(to bottom, #b58cff, #7a45e6); }
button.k { background-image: linear-gradient(to bottom, #ff7a70, #e5322a); }
"""


def main():
    import gi
    gi.require_version("Gtk", "3.0")
    from gi.repository import Gtk, Gdk, GLib, Gio, Pango

    # Ekran başına tek ajan. Dosya kilidi yetmiyor: XDG_RUNTIME_DIR oturumdan oturuma değişince iki ajan birden açılabiliyor.
    # Soyut soket adı tüm tahtada ortaktır, süreç bitince kendiliğinden boşalır. Kullanıcı numarası, çıkmış birinden
    # kalan sürecin sonraki kullanıcının sayacını engellememesi içindir.
    kilit = socket.socket(socket.AF_UNIX)
    try:
        kilit.bind("\0tahta-ajan-%d%s" % (os.getuid(), os.environ.get("DISPLAY", ":0").split(".")[0]))
    except OSError:
        return 0  # bu ekranda zaten çalışıyor
    calisma = "/run/user/%d" % os.getuid()
    if os.path.isdir(calisma):
        os.environ.setdefault("XDG_RUNTIME_DIR", calisma)

    css = Gtk.CssProvider()
    css.load_from_data(CSS)
    Gtk.StyleContext.add_provider_for_screen(Gdk.Screen.get_default(), css, Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION)
    ekran = Gdk.Display.get_default()

    def alan_oku():
        # Çalışma alanı (paneller düşülmüş). Panel oturum açılışından SONRA gelebilir; bu yüzden her seferinde yeniden okunur.
        return (ekran.get_primary_monitor() or ekran.get_monitor(0)).get_workarea()

    muaf = getpass.getuser() in ayar_oku().get("MUAF", "").split(",")

    def pencere():
        w = Gtk.Window()
        w.set_decorated(False)
        w.set_resizable(False)
        w.set_keep_above(True)
        w.set_skip_taskbar_hint(True)
        w.set_accept_focus(False)
        w.set_type_hint(Gdk.WindowTypeHint.DOCK)
        w.stick()
        w.set_app_paintable(True)
        w.set_visual(w.get_screen().get_rgba_visual())
        return w

    def etiket(metin, sinif):
        e = Gtk.Label(label=metin)
        e.get_style_context().add_class(sinif)
        return e

    kart = pencere()
    kutu = Gtk.Box(spacing=0)
    kutu.get_style_context().add_class("kart")
    et, sure = etiket("", "et"), etiket("", "sure")
    sure.set_width_chars(6)
    dikey = Gtk.Box(orientation=Gtk.Orientation.VERTICAL)
    dikey.set_size_request(100, 44)
    dikey.pack_start(et, True, True, 0)
    dikey.pack_start(sure, True, True, 0)
    saat = Gtk.EventBox()
    saat.add(dikey)
    dugmeler = Gtk.Box(spacing=7)
    dugmeler.set_margin_end(8)
    dugmeler.set_margin_start(2)
    dugmeler.set_valign(Gtk.Align.CENTER)
    rev = Gtk.Revealer()
    rev.set_transition_type(Gtk.RevealerTransitionType.SLIDE_LEFT)
    rev.set_transition_duration(450)
    rev.add(dugmeler)
    kutu.pack_start(saat, False, False, 0)
    kutu.pack_start(rev, False, False, 0)
    kart.add(kutu)

    d = {"kapat_isi": None, "bal_isi": None, "solma_isi": None, "onay": None, "onay_bitis": 0.0}

    def panel_ustu():
        """Alttaki Pardus panelinin üst kenarı (ekran y'si); panel yoksa çalışma alanının altı. Panel her saniye yeniden aranır."""
        alan = alan_oku()
        alt = alan.y + alan.height
        ekran_kutu = (ekran.get_primary_monitor() or ekran.get_monitor(0)).get_geometry()
        ekran_alti = ekran_kutu.y + ekran_kutu.height
        kendi = (kart.get_window(), bal.get_window())
        Gdk.error_trap_push()  # sorgu sırasında kapanan pencere (BadWindow) ajanı kapatmasın
        try:
            for w in Gdk.Screen.get_default().get_window_stack() or []:
                if w in kendi:
                    continue
                r = w.get_frame_extents()
                dock = w.get_type_hint() == Gdk.WindowTypeHint.DOCK
                ince = r.width >= alan.width // 2 and r.height <= 120  # DOCK işaretsiz ama panel gibi pencere
                altta = r.y + r.height >= ekran_alti - 4  # yalnızca ekranın altına yapışık olan paneldir; yüzen küçük pencereden kaçılmaz
                sagda = r.x + r.width > alan.x + alan.width - 300
                if (dock or ince) and r.height < alan.height // 3 and altta and sagda:
                    alt = min(alt, r.y)
        except Exception:
            pass  # panel bulunamazsa çalışma alanının altı kullanılır
        finally:
            Gdk.error_trap_pop_ignored()
        return alt

    son_yer = [None]

    def konumla(*_):
        w, h = kart.get_size()
        alan = alan_oku()
        yer = (alan.x + alan.width - w - 16, panel_ustu() - h - 8)
        if yer != son_yer[0]:
            son_yer[0] = yer
            kart.move(*yer)
            try:  # geri sayım penceresi kartın hemen üstüne yerleşir
                with open(os.path.join(os.environ.get("XDG_RUNTIME_DIR", "/tmp"), "tahta-ajan-yer"), "w") as f:
                    f.write(str(yer[1]))
            except OSError:
                pass

    kart.connect("size-allocate", lambda *a: GLib.idle_add(konumla))

    def kapat():
        rev.set_reveal_child(False)
        d["kapat_isi"] = None
        return False

    def simdi_kapat():
        if d["kapat_isi"]:  # eski sayaç kalırsa hemen yeniden açılan paneli erken kapatır
            GLib.source_remove(d["kapat_isi"])
        kapat()

    def ac(sure_sn=5):
        rev.set_reveal_child(True)
        if d["kapat_isi"]:
            GLib.source_remove(d["kapat_isi"])
        d["kapat_isi"] = GLib.timeout_add_seconds(sure_sn, kapat)

    def calistir(ad):
        k = {"yeniden": ["systemctl", "reboot"], "kapat": ["systemctl", "poweroff"]}.get(ad)
        if ad == "cikis":
            oturum = os.environ.get("XDG_SESSION_ID")
            k = ["loginctl", "terminate-session", oturum] if oturum else ["loginctl", "terminate-user", getpass.getuser()]
            for oturum_kapat in ("cinnamon-session-quit", "gnome-session-quit"):  # Pardus ETAP: Cinnamon
                if shutil.which(oturum_kapat):
                    k = [oturum_kapat, "--logout", "--no-prompt"]
                    break
        subprocess.Popen(k, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)

    def bas(ad):
        ac()
        if ad == "cikis" or (d["onay"] == ad and time.monotonic() < d["onay_bitis"]):
            calistir(ad)
        else:  # Yeniden başlat/Kapat için yanlışlıkla dokunmaya karşı ikinci dokunuş
            d["onay"], d["onay_bitis"] = ad, time.monotonic() + 4
            et.set_text("TEKRAR DOKUN")

    for ad, sinif, ikon in (("cikis", "m", "system-log-out-symbolic"), ("yeniden", "p", "view-refresh-symbolic"),
                            ("kapat", "k", "system-shutdown-symbolic")):
        if ad != "cikis" and not muaf:
            continue
        b = Gtk.Button()
        b.set_image(Gtk.Image.new_from_icon_name(ikon, Gtk.IconSize.BUTTON))
        b.set_relief(Gtk.ReliefStyle.NONE)
        b.set_focus_on_click(False)
        for s in ("d", sinif):
            b.get_style_context().add_class(s)
        b.connect("clicked", lambda _, a=ad: bas(a))
        dugmeler.pack_start(b, False, False, 0)
    saat.connect("button-press-event", lambda *a: ac() if not rev.get_reveal_child() else simdi_kapat())

    # Uyarı baloncuğu: karttan yukarı doğru açılır, yumuşakça belirip kaybolur
    bal = pencere()
    bkutu = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=2)
    bkutu.get_style_context().add_class("kart")
    bkutu.get_style_context().add_class("bal")
    bal.set_size_request(160, -1)  # en az bu kadar; metne göre yana ve aşağı büyür
    b_bas, b_alt = etiket("", "bas"), etiket("", "alt")
    for e in (b_bas, b_alt):  # uzun metin taşmaz: satıra sarılır, kutu metne göre büyür
        e.set_xalign(0)
        e.set_line_wrap(True)
        e.set_line_wrap_mode(Pango.WrapMode.WORD_CHAR)
        e.set_max_width_chars(60)
    bkutu.pack_start(b_bas, False, False, 0)
    bkutu.pack_start(b_alt, False, False, 0)
    bal.add(bkutu)

    def solma(hedef, adim, sonra=None):
        def f():
            o = bal.get_opacity() + adim
            bal.set_opacity(min(1.0, max(0.0, o)))
            if (adim > 0 and o >= hedef) or (adim < 0 and o <= hedef):
                d["solma_isi"] = None
                if sonra:
                    sonra()
                return False
            return True
        if d["solma_isi"]:  # kaybolmakta olan uyarı, üstüne gelen yenisini gizlemesin
            GLib.source_remove(d["solma_isi"])
        d["solma_isi"] = GLib.timeout_add(25, f)

    def balon_alti():
        """Kartın üstü; oturum kapatma geri sayımı ekrandaysa onun üstü."""
        y = kart.get_position()[1]
        try:
            son, ust = map(int, dosya_oku(os.path.join(os.environ.get("XDG_RUNTIME_DIR", "/tmp"), "tahta-geri-sayim-yer")).split())
            return min(y, ust) if son > time.time() else y
        except ValueError:
            return y

    def balon(metin, baslik="Ders bitmek üzere"):
        b_bas.set_text(baslik)
        b_alt.set_text(metin)
        bal.set_opacity(0.0)
        bal.resize(1, 1)  # önceki (daha uzun) metnin boyutundan küçülebilsin
        bal.show_all()
        boyut = bal.get_preferred_size()[1]  # metne göre doğal boyut
        w, h = boyut.width, boyut.height
        alan = alan_oku()
        bal.move(alan.x + alan.width - w - 16, balon_alti() - h - 8)
        solma(1.0, 0.1)
        if d["bal_isi"]:  # önceki uyarının sayacı yenisini erken gizlemesin
            GLib.source_remove(d["bal_isi"])

        def gizle():
            d["bal_isi"] = None
            solma(0.0, -0.1, bal.hide)
            return False
        d["bal_isi"] = GLib.timeout_add_seconds(9, gizle)

    gosterildi = set()
    # Gösterilenler dosyada tutulur: ajan yeniden başlayınca (ya da yeni oturumda) aynı haber tekrarlanmaz,
    # ama ajan güncelleme sırasında kapalı/eski sürümdeyse haber yine de bir kez gösterilir.
    gorulen_yol = os.path.join(os.environ.get("XDG_RUNTIME_DIR", "/tmp"), "tahta-ajan-gorulen")
    onceki = dosya_oku(gorulen_yol).splitlines() + ["", ""]
    goruldu = {GUNCEL: os.environ.get("TAHTA_AJAN_GORULEN") or onceki[0], HATA: onceki[1]}

    deneme_yol = os.path.join(os.environ.get("XDG_RUNTIME_DIR", "/tmp"), "tahta-ajan-balon")

    def gorulen_kaydet():
        try:
            with open(gorulen_yol, "w", encoding="utf-8") as f:
                f.write(goruldu[GUNCEL] + chr(10) + goruldu[HATA] + chr(10))
        except OSError:
            pass

    def yeniden_basla():
        os.environ["TAHTA_AJAN_GORULEN"] = goruldu[GUNCEL]  # dosyaya yazılamadıysa aynı haberle durmadan yeniden başlamasın
        os.execv(sys.executable, [sys.executable] + sys.argv)  # yeni sürüm ajan kodunu kullan
        return False

    def guncelleme_haberi():
        yeni = taze_oku(GUNCEL)
        if yeni and yeni != goruldu[GUNCEL]:
            goruldu[GUNCEL] = yeni
            gorulen_kaydet()
            balon("Yeni sürüm kuruldu.", "Tahta güncellendi")
            GLib.timeout_add_seconds(12, yeniden_basla)
        hata = taze_oku(HATA)
        if hata and hata != goruldu[HATA]:
            goruldu[HATA] = hata
            gorulen_kaydet()
            balon("Ayrıntı: /var/log/tahta-usb.log", "Güncelleme başarısız")

    def tik():
        simdi = datetime.datetime.now()
        guncelleme_haberi()
        if os.path.exists(deneme_yol):  # elle deneme: bu dosyaya yazılan metin baloncukta gösterilir (tahta-usb-teshis.py balon)
            m = dosya_oku(deneme_yol)[:200]
            try:
                os.remove(deneme_yol)
            except OSError:
                pass
            balon(m or "Baloncuk çalışıyor.", "Deneme")
        a = ayar_oku()
        hedef = sonraki_bitis(simdi, a.get("GUNLER", ""), a.get("BITIS", ""))
        if hedef:
            kalan = int((hedef - simdi).total_seconds())
            et.set_text("DERS BİTİMİNE")
            sure.set_text(sure_yaz(kalan))
            esik = 60 if kalan <= 60 else 300 if kalan <= 300 else None
            if esik and (hedef, esik) not in gosterildi:
                gosterildi.add((hedef, esik))
                balon("Ders bir dakika içinde bitecek." if kalan <= 60 else "Ders %d dakika içinde bitecek." % ((kalan + 59) // 60))
        else:
            et.set_text("SAAT")
            sure.set_text(simdi.strftime("%H:%M"))
        if d["onay"] and time.monotonic() < d["onay_bitis"]:
            et.set_text("TEKRAR DOKUN")
        konumla()  # panel yükseldi/alçaldıysa kart onu izler
        kart.get_window() and kart.get_window().raise_()
        return True

    tik()
    GLib.timeout_add_seconds(1, tik)
    kart.show_all()

    def usb_takildi(_, bagla):
        kok = bagla.get_root().get_path() or ""
        for k in (os.path.join(kok, "tahta-yonetici"), kok):
            if os.path.isdir(os.path.join(k, "imzali")):
                if usb_dogrula(k):
                    balon("USB algılandı, panel açılıyor.", "Tahta Yöneticisi")
                    panel_ac(k)
                return

    if muaf:  # panel yalnızca yetkili hesapta açılır
        Gio.VolumeMonitor.get().connect("mount-added", lambda m, b: GLib.timeout_add_seconds(3, lambda: (usb_takildi(m, b), False)[1]))
    # Oturum açılınca küçük bir tanıtım: düğmeler iki kez açılıp kapanır
    for sn, f in ((1, lambda: ac(2)), (4, lambda: ac(2))):
        GLib.timeout_add_seconds(sn, lambda f=f: (f(), False)[1])
    Gtk.main()
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (ImportError, ValueError):  # gi ya da GTK3 kurulu değil
        sys.exit(3)
AJAN_SON
chmod 755 /usr/local/sbin/tahta-ajan.py
install -d /etc/xdg/autostart
# GDK_BACKEND=x11: Wayland'de köşeye konumlandırma ve hep üstte kalma çalışsın
printf '[Desktop Entry]
Type=Application
Name=Tahta Ajanı
Exec=env GDK_BACKEND=x11 python3 /usr/local/sbin/tahta-ajan.py
NoDisplay=true
X-GNOME-Autostart-enabled=true
' > /etc/xdg/autostart/tahta-ajan.desktop

# USB'den sessiz güncelleme: USB takılınca ya da arada bir, USB'deki İMZALI kurulum betiği kurulu sürümden yeniyse kendini günceller.
cat > /usr/local/sbin/tahta-usb <<'USB_SON'
#!/bin/sh
# Yalnızca yönetim anahtarının imzaladığı VE sürümü kurulu olandan büyük betik çalışır (eski sürüm yüklenemez).
# Betik çalışırken bu dosyanın üzerine yazılabilir: her şey bir işlevde, son satır işlevi çalıştırıp çıkar.
tara() {
  IMZACI=/etc/ssh/tahta-anahtar/imzacilar
  exec 9>/run/tahta-usb.lock
  flock -n 9 || return 0
  [ "$1" = bekle ] && sleep 20   # udev tetikledi: otomatik bağlama bitsin
  for d in /media/*/*/tahta-yonetici/imzali /run/media/*/*/tahta-yonetici/imzali /var/lib/tahta/komsu; do
    [ -f "$d/MANIFEST.sig" ] || continue
    t=$(mktemp -d)
    cp "$d/tahta-kurulum.sh" "$d/MANIFEST" "$d/MANIFEST.sig" "$t/" 2>/dev/null || { rm -rf "$t"; continue; }
    ssh-keygen -Y verify -f "$IMZACI" -I tahtayonetici -n tahta-kurulum -s "$t/MANIFEST.sig" < "$t/MANIFEST" >/dev/null 2>&1 \
      || { rm -rf "$t"; continue; }
    beklenen=$(LC_ALL=C grep -E '^[0-9a-f]{64}  imzali/tahta-kurulum.sh$' "$t/MANIFEST" | head -n 1 | cut -d' ' -f1)
    gercek=$(sha256sum "$t/tahta-kurulum.sh" | cut -d' ' -f1)
    { [ -n "$beklenen" ] && [ "$beklenen" = "$gercek" ]; } || { rm -rf "$t"; continue; }
    yeni=$(LC_ALL=C grep -E '^TAHTA_SURUM=[0-9]{1,12}$' "$t/tahta-kurulum.sh" | head -n 1 | cut -d= -f2)
    eski=$(cat /etc/tahta-surum 2>/dev/null); eski=${eski:-0}
    case "$yeni" in ''|*[!0-9]*) rm -rf "$t"; continue ;; esac
    case "$eski" in *[!0-9]*) eski=0 ;; esac
    [ "$yeni" -gt "$eski" ] || { rm -rf "$t"; continue; }
    if timeout 1800 sh "$t/tahta-kurulum.sh" > /var/log/tahta-usb.log 2>&1; then
      :  # haberi (/run/tahta-guncellendi) kurulum betiği kendisi yazar
    else
      echo "$yeni $(date +%s)" > /run/tahta-guncelleme-hata; chmod 644 /run/tahta-guncelleme-hata
    fi
    rm -rf "$t"
    break
  done
}
tara "$@"; exit 0
USB_SON
chmod 755 /usr/local/sbin/tahta-usb
cat > /etc/systemd/system/tahta-usb.service <<'U_SON'
[Unit]
Description=Tahta USB sessiz guncelleme
[Service]
Type=oneshot
ExecStart=/usr/local/sbin/tahta-usb
TimeoutStartSec=2000
U_SON
cat > /etc/systemd/system/tahta-usb-bekle.service <<'U_SON'
[Unit]
Description=Tahta USB takildi: sessiz guncelleme
[Service]
Type=oneshot
ExecStart=/usr/local/sbin/tahta-usb bekle
TimeoutStartSec=2000
U_SON
cat > /etc/systemd/system/tahta-usb.timer <<'U_SON'
[Unit]
Description=Tahta USB guncelleme taramasi (acilista ve arada bir)
[Timer]
OnBootSec=3min
OnUnitActiveSec=15min
[Install]
WantedBy=timers.target
U_SON
cat > /etc/udev/rules.d/90-tahta-usb.rules <<'U_SON'
ACTION=="add", SUBSYSTEM=="block", ENV{ID_BUS}=="usb", TAG+="systemd", ENV{SYSTEMD_WANTS}="tahta-usb-bekle.service"
U_SON
udevadm control --reload 2>/dev/null || true
systemctl daemon-reload
systemctl enable --now tahta-usb.timer >/dev/null 2>&1 || true

# Tahtalar arası güncelleme: her tahta kurulu imzalı paketi 8766. portta sunar; komşu daha yeniyse alır, daha eskiyse dürter.
# Alınan paketi yine tahta-usb doğrular (imza + özet + sürüm yalnız artar), yani komşuya güvenilmez.
cat > /usr/local/sbin/tahta-esle.py <<'ESLE_SON'
#!/usr/bin/env python3
# sunucu : imzalı paketi (yalnızca 4 dosya) sunar, POST /durt ile taramayı başlatır
# tara   : aynı ağdaki tahtalara (3 saatte bir genel depoya da) sorar; daha yenisi varsa indirip tahta-usb'ye verir; daha eski olanları dürter
import concurrent.futures, http.server, ipaddress, os, random, re, subprocess, sys, time, urllib.request

PORT = 8766
SUNULAN = "/var/lib/tahta/sunulan"
KOMSU = "/var/lib/tahta/komsu"
DEPO = "https://raw.githubusercontent.com/upburak/BTY-ETYonet/main/kurulum"  # USB'siz güncelleme; imza yine tahta-usb'de denetlenir
DEPO_BAKILDI = "/run/tahta-depo-bakildi"  # açılışta silinir: her açılışta en az bir kez bakılır
DOSYALAR = ("SURUM", "tahta-kurulum.sh", "MANIFEST", "MANIFEST.sig")
LIMIT = 4 * 1024 * 1024


def surum_oku(yol):
    try:
        s = open(yol, encoding="utf-8").read().strip()
    except OSError:
        return 0
    return int(s) if re.fullmatch("[0-9]{1,12}", s) else 0


def hata_oku():
    """tahta-usb'nin son kurulum hatası (zaman damgalı); imzası geçmeyen paket buraya yazılmaz."""
    try:
        return open("/run/tahta-guncelleme-hata", encoding="utf-8").read()
    except OSError:
        return ""


def adaylar(satirlar):
    """'ip -4 -o addr' çıktısından (kendi adresler, taranacak adresler); büyük ağlar /24'e kırpılır."""
    kendi, hedef = set(), []
    for s in satirlar:
        m = re.search(r"inet ([0-9.]+/[0-9]+)", s)
        if not m:
            continue
        a = ipaddress.ip_interface(m.group(1))
        kendi.add(str(a.ip))
        ag = a.network if a.network.prefixlen >= 24 else ipaddress.ip_network(str(a.ip) + "/24", strict=False)
        hedef += [str(h) for h in ag.hosts()]
    return kendi, [h for h in dict.fromkeys(hedef) if h not in kendi]


def sor(ip, yol, veri=None, sure=0.7):
    try:
        adres = "%s/%s" % (DEPO, yol) if ip == DEPO else "http://%s:%d/%s" % (ip, PORT, yol)
        istek = urllib.request.Request(adres, data=veri, method="POST" if veri is not None else "GET")
        with urllib.request.urlopen(istek, timeout=sure) as r:
            b = r.read(LIMIT + 1)
        return b if len(b) <= LIMIT else None
    except Exception:
        return None


def esleri_bul():
    cikti = subprocess.run(["ip", "-4", "-o", "addr", "show", "scope", "global"], capture_output=True, text=True).stdout
    _, hedef = adaylar(cikti.splitlines())
    sonuc = {}
    with concurrent.futures.ThreadPoolExecutor(64) as havuz:
        for ip, b in zip(hedef, havuz.map(lambda h: sor(h, "SURUM"), hedef)):
            s = (b or b"").decode("ascii", "ignore").strip()
            if re.fullmatch("[0-9]{1,12}", s):
                sonuc[ip] = int(s)
    return sonuc


def depo_surumu():
    """Genel depodaki kurulum sürümü; son 3 saatte bakıldıysa ya da ulaşılamıyorsa 0."""
    try:
        if time.time() - os.path.getmtime(DEPO_BAKILDI) < 3 * 3600:
            return 0
    except OSError:
        pass
    s = (sor(DEPO, "SURUM", sure=15) or b"").decode("ascii", "ignore").strip()
    if not re.fullmatch("[0-9]{1,12}", s):
        return 0
    open(DEPO_BAKILDI, "w").close()
    return int(s)


def indir(ip):
    os.makedirs(KOMSU, exist_ok=True)
    for ad in DOSYALAR[1:]:
        b = sor(ip, ad, sure=30)
        if not b:
            return False
        with open(os.path.join(KOMSU, ad), "wb") as f:
            f.write(b)
    return True


def tara():
    time.sleep(random.uniform(0, 30))  # tahtalar aynı anda saldırmasın
    benim = surum_oku("/etc/tahta-surum")
    esler = esleri_bul()
    depo = depo_surumu()
    if depo > benim:
        esler[DEPO] = depo
    if esler:
        hata = hata_oku()
        # En yeniden başla; sahte sürüm bildiren komşunun paketi doğrulanmazsa sıradakine geç
        for ip, s in sorted(esler.items(), key=lambda x: -x[1]):
            if s <= benim:
                break
            if indir(ip):
                subprocess.run(["/usr/local/sbin/tahta-usb"], timeout=2000)  # imza/özet/sürüm denetimi orada
                if surum_oku("/etc/tahta-surum") > benim or hata_oku() != hata:
                    break  # kuruldu ya da kurulum başarısız: aynı paketi öteki komşulardan yeniden deneme
        for ad in DOSYALAR[1:]:
            try:
                os.remove(os.path.join(KOMSU, ad))
            except OSError:
                pass
        benim = surum_oku("/etc/tahta-surum")
    for ip, s in esler.items():
        if ip != DEPO and s < benim:
            sor(ip, "durt", veri=b"")


class Istek(http.server.BaseHTTPRequestHandler):
    timeout = 5

    def do_GET(self):
        ad = self.path.lstrip("/")
        try:
            with open(os.path.join(SUNULAN, ad), "rb") as f:
                veri = f.read(LIMIT) if ad in DOSYALAR else None
        except OSError:
            veri = None
        if veri is None:
            return self.send_error(404)
        self.send_response(200)
        self.send_header("Content-Length", str(len(veri)))
        self.end_headers()
        self.wfile.write(veri)

    def do_POST(self):
        if self.path != "/durt":
            return self.send_error(404)
        subprocess.Popen(["systemctl", "start", "--no-block", "tahta-esle.service"],
                         stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        self.send_response(204)
        self.end_headers()

    def log_message(self, *a):
        pass


if __name__ == "__main__":
    if sys.argv[1:] == ["sunucu"]:
        http.server.ThreadingHTTPServer(("0.0.0.0", PORT), Istek).serve_forever()
    elif sys.argv[1:] == ["tara"]:
        tara()
ESLE_SON
chmod 755 /usr/local/sbin/tahta-esle.py
install -d -m 755 /var/lib/tahta/sunulan /var/lib/tahta/komsu
cat > /etc/systemd/system/tahta-esle.service <<'U_SON'
[Unit]
Description=Tahta komsulardan guncelleme tarama
[Service]
Type=oneshot
ExecStart=/usr/local/sbin/tahta-esle.py tara
TimeoutStartSec=2200
U_SON
cat > /etc/systemd/system/tahta-esle-sunucu.service <<'U_SON'
[Unit]
Description=Tahta imzali paket sunucusu (8766)
After=network.target
[Service]
ExecStart=/usr/local/sbin/tahta-esle.py sunucu
Restart=always
[Install]
WantedBy=multi-user.target
U_SON
cat > /etc/systemd/system/tahta-esle.timer <<'U_SON'
[Unit]
Description=Tahta komsulardan guncelleme taramasi
[Timer]
OnBootSec=2min
OnUnitActiveSec=10min
[Install]
WantedBy=timers.target
U_SON
systemctl daemon-reload
systemctl enable tahta-esle-sunucu.service tahta-esle.timer >/dev/null 2>&1 || true
systemctl restart tahta-esle-sunucu.service >/dev/null 2>&1 || true   # yeni kodla başlasın
systemctl start --no-block tahta-esle.timer >/dev/null 2>&1 || true

# Saat: yanlış saat zamanlamayı ve site yolunu bozar. Açılışta ve saatte bir internetten denetlenir.
cat > /usr/local/sbin/tahta-saat.py <<'SAAT_SON'
#!/usr/bin/env python3
# Saat zaten eşitse (NTP) dokunmaz; değilse web sunucusunun bildirdiği saate bakar, 1 dakikadan fazla sapmışsa düzeltir.
# https kullanılmaz: saati çok yanlış tahtada sertifika denetimi geçmez.
import email.utils, subprocess, sys, time, urllib.error, urllib.request

KAYNAKLAR = ("http://depo.etap.org.tr/", "http://btytechno.com/et/tahta.php")
EN_ESKI = 1798070400  # 24.12.2026: bundan eski saat bildiren kaynağa inanma
ZAMANLAYICILAR = ("tahta-uyar.timer", "tahta-oturum.timer", "tahta-kapat.timer")


class Yonlendirme(urllib.request.HTTPRedirectHandler):
    """https'ye yönlendirmeyi izleme: saati yanlış tahtada sertifika geçmez, 301 yanıtının saati yeter."""
    def redirect_request(self, *a):
        return None


ac = urllib.request.build_opener(Yonlendirme).open


def cikti(*komut):
    return subprocess.run(komut, capture_output=True, text=True, timeout=30).stdout.strip()


def gercek_saat():
    for adres in KAYNAKLAR:
        istek = urllib.request.Request(adres, headers={"User-Agent": "TahtaYoneticisi/1", "Cache-Control": "no-cache"})
        try:
            try:
                b = ac(istek, timeout=10).headers
            except urllib.error.HTTPError as e:
                b = e.headers  # 301 ve 404 yanıtında da saat vardır
            if b.get("Age"):  # ara sunucunun sakladığı eski yanıt: saati de eskidir
                continue
            t = email.utils.parsedate_to_datetime(b["Date"]).timestamp()
        except Exception:
            continue
        if t > EN_ESKI:
            return t
    return None


def duzelt():
    if cikti("timedatectl", "show", "-p", "NTPSynchronized", "--value") == "yes":
        return True
    t = gercek_saat()
    if t is None:
        return False
    if abs(t - time.time()) > 60:
        eski = time.strftime("%d.%m.%Y %H:%M")
        # Saat ileri alınınca systemd kaçmış akşam kapanışını hemen çalıştırır, tahta ders ortasında kapanırdı
        acik = [z for z in ZAMANLAYICILAR if cikti("systemctl", "is-active", z) == "active"]
        if acik:
            subprocess.run(["systemctl", "stop", *acik], check=True, timeout=30)
        try:
            subprocess.run(["date", "-s", "@%d" % t], check=True, stdout=subprocess.DEVNULL, timeout=30)
        finally:
            if acik:
                subprocess.run(["systemctl", "start", *acik], timeout=30)
        subprocess.run(["hwclock", "-w"], timeout=30)
        print("saat düzeltildi:", eski, "yerine", time.strftime("%d.%m.%Y %H:%M"), flush=True)
    subprocess.run(["timedatectl", "set-ntp", "true"], timeout=30)
    return True


if __name__ == "__main__":
    for _ in range(10):  # açılışta ağ geç gelebilir
        if duzelt():
            sys.exit()
        time.sleep(30)
    print("saat denetlenemedi: internete ulaşılamıyor", flush=True)
SAAT_SON
chmod 755 /usr/local/sbin/tahta-saat.py
cat > /etc/systemd/system/tahta-saat.service <<'U_SON'
[Unit]
Description=Tahta saatini internetten denetleme
[Service]
Type=oneshot
ExecStart=/usr/local/sbin/tahta-saat.py
TimeoutStartSec=900
U_SON
cat > /etc/systemd/system/tahta-saat.timer <<'U_SON'
[Unit]
Description=Tahta saat denetimi (acilista ve saatte bir)
[Timer]
OnBootSec=20s
OnUnitActiveSec=1h
[Install]
WantedBy=timers.target
U_SON
systemctl daemon-reload
systemctl enable --now tahta-saat.timer >/dev/null 2>&1 || true
systemctl start --no-block tahta-saat.service >/dev/null 2>&1 || true

# Site üzerinden durum ve iş: panel tahtanın ağına ulaşamadığında kullanır. Tahta yalnızca dışarı bağlanır, port açılmaz.
cat > /usr/local/sbin/tahta-site.py <<'SITE_SON'
#!/usr/bin/env python3
# Durumu tahtanın SSH makine anahtarıyla imzalayıp siteye yollar. Gelen işi ancak yönetim anahtarının imzası
# geçerliyse, bu tahta içinse, süresi dolmadıysa ve ilk kez geldiyse tahtayonetici hesabıyla çalıştırır.
import base64, hashlib, hmac, json, os, random, re, signal, ssl, subprocess, tempfile, threading, time, urllib.request

SITE = "https://btytechno.com/et/tahta.php"
ANAHTAR = "/etc/ssh/ssh_host_ed25519_key"
IMZACI = "/etc/ssh/tahta-anahtar/imzacilar"
GORULEN = "/var/lib/tahta/site-isler"
HESAP = "tahtayonetici"
CIKTI = 150000
MAKINE = open("/etc/machine-id").read().strip()
KIMLIK = hashlib.sha256(("tahta-site:" + MAKINE).encode()).hexdigest()[:32]
GIZLI = hashlib.sha256(("tahta-gizli:" + MAKINE).encode()).digest()  # siteden geçen iş ve sonucun şifresi; panelle aynı
BILGI = """i=$(ip route show default | awk '/default/ {print $5; exit}')
echo "ip:$(ip -4 -o addr show dev "$i" scope global | awk '{split($4,a,"/"); print a[1]; exit}')"
if [ -d "/sys/class/net/$i/wireless" ]; then echo tur:kablosuz; else echo tur:kablolu; fi
echo "surum:$(cat /etc/tahta-surum 2>/dev/null)"
loginctl list-sessions --no-legend 2>/dev/null | while read -r id _ u _; do
  [ "$(loginctl show-session $id -p Active --value)" = yes ] && [ "$(loginctl show-session $id -p Class --value)" = user ] &&
    case "$(loginctl show-session $id -p Type --value)" in x11|wayland) echo "kullanici:$u";; esac
done"""
kilit, uyan = threading.Lock(), threading.Event()
alinan, sonuclar = [], []


def bilgi():
    b = {"kullanici": []}
    out = subprocess.run(["sh", "-c", BILGI], capture_output=True, text=True, timeout=20).stdout
    for ad, _, deger in (s.partition(":") for s in out.splitlines()):
        if ad == "kullanici":
            b[ad].append(deger)
        elif deger:
            b[ad] = deger
    return b


def imzala(veri):
    return subprocess.run(["ssh-keygen", "-Y", "sign", "-f", ANAHTAR, "-n", "tahta-durum"], input=veri,
                          capture_output=True, check=True, timeout=20).stdout


def imza_gecerli(veri, imza):
    with tempfile.NamedTemporaryFile() as f:
        f.write(imza)
        f.flush()
        return subprocess.run(["ssh-keygen", "-Y", "verify", "-f", IMZACI, "-I", "tahtayonetici", "-n", "tahta-is", "-s", f.name],
                              input=veri, capture_output=True, timeout=20).returncode == 0


def ilk_kez(kimlik):
    """İş numarasını çalıştırmadan ÖNCE diske yazar: elektrik kesilse de aynı iş ikinci kez çalışmaz."""
    try:
        with open(GORULEN) as f:
            eski = f.read().split()
    except OSError:
        eski = []
    if kimlik in eski:
        return False
    with open(GORULEN + ".yeni", "w") as f:
        f.write("\n".join(eski[-1000:] + [kimlik]))
        f.flush()
        os.fsync(f.fileno())
    os.replace(GORULEN + ".yeni", GORULEN)
    return True


def _akis(anahtar, ek, n, boy):
    return int.from_bytes(hashlib.shake_256(b"akis" + anahtar + n + ek).digest(boy), "little")


def sifrele(anahtar, ek, veri):
    n = os.urandom(16)
    g = (int.from_bytes(veri, "little") ^ _akis(anahtar, ek, n, len(veri))).to_bytes(len(veri), "little")
    return n + hmac.new(b"imza" + anahtar, n + ek + g, "sha256").digest() + g


def coz(anahtar, ek, paket):
    n, im, g = paket[:16], paket[16:48], paket[48:]
    if not hmac.compare_digest(im, hmac.new(b"imza" + anahtar, n + ek + g, "sha256").digest()):
        raise ValueError("şifreli veri bozuk")
    return (int.from_bytes(g, "little") ^ _akis(anahtar, ek, n, len(g))).to_bytes(len(g), "little")


def calistir(i):
    p = subprocess.Popen(["runuser", "-u", HESAP, "--", "sh", "-c", i["komut"]], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                         stderr=subprocess.PIPE, start_new_session=True, cwd="/")
    try:
        cikti, hata = p.communicate(base64.b64decode(i["girdi"]), timeout=min(int(i["sure"]), 3600))
        kod = p.returncode
    except subprocess.TimeoutExpired:
        os.killpg(p.pid, signal.SIGKILL)
        cikti, hata, kod = b"", "tahtada süre doldu".encode(), 124
    with kilit:
        s = {"kod": kod, "cikti": cikti[-CIKTI:].decode("utf-8", "replace"), "hata": hata[-20000:].decode("utf-8", "replace")}
        if "gizli" in i:
            s = {"kod": 0, "hata": "", "cikti": base64.b64encode(sifrele(GIZLI, b"sonuc:" + i["id"].encode(), json.dumps(s).encode())).decode()}
        sonuclar.append(dict(s, id=i["id"]))
    uyan.set()


def is_al(ham, imza):
    if not imza_gecerli(ham, imza):
        return print("imzası geçersiz iş reddedildi", flush=True)
    i = json.loads(ham)
    if i["hedef"] != KIMLIK or not re.fullmatch("[0-9a-f]{32}", i["id"]):
        return print("başka tahtanın işi reddedildi", flush=True)
    kalan = i["son"] - time.time()
    if not 0 < kalan < 900:
        with kilit:
            sonuclar.append({"id": i["id"], "kod": 97, "cikti": "", "hata": "işin süresi geçmiş ya da tahtanın saati yanlış: " + time.strftime("%d.%m.%Y %H:%M")})
        return uyan.set()
    if "gizli" in i:
        komut, _, girdi = coz(GIZLI, b"is:" + i["id"].encode(), base64.b64decode(i["gizli"])).partition(b"\n")
        i.update(komut=json.loads(komut), girdi=base64.b64encode(girdi))
    if not ilk_kez(i["id"]):
        return
    with kilit:
        alinan.append(i["id"])
    uyan.set()
    threading.Thread(target=calistir, args=(i,), daemon=True).start()


def tur():
    with kilit:
        giden_a, giden_s = list(alinan), sonuclar[:1]  # sonuçlar tek tek: istek sitenin boy sınırını aşmasın
    veri = json.dumps(dict(bilgi(), zaman=time.time(), kimlik=KIMLIK, alindi=giden_a, sonuc=giden_s)).encode()
    b64 = lambda b: base64.b64encode(b).decode()  # base64: sitenin güvenlik duvarı komut metnini saldırı sanmasın
    istek = urllib.request.Request(SITE, json.dumps({"kim": "tahta", "v": b64(veri), "i": b64(imzala(veri))}).encode(),
                                   {"Content-Type": "application/json", "User-Agent": "TahtaYoneticisi/1"})
    tls = ssl.create_default_context()
    tls.verify_flags &= ~ssl.VERIFY_X509_STRICT  # okul ağının sertifikasında eksik alan var; zincir ve ad yine doğrulanır
    with urllib.request.urlopen(istek, timeout=20, context=tls) as r:
        j = json.loads(r.read(4000000))
    with kilit:
        alinan[:] = [a for a in alinan if a not in giden_a]
        sonuclar[:] = [s for s in sonuclar if s["id"] not in j["tamam"]]
        if sonuclar:
            uyan.set()
    for x in j["isler"]:
        try:
            is_al(base64.b64decode(x["veri"]), base64.b64decode(x["imza"]))
        except Exception as e:
            print("iş okunamadı:", repr(e)[:200], flush=True)
    return 3 if j["hizli"] else 30


def main():
    son_hata, bekle, ust_uste = "", 30, 0
    while True:
        uyan.clear()
        try:
            bekle, ust_uste = tur(), 0
            if son_hata:
                print("siteye yeniden ulaşıldı", flush=True)
            son_hata = ""
        except Exception as e:
            h = repr(e)[:300]
            if h != son_hata:  # günlük aynı satırla dolmasın
                print("siteye bildirilemedi:", h, flush=True)
            son_hata, ust_uste = h, ust_uste + 1
            bekle = 5 if ust_uste < 4 else min(max(bekle, 30) * 2, 300)  # kısa kopmada süren iş beklemesin
            time.sleep(3)
        uyan.wait(bekle * random.uniform(0.9, 1.1))


if __name__ == "__main__":
    main()
SITE_SON
chmod 755 /usr/local/sbin/tahta-site.py
[ -f /etc/ssh/ssh_host_ed25519_key ] || ssh-keygen -A
cat > /etc/systemd/system/tahta-site.service <<'U_SON'
[Unit]
Description=Tahta durumunu siteye bildirme ve imzali is alma
After=network.target
[Service]
ExecStart=/usr/local/sbin/tahta-site.py
Restart=always
RestartSec=30
KillMode=process
[Install]
WantedBy=multi-user.target
U_SON
systemctl daemon-reload
systemctl enable tahta-site.service >/dev/null 2>&1 || true

# Şifresiz kurulum yenileme: yalnızca yönetim anahtarıyla İMZALANMIŞ kurulum betiğini root olarak çalıştırır
echo "$K $(echo "$PUB" | cut -d' ' -f1-2)" > /etc/ssh/tahta-anahtar/imzacilar
chmod 644 /etc/ssh/tahta-anahtar/imzacilar
systemctl restart tahta-site.service >/dev/null 2>&1 || true
cat > /usr/local/sbin/tahta-guncelle <<'GUNCELLE_SON'
#!/bin/sh
# Yönetici /tmp/tahta-kurulum.sh ve .sig dosyalarını bırakır; imza doğrulanırsa kopyası root olarak çalışır.
set -e
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cp /tmp/tahta-kurulum.sh "$d/k.sh"
cp /tmp/tahta-kurulum.sh.sig "$d/k.sig"
ssh-keygen -Y verify -f /etc/ssh/tahta-anahtar/imzacilar -I tahtayonetici -n tahta-kurulum \
  -s "$d/k.sig" < "$d/k.sh" >/dev/null 2>&1 || { echo "imza geçersiz: betik çalıştırılmadı"; exit 1; }
sh "$d/k.sh"
GUNCELLE_SON
chmod 755 /usr/local/sbin/tahta-guncelle

# Ekran ve komut yardımcısı: oturumdaki kullanıcıdan bağımsız mesaj, sayfa/dosya açma, oturum kapatma, root komutu
cat > /usr/local/sbin/tahta-ekran <<'EKRAN_SON'
#!/bin/sh
# mesaj : stdin'deki metni açık masaüstü oturumlarında pencere olarak gösterir
# ac    : stdin'deki http(s) adresini ya da tahtadaki dosyayı oturumlarda açar
# cikis : tüm masaüstü oturumlarını kapatır (giriş ekranına döner, yetkililer dahil)
# ajan  : sağ alttaki tahta ajanı çalışmayan oturumlarda onu başlatır (tahta-ajan.timer çağırır)
# komut : stdin'deki betiği root olarak çalıştırır (en çok 10 dakika)
oturumlar() {
  loginctl list-sessions --no-legend | while read -r id uid user _; do
    [ "$(loginctl show-session "$id" -p Class --value)" = user ] || continue
    case "$(loginctl show-session "$id" -p Type --value)" in x11|wayland) ;; *) continue ;; esac
    echo "$id $uid $user"
  done
}
oturumda() { # kullanici uid komut... : kullanıcının ekranında arka planda çalıştırır
  u=$1; uid=$2; shift 2; e=
  for p in $(pgrep -u "$u"); do  # ekran değişkenlerini oturumdaki bir süreçten al
    e=$( { tr '\0' '\n' < "/proc/$p/environ"; } 2>/dev/null | LC_ALL=C grep -E '^(DISPLAY|WAYLAND_DISPLAY|XAUTHORITY)=')
    [ -n "$e" ] && break
  done
  [ -n "$e" ] || e=DISPLAY=:0
  # shellcheck disable=SC2086
  ${BASLAT:-setsid} runuser -u "$u" -- env $e DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$uid/bus" \
    XDG_RUNTIME_DIR="/run/user/$uid" "$@" </dev/null >/dev/null 2>&1 &
}
herkese() { # komut... : tüm masaüstü oturumlarında; oturum yoksa hata
  liste=$(oturumlar)
  [ -n "$liste" ] || { echo "açık masaüstü oturumu yok (tahta giriş ekranında)"; exit 3; }
  echo "$liste" | while read -r _ uid user; do oturumda "$user" "$uid" "$@"; echo "$user"; done
}
case "$1" in
  mesaj)
    m=$(head -c 2000)
    [ -n "$m" ] || { echo "boş mesaj"; exit 1; }
    if command -v zenity >/dev/null 2>&1; then
      herkese zenity --info --no-markup --width=520 --title="Okul yönetimi" --text="$m"
    else
      herkese notify-send -u critical -t 0 "Okul yönetimi" "$m"
    fi ;;
  ac)
    IFS= read -r h
    case "$h" in
      http://*|https://*) ;;
      /*) [ -f "$h" ] || { echo "dosya yok: $h"; exit 1; } ;;
      *) echo "geçersiz adres"; exit 1 ;;
    esac
    herkese xdg-open "$h" ;;
  cikis)
    n=0
    for id in $(oturumlar | cut -d' ' -f1); do loginctl terminate-session "$id" && n=$((n + 1)); done
    echo "$n oturum kapatıldı" ;;
  ajan)
    BASLAT="systemd-run --quiet --collect"  # zamanlayıcı hizmeti bitince ajan kapanmasın
    oturumlar | while read -r _ uid user; do
      pgrep -u "$user" -f /usr/local/sbin/tahta-ajan.py >/dev/null && continue
      oturumda "$user" "$uid" HOME="$(getent passwd "$user" | cut -d: -f6)" GDK_BACKEND=x11 python3 /usr/local/sbin/tahta-ajan.py
      wait
      echo "ajan başlatıldı: $user"
    done ;;
  komut)
    timeout 600 bash -s 2>&1 ;;
  *) echo "kullanım: tahta-ekran mesaj|ac|cikis|ajan|komut"; exit 2 ;;
esac
EKRAN_SON
chmod 755 /usr/local/sbin/tahta-ekran
# Ajan oturum açılışında başlar; kapanırsa ya da kurulum açık oturumda yapıldıysa buradan başlatılır
cat > /etc/systemd/system/tahta-ajan.service <<'U_SON'
[Unit]
Description=Tahta ajani calismiyorsa baslat
[Service]
Type=oneshot
ExecStart=/usr/local/sbin/tahta-ekran ajan
U_SON
cat > /etc/systemd/system/tahta-ajan.timer <<'U_SON'
[Unit]
Description=Tahta ajani denetimi (dakikada bir)
[Timer]
OnBootSec=1min
OnUnitActiveSec=1min
AccuracySec=5s
[Install]
WantedBy=timers.target
U_SON
systemctl daemon-reload
systemctl enable --now tahta-ajan.timer >/dev/null 2>&1 || true

echo "$K ALL=(root) NOPASSWD: /usr/sbin/userdel *, /usr/bin/apt-get install -y *, /usr/bin/apt-get remove -y *, /usr/bin/apt-get update, /usr/bin/apt-get upgrade -y, /usr/bin/systemctl reboot, /usr/bin/systemctl poweroff, /usr/local/sbin/tahta-zamanla uygula, /usr/local/sbin/tahta-guncelle \"\", /usr/local/sbin/tahta-ekran mesaj, /usr/local/sbin/tahta-ekran ac, /usr/local/sbin/tahta-ekran cikis, /usr/local/sbin/tahta-ekran komut" > /etc/sudoers.d/tahta-yonetici
chmod 440 /etc/sudoers.d/tahta-yonetici
visudo -cf /etc/sudoers.d/tahta-yonetici

command -v ufw >/dev/null 2>&1 && ufw allow 22/tcp || true
# SSH her açılışta başlasın, çökerse/durdurulursa kendini yeniden başlatsın
install -d /etc/systemd/system/ssh.service.d
printf '[Service]\nRestart=always\nRestartSec=5\n' > /etc/systemd/system/ssh.service.d/yeniden-baslat.conf
systemctl daemon-reload
systemctl enable --now ssh
systemctl reload ssh || systemctl restart ssh   # yeni AuthorizedKeysFile ayarı geçerli olsun

# --- Kontrol: hepsi tamamsa tahta uygulamada "Ağı tara" ile listelenir ---
hata=0
kontrol() { if eval "$2" >/dev/null 2>&1; then echo "  [OK]   $1"; else echo "  [HATA] $1"; hata=1; fi; }
echo "Kontrol:"
kontrol "SSH servisi çalışıyor"        "systemctl is-active --quiet ssh"
kontrol "SSH her açılışta başlıyor"    "systemctl is-enabled --quiet ssh"
kontrol "22. port dinleniyor"          "ss -tln | grep -q ':22 '"
kontrol "$K hesabı var"                "id $K"
kontrol "$K hesabı görünmez (sistem hesabı)" "[ $(id -u $K) -lt 1000 ]"
kontrol "Yönetici anahtarı yazılı"     "grep -qF '$PUB' $HOME_K/.ssh/authorized_keys"
kontrol "Anahtar /home dışında da var" "grep -qF '$PUB' /etc/ssh/tahta-anahtar/$K"
kontrol "sudo izni geçerli"            "visudo -cf /etc/sudoers.d/tahta-yonetici"
kontrol "Zamanlama yardımcısı kurulu"  "[ -x /usr/local/sbin/tahta-zamanla ] && grep -q tahta-zamanla /etc/sudoers.d/tahta-yonetici"
kontrol "Geri sayım penceresi kurulu"  "[ -x /usr/local/sbin/tahta-geri-sayim.py ]"
kontrol "Tahta ajanı kurulu"           "[ -x /usr/local/sbin/tahta-ajan.py ] && [ -f /etc/xdg/autostart/tahta-ajan.desktop ] && systemctl is-enabled --quiet tahta-ajan.timer"
kontrol "Ajan için GTK3 var"           "python3 -c 'import gi; from gi.repository import Gtk'"
kontrol "USB sessiz güncelleme hazır"   "[ -x /usr/local/sbin/tahta-usb ] && systemctl is-enabled --quiet tahta-usb.timer"
kontrol "Tahtalar arası güncelleme hazır" "[ -x /usr/local/sbin/tahta-esle.py ] && systemctl is-enabled --quiet tahta-esle.timer && systemctl is-enabled --quiet tahta-esle-sunucu.service"
kontrol "Saat denetimi hazır"          "[ -x /usr/local/sbin/tahta-saat.py ] && systemctl is-enabled --quiet tahta-saat.timer"
kontrol "Site bildirimi hazır"          "[ -x /usr/local/sbin/tahta-site.py ] && systemctl is-enabled --quiet tahta-site.service"
kontrol "Ekran/komut yardımcısı kurulu" "[ -x /usr/local/sbin/tahta-ekran ] && grep -q tahta-ekran /etc/sudoers.d/tahta-yonetici"
kontrol "Şifresiz yenileme hazır"      "[ -x /usr/local/sbin/tahta-guncelle ] && [ -s /etc/ssh/tahta-anahtar/imzacilar ]"
kontrol "SSH kendini yeniden başlatır" "systemctl show ssh -p Restart | grep -q always"

echo
echo "Sürüm : $(. /etc/os-release; echo "$PRETTY_NAME")"
echo "Ad    : $(hostname)"
echo "IP    : $(hostname -I)"
if [ "$hata" = 0 ]; then
  # Hangi yoldan yenilenirse yenilensin çalışan ajan yeni koda geçsin
  onceki=$(cat /etc/tahta-surum 2>/dev/null || true)
  if [ -n "$onceki" ] && [ "$onceki" != "$TAHTA_SURUM" ]; then
    echo "$TAHTA_SURUM $(date +%s)" > /run/tahta-guncellendi; chmod 644 /run/tahta-guncellendi
  fi
  echo "$TAHTA_SURUM" > /etc/tahta-surum
  # İmzalı paketle geldiyse (USB ya da komşu) komşulara sunmak için sakla
  if [ -f "$(dirname "$0")/MANIFEST.sig" ] && [ -f "$(dirname "$0")/MANIFEST" ]; then
    d0=$(dirname "$0")
    { cp "$d0/tahta-kurulum.sh" "$d0/MANIFEST" "$d0/MANIFEST.sig" /var/lib/tahta/sunulan/ && echo "$TAHTA_SURUM" > /var/lib/tahta/sunulan/SURUM && chmod 644 /var/lib/tahta/sunulan/*; } || true
  fi
  systemctl start --no-block tahta-esle.service >/dev/null 2>&1 || true   # daha eski komşuları dürt
  echo "Tamam. Yönetici bilgisayarda uygulamayı açıp 'Ağı tara'ya basın; bu tahta listeye gelir."
else
  echo "Bazı kontroller başarısız. Bu çıktıyı yöneticiye iletin."; exit 1
fi
