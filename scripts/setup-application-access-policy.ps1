<#
.SYNOPSIS
    smtp-oauth-proxy'nin Entra ID app registration'ini SADECE tek bir M365
    mailbox'ina (varsayilan: smtp@crudfab.com) gonderim yapabilecek sekilde
    kisitlar.

.DESCRIPTION
    Bu script'i calistirmadan once:
      1. Entra ID portalinda (portal.azure.com > Microsoft Entra ID >
         App registrations) bir uygulama kaydi olusturun.
      2. API permissions > Add a permission > Microsoft Graph >
         Application permissions > Mail.Send > ekleyin.
      3. "Grant admin consent for <tenant>" butonuna basin (Global/Application
         Administrator yetkisi gerektirir).
      4. Certificates & secrets > New client secret ile bir sir uretin,
         DEGERINI HEMEN KOPYALAYIN (bir daha gosterilmez).
      5. Uygulamanin "Application (client) ID"sini asagidaki $AppId
         degiskenine yazin.

    Mail.Send (application) izni varsayilan olarak tenant'taki HER mailbox
    adina gonderim yapabilir hale getirir. Bu script, Exchange Online'da bir
    "Application Access Policy" olusturarak bu uygulamayi SADECE
    $SenderMailbox adresine kisitlar. Script'i calistirmadan once uygulamayi
    ele geçiren biri tenant'taki herhangi bir kullanici adina e-posta
    gonderebilir -- bu adim atlanamaz.

