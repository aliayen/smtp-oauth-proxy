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

## Durum

Bu bir **prototip**tir, henüz production'a hazır değildir. Eksikler / sonraki adımlar:

- [ ] Certificate tabanlı client auth (secret yerine)
- [ ] Kalıcı retry/kuyruk (Graph çağrısı anlık başarısız olursa)
- [ ] Yapılandırılabilir log/gözlemlenebilirlik
- [ ] Systemd/Windows servis olarak çalıştırma dokümantasyonu
- [x] Testler (auth ve SMTP akışı için)
- [ ] Gerçek bir Entra ID app registration ile uçtan uca doğrulama (bu
      prototip Graph gönderim adımını henüz gerçek bir tenant'a karşı
      test etmedi)
