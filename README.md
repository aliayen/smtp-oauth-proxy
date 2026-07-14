# smtp-oauth-proxy

Küçük bir prototip: dahili uygulamalardan gelen standart, kimlik doğrulamalı SMTP
bağlantılarını kabul eder; mesajları Microsoft 365 kutusundan **Microsoft Graph API**
üzerinden (app-only OAuth2 / client credentials) relay eder.

M365, SMTP AUTH için Basic Auth'u kabul etmiyor (sadece OAuth2/XOAUTH2). Bu proxy,
sadece SMTP protokolünü konuşabilen uygulamalar ile M365'in OAuth zorunluluğu
arasındaki köprüyü kurar.

## Mimari

```
[App] --SMTP AUTH LOGIN/PLAIN + STARTTLS--> [Bu proxy] --Graph API (OAuth2 client credentials)--> [M365]
```

1. Proxy, yerel bir kullanıcı/parola listesine göre gelen SMTP AUTH'u doğrular
   (bu kimlik bilgilerinin M365 ile hiçbir ilgisi yoktur).
2. Kabul edilen mesajın ham MIME içeriği Python'ın `email` modülüyle parse edilip
   Graph'ın `sendMail` JSON şemasına (`subject`, alıcılar, gövde, ekler) çevrilir ve
   `POST /users/{sender}/sendMail` ile tek çağrıda gönderilir.
