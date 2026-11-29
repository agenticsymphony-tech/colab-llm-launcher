<p align="center"><a href="./README.md">English</a> · <b>Türkçe</b></p>

# Colab LLM Launcher — Multi-Model & Multi-GPU Google Colab Başlatıcı

`colab-llm-launcher`, **Project Maya (`mw00/project-maya`)** motoru üzerinden dev açık ağırlıklı MoE modellerini (**GLM-5.3-Flash Uncensored 321B**, **MiniMax-M3.1-Flash 428B**, **Hy4-Flash 220B**, **Ling-3.2-air 128B**) Google Colab GPU makinelerinde (`A100`, `G4`, `L4`) çalıştırıp yerel makinenize güvenli SSH tüneliyle bağlayan özgün araç takımıdır.

## Desteklenen Modeller (`--model`)

| Model (`--model`) | Parametre | Desteklenen Quant'lar (`--quant`) | Yaklaşık Boyut | Motor | Öne Çıkanlar |
| --- | --- | --- | --- | --- | --- |
| **`glm53-uncensored`** *(varsayılan)* | 321B (18B aktif) | `auto`, `2.51`, `3.05`, `4.05` *(MikeRoz EXL3)* | ~98 / 118 / 154 GiB | `maya` | Sansürsüz (abliterated), A100 80GB High-RAM üzerinde canlı doğrulandı |
| **`minimax`** (`MiniMax-M3.1-Flash`) | 428B | `auto`, `maya-xs`, `maya-s` *(Maya GGUF)* | ~87 / 114 GiB | `maya-mm3` | 1M eğitimli bağlam, `--ablation on` ile çalışma zamanı refusal-ablation desteği |
| **`hy4`** (`Hy4-Flash`) | 220B | `auto`, `maya-xs`, `maya-s`, `maya-m`, `maya-l` | ~101 – 142 GiB | `maya-hy4` | Multimodal (`mmproj` vision) + DFly2/MTP drafter |
| **`ling`** (`Ling-3.2-air`) | 128B | `auto`, `maya-s`, `maya-m`, `maya-l` | ~34 / 43 / 55 GiB | `maya-ling` | Tamamı 80 GB A100 VRAM içine sığar, multimodal (`mmproj`) destekli |

Desteklenen modelleri terminalde görmek için:

```bash
./launch.sh --list-models
```

## Nasıl Çalışır? (Özgün Multi-GPU Yöntemi)

1. **Mevcut Oturumu Yeniden Kullanma:** `launch.sh` önce `colab status -s <session>` çalıştırır; oturum zaten açıksa yeni VM ayırmadan doğrudan bağlanır.
2. **Güvenli Çoklu GPU Seçimi (`--gpu auto`):** Yeni VM gerektiğinde G4 yoğunluğunu atlayacak şekilde şu sırayla tek deneme yapar:
   - `A100 --high-mem` (şekil reddedilirse tek seferlik standart `A100` fallback)
   - `G4` (`--high-mem` olmadan)
   - `L4` (`--high-mem` olmadan)
   - **Ban / Kota Koruması:** Her zaman `COLAB_CLI_ASSIGN_RETRIES=0` kullanır, döngüyle tekrar denemez ve `429` / `401` / `403` / kota / yetki hatalarında anında durur.
3. **Canlı Donanıma Göre Otomatik Derleme & Ayar (`remote_provision.sh`):**
   - VM üzerindeki `compute_cap` (`sm_80`, `sm_89`, `sm_120`) değerini otomatik okur ve `mw00/project-maya` hedefini bu mimari için derler.
   - `glm53-uncensored` için canlı VRAM, sistem RAM, CPU ve `/content` disk alanına göre EXL3 quant (`2.51` / `3.05` / `4.05`), bağlam uzunluğu ve VRAM+RAM yerleşimini OOM olmayacak şekilde otomatik ayarlar.
   - `minimax`, `hy4` ve `ling` için Project Maya'nın yerleşik `maya.py --setup --yes --no-start` akışını SHA-256 doğrulamalı olarak çalıştırır.
   - Sunucuyu yalnızca VM içinde `127.0.0.1:8090` üzerinde başlatır ve `/v1/models` `200 OK` verene kadar bekler (`READY_TIMEOUT`, varsayılan `1200s`).
4. **Dayanıklı Yerel Tünel (`tunnel.sh`):** `colab ssh --proxy-mode` üzerinden `127.0.0.1:18100 -> 127.0.0.1:8090` yönlendirmesi kurar, arka planda `setsid` ile ayrışır ve sunulan model ID'sini `/v1/models` üzerinden otomatik algılar.

## Önkoşullar

- Kimlik doğrulaması yapılmış `google-colab-cli` (varsayılan `~/.local/bin/colab`, `COLAB_BIN` ile değiştirilebilir)
- `ed25519` SSH anahtarı (varsayılan `~/.ssh/id_ed25519_colab`; yoksa otomatik oluşturulur — Colab RSA anahtarları kabul etmez)

## Kurulum ve Hızlı Başlangıç

