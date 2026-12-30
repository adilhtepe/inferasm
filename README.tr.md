<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/img/logo/logo-dark.svg">
  <img src="docs/img/logo/logo-light.svg" alt="inferasm: bacakları pin olan bir çip" height="128">
</picture>

[English](README.md) · **Türkçe** · [Web sayfası](https://adilhtepe.github.io/inferasm/tr/)

# inferasm

**Baştan sona x86-64 assembly ile yazılmış bir dil modeli sunucusu: kütüphane yok, libc yok,
748 KB'lık tek bir statik program.**

inferasm, 35 milyar parametreli bir uzman karışımı (mixture-of-experts) modeli olan
Qwen4-35B-A3B'yi yalnız işlemcide çalıştırır ve OpenAI uyumlu bir API ile sunar. 2013'ten kalma
iki soketli bir Xeon sunucu için yazıldı. O sunucuda, 2026-12-07'de aynı model dosyasıyla art
arda yapılan ölçümde llama.cpp'den 1,4 ile 2 kat hızlı metin üretti; metnin kalitesi aynıydı.
O günden beri daha da hızlandı.

- **Sohbet.** `/v1/chat/completions`: akışlı yanıt, araç çağrıları, JSON yanıtlar, istenirse
  akıl yürütme ve bilinen örnekleme ayarları. Aynı anda iki istek, fazlası için kuyruk,
  262.144 token'lık bağlam.
- **Spekülatif üretim**, modelin kendi taslak bloğuyla ve bağlamdan kopyalarla. Çıkan metin,
  düz üretimin metniyle birebir aynıdır.
- **Saklanan konuşmalar.** Önceki bir konuşmayı sürdüren istek yalnız yeni token'larının
  bedelini öder; `-k` ile konuşmalar dosyada durur ve sunucu yeniden başlasa da geçerlidir.
- **Kararlar.** Bir metin, bir soru ve seçenekleri girer; istem bir kez okunur, metin
  üretilmeden her seçenek için bir olasılık çıkar; dil modeliyle ya da küçük bir modelle.
- **Embedding'ler**, bunun için eğitilmiş bir modelle: Qwen3-Embedding-0.6B. Tam ya da
  kısaltılmış vektörler, metinden ya da token numaralarından; birçok metnin ortak yönergesi
  bir kez okunur.
- **Başka ailelerin küçük modelleri**, `llama`, `mistral3`, `qwen2`, `qwen3`, `qwen35`, `smollm3` ve `granite` ile uzman
  karışımlı `qwen2moe`, `qwen3moe` ve `granitemoe`: komut satırında metin üretir, sohbet
  şablonu tanınan dosyalarla aynı sunucuda sohbet eder; SmolLM3 ve Granite 3.0-4.2 de bunların arasındadır.
- **LoRA uyarlayıcıları**, GGUF biçiminde, aynı anda en çok sekiz tane.
- **AVX ve F16C'si olan her x86-64 Linux makinesi için tek derleme.** Program açılırken
  işlemciyi, çekirdekleri ve belleği tanır, uygun hesap rutinlerini seçer; AVX-512'ye kadar.

![Bir sohbet isteğinden iki işlemci soketine](docs/img/tr/overview.svg)

Programın adı 2026-12-28'e kadar q4asm idi ([D107](docs/decisions.md#d107)). O günden önceki
kayıtlarda eski ad durur; bir kurulumun ya da dosyanın programa eski adla verdiği ayarlar
hâlâ kabul edilir ([docs/usage.md](docs/usage.md)).

**Bu sayfada:** [Neden var](#neden-var) · [Sonuçlar](#sonuçlar) ·
[Hızlı başlangıç](#hızlı-başlangıç) · [Nasıl çalışır](#nasıl-çalışır) ·
[Makineler](#makineler) · [Testler](#testler) · [Durum ve sınırlar](#durum-ve-sınırlar) ·
[Depo düzeni](#depo-düzeni) · [Belgeler](#belgeler)

Bağlantı verilen belgeler İngilizcedir. Bu sayfa ile [İngilizcesi](README.md) çelişirse
İngilizcesi geçerlidir.

## Neden var

Bir HP ProLiant DL360p Gen8 sunucunun sahibi olarak, tam bu model ve tam bu donanım için
yazılmış bir motor istedim: ilk komutundan sonuncusuna kadar assembly, her şeyden önce hızlı,
bir ajan çerçevesinin bağlanabileceği bir uç noktası olan ve kaliteden ödün vermeyen
([D7](docs/decisions.md#d7)). Genel bir motor her modeli her işlemcide çalıştırmak zorundadır.
Bu motor ise her şeyi önceden bilebilir: matrislerin boyutlarını, çekirdek sayısını, hangi
matrisin hangi yarısının hangi sokette durduğunu, bir önbellek satırı çiftinin genişliğini.

Başka makineler sonradan geldi, daha basit modeller de gelmeye başladı. Sunucunun kod
içindeki kendi yolu, ölçüldüğü gibi kaldı.

## Sonuçlar

Bu bölümdeki bütün sayılar o sunucudandır: 2 x Xeon E5-2697 v2 (24 çekirdek, AVX var, AVX2
yok), 128 GB DDR3-1600, 24 iş parçacığı, sıcaklık 0, HTTP uç noktası üzerinden.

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
- **inferasm sütunları üç seçenekle ölçüldü**; aşağıdaki hızlı başlangıçta bunlar yok: Qwen'in
  güncellenmiş taslak bloğu, ayrı bir dosya olarak (`-M`), `data/draft-ids.txt` token listesi
  (`-F`) ve modelin arama tablolarının bellekte tutulması (`-P`). Bunlar olmadan taslaklar daha
  az tutar ve yeni metin diski bekleyebilir ([docs/usage.md](docs/usage.md)).
- **`-s auto`**, taslak eşiklerinin metne göre değişmesini sağlar
  ([D81](docs/decisions.md#d81)). Daha sonraki bir kural olan `-s gain`, bir taslağın bedelini
  öyle taslakların ne sıklıkta tuttuğuyla tartar: yeni kod bir %6 daha hızlandı
  ([D84](docs/decisions.md#d84)). Sekiz sabit istemde, bu makinede eğitilmiş bir taslak bloğu
  indirilene göre kodda %5 ile 7, Türkçede %7 ile 8 kazandırdı; daha uzun sekiz istemde kod
  başa baştı ([D85](docs/decisions.md#d85)). O bloğun ağırlıkları bu depoda değildir. Tabloda
  ikisi de yoktur.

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

## Hızlı başlangıç

**Gerekenler:** AVX ve F16C'si olan x86-64 Linux, GNU binutils (`as`, `ld`, `size`), `make`,
`awk` ve modelin `qwen4exp` mimarisindeki GGUF dosyaları. Motor,
`Qwen4-35B-A3B-Uncensored-Heretic-UD-Q4_K_XL` modelinin iki parçasıyla yazıldı ve ölçüldü;
ikisi birlikte 36 GB.

Derleyin:

```bash
make
```

Makinenizde ne bulduğuna ve buna göre ne seçtiğine bakın:

```bash
./inferasm env
```

Sunucuyu başlatın (parçalı bir modelin bütün dosyaları sırayla verilir):

```bash
./inferasm serve 8189 /path/to/model-00001-of-00002.gguf /path/to/model-00002-of-00002.gguf
```

Bir şey sorun:

```bash
curl -s http://127.0.0.1:8189/v1/chat/completions -H 'Content-Type: application/json' -d '{
  "messages": [{"role": "user", "content": "Explain what a cache line is in two sentences."}],
  "max_tokens": 120
}'
```

Sunucu yalnız 127.0.0.1 adresini dinler. Seçenekler komuttan önce yazılır, örneğin
`./inferasm -s auto -P serve ...`; hepsi, bir ajan çerçevesi için gereken ayarla birlikte
[docs/usage.md](docs/usage.md) sayfasındadır.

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

Olasılıklar modelin kendi olasılıklarıdır, kalibre edilmemiştir. Önemli kararlar için eşiği
kendi etiketli metinlerinizle seçin
([docs/usage.md](docs/usage.md#decisions), [D108](docs/decisions.md#d108)). Başka bir aileden
küçük bir model de bu soruları yanıtlar ([D120](docs/decisions.md#d120)); en iyisi bunun için
eğitilmiş olanıdır: 2,7 GB'lık Karar-4B, uydurma deneme metinlerinde 35B model kadar iyidir ([D123](docs/decisions.md#d123)).

### Embedding'ler

Dil modelinin yerine embedding için eğitilmiş bir model verilirse aynı program onun sunucusu
olur ([docs/usage.md](docs/usage.md#embeddings), [D109](docs/decisions.md#d109)):

```bash
./inferasm serve 8190 /path/to/Qwen3-Embedding-0.6B-Q8_0.gguf
```

```bash
curl -s http://127.0.0.1:8190/v1/embeddings -d '{"input": ["a text", "another one"]}'
```

### Başka bir aileden küçük bir model

Öteki mimarilerden bir dosya, örneğin SmolLM3 ya da Granite, verilirse aynı komut o modelin sohbet
sunucusu olur ([docs/usage.md](docs/usage.md#with-another-model), [D113](docs/decisions.md#d113)):

```bash
./inferasm serve 8191 /path/to/Qwen3-0.6B-Q8_0.gguf
```

Her OpenAI istemcisi yukarıdaki gibi kullanılır; araçlar Qwen2.5, Qwen3, Qwen3.5-3.8, Qwen3-Coder, Llama 3.1-3.2, Granite 4
ve Mistral Nemo, Small 3.2, Ministral 3, Magistral ve Devstral şablonlarında vardır ([D129](docs/decisions.md#d129), [D130](docs/decisions.md#d130), [D132](docs/decisions.md#d132), [D133](docs/decisions.md#d133), [D137](docs/decisions.md#d137)). Şimdiye kadar llama.cpp
ile karşılaştırılanlar: Qwen2.5 0.5B ve 1.5B, Llama 3.2 1B ve 3B, Qwen3 0.6B ve 4B, SmolLM3 3B,
Granite 3.1 2B ve 1B-A400M, Granite 4.2 3B, DeepSeek-R1-Distill-Qwen 1.5B, dört Qwen3 0.6B'den oluşan bir karışım ve Karar-4B.

### Servis olarak

`deploy/install`, makineye ve modele uygun bir systemd kullanıcı servisi hazırlar. `plan` her
seçimi gerekçesiyle gösterir ve hiçbir şeyi değiştirmez; yerine `apply` yazılırsa kurar
([docs/usage.md](docs/usage.md#as-a-service)).

```bash
./deploy/install plan --model /path/to/model-00001-of-00002.gguf
```

## Nasıl çalışır

**Soketten bellek yoluna kadar tek program.** Linux ile yalnız sistem çağrılarıyla konuşan
56.000 satır GNU assembler kodudur. `http.s` isteği okur, `json.s` ayrıştırır, `chat.s` sohbet
şablonunu yazar, araçları ve örneklemeyi yürütür, `gen.s` spekülatif üretimi yönetir,
`model.s` ileri geçiştir, `qdot.s` ve `blas.s` hesap rutinleridir, `thread.s` iş parçacığı
havuzudur, `fiber.s` aynı anda iki isteği yürütür. Hepsini baştan sona
[docs/architecture.md](docs/architecture.md) anlatır.

**Model.** Kırk blok. Her biri dört artık akım (residual stream) taşır, bunları tek girdide
harmanlar, bir dikkat yarısı (30 blokta sabit boyutlu durumu olan doğrusal dikkat, 10 blokta
tam dikkat) ve bir ileri beslemeli yarı çalıştırır; bu ikincisinde bir yönlendirici 256
uzmandan 8'ini seçer. 41. blok, bir sonrakinden sonra gelecek token'ı tahmin eden taslak
başlığıdır. [docs/model.md](docs/model.md) bunu sade sözlerle açıklar; [SPEC.md](SPEC.md) ise
llama.cpp'nin referans kodundan okunmuş kesin matematiktir.

![Modelin bir bloğu](docs/img/tr/block.svg)

**Tek bir işlemci için yazıldı.** Xeon E5-2697 v2'de AVX ve F16C var, AVX2 yok: ondalık sayılar
8'li, tamsayılar 16 baytlık işlenir; birleşik çarp-topla da dağınık okuma (gather) da yok.
İki soketi var ve her birinin bellek kanalları ayrı; L2 önbelleği 512 kümeli; ön yükleyicilerinden
biri her sayfa sonunda duruyor, öbürü önbellek satırlarını çift çift ele alıyor. Bu olguların
her biri motorun bir parçasını biçimlendirdi; [docs/hardware.md](docs/hardware.md) hepsini tek
tek ele alır.

![Bir matrisin iki sokete yerleşimi ve okunuşu](docs/img/tr/numa.svg)

**Ağırlıkların bir okunuşunda birkaç token.** Sınır bellek yolu olduğuna göre saniyede daha çok
token'ın yolu, geçiş başına daha çok token'dır. Her geçişten sonra taslak başlığı sıradaki
token'ları önerir: en çok üç, taslakları çoğunlukla tutuyorsa `-s auto` ile en çok sekiz.
Sonraki geçiş bunları gerçek token'la birlikte doğrular; tutan her taslak, kendine ait bir
okuma gerektirmemiş bir token'dır. Model zaten bağlamında olan bir metni tekrarlıyorsa bir
geçişte 15 taslağa kadar doğrulanır. Sunucunun daha önce verdiği kısa bir yanıt, örneğin bir
kararın JSON nesnesi, bütün olarak önerilir ve tek geçiş sürer
([D112](docs/decisions.md#d112)), ya da kendine ait hiçbir geçiş gerektirmez: isteminin son
partisinde doğrulanır ([D114](docs/decisions.md#d114)); o parti istemin ardındaki durumu da
saklar, böylece tutmayan bir tahmin istemin son partisini yeniden değil, kısa bir geçişi
gerektirir ([D116](docs/decisions.md#d116)). Yalnız sonunda ayrılan iki JSON yanıtından hangisi
gelirse gelsin böyle tek bir parti yeter ([D122](docs/decisions.md#d122)); istemin partileri de yanıt sonuncusuna
sığacak biçimde bölünür ([D125](docs/decisions.md#d125)). Her konumda son sözü modelin kendi seçimi söyler.

![Spekülatif üretim](docs/img/tr/speculative.svg)

**İkinci bir ileri geçiş**, boyutlarını dosyadan okur ve uzmanlı ya da uzmansız
on başka mimarinin modellerini hesaplar. Embedding'leri, `fwd` komutuyla logit'leri, `gen` komutuyla
metni (her seferinde en olası token, sohbet şablonu olmadan) ve sohbet sunucusunun
yanıtlarıyla kararlarını (dosyanın sohbet şablonu bilinen 517 şablondan biriyse onun biçiminde, örnekleme ve
saklanan konuşmalarla) bu geçiş verir
([Other models](docs/architecture.md#other-models), [D106](docs/decisions.md#d106),
[D110](docs/decisions.md#d110), [D113](docs/decisions.md#d113), [D120](docs/decisions.md#d120), [D123](docs/decisions.md#d123), [D124](docs/decisions.md#d124), [D126](docs/decisions.md#d126), [D139](docs/decisions.md#d139), [D140](docs/decisions.md#d140), [D143](docs/decisions.md#d143)).

```bash
./inferasm gen 32 "The capital of France is" /path/to/Qwen3-0.6B-Q8_0.gguf
```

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
| Çekirdekler, donanım iş parçacıkları, bellek düğümleri, yongacıklar | Düşük güçlü olmayan her çekirdeğe bir iş parçacığı, her biri kendi işlemcisinde (sayıyı `-t` belirler) |

Bu modelde hangi rutinler seçilirse seçilsin çarpımlar bit bit aynıdır (T-ISA testi; modelin
karşılaşmadığı istisnalar ve karşılaştırılmayanlar [docs/usage.md](docs/usage.md#the-machine)
ve [docs/testing.md](docs/testing.md) sayfalarındadır). Makineler ve her birinin kaydı:

| Makine | Durum |
|---|---|
| [HP ProLiant DL360p Gen8](docs/machines/dl360p.md): 2 x Xeon E5-2697 v2, iki düğümde 128 GB | Motor burada yazıldı, ayarlandı ve ölçüldü; servis olarak çalışıyor |
| [Paylaşılan bir sunucu](docs/machines/ryzen7950x.md): Ryzen 9 7950X, 64 GB | AVX-512 rutinleri burada yazıldı ve bir kez daha hızlandırıldı ([D111](docs/decisions.md#d111)): istemler AVX2'ye göre 1,4 ile 1,5 kat hızlı. Servisinin yinelenen kısa JSON yanıtları istemle birlikte tek geçişte gelir ([D112](docs/decisions.md#d112)) ve 2026-12-28 tarihli isteklerinin sırasında saniyede 235 token hızla yazılır ([D125](docs/decisions.md#d125)); uzun yanıtların arasında tek başına gelen 35, uzun metin 34 ile 55 |
| [Bir dizüstü](docs/machines/laptop.md): Core Ultra 5 225H, 32 GB, Arc 130T | AVX-VNNI ile çalışıyor; ayrıca tümleşik ekran kartında istem yığınları için ayrı bir program olan `gpu/q4g` var |
| [MacBook Pro 13 inç 2019](docs/machines/mbp2019.md): Core i5-8279U, 8 GB, macOS 10.14 | `make inferasm-macos`, Linux'ta statik bir Mach-O programı derler. MacBook'ta henüz çalıştırılmadı. [`deploy/mbp2019/`](deploy/mbp2019/README.md), orada llama.cpp üzerinde küçük bir modelle sohbet için bir kurulum paketi hazırlar |

**AArch64.** `make inferasm-a64`, motoru `a64/` altından 64 bit ARM işlemciler için derler (nokta
çarpımlı ARMv8.2): Linux derlemesinin yaptığı her şeyi, x86 motoruyla aynı bitlerle yapar. Hesap
rutinleri elle yazıldı; gerisini `src/` dosyalarından bir program üretir
([D117](docs/decisions.md#d117)). İki Neoverse-N1 çekirdeğinde modelsiz
kontrolleri geçiyor; 2 ve 9 milyar parametreli Qwen3.5 orada x86 motoruyla aynı baytları veriyor: saniyede yaklaşık 10 ve 3 token. Küçük olanı
istemi saniyede 29-31 token okuyor ([D134](docs/decisions.md#d134)); bu, oradaki llama.cpp hızının yaklaşık 0,9 katı.
Oradaki 12 GB belleğe sığmayan Qwen4-35B-A3B de aynı baytları veriyor; diskten okunarak saniyede en çok yarım token yazıyor.
Kaydı: [docs/arm64.md](docs/arm64.md).

## Testler

Her hesap rutini ve her katman, üzerine başka kod kurulmadan önce bağımsız bir referansla
karşılaştırıldı: dosya biçimi ve nicemleme çözücüler için gguf-py, çarpımlar ve fonksiyonlar
için NumPy; tokenizer, 40 bloğun hepsinin ara vektörleri ve logit'ler için llama.cpp.

```bash
make check-nomodel
```

model gerektirmeyen kırk testi koşar: komut satırları, bozuk ve kötü niyetli model
dosyaları, hesap rutinleri, tokenizer, ikinci ileri geçiş ve metni, modelin yerinde bir
taklitle sunucu, kalabalık makinede iş parçacıkları, kurulum betiği ve çekirdeğinin yerine geçen bir programla macOS derlemesi.

```bash
make check
```

önce bunları, sonra modelle yapılanları koşar: bütün rutin seçenekleri, llama.cpp'ye karşı
tokenizer ve ileri geçiş, tek tek token'lara karşı yığınlar, bir geçişte iki dizi, düz üretime
karşı spekülatif üretim, bozuk ve kötü niyetli isteklerle sunucu, ileri geçişin logit'lerine
karşı kararlar. Modelin ve bir llama.cpp derlemesinin yollarını `local.mk` dosyasında
([`local.mk.example`](local.mk.example)) ve bir kez `make refs` çalıştırılmasını ister.

İkisi de NumPy, gguf-py ve jinja2 ile Python 3'e ve `llvm-objdump`'a ihtiyaç duyar; `make check` ayrıca
`g++` ve ilk seferinde jinja2 için ağ bağlantısı ister. `make check-a64` AArch64 taşımasını
sınar ve bunların parçası değildir. [docs/testing.md](docs/testing.md) her testi, neyi
kanıtladığıyla birlikte listeler.

## Durum ve sınırlar

Motor yapılış amacını yerine getiriyor ve sunucusunda servis olarak çalışıyor. Modelle yapılan
testler orada 2026-12-28'de, kararları ve embedding'leri olan derlemeyle geçti; servis o günden
beri bu derlemeyi çalıştırıyor ([D109](docs/decisions.md#d109)). Testler
[Hızlı başlangıç](#hızlı-başlangıç) bölümünde adı geçen model dosyalarıyla koşuldu. 2026-12-29'dan
beri orada testler aynı modelin 8 bitlik üçüncü sürümünü (61 GB dosya) kullanıyor ve uzmanları dosyada bırakıyor;
servis 2026-12-30'dan beri aynı sürümün 4 bitliğiyle çalışıyor ([D145](docs/decisions.md#d145)). Modeli yükleyen bütün testler 8 bitlik dosyalarla geçti, ama tek bir `make check`
koşusunda değil ([D121](docs/decisions.md#d121),
[docs/machines/dl360p.md](docs/machines/dl360p.md#the-served-model-since-2026-12-30)).
[Sonuçlar](#sonuçlar) bölümündeki hızlar 2026-12-20'ye kadarki derlemelerindir.

Kullanmadan önce bilinmesi gerekenler:

- Süreç başına bir model, aynı anda iki sohbet isteği; yalnız geri döngü (loopback) arayüzünde ve
  kendi kimlik doğrulaması olmadan.
- Bağlam 262.144 token'da biter. 252.147 token'lık bir istemin okunması sunucuda 49 dakika
  sürdü ve yanıt, içine gizlenen bilgiyi buldu ([D100](docs/decisions.md#d100)).
- Olmayanlar: `n`, `logprobs`, görseller. Bir JSON şeması yanıtı JSON nesnesi yapar, ama
  şemaya uyulması zorlanmaz.
- Öteki modellerden Qwen2.5 0.5B ve 1.5B, Llama 3.2 1B ve 3B, Qwen3 0.6B ve 4B, SmolLM3 3B,
  Granite 3.1 2B ve 1B-A400M, Granite 4.2 3B, DeepSeek-R1-Distill-Qwen 1.5B, dört Qwen3 0.6B'den oluşan bir karışım ve Karar-4B llama.cpp ile karşılaştırıldı.
  Sunucu bunlarla aynı anda bir isteği yanıtlar. Araçlar yalnız Qwen2.5, Qwen3, Qwen3.5-3.8, Qwen3-Coder, Llama 3.1-3.2, Granite 4
  şablonlarında ve Mistral'in Nemo'dan bu yana araç yazan şablonlarında vardır; bir gramer çağrıları isteğin araçlarına bağlar ([D129](docs/decisions.md#d129), [D130](docs/decisions.md#d130), [D131](docs/decisions.md#d131), [D132](docs/decisions.md#d132), [D133](docs/decisions.md#d133), [D137](docs/decisions.md#d137)). Aralarında Qwen2.5, Qwen3, Qwen3.5,
  Llama 3, SmolLM3, Granite, DeepSeek-R1 damıtmaları, Mistral, Vicuna ve Zephyr'inkiler olan, yayımlanmış 517 sohbet şablonunu bilir; şablonu bunlardan
  biri olmayan dosyayı reddeder ([D113](docs/decisions.md#d113), [D124](docs/decisions.md#d124), [D126](docs/decisions.md#d126), [D135](docs/decisions.md#d135), [D136](docs/decisions.md#d136), [D139](docs/decisions.md#d139), [D143](docs/decisions.md#d143)). SPM tokenizer'lı dosyalar (Mistral 7B, Mixtral, TinyLlama ve Yi
  bunlardandır) da okunur ([D140](docs/decisions.md#d140)). Yukarıdaki modellerin llama.cpp'nin
  yanında hızları: [docs/performance.md](docs/performance.md#other-models).
- Boyutları motorun yazıldığı boyutlardan farklı bir `qwen4exp` dosyası yüklenirken reddedilir.
- Embedding'ler: aynı anda bir istek. 25 metinde vektörler
  llama.cpp'ninkilerle, float ağırlıklarda en az 0,9999997, Q8_0'da en az 0,99898 kosinüsle
  aynıydı.

Bütün sınırlar: [docs/usage.md](docs/usage.md#limits). Kilometre taşları ve açık işler:
[docs/plan.md](docs/plan.md).

## Depo düzeni

| Yol | Ne var |
|---|---|
| `src/` | Motor: 54 assembly dosyası ve içerdikleri |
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
| [docs/model.md](docs/model.md) | Modelin ne hesapladığı, blok blok, sade sözlerle |
| [docs/hardware.md](docs/hardware.md) | Hedef işlemci, onun için nelerin gözetildiği ve programın başka bir makinede ne seçtiği |
| [docs/performance.md](docs/performance.md) | Zamanın nereye gittiği, neyin hızlandırdığı, neyin hızlandırmadığı ve sınır |
| [docs/testing.md](docs/testing.md) | Doğruluğun llama.cpp'ye karşı nasıl gösterildiği |
| [docs/machines/](docs/machines/) | Motorun yazıldığı ya da çalıştığı makineler, her birine bir kayıt |
| [docs/arm64.md](docs/arm64.md) | AArch64 taşıması: plan, kurallar, kilometre taşları, nelerin sınandığı |
| [SPEC.md](SPEC.md) | Kesin ileri geçiş, bölüm bölüm |
| [docs/decisions.md](docs/decisions.md) | Her karar, gerekçesi ve ölçümüyle (D1 ile D145 arası) |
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
kapsar; motorun okuduğu model dosyası bunun parçası değildir ve kendi koşullarına tabidir.