3. Graph'a erişim, **app-only (client credentials) OAuth2** akışı ile alınan token
   üzerinden yapılır (kullanıcı context'i yok).

   **Neden ham MIME'ı doğrudan Graph'a iletmiyoruz:** İlk denemede ham MIME'ı
   `POST /users/{sender}/messages` ile taslak olarak oluşturup sonra `/send`
   ile göndermeyi denedik -- daha az kod, MIME'ı hiç parse etmeden. Ama bu iki
   adımlı yöntem `Mail.ReadWrite` iznini gerektiriyor; halbuki bu proxy'ye
   sadece `Mail.Send` verilmiş (kasıtlı olarak: proxy sadece gönderebilsin,
   kısıtlanmış mailbox'taki mevcut postayı okuyup/silemesin). `sendMail`
   action'ı sadece `Mail.Send` gerektirdiği için, ham MIME'ı parse edip
   `sendMail`'e uygun JSON'a çevirmek gerekti -- daha fazla kod karşılığında
   daha az yetki.

## Güvenlik notu (önemli)

Entra ID'de bu uygulamaya `Mail.Send` **Application** izni verildiğinde, varsayılan
olarak tenant'taki **her mailbox adına** gönderim yapabilir hale gelir. Bunu mutlaka
`New-ApplicationAccessPolicy` (Exchange Online PowerShell) ile sadece gönderen
adresine (`GRAPH_SENDER_UPN`) kısıtlayın. Aksi halde bu proxy ele geçirilirse
saldırgan tenant'taki herhangi bir kullanıcı adına e-posta gönderebilir.

## M365 tarafında kurulum (admin adımları)

Bu adımlar Azure/Entra portalında ve Exchange Online PowerShell'de, tenant
admini tarafından yapılır -- proxy kodunun bir parçası değildir.

**Not:** Bu akışta `GRAPH_SENDER_UPN` mailbox'ının (örn. `smtp@crudfab.com`)
kendi parolasına ihtiyaç yoktur. Proxy, o kutu adına *uygulama kimliğiyle*
(client_id + client_secret) Graph API üzerinden gönderim yapar; kutunun
kendi parolası hiçbir yerde kullanılmaz.

1. **Entra ID'de app registration oluşturun** (portal.azure.com → Microsoft
   Entra ID → App registrations → New registration). Redirect URI
   gerekmez (bu etkileşimsiz/daemon bir uygulama).
2. **Overview** sayfasından `Application (client) ID` ve `Directory
   (tenant) ID` değerlerini kopyalayın → `.env`'de `GRAPH_CLIENT_ID` ve
   `GRAPH_TENANT_ID`.
3. **Certificates & secrets** → New client secret → süresini belirleyin →
   üretilen **değeri hemen kopyalayın** (bir daha gösterilmez) → `.env`'de
   `GRAPH_CLIENT_SECRET`.
4. **API permissions** → Add a permission → Microsoft Graph →
   **Application permissions** → `Mail.Send` → Add.
5. Aynı sayfada **"Grant admin consent for <tenant>"** butonuna basın
   (Global Administrator veya Application Administrator rolü gerekir). Bu
   olmadan `Mail.Send` çalışmaz.
6. `smtp@crudfab.com` bir mailbox olarak mevcut değilse, Exchange admin
   center'da bir **Shared Mailbox** olarak oluşturun (lisans gerektirmez).
7. **Application Access Policy ile kısıtlama (zorunlu güvenlik adımı):**
   `Mail.Send` (application) izni varsayılan olarak tenant'taki her
   mailbox adına gönderime izin verir. `scripts/setup-application-access-policy.ps1`
   bunu tek bir mailbox'a (`smtp@crudfab.com`) kısıtlar. Script,
   `ExchangeOnlineManagement` modülünü ASCII-only, OneDrive dışı bir yola
   (`%LOCALAPPDATA%\smtp-oauth-proxy\PSModules`) indirip oradan yükler --
   varsayılan PowerShell modül yolu OneDrive'a senkronize bir "Documents"
   altındaysa ve şirket adında Türkçe karakter (`Ş`, `İ`, `Ğ` vb.)
   geçiyorsa, MSAL'in native `msalruntime.dll`'i orada yüklenemiyor ve
   `Connect-ExchangeOnline` "type initializer for
   'Microsoft.Identity.Client.NativeInterop.API' threw an exception"
   hatası veriyor (bilinen bir MSAL.NET hatası). `Connect-ExchangeOnline`
   adımı Exchange Administrator/Global Administrator yetkili bir hesapla
   etkileşimli tarayıcı girişi açar:

   ```powershell
   .\scripts\setup-application-access-policy.ps1 `
       -AppId "<3. adımdaki Application (client) ID>" `
       -SenderMailbox "smtp@crudfab.com" `
       -AdminUpn "admin@crudfab.com"
   ```

   Yukarıdaki hatayı daha önce **aynı PowerShell penceresinde** aldıysanız
   script'i çalıştırmadan önce pencereyi kapatıp yenisini açın -- bozuk
   native assembly zaten o process'e yüklenmüş olabilir ve .NET
   assembly'ler process içinde boşaltılamaz, hangi yoldan yüklerseniz
   yükleyin aynı hatayı vermeye devam eder.

   Script sonunda hem `smtp@crudfab.com` için "Granted" hem de rastgele
   başka bir kullanıcı için "Denied" çıktısını göstermelidir -- ikisi de
   doğrulanmadan bu adımı tamamlanmış saymayın. Policy değişikliklerinin
   yayılması ~30 dakika sürebilir; hemen "Denied" görürseniz birkaç dakika
   sonra `Test-ApplicationAccessPolicy` ile tekrar deneyin.

## Kurulum (prototip / geliştirme)

```bash
python -m venv .venv
.venv\Scripts\activate   # Windows
pip install -r requirements.txt
copy .env.example .env   # değerleri doldurun
copy users.example.yaml users.yaml   # yerel SMTP kullanıcılarını tanımlayın
python -m smtp_oauth_proxy.main
```

`SMTP_TLS_CERT_PATH`/`SMTP_TLS_KEY_PATH` için gerçek bir sertifika yoksa,
yerel testte kendinden imzalı bir tane üretebilirsiniz:

```bash
openssl req -x509 -newkey rsa:2048 -keyout certs/server.key -out certs/server.crt -days 365 -nodes -subj "/CN=localhost"
```

## Test

```bash
pip install -r requirements-dev.txt
pytest
```

Testler yerel SMTP AUTH doğrulamasını (`tests/test_auth.py`) ve gerçek bir
STARTTLS bağlantısı üzerinden tüm SMTP akışını -- kimliksiz `MAIL FROM`
reddi, yanlış parola reddi, doğru kimlik bilgileriyle Graph client'a relay --
uçtan uca doğrular (`tests/test_server.py`, Graph API çağrısı mock'lanır).

## Docker

```bash
docker build -t smtp-oauth-proxy:latest .
```

Container'da `users.yaml` elle oluşturulmaz: `SMTP_USERS_JSON` ortam
değişkenine (düz metin `{"kullanici": "parola"}` JSON'u) verdiğiniz
kimlik bilgileri, `docker-entrypoint.sh` tarafından her başlangıçta
`smtp_oauth_proxy.generate_users` ile hash'lenip `SMTP_USERS_FILE`'a
yazılır -- diskte düz metin parola hiç kalmaz.

Hızlı yerel deneme (kendinden imzalı sertifika + tek kullanıcı):

Ayarları `-e` ile satır içinde vermeyin -- `SMTP_USERS_JSON`'daki `{"..."}` gibi
tırnak içeren değerler, kabuk/`docker.exe` komut satırı yeniden ayrıştırması
sırasında (özellikle Windows'ta PowerShell + Docker Desktop kombinasyonunda)
bozulabiliyor ve container içinde `JSONDecodeError` ile patlıyor. Bunun yerine
`--env-file` ile bir dosyadan okutun -- kabuk hiç araya girmediği için bu sorun
yaşanmaz, ayrıca değerler shell geçmişinde de kalmaz:

```bash
copy docker.env.example docker.env   # PowerShell'de de calisir; degerleri doldurun

openssl req -x509 -newkey rsa:2048 -keyout certs\server.key -out certs\server.crt -days 365 -nodes -subj "/CN=localhost"

docker run --rm -p 587:587 --env-file docker.env `
  -v .\certs\server.crt:/etc/smtp-oauth-proxy/tls/tls.crt:ro `
  -v .\certs\server.key:/etc/smtp-oauth-proxy/tls/tls.key:ro `
  smtp-oauth-proxy:latest
```

(Yukarıdaki devam satırı `` ` `` PowerShell içindir; bash/zsh'de `\` kullanın.)

**Not:** Bu sandbox'ta Docker CLI kurulu değil, dolayısıyla `docker build`
ve container'ın gerçekten ayağa kalkması burada test edilemedi --
Dockerfile ve entrypoint script'i elle gözden geçirildi, entrypoint'in
sözdizimi `sh -n` ile doğrulandı, ama gerçek bir build/run denemesini
kendi makinenizde yapmanız gerekiyor.

## Helm

Chart [charts/smtp-oauth-proxy](charts/smtp-oauth-proxy) altında. `helm lint`
ve `helm template` ile (hem dev hem production değer setleriyle) doğrulandı;
gerçek bir küme üzerinde `helm install` burada denenemedi (bu sandbox'ta
`kubectl`/küme erişimi yok).

**Dev/test kurulumu** (kendinden imzalı sertifika otomatik üretilir, kullanıcılar
ve secret doğrudan `--set` ile verilir):

```bash
helm install smtp-relay charts/smtp-oauth-proxy \
  --set graph.tenantId=<Directory tenant ID> \
  --set graph.clientId=<Application client ID> \
  --set graph.clientSecret=<client secret> \
  --set graph.senderUpn=smtp@crudfab.com \
  --set-json 'users.inline={"app1":"s3cret-pw"}'
```

**Production kurulumu** (sırlar önceden oluşturulmuş K8s Secret'larından
referans verilir, hiçbiri Helm release values'inde açık metin kalmaz):

```bash
helm install smtp-relay charts/smtp-oauth-proxy \
  --set graph.tenantId=<Directory tenant ID> \
  --set graph.clientId=<Application client ID> \
  --set graph.senderUpn=smtp@crudfab.com \
  --set graph.existingSecretName=<GRAPH_CLIENT_SECRET iceren Secret> \
  --set users.existingSecretName=<users.json iceren Secret> \
  --set tls.existingSecretName=<kubernetes.io/tls Secret, orn. cert-manager> \
  --set image.repository=<registry>/smtp-oauth-proxy --set image.tag=<tag>
```

`values.yaml`'daki tüm alanlar (`graph.*`, `smtp.*`, `tls.*`, `users.*`,
`resources`, `securityContext`, ...) yorumlu olarak açıklanmıştır. TLS
sertifikası için `tls.existingSecretName` verilmezse chart kendinden
imzalı bir sertifika üretir ve `helm upgrade` sırasında (namespace'teki
mevcut Secret'ı `lookup` ile okuyarak) aynı sertifikayı korur -- her
upgrade'de yeni sertifika üretip pod'u gereksiz yeniden başlatmaz.

## Durum

Bu bir **prototip**tir, henüz production'a hazır değildir. Eksikler / sonraki adımlar:

- [ ] Certificate tabanlı client auth (secret yerine)
- [ ] Kalıcı retry/kuyruk (Graph çağrısı anlık başarısız olursa)
- [ ] Yapılandırılabilir log/gözlemlenebilirlik
- [x] Testler (auth, SMTP akışı, MIME->Graph parse, users.yaml üretimi için)
- [x] Gerçek bir Entra ID app registration ile uçtan uca doğrulama --
      crudfab.com tenant'ına karşı SMTP AUTH, düz metin, HTML gövde ve
      ekli mesajlar gerçekten gönderildi ve teslim edildi
- [ ] Docker image'ının gerçek bir `docker build`/`docker run` ile
      denenmesi (bu sandbox'ta Docker CLI yok, Dockerfile/entrypoint elle
      gözden geçirildi ama build hiç çalıştırılmadı)
- [ ] Helm chart'ının gerçek bir Kubernetes kümesinde `helm install` ile
      denenmesi (bu sandbox'ta kümeye erişim yok; `helm lint`/`helm
      template` ile şablon çıktısı doğrulandı ama pod'un gerçekten ayağa
      kalkıp kalkmadığı test edilmedi)
