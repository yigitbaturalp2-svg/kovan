<div align="center">

# ⬢ Kovan

**herdr için ajan ve skill paneli.** Hangi ajan çalışıyor, hangisi onay bekliyor, hangi skill hangi ajanda: hepsi tek ekranda, terminalde.

[![test](https://github.com/yigitbaturalp2-svg/kovan/actions/workflows/test.yml/badge.svg)](https://github.com/yigitbaturalp2-svg/kovan/actions/workflows/test.yml)
![Zig 0.16](https://img.shields.io/badge/Zig-0.16-f7a41d)
![boyut](https://img.shields.io/badge/ikili-~650%20KB-2ea44f)
![alt süreç](https://img.shields.io/badge/alt%20s%C3%BCre%C3%A7-0-2ea44f)
![platform](https://img.shields.io/badge/macOS%20%7C%20Linux-arm64%20%7C%20x86__64-555)

<img src="belgeler/kovan.gif" alt="Kovan: Ajanlar, Skiller ve İstatistik sekmeleri" width="900">

</div>

## Ne yapar?

| Sekme | Gösterdiği |
|---|---|
| **1 Ajanlar** | Her ajanın durumu (çalışıyor / onay bekliyor / bitti / boşta), bu durumda ne kadardır olduğu, toplam çalışma ve bekleme süresi, kaç kez onay istediği, ortalama bekleme süresi ve son 10 dakikanın çizelgesi. Enter ile o ajanın bölmesine geçersin. |
| **2 Skiller** | Skill × ajan tablosu: `●` etkin, `◆` ajanlar arasında içeriği farklı, `○` kapalı, `·` yok. **Boşluk** skill'i kapatır/açar, **c** başka ajana kopyalar, **/** arar. |
| **3 İstatistik** | Son 24 saatte ajan türü başına çalışma/bekleme süreleri, ajan başına skill sayısı, en çok paylaşılan skill ve Kovan'ın kendi hızı (ilk ekran, bellek, işlemci, alt süreç sayısı) canlı. |

Desteklenen skill klasörleri: Claude (`~/.claude/skills`), Codex (`~/.codex/skills`), ortak `~/.agents/skills`, Gemini, OpenCode, Cursor, Copilot, Pi. Yalnızca bilgisayarda kurulu olan ajanlar gösterilir.

Kapatılan skill silinmez; `~/.local/state/kovan/kapali/<ajan>/` altına taşınır ve boşlukla aynı yere geri gelir.

## Neden hızlı?

<img src="belgeler/hiz.svg" alt="Hız karşılaştırması: Kovan 2,5 ms ve 2 MB; skillshare panelinin bir yenilemesi 249 ms ve 31 MB" width="760">

| | Kovan | skillshare paneli (bir yenileme) |
|---|---|---|
| Süre | **2,5 ms** | 249 ms |
| En yüksek bellek | **2,0 MB** | 31 MB |
| İşlemci zamanı | **2,0 ms** | 241 ms |
| Başlatılan süreç | **0** (açılışta bir kez tarar) | 11 (8 `skillshare … --json` + git) |
| Ne sıklıkla | yalnızca bir şey değişince | açıkken 20 saniyede bir |

Ölçüm: aynı deneme verisi (4 ajan klasörü, 25 skill), `hyperfine` ile 20 tekrar, Apple M serisi, macOS. Kovan tarafı `kovan durum --json` (tüm tarama dahil), skillshare tarafı panelin bir yenilemede çalıştırdığı komutların aynısı: [`belgeler/ss-yenile.sh`](belgeler/ss-yenile.sh). Ham sonuçlar [`belgeler/hiz-olcum.json`](belgeler/hiz-olcum.json), grafiği üreten betik [`belgeler/grafik.py`](belgeler/grafik.py).

### Gerçek herdr-app penceresinde, 1 dakika

Yukarıdaki ölçüm tek bir yenilemeyi ölçüyor. Bunu bir de gerçek kullanımda denedim: aynı herdr-app penceresine hem skillshare'in yayımlanmış panelini (galerideki `skillshare-mod`, kendi tarifine göre kuruldu) hem Kovan'ı ekledim ve her durumu 60 saniye ölçtüm.

| Durum (60 sn) | Başlayan süreç | skillshare + git çağrısı | İşlemci zamanı (herdr-app + herdr-core + panel) |
|---|---|---|---|
| İki panel de kapalı (taban) | 175 | 0 | 0,85 sn |
| **skillshare paneli açık** | **478** | **66** | **9,82 sn** |
| **Kovan açık** | 220 | **0** | **0,70 sn** |

- skillshare paneli açıkken pencere dakikada yaklaşık **9 saniye fazladan işlemci** harcıyor (bir çekirdeğin %15'i) ve dakikada **~300 fazladan süreç** başlatıyor.
- Kovan açıkken değerler tabanla aynı. Kovan'ın kendisi bu bir dakikada **0,03 sn** işlemci ve **2,3 MB** bellek kullandı, hiç süreç başlatmadı.
- "Başlayan süreç" bilgisayarın tamamında sayılır, bu yüzden tabanda da macOS'un kendi işleri görünür (dakikada ~175); fark önemli olan. skillshare ve git çağrıları, araya konan küçük sayaç betikleriyle tek tek sayıldı. Ölçüm betiği: [`belgeler/pencere-olc.sh`](belgeler/pencere-olc.sh).

Adil olmak için: skillshare çok daha fazlasını yapar (kurma, eşitleme, MCP, git). Kovan onun yerine geçmeye çalışmıyor; herdr'nin içinde sürekli açık durabilecek kadar hafif bir gösterge ve hızlı bir yönetici olmayı hedefliyor.

Hızın kaynağı:

- **Yoklama yok.** Kovan herdr'ye bir kez abone olur (`events.subscribe`); ekran yalnızca bir ajanın durumu değişince ya da bir tuşa basınca yeniden çizilir.
- **Alt süreç yok.** Skill klasörlerini kendisi okur. Bir klasörün değişme zamanı (mtime) değişmedikçe yeniden taramaz.
- **Tek, küçük ikili.** Zig ile yazıldı, yalnızca libc'ye bağlı, ~650 KB. Çalışma anında ek bir şey gerekmez.
- **Titremeyen ekran.** Her kare tek parça yazılır (senkron çıktı), terminal ara durum göstermez.

## Nasıl çalışır?

```mermaid
flowchart LR
    subgraph herdr["herdr (TUI) veya herdr-app"]
        A1[claude] & A2[codex] & A3[gemini] -->|durum| S[(herdr soketi)]
    end
    S -- "events.subscribe<br/>(tek bağlantı, olay akışı)" --> K
    F[("~/.claude/skills<br/>~/.codex/skills<br/>~/.agents/skills …")] -- "okuma, mtime değişince" --> K
    subgraph K["Kovan (tek süreç)"]
        H[herdr.zig<br/>ajan durumları, süreler] --> E[main.zig<br/>ekran]
        SK[skills.zig<br/>skill envanteri] --> E
        H --> G[(gecisler.log<br/>24 saatlik geçmiş)]
    end
    E -- "Enter: agent.focus" --> S
```

Kovan iki ortamda da çalışır ve hangisinde açıldığını kendisi anlar:

- **herdr (TUI)**: `~/.config/herdr/herdr.sock`, `pane.list` + `agent.list` + `events.subscribe`.
- **herdr-app**: herdr-core soketi (`HC_TERMINAL_SOCKET`), JSON-RPC `events.subscribe` (anlık görüntü + olaylar). Enter, herdr-app'in kontrol soketiyle ajanın bölmesine geçer.

Durum geçişleri `~/.local/state/kovan/gecisler.log` dosyasına eklenir; İstatistik sekmesi son 24 saati buradan hesaplar.

## Kurulum

### herdr (TUI) eklentisi

```bash
herdr plugin install yigitbaturalp2-svg/kovan
```

Kurulumda Zig 0.16 varsa kaynaktan derlenir, yoksa bu deponun sürüm sayfasından işletim sistemine uygun ikili indirilir ve SHA-256 ile doğrulanır. Sonra herdr'de Kovan'ı açılır pencere (`panel`) ya da yan bölme (`yan`) olarak açabilirsin.

### herdr-app modu

<img src="herdr-app-mod/preview.png" alt="herdr-app içinde Kovan: altta sayaç çubuğu, sağda Kovan paneli" width="900">

1. `kovan` ikilisini PATH'e koy (aşağıdaki "Tek başına" bölümü).
2. `herdr-app-mod/mods/kovan` klasörünü `~/.config/herdr-app/mods/` altına kopyala.
3. herdr'nin hazır düzenleri yeni mod almaz; düzeni kopyala ve çubuğu ekle (ayrıntı [`herdr-app-mod/RECIPE.md`](herdr-app-mod/RECIPE.md)):
   ```bash
   herdr-app do layout.clone --name main --as main-kovan
   # sonra ~/.config/herdr-app/layouts/main-kovan.json içinde work-bottom'dan önce şu bloğu ekle:
   # {"type":"block","id":"kovan-bar","size":{"px":26},"content":{"mod":"kovan"}}
   ```
4. İstersen `keys.json`'a kısayol ekle: `"ctrl-shift-k": "kovan.open"`.

Alttaki çubuk çalışan / onay bekleyen / biten / boştaki ajanları sayar. Tıklayınca (ya da `⌃⇧K`) Kovan sağda açılır; zaten açıksa ona geçer, ikinci kopya açmaz.

### Tek başına

```bash
# hazır ikili (macOS/Linux, arm64/x86_64): sürüm sayfasından kovan-<mimari>-<sistem>
# ya da kaynaktan:
git clone https://github.com/yigitbaturalp2-svg/kovan && cd kovan
zig build              # varsayılan ReleaseFast, çıktı: zig-out/bin/kovan
zig build test
```

## Kullanım

```text
kovan                 paneli aç (herdr içinde ya da dışında)
kovan durum           tek satır özet
kovan durum --json    betikler için: ajanlar, skill sayıları, farklı sürümler, tarama süresi
kovan --version
```

| Tuş | İş |
|---|---|
| `1` `2` `3`, `Tab` | sekme değiştir |
| `↑↓` / `jk`, `←→` / `hl` | seç |
| `Enter` | seçili ajanın bölmesine git |
| `Boşluk` | skill'i kapat / aç |
| `c` | skill'i seçili ajana kopyala (en yeni etkin kopyadan) |
| `/` | ara |
| `r` | yeniden tara |
| `q` | çık |

Ortam değişkenleri: `KOVAN_KAYNAK=herdr|core` (kaynağı zorla seç), `HC_SOCKET` (herdr-core soketi), `KOVAN_STATE_DIR` (durum klasörü).

## Kendin dene (1 dakika)

Gerçek ajan çalıştırmana gerek yok.

**herdr (TUI) ile:**

```bash
python3 demo/ajan-simulasyonu.py
```

Bu betik herdr'de bir çalışma alanı ve dört bölme açar, claude / codex / gemini / opencode durumlarını rastgele değiştirir. Başka bir bölmede `kovan` çalıştır.

**herdr-app ile:** birkaç terminal aç, her birinde farklı bir ad ver:

```bash
bash demo/sahte-ajan.sh claude
```

## Proje yapısı

```text
src/
  main.zig      ekran, sekmeler, tuşlar, `kovan durum`
  herdr.zig     herdr ve herdr-core bağlantısı, ajan durumları, 24 saatlik geçmiş
  skills.zig    skill envanteri, aç/kapat, kopyala, farklı sürüm tespiti
  sys.zig       libc yardımcıları (terminal, dosya, zaman)
herdr-plugin.toml, kur.sh   herdr (TUI) eklentisi
herdr-app-mod/              herdr-app modu (galeri tarifi + önizleme)
demo/                       sahte ajanlar
belgeler/                   GIF, hız ölçümü ve betikleri
```

## Lisans

MIT · Hüseyin Baturalp Yiğit (23291030)
