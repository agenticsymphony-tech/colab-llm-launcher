# GLM-5.3-Flash Uncensored — Multi-GPU Google Colab Başlatıcı

`glm53-colab`, **GLM-5.3-Flash Uncensored (321B)** modelini kendi özgün ve taşınabilir yöntemimizle Google Colab GPU makinelerinde (`A100`, `G4`, `L4`) çalıştırıp yerel makinenize güvenli SSH tüneliyle bağlayan araç takımıdır.

## Nasıl Çalışır? (Özgün Multi-GPU Yöntemi)

1. **Mevcut Oturumu Yeniden Kullanma:** `launch.sh` önce `colab status -s <session>` çalıştırır; oturum zaten açıksa yeni VM ayırmadan doğrudan bağlanır.
2. **Güvenli Çoklu GPU Seçimi (`--gpu auto`):** Yeni VM gerektiğinde şu sırayla tek deneme yapar:
   - `A100 --high-mem` (şekil reddedilirse tek seferlik standart `A100` fallback)
   - `G4` (`--high-mem` olmadan)
   - `L4` (`--high-mem` olmadan)
   - **Ban / Kota Koruması:** Her zaman `COLAB_CLI_ASSIGN_RETRIES=0` kullanır, döngüyle tekrar denemez ve `429` / `401` / `403` / kota / yetki hatalarında anında durur.
3. **Canlı Donanıma Göre Otomatik Derleme & Ayar (`remote_provision.sh`):**
   - VM üzerindeki `compute_cap` (`sm_80`, `sm_89`, `sm_120`) değerini otomatik okur ve `mw00/project-maya` hedefini bu mimari için derler (uygun ikili varsa yeniden derlemez).
   - Canlı VRAM, sistem RAM, CPU çekirdek sayısı ve `/content` disk alanına göre EXL3 quant (`2.51` / `3.05` / `4.05`), bağlam uzunluğu (`ctx`) ve GPU+RAM+SSD katmanlamasını OOM olmayacak şekilde otomatik ayarlar.
   - Sunucuyu yalnızca VM içinde `127.0.0.1:8090` üzerinde başlatır ve `/v1/models` `200 OK` verene kadar bekler.
4. **Dayanıklı Yerel Tünel (`tunnel.sh`):** `colab ssh --proxy-mode` üzerinden `127.0.0.1:18100 -> 127.0.0.1:8090` yönlendirmesi kurar, kopmalarda güvenli yeniden bağlanır ve sunulan model ID'sini `/v1/models` üzerinden otomatik algılar.

## Önkoşullar

- Kimlik doğrulaması yapılmış `google-colab-cli` (varsayılan `~/.local/bin/colab`, `COLAB_BIN` ile değiştirilebilir)
- `ed25519` SSH anahtarı (varsayılan `~/.ssh/id_ed25519_colab`; yoksa otomatik oluşturulur — Colab RSA anahtarları kabul etmez)

## Kurulum ve Hızlı Başlangıç

```bash
git clone https://github.com/m3lonxd/glm53-colab.git
cd glm53-colab
```

Arka planda tünel açarak başlatmak için:

```bash
./launch.sh --bg
```

Ön planda tünel açık kalsın isterseniz:

```bash
./launch.sh
```

Belirli parametrelerle başlatma örnekleri:

```bash
# A100 High-RAM üzerinde 3.05bpw quant ve 131K context ile
./launch.sh --gpu A100 --high-mem --quant 3.05 --ctx 131072 --bg

# Özel oturum adı ve yerel port ile
./launch.sh --session glm53-own --port 18100 --bg
```

## Script Seçenekleri

### `./launch.sh`

| Seçenek | Varsayılan | Açıklama |
|---|---|---|
| `--gpu` | `auto` | `auto`, `A100`, `G4`, `L4` |
| `--quant` | `auto` | `auto`, `2.51`, `3.05`, `4.05` |
| `--ctx` | `auto` | `auto`, `32768`, `65536`, `131072`, `262144` |
| `--port`, `-p` | `18100` | Yerel port (`127.0.0.1`) |
| `--remote-port` | `8090` | Colab VM üzerindeki port |
| `--session`, `-s` | `glm53-own` | Colab oturum adı |
| `--high-mem` | kapalı | Yüksek RAM şekli iste (`G4`/`L4` için otomatik yoksayılır) |
| `--bg` | kapalı | `/v1/models` hazır olunca tüneli arka planda bırakır |

### `./tunnel.sh`

Çalışan bir oturuma yalnızca SSH tüneli yeniden bağlamak için:

```bash
./tunnel.sh --session glm53-own --port 18100 --bg
```

PID ve log dosyaları `/tmp/glm53-colab-<session>-<port>.pid` ve `/tmp/glm53-colab-<session>-<port>.log` yollarında tutulur.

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
export OPENAI_API_KEY="not-needed"
```

### Anthropic API & Claude Code
```bash
export ANTHROPIC_BASE_URL="http://127.0.0.1:18100"
export ANTHROPIC_AUTH_TOKEN="not-needed"
export ANTHROPIC_API_KEY="not-needed"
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