```bash
git clone https://github.com/m3lonxd/colab-llm-launcher.git
cd colab-llm-launcher
```

### Model Başlatma Örnekleri

```bash
# 1. GLM-5.3-Flash Uncensored (321B, varsayılan)
./launch.sh --bg

# 2. MiniMax-M3.1-Flash (428B) — otomatik veya Maya-S quant ile
./launch.sh --model minimax --bg
./launch.sh --model minimax --quant maya-s --ablation on --bg

# 3. Hy4-Flash (220B, multimodal)
./launch.sh --model hy4 --quant maya-m --bg

# 4. Ling-3.2-air (128B — 80GB VRAM içine tam sığar)
./launch.sh --model ling --quant maya-l --bg

# Belirli GPU ve bağlam uzunluğu ile
./launch.sh --model glm53-uncensored --gpu A100 --high-mem --quant 3.05 --ctx 131072 --bg
```

> **Disk notu:** Google Colab'ın `/content` diski ~236 GB'tır. Aynı oturum içinde büyük bir modelden (örn. `glm53-uncensored`) başka bir büyük modele (örn. `minimax` / `hy4`) geçecekseniz yeni bir Colab oturumu açmanız veya VM içindeki eski `/content/models/*` klasörünü temizlemeniz gerekir.

## Script Seçenekleri

### `./launch.sh`

| Seçenek | Varsayılan | Açıklama |
| --- | --- | --- |
| `--model`, `-m` | `glm53-uncensored` | `glm53-uncensored`, `minimax`, `hy4`, `ling` |
| `--list-models` | — | Desteklenen modelleri ve örnekleri listeler |
| `--gpu` | `auto` | `auto`, `A100`, `G4`, `L4` |
| `--quant` | `auto` | Modele göre quant (`--list-models` ile görün) |
| `--ctx` | `auto` | `auto`, `32768`, `65536`, `131072`, `262144` |
| `--ablation` | `auto` | `auto`, `on`, `off` (Maya refusal ablation ayarı) |
| `--port`, `-p` | `18100` | Yerel port (`127.0.0.1`) |
| `--remote-port` | `8090` | Colab VM üzerindeki port |
| `--session`, `-s` | `glm53-own` | Colab oturum adı |
| `--high-mem` | kapalı | Yüksek RAM şekli iste (`G4`/`L4` için otomatik yoksayılır) |
| `--bg` | kapalı | `/v1/models` hazır olunca tüneli arka planda bırakır |

### `./tunnel.sh`

Çalışan bir oturuma yalnızca SSH tünelini yeniden bağlamak için:

```bash
./tunnel.sh --session glm53-own --port 18100 --bg
```

PID ve log dosyaları çalışma zamanı betiklerinde `/tmp/glm53-colab-<session>-<port>.pid` ve `/tmp/glm53-colab-<session>-<port>.log` yollarında tutulur.

## Bağlantı Ayarları (Web UI, OpenAI & Claude Code)

Tünel hazır olduğunda `tunnel.sh` otomatik algılanan model adıyla kopyala-yapıştır komutları yazdırır:

### Web UI
Tarayıcıda açın:
```text
http://127.0.0.1:18100/
```

### OpenAI Uyumlu İstemciler
```bash
export OPENAI_BASE_URL="http://127.0.0.1:18100/v1"
export OPENAI_API_KEY="sk-local"
```

### Anthropic API & Claude Code
```bash
export ANTHROPIC_BASE_URL="http://127.0.0.1:18100"
export ANTHROPIC_AUTH_TOKEN="sk-local"
export ANTHROPIC_API_KEY="sk-local"
claude --model "<v1-models-ciktisindaki-model-id>"
```

### Canlı API Doğrulama
```bash
./test_api.sh
```

## Durdurma ve Maliyet Güvenliği (`./stop.sh`)

Colab Compute Unit harcamasını durdurmak için işiniz bittiğinde **mutlaka** çalıştırın:

```bash
./stop.sh --session glm53-own --port 18100
```

`stop.sh`:
1. Yerel tünel PID ve SSH port yönlendirmelerini kapatır.
2. `colab stop -s <session>` ile uzak VM'i sonlandırır.
3. `colab sessions` ve `colab usage` çıktılarını yazdırarak aktif oturum kalmadığını ve saatlik ücretin `0.00/hr` olduğunu doğrular.

---

## m3lon'un diğer projeleri

[Computer Use Linux](https://github.com/m3lonxd/computer-use-linux) ([site](https://computeruselinux.vercel.app)) · [Zen Browser Lite](https://github.com/m3lonxd/zen-browser-lite) ([site](https://zenbrowserlite.vercel.app)) · [NexGuard](https://github.com/m3lonxd/nexguard) ([site](https://nexguard.duckdns.org)) · [MAD68 HE Studio](https://github.com/m3lonxd/mad68-linux) · [YouTube](https://www.youtube.com/@m3lonxd)

---

Maintained by [m3lon (m3lonxd)](https://github.com/m3lonxd).
