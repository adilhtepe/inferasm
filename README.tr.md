<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/img/logo/logo-dark.svg">
  <img src="docs/img/logo/logo-light.svg" alt="inferasm: bacakları pin olan bir çip" height="128">
</picture>

[English](README.md) · **Türkçe** · [Web sayfası](https://adilhtepe.github.io/inferasm/tr/)

# inferasm

**Açık dil modelleri için, baştan sona x86-64 assembly ile yazılmış bir sunucu: kütüphane yok,
libc yok, 1059 KB'lık tek bir statik program.**

inferasm, dil modellerini, karar modellerini ve embedding modellerini GGUF dosyalarından okur,
yalnız işlemcide çalıştırır ve OpenAI uyumlu bir API ile sunar. On bir mimariyi tanır: 0,6
milyar parametreli Qwen3'ten 35 milyar parametreli bir uzman karışımı (mixture-of-experts) olan
Qwen4-35B-A3B'ye kadar. Tek bir derleme, AVX ve F16C'si olan her x86-64 Linux makinesine kendini
uydurur; 64 bit ARM için de bir taşıması vardır.

- **Birçok model.** Llama, Qwen, Mistral, SmolLM3, Granite ve DeepSeek-R1 damıtmaları; uzmanlı
  ya da uzmansız. Hangilerinin neye karşı sınandığı [Modeller](#modeller) bölümündedir.
- **Sohbet.** `/v1/chat/completions`: akışlı yanıt, şemasına bağlı tutulan araç çağrıları ve JSON
  yanıtlar, istenirse akıl yürütme, `logprobs` ve bilinen örnekleme ayarları. Sunucu yayımlanmış
  667 sohbet şablonunu tanır ve her birinin istemini kendisi yazar; bunların dışındaki şablonları
  çalıştırır.
- **Kararlar.** Bir metin, bir soru ve seçenekleri girer; istem bir kez okunur, metin
  üretilmeden her seçenek için bir olasılık çıkar.
- **Embedding'ler**, bunun için eğitilmiş bir modelle: Qwen3-Embedding-0.6B. Tam ya da
  kısaltılmış vektörler, metinden ya da token numaralarından; birçok metnin ortak yönergesi
  bir kez okunur.
- **Saklanan konuşmalar.** Önceki bir konuşmayı sürdüren istek yalnız yeni token'larının
  bedelini öder.
- **Birçok makine için tek derleme.** Program açılırken işlemciyi, çekirdekleri ve belleği
  tanır, uygun hesap rutinlerini seçer; AVX'ten AVX-512'ye kadar.
- **Qwen4-35B-A3B için daha fazlası.** Bu modelin kendine ait bir ileri geçişi vardır: metni düz
  üretiminkiyle birebir aynı olan spekülatif üretim, GGUF biçiminde aynı anda en çok sekiz tane
  LoRA uyarlayıcısı, aynı anda dört istek, 262.144 token'lık bağlam ve sunucu yeniden başlasa da
  geçerli kalan konuşmalar.

Programın adı 2026-12-28'e kadar q4asm idi ([D107](docs/decisions.md#d107)). O günden önceki
kayıtlarda eski ad durur; bir kurulumun ya da dosyanın programa eski adla verdiği ayarlar
hâlâ kabul edilir ([docs/usage.md](docs/usage.md)).

**Bu sayfada:** [Modeller](#modeller) · [Hızlı başlangıç](#hızlı-başlangıç) ·
[Sonuçlar](#sonuçlar) · [Nasıl çalışır](#nasıl-çalışır) · [Makineler](#makineler) ·
[Testler](#testler) · [Durum ve sınırlar](#durum-ve-sınırlar) ·
[Nereden geliyor](#nereden-geliyor) · [Depo düzeni](#depo-düzeni) · [Belgeler](#belgeler)

Bağlantı verilen belgeler İngilizcedir. Bu sayfa ile [İngilizcesi](README.md) çelişirse
İngilizcesi geçerlidir.

## Modeller

Belirleyici olan, GGUF dosyasının `general.architecture` alanında adını verdiği mimaridir. Son
sütun, llama.cpp ile karşılaştırılan dosyaları verir; karşılaştırılan şey token'lar ve
logit'ler, üretilen metin ya da vektörlerdir:

| Modeller | Mimari | llama.cpp ile karşılaştırılan |
|---|---|---|
| Qwen4-35B-A3B | `qwen4exp` | Modelin kendisi: tokenizer, 40 bloğun hepsi, logit'ler |
| Qwen2.5, Qwen3 | `qwen2`, `qwen3` | Qwen2.5 0.5B ve 1.5B, Qwen3 0.6B ve 4B |
| Qwen3.5 ve ondan yapılmış karar modelleri | `qwen35` | Karar-4B |
| Llama 3 ile 3.3 arası | `llama` | Llama 3.2 1B ve 3B |
| DeepSeek-R1 damıtmaları | `qwen2`, `qwen3`, `llama` | DeepSeek-R1-Distill-Qwen 1.5B |
| SmolLM3 | `smollm3` | SmolLM3 3B |
| SmolLM2, Falcon 3, Seed-Coder | `llama` | SmolLM2 135M |
| Granite 3 ve 4 | `granite`, `granitemoe` | Granite 3.1 2B ve 1B-A400M, Granite 4.2 3B |
| Uzmanlı Qwen2 ve Qwen3 | `qwen2moe`, `qwen3moe` | Dört Qwen3 0.6B'den oluşan bir karışım |
| Mistral 7B, Mixtral, Nemo, Small 3 ile 3.2 arası, Magistral, Devstral; TinyLlama, Yi | `llama` | Kendi ağırlıklarıyla henüz yok |
| Ministral 3, Devstral Small 2 | `mistral3` | Kendi ağırlıklarıyla henüz yok |
| Qwen3-Embedding | `qwen3` | Qwen3-Embedding-0.6B |

Dosya adı verilmeyen satırlarda ileri geçiş rastgele ağırlıklı küçük modellerle, tokenizer ve
sohbet şablonu ise yayımlanmış dosyalarınkiyle sınandı. Yayımlanan boyutlarına göre 70B'ye kadar
Llama 3 ile 3.3 arası, 72B'ye kadar Qwen2.5 ve 32B'ye kadar Qwen3 programın sınırları içindedir;
9 milyar parametrenin üstünde yalnız Qwen4-35B-A3B çalıştırıldı. Boyutları Qwen4-35B-A3B'ninkilerden
farklı bir `qwen4exp` dosyası yüklenirken reddedilir.

Qwen4-35B-A3B'nin yalnız onun için yazılmış bir ileri geçişi vardır. Öteki bütün modeller,
boyutlarını dosyadan okuyan ikinci bir geçişte çalışır; bu yüzden ikisi aynı şeyleri sunmaz:

| | Qwen4-35B-A3B | Öteki bütün modeller |
|---|---|---|
| Bağlam | 262.144 token | Dosyanınki, en çok 32.768 token |
| Sohbet istekleri | Aynı anda dört, fazlası kuyrukta | Aynı anda bir, fazlası kuyrukta |
| Spekülatif üretim, LoRA uyarlayıcıları | Var | Yok |
| Saklanan konuşmalar | Bellekte, `-k` ile dosyada da | Bellekte |
| Araçlar | Var | Aşağıda sayılan şablonlarla |
| İstenirse akıl yürütme | Var | Modelin şablonunda varsa |
| Kararlar | Var | Var |
| Embedding'ler | Yok | Bunun için eğitilmiş bir modelle |

**Sohbet şablonları.** Sunucu yayımlanmış 667 şablonu tanır ve istemlerini kendisi yazar;
Qwen2.5, Qwen3, Qwen3.5, Llama 3, SmolLM3, Granite, DeepSeek-R1 damıtmaları, Mistral, QwQ,
MiniCPM5, Vicuna ve Zephyr'inkiler bunların arasındadır ([D113](docs/decisions.md#d113), [D143](docs/decisions.md#d143), [D146](docs/decisions.md#d146), [D153](docs/decisions.md#d153)).
Başka bir şablonu, gerisi gibi assembly ile yazılmış bir Jinja yorumlayıcısı çalıştırır
([D154](docs/decisions.md#d154)). İstemler, aynı şablonlardan jinja2'nin ürettikleriyle
karşılaştırıldı; hem tanınanlar hem de yayımlanmış olarak bulunan 276 başka şablon için. Bu
modellerin çoğu çalıştırılmadı.

**Araçlar.** Araçlar tanınan şablonların 255'inde çalışır: Qwen2.5, Qwen3, Qwen3.5-3.8,
Qwen3-Coder, Llama 3.1 ve 3.2, Granite 4, Mistral Nemo, Small 2409 ve 3.2, Ministral 3,
Magistral ve Devstral'inkiler ile QwQ, MiMo, MiniCPM5 ve Nanbeige'inkilerin de aralarında olduğu
60 şablon daha. Yorumlanan bir şablonda da, çağrıları sunucunun okuduğu bir biçimde ya da llm-jp
modelleri gibi bir kanalda ([D160](docs/decisions.md#d160)) yazıyorsa çalışır: o 276 şablonun
157'sinde. Bir gramer çağrıları isteğin araçlarına, argümanları da aracın JSON şemasına bağlar
([D162](docs/decisions.md#d162), [D163](docs/decisions.md#d163)); şemasına uyulması sağlanamayan bir
araçta yalnız adlar ve türler tutulur, sunucu da bunu stderr'e yazar
([D129](docs/decisions.md#d129) ile [D133](docs/decisions.md#d133) arası,
[D137](docs/decisions.md#d137), [D147](docs/decisions.md#d147), [D149](docs/decisions.md#d149),
[D151](docs/decisions.md#d151), [D152](docs/decisions.md#d152), [D154](docs/decisions.md#d154)).
Bütün biçimler, tokenizer'lar ve sınırlar [docs/usage.md](docs/usage.md#with-another-model)
sayfasındadır.

## Hızlı başlangıç

**Gerekenler:** AVX ve F16C'si olan x86-64 Linux, GNU binutils (`as`, `ld`, `size`), `make`,
`awk` ve [yukarıdaki mimarilerden](#modeller) birinde bir GGUF dosyası. Denemek için Qwen3 0.6B
gibi küçük bir model yeter.

Derleyin:

```bash
make
```

Makinenizde ne bulduğuna ve buna göre ne seçtiğine bakın:

```bash
./inferasm env
```

Sunucuyu bir modelle başlatın:

```bash
./inferasm serve 8189 /path/to/Qwen3-0.6B-Q8_0.gguf
```

Bir şey sorun:

```bash
curl -s http://127.0.0.1:8189/v1/chat/completions -H 'Content-Type: application/json' -d '{
  "messages": [{"role": "user", "content": "Explain what a cache line is in two sentences."}],
  "max_tokens": 120
}'
```

Her OpenAI istemcisi aynı biçimde kullanılır. Sunucu yalnız 127.0.0.1 adresini dinler. Seçenekler
komuttan önce yazılır, örneğin `./inferasm -t 8 serve ...`; hepsi, bir ajan çerçevesi için
gereken ayarla birlikte [docs/usage.md](docs/usage.md) sayfasındadır.

### Büyük model

Parçalı bir modelin bütün dosyaları sırayla verilir. Qwen4-35B-A3B'nin geçişi,
`Qwen4-35B-A3B-Uncensored-Heretic-UD-Q4_K_XL` modelinin iki parçasıyla yazıldı ve ölçüldü;
ikisi birlikte 36 GB:

```bash
./inferasm -s auto serve 8189 /path/to/model-00001-of-00002.gguf /path/to/model-00002-of-00002.gguf
```

### Kararlar

Aynı sunucunun `POST /v1/systemone` yolu, bir metin hakkındaki soruları seçeneklerinin
olasılıklarıyla yanıtlar: evet ya da hayır (`noul`), birkaç seçenekten biri (`choice`) ya da
bir ölçekte bir yer (`score`).

```bash
curl -s http://127.0.0.1:8189/v1/systemone -d '{
  "state": "Could you send me a copy of the invoice of March?",
  "questions": {"request": {"type": "noul", "instructions": "Does the message ask for something?"}}
}'
```

Sunucunun sohbet ettiği her model bu soruları yanıtlar ([D108](docs/decisions.md#d108),
[D120](docs/decisions.md#d120)); en iyisi bunun için eğitilmiş olanıdır: 2,7 GB'lık Karar-4B,
uydurma deneme metinlerinde 35B model kadar iyidir ([D123](docs/decisions.md#d123)). Olasılıklar
modelin kendi olasılıklarıdır, kalibre edilmemiştir. Önemli kararlar için eşiği kendi etiketli
metinlerinizle seçin ([docs/usage.md](docs/usage.md#decisions)).

### Embedding'ler

Dil modelinin yerine embedding için eğitilmiş bir model verilirse aynı program onun sunucusu
olur ([docs/usage.md](docs/usage.md#embeddings), [D109](docs/decisions.md#d109)):

```bash
./inferasm serve 8190 /path/to/Qwen3-Embedding-0.6B-Q8_0.gguf
```

```bash
curl -s http://127.0.0.1:8190/v1/embeddings -d '{"input": ["a text", "another one"]}'
```

### Komut satırında

`gen`, sunucu olmadan metin yazar; her seferinde en olası token'ı seçer ve sohbet şablonu
kullanmaz:

```bash
./inferasm gen 32 "The capital of France is" /path/to/Qwen3-0.6B-Q8_0.gguf
```

### Servis olarak

`deploy/install`, makineye ve modele uygun bir systemd kullanıcı servisi hazırlar. `plan` her
seçimi gerekçesiyle gösterir ve hiçbir şeyi değiştirmez; yerine `apply` yazılırsa kurar
([docs/usage.md](docs/usage.md#as-a-service)).

```bash
./deploy/install plan --model /path/to/model-00001-of-00002.gguf
```

## Sonuçlar

Hız, modele ve makineye bağlıdır. Bu bölümdeki llama.cpp karşılaştırmaları ilk sunucudandır:
2 x Xeon E5-2697 v2 (24 çekirdek, AVX var, AVX2 yok), 128 GB DDR3-1600. Öteki makinelerin
verdikleri [Makineler](#makineler) bölümündedir.

### Küçük modeller

İki sunucu da aynı dosyayla, 24 iş parçacığı, tek yuva ve sıcaklık 0 ile; 983 ya da 987
token'lık bir istem ve 96 token'lık bir yanıt, üç isteğin ortancası (2026-12-28,
[D115](docs/decisions.md#d115)):

| Saniyede token, istem / yanıt | llama.cpp sunucusu | inferasm |
|---|---|---|
| Qwen3 0.6B, F16 | 434 / 29,0 | 506 / 51,6 |
| Qwen2.5 0.5B, F16 | 616 / 40,1 | 666 / 62,9 |
| Qwen2.5 0.5B, Q4_K_M | 285 / 26,3 | 762 / 110 |
| Llama 3.2 1B, F16 | 260 / 19,5 | 258 / 31,3 |
| Llama 3.2 1B, Q4_K_M | 284 / 38,9 | 332 / 88,2 |

12 iş parçacığıyla ve daha uzun bir istemle ölçülenler:
[docs/performance.md](docs/performance.md#other-models).

### Qwen4-35B-A3B

2013'ten kalma iki soketli bir Xeon sunucu olan bu makinede motor, 2026-12-07'de aynı model
dosyasıyla art arda yapılan ölçümde llama.cpp'den 1,4 ile 2 kat hızlı metin üretti; metnin
kalitesi aynıydı. O günden beri daha da hızlandı. Tablo: 24 iş parçacığı, sıcaklık 0, HTTP uç
noktası üzerinden.

![Üretim hızı: inferasm ve llama.cpp](docs/img/tr/speed.svg)

| İstek (üretim, saniyede token) | llama.cpp sunucusu | inferasm | inferasm `-s auto` |
|---|---|---|---|
| 430 token'lık bir dosyanın tek bir ad değiştirilerek yeniden yazılması | 23,3 | 71,4 | 72,2 |
| Yeni kod | 16,3 | 36,9 | 40,1 |
| Türkçe düz yazı | 15,4 | 29,5 | 30,2 |
| İngilizce düz yazı | | 29,8 | 29,6 |
| Sunucunun daha önce yaptığı bir iş, yeni bir konuşmada | | 42,7 | 43,7 |
| 65.000 ile 72.000 token arası bir konuşmada sıradaki yanıt | | 43,1 | 43,7 |
| İstem işleme | 32 ile 46 arası | 72 ile 104 arası | |

- **İki program aynı gün ölçülmedi.** llama.cpp, kendi spekülatif üretimiyle 2026-12-07'de
  koştu; inferasm sütunları sunucunun kendi sayaçlarından, 2026-12-14 tarihlidir. 2026-12-07'de
  art arda ölçüldüğünde inferasm ilk üç istekte saniyede 44,6, 26,3 ve 22,1 token üretti
  ([docs/plan.md](docs/plan.md)).
- **inferasm sütunları üç seçenekle ölçüldü**; hızlı başlangıçta bunlar yok: Qwen'in
  güncellenmiş taslak bloğu, ayrı bir dosya olarak (`-M`), `data/draft-ids.txt` token listesi
  (`-F`) ve modelin arama tablolarının bellekte tutulması (`-P`). Bunlar olmadan taslaklar daha
  az tutar ve yeni metin diski bekleyebilir ([docs/usage.md](docs/usage.md)).
- **`-s auto`**, taslak eşiklerinin metne göre değişmesini sağlar
  ([D81](docs/decisions.md#d81)). Daha sonraki bir kural olan `-s gain`, bir taslağın bedelini
  öyle taslakların ne sıklıkta tuttuğuyla tartar: yeni kod bir %6 daha hızlandı
  ([D84](docs/decisions.md#d84)). Sekiz sabit istemde, bu makinede eğitilmiş bir taslak bloğu
  indirilene göre kodda %5 ile 7, Türkçede %7 ile 8 kazandırdı; daha uzun sekiz istemde kod
  başa baştı ([D85](docs/decisions.md#d85)). Ryzen 9 7950X'te on dört Türkçe isteği, metin aynı
  kalarak %9 hızlandırdı (saniyede 33,2 yerine 36,2 token,
  [kaydı](docs/machines/ryzen7950x.md#the-eighth-time-2026-12-30-d141)). O bloğun ağırlıkları bu
  depoda değildir. Tabloda ikisi de yoktur.

**Kalite.** Çarpımlar, aynı nicemlenmiş ağırlıklar üzerinde llama.cpp ile aynı tamsayı
aritmetiğini kullanır. 2.600 token'lık bir metinde perplexity, llama.cpp'nin iki ayrı yığın
boyuyla verdiği kendi sonuçlarının aralığında ya da hemen yanındadır. inferasm en olası token
konusunda llama.cpp ile, llama.cpp'nin kendisiyle anlaştığı kadar sık anlaşır (metnin iki
parçasında %95,6 ve %96,9; llama.cpp'nin kendisiyle %95,5 ve %98,0).

**Tavan.** Modelin bir geçişi 2,9 GB ağırlık okur, bu sunucunun belleği ise 91,5 GB/s verir.
Aritmetik bedava olsaydı bu, saniyede 31 geçişe yeterdi; motor 22 yapıyor. Geçiş başına birden
fazla olan her token, tutmuş bir taslaktır. İstediğim saniyede 40 token'a yeni kodda `-s auto`
ile ulaşılıyor; metin bağlamını ya da sunucunun daha önce ürettiğini tekrarladığında bu hız
aşılıyor. Daha az taslağın tuttuğu düz yazı ise 30'da kalıyor. Bu hikâyeyi ölçümleriyle
[docs/performance.md](docs/performance.md) anlatır.

**Aynı anda birkaç istek.** En çok dört istek aynı geçişleri paylaşır ve her biri tek başına
alacağı metni alır ([D165](docs/decisions.md#d165)). Ryzen 9 7950X'te 200 token'lık sekiz yanıt art
arda saniyede 35, ikişer ikişer 46, dörder dörder 57 token hızla geldi; dörtlüde her isteğin hızı
tek başınayken olanın yarısıdır. Uzun bağlamlarla ölçülmedi. `-R` daha küçük bir sayı seçer, bu da
bellek kazandırır.

**İstenirse daha az uzman.** Her token, her blokta 256 uzmandan 8'ini kullanır. `-e 6 -E 8` ile
bunların yalnız en ağır altısı hesaplanır; Ryzen 9 7950X böyle saniyede %12 daha çok token yazdı,
`-e 4 -E 8` ile %17. Bu, metni değiştirir; onun için istenmedikçe kapalıdır. 210 soruda
doğru yanıtlar sekiz uzmanla olduğundan az değildi, ama bu iki üç puanlık bir kaybı dışlamaz. 42 kısa
komuttan sekiz uzmanın yerine getirdiği ikisi yanlış oldu: "Say the word yes." isteğini altı uzman
geri çeviriyor. Uzun konuşmalar, program metni ve araç çağrıları değerlendirilmedi
([D155](docs/decisions.md#d155), [D158](docs/decisions.md#d158)).

<details>
<summary><b>Magnitude 0.3.41 ile yan yana</b>, aynı sunucuda (2026-12-20)</summary>

[Magnitude](https://github.com/magnitudedev/magnitude), `@magnitudedev/cli@0.3.41` sürümü,
aynı model dosyasıyla:

| Üretim, saniyede token | Kod istemi | Türkçe istem |
|---|---|---|
| Magnitude 0.3.41, taslaksız | 0,55 | 0,56 |
| Magnitude 0.3.41, model dosyasındaki MTP başlıklarıyla (kendi önerdiği taslakçı) | 0,26 ve 0,55 | 0,18 ve 0,53 |
| inferasm `-s gain`, burada eğitilen blokla ([D86](docs/decisions.md#d86)) | 47,2 | 35,4 |

HTTP üzerinden aynı iki istem, sıcaklık 0, akıl yürütme kapalı; süre yanıtın ilk parçasından
sonuna kadardır. Magnitude 48 token'lık yanıt verdi: bir kez taslaksız, iki kez taslakla
(ikisi de verildi; birincisi sırasında makineyi değerlendirmesi hâlâ sürüyordu). inferasm 220
token verdi, beş turun ortancası alındı. Magnitude'un ilk parçası, 45 token'lık bir istem için
92 ile 150 saniye arasında geldi. Magnitude'da SSE4.2 ve ardından AVX2 için kod vardır; bu
işlemcide AVX var ama AVX2 yok, dolayısıyla bu düzeylerin en altını alıyor. Magnitude'un
belgeleri o düzeye desteklenen ama yavaş diyor, bu model için buradaki kendi tahmini de
"~0 tok/s". Bu sayılar daha yeni işlemciler ya da ekran kartları hakkında bir şey söylemez. Bu
model için ayrıca sunduğu DFlash2 taslakçısı denenmedi.

</details>

## Nasıl çalışır

**Soketten bellek yoluna kadar tek program.** Linux ile yalnız sistem çağrılarıyla konuşan
78.000 satır GNU assembler kodudur. `http.s` isteği okur, `json.s` ayrıştırır, `chat.s` sohbet
şablonunu yazar, araçları ve örneklemeyi yürütür, bir ileri geçiş token'ları hesaplar, `qdot.s`
ve `blas.s` hesap rutinleridir, `thread.s` iş parçacığı havuzudur. Hepsini baştan sona
[docs/architecture.md](docs/architecture.md) anlatır. Şekil, ilk sunucuda Qwen4-35B-A3B'ye gelen
bir isteğin yolunu gösterir:

![Bir sohbet isteğinden iki işlemci soketine](docs/img/tr/overview.svg)

**İki ileri geçiş**, aynı hesap rutinleri ve aynı iş parçacığı havuzu üzerinde. Genel olanı,
`zzdense.s`, her boyutu dosyadan okur ve on mimariyi hesaplar; ötekilerden yalnız zaten bilinen
bir bayrakla ayrılan bir mimari, bir tablonun tek satırıdır
([Other models](docs/architecture.md#other-models), [D106](docs/decisions.md#d106),
[D119](docs/decisions.md#d119)). Öbürü, `model.s`, Qwen4-35B-A3B için yazılmıştır ve boyutlarını
sabit olarak taşır; hızının bir parçası da budur.

**Büyük model.** Kırk blok. Her biri dört artık akım (residual stream) taşır, bunları tek girdide
harmanlar, bir dikkat yarısı (30 blokta sabit boyutlu durumu olan doğrusal dikkat, 10 blokta
tam dikkat) ve bir ileri beslemeli yarı çalıştırır; bu ikincisinde bir yönlendirici 256
uzmandan 8'ini seçer. 41. blok, bir sonrakinden sonra gelecek token'ı tahmin eden taslak
başlığıdır. [docs/model.md](docs/model.md) bunu sade sözlerle açıklar; [SPEC.md](SPEC.md) ise
llama.cpp'nin referans kodundan okunmuş kesin matematiktir.

![Modelin bir bloğu](docs/img/tr/block.svg)

**İşlemciye uydurulmuş.** İlk işlemci olan Xeon E5-2697 v2'de AVX ve F16C var, AVX2 yok: ondalık sayılar
8'li, tamsayılar 16 baytlık işlenir; birleşik çarp-topla da dağınık okuma (gather) da yok.
İki soketi var ve her birinin bellek kanalları ayrı; L2 önbelleği 512 kümeli; ön yükleyicilerinden
biri her sayfa sonunda duruyor, öbürü önbellek satırlarını çift çift ele alıyor. Bu olguların
her biri motorun bir parçasını biçimlendirdi; [docs/hardware.md](docs/hardware.md) hepsini tek
tek ele alır. Daha yeni işlemciler, program açılırken seçilen daha geniş rutinleri alır
([Makineler](#makineler)).

![Bir matrisin iki sokete yerleşimi ve okunuşu](docs/img/tr/numa.svg)

**Ağırlıkların bir okunuşunda birkaç token**, Qwen4-35B-A3B ile. Sınır bellek yolu olduğuna göre saniyede daha çok
token'ın yolu, geçiş başına daha çok token'dır. Her geçişten sonra taslak başlığı sıradaki
token'ları önerir: en çok üç, taslakları çoğunlukla tutuyorsa `-s auto` ile en çok sekiz.
Sonraki geçiş bunları gerçek token'la birlikte doğrular; tutan her taslak, kendine ait bir
okuma gerektirmemiş bir token'dır. Model zaten bağlamında olan bir metni tekrarlıyorsa bir
geçişte 15 taslağa kadar doğrulanır. Sunucunun daha önce verdiği kısa bir yanıt, örneğin bir
kararın JSON nesnesi, bütün olarak önerilir ve tek geçiş sürer
([D112](docs/decisions.md#d112)); birkaç aday varsa sunucu, aynı başlayan bir istemin ardından
verdiğini seçer ([D141](docs/decisions.md#d141)). Kimi zaman kendine ait hiçbir geçiş gerektirmez: isteminin son
partisinde doğrulanır ([D114](docs/decisions.md#d114)); o parti istemin ardındaki durumu da
saklar, böylece tutmayan bir tahmin istemin son partisini yeniden değil, kısa bir geçişi
gerektirir ([D116](docs/decisions.md#d116)). Yalnız sonunda ayrılan iki JSON yanıtından hangisi
gelirse gelsin böyle tek bir parti yeter ([D122](docs/decisions.md#d122)); istemin partileri de yanıt sonuncusuna
sığacak biçimde bölünür ([D125](docs/decisions.md#d125)). Her konumda son sözü modelin kendi seçimi söyler.

![Spekülatif üretim](docs/img/tr/speculative.svg)

## Makineler

Tek dal vardır, `main`, ve tek derleme. Ne yapacağını, açılırken buldukları belirler
([D87](docs/decisions.md#d87)):

| Ne bulursa | Ne seçer |
|---|---|
| AVX | Motorun ilk yazıldığı rutinler, ağırlıkların özel düzenleri üzerinde (`src/qdot.s`) |
| AVX2 ya da AVX2 ile AVX-VNNI | 256 bitlik rutinler, ağırlıklar dosyadaki sırasıyla (`src/kfile.inc`) |
| VNNI'li AVX-512 | 512 bitlik rutinler (`src/zk_zen4.s`, [D101](docs/decisions.md#d101)) |
| Ağırlıkların en az 1,5 katı bellek ve buna bir ihtiyaç | Her matrisin özel bir kopyası; her yarısı, onu okuyan bellek düğümünde |
| Daha az bellek | Baytların onda dokuzunu tutan uzman yığınları eşlenmiş dosyada kalır; o da dar geliyorsa bir geçişin seçtiği uzmanlar önceden okunur |
| AVX-512 ve tek bellek düğümü | Kopyalanan ağırlıklar, sistemde bulunduğu kadarıyla 2 MB'lık sayfalarda ([D193](docs/decisions.md#d193)) |
| Çekirdekler, donanım iş parçacıkları, bellek düğümleri, yongacıklar | Düşük güçlü olmayan her çekirdeğe bir iş parçacığı, her biri kendi işlemcisinde (sayıyı `-t` belirler) |

**Derlerken yapılan tek bir seçim var.** `make BATCH=256`, istemleri 128 yerine 256 token'lık yığınlarla
okuyan bir program verir ([D192](docs/decisions.md#d192)). Bu, belleği işlemcisine yetişemeyen makineler
içindir: Ryzen 9 7950X, Qwen4-35B-A3B'nin istemlerini böyle %12 daha hızlı okudu. Sınırın işlemci olduğu
ilk sunucuda büyük yığınlar %1-2 kazandırmıştı. Metin değişmez; yaklaşık 300 MB daha çok bellek ister.

Eşlenmiş dosyada kalan ağırlıkları sistem, başka bir program bellek isteyince atabilir; o zaman
diskten yeniden okunurlar. Başkalarıyla paylaşılan bir makine için `-w` onları bellekte tutar
([D159](docs/decisions.md#d159)). İstenmedikçe kapalıdır. Belleği başka isteyen yokken hızı
değiştirmez; isteyen varken ne kazandırdığı ölçülmedi.

**Başka programların yanında.** İşlemcisini bekleyen bir iş parçacığı bütün ötekileri bekletir. Bu
yüzden iş parçacıkları, başka programlar işlemcilerini doldurduğu sürece oradan ayrılır
([D144](docs/decisions.md#d144), [D171](docs/decisions.md#d171)): iki bellek düğümlü makinede
kendiliğinden, tek düğümlüde `INFERASM_CPUS=follow` ile. Ryzen 9 7950X'te Qwen4-35B-A3B'ye giden aynı
istekler böylece, bir iş parçacığının işlemcisine bağlı bir programın yanında 35,9 yerine 10,9 saniye,
32 meşgul döngünün yanında 126,5 yerine 66,5 saniye sürdü; yanında bir şey yokken süre aynı. Metin
değişmez. Başka işlerle dolu tutulan iki düğümlü sunucuda, iki kuraldan sonrakini içeren derleme o
modelin istemlerini bir öncekinden %4 hızlı okudu, yanıtları aynı hızda yazdı
([sayılar](docs/machines/dl360p.md#the-served-model-before-and-after-d171)).

**Kapsayıcıda ya da sınırları olan bir serviste** program, makinede olana değil kendisine verilene
bakar. Dört işlemcilik süre verilmişse (`docker run --cpus=4`) dört iş parçacığı açar; bunlar kalabalık
işlemcilerden kendiliğinden ayrılır. İlk sunucuda küçük bir modelle bu, her çekirdeğe bir iş parçacığı
açmaktan 1,1 ile 3,7 kat hızlıydı; kazanç en çok, süre en kısayken oldu
([D187](docs/decisions.md#d187)). Verilen bellek (`docker run --memory=16g`) bütün ağırlıkların
kopyasına yetmiyorsa ağırlıkların çoğu dosyada kalır; eskiden sistem, programı kopyalarken
sonlandırabiliyordu ([D188](docs/decisions.md#d188)). Kapsayıcının ilk süreci olduğunda da, istenince
kapanır ([D189](docs/decisions.md#d189)). Bunlar Linux'un sınırları ve ad alanlarıyla denendi,
Docker'ın kendisiyle değil; control group'ların yalnız 2. sürümü okunur
([docs/usage.md](docs/usage.md#the-machine)).

Qwen4-35B-A3B'de hangi rutinler seçilirse seçilsin çarpımlar bit bit aynıdır (T-ISA testi; o modelin
karşılaşmadığı istisnalar ve karşılaştırılmayanlar [docs/usage.md](docs/usage.md#the-machine)
ve [docs/testing.md](docs/testing.md) sayfalarındadır). Makineler ve her birinin kaydı:

| Makine | Durum |
|---|---|
| [HP ProLiant DL360p Gen8](docs/machines/dl360p.md): 2 x Xeon E5-2697 v2, iki düğümde 128 GB | Motor burada yazılmaya başlandı, ayarlandı ve ölçüldü; servis olarak çalışıyor |
| [Paylaşılan bir sunucu](docs/machines/ryzen7950x.md): Ryzen 9 7950X, 64 GB | AVX-512 rutinleri burada yazıldı ve bir kez daha hızlandırıldı ([D111](docs/decisions.md#d111)): istemler AVX2'ye göre 1,4 ile 1,5 kat hızlı. Burada sınır bellek olduğundan, daha büyük yığınlı derleme (`make BATCH=256`, [D192](docs/decisions.md#d192)) istemleri %12 hızlı okur; kopyalanan ağırlıkların büyük sayfalarda durması da yazmayı %2 hızlandırır ([D193](docs/decisions.md#d193)). Servisinin yinelenen kısa JSON yanıtları istemle birlikte tek geçişte gelir ([D112](docs/decisions.md#d112)) ve 2026-12-28 tarihli isteklerinin sırasında saniyede 235 token hızla yazılır ([D125](docs/decisions.md#d125)); uzun yanıtların arasında tek başına gelen 62 ([D141](docs/decisions.md#d141)), uzun metin 34 ile 55. Servis 2026-12-30'dan beri sekiz konuşma saklıyor (`-c 8`); bununla öyle tek gelen kısa bir istek 5,1 yerine 1,3 saniye sürdü. Taslakları da [D85](docs/decisions.md#d85)'in bloğuyla üretiyor. 2027-01-01'den beri aynı anda dört istek alıyor ve iş parçacıkları kalabalık işlemcilerden ayrılıyor |
| [Bir dizüstü](docs/machines/laptop.md): Core Ultra 5 225H, 32 GB, Arc 130T | AVX-VNNI ile çalışıyor; ayrıca tümleşik ekran kartında istem yığınları için ayrı bir program olan `gpu/q4g` var |
| [MacBook Pro 13 inç 2019](docs/machines/mbp2019.md): Core i5-8279U, 8 GB, macOS 10.14 | `make inferasm-macos`, Linux'ta statik bir Mach-O programı derler. MacBook'ta henüz çalıştırılmadı. [`deploy/mbp2019/`](deploy/mbp2019/README.md), orada llama.cpp üzerinde küçük bir modelle sohbet için bir kurulum paketi hazırlar |

**AArch64.** `make inferasm-a64`, motoru `a64/` altından 64 bit ARM işlemciler için derler (nokta
çarpımlı ARMv8.2): Linux derlemesinin yaptığı her şeyi, x86 motoruyla aynı bitlerle yapar. Hesap
rutinleri elle yazıldı; gerisini `src/` dosyalarından bir program üretir
([D117](docs/decisions.md#d117)). İki Neoverse-N1 çekirdeğinde modelsiz
testleri, 2027-01-01 tarihli en yenileriyle birlikte geçiyor; bellek kilitleyen biri orada boş bellek
bulamadı, sunucu testinin grupları da yan yana değil, teker teker geçiyor. 2 ve 9 milyar parametreli Qwen3.5 orada x86 motoruyla aynı baytları veriyor: saniyede yaklaşık 10 ve 3 token. Küçük olanı
istemi saniyede 29-31 token okuyor ([D134](docs/decisions.md#d134)); bu, oradaki llama.cpp hızının yaklaşık 0,9 katı.
Oradaki 12 GB belleğe sığmayan Qwen4-35B-A3B de aynı baytları veriyor; diskten okunarak saniyede en çok yarım token yazıyor.
Bu modelle yapılan testlerden yalnız T-SRV orada bütün olarak çalıştırılmadı: uzun metinleri, modeli bellekte tutabilen bir ARM makinesi istiyor.
Testleri iki parça halinde soruldu. İki küçük modelle 119 testin 116'sı ve 117'si geçiyor, geri kalanlarda x86 motoru da aynı yanlış yanıtı veriyor.
Yalnız büyük modelin sunucusunda olan beş test ise kısa metinlerle geçiyor ve x86 motorunun yanıtlarını veriyor; aynı anda dört istek ve yeniden başlatmadan sonra da süren konuşmalar bunların arasında.
Kaydı: [docs/arm64.md](docs/arm64.md).

## Testler

Her hesap rutini ve her katman, üzerine başka kod kurulmadan önce bağımsız bir referansla
karşılaştırıldı: dosya biçimi ve nicemleme çözücüler için gguf-py, çarpımlar ve fonksiyonlar
için NumPy; tokenizer, 40 bloğun hepsinin ara vektörleri ve logit'ler için llama.cpp.

```bash
make check-nomodel
```

model gerektirmeyen 60 testi koşar: komut satırları, bozuk ve kötü niyetli model dosyaları, hesap
rutinleri, tokenizer, örnekleyici, JSON okuyucusu ve şemaya bağlı yanıtlar, ikinci ileri geçiş ve
metni, jinja2'ye karşı sohbet şablonları ve araçlar, modelin yerinde bir taklitle sunucu, hiçbir
şey göndermeyen ya da göndermeyi sürdüren istemciler, kalabalık makinede de iş parçacığı havuzu, programın
elde olmayan makinelerde ne seçtiği, bir kapsayıcının ilk süreciyken kapanması, kurulum betiği, çekirdeğinin yerine geçen bir programla macOS
derlemesi, her rutinin hangi yazmaçları değiştirdiği ve bunun için ARM makinesi istemeyen AArch64
taşımasının metni.

```bash
make check
```

önce bunları, sonra modelle yapılanları koşar: bütün rutin seçenekleri, llama.cpp'ye karşı
tokenizer ve ileri geçiş, tek tek token'lara karşı yığınlar, bir geçişte iki ve dört dizi, düz üretime
karşı spekülatif üretim, bozuk ve kötü niyetli isteklerle sunucu, ileri geçişin logit'lerine
karşı kararlar. Modelin ve bir llama.cpp derlemesinin yollarını `local.mk` dosyasında
([`local.mk.example`](local.mk.example)) ve bir kez `make refs` çalıştırılmasını ister.

İkisi de NumPy, gguf-py ve jinja2 ile Python 3'e ve `llvm-objdump`'a ihtiyaç duyar; `make check` ayrıca
`g++` ve ilk seferinde jinja2 için ağ bağlantısı ister. `make check-a64` AArch64 taşımasını
bir ARM makinesinde koşar ve bunların parçası değildir. [docs/testing.md](docs/testing.md) her testi, neyi
kanıtladığıyla birlikte listeler.

## Durum ve sınırlar

Motor iki sunucuda, ikisinde de Qwen4-35B-A3B ile, servis olarak çalışıyor. O modelle yapılan
testler ilk sunucuda 2026-12-28'de, [Büyük model](#büyük-model) bölümünde adı geçen dosyalarla
geçti ([D109](docs/decisions.md#d109)). 2026-12-29'dan beri orada testler modelin 8 bitlik üçüncü
sürümünü (61 GB dosya) kullanıyor ve uzmanları dosyada bırakıyor; bu dosyaları yükleyen bütün
testler geçti, ama tek bir `make check` koşusunda değil ([D121](docs/decisions.md#d121)). Servis
2026-12-30'dan beri aynı sürümün 4 bitliğiyle çalışıyor ([D145](docs/decisions.md#d145),
[docs/machines/dl360p.md](docs/machines/dl360p.md#the-served-model-since-2026-12-30)); 2027-01-01'den
beri çalışan derlemesi, kurulmadan önce o modelle yedi testten, sonra iki testten daha geçti. İkinci
sunucuda servisin 2027-01-02'den beri çalıştırdığı, istemleri 256'lık yığınlarla okuyan derleme,
kurulmadan önce modelle sekiz testten geçti ([D192](docs/decisions.md#d192)); llama.cpp'ye karşı
olan üçü orada koşmadı ([kaydı](docs/machines/ryzen7950x.md)). Öteki
modeller 2026-12-27 ile 2026-12-31 arasında geldi; her birinin neyle karşılaştırıldığı
[Modeller](#modeller) bölümündedir. [Sonuçlar](#sonuçlar) bölümünde büyük modelin ilk sunucudaki
hızları 2026-12-20'ye kadarki derlemelerindir.

Kullanmadan önce bilinmesi gerekenler:

- Süreç başına bir model; yalnız geri döngü (loopback) arayüzünde ve kendi kimlik doğrulaması
  olmadan. Qwen4-35B-A3B ile aynı anda dört sohbet isteği, öteki modellerle bir.
- Bağlam Qwen4-35B-A3B ile 262.144 token'da, ötekilerle en çok 32.768'de biter. Büyük modelin
  252.147 token'lık bir istemi okuması ilk sunucuda 49 dakika sürdü ve yanıt, içine gizlenen
  bilgiyi buldu ([D100](docs/decisions.md#d100)).
- Olmayanlar: `n`, görseller. Yanıt, verilen JSON şemasına uymak zorundadır
  ([D161](docs/decisions.md#d161)); şemadaki `pattern`, `format` ve birkaç sözcük daha
  uygulanmaz ([usage.md](docs/usage.md#limits)).
- Mimarisi tanınmayan ya da sohbet şablonu okunamayan bir dosya açılışta, nedenini söyleyen bir
  iletiyle reddedilir.
- Hiçbir şey göndermeyen ya da isteğinin yalnız bir parçasını gönderen istemci kimseyi bekletmez
  ([D190](docs/decisions.md#d190)). Yanıtını okumayan ise ötekileri 30 saniyeye kadar bekletebilir.
- Embedding'ler: aynı anda bir istek. 25 metinde vektörler
  llama.cpp'ninkilerle, float ağırlıklarda en az 0,9999997, Q8_0'da en az 0,99898 kosinüsle
  aynıydı.

Bütün sınırlar: [docs/usage.md](docs/usage.md#limits). Kilometre taşları ve açık işler:
[docs/plan.md](docs/plan.md).

## Nereden geliyor

Bir sunucu ve bir modelle başladı. Bir HP ProLiant DL360p Gen8'in sahibi olarak, tam o donanım ve
Qwen4-35B-A3B için yazılmış bir motor istedim: ilk komutundan sonuncusuna kadar assembly, her
şeyden önce hızlı, bir ajan çerçevesinin bağlanabileceği bir uç noktası olan ve kaliteden ödün
vermeyen ([D7](docs/decisions.md#d7)). Böyle bir motor her şeyi önceden bilebilir: matrislerin
boyutlarını, çekirdek sayısını, hangi matrisin hangi yarısının hangi sokette durduğunu.

O zamandan beri genelleşti. 2026-12-24'ten beri tek derleme, açıldığı makineye kendini uyduruyor
([D87](docs/decisions.md#d87)); 2026-12-27'den beri ikinci bir ileri geçiş başka modelleri alıyor
([D106](docs/decisions.md#d106)), ardından onlarla sohbet, kararlar ve embedding'ler geldi. İlk
sunucu için yazılan hesap rutinleri ve iş parçacığı havuzu hepsine hizmet ediyor; ilk modelin
kod içindeki kendi yolu ise ölçüldüğü gibi kaldı.

## Depo düzeni

| Yol | Ne var |
|---|---|
| `src/` | Motor: 71 assembly dosyası ve içerdikleri |
| `a64/` | AArch64 taşıması; dosyalar, izledikleri `src/` dosyalarının adını taşır |
| `gpu/` | `q4g`, tümleşik ekran kartı için ayrı bir program (`make q4g`); `gpu/first/` önceki bir tasarımın kaydıdır |
| `tests/` | Testler, llama.cpp için referans aracı, hız ölçümleri |
| `tools/` | Ağırlıkları Q8_0'a çevirme, taslak başlığı için token listeleri, bellek hızını ve kararları ölçme, kayıtlı istekleri yeniden oynatma, şekilleri çizme |
| `data/` | Taslak başlığının token listeleri (`-F`), birinin çıkarıldığı istemler ve kararları ölçmek için etiketli metinler |
| `deploy/` | Servisin kurulum betiği, geliştirme sunucusunun dosyaları, MacBook için kurulum paketi |
| `docs/` | Belgeler ve şekilleri |

Hangi kaynak dosyanın neden sorumlu olduğu
[kod haritasında](docs/agent-engineering.md#code-map) yazılıdır.

## Belgeler

| Okuyun | Öğrenmek için |
|---|---|
| [docs/usage.md](docs/usage.md) | Komutlar, seçenekler, yollar, sınırlar |
| [docs/architecture.md](docs/architecture.md) | Bir isteğin token'lara dönüşmesi: modüller, veri akışı, iş parçacıkları, durum, spekülatif üretim |
| [docs/model.md](docs/model.md) | Qwen4-35B-A3B'nin ne hesapladığı, blok blok, sade sözlerle |
| [docs/hardware.md](docs/hardware.md) | Motorun ilk yazıldığı işlemci, onun için nelerin gözetildiği ve programın başka bir makinede ne seçtiği |
| [docs/performance.md](docs/performance.md) | Zamanın nereye gittiği, neyin hızlandırdığı, neyin hızlandırmadığı ve sınır |
| [docs/testing.md](docs/testing.md) | Doğruluğun llama.cpp'ye karşı nasıl gösterildiği |
| [docs/machines/](docs/machines/) | Motorun yazıldığı ya da çalıştığı makineler, her birine bir kayıt |
| [docs/arm64.md](docs/arm64.md) | AArch64 taşıması: plan, kurallar, kilometre taşları, nelerin sınandığı |
| [SPEC.md](SPEC.md) | Qwen4-35B-A3B'nin kesin ileri geçişi, bölüm bölüm |
| [docs/decisions.md](docs/decisions.md) | Her karar, gerekçesi ve ölçümüyle (D1 ile D193 arası) |
| [docs/plan.md](docs/plan.md) | Kilometre taşları, ölçülen sonuçlar, açık işler |
| [docs/standards.md](docs/standards.md) | Kodun altı mühendislik kuralı |
| [docs/agent-engineering.md](docs/agent-engineering.md) | Kod üzerinde çalışmak için harita: kod haritası, test kimlikleri, ortam, iş akışı |

Tam dizin: [docs/README.md](docs/README.md).

## Nasıl yazıldı

Motor, 2026-12-07'den itibaren, benimle birlikte çalışan
[Claude Code](https://claude.com/claude-code) ile yazıldı. İlk iki günde: llama.cpp'nin mimari uygulamasından okunan bir
belirtim, ardından her katmanın llama.cpp'nin kendi ara sonuçlarıyla karşılaştırılması. Onları
izleyen iki haftada: her adımı ölçülen hız çalışması. Sonra öteki makineler ve 2026-12-27'den
beri başka modeller, kararlar ve embedding'ler. Yol boyunca alınan kararlar, ölçülüp
reddedilenler de içinde olmak üzere, [docs/decisions.md](docs/decisions.md) sayfasındadır.

[llama.cpp](https://github.com/ggml-org/llama.cpp) projesine teşekkürler: bu motor onun koduna
karşı sınandı ve onun GGUF biçimini okuyor.

## Lisans

[MIT](LICENSE), telif hakkı 2026 Adil Hüsrev Tepe. Lisans bu deponun kodunu ve belgelerini
kapsar; motorun okuduğu model dosyaları bunun parçası değildir ve kendi koşullarına tabidir.
