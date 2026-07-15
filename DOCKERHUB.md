# smtp-oauth-proxy

Standart, kimlik doğrulamalı SMTP (STARTTLS + AUTH LOGIN/PLAIN) konuşan
uygulamalar ile Microsoft 365 arasında köprü kuran küçük bir relay.
Microsoft 365, SMTP AUTH için Basic Auth'u artık kabul etmiyor (sadece
OAuth2/XOAUTH2) -- bu image, sadece düz SMTP protokolünü konuşabilen
uygulamaların M365 üzerinden mail göndermeye devam edebilmesi için o OAuth
zorunluluğunu üstleniyor.

## Nasıl çalışır

```
[App] --SMTP AUTH + STARTTLS--> [smtp-oauth-proxy] --Graph API (app-only OAuth2)--> [Microsoft 365]
```

1. Gelen SMTP AUTH, yerel bir kullanıcı/parola listesine göre doğrulanır
   (M365 hesaplarıyla hiçbir ilgisi yoktur -- bu proxy'ye özel kimlik bilgileridir).
2. Kabul edilen mesaj Microsoft Graph API'nin `sendMail` action'ına, **app-only
   (client credentials) OAuth2** ile alınan bir token kullanılarak iletilir.
   Kullanıcı context'i veya interaktif giriş yoktur.
3. Gönderen kimliği her zaman sabit tek bir mailbox'tır (`GRAPH_SENDER_UPN`);
   bu mailbox'ın kendi parolası hiçbir yerde kullanılmaz.

## Hızlı başlangıç

Container, `users.yaml`'ı elle oluşturmanızı beklemez: `SMTP_USERS_JSON`
ortam değişkenine verdiğiniz düz metin kimlik bilgileri, her başlangıçta
otomatik olarak hash'lenip diske yazılır -- plaintext parola diskte hiç
kalmaz.

Değerleri **`-e` ile satır içinde değil, bir `--env-file` ile verin** --
`SMTP_USERS_JSON` gibi tırnak içeren değerler bazı kabuk/CLI
kombinasyonlarında (özellikle Windows + PowerShell) komut satırı
ayrıştırmasında bozulabiliyor.

```
# env.list
GRAPH_TENANT_ID=<Entra ID Directory tenant ID>
GRAPH_CLIENT_ID=<Entra ID Application client ID>
GRAPH_CLIENT_SECRET=<client secret>
GRAPH_SENDER_UPN=smtp@example.com
SMTP_USERS_JSON={"app1":"s3cret-pw"}
```

```bash
docker run --rm -p 587:587 --env-file env.list \
  -v /path/to/tls.crt:/etc/smtp-oauth-proxy/tls/tls.crt:ro \
  -v /path/to/tls.key:/etc/smtp-oauth-proxy/tls/tls.key:ro \
  <namespace>/smtp-oauth-proxy:latest
```

## Ortam değişkenleri

| Değişken | Zorunlu | Açıklama |
|---|---|---|
| `GRAPH_TENANT_ID` | Evet | Entra ID Directory (tenant) ID |
| `GRAPH_CLIENT_ID` | Evet | Entra ID app registration'ın Application (client) ID'si |
| `GRAPH_CLIENT_SECRET` | Evet | App registration client secret |
| `GRAPH_SENDER_UPN` | Evet | Proxy'nin gönderim yapacağı **tek** M365 mailbox'ı |
| `SMTP_USERS_JSON` | Evet* | Container başlarken hash'lenip `users.yaml`'a yazılacak düz metin `{"kullanici":"parola"}` JSON'u |
| `SMTP_LISTEN_HOST` | Hayır | Varsayılan boş (tüm arayüzler). `0.0.0.0` KULLANMAYIN -- bazı platformlarda başlangıç kontrolünü bozar |
| `SMTP_LISTEN_PORT` | Hayır | Varsayılan `587` |
| `SMTP_TLS_CERT_PATH` / `SMTP_TLS_KEY_PATH` | Hayır | Varsayılan `/etc/smtp-oauth-proxy/tls/tls.crt` ve `tls.key` -- bu yola bir TLS sertifikası mount edin |
| `SMTP_USERS_FILE` | Hayır | Varsayılan `/app/run/users.yaml` (üretilen dosyanın yazılacağı yer) |

*`SMTP_USERS_JSON` verilmezse ve `SMTP_USERS_FILE` başka bir şekilde
(örn. bir volume mount ile) sağlanmazsa container kimlik doğrulayacak
kullanıcı bulamaz ve başlangıçta hata verir.

## Volumes / Ports

- **587/tcp**: SMTP dinleyici (STARTTLS + AUTH LOGIN/PLAIN)
- `/etc/smtp-oauth-proxy/tls/tls.crt`, `/etc/smtp-oauth-proxy/tls/tls.key`: TLS sertifikası (salt okunur mount)
- `/app/run`: `users.yaml`'ın üretilip yazıldığı, yazılabilir olması gereken dizin (image'de non-root `appuser`, uid 10001, sahibidir)

## Güvenlik notları

- **Application Access Policy zorunlu:** Entra ID'de bu uygulamaya
  `Mail.Send` (Application) izni verildiğinde, varsayılan olarak
  tenant'taki **her mailbox** adına gönderim yapabilir hale gelir. Bir
  Exchange Online Application Access Policy ile mutlaka sadece
  `GRAPH_SENDER_UPN`'e kısıtlayın -- aksi halde bu container ele
  geçirilirse saldırgan tenant'taki herhangi bir kullanıcı adına e-posta
  gönderebilir.
- Uygulamaya **sadece `Mail.Send`** verin, `Mail.ReadWrite` değil --
  proxy mesajı Graph'ın `sendMail` action'ı üzerinden, MIME'ı parse edip
  gönderir; mailbox'taki mevcut postayı okuma/silme yetkisine ihtiyacı
  yoktur ve bu izin hiç verilmemelidir.
- Non-root kullanıcı olarak çalışır (uid 10001), yazılabilir tek dizin
  `/app/run`'dır.
- `GRAPH_CLIENT_SECRET` ve `SMTP_USERS_JSON` sadece ortam değişkeni/Secret
  olarak sağlanır, image'in kendisine hiçbir sır gömülmez.

## Helm

Kubernetes'te çalıştırmak için kaynak depoda bir Helm chart bulunur
(`charts/smtp-oauth-proxy`) -- TLS sertifikası, Graph kimlik bilgileri ve
SMTP kullanıcıları dahil tüm ayarlar `values.yaml` üzerinden
yapılandırılabilir; hem hızlı dev kurulumu (kendinden imzalı sertifika
otomatik üretilir) hem production kurulumu (önceden oluşturulmuş K8s
Secret'larını referans verme) desteklenir.

## Kaynak

Kaynak kod, testler ve M365 tarafı kurulum adımları (Entra ID app
registration, Application Access Policy) için proje deposuna bakın.