.NOTES
    - Bu makinede ExchangeOnlineManagement kurulu degilse, script onu
      $ModulePath altina indirir (admin hakki gerektirmez).
    - Connect-ExchangeOnline interaktif bir tarayici girisi acar; bu yuzden
      script'i etkilesimli bir PowerShell oturumunda calistirmalisiniz
      (bu depoyu yoneten ajan bunu sizin adiniza calistiramaz).
    - Exchange Online'da Application Access Policy degisiklikleri
      yayilmasi icin ~30 dakikaya kadar surebilir; hemen "Denied" gorurseniz
      birkac dakika bekleyip tekrar Test-ApplicationAccessPolicy calistirin.
    - "type initializer for 'Microsoft.Identity.Client.NativeInterop.API'
      threw an exception" hatasi -DisableWAM ile de duzelmiyorsa, gercek
      sebep genellikle WAM'in kendisi degil: MSAL'in native msalruntime.dll
      dosyasi, modul yolunda ASCII-disi karakter oldugunda (orn. Turkce
      "Ş", "İ", "Ğ") yuklenemiyor (bkz. AzureAD/microsoft-authentication-
      library-for-dotnet#5430). OneDrive'a senkronize "Documents" altindaki
      varsayilan modul yolu boyle bir karakter iceriyorsa (orn.
      "OneDrive - Sirket Adı Ş.Ti.") kurulum orada calismaz. Bu script bu
      yuzden ExchangeOnlineManagement'i varsayilan olarak $ModulePath'e
      (tamamen ASCII, OneDrive disi) kurar/import eder -- $env:LOCALAPPDATA
      genelde OneDrive tarafindan senkronize edilmez ve kullanici adiniz
      ASCII oldugu surece bu path guvenlidir.
    - ONEMLI: Eger daha once ayni PowerShell penceresinde Connect-ExchangeOnline
      calistirip bu hatayi aldiysanız, bozuk native assembly o process'e
      zaten yuklenmis olabilir ve .NET assembly'ler process icinde
      bosaltilamaz -- bu script'i calistirmadan once PowerShell penceresini
      kapatip YENI bir pencere acin.
#>

param(
    # Entra ID > App registrations > (uygulamaniz) > Overview sayfasindan
    # "Application (client) ID"
    [Parameter(Mandatory = $true)]
    [string]$AppId,

    # Proxy'nin gonderim yapmasina izin verilecek TEK mailbox
    [string]$SenderMailbox = "smtp@crudfab.com",

    # Application Access Policy'nin hedefledigi mail-enabled security group
    [string]$GroupName = "Graph-Relay-Allowed-Senders",

    # Exchange Online'a baglanacak admin hesabi (Exchange Administrator veya
    # Global Administrator rolu gerekir)
    [Parameter(Mandatory = $true)]
    [string]$AdminUpn,

    # WAM (Web Account Manager) broker'i devre disi birakir. Genelde gerekmez
    # (bkz. asagidaki $ModulePath notu) ama ek bir guvenlik onlemi olarak
    # varsayilan olarak acik.
    [switch]$DisableWAM = $true,

    # ExchangeOnlineManagement'in kurulacagi/import edilecegi klasor. ASCII-
    # disi karakter icermeyen ve OneDrive'a senkronize OLMAYAN bir yol olmali
    # -- aksi halde MSAL'in native msalruntime.dll'i yukleyemedigi bilinen bir
    # .NET/MSAL hatasina (AzureAD/microsoft-authentication-library-for-dotnet
    # #5430) veya OneDrive'in "cloud-only" placeholder dosyalarina takilabilir.
    [string]$ModulePath = (Join-Path $env:LOCALAPPDATA "smtp-oauth-proxy\PSModules")
)

$ErrorActionPreference = "Stop"

Write-Host "1) ExchangeOnlineManagement modulu kontrol ediliyor (yol: $ModulePath)..." -ForegroundColor Cyan

if ($ModulePath -match '[^\x00-\x7F]') {
    Write-Warning "ModulePath ASCII-disi karakter iceriyor, bu script'in onlemeye calistigi sorunu tetikleyebilir: $ModulePath"
}

$alreadyLoaded = Get-Module -Name ExchangeOnlineManagement -ErrorAction SilentlyContinue
if ($alreadyLoaded) {
    Write-Warning "ExchangeOnlineManagement bu PowerShell oturumunda zaten yuklu ($($alreadyLoaded.ModuleBase)). .NET assembly'leri process icinde bosaltilamadigi icin farkli bir yoldan yeniden yuklenemez -- ayni hatayi tekrar alirsaniz bu PENCEREYI KAPATIP YENI bir PowerShell penceresi acin."
}

New-Item -ItemType Directory -Force -Path $ModulePath | Out-Null
$installedManifest = Get-ChildItem -Path $ModulePath -Filter "ExchangeOnlineManagement.psd1" -Recurse -ErrorAction SilentlyContinue |
    Sort-Object FullName -Descending | Select-Object -First 1

if (-not $installedManifest) {
    Write-Host "   Modul $ModulePath altinda bulunamadi, indiriliyor..." -ForegroundColor Yellow
    Save-Module -Name ExchangeOnlineManagement -Path $ModulePath -Force
    $installedManifest = Get-ChildItem -Path $ModulePath -Filter "ExchangeOnlineManagement.psd1" -Recurse |
        Sort-Object FullName -Descending | Select-Object -First 1
}
else {
    Write-Host "   Modul zaten $ModulePath altinda mevcut." -ForegroundColor Green
}

Import-Module $installedManifest.FullName -Force

Write-Host "2) Exchange Online'a baglaniliyor ($AdminUpn) -- tarayicida oturum acmaniz istenecek..." -ForegroundColor Cyan
if ($DisableWAM) {
    Connect-ExchangeOnline -UserPrincipalName $AdminUpn -DisableWAM
}
else {
    Connect-ExchangeOnline -UserPrincipalName $AdminUpn
}

try {
    Write-Host "3) $SenderMailbox mevcut mu kontrol ediliyor..." -ForegroundColor Cyan
    $mailbox = Get-Mailbox -Identity $SenderMailbox -ErrorAction SilentlyContinue
    if (-not $mailbox) {
        Write-Warning "$SenderMailbox icin bir mailbox bulunamadi. Devam etmeden once Exchange admin center'da (veya M365 admin center) bu adres icin bir Shared Mailbox olusturun -- lisans gerektirmez."
        return
    }
    Write-Host "   Bulundu: $($mailbox.PrimarySmtpAddress) ($($mailbox.RecipientTypeDetails))" -ForegroundColor Green

    Write-Host "4) Mail-enabled security group kontrol ediliyor/olusturuluyor: $GroupName..." -ForegroundColor Cyan
    $group = Get-DistributionGroup -Identity $GroupName -ErrorAction SilentlyContinue
    if (-not $group) {
        $group = New-DistributionGroup -Name $GroupName -Type "Security" -Members $SenderMailbox
        Write-Host "   Grup olusturuldu: $($group.PrimarySmtpAddress)" -ForegroundColor Green
    }
    else {
        Write-Host "   Grup zaten var: $($group.PrimarySmtpAddress)" -ForegroundColor Green
        $members = Get-DistributionGroupMember -Identity $GroupName | Select-Object -ExpandProperty PrimarySmtpAddress
        if ($members -notcontains $mailbox.PrimarySmtpAddress) {
            Add-DistributionGroupMember -Identity $GroupName -Member $SenderMailbox
            Write-Host "   $SenderMailbox gruba eklendi." -ForegroundColor Green
        }
    }

    Write-Host "5) Application Access Policy olusturuluyor/guncelleniyor..." -ForegroundColor Cyan
    $existingPolicy = Get-ApplicationAccessPolicy | Where-Object { $_.AppId -eq $AppId }
    if ($existingPolicy) {
        Write-Host "   $AppId icin zaten bir policy var, atlanildi. Elle kontrol edin: Get-ApplicationAccessPolicy" -ForegroundColor Yellow
    }
    else {
        New-ApplicationAccessPolicy `
            -AppId $AppId `
            -PolicyScopeGroupId $group.PrimarySmtpAddress `
            -AccessRight RestrictAccess `
            -Description "smtp-oauth-proxy: sadece $SenderMailbox adina gonderime izin ver"
        Write-Host "   Policy olusturuldu." -ForegroundColor Green
    }

    Write-Host "6) Dogrulama testleri calistiriliyor (yayilma gecikmesi nedeniyle ilk denemede 'Denied' gorurseniz birkac dakika sonra tekrar deneyin)..." -ForegroundColor Cyan
    Write-Host "   -- Izin verilmesi beklenen ($SenderMailbox):" -ForegroundColor Cyan
    Test-ApplicationAccessPolicy -AppId $AppId -Identity $SenderMailbox

    Write-Host "   -- Reddedilmesi beklenen (rastgele baska bir kullanici):" -ForegroundColor Cyan
    $otherMailbox = Get-Mailbox -ResultSize 5 | Where-Object { $_.PrimarySmtpAddress -ne $mailbox.PrimarySmtpAddress } | Select-Object -First 1
    if ($otherMailbox) {
        Test-ApplicationAccessPolicy -AppId $AppId -Identity $otherMailbox.PrimarySmtpAddress
    }
    else {
        Write-Host "   Karsilastirma icin baska bir mailbox bulunamadi, bu adim atlandi." -ForegroundColor Yellow
    }
}
finally {
    Disconnect-ExchangeOnline -Confirm:$false
}
