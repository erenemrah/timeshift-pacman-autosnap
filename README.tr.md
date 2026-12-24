**[English](README.md)** · **Türkçe**

# timeshift-pacman-autosnap

Arch Linux'ta `pacman`, `yay` veya `paru` ile yapılan her paket işleminden **önce** [Timeshift](https://github.com/linuxmint/timeshift) ile otomatik anlık görüntü (snapshot) alan küçük bir Bash betiği.

Bir güncelleme sistemi bozarsa, bir önceki duruma Timeshift üzerinden dönebilirsiniz. Her işlemi elle yedeklemek zorunda kalmazsınız.

## İçindekiler

- [Nasıl çalışır?](#nasıl-çalışır)
- [Gereksinimler](#gereksinimler)
- [Kurulum](#kurulum)
- [Kullanım](#kullanım)
- [Ayarlar](#ayarlar)
- [Ek davranışlar](#ek-davranışlar)
- [Kaldırma](#kaldırma)
- [Sorun giderme](#sorun-giderme)
- [Geliştirici notları](#geliştirici-notları)
- [Lisans](#lisans)

## Nasıl çalışır?

`yay` ve `paru` paket kurmak için arka planda her zaman `pacman`'i çağırır. Bu yüzden tek bir pacman `PreTransaction` kancası (hook) üç aracı da kapsar. Betik bu kancayı kurar; kanca, her işlemden önce çalışan bir çalıştırıcıyı (runner) tetikler.

Kurulum şu dosyaları oluşturur:

| Dosya | Açıklama |
|---|---|
| `/usr/local/bin/timeshift-autosnap` | Kanca tarafından çalıştırılan betik |
| `/etc/pacman.d/hooks/00-timeshift-autosnap.hook` | pacman kancası |
| `/etc/timeshift-autosnap.conf` | Ayar dosyası (yeniden kurulumda korunur) |
| `/var/lib/timeshift-autosnap/` | Durum dizini (son snapshot zamanı, kilit dosyası) |

Dosyalar `/usr/local/bin` ve `/etc/pacman.d/hooks` altında olduğu için paket güncellemeleriyle üzerine yazılmaz.

## Gereksinimler

- Arch Linux (veya pacman kullanan bir Arch türevi)
- `timeshift` kurulu ve **yapılandırılmış** (yedek diski seçilmiş olmalı)
- `sudo` yetkisi

Timeshift'i henüz kurmadıysanız:

```bash
sudo pacman -S timeshift
sudo timeshift-gtk          # Yedek diskini ve türünü seçin (GUI)
```

veya komut satırından:

```bash
sudo timeshift --snapshot-device /dev/XXX --create
```

## Kurulum

```bash
git clone https://github.com/<kullanici>/timeshift-yay-integration.git
cd timeshift-yay-integration
chmod +x timeshift-pacman-autosnap.sh

sudo ./timeshift-pacman-autosnap.sh install
```

Betik root yetkisi gerektirir; gerekirse `sudo` ile kendini yeniden çalıştırır.

### Tetikleyici seçenekleri

```bash
sudo ./timeshift-pacman-autosnap.sh install --trigger upgrade   # varsayılan
sudo ./timeshift-pacman-autosnap.sh install --trigger all
```

| Seçenek | Hangi işlemlerde snapshot alınır? |
|---|---|
| `upgrade` (varsayılan) | Yalnızca paket güncellemelerinde (`-Syu`, `-U` ile yükseltme) |
| `all` | Güncelleme, yeni paket kurma ve paket kaldırma |

Kurulum sırasında Timeshift yapılandırılmamışsa, AUR'daki `timeshift-autosnap` paketi kuruluysa veya Timeshift kullanan başka bir pacman kancası bulunursa uyarı verilir.

## Kullanım

Kurulumdan sonra her `pacman -Syu`, `yay` ve `paru` işleminden önce otomatik snapshot alınır. Başka bir şey yapmanız gerekmez.

Betiğin komutları:

```bash
sudo ./timeshift-pacman-autosnap.sh install [--trigger upgrade|all]
sudo ./timeshift-pacman-autosnap.sh uninstall [--purge]
     ./timeshift-pacman-autosnap.sh status
     ./timeshift-pacman-autosnap.sh help
```

Kurulum sonrasında kurulu betik kendi adıyla da çalışır:

```bash
sudo timeshift-autosnap --force     # Bekleme/atlama kurallarını yok sayarak elle snapshot al
```

### Bir işlemde snapshot'ı atlamak

```bash
sudo env SKIP_AUTOSNAP=1 pacman -Syu
```

> **Not:** `sudo SKIP_AUTOSNAP=1 pacman -Syu` biçimi çoğu sudo yapılandırmasında ortam değişkenini geçirmez. Bu yüzden `env` kullanmak daha güvenilirdir.

### Durumu ve kayıtları görmek

```bash
sudo ./timeshift-pacman-autosnap.sh status   # Dosyalar, tetikleyiciler, ayarlar ve son snapshot
journalctl -t timeshift-autosnap             # Çalıştırıcının kayıtları
sudo timeshift --list                        # Tüm snapshot'lar
```

`status` komutu root olarak çalıştırıldığında, betiğin oluşturduğu snapshot'ları da listeler.

## Ayarlar

Ayarlar `/etc/timeshift-autosnap.conf` dosyasında tutulur. Değişiklikten sonra ek bir işlem gerekmez; bir sonraki pacman işleminde geçerli olur.

| Ayar | Varsayılan | Açıklama |
|---|---|---|
| `ENABLED` | `true` | `false` yapılırsa otomatik snapshot tamamen kapanır. |
| `MAX_SNAPSHOTS` | `5` | Betiğin oluşturduğu en fazla snapshot sayısı. `0` sınırsız demektir. |
| `MIN_INTERVAL_MINUTES` | `10` | Son snapshot'tan bu kadar dakika geçmeden yenisi alınmaz. `0` kapatır. |
| `ABORT_ON_FAIL` | `false` | `true` ise snapshot alınamazsa pacman işlemi iptal edilir. `false` ise uyarı verilip işlem devam eder. |
| `TAGS` | `O` | Timeshift etiketi: `O` ondemand, `B` boot, `H` hourly, `D` daily, `W` weekly, `M` monthly. |
| `QUIET` | `true` | `true` ise rsync çıktısı gizlenir. |

Ayar dosyası yeniden kurulumda korunur. Sıfırlamak için dosyayı silip `install` komutunu yeniden çalıştırın.

## Ek davranışlar

- **Aynı oturumda tek snapshot:** `yay` ve `paru` tek bir kurulum sırasında pacman'i birden çok kez çağırır. Betik, aynı AUR yardımcısı oturumu için yalnızca ilk çağrıda snapshot alır.
- **Minimum aralık:** `MIN_INTERVAL_MINUTES` içinde ardışık işlemler için tekrar snapshot alınmaz.
- **Kilit:** Aynı anda iki snapshot alınmasını önlemek için `flock` kullanılır. Kilit en fazla 15 dakika beklenir.
- **Güvenli temizlik:** Eski snapshot'ları silerken yalnızca betiğin oluşturduğu (`[pacman-autosnap]` etiketli) kayıtlara dokunulur. Timeshift'in kendi zamanlanmış snapshot'ları silinmez.
- **Açıklama:** Her snapshot'a işlemin adı ve ilk beş paketi yorum olarak eklenir, örneğin `[pacman-autosnap] yay öncesi: linux systemd mesa ... (+12)`.

## Kaldırma

```bash
sudo ./timeshift-pacman-autosnap.sh uninstall          # Kancayı ve çalıştırıcıyı kaldırır, ayarı bırakır
sudo ./timeshift-pacman-autosnap.sh uninstall --purge  # Ayar dosyasını ve durum dizinini de siler
```

Kaldırma, daha önce alınmış snapshot'ları silmez. Bunları `sudo timeshift --list` ile görebilir ve `sudo timeshift --delete` ile elle silebilirsiniz.

## Sorun giderme

**"Timeshift henüz yapılandırılmamış" uyarısı**
Yedek diski seçilmemiş demektir. `sudo timeshift-gtk` ile yapılandırın.

**Snapshot alınamıyor ve pacman işlemi duruyor**
`ABORT_ON_FAIL=true` ayarlıysa işlem, snapshot alınamadığında iptal edilir. Nedenini görmek için `journalctl -t timeshift-autosnap` komutuna bakın. Acil durumda işlemi `SKIP_AUTOSNAP=1` ile atlayabilirsiniz (bkz. [Kullanım](#bir-işlemde-snapshotı-atlamak)).

**Her işlemde iki snapshot alınıyor**
AUR'daki `timeshift-autosnap` paketi de kuruluysa olur. Kaldırın:

```bash
sudo pacman -R timeshift-autosnap
```

**Kanca çalışmıyor**
`status` komutuyla dosyaların yerinde olduğunu kontrol edin. Kanca dosyası `/etc/pacman.d/hooks/` altında olmalıdır. `timeshift` paketinin kurulu olduğundan da emin olun; kanca `Depends = timeshift` ile bağlıdır.

**Snapshot'ı geri yüklemek**
Geri dönmek için:

```bash
sudo timeshift --list
sudo timeshift --restore
```

Geri yükleme sonrasında sistemi yeniden başlatmanız gerekebilir.

## Geliştirici notları

- `DESTDIR` ortam değişkeni yalnızca test içindir. Dosyaları sahte bir köke kurar ve sistem kontrollerini atlar:
  ```bash
  DESTDIR=$(mktemp -d) ./timeshift-pacman-autosnap.sh install
  ```
- Çalıştırıcı şu ortam değişkenlerini okur: `TSA_CONFIG` (ayar dosyası yolu), `TSA_STATE_DIR` (durum dizini), `TSA_TIMESHIFT` (timeshift ikilisi yolu).
- Betik Bash ile yazılmıştır ve `set -euo pipefail` kullanır.

## Lisans

Bu proje [GNU General Public License v3.0](https://www.gnu.org/licenses/gpl-3.0.html) (GPL-3.0) altında lisanslanmıştır. Yazılımı özgürce kullanabilir, inceleyebilir, değiştirebilir ve dağıtabilirsiniz; ancak dağıttığınız değiştirilmiş sürümler de aynı lisans koşullarıyla dağıtılmalıdır.
