# BTY-ETYonet

Etkileşimli tahtalar için **Tahta Yöneticisi** panelinin güncelleme deposu. Burada yalnızca yayınlanan paket durur.

| Dosya | Nedir |
|---|---|
| `tahta-yonetici.deb` | Tahtaya kurulan panel (Pardus ETAP) |
| `SURUM` | Yayındaki sürüm ve paketin SHA256 özeti |
| `SURUM.sig` | `SURUM` dosyasının yönetim anahtarıyla imzası |
| `kurulum/` | Tahtaların USB'siz aldığı imzalı tahta kurulumu |

**Kurulum:** `tahta-yonetici.deb` dosyasını tahtaya kurun, menüden **Tahta Yöneticisi**'ni açın. Panel yalnızca yönetim USB'si takılıyken çalışır; yönetim anahtarı bu depoda ve pakette yoktur.

**Güncelleme:** Kurulu panel açılışta ve 6 saatte bir bu depoya bakar. İmzası geçerli ve daha yeni olan sürümü kendisi kurar. `SURUM.sig` yoksa ya da geçersizse hiçbir şey değişmez.

> Bu depoya anahtar, parola ya da tahta kaydı koymayın: herkes görebilir.
